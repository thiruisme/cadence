// Deck — plays songs through Crescendo. With Crescendo off none of this is made, and Apple's own player (AVPlayer) does everything.
//
//   file ─► reader ─► ring ─► the sound's thread: loudness, Crescendo ─► the device
//
// Songs are read ahead into a ring of a few seconds, one straight after the other, so there is nothing between them. They are worked
// on only as they leave it: what is changed in the equaliser is heard at once. Each song goes out at its own sample rate when the
// device takes it; the system is asked for that rate before the song starts, and what it really gives is told to whoever wants to know.
//
// What is done here is done on one queue, `line`. The sound's own thread never waits for it.

import AVFoundation
import Synchronization
import os

/// A song on its way to be played. The number tells it from the same song played another time.
struct Cue: Sendable, Equatable { let serial: Int, url: URL; var gain: Double = 1 }

final class Deck: @unchecked Sendable {
    /// `landed` gives back the number of the wish it answers; the others name a song by its cue.
    enum Word: Sendable { case length(Int, Double, rate: Double), landed(Int), began(Int), ended(Int), failed(Int), moved, stuck }
    private let line = DispatchQueue(label: "cadence.deck", qos: .userInitiated), aside = DispatchQueue(label: "cadence.deck.near", qos: .utility), say: @Sendable (Word) -> Void
    private let out = Outlet()
    private var engine: AVAudioEngine?, node: AVAudioSourceNode?, rate = 0.0
    private var reader: SongReader?, next: Cue?, reading: Cue?, on = false, waiting = false, resting = 0, files: [SongFile] = []
    private let asked = Atomic<Int>(0)
    private var bands: [Band] = [], level = 0.0
    private let silent: Bool
    nonisolated(unsafe) private var watching: [NSObjectProtocol] = []

