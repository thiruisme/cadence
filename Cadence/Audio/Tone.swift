// Tone — how a song is made to sound: as loud as the one before it, and through the equaliser.
//
// Most of the time none of this is in the way of the sound. A song that is too loud is only turned down, which the player does by
// itself. Only when the equaliser is on, or a quiet song has to be made louder, does its sound go through the few lines of
// arithmetic in `ToneTap`: that keeps the app awake while it plays, so it is taken out again as soon as nobody needs it.

import AVFoundation
import Accelerate
import MediaToolbox
import Observation
import os

// ---------- The equaliser ----------

@MainActor @Observable
final class Equaliser {
    static let shared = Equaliser()
    nonisolated static let most = 12                                     // up and down, in decibels
    nonisolated static let pitches: [Double] = [60, 150, 350, 800, 1800, 4000, 8000, 14000]
    static let names = ["60", "150", "350", "800", "1.8K", "4K", "8K", "14K"]
    static let curves: [(name: String, bands: [Int])] = [
        ("Bass", [7, 5, 2, 0, 0, 0, 1, 1]), ("Warm", [3, 4, 3, 1, 0, -1, -2, -3]), ("Voice", [-4, -2, 0, 3, 4, 3, 1, 0]),
        ("Bright", [-1, -1, 0, 0, 1, 3, 5, 6]), ("Speaker", [-6, 1, 4, 2, 1, 2, 3, 2])]          // the last for a small loudspeaker

    private(set) var on = UserDefaults.standard.bool(forKey: "equaliser")
    private(set) var bands: [Int] = {
        let b = UserDefaults.standard.array(forKey: "equaliserBands") as? [Int] ?? []
        return b.count == Equaliser.pitches.count ? b.map { max(-Equaliser.most, min(Equaliser.most, $0)) } : curves[0].bands
    }()
    /// Which of the ready ones it is; nil: one drawn by hand.
    var curve: Int? { Self.curves.firstIndex { $0.bands == bands } }
    /// What is to be done to the sound; nil: nothing.
    var inUse: [Int]? { on && bands.contains { $0 != 0 } ? bands : nil }

    func turn(_ o: Bool) { on = o; changed() }
    func set(_ b: [Int]) { bands = b; on = true; changed() }
    private func changed() {
        if !Trial.on { UserDefaults.standard.set(on, forKey: "equaliser"); UserDefaults.standard.set(bands, forKey: "equaliserBands") }
        Player.shared.retune()
    }

    /// The filters for a curve, as they are written in every textbook: a shelf at either end, hills and valleys between.
    nonisolated static func filters(_ bands: [Int], rate: Double) -> [Filter] {
        bands.indices.compactMap { i in
            guard bands[i] != 0, pitches[i] < rate * 0.45 else { return nil }
            let a = pow(10, Double(bands[i]) / 40), last = i == bands.count - 1, w = 2 * Double.pi * (i == 0 ? 90 : last ? 10_000 : pitches[i]) / rate, c = cos(w)
            if i == 0 || last {
                let s = i == 0 ? 1.0 : -1, al = sin(w) / 2 * 2.0.squareRoot(), r = 2 * a.squareRoot() * al, n = (a + 1) + s * (a - 1) * c + r
                return Filter(b0: a * ((a + 1) - s * (a - 1) * c + r) / n, b1: s * 2 * a * ((a - 1) - s * (a + 1) * c) / n, b2: a * ((a + 1) - s * (a - 1) * c - r) / n,
                              a1: -s * 2 * ((a - 1) + s * (a + 1) * c) / n, a2: ((a + 1) + s * (a - 1) * c - r) / n)
            }
            let al = sin(w) / (2 * 1.1), n = 1 + al / a
            return Filter(b0: (1 + al * a) / n, b1: -2 * c / n, b2: (1 - al * a) / n, a1: -2 * c / n, a2: (1 - al / a) / n)
        }
    }
    struct Filter: Sendable { var b0, b1, b2, a1, a2: Double }
}

// ---------- In the way of the sound ----------

