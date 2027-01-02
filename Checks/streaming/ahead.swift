// What is fetched before anybody asks for it: where a song's sound begins, and which song comes first. See README.md.
import AVFoundation
import Foundation

/// A song of which only some of the bytes are here. Whoever asks for another one is told that it is not there.
final class Holed: ByteSource, @unchecked Sendable {
    let data: Data, kind: String; var have = Spans(), lacked: [Range<Int64>] = []
    init(_ d: Data, _ k: String) { data = d; kind = k }
    var size: Int64 { Int64(data.count) }
    func read(_ to: UnsafeMutableRawPointer, at: Int64, count: Int) throws -> Int {
        let n = max(0, min(count, Int(size - at))); guard n > 0 else { return 0 }
        guard have.run(at) >= n else { lacked.append(at..<at + Int64(n)); throw StreamError.gone }
        data.copyBytes(to: to.assumingMemoryBound(to: UInt8.self), from: Int(at)..<Int(at) + n); return n
    }
    var whole: URL? { nil }
    func cancel() {}
    func has(_ r: Range<Int64>) -> Bool { have.run(r.lowerBound) >= r.upperBound - r.lowerBound }
    /// Fetches what SongStart says it needs, and how often it had to ask.
    func fetch(_ seconds: Double) -> (rounds: Int, known: Bool) {
        var s = SongStart.unknown, n = 0
        while n < 12 {
            for r in s.need where r.lowerBound < size { have.add(r.lowerBound..<min(size, r.upperBound)) }
            n += 1; if s.known { return (n, true) }
            s = SongStart.of(kind, size: size, duration: seconds) { [self] at, k in have.run(at) >= k ? [UInt8](data[Int(at)..<Int(at) + k]) : nil }
        }
        return (n, false)
    }
}

/// The same song with a large picture in front of its sound, where such files have it.
func pictured(_ d: Data, _ kind: String, _ size: Int) -> Data? {
    func big(_ n: Int, _ bytes: Int = 4) -> Data { Data((0..<bytes).reversed().map { UInt8(n >> ($0 * 8) & 255) }) }
    func atom(_ n: String, _ x: Data) -> Data { big(x.count + 8) + Data(n.utf8) + x }
    let pic = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3 & 127) })
    switch kind {
    case "flac":
        let n = Int(d[5]) << 16 | Int(d[6]) << 8 | Int(d[7]), at = 8 + n
        let words = big(3) + big(10) + Data("image/jpeg".utf8) + big(0) + big(1000) + big(1000) + big(24) + big(0) + big(size)
        return d[..<at] + Data([6]) + big(words.count + size, 3) + words + pic + d[at...]
    case "mp3":
        func seven(_ n: Int) -> Data { Data([21, 14, 7, 0].map { UInt8(n >> $0 & 127) }) }
        let old = d[..<3] == Data("ID3".utf8) ? 10 + d[6..<10].reduce(0) { $0 << 7 | Int($1) } : 0
        let words = Data([0]) + Data("image/jpeg".utf8) + Data([0, 3, 0]), frame = Data("APIC".utf8) + seven(words.count + size) + Data([0, 0]) + words + pic
        return Data("ID3".utf8) + Data([4, 0, 0]) + seven(frame.count) + frame + d[old...]
    case "m4a":
        var at = 0, moov = 0..<0, mdat = 0
        while at + 8 <= d.count { let n = d[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }, name = String(decoding: d[at + 4..<at + 8], as: UTF8.self); if name == "moov" { moov = at..<at + n }; if name == "mdat" { mdat = at }; guard n >= 8 else { return nil }; at += n }
        guard !moov.isEmpty else { return nil }
        let hdlr = atom("hdlr", big(0) + big(0) + Data("mdirappl".utf8) + Data(count: 9)), cover = atom("covr", atom("data", big(13) + big(0) + pic))
        let words = atom("udta", atom("meta", big(0) + hdlr + atom("ilst", cover)))
        var m = d[moov]; m = Data(m)
        // Everything behind it has moved on by as much.
        if mdat > moov.lowerBound, let t = m.range(of: Data("stco".utf8)) { let n = m[t.upperBound + 4..<t.upperBound + 8].reduce(0) { $0 << 8 | Int($1) }; for i in 0..<n { let p = t.upperBound + 8 + i * 4; m.replaceSubrange(p..<p + 4, with: big(m[p..<p + 4].reduce(0) { $0 << 8 | Int($1) } + words.count)) } }
        return d[..<moov.lowerBound] + big(m.count + words.count) + m[4...] + words + d[moov.upperBound...]
    default: return nil
    }
}