    init(silent: Bool, say: @escaping @Sendable (Word) -> Void) {
        self.silent = silent; self.say = say
        watching.append(NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil) { [weak self] n in
            guard let self else { return }
            let e = (n.object as AnyObject?).map(ObjectIdentifier.init)
            line.async { if let mine = self.engine, e == ObjectIdentifier(mine), !mine.isRunning { self.afresh() } }
        })
        #if os(iOS)
        watching.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil) { [weak self] n in
            // Pulled out: not one more sample goes to the loudspeaker.
            if n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { self?.out.open.store(false, ordering: .relaxed) }
            guard let self else { return }
            line.async { self.measure() }
        })
        #endif
    }
    deinit { for o in watching { NotificationCenter.default.removeObserver(o) }; engine?.stop() }

    // ---------- What is wanted ----------

    // Of several places asked for in one go only the last is gone to.
    func play(_ c: Cue, from s: Double, wish n: Int, running: Bool) {
        asked.store(n, ordering: .relaxed)
        line.async { guard self.asked.load(ordering: .relaxed) == n else { return }; self.on = running; self.next = nil; if !running { self.rest() }; if self.start(c, s) { self.say(.landed(n)) } }
    }
    func run() { line.async { self.on = true; self.go() } }
    func hold() { line.async { self.on = false; self.rest() } }
    /// Another place in the song that sounds.
    func seek(_ s: Double, wish n: Int) {
        asked.store(n, ordering: .relaxed)
        line.async {
            guard self.asked.load(ordering: .relaxed) == n, let c = self.out.now ?? self.reading else { return }
            if self.reading != c, let r = self.reading { self.next = r }
            if self.start(c, s) { self.say(.landed(n)) }
        }
    }
    /// Files that may be wanted soon are looked into ahead of time.
    func near(_ urls: [URL]) {
        aside.async {
            let known = self.line.sync { Set(self.files.map(\.url)) }
            for u in urls where !known.contains(u) { if let f = SongFile(u) { self.line.async { self.keep(f) } } }
        }
    }
    /// What comes after this song. It can still be another when it has been read already: then the ring is filled again from here.
    func follow(_ c: Cue?) {
        line.async {
            if let r = self.reading, let n = self.out.now, r.serial != n.serial {
                if r.serial == c?.serial { return }
                let s = self.out.time; self.next = c; _ = self.start(n, s)
            } else { self.next = c; self.fill() }
        }
    }
    func gain(_ g: Double, for serial: Int) { line.async { if self.next?.serial == serial { self.next?.gain = g }; self.out.gain(g, serial) } }
    /// How the sound is made.
    func shape(_ b: [Band], level l: Double) { line.async { self.bands = b; self.level = l; self.reshape() } }
    /// 1 is as it is; goes softly to any other.
    var volume: Double { get { out.volume.load(ordering: .relaxed) } set { out.volume.store(newValue, ordering: .relaxed) } }
    /// Seconds into the song that is heard.
    var time: Double { out.time }
    /// It is really sounding.
    var sounding: Bool { out.sounding }
    /// Nothing more of it: the engine and all it holds.
    func close() { line.async { self.on = false; self.reader = nil; self.reading = nil; self.next = nil; self.engine?.stop(); self.engine = nil; self.node = nil; self.rate = 0; self.out.put(nil) } }
    /// For the tests: what goes out, before it is made silent.
    func listen(_ f: (@Sendable (UnsafePointer<Float>, Int) -> Void)?) { line.async { self.out.ear = f } }

    // ---------- How it is done ----------

    private func reshape() { if rate > 0 { out.core?.set(SoundPlan(bands, level: level, rate: rate)) } }

    private func start(_ c: Cue, _ s: Double) -> Bool {
        guard let r = open(c, at: s) else { reader = nil; reading = nil; out.put(nil); say(.failed(c.serial)); return false }
        say(.length(c.serial, r.length, rate: r.rate))
        if r.rate != rate || engine == nil { build(r.rate) }
        let ring = Ring(rate: rate, first: c, from: s)
        reader = r; reading = c; pour(ring, 0.25)
        out.put(ring)
        if on { go() } else { fill() }
        return true
    }

    /// The engine for one sample rate. The device is asked to run at the same one, so that nobody has to work the song over again on its way out.
    private func build(_ r: Double) {
        engine?.stop()
        rate = r
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        if session.preferredSampleRate != r { try? session.setPreferredSampleRate(r) }
        #endif
        let e = AVAudioEngine(), f = AVAudioFormat(standardFormatWithSampleRate: r, channels: 2)!
        let core = Crescendo(rate: r, channels: 2)
        core.set(SoundPlan(bands, level: level, rate: r))
        out.fit(core)
        let out = out, mute = silent
        let n = AVAudioSourceNode(format: f) { silence, when, frames, list in out.pull(Int(frames), when.pointee, UnsafeMutableAudioBufferListPointer(list), silence, mute); return noErr }
        e.attach(n); e.connect(n, to: e.mainMixerNode, format: f)
        e.prepare()
        engine = e; node = n
    }
    /// The engine has stopped by itself: another device, or another rate. All is made ready where it was. Whether it goes on is not for the deck to say: the headphones may have been pulled out.
    private func afresh() {
        guard let c = out.now ?? reading else { engine = nil; rate = 0; return }
        let s = out.time
        if reading != c, let r = reading { next = r }
        engine = nil; rate = 0; on = false
        out.open.store(false, ordering: .relaxed)
        if start(c, s) { say(.moved) }
    }

    private func go() {
        resting += 1
        if engine == nil, let c = out.now ?? reading { if reading != c, let r = reading { next = r }; let s = out.time; rate = 0; _ = start(c, s); return }
        guard reading != nil || out.ring != nil, let e = engine else { return }
        out.open.store(true, ordering: .relaxed)
        if !e.isRunning { do { try e.start() } catch { log.error("deck: \(error.localizedDescription)"); engine = nil; rate = 0; on = false; say(.stuck); return } }
        measure()
        fill()
    }
    /// How far the ear is behind: a wireless one by a good part of a second.
    private func measure() {
        #if os(iOS)
        out.lag.store(AVAudioSession.sharedInstance().outputLatency, ordering: .relaxed)
        #else
        if let e = engine { out.lag.store(e.outputNode.presentationLatency, ordering: .relaxed) }
        #endif
    }
    /// Down within a hundredth of a second, and a little later the engine is put to rest.
    private func rest() {
        out.open.store(false, ordering: .relaxed)
        resting += 1; let r = resting
        line.asyncAfter(deadline: .now() + 0.12) { if self.resting == r, !self.on { self.engine?.pause() } }
    }

    /// The ring is kept full. This looks again in a second, or sooner if a song begins or ends before that.
    private func fill() {
        guard let ring = out.ring else { return }
        pour(ring, 1.5)
        if let c = ring.passed(out.heard) { say(.began(c.serial)) }
        if reader == nil, ring.drained, let last = reading {
            if let n = next { next = nil; if start(n, 0) { say(.began(n.serial)) } }
            else { reading = nil; on = false; rest(); say(.ended(last.serial)) }
            return
        }
        guard on, !waiting else { return }
        waiting = true
        let event = min(ring.coming(out.heard) ?? .infinity, reader == nil ? ring.left(out.heard) : .infinity)
        line.asyncAfter(deadline: .now() + max(0.01, min(1, event + 0.005))) { self.waiting = false; if self.on { self.fill() } }
    }

    private func pour(_ ring: Ring, _ seconds: Double) {
        var room = min(ring.room, Int(seconds * rate))
        while room > 4096 {
            if reader == nil {
                // The next song goes right behind the last sample of this one. One of another rate waits until this one has been heard.
                guard !ring.closed, reading != nil, let n = next else { return }
                guard let r = open(n, at: 0) else { next = nil; ring.close(); say(.failed(n.serial)); return }
                guard r.rate == rate else { ring.close(); return }
                next = nil; reader = r; reading = n; ring.join(n); say(.length(n.serial, r.length, rate: r.rate))
            }
            let got = reader!.read(into: ring, most: room)
            if got > 0 { room -= got } else { reader = nil; if next == nil { return } }
        }
    }

    /// A file is looked into once; going to another place in it is then a matter of milliseconds.
    private func open(_ c: Cue, at s: Double) -> SongReader? {
        let f = files.first { $0.url == c.url } ?? SongFile(c.url)
        guard let f else { return nil }
        keep(f)
        return SongReader(f, at: s)
    }
    private func keep(_ f: SongFile) { files.removeAll { $0.url == f.url }; files.append(f); if files.count > 8 { files.removeFirst() } }
}

