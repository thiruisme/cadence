// The loudness outline of a song: WAVE_N values, 0-255.
//
// A file is not decoded whole: WAVE_N short stretches spread over it are read (a seek and a couple
// of thousand samples each), which takes a few tens of milliseconds. A Music library item cannot be
// opened that way, so it is decoded once with an asset reader. Either way the outline is saved, so
// a song is only ever measured once.

import AVFoundation
import Accelerate
import CryptoKit

let WAVE_N = 200

actor WaveformStore {
    static let shared = WaveformStore()
    private var memory: [String: [UInt8]] = [:]              // by the file's name here, which another version of the same song does not share
    private var running: [String: Task<[UInt8]?, Never>] = [:]
    private let dir: URL = {
        let d = URL.cachesDirectory.appending(path: "waves")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    func peaks(for t: Track) async -> [UInt8]? {
        let name = Self.fileName(t)
        if let hit = memory[name] { return hit.count == WAVE_N ? hit : nil }
        if let task = running[name] { return await task.value }
        let file = dir.appending(path: name)
        if t.isServed, t.file == nil, !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) { return nil }          // not all here yet: asked again when it is
        let task = Task.detached(priority: .utility) { () -> [UInt8]? in
            if let d = try? Data(contentsOf: file), d.count == WAVE_N { return [UInt8](d) }
            let began = ContinuousClock.now
            let v = t.isFile || t.isServed ? Self.sample(t) : await Self.decode(t)
            log.info("waveform of \(t.title): \(v == nil ? "not readable" : "measured") in \((ContinuousClock.now - began).ms) ms")
            if let v { try? Data(v).write(to: file, options: .atomic) }
            return v
        }
        running[name] = task
        let v = await task.value
        running[name] = nil
        if memory.count > 80 { memory.removeAll() }
        memory[name] = v ?? []                                   // empty: tried, not readable; do not try again this run
        return v
    }

    func keep(_ names: Set<String>) { Tidy.keep(names, in: dir) }

    static func fileName(_ t: Track) -> String {
        let digest = SHA256.hash(data: Data("2|\(t.id)|\(t.size)|\(Int(t.mtime))|\(WAVE_N)".utf8))         // the number in front goes up when it is measured another way
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private static func normalise(_ level: [Float]) -> [UInt8]? {
        guard let top = level.max(), top > 0 else { return nil }
        return level.map { UInt8(min(255, 255 * ($0 / top).squareRoot())) }      // square root: quiet parts stay visible
    }

    /// WAVE_N short stretches of a file.
    private static func sample(_ t: Track) -> [UInt8]? {
        guard let url = t.file, let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let frames: AVAudioFrameCount = 2048
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { return nil }
        var level = [Float](repeating: 0, count: WAVE_N)
        for i in 0..<WAVE_N {
            file.framePosition = file.length * Int64(i) / Int64(WAVE_N)
            buffer.frameLength = 0
            guard (try? file.read(into: buffer, frameCount: frames)) != nil, buffer.frameLength > 0, let data = buffer.floatChannelData else { continue }
            var power: Float = 0                                    // of the louder side: a voice may be on one only
            for c in 0..<Int(buffer.format.channelCount) { var p: Float = 0; vDSP_measqv(data[c], 1, &p, vDSP_Length(buffer.frameLength)); power = max(power, p) }
            level[i] = power.squareRoot()
        }
        return normalise(level)
    }

    /// A Music library item, decoded from start to end.
    private static func decode(_ t: Track) async -> [UInt8]? {
        guard let url = t.url else { return nil }
        let asset = AVURLAsset.song(url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first, let reader = try? AVAssetReader(asset: asset),
              let total = try? await asset.load(.duration), total.seconds > 0 else { return nil }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
                                       AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 1, AVSampleRateKey: 11025]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { return nil }
        let perBar = max(1, Int(total.seconds * 11025) / WAVE_N)
        var sums = [Double](repeating: 0, count: WAVE_N), counts = [Int](repeating: 0, count: WAVE_N)
        var index = 0
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var bytes = [Int16](repeating: 0, count: length / 2)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &bytes)
            for s in bytes {
                let bar = min(WAVE_N - 1, index / perBar)
                sums[bar] += Double(s) * Double(s); counts[bar] += 1; index += 1
            }
        }
        guard reader.status == .completed else { return nil }          // broken off: not something to keep
        return normalise(zip(sums, counts).map { $1 > 0 ? Float(($0 / Double($1)).squareRoot()) : 0 })
    }
}
