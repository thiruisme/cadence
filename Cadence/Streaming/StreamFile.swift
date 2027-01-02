// StreamFile — one song on its way here. Its bytes lie in a file at their proper places as they come, and are read from there while the
// rest is still on the way.
//
// First comes what it needs to begin (see SongStart), then the sound to its end, and the cover that lies in front of it last. Whoever
// reads a place that is not there yet waits for it; if it is far from where we are, the fetching goes there. A line that breaks is tried
// again and goes on with the next missing byte. What has come is written down, so a song that was heard halfway yesterday needs only its
// other half.

import Foundation
import os

/// Which stretches of a file are there. In order, and never touching each other.
struct Spans: Equatable, Sendable {
    private(set) var all: [Range<Int64>] = []
    mutating func add(_ r: Range<Int64>) {
        guard !r.isEmpty else { return }
        // Nearly always it is the stretch that was added to last.
        var i = all.count
        while i > 0, all[i - 1].upperBound >= r.lowerBound { i -= 1 }
        var j = i, new = r
        while j < all.count, all[j].lowerBound <= r.upperBound { new = min(new.lowerBound, all[j].lowerBound)..<max(new.upperBound, all[j].upperBound); j += 1 }
        all.replaceSubrange(i..<j, with: [new])
    }
    /// How many bytes are there from this place on without a break.
    func run(_ at: Int64) -> Int64 { all.first { $0.contains(at) }.map { $0.upperBound - at } ?? 0 }
    /// The first place from here on that is missing.
    func hole(_ at: Int64) -> Int64 { at + run(at) }
    /// Where the next stretch after a place begins.
    func next(_ at: Int64) -> Int64? { all.first { $0.lowerBound > at }?.lowerBound }
    var count: Int64 { all.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
    init(_ r: [Range<Int64>] = []) { for x in r { add(x) } }
}

/// Lets a reader that waits be called off.
final class Stop: @unchecked Sendable {
    private let box = OSAllocatedUnfairLock<(off: Bool, wake: (@Sendable () -> Void)?)>(initialState: (false, nil))
    var isOff: Bool { box.withLock { $0.off } }
    func off() { let w = box.withLock { b in b.off = true; defer { b.wake = nil }; return b.wake }; w?() }
    fileprivate func onOff(_ w: @escaping @Sendable () -> Void) { box.withLock { $0.wake = w } }
}

final class StreamFile: @unchecked Sendable {
    enum News: Sendable { case began, ready, whole(URL), halting(StreamError), failed(StreamError) }          // began: the first of it has come, or the first after it had stopped. ready: no more than its start was wanted, and that is here. halting: it is tried again, but someone may want to look whether the server is there at all
    let name: SongStore.Name, duration: Double, said: String          // said: what kind of file the server calls it
    private let store: SongStore, news: @Sendable (StreamFile, News) -> Void
    private let part: URL, map: URL, fd: Int32
    private let gate = NSCondition()
    // All of these only with the gate closed.
    private var wire: Wire, ask: @Sendable () -> URLRequest
    private var have = Spans(), total: Int64?, guess: Int64, straight = false          // straight: it comes from the beginning only, and often without a word on how long it is
    private var tag = "", kind = "", done = false, finalURL: URL?, error: StreamError?
    private var main: Pull?, sides: [Pull] = [], on = false, brief = false, tries = 0, again: DispatchWorkItem?, wanted: Int64?, saved: Int64 = 0, waiting = 0, least: Double, ended: Int64 = 0
    private var start = SongStart.unknown, spare = false          // brief: only its start is wanted. spare: what is here of one that comes straight is not thrown away when it is asked for again
    private static let line = DispatchQueue(label: "cadence.stream", qos: .userInitiated)
    /// What lies less far ahead than this is waited for: to ask anew would take as long.
    private static let near: Int64 = 192 << 10

    /// One request, and where its next byte goes.
    private final class Pull: Wire.Taker, @unchecked Sendable {
        let file: StreamFile, from: Int64, end: Int64?
        var at: Int64, aside: Bool, task: URLSessionDataTask?, closed = false                          // with the file's gate closed
        init(_ f: StreamFile, _ a: Int64, _ e: Int64? = nil, aside s: Bool = false) { file = f; from = a; at = a; end = e; aside = s }
        func answer(_ r: HTTPURLResponse) -> Bool { file.answer(self, r) }
        func bytes(_ d: Data) { file.bytes(self, d) }
        func over(_ e: StreamError?) { file.over(self, e) }
    }