/// What is done to one song's sound on its way out. The settings come from the main thread, the sound on one that must never wait.
final class ToneTap: @unchecked Sendable {
    private struct Wish { var bands: [Int]?, gain: Float = 1, serial = 0 }
    private let wish = OSAllocatedUnfairLock(initialState: Wish())
    // From here on only for the thread the sound is on.
    private var filters: [Equaliser.Filter] = [], memory = [Double](repeating: 0, count: 2 * 8 * 8), serial = -1, bands: [Int]?
    private var rate = 44100.0, plain = false, apart = true
    private var gain: Float = -1, want: Float = 1
    private var held: Float = 1                                          // how far it is turned down so that nothing goes over the top

    func set(_ bands: [Int]?, gain: Float) { wish.withLock { $0.bands = bands; $0.gain = gain; $0.serial += 1 } }

    static func mix(for track: AVAssetTrack, _ tone: ToneTap) -> AVAudioMix? {
        var calls = MTAudioProcessingTapCallbacks(version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: Unmanaged.passRetained(tone).toOpaque(),
            init: { _, info, storage in storage.pointee = info },
            finalize: { tap in Unmanaged<ToneTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, _, format in Unmanaged<ToneTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().prepare(format.pointee) },
            unprepare: nil,
            process: { tap, frames, _, list, got, flags in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, list, flags, nil, got) == noErr else { return }
                Unmanaged<ToneTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().work(UnsafeMutableAudioBufferListPointer(list), got.pointee, fresh: flags.pointee & kMTAudioProcessingTapFlag_StartOfStream != 0)
            })
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &calls, kMTAudioProcessingTapCreationFlag_PreEffects, &tap) == noErr, let tap else { return nil }
        let p = AVMutableAudioMixInputParameters(track: track), mix = AVMutableAudioMix()
        p.audioTapProcessor = tap
        mix.inputParameters = [p]
        return mix
    }

    private func prepare(_ f: AudioStreamBasicDescription) {
        rate = f.mSampleRate; serial = -1
        plain = f.mFormatID == kAudioFormatLinearPCM && f.mFormatFlags & kAudioFormatFlagIsFloat != 0 && f.mBitsPerChannel == 32
        apart = f.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
    }

    private func work(_ list: UnsafeMutableAudioBufferListPointer, _ frames: CMItemCount, fresh: Bool) {
        guard plain, frames > 0 else { return }
        if let w = wish.withLockIfAvailable({ $0 }), w.serial != serial {
            if serial < 0 || w.bands != bands { bands = w.bands; filters = w.bands.map { Equaliser.filters($0, rate: rate) } ?? [] }
            serial = w.serial; want = w.gain
            if gain < 0 { gain = want }                                  // the first of it: nothing to come from
        }
        if fresh { for i in memory.indices { memory[i] = 0 } }
        var c = 0, top: Float = 0
        memory.withUnsafeMutableBufferPointer { m in
            for b in list {
                guard let data = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let across = apart ? 1 : Int(b.mNumberChannels), n = min(frames, Int(b.mDataByteSize) / 4 / across)
                for k in 0..<across {
                    guard c < 8 else { break }                           // more than eight channels: the rest goes out as it is
                    for (i, f) in filters.enumerated() {
                        var z1 = m[(c * 8 + i) * 2], z2 = m[(c * 8 + i) * 2 + 1], p = data + k
                        for _ in 0..<n {
                            let x = Double(p.pointee), y = f.b0 * x + z1
                            z1 = f.b1 * x - f.a1 * y + z2; z2 = f.b2 * x - f.a2 * y
                            p.pointee = Float(y); p += across
                        }
                        m[(c * 8 + i) * 2] = z1.isFinite && abs(z1) > 1e-15 ? z1 : 0; m[(c * 8 + i) * 2 + 1] = z2.isFinite && abs(z2) > 1e-15 ? z2 : 0
                    }
                    var peak: Float = 0
                    vDSP_maxmgv(data + k, across, &peak, vDSP_Length(n)); top = max(top, peak)
                    c += 1
                }
            }
        }
        // What the filters have pushed over the top is not cut off: the whole song is turned down at once as far as it takes, and comes back very slowly.
        let before = gain * held, loudest = top * max(gain, want), least = loudest > 0.98 ? 0.98 / loudest : 1
        held = min(least, held * Float(pow(10, 0.6 / 20 * Double(frames) / rate)))
        let after = want * held
        gain = want
        guard before != 1 || after != 1 else { return }
        let quick = Int(rate * 0.01)                                     // a new loudness is reached in a hundredth of a second when it must be, else over the whole stretch
        for b in list {
            guard let data = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let across = apart ? 1 : Int(b.mNumberChannels), n = min(frames, Int(b.mDataByteSize) / 4 / across), way = max(1, after < before * 0.8 ? min(n, quick) : n)
            for k in 0..<across {
                var from = before, step = (after - before) / Float(way), to = after, high: Float = 1, low: Float = -1
                vDSP_vrampmul(data + k, across, &from, &step, data + k, across, vDSP_Length(way))
                if way < n { vDSP_vsmul(data + k + way * across, across, &to, data + k + way * across, across, vDSP_Length(n - way)) }
                vDSP_vclip(data + k, across, &low, &high, data + k, across, vDSP_Length(n))
            }
        }
    }
}

