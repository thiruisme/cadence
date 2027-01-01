// SongMap — what a song does, moment by moment: sixteen bands of its spectrum, its loudness, and
// its beats, sixty times a second from start to end.
//
// It is worked out once, ahead of time, from the file itself, and kept. So the picture is not
// chasing the sound through a microphone or a tap on the player: it knows where every beat is
// before it comes, it can be wound forwards and backwards with
// the song, and drawing it costs the player nothing.

import Accelerate
import AVFoundation
import CryptoKit

final class SongMap: Sendable {
    static let bands = 16
    static let stride = bands + 2                    // the bands, then loudness, then beat
    static let rate = 22050.0 / 368                  // moments a second
    private let bytes: [UInt8]
    let count: Int

    init?(_ d: [UInt8]) {
        guard d.count >= Self.stride * 8, d.count % Self.stride == 0 else { return nil }
        bytes = d
        count = d.count / Self.stride
    }

    struct Moment: Sendable {
        var bands = [Float](repeating: 0, count: SongMap.bands)
        var level: Float = 0
    }

    /// The song at `t`, between two moments.
    func read(_ t: Double, into m: inout Moment) {
        let x = max(0, min(Double(count - 2), t * Self.rate))
        let i = Int(x), f = Float(x - Double(i))
        let a = i * Self.stride, b = a + Self.stride
        for k in 0..<Self.bands { m.bands[k] = (Float(bytes[a + k]) * (1 - f) + Float(bytes[b + k]) * f) / 255 }
        m.level = (Float(bytes[a + Self.bands]) * (1 - f) + Float(bytes[b + Self.bands]) * f) / 255
    }

    var length: Double { Double(count) / Self.rate }
    /// When its beats fall, in seconds.
    var beats: [Double] { (0..<count).compactMap { bytes[$0 * Self.stride + Self.bands + 1] > 0 ? Double($0) / Self.rate : nil } }

    /// The strongest beat after `from`, up to and including `to` (seconds). 0: none.
    func beat(from: Double, to: Double) -> Float {
        let a = max(0, Int(from * Self.rate) + 1), b = min(count - 1, Int(to * Self.rate))
        guard a <= b, b - a < 60 else { return 0 }
        var top: UInt8 = 0
        for i in a...b { top = max(top, bytes[i * Self.stride + Self.bands + 1]) }
        return Float(top) / 255
    }
}