// ---------- The ring ----------

/// A few seconds of sound on their way out, and which song they are of. Written by the deck, read by the sound's thread.
final class Ring: @unchecked Sendable {
    let left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, size: Int, rate: Double
    let written = Atomic<Int>(0), heard = Atomic<Int>(0)
    struct Join { var at: Int, cue: Cue, from: Double }
    fileprivate let joins: OSAllocatedUnfairLock<[Join]>
    private var told = 0
    private(set) var closed = false
    let clean: Bool                      // from the very beginning of a song: it is not faded in

    init(rate r: Double, first: Cue, from s: Double) {
        rate = r; size = Int(r * 3); clean = s == 0
        left = .allocate(capacity: size); right = .allocate(capacity: size)
        joins = .init(initialState: [Join(at: 0, cue: first, from: s)])
    }
    deinit { left.deallocate(); right.deallocate() }
    var room: Int { size - (written.load(ordering: .relaxed) - heard.load(ordering: .acquiring)) }
    var drained: Bool { heard.load(ordering: .acquiring) >= written.load(ordering: .relaxed) }
    func close() { closed = true }
    func join(_ c: Cue) { let at = written.load(ordering: .relaxed); joins.withLock { $0.append(Join(at: at, cue: c, from: 0)) } }
    func gain(_ g: Double, _ serial: Int) { joins.withLock { j in for i in j.indices where j[i].cue.serial == serial { j[i].cue.gain = g } } }
    func spot(_ at: Int) -> Join { joins.withLock { j in j.last { $0.at <= at } ?? j[0] } }
    /// A song that has begun by `at` and was not named yet.
    func passed(_ at: Int) -> Cue? {
        let all = joins.withLock { $0 }
        guard let i = all.lastIndex(where: { $0.at <= at }), i > told else { return nil }
        told = i; return all[i].cue
    }
    /// Seconds until the next song begins; until all there is has been heard.
    func coming(_ at: Int) -> Double? { joins.withLock { j in j.dropFirst(told + 1).first.map { Double($0.at - at) / rate } } }
    func left(_ at: Int) -> Double { Double(written.load(ordering: .relaxed) - at) / rate }
}

// ---------- The sound's own thread ----------

final class Outlet: @unchecked Sendable {
    private struct Hands { var ring: Ring?, core: Crescendo?, serial = 0 }
    private let hands = OSAllocatedUnfairLock(initialState: Hands())
    private var kept: [Ring] = [], cores: [Crescendo] = []               // nothing is let go on the sound's thread
    let open = Atomic<Bool>(false), volume = Atomic<Double>(1), lag = Atomic<Double>(0)
    var ear: (@Sendable (UnsafePointer<Float>, Int) -> Void)?
    // Where it is: this sample of the ring leaves the device at this moment.
    private struct Beat { var ring: ObjectIdentifier?, at = 0, host = 0.0, moving = false }
    private let beat = OSAllocatedUnfairLock(initialState: Beat())
    private var ringNow: Ring?, coreNow: Crescendo?, serial = -1, opened: Float = 0, loud: Float = -1