func starts() {
    print("what a song needs to begin")
    for name in ["Paper Sun.m4a", "முதல் மழை.m4a", "Undertow.flac", "Ninety Six.flac", "終点.mp3", "Median.mp3", "Room One.wav", "Vorbis One.ogg", "Opus One.opus"] {
        guard let u = original(name) else { check(false, "no \(name)"); continue }
        let plain = try! Data(contentsOf: u), kind = u.pathExtension, f = try! AVAudioFile(forReading: u), long = Double(f.length) / f.processingFormat.sampleRate
        for (d, what) in [(plain, ""), (pictured(plain, kind, 1_500_000), ", with a picture of 1.5 MB")] {
            guard let d else { continue }
            let h = Holed(d, kind), (rounds, known) = h.fetch(long); var got = 0.0, fault = ""
            do { let s = try SongFile(h, seconds: long), b = AVAudioPCMBuffer(pcmFormat: s.processingFormat, frameCapacity: 8192)!; while got < min(9.5, long) { try s.read(into: b); if b.frameLength == 0 { break }; got += Double(b.frameLength) / s.processingFormat.sampleRate } } catch { fault = "\(error) \(h.lacked.prefix(2))" }
            let all = SongStart.takesAll(kind), most = all ? h.size : Int64(Double(plain.count) * 10 / long * 1.45) + 220_000
            check(known && got >= min(9.5, long) && rounds <= 4 && h.have.count <= most, "\(name)\(what): \(h.have.count >> 10) of \(d.count >> 10) KB in \(rounds) steps, \(String(format: "%.1f", got)) s of sound \(fault)")
        }
    }
    // Rubbish, and files that end in the middle of something: never a crash, and never an endless search.
    var rnd = SystemRandomNumberGenerator(), fine = true
    for name in ["Paper Sun.m4a", "Undertow.flac", "終点.mp3", "Room One.wav"] {
        guard let u = original(name), let d = try? Data(contentsOf: u) else { fine = false; continue }
        for i in 0..<150 {
            var x = Data(d.prefix(i % 3 == 0 ? Int.random(in: 1..<5000, using: &rnd) : 300_000)); for _ in 0..<12 { x[Int.random(in: 0..<min(x.count, 4000), using: &rnd)] = .random(in: 0...255, using: &rnd) }
            let h = Holed(x, u.pathExtension); if !h.fetch(60).known { fine = false }
        }
    }
    check(fine, "600 damaged files: always an answer")
    // Made to do harm: every length, number and place in the index as bad as it can be, one or several at a time.
    func ask(_ d: [UInt8], _ kind: String, _ size: Int64? = nil) -> SongStart { SongStart.of(kind, size: size ?? Int64(d.count), duration: 60) { a, n in a >= 0 && a + Int64(n) <= d.count ? Array(d[Int(a)..<Int(a) + n]) : a < d.count && size == nil ? nil : [UInt8](repeating: 0, count: n) } }
    func sane(_ s: SongStart, _ size: Int) -> Bool { s.need.allSatisfy { $0.lowerBound >= 0 && $0.upperBound <= size } }
    func atom(_ n: String, _ x: [UInt8]) -> [UInt8] { let k = UInt32(x.count + 8); return [UInt8(k >> 24), UInt8(k >> 16 & 255), UInt8(k >> 8 & 255), UInt8(k & 255)] + Array(n.utf8) + x }
    func u32(_ x: UInt32...) -> [UInt8] { x.flatMap { [UInt8($0 >> 24), UInt8($0 >> 16 & 255), UInt8($0 >> 8 & 255), UInt8($0 & 255)] } }
    func file(stts: [UInt8], stsz: [UInt8], stsc: [UInt8], places: [UInt8]) -> [UInt8] {
        let table = atom("stsd", u32(0, 1, 36) + Array("alac".utf8) + [UInt8](repeating: 0, count: 28)) + atom("stts", stts) + atom("stsz", stsz) + atom("stsc", stsc) + places
        let track = atom("trak", atom("mdia", atom("mdhd", u32(0, 0, 0, 44100, 44100 * 60, 0)) + atom("hdlr", u32(0, 0) + Array("soun".utf8) + u32(0, 0, 0)) + atom("minf", atom("stbl", table))))
        return atom("ftyp", u32(0, 0)) + atom("moov", track) + atom("mdat", [UInt8](repeating: 1, count: 200_000))
    }
    let most = UInt32.max, good = (stts: u32(0, 1, 600, 4096), stsz: u32(0, 300, 600), stsc: u32(0, 1, 1, 10, 1), places: atom("stco", u32(0, 2, 900, 4000)))
    var all: [(String, Bool)] = [("a good one", ask(file(stts: good.stts, stsz: good.stsz, stsc: good.stsc, places: good.places), "m4a").sound == 900)]
    for (name, d) in [("no times", file(stts: [], stsz: good.stsz, stsc: good.stsc, places: good.places)), ("four bytes of times", file(stts: u32(0), stsz: good.stsz, stsc: good.stsc, places: good.places)),
                      ("places past the end of numbers", file(stts: good.stts, stsz: good.stsz, stsc: good.stsc, places: atom("co64", u32(0, 2, 0x7fff_ffff, most, 0x7fff_ffff, most)))), ("places under nought", file(stts: good.stts, stsz: good.stsz, stsc: good.stsc, places: atom("co64", u32(0, 2, most, most, 0x8000_0000, 0)))),
                      ("four thousand million samples", file(stts: u32(0, 1, most, 1), stsz: u32(0, most, most), stsc: u32(0, 1, 1, most, 1), places: good.places)), ("the same of one byte", file(stts: u32(0, most, most, 1), stsz: u32(0, 1, most), stsc: u32(0, most, 1, most, 1), places: good.places)),
                      ("words in words", atom("moov", { var x: [UInt8] = []; for _ in 0..<3000 { x = atom("meta", u32(0) + x) }; return atom("udta", x) }())), ("nothing but empty pieces", atom("moov", atom("udta", (0..<40_000).flatMap { _ in atom("abcd", []) })))] {
        let s = ask(d, "m4a"); all.append((name, s.known && sane(s, d.count)))
    }
    all.append(("a FLAC of empty words", ask(Array("fLaC".utf8) + [UInt8](repeating: 0, count: 400_000), "flac").known))
    for kind in ["m4a", "flac", "mp3", "wav"] { for size in [Int64.max, Int64.max - 100, 0, 1, 7, 127] { all.append(("\(kind) of \(size) bytes", ask([], kind, size).need.allSatisfy { $0.lowerBound >= 0 })) } }
    let bad = all.filter { !$0.1 }.map(\.0); check(bad.isEmpty, "\(all.count) files made to do harm: always an answer \(bad)")
    var odd = 0; let ends: [UInt8] = [0, 1, 0x7f, 0x80, 0xff]
    for name in ["Paper Sun.m4a", "முதல் மழை.m4a", "Undertow.flac", "終点.mp3", "Room One.wav"] {
        guard let u = original(name), let d = try? [UInt8](Data(contentsOf: u)) else { odd += 1; continue }
        let plain = ask(d, u.pathExtension), last = min(d.count - 20, 60_000); guard plain.known else { odd += 1; continue }
        var spots = [0, 4, 8, 12]; for i in 4..<last where d[i..<i + 4].allSatisfy({ $0 >= 97 && $0 <= 122 || $0 >= 48 && $0 <= 57 }) { spots.append(i - 4); spots.append(i + 4); spots.append(i + 8); spots.append(i + 12) }
        for _ in 0..<3000 { var x = d; for _ in 0..<Int.random(in: 1...4, using: &rnd) { let i = spots.randomElement(using: &rnd)!, v = ends.randomElement(using: &rnd)!; for k in 0..<[1, 2, 4, 8].randomElement(using: &rnd)! { x[i + k] = Bool.random(using: &rnd) ? v : ends.randomElement(using: &rnd)! } }
            if !sane(ask(x, u.pathExtension), d.count) { odd += 1 } }
    }
    check(odd == 0, "15 000 with their lengths and places changed: none asks for what is not there, \(odd) did")
}

