// Tone — how loud a song is made when Crescendo is off, and how loud songs are.
//
// Most of the time none of this is in the way of the sound. A song that is too loud is only turned down, which the player does by
// itself. Only when a quiet song has to be made louder does its sound go through the few lines of arithmetic in `ToneTap`: that keeps
// the app awake while it plays, so it is taken out again as soon as nobody needs it. With Crescendo on, the deck does all of this.

import AVFoundation
import Accelerate
import MediaToolbox
import Observation
import os

// ---------- In the way of the sound ----------

/// What is done to one song's sound on its way out. The settings come from the main thread, the sound on one that must never wait.
final class ToneTap: @unchecked Sendable {
    private struct Wish { var gain: Float = 1, serial = 0 }
    private let wish = OSAllocatedUnfairLock(initialState: Wish())
    // From here on only for the thread the sound is on.
    private var serial = -1
    private var rate = 44100.0, plain = false, apart = true
    private var gain: Float = -1, want: Float = 1
    private var held: Float = 1                                          // how far it is turned down so that nothing goes over the top

    func set(gain: Float) { wish.withLock { $0.gain = gain; $0.serial += 1 } }

    static func mix(for track: AVAssetTrack, _ tone: ToneTap) -> AVAudioMix? {
        var calls = MTAudioProcessingTapCallbacks(version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: Unmanaged.passRetained(tone).toOpaque(),
            init: { _, info, storage in storage.pointee = info },
            finalize: { tap in Unmanaged<ToneTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, _, format in Unmanaged<ToneTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().prepare(format.pointee) },
            unprepare: nil,
            process: { tap, frames, _, list, got, flags in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, list, flags, nil, got) == noErr else { return }
                Unmanaged<ToneTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().work(UnsafeMutableAudioBufferListPointer(list), got.pointee)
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

    private func work(_ list: UnsafeMutableAudioBufferListPointer, _ frames: CMItemCount) {
        guard plain, frames > 0 else { return }
        if let w = wish.withLockIfAvailable({ $0 }), w.serial != serial {
            serial = w.serial; want = w.gain
            if gain < 0 { gain = want }                                  // the first of it: nothing to come from
        }
        var top: Float = 0
        for b in list {
            guard let data = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
            var peak: Float = 0
            vDSP_maxmgv(data, 1, &peak, vDSP_Length(min(frames * (apart ? 1 : Int(b.mNumberChannels)), Int(b.mDataByteSize) / 4))); top = max(top, peak)
        }
        // What goes over the top is not cut off: the whole song is turned down at once as far as it takes, and comes back very slowly.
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
            let bytes = CMBlockBufferGetDataLength(block) & ~3, at = rest.count
            guard bytes > 0 else { continue }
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
        if let l = known[name(t)] { return l }
        // A server may have measured it: how far it is from -18.
        if let (a, s) = t.served, let r = StreamDesk.shared.song(a, s), let g = r.gain { return Loudness(level: -18 - g, peak: r.peak ?? 1) }
        return nil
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
                guard !Task.isCancelled, let url = t.file else { continue }          // one that is still coming is measured when it has come
                let one = Task.detached(priority: i == 0 ? .userInitiated : .utility) { await Loudness.measure(url) }
                let l = await withTaskCancellationHandler { await one.value } onCancel: { one.cancel() }
                if l == nil, Task.isCancelled { break }          // broken off: that says nothing of the song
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