    /// `guess`: how long it will be, for as long as nobody says; if it ends before `least`, it may have been cut off. `straight`: the server makes it as it goes.
    init?(_ n: SongStore.Name, duration d: Double, kind k: String = "", guess g: Int64, least l: Double, straight s: Bool, store st: SongStore, wire w: Wire, ask a: @escaping @Sendable () -> URLRequest, news t: @escaping @Sendable (StreamFile, News) -> Void) {
        name = n; duration = d; said = k; guess = max(1, min(g, RemoteSong.largest)); least = l; straight = s; store = st; wire = w; ask = a; news = t
        let p = st.place(n)
        part = p.appendingPathExtension("part"); map = p.appendingPathExtension("map")
        fd = open(part.path(percentEncoded: false), O_RDWR | O_CREAT, 0o644)
        guard fd >= 0 else { return nil }
        if let m = try? PropertyListDecoder().decode(Map.self, from: Data(contentsOf: map)), !s {
            have = Spans(stride(from: 0, to: m.spans.count - 1, by: 2).map { m.spans[$0]..<max(m.spans[$0], m.spans[$0 + 1]) }); total = Self.sane(m.total); tag = m.tag; kind = m.kind
            saved = have.count
            if lseek(fd, 0, SEEK_END) < have.all.last?.upperBound ?? 0 { have = Spans(); total = nil; tag = ""; kind = "" }          // the system has taken the one and left the other
        } else { ftruncate(fd, 0) }
        store.hold(n, true)
        learn()
    }
    deinit { store.hold(name, false); close(fd) }

    /// How long the server says it is. What no song can be counts as not said.
    private static func sane(_ n: Int64?) -> Int64? { n.flatMap { $0 > 0 && $0 <= RemoteSong.largest ? $0 : nil } }
    private struct Map: Codable { var spans: [Int64], total: Int64?, tag: String, kind: String }
    /// With the gate closed.
    private func save() {
        guard !straight, !done, have.count != saved else { return }
        saved = have.count
        let m = Map(spans: have.all.flatMap { [$0.lowerBound, $0.upperBound] }, total: total, tag: tag, kind: kind)
        if let d = try? PropertyListEncoder().encode(m) { try? d.write(to: map, options: .atomic) }
    }

    // ---------- What is known of it ----------

    /// How long it is; where nobody has said, a little more than it can be.
    var length: Int64 { gate.withLock { total ?? guess } }
    var isWhole: Bool { gate.withLock { done } }
    /// How much of it is here, 0…1.
    var share: Double { gate.withLock { done ? 1 : min(1, Double(have.count) / Double(max(1, total ?? guess))) } }
    var type: String { gate.withLock { kind } }
    func has(_ r: Range<Int64>) -> Bool { gate.withLock { done || have.run(r.lowerBound) >= min(r.upperBound, total ?? .max) - r.lowerBound } }
    var fault: StreamError? { gate.withLock { error } }
    /// It can begin at once.
    var isReady: Bool { gate.withLock { ready } }
    /// Someone waits for bytes that are not here.
    var isAwaited: Bool { gate.withLock { waiting > 0 } }

    /// For the log.
    var state: String { gate.withLock { "\(have.all) of \(total ?? -1), on \(on)\(brief ? " brief" : ""), start \(start.need) \(start.known), main \(main.map { "\($0.from)>\($0.at) \($0.closed)" } ?? "-"), again \(again != nil), tries \(tries), fault \(error.map { "\($0)" } ?? "-"), straight \(straight), done \(done)" } }

    // ---------- Reading ----------