/// What has come, in its order.
final class Came: @unchecked Sendable {
    private let l = NSLock(); private var all: [String] = []
    func add(_ x: String) { l.withLock { if all.last != x { all.append(x) } } }
    var list: [String] { l.withLock { all } }
    func clear() { l.withLock { all = [] } }
}

@MainActor func ahead(_ h: Host) async {
    print("which song comes first:", h.name)
    var a = h.account; a.addresses = [URL(string: "http://127.0.0.1:\(h.bad)")!]; let s = Services.of(h.name)!.init(a, h.secret); desk.set(h.name, s)
    line(h.bad, "clear=1&rate=0&cut=0&lag=0&down=0&fake=0&need=0&short=0&gone=0&lead=0")
    let titles = ["Salt Line", "Low Tide", "Lanterns", "Glass Harbour", "Undertow", "Second Shore", "Buoy", "Home Lights", "Paper Sun", "Fold", "Crease", "Ninety Six", "Room One", "Vorbis One"]
    let songs = titles.map { t in h.all.songs.first { $0.title == t }! }, u = songs.map { StreamDesk.url(h.name, $0.id) }, came = Came()
    desk.onNews { x, n in guard let i = u.firstIndex(of: x) else { return }; if case .ready = n { came.add("\(i) ready") }; if case .whole = n { came.add("\(i) whole") } }
    func fresh(_ w: StreamDesk.Wishes = .init(), _ way: StreamDesk.Way = .free, sparing: Bool = false) async { desk.plan(StreamDesk.Plan()); desk.watch([]); desk.touch(nil); await rest(0.3); desk.store.clear(); desk.set(w); desk.set(way, sparing: sparing); await rest(0.1); came.clear() }
    func whole(_ i: Int) -> Bool { desk.here(u[i]) != nil }
    func nothing(_ i: Int) -> Bool { !desk.store.has(h.name, songs[i].id) && !came.list.contains { $0.hasPrefix("\(i) ") } }
    var full = StreamDesk.Plan(now: u[0], next: u[1], near: [u[2], u[3]], far: [u[4], u[5]])

    await fresh()
    desk.plan(full); desk.watch([u[6], u[13], u[7]]); await until(20) { whole(1) }; await rest(0.3)
    check(came.list == ["0 whole", "1 ready", "2 ready", "3 ready", "4 ready", "5 ready", "6 ready", "7 ready", "1 whole"], "this song, the starts round it, those of the page, the next one whole: \(came.list.joined(separator: ", "))")
    check((2...7).allSatisfy { !whole($0) && desk.isReady(u[$0]) } && nothing(13), "no more of them than their start, and nothing of one that only opens whole")
    let c = ContinuousClock.now, first = pcm(desk.bytes(u[4]), at: 0, length: songs[4].duration, most: 44100 * 9); check(first.map { apart($0.samples[...], truth(original(songs[4])!)[...]) < 0.0001 } == true && c.duration(to: .now) < .seconds(1), "nine seconds of one that is ready: \(since(c))")
    desk.plan(StreamDesk.Plan(now: u[4])); await until(10) { whole(4) }; check(same(desk.here(u[4]), original(songs[4])), "and the rest of it follows")

    await fresh(.init(free: .original, mobile: .original), .mobile)
    desk.plan(full); desk.watch([u[6]]); await until(20) { whole(1) }; await rest(0.5)
    check(came.list == ["0 whole", "1 ready", "2 ready", "3 ready", "1 whole"] && nothing(4) && nothing(6), "over a phone network only the nearest: \(came.list.joined(separator: ", "))")
    await fresh(.init(free: .original, mobile: .original), .mobile, sparing: true)
    desk.plan(full); await until(20) { whole(1) }; await rest(0.5); check(came.list == ["0 whole", "1 whole"] && nothing(2), "asked to use little data: \(came.list.joined(separator: ", "))")

    // A song that may be passed by at once is not fetched whole.
    await fresh(); desk.plan(StreamDesk.Plan(now: u[0], next: u[2])); await until(10) { desk.isReady(u[2]) && whole(0) }; await until(10) { whole(2) }; desk.plan(StreamDesk.Plan()); await rest(0.2); desk.store.clear(); came.clear()
    desk.plan(StreamDesk.Plan(now: nil, near: [u[8], u[9]])); await until(10) { desk.isReady(u[8]) && desk.isReady(u[9]) }; line(h.bad, "clear=1"); desk.plan(StreamDesk.Plan(now: u[8], next: u[9])); await rest(1); let early = whole(8); await until(10) { whole(8) }
    check(!early && whole(8), "ready already: whole only after two seconds")

    // A finger.
    line(h.bad, "rate=1500&lag=60"); await fresh(); desk.plan(StreamDesk.Plan(now: u[0], next: u[1])); await rest(0.4); let t = ContinuousClock.now; desk.touch(u[10]); let quick = await until(3) { desk.isReady(u[10]) }
    check(quick && !whole(0), "under a finger: ready after \(since(t)), while another song is coming"); desk.touch(nil)
    desk.touch(u[9]); await rest(0.03); desk.touch(nil); await rest(1); check(!desk.isReady(u[9]), "and not if it was a swipe")
    // Left alone, a page is not fetched on.
    await fresh(); desk.watch([u[5], u[6], u[7], u[8], u[9]]); await until(5) { desk.isReady(u[5]) }; desk.watch([]); await rest(1.5); check(nothing(9), "a page that is left is left: \(came.list.joined(separator: ", "))")
    line(h.bad, "rate=0&lag=0")

    // Far ahead.
    full = StreamDesk.Plan(now: u[0], next: u[1], after: (1...5).map { u[$0] }, before: (6...10).map { u[$0] }, settled: false)
    await fresh(); desk.plan(full); await until(10) { whole(1) }; await rest(0.5); check(nothing(2) && nothing(6), "not wished for: nothing far ahead")
    await fresh(.init(wide: .free)); desk.plan(full); await until(10) { whole(1) }; await rest(0.5); check(nothing(2), "nor before the song has settled"); full.settled = true; desk.plan(full); await until(40) { whole(10) }; await rest(0.2)
    check(came.list.filter { $0.hasSuffix("whole") } == (0...10).map { "\($0) whole" }, "wished for: five ahead and five behind, in their order: \(came.list.joined(separator: ", "))")
    await fresh(.init(free: .original, mobile: .original, wide: .free), .mobile); desk.plan(full); await until(10) { whole(1) }; await rest(0.5); check(nothing(2), "only on Wi-Fi: not over a phone network")
    await fresh(.init(free: .original, mobile: .original, wide: .always), .mobile); desk.plan(full); await until(20) { whole(3) }; check(whole(3), "always: there too"); desk.set(.mobile, sparing: true); await rest(0.5); let n = came.list.count; await rest(0.7); check(came.list.count <= n + 1 && !whole(10), "but not when asked to use little")
    // Little room: half of it at the most, and nothing is fetched twice.
    let room: Int64 = 45_000_000; await fresh(.init(room: room, wide: .free)); line(h.bad, "clear=1"); desk.plan(full); await until(20) { whole(1) && whole(2) }; await rest(2.5)
    let asked = line(h.bad, "clear=1").filter { $0.contains("/rest/stream") || $0.contains("/Audio/") }.count, size = (0...10).filter { desk.store.has(h.name, songs[$0].id) }.reduce(Int64(0)) { $0 + desk.store.size(h.name, songs[$1].id) }; await rest(1.5); let again = line(h.bad, "clear=1").filter { $0.contains("/rest/stream") || $0.contains("/Audio/") }.count
    check(whole(0) && whole(1) && size <= room && again == 0, "in 45 MB: \(size / 1_000_000) MB of them, \(asked) questions, then quiet")

    // The line is gone in the middle, and comes back.
    await fresh(); line(h.bad, "rate=4000"); desk.plan(StreamDesk.Plan(now: u[0], next: u[1], near: [u[2]])); await rest(0.5); line(h.bad, "down=2"); await rest(2.5); line(h.bad, "rate=0"); await until(20) { whole(1) && desk.isReady(u[2]) }; check(same(desk.here(u[0]), original(songs[0])) && same(desk.here(u[1]), original(songs[1])) && desk.isReady(u[2]), "a line that breaks off and returns")
    desk.set(.none); desk.plan(StreamDesk.Plan(now: u[4], next: u[5], near: [u[6]])); await rest(0.5); check(nothing(6) && !desk.isReady(u[6]), "no network at all: nothing ahead"); desk.set(.free); await until(15) { whole(4) && whole(5) && desk.isReady(u[6]) }; check(whole(4) && whole(5) && desk.isReady(u[6]), "and then there is one")

    // Made smaller by the server: its start is used when the rest is asked for.
    await fresh(.init(free: .medium)); desk.plan(StreamDesk.Plan(now: nil, next: nil, near: [u[2]])); await until(20) { desk.isReady(u[2]) }; await rest(0.3); let had = desk.file(u[2])?.share ?? 0; check(had > 0 && !whole(2), "made smaller: its start, \(Int(had * 100)) %")
    line(h.bad, "lag=600"); let q = ContinuousClock.now; desk.plan(StreamDesk.Plan(now: u[2])); let sound = pcm(desk.bytes(u[2]), at: 0, length: songs[2].duration, most: 4096), took = since(q), soon = q.duration(to: .now) < .milliseconds(200); line(h.bad, "lag=0"); await until(20) { whole(2) }
    let whole2 = pcm(desk.bytes(u[2]), at: 0, length: songs[2].duration); check(sound != nil && soon && whole(2) && whole2.map { abs(Double($0.samples.count) / 2 / $0.rate - songs[2].duration) < 0.5 } == true, "and that begins at once (\(took)), the rest joins on")
    line(h.bad, "rate=300"); let v = ContinuousClock.now; desk.plan(StreamDesk.Plan(now: u[7])); let cold = pcm(desk.bytes(u[7]), at: 0, length: songs[7].duration, most: 4096); check(cold != nil && !whole(7) && v.duration(to: .now) < .seconds(2), "one out of nowhere at 300 KB/s: \(since(v)), and not when all of it is here"); line(h.bad, "rate=0")
    desk.watch([u[3]]); await rest(1); check(nothing(3), "and a server is not made to do that for a page")
    await fresh(); desk.onNews { _, _ in }; desk.set(h.name, h.service)
}