    var ring: Ring? { hands.withLock { $0.ring } }
    var core: Crescendo? { hands.withLock { $0.core } }
    func put(_ r: Ring?) { hands.withLock { $0.ring = r; $0.serial += 1; if let r { kept.append(r) }; if kept.count > 4 { kept.removeFirst(kept.count - 4) } } }
    func fit(_ c: Crescendo) { hands.withLock { $0.core = c; $0.ring = nil; $0.serial += 1; cores.append(c); if cores.count > 2 { cores.removeFirst() } } }
    func gain(_ g: Double, _ s: Int) { ring?.gain(g, s) }

    private static let tick: Double = { var t = mach_timebase_info_data_t(); mach_timebase_info(&t); return Double(t.numer) / Double(t.denom) / 1e9 }()
    private func place() -> (Ring, Int)? {
        guard let r = ring else { return nil }
        let b = beat.withLock { $0 }
        guard b.ring == ObjectIdentifier(r) else { return (r, 0) }
        let gone = b.moving ? Int((Double(mach_absolute_time()) * Self.tick - b.host - lag.load(ordering: .relaxed)) * r.rate) : 0
        return (r, max(0, min(r.heard.load(ordering: .relaxed), b.at + max(-3 * Int(r.rate), min(gone, Int(r.rate / 4))))))
    }
    var time: Double { guard let (r, at) = place() else { return 0 }; let j = r.spot(at); return j.from + Double(max(0, at - j.at)) / r.rate }
    var heard: Int { place()?.1 ?? 0 }
    var now: Cue? { place().map { $0.0.spot($0.1).cue } }
    var sounding: Bool { open.load(ordering: .relaxed) && beat.withLock { $0.moving } }

    /// Runs on the sound's thread: nothing here waits, and nothing is allocated.
    func pull(_ frames: Int, _ when: AudioTimeStamp, _ list: UnsafeMutableAudioBufferListPointer, _ silence: UnsafeMutablePointer<ObjCBool>, _ mute: Bool) {
        guard list.count > 1, let l = list[0].mData?.assumingMemoryBound(to: Float.self), let r = list[1].mData?.assumingMemoryBound(to: Float.self) else { return }
        var fresh = false
        if let h = hands.withLockIfAvailable({ $0 }), h.serial != serial { serial = h.serial; fresh = h.ring !== ringNow; if fresh, opened > 0 { ring(ringNow, l, r, frames, down: true, now: true) } else if fresh { zero(l, r, frames) }; ringNow = h.ring; coreNow = h.core }
        let want = open.load(ordering: .relaxed)
        if fresh {
            // The last of the old place has gone out, down to nothing; the new one comes in with the next stretch.
            opened = ringNow?.clean == true ? 1 : 0
        } else if want || opened > 0 {
            ring(ringNow, l, r, frames, down: !want)
        } else {
            zero(l, r, frames); silence.pointee = true
            if let n = ringNow { let at = max(0, n.heard.load(ordering: .relaxed) - (coreNow?.late ?? 0)); beat.withLockIfAvailable { $0 = Beat(ring: ObjectIdentifier(n), at: at, host: 0, moving: false) } }
            return
        }
        coreNow?.work(frames, across: 1) { $0 == 0 ? l : r }
        if let n = ringNow {
            let at = n.heard.load(ordering: .relaxed), late = coreNow?.late ?? 0
            let host = when.mFlags.contains(.hostTimeValid) ? Double(when.mHostTime) * Self.tick : Double(mach_absolute_time()) * Self.tick
            beat.withLockIfAvailable { $0 = Beat(ring: ObjectIdentifier(n), at: max(0, at - late), host: host + Double(frames) / n.rate, moving: want) }
        }
        ear?(l, frames)
        if mute { zero(l, r, frames) }
    }
    private func zero(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) { l.update(repeating: 0, count: n); r.update(repeating: 0, count: n) }