    /// As many bytes as are asked for, or as many as there are up to its end. Waits for them. Nil: they will not come, or it was called off.
    func read(_ at: Int64, _ n: Int, into p: UnsafeMutableRawPointer, _ stop: Stop) -> Int? {
        stop.onOff { [weak self] in self?.wake() }
        gate.lock()
        while true {
        while true {
            if stop.isOff { gate.unlock(); return nil }
            if let t = total, at >= t { gate.unlock(); return 0 }
            let there = have.run(at), need = min(Int64(n), (total ?? .max) - at)
            if there >= need || done { break }
            if let e = error, !e.passing, again == nil { gate.unlock(); return nil }
            // An MP3's last bytes are looked at before its first, for an old kind of tag. One that a server has made has none there, and comes only in its order: else the first sound would wait for the whole song.
            if straight, kind == "mp3", at >= (total ?? guess) - 128, at - have.run(0) > Self.near { gate.unlock(); memset(p, 0, n); return n }
            want(at + there)
            waiting += 1; gate.wait(until: Date(timeIntervalSinceNow: 5)); waiting -= 1
        }
        let k = min(Int64(n), have.run(at))
        gate.unlock()
        guard k > 0 else { return 0 }
        let got = pread(fd, p, Int(k), off_t(at))
        if got != 0 { return got < 0 ? nil : got }
        gate.lock()                                                         // it was begun again from the beginning at this very moment
        }
    }
    private func wake() { gate.withLock { gate.broadcast() } }

    // ---------- Fetching ----------

    /// Go on fetching, or leave it at what is here. `brief`: no more than it needs to begin at once if it is wanted.
    func fetch(_ go: Bool, brief b: Bool = false) {
        gate.withLock {
            let was = brief; brief = go && b
            guard go != on else {
                guard go else { return }
                if error?.passing == true { retry(now: true) } else if was != brief { if brief { enough() }; next() }
                return
            }
            on = go
            if go { if error?.passing == false { error = nil }; next() } else { again?.cancel(); again = nil; rest(); save(); gate.broadcast() }          // whoever still reads from it sets it going again
        }
    }
    /// With the gate closed.
    private func rest() { halt(main); main = nil; for s in sides { halt(s) }; sides = [] }

    // All of these with the gate closed.
    /// What it needs to begin is looked up in what is here of it.
    private func learn() {
        guard !start.known, !straight, let t = total, !kind.isEmpty else { return }
        start = SongStart.of(kind, size: t, duration: duration) { [have, fd] at, n in
            guard have.run(at) >= n else { return nil }
            var b = [UInt8](repeating: 0, count: n); return pread(fd, &b, n, off_t(at)) == n ? b : nil
        }
    }
    /// The first of that which is missing.
    private var gap: Range<Int64>? {
        for r in start.need { let h = have.hole(r.lowerBound), e = min(r.upperBound, total ?? .max); if h < e { return h..<e } }
        return nil
    }
    private var ready: Bool { done || (straight ? have.run(0) >= plenty : start.known && gap == nil) }
    /// How much of a song that comes straight is enough to begin with.
    private var plenty: Int64 { Int64(Double(guess) / max(1, duration) * SongStart.seconds * 1.2) + 32 << 10 }
    /// Nobody wants more than its start: if that is here, it rests.
    private func enough() {
        guard brief, ready, !done, main != nil || !sides.isEmpty else { return }
        rest(); spare = straight; save(); news(self, .ready)
    }
    /// The way to the server is open again, or is another one now.
    func anew() { gate.withLock { if on, !done { rest(); error = nil; tries = 0; next() } } }

    /// Someone has signed in again: there is a new line, and the old one is closed.
    func move(_ w: Wire, _ a: @escaping @Sendable () -> URLRequest) { gate.withLock { wire = w; ask = a }; anew() }

    private func halt(_ p: Pull?) { guard let p, !p.closed else { return }; p.closed = true; p.task?.cancel() }