// ---------- How loud a song is ----------

/// Loudness as broadcasters measure it (ITU-R BS.1770: heard as an ear hears it, quiet stretches left out), and the highest point.
struct Loudness: Codable, Sendable {
    var level: Float                     // LUFS
    var peak: Float                      // 1 is as high as a file can go
    static let aim: Float = -16          // where every song is brought to

    /// By how many decibels a song is to be changed. Louder only as far as its highest point allows.
    var change: Float {
        let d = Self.aim - level
        if d <= 0 { return max(-20, d) }
        let up = min(d, 12, max(0, -1 - 20 * log10(max(1e-4, peak))))
        return up < 1 ? 0 : up                                           // nobody hears less than that, and it is not worth the work
    }
    /// Of an album's songs together: they keep the difference there is between them.
    static func together(_ all: [(Loudness, Double)]) -> Loudness? {
        let long = all.reduce(0) { $0 + $1.1 }
        guard long > 0 else { return nil }
        let e = all.reduce(0.0) { $0 + pow(10, Double($1.0.level) / 10) * $1.1 } / long
        return Loudness(level: Float(10 * log10(max(1e-10, e))), peak: all.map(\.0.peak).max() ?? 1)
    }

    /// The whole song is read once. A few tenths of a second for one of four minutes.
    static func measure(_ url: URL) async -> Loudness? {
        let asset = AVURLAsset.song(url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first, let reader = try? AVAssetReader(asset: asset) else { return nil }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 2, AVSampleRateKey: 48000])
        out.alwaysCopiesSampleData = false
        reader.add(out)
        guard reader.startReading() else { return nil }
        let k = [1.53512485958697, -2.69169618940638, 1.19839281085285, -1.69065929318241, 0.73248077421585, 1, -2, 1, -1.99004745483398, 0.99007225036621]          // the ear, at 48000
        guard var left = vDSP.Biquad(coefficients: k, channelCount: 1, sectionCount: 2, ofType: Float.self), var right = vDSP.Biquad(coefficients: k, channelCount: 1, sectionCount: 2, ofType: Float.self) else { return nil }
        let tenth = 4800
        var tenths: [Float] = [], rest: [Float] = [], peak: Float = 0
        while let s = out.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); return nil }
            guard let block = CMSampleBufferGetDataBuffer(s) else { continue }
            let bytes = CMBlockBufferGetDataLength(block), at = rest.count
            rest.append(contentsOf: repeatElement(0, count: bytes / 4))
            rest.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: $0.baseAddress! + at * 4) }
            var start = 0
            while rest.count - start >= tenth * 2 {
                let (l, r): ([Float], [Float]) = rest.withUnsafeBufferPointer { p in
                    var l = [Float](repeating: 0, count: tenth), r = l, one: Float = 1, m: Float = 0
                    vDSP_vsmul(p.baseAddress! + start, 2, &one, &l, 1, vDSP_Length(tenth)); vDSP_vsmul(p.baseAddress! + start + 1, 2, &one, &r, 1, vDSP_Length(tenth))
                    vDSP_maxmgv(p.baseAddress! + start, 1, &m, vDSP_Length(tenth * 2)); peak = max(peak, m)
                    return (l, r)
                }
                tenths.append(vDSP.meanSquare(left.apply(input: l)) + vDSP.meanSquare(right.apply(input: r)))
                start += tenth * 2
            }
            rest.removeFirst(start)
        }
        guard reader.status == .completed, tenths.count >= 4 else { return nil }
        let blocks = (0...tenths.count - 4).map { (tenths[$0] + tenths[$0 + 1] + tenths[$0 + 2] + tenths[$0 + 3]) / 4 }
        func loud(_ e: Float) -> Float { -0.691 + 10 * log10(max(1e-12, e)) }
        func mean(_ x: [Float]) -> Float { x.reduce(0, +) / Float(max(1, x.count)) }
        let heard = blocks.filter { loud($0) > -70 }
        guard !heard.isEmpty else { return nil }
        let gate = loud(mean(heard)) - 10
        return Loudness(level: loud(mean(heard.filter { loud($0) > gate })), peak: peak)
    }
}