    /// Takes the next stretch out of a ring, opening or closing it over a hundredth of a second.
    private func ring(_ g: Ring?, _ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ frames: Int, down: Bool, now: Bool = false) {
        guard let g else { zero(l, r, frames); opened = 0; return }
        let at = g.heard.load(ordering: .relaxed), there = g.written.load(ordering: .acquiring) - at, step = max(Float(1 / (g.rate * 0.01)), now ? opened / Float(max(1, frames)) : 0), v = Float(volume.load(ordering: .relaxed))
        if loud < 0 { loud = v }
        let from = loud, way = (v - from) / Float(max(1, frames))
        let quiet = down ? min(frames, Int(opened / step) + 1) : frames, n = max(0, min(quiet, there))
        var o = opened
        for i in 0..<n {
            o = down ? max(0, o - step) : min(1, o + step)
            let k = (at + i) % g.size, s = o * o * (3 - 2 * o) * (from + way * Float(i))
            l[i] = g.left[k] * s; r[i] = g.right[k] * s
        }
        if n < frames { for i in n..<frames { l[i] = 0; r[i] = 0 } }
        opened = down && (now || n < quiet || o < 1e-4) ? 0 : o
        loud = v
        g.heard.store(at + n, ordering: .releasing)
        if let j = g.joins.withLockIfAvailable({ j in j.last { $0.at <= at + n } }) ?? nil, let c = coreNow { c.trim = j.cue.gain }
    }
}

// ---------- Reading ----------

/// What there is to know about a file before it is read.
final class SongFile: @unchecked Sendable {
    let url: URL, asset: AVURLAsset, track: AVAssetTrack, length: Double, rate: Double
    init?(_ u: URL) {
        let a = AVURLAsset.song(u), wait = DispatchSemaphore(value: 0)
        // Waited for on the deck's own queue, which has nothing better to do.
        nonisolated(unsafe) var got: (AVAssetTrack, Double, Double)?
        Task.detached(priority: .userInitiated) {
            defer { wait.signal() }
            guard let t = try? await a.loadTracks(withMediaType: .audio).first, let d = try? await a.load(.duration).seconds, let f = try? await t.load(.formatDescriptions).first,
                  let r = f.audioStreamBasicDescription?.mSampleRate, r > 0, d.isFinite else { return }
            got = (t, d, r)
        }
        guard wait.wait(timeout: .now() + 8) == .success, let (t, d, r) = got else { return nil }
        url = u; asset = a; track = t; length = d; rate = min(r, 192_000)
    }
}

/// Reads a song from any place in it, as AVFoundation reads it for its own player: the padding at either end of a compressed file is left out.
final class SongReader {
    let rate: Double, length: Double
    private let reader: AVAssetReader, track: AVAssetReaderTrackOutput
    private var rest: CMSampleBuffer?, taken = 0

    init?(_ f: SongFile, at s: Double) {
        guard let a = try? AVAssetReader(asset: f.asset) else { return nil }
        rate = f.rate; length = f.length; reader = a
        track = AVAssetReaderTrackOutput(track: f.track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 2, AVSampleRateKey: rate])
        track.alwaysCopiesSampleData = false
        guard a.canAdd(track) else { return nil }
        a.add(track)
        if s > 0 { a.timeRange = CMTimeRange(start: CMTime(seconds: min(s, max(0, length - 0.05)), preferredTimescale: 14_112_000), end: .positiveInfinity) }
        guard a.startReading() else { return nil }
    }
    deinit { reader.cancelReading() }

    /// How many samples have gone into the ring; none: that was all.
    func read(into ring: Ring, most: Int) -> Int {
        var done = 0
        while done < most {
            if rest == nil { rest = track.copyNextSampleBuffer(); taken = 0 }
            guard let s = rest else { return done }
            guard let block = CMSampleBufferGetDataBuffer(s) else { rest = nil; continue }
            let there = CMBlockBufferGetDataLength(block) / 8 - taken
            guard there > 0 else { rest = nil; continue }
            var size = 0, p: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(block, atOffset: taken * 8, lengthAtOffsetOut: &size, totalLengthOut: nil, dataPointerOut: &p) == noErr, let p, size >= 8 else { rest = nil; continue }
            let n = min(there, most - done, size / 8), at = ring.written.load(ordering: .relaxed)
            p.withMemoryRebound(to: Float.self, capacity: n * 2) { x in
                for i in 0..<n { let k = (at + i) % ring.size; ring.left[k] = x[i * 2]; ring.right[k] = x[i * 2 + 1] }
            }
            ring.written.store(at + n, ordering: .releasing)
            taken += n; done += n
            if n == there { rest = nil }
        }
        return done
    }
}