    /// With the gate closed: a reader stands at this place.
    private func want(_ at: Int64) {
        on = true
        if done { return }
        wanted = at; brief = false
        guard let m = main else { if again == nil { next() }; return }
        if straight { return }                                             // it comes in its order
        for p in [m] + sides where !p.closed && at >= p.at && at < p.end ?? .max && at - p.at < Self.near { return }          // it is about to come
        // Whoever opens a song looks here and there in it before the first sound. All that is among what it needs to begin, and already asked for or about to be.
        if !start.known { return }
        if let r = start.need.first(where: { $0.contains(at) }), start.need.contains(where: { $0.contains(m.at) }) { aside(at..<r.upperBound); return }
        // Some kinds of file have their contents list at the end: that is fetched on the side, and the song goes on coming.
        if let t = total, at > m.at, t - at <= 1 << 20 { aside(at..<t); return }
        halt(m); main = pull(at)
    }
    private func aside(_ r: Range<Int64>) {
        if sides.contains(where: { !$0.closed && r.lowerBound >= $0.at && r.lowerBound < $0.end ?? 0 }) { return }
        if sides.count > 2 { halt(sides.removeFirst()) }
        sides.append(pull(r.lowerBound, r.upperBound, aside: true))
    }
    /// With the gate closed: what to fetch next.
    private func next() {
        guard on, !done, main == nil else { return }
        if straight { if !(brief && ready) { main = pull(0) }; return }
        if let t = total, have.count >= t { finish(); return }
        if !start.known || brief {
            if let g = gap { main = pull(g.lowerBound, g.upperBound); return }
            if !start.known { start.known = true; start.need = [] }         // it cannot be made out: then it comes from the front
            if brief { if sides.isEmpty { save(); news(self, .ready) }; return }
        }
        // Where somebody reads, then what it needs to begin, then the sound to its end, and last what was left out.
        var at = gap?.lowerBound ?? have.hole(start.sound)
        if let w = wanted { let h = have.hole(w); if h == w || h >= start.sound { at = h } }
        if let t = total, at >= t { at = have.hole(start.sound) }
        if let t = total, at >= t { at = have.hole(0) }
        main = pull(at)
        for r in start.need where r.lowerBound > at + Self.near { let h = have.hole(r.lowerBound); if h < r.upperBound { aside(h..<r.upperBound) } }
    }
    private func pull(_ at: Int64, _ end: Int64? = nil, aside: Bool = false) -> Pull {
        let p = Pull(self, at, end, aside: aside)
        var r = ask()
        if !straight { r.setValue("bytes=\(at)-" + (end.map { "\($0 - 1)" } ?? ""), forHTTPHeaderField: "Range") }
        r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        p.task = wire.take(r, p, priority: 0.9)
        return p
    }
    private func retry(now: Bool = false) {
        again?.cancel(); again = nil
        guard on, !done, main == nil else { return }
        if now { tries = 0; next(); return }
        let w = DispatchWorkItem { [weak self] in guard let self else { return }; gate.withLock { self.again = nil; self.next() } }
        again = w
        Self.line.asyncAfter(deadline: .now() + [0.3, 1, 2, 4, 8, 15][min(tries, 5)], execute: w)
        tries += 1
    }

    // ---------- What comes ----------

    private func answer(_ p: Pull, _ r: HTTPURLResponse) -> Bool {
        gate.lock(); defer { gate.unlock() }
        guard !p.closed else { return false }
        if r.statusCode == 416 {                                            // it is not as long as we thought
            let size = r.value(forHTTPHeaderField: "Content-Range").flatMap { $0.split(separator: "/").last }.flatMap { Int64($0) }
            have = Spans(); start = .unknown; total = p.at > 0 ? Self.sane(size) ?? p.at : nil; tag = ""; kind = ""; wanted = nil; ftruncate(fd, 0); gate.broadcast()
            if p.at == 0 { p.closed = true; if main === p { main = nil }; on = false; error = .odd; gate.broadcast(); news(self, .failed(.odd)) }          // there is nothing in it at all
            return false
        }
        let named = r.value(forHTTPHeaderField: "ETag") ?? r.value(forHTTPHeaderField: "Last-Modified") ?? ""
        var size: Int64?
        if r.statusCode == 206, let s = r.value(forHTTPHeaderField: "Content-Range"), let m = s.wholeMatch(of: /bytes (\d+)-\d+\/(\d+|\*)/) {
            guard Int64(m.1) == p.at else { return false }
            size = Self.sane(Int64(m.2))
        } else {
            if p.aside { return false }
            // All of it from the beginning, whatever was asked for: so it is with songs that are made smaller, and with a few servers always.
            p.at = 0; straight = true; if !spare { have = Spans() }
            total = r.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() != "none" ? Self.sane(r.expectedContentLength) : nil
        }
        if !straight {
            // Another file lies there now under the same name: what we have of the old one is worth nothing.
            if let t = total, size.map({ $0 != t }) ?? false || !tag.isEmpty && tag != named { have = Spans(); kind = ""; start = .unknown; total = nil }
            total = size ?? total; tag = named
        }
        if let e = error, e.passing { error = nil }
        return true
    }

