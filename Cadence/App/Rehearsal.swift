// -rehearse: the app plays from real test servers, over a line that can be made bad (Checks/streaming), and says of each thing whether it held.
// Silent, and nothing of it is remembered. Only in builds with TRIALS. The name and the password come from the environment.

#if TRIALS
import AVFoundation
import os

/// Listens to what goes out, before it is made silent.
private final class Ear: @unchecked Sendable {
    struct Heard { var loud = 0, still = 0, longest = 0, jump: Float = 0, all = 0, last: Float = 0, gap = false }
    private let l = OSAllocatedUnfairLock(initialState: Heard())
    func take(_ p: UnsafePointer<Float>, _ n: Int) {
        nonisolated(unsafe) let p = p
        l.withLock { h in
            for i in 0..<n {
                let x = p[i]
                if h.all > 0 { h.jump = max(h.jump, abs(x - h.last)) }
                if abs(x) > 1e-5 { h.loud += 1; h.still = 0 } else { h.still += 1; if h.loud > 0 { h.longest = max(h.longest, h.still) } }
                h.last = x; h.all += 1
            }
        }
    }
    func fresh() { l.withLock { $0 = Heard() } }
    var heard: Heard { l.withLock { $0 } }
}

@MainActor
enum Rehearsal {
    nonisolated private static let ear = Ear()
    private static let player = Player.shared, far = Streams.shared, library = Library.shared
    private static var wrong = 0
    private static func say(_ s: String) { log.notice("REHEARSE \(s, privacy: .public)") }
    private static func check(_ ok: Bool, _ s: String, _ more: String = "") { if !ok { wrong += 1 }; say((ok ? "ok   " : "FAIL ") + s + (more.isEmpty ? "" : ": " + more)) }
    private static func rest(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    /// How long until it is so; nil: it never was.
    @discardableResult private static func until(_ most: Double, _ f: () -> Bool) async -> Double? {
        let from = CACurrentMediaTime()
        while CACurrentMediaTime() - from < most { if f() { return CACurrentMediaTime() - from }; try? await Task.sleep(for: .milliseconds(5)) }
        return nil
    }
    private static let ports = [28097, 24534]
    private static func line(_ port: Int, _ q: String) async { _ = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/_ctl?\(q)")!) }
    private static func lines(_ q: String) async { for p in ports { await line(p, q) } }
    private static let good = "rate=0&cut=0&lag=0&down=0"
    private static func album(_ name: String) -> Node? { library.root.child(key: "albums")?.children.first { $0.title == name } }
    private static var ms: (Double?) -> String { { $0.map { "\(Int($0 * 1000)) ms" } ?? "never" } }
    /// Until what is asked for is heard. The ear is cleared first.
    @discardableResult private static func sounds(_ most: Double = 8, _ act: () -> Void) async -> Double? {
        let from = CACurrentMediaTime()
        act(); player.trialEar { ear.take($0, $1) }
        guard await until(most, { player.trialLanded }) != nil else { return nil }
        ear.fresh()                                          // the last of what sounded before does not count
        return await until(most) { ear.heard.loud > 200 }.map { _ in CACurrentMediaTime() - from }
    }

    static func run(_ parts: String) async {
        let env = ProcessInfo.processInfo.environment, user = env["TEST_USER"] ?? "", word = env["TEST_WORD"] ?? ""
        await lines(good)
        await library.waitUntilLoaded()
        for s in far.servers { far.leave(s) }
        // What is fetched ahead by itself would hide what a bad line does.
        let ahead = Smart.shared, was = (on: ahead.on, room: ahead.room)
        ahead.on = false
        defer { ahead.room = was.room; ahead.on = was.on }
        await rest(0.5)
        for p in ports {
            do {
                let f = try await Finder.look("127.0.0.1:\(p)"), t = CACurrentMediaTime()
                try await far.enter(f, user: user, password: word)
                check(true, "signed in to \(f.kindName)", ms(CACurrentMediaTime() - t))
            } catch { check(false, "sign in at \(p)", "\(error)") }
        }
        let there = await until(20) { far.servers.count == 2 && far.servers.allSatisfy { $0.mood == .fine && $0.songs > 0 } && album("Glass Harbour") != nil && !library.scanning }
        await rest(1)
        let served = library.allSongs.filter(\.isServed)
        check(there != nil, "both have been read", "\(far.servers.map { "\($0.account.kind) \($0.songs) songs, \($0.albums) albums" }), shown \(served.count) songs")
        check(served.count == far.servers.map(\.songs).max(), "each song is there once", "\(served.count)")
        for x in parts.split(separator: ",") {
            switch x {
            case "play": await play()
            case "gap": await gap()
            case "dash": await dash()
            case "ogg": await ogg()
            case "near": await near()
            case "bad": await bad()
            case "away": await away()
            case "open": await open()
            case "keep": await keep()
            case "mix": await mix()
            case "lists": await listsPart()
            case "smart": await smart()
            case "book": await book()
            default: break
            }
            await lines(good); await rest(0.5)
        }
        if parts.contains("stay") { return say("DONE stays signed in") }
        for s in far.servers { far.leave(s) }
        await rest(1.5)
        check(library.allSongs.allSatisfy { !$0.isServed }, "signed out, and nothing of it is left")
        check(!player.isPlaying || player.current?.isServed == false, "and nothing of it plays")
        say(wrong == 0 ? "DONE all good" : "DONE \(wrong) wrong")
    }

    private static func play() async {
        guard let a = album("Glass Harbour") else { return check(false, "the album") }
        let songs = a.allTracks
        check(songs.count == 8, "eight songs", "\(songs.map(\.title))")
        let first = await sounds { player.playNode(a, shuffle: false) }
        check(first.map { $0 < 1 } == true, "the first song is heard", ms(first))
        await rest(0.5)
        check(player.time > 0.2 && player.time < 3 && abs(player.duration - songs[0].duration) < 0.5, "its time runs", "\(player.time) of \(player.duration)")
        for s in [40.0, 80, 5] {
            let t = await sounds { player.seek(to: s) }
            check(t.map { $0 < 1 } == true && abs(player.time - s) < 1.5, "to second \(Int(s))", "\(ms(t)), at \(player.time)")
        }
        for i in 0..<40 { player.scrub(to: 20 + Double(i)); await rest(0.012) }
        let t = await sounds { player.seek(to: 60) }
        check(t.map { $0 < 1 } == true && abs(player.time - 60) < 1.5, "scrubbed", "\(ms(t)), at \(player.time)")
        await rest(2)
        let next = await sounds { player.step(1) }
        check(next.map { $0 < 0.4 } == true && player.current == songs[1], "the next song, read ahead", ms(next))
        for _ in 0..<5 { player.step(1); await rest(0.03) }
        let many = await sounds {}
        check(many != nil && player.current == songs[6], "five on in a hurry", "\(ms(many)), \(player.current?.title ?? "-")")
        for _ in 0..<3 { player.step(-1); await rest(0.03) }
        await rest(1)
        player.toggle(); await rest(0.4); let at = player.time; await rest(0.5)
        check(!player.isPlaying && abs(player.time - at) < 0.05, "it stands")
        let on = await sounds { player.toggle() }
        check(on.map { $0 < 0.5 } == true && player.time - at < 1, "it goes on", ms(on))
        for name in ["夜の電車", "மழைக்காலம்", "Paper Sun", "Room Tone", "Ogg Pieces", "Opus Pieces", "Hi Res", "Night Drive"] {
            guard let a = album(name) else { check(false, name, "not there"); continue }
            let t = await sounds { player.playNode(a, shuffle: false) }, u = await sounds { player.seek(to: 30) }
            check(t != nil && u != nil && abs(player.time - 30) < 1.5, name, "\(ms(t)), to the middle \(ms(u)), at \(player.time) of \(player.duration)")
        }
    }

    /// One kind of file again and again, after another kind and with nothing of it here.
    private static func ogg() async {
        guard let a = album("Ogg Pieces"), let b = album("Room Tone") else { return check(false, "the albums") }
        UserDefaults.standard.removeObject(forKey: "streamOdd")
        for i in 0..<14 {
            if i % 2 == 0 { if player.isPlaying { player.toggle() }; StreamDesk.shared.store.clear() }
            let first = await sounds { player.playNode(b, shuffle: false) }
            let t = await sounds(3) { player.playNode(a, shuffle: false) }
            let h = ear.heard
            check(t != nil && player.current?.title == "Vorbis One", "ogg \(i)", "\(ms(first)) \(ms(t)) landed \(player.trialLanded) stalled \(player.stalled) playing \(player.isPlaying) at \(player.time) heard \(h.loud) of \(h.all) \(player.current?.title ?? "-") here \(player.current?.file != nil)")
        }
    }

    /// Over a slow line: what a swipe or a tap leads to begins at once, because its start is here.
    private static func near() async {
        guard let a = album("Glass Harbour"), let b = album("Paper Sun") else { return check(false, "the albums") }
        if player.isPlaying { player.toggle() }; StreamDesk.shared.store.clear()
        await lines("rate=1500&lag=60")
        let cold = await sounds { player.playNode(a, shuffle: false) }
        check(cold.map { $0 < 0.6 } == true, "out of nowhere over 1.5 MB/s", ms(cold))
        func here(_ t: Track?) -> Bool { t?.url.map(StreamDesk.shared.isReady) ?? true }
        await until(25) { here(player.peekTrack(1)) && here(player.peekTrack(2)) && here(player.peekGroup(1)) && here(player.peekGroup(-1)) }
        for (name, act) in [("the next", { player.step(1) }), ("the one after", { player.step(1) }), ("back", { player.step(-1) })] as [(String, () -> Void)] { let t = await sounds(8, act); check(t.map { $0 < 0.1 } == true, name, ms(t)); await rest(0.4) }
        await until(25) { here(player.peekGroup(1)) }
        let other = await sounds { player.stepGroup(1) }; check(other.map { $0 < 0.12 } == true, "another album", ms(other))
        let t = b.allTracks[1]; await until(40) { player.current?.file != nil }
        StreamDesk.shared.touch(t.url); await rest(0.1); let tapped = await sounds { player.play(b.allTracks, startAt: 1, context: b) }
        check(tapped != nil, "a tap on one of which nothing is here", ms(tapped))
    }

    /// A song that is begun and moved on in at once, again and again, with nothing of it here yet and with all of it.
    private static func dash() async {
        let albums = ["Glass Harbour", "Paper Sun", "夜の電車", "Night Drive"].compactMap { album($0) }
        guard albums.count == 4 else { return check(false, "the albums") }
        var bad: [String] = [], worst = 0.0
        for i in 0..<48 {
            let a = albums[i % 4], songs = a.allTracks, t = songs[i / 4 % songs.count]
            if i % 8 < 4 { if player.isPlaying { player.toggle() }; StreamDesk.shared.store.clear() }
            let from = CACurrentMediaTime()
            player.play(songs, startAt: i / 4 % songs.count, context: a)
            if i % 3 > 0 { await rest(Double(i % 3) * 0.03) }
            let to = t.duration * [0.28, 0.6, 0.9][i % 3]
            let on = await sounds(4) { player.seek(to: to) }
            worst = max(worst, CACurrentMediaTime() - from)
            await rest(0.12); let x = player.time; await rest(0.12)
            if on == nil || player.time <= x || abs(player.time - to) > 1.5 { bad.append("\(i) \(t.title): \(ms(on)), at \(player.time) for \(to), stalled \(player.stalled), here \(t.file != nil)") }
        }
        check(bad.isEmpty, "begun and jumped at once, 48 times", bad.isEmpty ? "at most \(Int(worst * 1000)) ms" : bad.joined(separator: "; "))
    }

    private static func gap() async {
        guard let a = album("Segue") else { return check(false, "the album") }
        await sounds { player.playNode(a, shuffle: false) }
        for want in 1...2 {
            await sounds { player.seek(to: player.duration - 2.5) }
            await rest(0.4); ear.fresh()
            await rest(4)
            let h = ear.heard
            check(player.current == a.allTracks[want], "on to song \(want + 1)", "\(player.current?.title ?? "-") at \(player.time) of \(player.duration), playing \(player.isPlaying), stalled \(player.stalled)")
            check(h.jump < 0.03 && h.longest < 12, "without a gap", "greatest step \(h.jump), longest silence \(h.longest) samples of \(h.all)")
        }
        await sounds { player.seek(to: player.duration - 1) }
        await rest(2.5)
        check(!player.isPlaying, "it ends at the end")
        // The same again.
        await sounds { player.playNode(a, shuffle: false) }
        player.cycleRepeat(); player.cycleRepeat()
        await sounds { player.seek(to: player.duration - 1.5) }
        await rest(3)
        check(player.current == a.allTracks[0] && player.isPlaying && player.time < 3, "one song over and over", "\(player.current?.title ?? "-") at \(player.time)")
        player.cycleRepeat()
        // Songs of other rates one after the other.
        guard let hi = album("Hi Res") else { return }
        player.play([a.allTracks[0], hi.allTracks[0], a.allTracks[1]], startAt: 0, context: nil)
        await until(5) { ear.heard.loud > 0 }
        for want in [hi.allTracks[0], a.allTracks[1]] {
            await sounds { player.seek(to: player.duration - 1.5) }
            let on = await until(4) { player.current == want && player.time > 0.3 }
            check(on != nil, "into another rate: \(want.title)", ms(on))
        }
    }

    private static func bad() async {
        guard let a = album("Glass Harbour") else { return }
        await lines("rate=45")                               // half of what the song needs
        far.forgetPassing(); await rest(0.6)
        let t = await sounds(20) { player.playNode(a, shuffle: false) }
        check(t != nil, "a slow line: it begins", ms(t))
        let dry = await until(25) { player.stalled }
        check(dry != nil, "it runs dry, and says so", ms(dry))
        ear.fresh(); let at = player.time
        let on = await until(25) { !player.stalled && ear.heard.loud > 4000 }
        check(on != nil && player.time >= at - 0.2 && player.time < at + 3, "and goes on at the same place", "\(ms(on)), \(at) then \(player.time)")
        await lines("rate=0")
        await until(5) { !player.stalled }
        ear.fresh(); await rest(3)
        check(!player.stalled && ear.heard.longest < 4410, "a good line again: it plays through", "longest silence \(ear.heard.longest)")
        // The line breaks off again and again.
        await lines("cut=300000"); far.forgetPassing(); await rest(0.6)
        let c = await sounds(10) { player.playNode(a, shuffle: false); player.step(3) }
        await rest(5)
        check(c != nil && !player.stalled && player.time > 3, "a line that breaks off", "\(ms(c)), at \(player.time)")
        await lines("cut=0")
        // Gone for a while, in the middle.
        await sounds { player.step(1) }
        await lines("down=5"); await rest(1)
        let g = await sounds(20) { player.seek(to: player.duration - 20) }
        check(g != nil, "gone for five seconds", ms(g))
        // A server that thinks for a long time.
        await lines("lag=1500"); far.forgetPassing(); await rest(0.6)
        let l = await sounds(20) { player.playNode(a, shuffle: false) }
        check(l != nil, "answers after a second and a half", ms(l))
        player.step(1); player.step(1); player.step(-1)
        let m = await sounds(20) {}
        check(m != nil && player.current == a.allTracks[1], "changed one's mind meanwhile", "\(ms(m)), \(player.current?.title ?? "-")")
    }

    /// Both servers as if they were reached over the internet in the open, in another network: nothing goes out before the listener has said yes.
    private static func open() async {
        guard let a = album("Glass Harbour"), !far.servers.isEmpty else { return check(false, "the albums") }
        far.forgetPassing(); await rest(0.6)
        Wire.pretend.withLock { [p = Set(ports)] in $0 = p }
        far.met(.free, "cafe", "", "at cafe", true)
        let asked = await until(8) { far.servers.allSatisfy { if case .open = $0.mood { true } else { false } } }
        check(asked != nil, "over an open line: it is asked first", ms(asked))
        Panels.shared.show(.server(far.servers[0].id)); await rest(4)
        check(await sounds(3) { player.playNode(a, shuffle: false) } == nil, "nothing plays before the answer")
        for s in far.servers { far.vouch(s) }
        let good = await until(8) { far.servers.allSatisfy { $0.mood == .fine } }
        check(good != nil, "after a yes they are there", ms(good))
        check(await sounds { player.playNode(a, shuffle: false) } != nil, "and it plays")
        Panels.shared.close(); Wire.pretend.withLock { $0 = [] }
    }

    private static func away() async {
        guard let a = album("Night Drive"), let b = album("Glass Harbour"), let mine = a.allTracks[0].served else { return check(false, "the albums") }
        far.forgetPassing(); await rest(0.6)
        let one = far.server(mine.account), port = one?.account.addresses[0].port ?? 0, other = ports.first { $0 != port }!
        await sounds { player.playNode(a, shuffle: false) }
        await line(port, "down=100"); await rest(0.3)
        let t = await sounds(30) { player.step(2) }
        check(t != nil && player.current == a.allTracks[2], "one server is off: the other one plays it", "\(ms(t)), \(player.current?.title ?? "-")")
        far.refresh(now: true)
        let known = await until(40) { one?.isAway == true }
        check(known != nil, "and it is known to be away", ms(known))
        let u = await sounds { player.playNode(b, shuffle: false) }
        check(u.map { $0 < 1.5 } == true, "another album, at once", ms(u))
        check(FarState.shared.stand(b.allTracks[5]) != .away, "nothing is shown as out of reach")
        // Both are gone. What is here plays.
        await until(6) { b.allTracks[1].file != nil }
        await line(other, "down=100"); far.refresh(now: true)
        await until(60) { far.servers.allSatisfy(\.isAway) }
        check(far.servers.allSatisfy(\.isAway), "both are off")
        let here = b.allTracks.filter { $0.file != nil }
        check(!here.isEmpty && here.count < b.allTracks.count, "some of it is here", "\(here.map(\.title))")
        check(b.allTracks.contains { FarState.shared.stand($0) == .away }, "the rest is shown as out of reach")
        let v = await sounds { player.playNode(b, shuffle: false) }
        check(v != nil, "what is here plays", ms(v))
        var seen: [String] = []
        for _ in 0..<b.allTracks.count { if player.peekTrack(1) == nil { break }; player.step(1); seen.append(player.current?.title ?? "-"); await rest(0.05) }
        check(seen.count == here.filter { $0 != b.allTracks[0] }.count, "and only that is stepped to", "\(seen)")
        // They come back.
        await lines(good)
        let back = await until(60) { far.servers.allSatisfy { !$0.isAway } }
        check(back != nil, "they are found again by themselves", ms(back))
        let w = await sounds { player.playNode(b, shuffle: false); player.step(6) }
        check(w != nil, "and everything plays", ms(w))
    }

    private static func smart() async {
        guard let a = album("Glass Harbour"), let b = album("Paper Sun"), let c = album("Night Drive") else { return check(false, "the albums") }
        let smart = Smart.shared, now = Date.now.timeIntervalSince1970.rounded(), desk = StreamDesk.shared
        far.forgetPassing(); smart.on = false; await rest(0.5)
        func write(_ t: Track, _ ago: Double) { var p = Play(song: t.id); p.started = now - ago * 86_400; p.ended = p.started + 60; p.seconds = 60; p.counted = true; Book.shared.write(p, of: t, "finished") }
        for d in 1...7 { for (i, t) in a.allTracks.prefix(3).enumerated() { write(t, Double(d) - Double(i) * 0.003) } }
        write(c.allTracks[0], 2.5)
        smart.room = 1; smart.on = true
        let t = await until(40) { smart.known.enough && smart.stock.wanted > 0 && smart.stock.here == smart.stock.wanted }
        let n = smart.stock
        check(t != nil, "what is likely is fetched", "\(ms(t)), \(n), \(smart.known)")
        check(a.allTracks.allSatisfy { $0.url.map { desk.isKept($0) } == true }, "three songs of eight were heard: the whole album is here")
        check(n.size <= 1 << 30 && n.size > 0 && !a.allTracks.contains { $0.served.map { far.isKept($0.account, $0.song) } == true }, "within its room, and apart from what was asked for by hand")
        // The same again: nothing moves.
        smart.think(now: true); await rest(1.5); check(smart.stock == n, "worked out again: the same", "\(smart.stock)")
        far.keep([b.allTracks[0].served!], true); await until(10) { far.toCome == 0 }
        smart.on = false; await rest(1)
        check(!a.allTracks.contains { $0.url.map { desk.isKept($0) } == true } && a.allTracks.allSatisfy { $0.file != nil }, "switched off: none is here to stay, all still pass through")
        check(b.allTracks[0].url.map { desk.isKept($0) } == true, "what was asked for by hand stays")
        far.keep([b.allTracks[0].served!], false)
    }

    private static func book() async {
        guard let t = album("Room Tone")?.allTracks.first else { return check(false, "the album") }
        let f = FileManager.default.temporaryDirectory.appending(path: "book-\(UUID().uuidString).sqlite"), b = Book(f), at = Date.now.timeIntervalSince1970.rounded()
        var p = Play(song: t.id); p.started = at; p.seconds = 31; p.counted = true; p.how = "picked"
        b.write(p, of: t, "playing"); p.seconds = 64.23; p.pauses = 2; p.ended = at + 70; b.write(p, of: t, "finished")
        var q = p; q.started = at + 100; q.counted = false; q.seconds = 4; b.write(q, of: t, "skipped")
        let rows = await b.ask { db in try (db.one("SELECT COUNT(*) FROM plays")?.int, db.one("SELECT seconds FROM plays WHERE counted = 1")?.real, db.one("SELECT plays FROM song_stats")?.int, db.one("SELECT skips FROM song_stats")?.int, db.one("SELECT songs FROM sittings")?.int, db.one("SELECT SUM(plays) FROM hours")?.int, db.one("SELECT COUNT(*) FROM history")?.int) }
        check(rows.map { $0.0 == 2 && $0.1 == 64.2 && $0.2 == 1 && $0.3 == 1 && $0.4 == 2 && $0.5 == 1 && $0.6 == 2 } == true, "a play written twice is one play, and the views add up", "\(String(describing: rows))")
        let e = await b.ask(Book.entries), h = await b.ask { try Book.past($0, days: 1) }
        check(e?.count == 1 && e?[0].count.plays == 1 && e?[0].id == t.id && h?.map(\.weight) == [1.3, -0.4], "read as it is needed", "\(h?.map(\.weight) ?? [])")
        // How much a play takes on the disk.
        let days = 5000
        b.later { db in try db.whole { for i in 0..<days { try db.run("INSERT INTO plays(song, started, ended, seconds, source, how, origin, output, device) SELECT 1, ?, ?, 200, 'album', 'next', 'passing', 'headphones', 'iPhone'", [.of(at - Double(i) * 300), .of(at)]) } } }
        let size = await b.ask { try $0.one("SELECT page_count * page_size FROM pragma_page_count(), pragma_page_size()")?.int ?? 0 } ?? 0
        check(size > 0 && size < 900_000, "five thousand plays", "\(size / 1000) KB")
        let c = ContinuousClock.now; _ = await b.ask(Book.entries); let took = ContinuousClock.now - c; check(took < .milliseconds(60), "read in", "\(took)")
        let odd = f.appendingPathExtension("odd"); try? Data("no database at all, only words, and enough of them to be sure of it".utf8).write(to: odd)
        let d = Book(odd); d.write(p, of: t, "finished"); let left = await d.ask { try $0.one("SELECT COUNT(*) FROM plays")?.int }
        let aside = (try? FileManager.default.contentsOfDirectory(atPath: odd.deletingLastPathComponent().path(percentEncoded: false)))?.contains { $0.contains(".odd.damaged-") } == true
        check(left == 1 && aside, "a damaged one is put aside, and a new one begun")
    }

    private static func keep() async {
        guard let a = album("夜の電車") else { return check(false, "the album") }
        let songs = a.allTracks.compactMap(\.served)
        far.keep(songs, true)
        let t = await until(30) { far.toCome == 0 && a.allTracks.allSatisfy { FarState.shared.stand($0) == .kept } }
        check(t != nil, "an album is kept", ms(t))
        await lines("down=40"); far.forgetPassing()
        for (i, s) in a.allTracks.enumerated() { let t = await sounds { player.play(a.allTracks, startAt: i, context: a) }; check(t.map { $0 < 0.5 } == true, "without a line: \(s.title)", ms(t)) }
        await lines(good)
        far.keep(songs, false); await rest(0.5)
        check(a.allTracks.allSatisfy { FarState.shared.stand($0) != .kept }, "no longer kept")
    }

    /// Songs on the phone among those of a server, and Crescendo switched while they sound.
    private static func mix() async {
        guard let a = album("Glass Harbour") else { return }
        await sounds { player.playNode(a, shuffle: false) }
        await rest(1); ear.fresh()
        Sound.shared.turn(true); await rest(1.2)
        check(player.isPlaying && ear.heard.loud > 20000 && player.time > 1.5, "Crescendo on while it plays", "at \(player.time)")
        Sound.shared.turn(false); await rest(1.2)
        check(player.isPlaying && !player.stalled && player.time > 2.5, "and off", "at \(player.time)")
        guard let own = library.allSongs.first(where: { !$0.isServed && $0.duration > 20 }) else { say("no song of the phone's own"); return }
        player.level = 0                                     // Apple's player is not made silent by the trial
        player.play([own, a.allTracks[0], own], startAt: 0, context: nil); await rest(1.5)
        check(player.current == own && player.time > 0.5, "one of the phone's own", "at \(player.time)")
        player.step(1); await rest(1.5); check(player.current == a.allTracks[0] && player.time > 0.5, "then one of a server", "at \(player.time)")
        player.step(1); await rest(1.5); check(player.current == own && player.time > 0.5, "and back", "at \(player.time)")
        player.play([own], startAt: 0, context: nil); await rest(1.5); check(!player.trialOnDeck && player.time > 0.5, "alone it has Apple's player", "at \(player.time)")
        player.toggle(); player.level = 1
    }

    private static func listsPart() async {
        guard let a = album("Paper Sun"), let t = a.allTracks.first else { return }
        let lists = Playlists.shared
        lists.favourite(t, true); await rest(1.5)
        check(lists.isFavourite(t) && far.servers.allSatisfy { $0.catalogue.loved.count > 0 }, "a heart goes to every server that has the song", "\(far.servers.map { $0.catalogue.loved.count })")
        far.refresh(now: true); await rest(2)
        check(lists.isFavourite(t), "and stays after they have been asked")
        lists.favourite(t, false); await rest(1.5)
        check(!lists.isFavourite(t) && far.servers.allSatisfy { !$0.catalogue.loved.contains { id in t.served!.song == id } }, "and is taken back")
        let name = "Rehearsal"
        lists.make(name, a.allTracks); await rest(3)
        guard let p = lists.all.first(where: { $0.name == name }) else { return check(false, "a playlist is made") }
        check(p.served != nil && p.songs.count == a.allTracks.count, "a playlist is made on the server", "\(p.id.prefix(12)) \(p.songs.count)")
        if let more = album("Glass Harbour")?.allTracks.prefix(2) { lists.add(Array(more), to: p.id); await rest(2) }
        far.refresh(now: true); await rest(3)
        check(lists.all.first { $0.id == p.id }?.songs.count == a.allTracks.count + 2, "two more in it", "\(lists.all.first { $0.id == p.id }?.songs.count ?? -1)")
        lists.delete(p.id); await rest(2); far.refresh(now: true); await rest(2)
        check(!lists.all.contains { $0.name == name }, "and gone again")
    }
}
#endif