/// Every song as loud as the next. A song is measured once, a little before it is needed, and that is kept.
@MainActor @Observable
final class EvenVolume {
    static let shared = EvenVolume()
    private(set) var on = UserDefaults.standard.bool(forKey: "evenVolume")
    @ObservationIgnored private var known: [String: Loudness] = [:]
    @ObservationIgnored private var tried: Set<String> = []              // of this run: could not be read
    @ObservationIgnored private var read = false
    @ObservationIgnored private var work: Task<Void, Never>?
    nonisolated private static let file = Library.dataDir.appending(path: "loudness.plist")
    private static let writer = DispatchQueue(label: "cadence.loudness", qos: .utility)

    func turn(_ o: Bool) {
        on = o
        if !Trial.on { UserDefaults.standard.set(o, forKey: "evenVolume") }
        if !o { work?.cancel() }
        Player.shared.retune(measuring: o)
    }

    private func name(_ t: Track) -> String { "\(t.id)|\(t.size)|\(Int(t.mtime))" }
    func of(_ t: Track) -> Loudness? {
        if !read { read = true; known = (try? Data(contentsOf: Self.file)).flatMap { try? PropertyListDecoder().decode([String: Loudness].self, from: $0) } ?? [:] }
        return known[name(t)]
    }

    /// By how much `t` is to be changed, in decibels; nil: not known yet. An album played from front to back keeps the difference between its songs.
    func change(_ t: Track, album: [Track]?) -> Float? {
        guard on else { return 0 }
        guard let one = of(t) else { return tried.contains(name(t)) ? 0 : nil }
        if let album, album.count > 1, album.contains(t) {
            let all = album.compactMap { s in of(s).map { ($0, s.duration) } }
            if all.count == album.filter({ !tried.contains(name($0)) }).count, let l = Loudness.together(all) { return l.change }
        }
        return one.change
    }

    /// These are needed next, the first of them soonest. `done` after each that was not known.
    func ready(_ tracks: [Track], done: @escaping (Track) -> Void) {
        work?.cancel()
        guard on else { return }
        let missing = tracks.filter { of($0) == nil && !tried.contains(name($0)) && $0.duration < 3 * 3600 }
        guard !missing.isEmpty else { return }
        work = Task {
            for (i, t) in missing.enumerated() {
                guard !Task.isCancelled, let url = t.url else { continue }
                let l = await Task.detached(priority: i == 0 ? .userInitiated : .utility) { await Loudness.measure(url) }.value
                if let l { known[name(t)] = l } else { tried.insert(name(t)) }
                done(t)
            }
            save()
        }
    }
    private func save() {
        let known = known
        Self.writer.async { if let d = try? PropertyListEncoder.binary.encode(known) { try? d.write(to: Self.file, options: .atomic) } }
    }
    /// The library is another one: nothing is kept of songs that are not in it.
    func keep(_ all: [Track]) {
        guard let first = all.first else { return }
        _ = of(first)
        let names = Set(all.map(name)), n = known.count
        known = known.filter { names.contains($0.key) }
        if known.count != n { save() }
    }
}
