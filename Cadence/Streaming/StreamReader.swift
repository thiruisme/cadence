// StreamReader — a song that is still on its way, as sound, for an engine that must never be kept waiting.
//
// `SongFile` reads the bytes and may have to wait for them; so it works on a queue of its own and stays a few seconds ahead. Whoever
// wants the sound takes what is there, is told when there is nothing yet, and is called when there is again.

import AVFoundation
import Accelerate
import os

/// The bytes of a song for one reader: from the file that is filling, or from the finished one.
final class SongBytes: ByteSource, @unchecked Sendable {
    private let file: StreamFile?, fd: Int32, url: URL?, long: Int64, sort: String, stop = Stop()
    init(_ f: StreamFile) { file = f; fd = -1; url = nil; long = 0; sort = "" }
    init?(_ u: URL) {
        fd = open(u.path(percentEncoded: false), O_RDONLY); guard fd >= 0 else { return nil }
        file = nil; url = u; long = lseek(fd, 0, SEEK_END); sort = u.pathExtension
    }
    deinit { stop.off(); if fd >= 0 { close(fd) } }

    /// What it is and how long is only known once its first bytes are here.
    private func look() { if let file, file.type.isEmpty { var b = [UInt8](repeating: 0, count: 64); _ = file.read(0, 64, into: &b, stop) } }
    var size: Int64 { guard let file else { return long }; look(); return file.length }
    var kind: String { guard let file else { return sort }; look(); return file.type }
    var whole: URL? { url }
    func has(_ r: Range<Int64>) -> Bool { file?.has(r) ?? true }
    func cancel() { stop.off() }
    func read(_ to: UnsafeMutableRawPointer, at: Int64, count: Int) throws -> Int {
        guard let file else { let n = pread(fd, to, count, off_t(at)); if n < 0 { throw StreamError.gone }; return n }
        guard let n = file.read(at, count, into: to, stop) else { throw stop.isOff ? CancellationError() : file.fault ?? StreamError.gone }
        return n
    }
}

/// Reads a song from any place in it, as two voices. `more` is called when it is known what it is, when there is something again after there was nothing, and at its end.
final class StreamReader: @unchecked Sendable {
    enum State { case opening, flowing, waiting, over, broken }
    private struct Told { var rate = 0.0, length = 0.0, all = false, bad = false, off = false, dry = true }
    private let gate = NSCondition(), more: @Sendable () -> Void, bytes: SongBytes
    private var told = Told(), ready: [AVAudioPCMBuffer] = [], taken = 0
    private static let seconds = 0.2, ahead = 40                             // eight seconds

    /// `length`: how long the song is said to be.
    init(_ b: SongBytes, at from: Double, length: Double, more m: @escaping @Sendable () -> Void) {
        bytes = b; more = m
        DispatchQueue(label: "cadence.stream.read", qos: .userInitiated).async { [weak self] in
            do {
                let f = try SongFile(b, seconds: length), rate = f.processingFormat.sampleRate, long = Double(f.length) / rate
                guard f.length > 0 else { self?.end(bad: true); return }
                // To its very end is not a place to begin at.
                if from > 0 { f.framePosition = Int64(min(from, max(0, long - 0.05)) * rate) }
                guard self?.open(rate, long) == true else { return }
                while true {
                    guard let p = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(rate * Self.seconds)) else { self?.end(bad: true); return }
                    do { try f.read(into: p) } catch let e as SongFile.Trouble { log.info("stream reader: \(e.description, privacy: .public)"); self?.end(bad: false); return }          // a damaged place ends the song, as it does in a file
                    guard p.frameLength > 0 else { self?.end(bad: false); return }
                    guard let me = self, me.put(p) else { return }
                }
            } catch { if !(error is CancellationError) { let e = error as NSError; log.info("stream reader: \(e.domain, privacy: .public) \(e.code)") }; self?.end(bad: true) }
        }
    }
    /// Nothing more of it is wanted.
    func close() { bytes.cancel(); gate.withLock { told.off = true; gate.broadcast() } }
    deinit { bytes.cancel() }

    private func open(_ r: Double, _ l: Double) -> Bool { let ok = gate.withLock { told.rate = r; told.length = l; return !told.off }; if ok { more() }; return ok }
    private func put(_ p: AVAudioPCMBuffer) -> Bool {
        gate.lock()
        ready.append(p)
        let call = told.dry; told.dry = false
        gate.unlock()
        if call { more() }
        gate.lock(); defer { gate.unlock() }
        while ready.count >= Self.ahead, !told.off { gate.wait(until: Date(timeIntervalSinceNow: 1)) }
        return !told.off
    }
    private func end(bad: Bool) { let call = gate.withLock { told.all = true; told.bad = bad; return !told.off }; if call { more() } }

    var rate: Double { gate.withLock { told.rate } }
    var length: Double { gate.withLock { told.length } }
    var state: State { gate.withLock { !ready.isEmpty ? .flowing : told.all ? (told.bad ? .broken : .over) : told.rate == 0 ? .opening : .waiting } }
    /// It has been read to its end, or as far as it can be.
    var isAll: Bool { gate.withLock { told.all } }
    /// How many seconds lie ready.
    var stock: Double { gate.withLock { Double(ready.reduce(0) { $0 + Int($1.frameLength) } - taken) / max(1, told.rate) } }

    /// Hands over up to so many samples of each voice, in stretches. Returns how many; for none see `state`.
    func take(_ most: Int, _ to: (_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>, Int) -> Void) -> Int {
        var done = 0
        while done < most {
            guard let p = gate.withLock({ () -> AVAudioPCMBuffer? in if ready.isEmpty { told.dry = !told.all }; return ready.first }) else { break }
            Self.two(p, taken == 0)
            let k = min(Int(p.frameLength) - taken, most - done), c = p.floatChannelData!
            to(c[0] + taken, c[p.format.channelCount > 1 ? 1 : 0] + taken, k)
            taken += k; done += k
            if taken == Int(p.frameLength) { gate.withLock { ready.removeFirst(); taken = 0; gate.broadcast() } }
        }
        return done
    }
    /// A song with more voices is brought to two: the middle and the ones behind go to either side.
    private static func two(_ p: AVAudioPCMBuffer, _ first: Bool) {
        let n = Int(p.format.channelCount); guard first, n > 2, let c = p.floatChannelData else { return }
        let len = vDSP_Length(p.frameLength); var some: Float = 0.7071
        func add(_ from: Int, _ to: Int) { if from < n { vDSP_vsma(c[from], 1, &some, c[to], 1, c[to], 1, len) } }
        add(2, 0); add(2, 1); if n == 4 { add(3, 0); add(3, 1) } else { add(4, 0); add(5, 1); add(6, 0); add(7, 1) }          // the fourth of six is the low one: it is left out
        var less: Float = n >= 6 ? 0.4142 : 0.5858
        vDSP_vsmul(c[0], 1, &less, c[0], 1, len); vDSP_vsmul(c[1], 1, &less, c[1], 1, len)
    }
}