actor SongMapStore {
    static let shared = SongMapStore()
    private var memory: [String: SongMap] = [:]              // all by the file's name here, which another version of the same song does not share
    private var recent: [String] = []
    private var running: [String: Task<SongMap?, Never>] = [:]
    private var failed: Set<String> = []
    private var made = 0
    private static let longest = 3.0 * 3600                  // an audiobook has no beat, and would take a minute to work out
    private static let room = 160 << 20                      // bytes on disk: six hundred songs or so
    private let dir: URL = {
        let d = URL.cachesDirectory.appending(path: "maps")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    func map(for t: Track) async -> SongMap? {
        let name = Self.fileName(t)
        if let hit = memory[name] { return hit }
        guard t.duration < Self.longest, !failed.contains(name) else { return nil }
        if let task = running[name], !task.isCancelled { return await task.value }
        let file = dir.appending(path: name)
        if t.isServed, t.file == nil, !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) { return nil }          // not all here yet: asked again when it is
        let task = Task.detached(priority: .utility) { () -> SongMap? in
            if let d = try? Data(contentsOf: file), let m = SongMap([UInt8](d)) {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path(percentEncoded: false))         // what is used stays
                return m
            }
            let began = ContinuousClock.now
            let v = await Self.measure(t)
            log.info("map of \(t.title): \(v?.bytes.count ?? 0) bytes in \((ContinuousClock.now - began).ms) ms")
            guard let v, let m = SongMap(v.bytes) else { return nil }
            if v.whole { try? Data(v.bytes).write(to: file, options: .atomic); await SongMapStore.shared.wrote() }
            return m
        }
        running[name] = task
        let m = await task.value
        if running[name] == task { running[name] = nil }
        if let m {
            if memory[name] == nil { recent.append(name) }
            memory[name] = m
            if recent.count > 12 { memory[recent.removeFirst()] = nil }
        } else if !task.isCancelled { failed.insert(name) }
        return m
    }

    /// The songs a swipe can still reach. What is being worked out for any other is given up.
    func only(_ tracks: [Track]) {
        let names = Set(tracks.map(Self.fileName))
        for (n, task) in running where !names.contains(n) { task.cancel() }
    }

    /// The library is another one: no maps of songs that are not in it.
    func keep(_ names: Set<String>) { Tidy.keep(names, in: dir) }

    private func wrote() {
        made += 1
        if made % 12 == 1 { let dir = dir; Task.detached(priority: .background) { Tidy.shrink(dir, to: Self.room) } }
    }

    static func fileName(_ t: Track) -> String {
        SHA256.hash(data: Data("map1|\(t.id)|\(t.size)|\(Int(t.mtime))".utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    // ---------- Measuring ----------

    /// `whole`: the song could be read to its end.
    private static func measure(_ t: Track) async -> (bytes: [UInt8], whole: Bool)? {
        guard let url = t.file else { return nil }
        let asset = AVURLAsset.song(url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first, let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 1, AVSampleRateKey: 22050])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { return nil }

        let n = 1024, half = n / 2, hop = 368, B = SongMap.bands
        guard let fft = vDSP.FFT(log2n: 10, radix: .radix2, ofType: DSPSplitComplex.self) else { return nil }
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        // Bands a little under half an octave wide, from the bottom of a kick drum to the top of a cymbal.
        var edges = (0...B).map { Int((45 * pow(9500.0 / 45, Double($0) / Double(B)) / (22050 / Double(n))).rounded()) }
        for i in 1...B { edges[i] = max(edges[i], edges[i - 1] + 1) }

        var level: [[Float]] = Array(repeating: [], count: B)
        var loud: [Float] = []
        var pending: [Float] = []
        var windowed = [Float](repeating: 0, count: n), re = [Float](repeating: 0, count: half), im = re, mag = re

        while let sample = output.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); return nil }
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block) & ~3
            guard length > 0 else { continue }
            let at = pending.count
            pending.append(contentsOf: repeatElement(0, count: length / 4))
            pending.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress! + at * 4) }
            var start = 0
            while pending.count - start >= n {
                pending.withUnsafeBufferPointer { p in vDSP_vmul(p.baseAddress! + start, 1, window, 1, &windowed, 1, vDSP_Length(n)) }
                re.withUnsafeMutableBufferPointer { r in
                    im.withUnsafeMutableBufferPointer { i in
                        var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                        windowed.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half)) }
                        fft.forward(input: split, output: &split)
                        vDSP_zvabs(&split, 1, &mag, 1, vDSP_Length(half))
                    }
                }
                mag[0] = 0
                var total: Float = 0
                for b in 0..<B {
                    var s: Float = 0
                    let lo = min(half - 1, edges[b]), hi = min(half, edges[b + 1])
                    for k in lo..<max(lo + 1, hi) { s += mag[k] }
                    s /= Float(max(1, hi - lo))
                    level[b].append(s)
                    total += s
                }
                loud.append(total)
                start += hop
            }
            pending.removeFirst(start)
        }
        // A damaged place ends the reading, though the player goes on past it: most of a song is better than nothing.
        let whole = reader.status == .completed
        guard loud.count > 8, whole || Double(loud.count) / SongMap.rate > t.duration / 2 else { return nil }
        return (finish(level, loud), whole)
    }

    private static func top(_ v: [Float], _ share: Double) -> Float {
        let s = v.sorted()
        return max(1e-6, s[min(s.count - 1, Int(Double(s.count) * share))])
    }

    private static func finish(_ level: [[Float]], _ loud: [Float]) -> [UInt8] {
        let n = loud.count, B = SongMap.bands
        var out = [UInt8](repeating: 0, count: n * SongMap.stride)
        func put(_ i: Int, _ k: Int, _ v: Float) { out[i * SongMap.stride + k] = UInt8(max(0, min(255, v * 255))) }

        // Each band against its own loudest moments, so the quiet top of the spectrum moves as much as
        // the bass; up at once, down over a tenth of a second.
        for b in 0..<B {
            let full = top(level[b], 0.985)
            var held: Float = 0
            for i in 0..<n {
                let v = pow(min(1.1, level[b][i] / full), 1.25)
                held = max(v, held * 0.86)
                put(i, b, held)
            }
        }
        let full = top(loud, 0.97)
        var slow: Float = 0
        for i in 0..<n { slow += (loud[i] / full - slow) * 0.08; put(i, B, slow) }

        // Beats: where the bottom of the spectrum (and, less, all of it) suddenly grows.
        let low = (0..<n).map { i in sqrt(level[0][i] + level[1][i] + level[2][i]) }
        let all = loud.map { sqrt($0) }
        func rise(_ v: [Float]) -> [Float] {
            var r = [Float](repeating: 0, count: n)
            for i in 3..<n { r[i] = max(0, v[i] - min(v[i - 2], v[i - 3])) }
            let f = top(r, 0.985)
            return r.map { $0 / f }
        }
        let a = rise(low), c = rise(all)
        let grow = zip(a, c).map { $0 * 0.72 + $1 * 0.28 }
        var sum = [Float](repeating: 0, count: n + 1)
        for i in 0..<n { sum[i + 1] = sum[i] + grow[i] }
        var last = -100
        for i in 4..<(n - 4) {
            let g = grow[i]
            let lo = max(0, i - 30), hi = min(n, i + 30)
            let mean = (sum[hi] - sum[lo]) / Float(hi - lo)
            guard g > 0.22, g > mean * 1.7, i - last >= 11, g >= grow[(i - 3)...(i + 3)].max()! else { continue }
            put(i, B + 1, min(1, 0.25 + g * 0.75))
            last = i
        }
        return out
    }
}

/// Keeps the folders of what has been worked out from growing without end.
enum Tidy {
    static func keep(_ names: Set<String>, in dir: URL) {
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where !names.contains(f.lastPathComponent) { try? FileManager.default.removeItem(at: f) }
    }
    /// What has not been used for longest goes first.
    static func shrink(_ dir: URL, to room: Int) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        var all = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))) ?? []).compactMap { f in
            (try? f.resourceValues(forKeys: keys)).map { (file: f, size: $0.fileSize ?? 0, used: $0.contentModificationDate ?? .distantPast) }
        }
        var sum = all.reduce(0) { $0 + $1.size }
        guard sum > room else { return }
        all.sort { $0.used < $1.used }
        for f in all where sum > room { try? FileManager.default.removeItem(at: f.file); sum -= f.size }
    }
}