    private func bytes(_ p: Pull, _ d: Data) {
        gate.lock()
        guard !p.closed else { gate.unlock(); return }
        let at = p.at
        // The server has made it a second time, and it came out differently: what is here of the first is worth nothing.
        if straight, have.run(at) > 0 { var b = [UInt8](repeating: 0, count: Int(min(Int64(d.count), have.run(at)))); if pread(fd, &b, b.count, off_t(at)) != b.count || !d.prefix(b.count).elementsEqual(b) { have = Spans([0..<at]) } }
        gate.unlock()
        // Written with the gate open: only this queue writes.
        let ok = d.withUnsafeBytes { b in
            var k = 0
            while k < b.count { let n = pwrite(fd, b.baseAddress! + k, b.count - k, off_t(at) + off_t(k)); if n <= 0 { return false }; k += n }
            return true
        }
        gate.lock(); defer { gate.unlock() }
        guard !p.closed else { return }
        guard ok else { rest(); error = .answer(507); on = false; gate.broadcast(); news(self, .failed(.answer(507))); return }          // no room left
        let first = have.count == 0 || tries > 0 && !straight
        have.add(at..<at + Int64(d.count))
        p.at = at + Int64(d.count); if !straight { tries = 0 }
        if kind.isEmpty, have.run(0) >= 36 {
            var head = [UInt8](repeating: 0, count: 64)
            let n = pread(fd, &head, 64, 0)
            kind = Kinds.of(Array(head.prefix(max(0, n))), said) ?? ""
        }
        if have.count - saved > 2 << 20 { save() }
        gate.broadcast()
        if first { news(self, .began) }
        if !start.known { learn() }
        enough()
        guard !straight, main === p, !p.closed else { return }
        if have.run(p.at) > 0 { halt(p); main = nil; next(); return }       // from here on it is here already
        // Here begins the cover, and the sound is wanted. What little was asked for besides may still come: a line that is free again is quicker than a new one.
        if let g = gap, g.lowerBound > p.at, p.end.map({ $0 - p.at > SongStart.probe }) ?? !brief { halt(p); main = nil; next() }
    }

    private func over(_ p: Pull, _ e: StreamError?) {
        gate.lock(); defer { gate.unlock() }
        guard !p.closed else { return }
        p.closed = true
        if p.aside { sides.removeAll { $0 === p }; if e == nil { if let t = total, have.count >= t { finish() } else { enough(); next() }; return } } else if main === p { main = nil }
        guard let e else {
            if straight {
                // Its end is where it stopped. A server that gives up in the middle does not say so: then it is far too short. If it ends there every time, that is its end.
                let n = have.run(0)
                if n > 0, total.map({ n >= $0 }) ?? (Double(n) > least || n == ended) { total = n; finish() } else { ended = n; tries = max(tries, 1); have = Spans(); spare = false; ftruncate(fd, 0); retry() }
            } else {
                if total == nil, p.end == nil { total = p.at }
                if let t = total, have.count >= t { finish() } else { next() }
            }
            return
        }
        if straight { have = Spans(); spare = false; ftruncate(fd, 0) }     // begun again from the beginning
        error = e
        save()
        // A server that has been asked with a wrong password too often says no to everybody for a while.
        // It is said each time: whoever heard it may have had a reason to let the first one go by.
        if e.passing || e == .refused && tries < 5 { if tries > 0 { news(self, .halting(e)) }; retry() } else { on = false; news(self, .failed(e)) }
        gate.broadcast()
    }

    /// With the gate closed: all of it is here.
    private func finish() {
        guard !done, let t = total else { return }
        rest(); again?.cancel(); again = nil
        ftruncate(fd, off_t(t))
        done = true; error = nil; have = Spans([0..<t])
        try? FileManager.default.removeItem(at: map)
        finalURL = store.landed(name, from: part, kind: kind.isEmpty ? "bin" : kind)
        gate.broadcast()
        if let u = finalURL { news(self, .whole(u)) }
    }
}

extension NSCondition { func withLock<T>(_ f: () throws -> T) rethrows -> T { lock(); defer { unlock() }; return try f() } }
