// Holds every kind of server in `Services.all` to the same promises. See README.md.
import AVFoundation
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
struct Login: Decodable { var user: String, password: String }
let env = ProcessInfo.processInfo.environment, what = CommandLine.arguments.dropFirst().first ?? "reads"
let login = try JSONDecoder().decode(Login.self, from: Data(contentsOf: URL(filePath: env["LOGIN"]!)))
let music = URL(filePath: env["MUSIC"]!).resolvingSymlinksInPath()
/// kind of server → where it really is, and where the bad line to it begins.
let places: [String: (straight: Int, bad: Int)] = ["jellyfin": (18096, 28097), "navidrome": (14533, 24534)]
try? FileManager.default.removeItem(at: StreamPlaces.root)
for d in [StreamPlaces.data, StreamPlaces.caches] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }

nonisolated(unsafe) var bad = 0
func check(_ ok: Bool, _ w: String) { if ok { print("  ok  ", w) } else { print("  BAD ", w); bad += 1 } }
func since(_ c: ContinuousClock.Instant) -> String { let d = ContinuousClock.now - c; return String(format: "%.0f ms", Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15) }
func rest(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
@discardableResult func until(_ most: Double, isolation: isolated (any Actor)? = #isolation, _ f: () -> Bool) async -> Bool { let c = ContinuousClock.now; while !f() { if c.duration(to: .now) > .seconds(most) { return false }; await rest(0.03) }; return true }

/// A song from a place on, as the player takes it.
func pcm(_ b: SongBytes?, at s: Double, length: Double, most: Int = .max, patience: Double = 25) -> (samples: [Float], rate: Double, length: Double)? {
    guard let b else { return nil }
    let more = DispatchSemaphore(value: 0), r = StreamReader(b, at: s, length: length) { more.signal() }
    defer { r.close() }
    var out: [Float] = []
    while out.count / 2 < most {
        let n = r.take(min(4096, most - out.count / 2)) { a, b, k in for i in 0..<k { out.append(a[i]); out.append(b[i]) } }
        if n == 0 { switch r.state { case .over: return (out, r.rate, r.length); case .broken: return nil; case .waiting, .opening: if more.wait(timeout: .now() + patience) == .timedOut { return nil }; case .flowing: continue } }
    }
    return (out, r.rate, r.length)
}
/// The same from the file, as Apple's own reader has it.
func truth(_ u: URL, at s: Double = 0) -> [Float] {
    let f = try! AVAudioFile(forReading: u, commonFormat: .pcmFormatFloat32, interleaved: false); f.framePosition = AVAudioFramePosition(s * f.processingFormat.sampleRate)
    var out: [Float] = []; let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 65536)!
    while (try? f.read(into: b)) != nil, b.frameLength > 0 { let l = b.floatChannelData![0], r = b.floatChannelData![min(1, Int(b.format.channelCount) - 1)]; for i in 0..<Int(b.frameLength) { out.append(l[i]); out.append(r[i]) } }
    return out
}
func apart(_ a: ArraySlice<Float>, _ b: ArraySlice<Float>) -> Float { a.isEmpty || b.isEmpty ? 9 : zip(a, b).reduce(0) { max($0, abs($1.0 - $1.1)) } }
/// How far apart the sound from the middle is from the file's; a compressed song may land differently, as Apple's own reader does.
func apart(_ x: [Float], in t: [Float], _ f: URL, at s: Double, _ rate: Double) -> Float { min(apart(x[...], t[min(t.count, Int(s * rate) * 2)...]), apart(x[...], truth(f, at: s)[...])) }
/// How many seconds from where it should be that sound is found in the file; nil: nowhere within two seconds.
func off(_ x: [Float], in t: [Float], at s: Double, _ rate: Double) -> Double? {
    let want = Int(s * rate), n = min(30000, x.count / 2 - 500); guard n > 100 else { return nil }
    for d in 0..<Int(rate * 2) { for o in d == 0 ? [0] : [d, -d] where want + o + 500 >= 0 && want + o + 500 + n <= t.count / 2 {
        var i = 0; while i < n, abs(x[(500 + i) * 2] - t[(want + o + 500 + i) * 2]) < 0.01 { i += 1 }; if i == n { return Double(o) / rate } } }
    return nil
}
/// A file by the end of its name.
func original(_ name: String) -> URL? {
    for case let u as URL in FileManager.default.enumerator(at: music, includingPropertiesForKeys: nil)! where u.lastPathComponent.precomposedStringWithCanonicalMapping.hasSuffix(name.precomposedStringWithCanonicalMapping) { return u }
    return nil
}
func original(_ s: RemoteSong) -> URL? {
    for case let u as URL in FileManager.default.enumerator(at: music, includingPropertiesForKeys: nil)! where ["flac", "m4a", "mp3", "wav", "ogg", "opus"].contains(u.pathExtension) && u.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping.hasSuffix(" " + s.title.precomposedStringWithCanonicalMapping) { return u }
    return nil
}
func same(_ a: URL?, _ b: URL?) -> Bool { guard let a, let b, let x = try? Data(contentsOf: a), let y = try? Data(contentsOf: b) else { return false }; return x == y }
/// How the bad line behaves from now on; what was asked over it so far.
@discardableResult func line(_ port: Int, _ q: String) -> [String] { (try? String(contentsOf: URL(string: "http://127.0.0.1:\(port)/_ctl?\(q)")!, encoding: .utf8)).map { $0.split(separator: "\n").map(String.init) } ?? [] }

let desk = StreamDesk.shared
desk.set(StreamDesk.Wishes())

// ---------- What needs no server ----------
if what == "alone" {
    print("what needs no server")
    check(Finder.places("nas").map(\.absoluteString) == ["https://nas", "http://nas", "http://nas:8096", "http://nas:4533", "http://nas.local:8096", "http://nas.local:4533"], "a bare name")
    check(Finder.places("https://a.b/jf/web/#/home").first?.absoluteString == "https://a.b/jf", "copied from a browser")
    check(Finder.places("1.2.3.4:99").map(\.absoluteString) == ["https://1.2.3.4:99", "http://1.2.3.4:99"], "with a port"); check(Finder.places("not a place").isEmpty && Finder.places("ftp://x").isEmpty && Finder.places("").isEmpty, "no address")
    check(seconds("2026-12-31T19:47:15.4378203Z") == 1_798_746_435 && seconds("2027-01-01T01:17:15+05:30") == 1_798_746_435 && seconds(nil) == 0 && seconds("rubbish that is long enough") == 0, "dates")
    var sp = Spans(); for r in [10..<20, 30..<40, 0..<5, 20..<30] as [Range<Int64>] { sp.add(r) }; check(sp.all == [0..<5, 10..<40] && sp.hole(10) == 40 && sp.hole(5) == 5 && sp.count == 35 && sp.run(12) == 28, "stretches of a file")
    var rnd = SystemRandomNumberGenerator(), flags = [Bool](repeating: false, count: 400), many = Spans(), right = true
    for _ in 0..<600 { let a = Int.random(in: 0..<400, using: &rnd), b = min(400, a + Int.random(in: 0..<25, using: &rnd)); many.add(Int64(a)..<Int64(b)); for i in a..<b { flags[i] = true }; if many.count != Int64(flags.filter { $0 }.count) || (0..<400).contains(where: { (many.run(Int64($0)) > 0) != flags[$0] }) { right = false } }; check(right, "stretches, six hundred by chance")
    let inside = ["10.0.0.4", "192.168.1.20", "172.16.0.1", "172.31.255.1", "127.0.0.1", "::1", "fe80::1%en0", "fd12:3456::9", "169.254.3.4", "fd7a:115c:a1e0::1", "::ffff:192.168.1.5"], outside = ["8.8.8.8", "172.32.0.1", "172.15.0.1", "192.169.1.1", "100.128.0.1", "100.63.0.1", "100.100.1.2", "2001:db8:1:2::5", "::ffff:8.8.8.8", "", "x"]
    do { let s = SongStore(passing: StreamPlaces.caches.appending(path: "T"), lasting: StreamPlaces.data.appending(path: "T")); for i in 0..<4 { let n = SongStore.Name(account: "a", song: "t\(i)", quality: .high), p = s.place(n).appendingPathExtension("part"); try! Data(count: 1000).write(to: p); s.landed(n, from: p, kind: "mp3", kept: false) }
        s.shrink(to: 0, but: [("a", "t0"), ("a", "t2")]); check(s.has("a", "t0") && s.has("a", "t2") && !s.has("a", "t1") && !s.has("a", "t3"), "no room at all: the song that plays and the next one stay") }
    do { // The list of the servers is there and cannot be understood: whose songs are on the disk is not known, so none of them goes.
        let st = StreamDesk.shared.store, n = SongStore.Name(account: "lostlost", song: "x", quality: .original), part = st.place(n).appendingPathExtension("part"); try! Data(count: 1000).write(to: part); st.landed(n, from: part, kind: "mp3", kept: true)
        try! Data("[{\"id\": \"lostl".utf8).write(to: Accounts.file); Streams.shared.start(Streams.read() ?? []); await rest(0.6)
        check(st.isKept("lostlost", "x") && st.whole("lostlost", "x").map { FileManager.default.fileExists(atPath: $0.url.path(percentEncoded: false)) } == true, "a damaged list of servers: the songs that were kept stay")
        check(Accounts.sure() == nil, "and it is known to be damaged"); let a = Account(id: "goodgood", kind: "jellyfin", server: "y", user: "x", addresses: [URL(string: "http://127.0.0.1")!]); Accounts.write([a]); check(Accounts.sure() == ["goodgood"], "a good one is not")
        let d = try! Data(contentsOf: Accounts.file); try! (d.dropLast(2) + Data(",{\"id\":\"halfhalf\"}]".utf8)).write(to: Accounts.file); check(Accounts.sure() == nil && Accounts.read()?.map(\.id) == ["goodgood"], "one of two that cannot be understood: the other one is there, and nothing is tidied")
        st.tidy([]); check(!st.has("lostlost", "x"), "one that is known to be gone is tidied away"); try? FileManager.default.removeItem(at: Accounts.file)
    }
    check(inside.allSatisfy { Wire.near($0) } && !outside.contains { Wire.near($0) } && Wire.near("2001:db8:1:2::5", "2001:db8:1:2:aaaa::7") && !Wire.near("2001:db8:1:2::5", "2001:db8:1:3::7"), "which addresses are in the house")
    check(Wire.near("100.100.1.2", "100.64.0.9") && !Wire.near("100.100.1.2", "192.168.1.3"), "a tunnel's numbers count between two that both have one")
    check(["music.example.com", "a.co.uk", "nas.example.com."].allSatisfy { Wire.isPublic($0) } && !["nas", "nas.local", "nas.fritz.box", "pi.tail1234.ts.net", "192.168.1.4", "::1", "fe80::1", "localhost", "x.home.arpa", ""].contains { Wire.isPublic($0) }, "which names everybody knows")
    // What an older or a newer version wrote.
    let old = Data(#"[{"id":"abc","kind":"jellyfin","addresses":["http://x"]},{"rubbish":1},{"id":"q","kind":"later","server":"s","user":"u","addresses":["http://y"],"new":true}]"#.utf8)
    let read = try JSONDecoder().decode(Lenient<Account>.self, from: old).all; check(read.map(\.id) == ["abc", "q"] && read[1].kindName == "later", "servers of other versions")
    let id = SongStore.Name(account: "a", song: "x/ü~%_1", quality: .high)
    let store = SongStore(passing: StreamPlaces.caches.appending(path: "S"), lasting: StreamPlaces.data.appending(path: "S"))
    func put(_ n: SongStore.Name, _ size: Int, kept: Bool = false) { let p = store.place(n).appendingPathExtension("part"); try! Data(count: size).write(to: p); store.landed(n, from: p, kind: "mp3", kept: kept) }
    put(id, 100); check(SongStore(passing: store.passing, lasting: store.lasting).whole("a", id.song)?.quality == .high, "any id is a file's name, and found again")
    for i in 0..<10 { put(.init(account: "a", song: "s\(i)"), 1000); await rest(0.005) }
    put(.init(account: "a", song: "k"), 5000); store.keep("a", "k", true); store.used(.init(account: "a", song: "s0")); store.hold(.init(account: "a", song: "s1"), true)
    store.shrink(to: 3200); check(store.has("a", "s0") && store.has("a", "s1") && store.has("a", "s9") && !store.has("a", "s2") && !store.has("a", "s8") && store.isKept("a", "k") && store.room == (5000, 3000), "makes room: the last heard, the one in use and the kept ones stay \(store.room)")
    // One kept while it is heard: the copy to listen to is there last, and the kept one stays.
    put(.init(account: "a", song: "both"), 700, kept: true); put(.init(account: "a", song: "both"), 700); check(store.isKept("a", "both") && store.whole("a", "both").map { $0.url.path.hasPrefix(store.lasting.path) && FileManager.default.fileExists(atPath: $0.url.path) } == true, "kept and heard at the same time: the kept one stays"); store.drop(.init(account: "a", song: "both"))
    do {          // the same songs in several places
        func e(_ t: String, _ n: Int, _ al: String = "Blue Hour", _ ar: String = "The Tides", _ s: Double = 200, _ w: Int = 0) -> Twins.Entry { .init(title: t, artist: ar, albumArtist: ar, album: al, track: n, disc: 1, duration: s, worth: w) }
        typealias P = Twins.Place
        let one = [e("Dawn", 1), e("Noon", 2)], two = [e("dawn", 1), e("Noon", 2), e("Dusk", 3)], three = [e("Dawn (feat. Someone)", 1, "Blue Hour", "The Tides", 201.4)]
        var a = Twins.match([[], one, two, three], own: true)
        check(a.shown[1] == [P(list: 2, at: 0), P(list: 2, at: 1)] && a.shown[2] == [0, 1, 2].map { P(list: 2, at: $0) } && a.shown[3] == [P(list: 2, at: 0)], "three servers: the one that has most of the album shows it, whole")
        a = Twins.match([one, two], own: true); check(a.shown[0] == [P(list: 0, at: 0), P(list: 0, at: 1)] && a.shown[1] == [P(list: 0, at: 0), P(list: 0, at: 1), P(list: 1, at: 2)], "the device's own songs come first, what they lack is added")
        a = Twins.match([[], [e("Dawn", 1, "Blue Hour", "The Tides", 200, 320)], [e("Dawn", 1, "Blue Hour", "The Tides", 200, 5000)]], own: true); check(a.shown[1] == [P(list: 2, at: 0)], "as many songs on both: the better quality")
        a = Twins.match([[], one, one], own: true); check(a.shown[2] == [P(list: 1, at: 0), P(list: 1, at: 1)], "all the same: the server signed in to first")
        a = Twins.match([[], [e("Dawn", 1)], [e("Dawn", 1, "Blue Hour", "The Tides", 231), e("Dawn", 1, "Best Of"), e("Dawn (Live)", 1), e("Dawn", 1, "Blue Hour", "Other People"), e("Dawn", 4)]], own: true); check(a.shown[2].enumerated().allSatisfy { $1 == P(list: 2, at: $0) }, "another length, album, version, artist or number is another song")
        a = Twins.match([[], [e("Où est", 1, "L’été & Co", "Zoë")], [e("Ou Est", 1, "L'ete and Co", "ZOE")]], own: true); check(a.shown[1] == [P(list: 1, at: 0)] && a.shown[2] == [P(list: 1, at: 0)], "written in another way, the same")
        a = Twins.match([[], [e("மழை", 1, "மழைக்காலம்", "கடல்")], [e("மழு", 1, "மழைக்காலம்", "கடல்"), e("மழை", 1, "மழைக்காலம்", "கடல்")]], own: true); check(a.shown[2] == [P(list: 2, at: 0), P(list: 1, at: 0)] || a.shown[1] == [P(list: 2, at: 1)], "in Tamil a vowel makes another title")
        a = Twins.match([[], [e("夜の電車", 1, "駅")], [e("夜の電車", 1, "駅")]], own: true); check(a.shown[2] == [P(list: 1, at: 0)], "in Japanese")
        a = Twins.match([[], [e("Song", 1, "", "A")], [e("Song", 1, "", "A")]], own: true); check(a.shown[2] == [P(list: 1, at: 0)], "without an album")
        let many = (0..<30_000).map { e("Song \($0)", $0 % 12 + 1, "Album \($0 / 12)", "Artist \($0 / 120)") }, t = ContinuousClock.now; a = Twins.match([[], many, many], own: true); check(a.shown[2].allSatisfy { $0.list == 1 } && t.duration(to: .now) < .seconds(2), "two servers with 30 000 songs each: \(since(t))")
    }
    do {          // songs that were begun and left take room too
        let s = SongStore(passing: StreamPlaces.caches.appending(path: "p2"), lasting: StreamPlaces.data.appending(path: "l2"))
        func part(_ n: String, _ days: Double) -> URL { let u = s.place(.init(account: "a", song: n, quality: .original)).appendingPathExtension("part"); try! Data(count: 100_000).write(to: u); try! FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-days * 86_400)], ofItemAtPath: u.path(percentEncoded: false)); return u }
        func there(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path(percentEncoded: false)) }
        let new = part("new", 0), mid = part("mid", 3), old = part("old", 20), used = part("used", 5)
        s.hold(.init(account: "a", song: "used", quality: .original), true)
        s.shrink(to: 8 * 150_000); check(there(new) && !there(mid) && !there(old) && there(used), "begun and left: an eighth of the room, and the one in use stays")
        s.clear(); check(!there(new) && there(used), "cleared, but for the one in use")
    }
    store.keep("a", "k", false); check(store.room.kept == 0 && store.has("a", "k"), "no longer kept, still there"); store.clear(); check(!store.has("a", "k") && store.has("a", "s1"), "cleared"); store.forget("a"); check(store.all("a").isEmpty && SongStore(passing: store.passing, lasting: store.lasting).all("a").isEmpty, "forgotten")
    // A large library.
    var big = Catalogue(); big.songs = (0..<50_000).map { i in RemoteSong(id: "id\(i)-0123456789abcdef", title: "Title \(i) மழை", artist: "Artist \(i / 40)", album: "Album \(i / 12)", albumArtist: "Artist \(i / 40)", albumID: "al\(i / 12)", track: i % 12 + 1, disc: 1, year: 2000, duration: 201.52, added: 1.7e9, kind: "flac", size: 30_000_000, bitRate: 900, cover: "c\(i / 12)", words: true, gain: -7.5, peak: 0.98) }; big.lists = [RemoteList(id: "l", name: "A\tb\n", songs: ["id1"])]; big.loved = ["id3"]; big.mark = "m"
    var c = ContinuousClock.now; CatalogueFile.write(big, "big"); print("    50 000 songs written in \(since(c))"); c = .now; let back = CatalogueFile.read("big"); check(back == big, "50 000 songs read in \(since(c))")
    try Data("cadence songs 1\nhalf a li".utf8).write(to: StreamPlaces.data.appending(path: "server-cut.songs")); check(CatalogueFile.read("cut")?.songs.isEmpty == true && CatalogueFile.read("none") == nil, "a file cut short")
    finish()
}

/// Into the middle of a song of which nothing is said to be there: how near it lands, and whether it ends where it should.
if what == "habits" { habits(); finish() }
if what == "jumps" {
    final class Far: ByteSource, @unchecked Sendable { let d: Data, kind: String, whole: URL? = nil; var asked = 0; init(_ u: URL) { d = try! Data(contentsOf: u); kind = u.pathExtension }; var size: Int64 { Int64(d.count) }
        func read(_ to: UnsafeMutableRawPointer, at: Int64, count: Int) -> Int { let n = max(0, min(count, d.count - Int(at))); if n > 0 { d.copyBytes(to: to.assumingMemoryBound(to: UInt8.self), from: Int(at)..<Int(at) + n) }; asked += n; return n }; func has(_ r: Range<Int64>) -> Bool { false }; func cancel() {} }
    for u in (FileManager.default.enumerator(at: music, includingPropertiesForKeys: nil)!.allObjects as! [URL]) where ["mp3", "flac"].contains(u.pathExtension) {
        let t = truth(u), b = Far(u), rate = try AVAudioFile(forReading: u).processingFormat.sampleRate, long = Double(t.count) / 2 / rate; var offs: [Double?] = [], ends: [Double] = [], most = 0
        for k in 1..<8 { let f = try SongFile(b), at = (long * Double(k) / 8 * 10).rounded() / 10; b.asked = 0; f.framePosition = Int64(at * rate); let p = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 32768)!; try f.read(into: p); most = max(most, b.asked)
            let l = p.floatChannelData![0], r = p.floatChannelData![1]; let o = off((0..<Int(p.frameLength)).flatMap { [l[$0], r[$0]] }, in: t, at: at, rate); offs.append(o)
            if env["SHOW"] != nil, o == nil { let k = Int(p.frameLength); var q = Double(k), p2 = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 4096)!; let g = try SongFile(b); g.framePosition = f.framePosition - Int64(k); while true { try g.read(into: p2); if p2.frameLength == 0 { break }; q += Double(p2.frameLength) }; q -= Double(k); _ = p2; p2 = p
                let near = Int(((long + 0.016 - q / rate) * rate).rounded()); var best = (9e9, 0, 0); for c in near - 1300...near + 1300 where c >= 0 && c + k < t.count / 2 { var sum = 0.0; for i in stride(from: 2000, to: k - 10, by: 37) { sum += Double(abs(l[i] - t[(c + i) * 2])) }; if sum < best.0 { best = (sum, c, 0) } }
                let e = (0..<min(k, t.count / 2 - best.1)).filter { abs(l[$0] - t[(best.1 + $0) * 2]) > 0.01 }; print("    at \(at): really \(Double(best.1) / rate - at) off, \(e.count) samples differ, first \(e.prefix(3)), last \(e.suffix(3)), of \(k)") }
            var n = Double(p.frameLength); while true { try f.read(into: p); if p.frameLength == 0 { break }; n += Double(p.frameLength) }; ends.append(n / rate + at + (o ?? 0) - long) }
        check(offs.allSatisfy { $0 != nil && abs($0!) < (u.pathExtension == "flac" ? 0.0001 : 0.7) } && ends.allSatisfy { abs($0) < 0.06 }, "\(u.lastPathComponent): off by \(offs.map { $0.map { String(format: "%.3f", $0) } ?? "?" }.joined(separator: " ")) s, ends late by \(ends.map { String(format: "%.3f", $0) }.joined(separator: " ")), \(most >> 10) kB read of \(b.d.count >> 10)")
    }
    finish()
}

// ---------- Signing in ----------
struct Host { let name: String, found: Found, service: any MusicService, account: Account, secret: Secret, bad: Int; var all = Catalogue() }
var hosts: [Host] = []
for type in Services.all {
    guard let p = places[type.kind.id] else { check(false, "no test server for \(type.kind.name)"); continue }
    let u = URL(string: "http://127.0.0.1:\(p.straight)")!, f = try await Finder.ask(u); check(f.kind == type.kind.id && f.url == u && !f.version.isEmpty, "\(f.kindName) \(f.version) says who it is")
    let (a, k) = try await type.enter(f, user: login.user, password: login.password)
    var h = Host(name: type.kind.id, found: f, service: type.init(a, k), account: a, secret: k, bad: p.bad)
    let c = ContinuousClock.now; h.all = try await h.service.catalogue(nil) { _ in }
    check(h.all.songs.count == 34, "\(h.name): \(h.all.songs.count) songs in \(since(c))")
    desk.set(h.name, h.service); desk.set(h.name, songs: h.all.songs); hosts.append(h)
}
func finish() -> Never { print(bad == 0 ? "ALL GOOD" : "\(bad) BAD"); exit(bad == 0 ? 0 : 1) }

/// Whether everybody with an account on the server sees this list; nil if it does not say.
@MainActor func open(_ h: Host, _ list: String) async -> Bool? {
    func all(_ d: Any) -> [String: Any] { d as? [String: Any] ?? [:] }
    func ask(_ w: Wire, _ r: URLRequest) async -> [String: Any] { all((try? await w.data(r).0).flatMap { try? JSONSerialization.jsonObject(with: $0) } as Any) }
    if let j = h.service as? Jellyfin { return await ask(j.wire, j.wire.request("/Playlists/\(Wire.part(list))"))["OpenAccess"] as? Bool }
    let w = Wire(h.account.addresses[0], trusted: h.account.trusted); defer { w.close() }
    let r = w.request("/rest/getPlaylist.view", [("u", h.account.user), ("t", h.secret.token), ("s", h.secret.salt), ("v", "1.16.1"), ("c", "checks"), ("f", "json"), ("id", list)])
    let l = all(all(await ask(w, r)["subsonic-response"] as Any)["playlist"] as Any)
    return l["id"] == nil ? nil : l["public"] as? Bool ?? false          // Navidrome only says it of those that are public
}

/// What is asked and told, of every kind.
if what == "asks" {
    for h in hosts { print("asked and told:", h.name); let s = h.service, all = h.all
        check(Set(all.songs.map(\.cover)).count == 10 && all.songs.allSatisfy { !$0.title.isEmpty && !$0.album.isEmpty && !$0.albumArtist.isEmpty && $0.track > 0 && $0.year > 2000 && $0.duration > 10 && $0.added > 1e9 && !$0.kind.isEmpty }, "every song is described")
        check(Set(all.songs.filter { $0.album == "Night Drive" }.map(\.albumArtist)) == ["Various Artists"] && all.songs.filter { $0.album == "Glass Harbour" && $0.disc == 2 }.count == 3, "several singers, several discs")
        let c = ContinuousClock.now, two = try await s.catalogue(all) { _ in }; check(two.songs == all.songs, "asked again, nothing new, \(since(c))")
        let a = all.songs[0].id, b = all.songs[1].id, d = all.songs[2].id, before = Set(all.loved)
        try await s.tell(.love(a, true)); try await s.tell(.love(b, true)); check(Set(try await s.catalogue(all) { _ in }.loved) == before.union([a, b]), "loved")
        try await s.tell(.love(a, false)); try await s.tell(.love(b, false)); check(Set(try await s.catalogue(all) { _ in }.loved) == before.subtracting([a, b]), "and no longer")
        let p = try await s.make("மழை / 夜 & co", [a, b, d]); func now() async throws -> RemoteList? { try await s.catalogue(all) { _ in }.lists.first { $0.id == p } }
        var n = try await now(); check(n?.songs == [a, b, d] && n?.name == "மழை / 夜 & co", "a list is made")
        var seen = await open(h, p); check(seen == false, "nobody else sees it: \(seen.map { !$0 ? "no" : "everybody does" } ?? "it does not say")")
        try await s.tell(.arrange([d, a, b], list: p)); n = try await now(); check(n?.songs == [d, a, b], "arranged")
        try await s.tell(.remove([a], list: p)); n = try await now(); check(n?.songs == [d, b], "one taken out")
        try await s.tell(.add([a, b], list: p)); n = try await now(); check(n?.songs == [d, b, a], "one added, none twice \(n?.songs.map { [a: "a", b: "b", d: "d"][$0] ?? "?" } ?? ["no list"])")
        // Again and again, one straight after the other: nothing may be lost between them.
        var wrong = 0, want = [d, b, a]; for i in 0..<15 { let x = [a, b, d][i % 3]; try await s.tell(.remove([x], list: p)); try await s.tell(.add([x], list: p)); want.removeAll { $0 == x }; want.append(x); if try await now()?.songs != want { wrong += 1; want = try await now()?.songs ?? [] } }; await rest(1); if try await now()?.songs != want { wrong += 100 }; check(wrong == 0, "thirty changes in a row, \(wrong) wrong")
        try await s.tell(.rename(list: p, "Other")); n = try await now(); check(n?.name == "Other" && n?.songs.count == 3, "renamed"); seen = await open(h, p); check(seen == false, "and nobody else after all of that: \(seen.map { !$0 ? "no" : "everybody does" } ?? "it does not say")")
        try await s.tell(.remove([a, b, d], list: p)); n = try await now(); check(n?.songs == [], "emptied")
        try await s.tell(.drop(list: p)); n = try await now(); check(n == nil, "gone")
        try await s.tell(.began(a)); try await s.tell(.played(a, at: Date.now.timeIntervalSince1970 - 100)); check(true, "played")
        let w = all.songs.first { $0.title == "Salt Line" }!; check(try await s.words(w.id)?.hasPrefix("[00:00.00]Salt Line 1\n[00:06.00]") == true, "words"); check(try await s.words(all.songs.first { $0.title == "Room One" }!.id) == nil, "no words")
        check((await StreamCovers.shared.data(h.name, w.cover, px: 300)?.count ?? 0) > 1000, "cover"); let none = await StreamCovers.shared.data(h.name, "nonsense/x", px: 300); check(none == nil, "no cover")
        do { _ = try await s.words("nonsense-" + a); check(true, "nonsense is answered") } catch { check((error as? StreamError)?.passing == false, "nonsense is not asked for again: \(error)") }
    }
    print("found:"); for (typed, kind) in [("127.0.0.1:18096", "jellyfin"), ("http://127.0.0.1:14533/app/", "navidrome"), ("localhost:18096/web/#/home", "jellyfin")] { let c = ContinuousClock.now, f = try? await Finder.look(typed); check(f?.kind == kind, "\(typed) \(since(c))") }
    for typed in ["127.0.0.1:9", "example.invalid"] { do { _ = try await Finder.look(typed); check(false, typed) } catch { check(error as? StreamError == .unreachable, "\(typed): \(error)") } }
    let t = await Services.of("jellyfin")!.ticket(hosts[0].found); check(t?.code.count == 6, "a number to sign in with"); if let t { let e = try await Services.of("jellyfin")!.enter(hosts[0].found, t); check(e == nil, "nobody has typed it in") }
    // Last, since a server may be cross about it for a while.
    for h in hosts { let type = Services.of(h.name)!
        do { _ = try await type.enter(h.found, user: login.user, password: "wrong"); check(false, "a wrong password") } catch { check(error as? StreamError == .refused, "\(h.name): a wrong password is refused: \(error)") }
        let w = type.init(h.account, Secret(token: "wrong", salt: "x")); desk.set("wrong", w); desk.set("wrong", songs: [h.all.songs[0]]); let u = StreamDesk.url("wrong", h.all.songs[0].id), f = desk.file(u)!; desk.plan([u])
        await until(20) { desk.here(u) != nil || f.fault == .refused && !f.state.contains("again true") }; check(f.fault == .refused && desk.here(u) == nil || same(desk.here(u), original(h.all.songs[0])), "\(h.name): a page that says no is not taken for a song; \(f.state)"); desk.plan([]); desk.forget("wrong")
    }
    finish()
}

/// Every kind of file, sample by sample.
if what == "reads" {
    for h in hosts { print("read:", h.name)
        for s in h.all.songs where s.track == 1 && s.disc <= 1 {
            let u = StreamDesk.url(h.name, s.id); guard let file = original(s) else { check(false, "no file for \(s.title)"); continue }
            desk.plan([u]); let c = ContinuousClock.now
            guard let first = pcm(desk.bytes(u), at: 0, length: s.duration, most: 4096) else { check(false, "\(s.kind) \(s.title): no sound"); continue }; let quick = since(c), c2 = ContinuousClock.now, place = min(30, s.duration / 2)
            guard let mid = pcm(desk.bytes(u), at: place, length: s.duration, most: 4096) else { check(false, "\(s.kind): no sound from the middle"); continue }; let seek = since(c2)
            guard let whole = pcm(desk.bytes(u), at: 0, length: s.duration) else { check(false, "\(s.kind): not whole"); continue }
            let t = truth(file), d = [apart(first.samples[...], t[...]), apart(mid.samples, in: t, file, at: place, whole.rate), apart(whole.samples[...], t[...])]
            // Jumped into before that part was here, an MP3 of unequal frames lands near the moment (see jumps). With all of it here it has to be exact.
            var near = d[1]
            if s.kind == "mp3", near >= 0.02, let o = off(mid.samples, in: t, at: place, whole.rate), abs(o) < 0.7, let m = pcm(desk.bytes(u), at: place, length: s.duration, most: 4096) { near = apart(m.samples, in: t, file, at: place, whole.rate) }
            check(whole.samples.count == t.count && max(d[0], near, d[2]) < 0.02, "\(s.kind) \(s.title): first \(quick), middle \(seek); \(whole.samples.count / 2) of \(t.count / 2) samples, apart \(d)")
            await until(3) { desk.here(u) != nil }; check(same(desk.here(u), file), "the file is the same")
            let again = pcm(desk.bytes(u), at: 0, length: s.duration); check(again?.samples == whole.samples, "and sounds the same from here")
        }
        // One tone cut in three: joined, it is one tone.
        var tone: [Float] = []; for n in ["Segue I", "Segue II", "Segue III"] { let s = h.all.songs.first { $0.title == n }!, u = StreamDesk.url(h.name, s.id); desk.plan([u]); tone += pcm(desk.bytes(u), at: 0, length: s.duration)?.samples ?? [] }
        var jump: Float = 0; for i in stride(from: 2, to: tone.count, by: 2) { jump = max(jump, abs(tone[i] - tone[i - 2])) }; check(tone.count == 60 * 44100 * 2 && jump < 0.0075, "three songs without a gap, largest step \(jump)")
    }
    finish()
}

/// Made smaller by the server.
if what == "smaller" {
    desk.set(StreamDesk.Wishes(free: .medium))
    for h in hosts { print("smaller:", h.name)
        for s in h.all.songs where s.track == 2 && s.disc <= 1 {
            let u = StreamDesk.url(h.name, s.id), c = ContinuousClock.now; desk.plan([u])
            guard let first = pcm(desk.bytes(u), at: 0, length: s.duration, most: 4096) else { check(false, "\(s.kind) \(s.title): no sound \(desk.file(u)?.state ?? "")"); continue }; let quick = since(c)
            let mid = pcm(desk.bytes(u), at: s.duration / 2, length: s.duration, most: 4096), whole = pcm(desk.bytes(u), at: 0, length: s.duration)
            await until(3) { desk.here(u) != nil }
            let l = Double(whole?.samples.count ?? 0) / 2 / (whole?.rate ?? 1), size = (try? desk.here(u)?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            check(mid != nil && abs(l - s.duration) < 0.5 && first.samples.count == 8192 && size > 0 && Double(size) / s.duration < 30_000, "\(s.kind) \(s.title): first \(quick), \(String(format: "%.2f", l)) of \(s.duration) s, \(size / 1000) kB")
        }
    }
    finish()
}

/// Over a bad line.
if what == "rough" {
    for h in hosts where env["ONLY"].map({ $0 == h.name }) ?? true { print("a bad line:", h.name)
        var a = h.account; a.addresses = [URL(string: "http://127.0.0.1:\(h.bad)")!]; let s = Services.of(h.name)!.init(a, h.secret); desk.set(h.name, s)
        func song(_ x: String) -> (URL, URL, RemoteSong) { let s = h.all.songs.first { $0.title == x }!; return (StreamDesk.url(h.name, s.id), original(s)!, s) }
        line(h.bad, "clear=1&rate=0&cut=1500000&lag=0"); var (u, file, r) = song("Salt Line"); var c = ContinuousClock.now; desk.plan([u])
        await until(20) { desk.here(u) != nil }; check(same(desk.here(u), file), "broken off every 1.5 MB: \(since(c)), \(line(h.bad, "clear=1").count) requests")
        line(h.bad, "cut=0&rate=6000"); (u, file, r) = song("Low Tide"); desk.plan([u]); let f = desk.file(u)!; await until(3) { f.share > 0.3 }
        line(h.bad, "down=2.5"); await rest(1); check(f.fault == .unreachable && f.share < 1, "the line is dead at \(Int(f.share * 100)) %"); await until(15) { desk.here(u) != nil }; let asked = line(h.bad, "clear=1"); check(same(desk.here(u), file) && asked.count >= 2 && !asked.last!.hasSuffix("=0-"), "goes on by itself from where it was \(asked.map { $0.split(separator: " ").last ?? "" }) \(f.state)")
        line(h.bad, "rate=1500&lag=60")
        for x in ["Undertow", "நீல வானம்", "雨の窓", "Median", "Fold", "Room Two", "Vorbis Two", "Opus Two", "Ninety Six"] {
            (u, file, r) = song(x); desk.plan([u]); c = .now; guard let one = pcm(desk.bytes(u), at: 0, length: r.duration, most: 4096) else { check(false, "\(x): no sound"); continue }
            let q = since(c), t = truth(file), place = (r.duration * 0.7).rounded(); c = .now; let two = pcm(desk.bytes(u), at: place, length: r.duration, most: 4096), far = since(c), more = r.kind == "mp3" ? pcm(desk.bytes(u), at: place, length: r.duration, most: 32768) : two, share = desk.file(u)?.share ?? 1
            let o = more.flatMap { off($0.samples, in: t, at: place, one.rate) }, fine = two.map { apart($0.samples, in: t, file, at: place, one.rate) < 0.02 } == true
            check(apart(one.samples[...], t[...]) < 0.02 && (fine || o.map { abs($0) < 0.0001 } == true || r.kind == "mp3" && o.map { abs($0) < 1 } == true), "\(fine ? "exact" : "off by \(o.map { String(format: "%.3f s", $0) } ?? "?")"), 1.5 MB/s, \(r.kind) \(x): first \(q), far ahead \(far) with \(Int(share * 100)) % here")
            desk.plan([]); await rest(0.1)
        }
        line(h.bad, "rate=0&lag=0&clear=1"); (u, file, r) = song("Undertow")
        let n = SongStore.Name(account: h.name, song: r.id), g = StreamFile(n, duration: r.duration, guess: 1, least: 0, straight: false, store: desk.store, wire: s.wire, ask: { [r] in s.sound(r, .original).request }) { _, _ in }!, had = g.share
        g.fetch(true); await until(10) { g.isWhole }; await rest(0.05); check(had > 0.01 && had < 0.9 && same(desk.store.whole(n), file), "gone on with later, from \(Int(had * 100)) %")
        // Called off while it waits: at once, and nobody hangs.
        line(h.bad, "down=4"); (u, file, r) = song("Lanterns"); desk.plan([u]); let b = desk.bytes(u)!; c = .now; Task.detached { try? await Task.sleep(for: .milliseconds(300)); b.cancel() }; var x = [UInt8](repeating: 0, count: 64); let got = try? b.read(&x, at: 0, count: 64); check(got == nil && c.duration(to: .now) < .seconds(1), "called off while waiting: \(since(c))")
        desk.plan([]); line(h.bad, "down=0&clear=1"); await rest(0.2)
    }
    finish()
}

/// Servers that will not, or do otherwise than they said.
if what == "stubborn" {
    for h in hosts where env["ONLY"].map({ $0 == h.name }) ?? true { print("a stubborn server:", h.name)
        var a = h.account; a.addresses = [URL(string: "http://127.0.0.1:\(h.bad)")!]; let s = Services.of(h.name)!.init(a, h.secret); desk.set(h.name, s)
        func song(_ x: String) -> (URL, URL, RemoteSong) { let s = h.all.songs.first { $0.title == x }!; return (StreamDesk.url(h.name, s.id), original(s)!, s) }
        func fetched(_ l: [String]) -> Int { l.filter { $0.contains("/rest/stream") || $0.contains("/Audio/") }.count }
        line(h.bad, "clear=1&rate=0&cut=0&lag=0&down=0&fake=0&need=0&short=0&gone=1"); let (one, _, _) = song("Undertow"), (two, _, _) = song("Fold")
        final class Said: @unchecked Sendable { let l = NSLock(); var failed: [String: Int] = [:] }; let said = Said(); desk.onNews { u, n in if case .failed(.gone) = n { said.l.withLock { said.failed[u.absoluteString, default: 0] += 1 } } }
        desk.plan([one, two]); await rest(2); check(said.l.withLock { said.failed[one.absoluteString] == 1 && said.failed[two.absoluteString] == 1 }, "and each says once that it cannot be had: \(said.l.withLock { Array(said.failed.values) })"); desk.onNews { _, _ in }; var n = fetched(line(h.bad, "clear=1")); check(n >= 1 && n <= 4, "songs that are gone: asked for \(n) times in two seconds")
        line(h.bad, "gone=0"); let b = desk.bytes(one); await until(8) { b != nil && desk.here(one) != nil }; var x = [UInt8](repeating: 0, count: 64); _ = try? b?.read(&x, at: 0, count: 64); await until(8) { desk.here(one) != nil }; check(same(desk.here(one), song("Undertow").1), "and there again when someone wants to hear them"); desk.plan([]); await rest(0.3)
        // Nothing comes of what is asked: each time it waits a little longer.
        line(h.bad, "clear=1&down=7"); desk.plan(["Salt Line", "Undertow", "Fold", "Median"].map { song($0).0 }); await rest(6); n = line(h.bad, "clear=1").filter { $0.contains("nobody") }.count; check(n >= 2 && n <= 18, "no line: asked for \(n) times in six seconds"); desk.plan([]); await rest(1.5)
        // A few seconds, made smaller by the server: less than half of what was reckoned with.
        var (u, file, r) = song("Low Tide"); var small = r; small.duration = 4; var some = h.all.songs; some[some.firstIndex { $0.id == r.id }!] = small; desk.set(h.name, songs: some); desk.set(StreamDesk.Wishes(free: .high, mobile: .high, room: .max))
        line(h.bad, "clear=1&short=160000"); desk.plan([u]); await until(6) { desk.whole(u) != nil }; await rest(0.6); n = fetched(line(h.bad, "clear=1")); check(desk.whole(u) != nil && n == 1, "a short one that is made as it goes: asked for \(n) times"); desk.plan([])
        // Far shorter than its tags say, every time.
        (u, file, r) = song("Lanterns"); line(h.bad, "clear=1&short=40000"); desk.plan([u]); await until(9) { desk.whole(u) != nil }; n = fetched(line(h.bad, "clear=1")); check(desk.whole(u) != nil && n == 2, "one that ends too early each time: that is its end, asked for \(n) times"); desk.plan([])
        line(h.bad, "short=0"); desk.set(StreamDesk.Wishes(free: .original, mobile: .high, room: .max)); desk.set(h.name, songs: h.all.songs); await rest(0.3)
        // A longer file lay there when it was begun. Its start and its end are asked for anew, twice if both are under way when it turns out.
        (u, file, r) = song("Median"); let name = SongStore.Name(account: h.name, song: r.id), part = desk.store.place(name), size = Int64((try! Data(contentsOf: file)).count)
        struct Map: Codable { var spans: [Int64], total: Int64?, tag: String, kind: String }
        try! Data(count: 5000).write(to: part.appendingPathExtension("part")); try! PropertyListEncoder().encode(Map(spans: [0, 5000], total: size + 9_000_000, tag: "old", kind: r.kind)).write(to: part.appendingPathExtension("map"))
        line(h.bad, "clear=1"); let late = desk.bytes(u)!; let c = ContinuousClock.now; let got = await Task.detached { var x = [UInt8](repeating: 0, count: 64); return try? late.read(&x, at: size + 4_000_000, count: 64) }.value; desk.plan([u]); await until(8) { desk.here(u) != nil }; n = fetched(line(h.bad, "clear=1"))
        check(got == 0 && c.duration(to: .now) < .seconds(8) && same(desk.here(u), file) && n <= 7, "it is shorter now: the end is the end, and it comes whole (\(got ?? -1), \(same(desk.here(u), file))), \(n) questions, \(since(c))"); desk.plan([])
        // Signed in again in the middle of a song: it goes on over the new line, and nobody asks over the old one.
        line(h.bad, "rate=700&clear=1"); (u, file, r) = song("Salt Line"); desk.plan([u]); let f = desk.file(u)!; await until(5) { f.share > 0.05 }; let had = f.share
        let new = Services.of(h.name)!.init(a, h.secret); desk.set(h.name, new); s.wire.close(); await rest(4); line(h.bad, "rate=0"); await until(12) { f.isWhole }; check(f.isWhole && same(desk.here(u), file), "signed in again at \(Int(had * 100)) %: it goes on")
        final class Ear: Wire.Taker, @unchecked Sendable { nonisolated(unsafe) var end: StreamError?; func answer(_ r: HTTPURLResponse) -> Bool { true }; func bytes(_ d: Data) {}; func over(_ e: StreamError?) { end = e } }
        let ear = Ear(); check(s.wire.take(s.wire.request("/"), ear) == nil, "a closed line gives nothing"); await rest(0.1); check(ear.end == .gone, "and says so"); desk.plan([]); line(h.bad, "clear=1")
    }
    finish()
}

/// All of it as an app has it.
if what == "ahead" { if env["ONLY"] != "navidrome" { starts() }; for h in hosts where env["ONLY"].map({ $0 == h.name }) ?? true { await ahead(h) }; finish() }
if what == "app" { for h in hosts where env["ONLY"].map({ $0 == h.name }) ?? true { await app(h) }; finish() }
@MainActor func app(_ h: Host) async {
    print("as an app has it:", h.name); let s = Streams.shared; s.start(Streams.read() ?? []); nonisolated(unsafe) var told: [Bool] = []; s.changed = { told.append($0) }
    line(h.bad, "clear=1&rate=0&cut=0&lag=0")
    do { let f = try await Finder.ask(URL(string: "http://127.0.0.1:\(h.bad)")!); try await s.enter(f, user: " " + login.user, password: login.password) } catch { return check(false, "sign in: \(error)") }
    guard let v = s.servers.last else { return check(false, "no server") }
    await until(10) { v.songs == 34 && v.mood == .fine }; check(v.songs == 34 && v.albums == 10 && told == [false], "signed in, \(v.songs) songs, \(v.albums) albums, told \(told)")
    // Watches the server from the side, with the same key: a second one for the same device would make the first worth nothing.
    var direct = v.account; direct.addresses = h.account.addresses; let eye = Services.of(h.name)!.init(direct, Accounts.secret(v.id)!)
    let a = h.all.songs[4].id, b = h.all.songs[5].id, was = v.catalogue.loved; told = []
    line(h.bad, "down=4"); s.did(.love(a, true), v.id); s.did(.love(b, true), v.id); s.did(.love(b, false), v.id); check(v.catalogue.loved == [a] + was && told.count == 3, "loved without a line: shown at once"); await rest(0.5)
    check(Streams.read()?.last?.1.loved.first == a, "and known after a new start")
    let on = await eye.lovedNow(); check(!on.contains(a), "the server has not heard of it"); await rest(4); var then: [String] = []; for _ in 0..<28 where !then.contains(a) { await rest(0.5); then = await eye.lovedNow() }
    // Both words on the other one go out one after the other: what holds is what the server says a moment later, and goes on saying.
    let soon = then.contains(b); await rest(1.5); then = await eye.lovedNow(); check(then.contains(a) && !then.contains(b), "now it has \(then.contains(a)) \(then.contains(b)) \(v.mood)\(soon ? ", seen in between" : "")")
    // The line goes right after the server was looked at: that it is away is found out all the same, by the song that stumbles.
    await until(10) { v.mood == .fine }; s.refresh(v, now: true); await rest(0.6); line(h.bad, "down=14"); desk.plan([StreamDesk.url(v.id, h.all.songs[12].id)]); let c = ContinuousClock.now; await until(12) { v.isAway }
    check(v.isAway, "gone right after it was looked at: known after \(since(c))"); desk.plan([]); await until(40) { v.mood == .fine }; check(v.mood == .fine, "and found again")
    s.did(.love(a, false), v.id); await rest(0.7); let end = await eye.lovedNow(); check(!end.contains(a), "and no longer")
    let pair = [h.all.songs[0], h.all.songs[1]].map { (account: v.id, song: $0.id) }; s.keep(pair, true); check(s.toCome == 2, "two to keep"); await until(20) { pair.allSatisfy { desk.store.isKept($0.account, $0.song) } }; await rest(0.1); check(pair.allSatisfy { desk.store.isKept($0.account, $0.song) } && s.toCome == 0 && same(desk.store.whole(v.id, h.all.songs[0].id)?.url, original(h.all.songs[0])), "kept, and right; \(s.toCome) to come, \(pair.map { desk.store.isKept($0.account, $0.song) })")
    // It was gone, and its next turn to be looked for is seconds away: a song that comes from it is proof enough. So is somebody who wants to hear something.
    for (k, name) in ["a song comes from it: it is there again", "somebody wants to hear something: looked for at once"].enumerated() {
        line(h.bad, "down=60"); s.refresh(v, now: true); await until(10) { v.isAway }; check(v.isAway, "gone, and known to be"); await rest(6.5); check(v.isAway, "still"); line(h.bad, "down=0"); let c = ContinuousClock.now
        if k == 0 { desk.plan([StreamDesk.url(v.id, h.all.songs[20].id)]) } else { s.look() }
        await until(8) { v.mood == .fine }; check(v.mood == .fine && ContinuousClock.now - c < .seconds(1.5), "\(name): \(ContinuousClock.now - c)"); desk.plan([])
    }
    // A file that came well and that nothing here can read is asked for as an MP3, once and for all.
    let x = h.all.songs[8], u = StreamDesk.url(v.id, x.id), f = desk.file(u); check(f?.name.quality == .original, "as it is"); check(!desk.unreadable(StreamDesk.url(v.id, "none")), "not one that nobody knows"); f?.fetch(true); await until(15) { desk.store.whole(v.id, x.id)?.quality == .original }
    check(desk.unreadable(u) && desk.store.whole(v.id, x.id) == nil && !desk.unreadable(u), "cannot be read: thrown away, and only once"); desk.plan([u]); let g = desk.file(u); await until(15) { desk.here(u) != nil }
    check(desk.here(u)?.pathExtension == "mp3" && desk.isOdd(v.id, x.id), "comes as an MP3 instead: \(g.map { "\($0.name.quality) \($0.length) whole \($0.isWhole) fault \(String(describing: $0.fault))" } ?? "nothing"), \(String(describing: desk.store.whole(v.id, x.id))), \(desk.here(u)?.lastPathComponent ?? "-"), \(x.kind)")
    // Another recording under the same name: what is here of the old one goes; new tags change nothing.
    let y = pair[0].song; var list = v.catalogue.songs; let at = list.firstIndex { $0.id == y }!; list[at].size += 900; list[at].title += "!"; desk.set(v.id, songs: list); check(desk.store.isKept(v.id, y), "new tags: it stays")
    list[at].size += 900_000; list[at].duration += 9; desk.set(v.id, songs: list); check(!desk.store.has(v.id, y), "another recording: it goes"); desk.set(v.id, songs: v.catalogue.songs)
    let id = v.id; s.leave(v); await rest(1.5); let left = (FileManager.default.enumerator(at: StreamPlaces.root, includingPropertiesForKeys: [.isRegularFileKey])?.allObjects as? [URL] ?? []).filter { $0.path.contains(id) }
    check(s.servers.isEmpty && left.isEmpty && Accounts.secret(id) == nil && Accounts.read()?.isEmpty == true, "signed out: nothing is left \(left.map(\.lastPathComponent))")
}
extension MusicService { func lovedNow() async -> [String] { do { return try await catalogue(nil) { _ in }.loved } catch { check(false, "the server does not answer: \(error)"); return [] } } }
/// Another network, where somebody else has the server's address.
if what == "doors" { for h in hosts where env["ONLY"].map({ $0 == h.name }) ?? true { await doors(h) }; finish() }
@MainActor func doors(_ h: Host) async {
    print("somebody else at its address:", h.name); let s = Streams.shared; s.start([]); let named = !h.account.serverID.isEmpty
    line(h.bad, "clear=1&rate=0&cut=0&lag=0&fake=0&need=0&down=0"); let here = URL(string: "http://127.0.0.1:\(h.bad)")!
    do { let f = try await Finder.ask(here); try await s.enter(f, user: login.user, password: login.password) } catch { return check(false, "sign in: \(error)") }
    guard let v = s.servers.last, let wire = desk.service(v.id)?.wire, let key = Accounts.secret(v.id) else { return check(false, "no server") }
    await until(10) { v.songs == 34 && v.mood == .fine }; check(v.mood == .fine, "signed in, and not asked about: \(v.mood)")
    if !named { await until(10) { v.account.marks.count == 3 }; check(v.account.marks.count == 3 && Set(v.account.marks.map(\.print)).count == 3, "three covers to know it by") }
    check(Accounts.read()?.first?.marks == v.account.marks, "written down")
    // What is asked at any moment: what there is, a song, a cover, a heart, a song to keep.
    func all(_ k: Int) { s.refresh(v, now: true); desk.plan([StreamDesk.url(v.id, h.all.songs[k].id)]); let w = h.all.songs[k + 1]; Task { _ = await StreamCovers.shared.data(v.id, w.cover, px: 300) }; s.did(.love(w.id, true), v.id); s.keep([(v.id, h.all.songs[k + 2].id)], true) }
    func secrets(_ l: [String]) -> [String] { l.filter { x in [key.token, key.salt, login.password, login.user].contains { !$0.isEmpty && x.contains($0) } } }
    // The same numbers in another network.
    line(h.bad, "clear=1&fake=1"); wire.doubt(); all(10); await rest(2.5); var l = line(h.bad, "clear=1")
    check(!l.isEmpty && l.allSatisfy { $0.hasPrefix("FAKE") } && secrets(l).isEmpty, "\(l.count) questions to somebody else, \(secrets(l).count) with what opens the server"); for x in secrets(l).prefix(3) { print("       ", x.prefix(90)) }
    check(named ? v.mood == .away : v.mood == .unsure(here), "not taken for ours: \(v.mood)"); check(!desk.reaches(StreamDesk.url(v.id, h.all.songs[10].id)), "its songs are out of reach")
    s.refresh(); s.look(); s.refresh(v, now: true); all(13); await rest(3.5); l = line(h.bad, "clear=1"); check(secrets(l).isEmpty, "nor later: \(l.count) questions")
    // Home again.
    line(h.bad, "clear=1&fake=0"); var c = ContinuousClock.now; s.refresh(v, now: true); await until(8) { v.mood == .fine }; check(v.mood == .fine, "home again: \(v.mood), \(ContinuousClock.now - c)")
    await until(15) { desk.store.whole(v.id, h.all.songs[13].id) != nil && desk.store.isKept(v.id, h.all.songs[12].id) && desk.store.isKept(v.id, h.all.songs[15].id) }; check(desk.store.whole(v.id, h.all.songs[13].id) != nil && desk.store.isKept(v.id, h.all.songs[12].id) && desk.store.isKept(v.id, h.all.songs[15].id), "what was asked for has come")
    await rest(1); l = line(h.bad, "clear=1"); var direct = v.account; direct.addresses = h.account.addresses; let eye = Services.of(h.name)!.init(direct, key); let on = await eye.lovedNow(); check(on.contains(h.all.songs[11].id) && on.contains(h.all.songs[14].id), "the hearts as well")
    for k in [11, 14] { s.did(.love(h.all.songs[k].id, false), v.id) }; await rest(1)
    // In the middle of a song, which then goes on where it was.
    line(h.bad, "rate=150"); let u = StreamDesk.url(v.id, h.all.songs[20].id); desk.plan([u]); let f = desk.file(u); await until(8) { (f?.share ?? 0) > 0.1 }; let had = f?.share ?? 0
    line(h.bad, "clear=1&fake=1"); wire.doubt(); s.refresh(v, now: true); await rest(2); l = line(h.bad, "clear=1"); check(secrets(l).isEmpty && f?.isWhole == false, "in the middle of a song: \(l.count) questions, none with what opens it")
    line(h.bad, "clear=1&fake=0&rate=0"); s.refresh(v, now: true); await until(15) { f?.isWhole == true }; l = line(h.bad, "clear=1"); check(same(desk.store.whole(v.id, h.all.songs[20].id)?.url, original(h.all.songs[20])) && l.contains { $0.contains("bytes=") && !$0.contains("bytes=0-") }, "it goes on from \(Int(had * 100)) %, and is right"); desk.plan([])
    // While a song to keep is on its way: that one is called back, and comes when it can.
    line(h.bad, "rate=150"); let late = h.all.songs[29].id; s.keep([(v.id, late)], true); await until(5) { line(h.bad, "x=0").contains { $0.contains(late) } }
    line(h.bad, "clear=1&fake=1"); wire.doubt(); s.refresh(v, now: true); await rest(4); l = line(h.bad, "clear=1"); check(secrets(l).isEmpty && !desk.store.isKept(v.id, late) && s.toCome == 1, "while one to keep is coming: \(l.count) questions, \(s.toCome) to come")
    line(h.bad, "clear=1&fake=0&rate=0"); s.refresh(v, now: true); await until(12) { desk.store.isKept(v.id, late) }; check(desk.store.isKept(v.id, late) && same(desk.store.whole(v.id, late)?.url, original(h.all.songs[29])), "and comes when it can"); line(h.bad, "clear=1")
    // Another network: what is under way is called back, and comes from the beginning if the server is still there.
    func fetched(_ l: [String]) -> Int { l.filter { $0.contains("/rest/stream") || $0.contains("/Audio/") }.count }
    await rest(0.5); line(h.bad, "clear=1&rate=150"); let two = h.all.songs[30].id; s.keep([(v.id, two)], true); await until(5) { fetched(line(h.bad, "x=0")) == 1 }; await rest(0.3); let early = desk.store.isKept(v.id, two)
    line(h.bad, "clear=1"); Keeper.shared.callBack(); await rest(0.5); line(h.bad, "rate=0"); await until(12) { desk.store.isKept(v.id, two) }; await rest(0.5); l = line(h.bad, "clear=1")
    check(!early && desk.store.isKept(v.id, two) && same(desk.store.whole(v.id, two)?.url, original(h.all.songs[30])) && s.toCome == 0 && fetched(l) == (named ? 0 : 1), "called back for another network, and has come after all: fetched anew \(fetched(l)) times, \(s.toCome) to come")
    // One of which nothing ever comes: three times, and then not every time something else is done.
    line(h.bad, "clear=1&gone=1"); let dead = h.all.songs[23].id; s.keep([(v.id, dead)], true); await until(14) { Keeper.shared.isLost(.init(account: v.id, song: dead)) }; await rest(0.3); let three = fetched(line(h.bad, "clear=1")); for _ in 0..<5 { s.keepUp(); await rest(0.2) }; let more = fetched(line(h.bad, "clear=1"))
    check(three == 3 && more == 0 && s.toCome == 0, "one that cannot be had: asked for \(three) times, then \(more), \(s.toCome) to come"); line(h.bad, "gone=0"); s.keep([(v.id, dead)], true); await until(8) { desk.store.isKept(v.id, dead) }; check(desk.store.isKept(v.id, dead), "and there again when it is asked for"); line(h.bad, "clear=1")
    // Over the internet in the open: it is ours, and the listener is asked all the same, once in every network.
    func told(_ l: [String]) -> Int { l.filter { $0.contains(" KEY") || $0.contains("/rest/") && !$0.contains("/rest/ping") }.count }
    func go(_ n: String) { s.met(n == "none" ? .none : .free, n, "", n == "none" ? "" : "at " + n, true) }
    Wire.pretend.withLock { _ = $0.insert(h.bad) }; line(h.bad, "clear=1"); go("cafe"); s.keep([(v.id, h.all.songs[31].id)], true); await until(5) { v.mood == .open(here) }; await rest(1)
    l = line(h.bad, "clear=1"); check(v.mood == .open(here) && told(l) == 0 && !l.isEmpty && !desk.reaches(StreamDesk.url(v.id, h.all.songs[10].id)), "in a cafe: asked, and \(told(l)) of \(l.count) questions had what opens it")
    s.vouch(v); await until(6) { v.mood == .fine && desk.store.isKept(v.id, h.all.songs[31].id) }; l = line(h.bad, "clear=1"); check(v.mood == .fine && told(l) > 0 && desk.store.isKept(v.id, h.all.songs[31].id), "after a yes it is used, and the song to keep comes")
    go("none"); await rest(0.3); go("other"); await until(5) { v.mood == .open(here) }; check(v.mood == .open(here), "in another network it is asked anew"); let yes = v.account.open
    line(h.bad, "clear=1"); go("third"); s.vouch(v); await rest(2); l = line(h.bad, "clear=1"); check(v.mood == .open(here) && told(l) == 0 && v.account.open == yes, "an answer that comes late does not count for the next network")
    go("none"); await rest(0.3); go("cafe"); await until(5) { v.mood == .fine }; check(v.mood == .fine && Accounts.read()?.first?.open == yes, "in the cafe again: not asked twice")
    s.met(.free, "vpn", "", Streams.tunnel, true); await until(5) { v.mood == .fine }; await rest(0.5); check(v.mood == .fine, "through a tunnel: not asked")
    Wire.pretend.withLock { $0 = [] }; go("house"); await rest(1.5); check(v.mood == .fine && desk.reaches(StreamDesk.url(v.id, h.all.songs[10].id)), "in the house: not asked, in any network"); line(h.bad, "clear=1")
    // What a quiet minute costs, and that nobody is asked twice at once.
    wire.doubt(); c = .now; await withTaskGroup(of: Void.self) { g in for k in 21..<27 { let x = h.all.songs[k].cover; g.addTask { _ = await StreamCovers.shared.data(v.id, x, px: 300) } } }; l = line(h.bad, "clear=1"); let asked = l.filter { $0.contains("/share/img/") || $0.contains("/Info/Public") }.count; check(asked <= 2, "after a quiet minute: asked who it is \(asked) times, \(ContinuousClock.now - c) with six covers")
    if !named {
        // The listener says that it is theirs.
        let marks = v.account.marks; line(h.bad, "fake=1"); wire.doubt(); s.refresh(v, now: true); await until(6) { v.mood == .unsure(here) }; line(h.bad, "clear=1"); s.vouch(v); await rest(1); l = line(h.bad, "clear=1"); check(!secrets(l).isEmpty && !v.mood.isUnsure, "the listener says it is theirs: then it is asked")
        // Its covers are other ones now.
        line(h.bad, "fake=0"); v.forget(marks: marks.map { Mark(path: $0.path, size: $0.size, print: Data([1])) }); wire.doubt(); s.refresh(v, now: true); await until(6) { v.mood == .fine && v.account.marks == marks }; check(v.mood == .fine && v.account.marks == marks, "new covers, where it was vouched for: learnt again")
        let old = v.account; let one = try? await Streams.same(old, here), two = try? await Streams.same(old, URL(string: "http://127.0.0.1:\(places[h.name]!.straight)")!); check(one == .ours(fresh: true) && two == one, "known at another address")
        var bare = old; bare.marks = []; check((try? await Streams.same(bare, here)) == .unsure, "one without covers has to be asked about")
        bare.marks = ["/share/img/a b%zz\u{e9}?x#y/../../rest/ping", "/rest/ping.view", "", "/share/img/"].map { Mark(path: $0, size: "300", print: Data([1])) }; check((try? await Streams.same(bare, here)) == .unsure, "nonsense for covers: nothing breaks, and it has to be asked about")
    }
    check((try? await Streams.same(v.account, URL(string: "http://127.0.0.1:\(h.name == "jellyfin" ? 14533 : 18096)")!)) == .other, "another kind of server is another server")
    // Songs to keep come without the key, unless the server wants it.
    if h.name == "jellyfin" {
        line(h.bad, "clear=1"); s.keep([(v.id, h.all.songs[27].id)], true); await until(10) { desk.store.isKept(v.id, h.all.songs[27].id) }; l = line(h.bad, "clear=1").filter { $0.contains("/Audio/") }; check(desk.store.isKept(v.id, h.all.songs[27].id) && !l.isEmpty && !l.contains { $0.contains("KEY") }, "a song to keep comes without the key")
        line(h.bad, "need=1"); s.keep([(v.id, h.all.songs[28].id)], true); await until(15) { desk.store.isKept(v.id, h.all.songs[28].id) }; l = line(h.bad, "clear=1&need=0").filter { $0.contains("/Audio/") }; check(desk.store.isKept(v.id, h.all.songs[28].id) && l.last?.contains("KEY") == true, "and with it where the server wants it: \(l.count) questions")
    }
    // Signing out tells the server, but not over an open line nobody has agreed to.
    Wire.pretend.withLock { _ = $0.insert(h.bad) }; go("station"); await until(5) { v.mood == .open(here) }; await rest(0.5); line(h.bad, "clear=1")
    s.leave(v); await rest(2); l = line(h.bad, "clear=1"); Wire.pretend.withLock { $0 = [] }; check(s.servers.isEmpty && told(l) == 0 && !l.isEmpty, "signed out in a station: \(told(l)) of \(l.count) questions had what opens it")
    // An address that sends us on. To another host the listener has to say yes, as the password would go there.
    let straight = places[h.name]!.straight; line(h.bad, "lead=1"); var led: [Found] = []
    for typed in ["http://127.0.0.1:\(h.bad)", "127.0.0.1:\(h.bad)"] { do { let f = try await Finder.look(typed); check(false, "\(typed) was led to \(f.url), and nobody is asked") } catch StreamError.elsewhere(let f) { led.append(f) } catch { check(false, "led on: \(error)") } }
    check(led.count == 2 && led.allSatisfy { $0.url.absoluteString == "http://localhost:\(straight)" && $0.kind == h.name }, "led to another host: asked first, \(led.map(\.url.absoluteString))")
    line(h.bad, "lead=2"); let near = try? await Finder.look("http://127.0.0.1:\(h.bad)"); check(near?.url.absoluteString == "http://127.0.0.1:\(straight)", "led to another port of the same one: followed"); line(h.bad, "clear=1&lead=0")
}
/// A server whose numbers no song can have: nothing ends the app, and what can be played is played. `CASE=` runs one of them.
@MainActor func odd(_ h: Host) async {
    func on(_ c: String) -> Bool { env["CASE"].map { $0 == c } ?? true }
    let r = h.all.songs.first { $0.kind == "flac" && $0.duration > 20 }!, u = StreamDesk.url(h.name, r.id), name = SongStore.Name(account: h.name, song: r.id), file = original(r)!, most = Int64.max
    var a = h.account; a.addresses = [URL(string: "http://127.0.0.1:\(h.bad)")!]; let s = Services.of(h.name)!.init(a, h.secret); desk.set(h.name, s)
    line(h.bad, "clear=1&rate=0&cut=0&lag=0&down=0&fake=0&need=0&gone=0&short=0&odd=0")
    if on("song") { var x = r; x.size = most; x.duration = 1e300; x.bitRate = .max; x.track = .max; x.disc = .min; x.year = .max; x.added = 1e300; check(x.size == 0 && x.duration == 0 && x.bitRate == 0 && x.track == 0 && x.disc == 0 && x.year == 0 && x.added == 0, "numbers no song can have count as not said"); x = r; x.size = -1; x.duration = .nan; check(x.size == 0 && x.duration == 0, "nor can they be less than nothing, or no number") }
    if on("dates") { check(["9999999999999999999", "9999999999999-01-01T00", "2026-99999999999-01T0", "1999999999999999-1-1T"].allSatisfy { seconds($0) == 0 } && seconds("2026-12-31T19:47:15+9223372036854775807:00") < 1e11 && abs(seconds("2026-12-31T19:47:15+05:30") - 1_798_726_635) < 1, "dates that are none") }
    if on("words") { check([1e300, .infinity, .nan, -1e300].allSatisfy { clock($0).count == 10 } && clock(83.45) == "[01:23.45]", "the time of a line of the lyrics") }
    if on("count") { line(h.bad, "odd=\(most)"); let c = try? await s.catalogue(nil) { _ in }; check(h.name != "jellyfin" || c?.songs.isEmpty == true, "it has more songs than there can be, and shows none"); line(h.bad, "odd=0") }
    if on("list") { var c = Catalogue(); c.songs = [RemoteSong(id: "x", track: .max, disc: .max, duration: 1e300, added: 1e11, kind: "flac", size: most, bitRate: .max)]; CatalogueFile.write(c, "odd"); let x = CatalogueFile.read("odd")?.songs.first; check(x?.id == "x" && x?.size == 0 && x?.duration == 0 && x?.bitRate == 0 && x?.disc == 0, "a list that an older version wrote down") }
    if on("long") { desk.set(StreamDesk.Wishes(free: .high, mobile: .high, room: .max)); var x = r; x.duration = 1e300; x.bitRate = 2000; desk.set(h.name, songs: [x]); let f = desk.file(u); check(f != nil && f!.length < 1 << 41, "a song without an end, made smaller"); desk.set(h.name, songs: h.all.songs); desk.set(StreamDesk.Wishes(free: .original, mobile: .high, room: .max)); desk.forget(h.name); desk.set(h.name, s); desk.set(h.name, songs: h.all.songs) }
    if on("large") { let f = StreamFile(.init(account: h.name, song: "large"), duration: 1, guess: most, least: 0, straight: true, store: desk.store, wire: s.wire, ask: { s.sound(r, .original).request }) { _, _ in }; check(f?.isReady == false, "one that comes straight and is as large as a number can be") }
    if on("left") {          // what an older version had begun
        struct Map: Codable { var spans: [Int64], total: Int64?, tag: String, kind: String }
        let part = desk.store.place(name); try! Data(contentsOf: file).prefix(5000).write(to: part.appendingPathExtension("part")); try! PropertyListEncoder().encode(Map(spans: [0, 5000], total: most, tag: "", kind: r.kind)).write(to: part.appendingPathExtension("map"))
        let x = pcm(desk.bytes(u), at: 12, length: r.duration, most: 20_000); check((x?.samples.count ?? 0) > 20_000, "one that was begun and was said to be endless is played from its middle"); desk.plan([u]); await until(10) { desk.here(u) != nil }; check(same(desk.here(u), file), "and comes whole"); desk.plan([]); desk.store.drop(name); await rest(0.3)
    }
    if on("range") { for n in [most, most - 20, 1 << 62, 0] {
        desk.forget(h.name); desk.set(h.name, s); desk.set(h.name, songs: h.all.songs); desk.store.drop(name); line(h.bad, "clear=1&odd=\(n)")
        let x = pcm(desk.bytes(u), at: 12, length: r.duration, most: 20_000); desk.plan([u]); await until(10) { desk.here(u) != nil }
        let asked = line(h.bad, "odd=0").filter { $0.contains("/rest/stream") || $0.contains("/Audio/") }.count
        check((x?.samples.count ?? 0) > 20_000 && same(desk.here(u), file) && asked < 12, "said to be \(n) bytes long: played from its middle (\(x?.samples.count ?? 0)), here whole \(same(desk.here(u), file)), \(asked) questions"); desk.plan([])
    } }
}
if what == "odd" { for h in hosts where env["ONLY"].map({ $0 == h.name }) ?? true { print("a server that says nonsense:", h.name); await odd(h) }; finish() }
if what == "once" { for h in hosts where env["ONLY"].map({ $0 == h.name }) ?? true { await once(h) }; finish() }
/// The song that plays is to stay: it comes once, by being played, and by itself only when that will not do.
@MainActor func once(_ h: Host) async {
    print("the song that plays is kept:", h.name); let s = Streams.shared; s.start([]); s.quality = .original; s.keptQuality = .original
    line(h.bad, "clear=1&rate=0&cut=0&lag=0&fake=0&need=0&down=0&gone=0")
    do { let f = try await Finder.ask(URL(string: "http://127.0.0.1:\(h.bad)")!); try await s.enter(f, user: login.user, password: login.password) } catch { return check(false, "sign in: \(error)") }
    guard let v = s.servers.last else { return check(false, "no server") }
    await until(10) { v.songs == 34 && v.mood == .fine }
    func asked(_ id: String) -> [String] { line(h.bad, "x=0").filter { $0.contains("/rest/stream") || $0.contains("/Audio/") && $0.contains(id) && !$0.contains("/Lyrics") } }          // Navidrome's ids are not in the line
    /// Those from the beginning to the end: a player asks for parts.
    func anew(_ id: String) -> Int { asked(id).filter { !$0.contains("bytes=") }.count }
    /// Plays one on a slow line until a good piece of it is here.
    func play(_ k: Int) async -> (id: String, file: StreamFile?) {
        line(h.bad, "clear=1&rate=250"); let id = h.all.songs[k].id, u = StreamDesk.url(v.id, id); desk.plan([u]); let f = desk.file(u)
        await until(10) { (f?.share ?? 0) > 0.25 }; return (id, f)
    }
    func right(_ id: String, _ k: Int) -> Bool { same(desk.store.whole(v.id, id)?.url, original(h.all.songs[k])) }

    var (id, f) = await play(5); let had = f?.share ?? 0
    s.keep([(v.id, id)], true); await rest(0.5); let said = s.coming(v.id, id) ?? 0
    check(said >= had && said < 1 && s.toCome == 1, "it is told how far it is at once: \(Int(had * 100)) %, \(Int(said * 100)) %")
    line(h.bad, "rate=0"); await until(12) { desk.store.isKept(v.id, id) }; await rest(0.5)
    check(desk.store.isKept(v.id, id) && right(id, 5) && s.toCome == 0 && s.coming(v.id, id) == nil, "it has come and stays"); check(anew(id) == 0, "fetched once: \(asked(id).count) questions, \(anew(id)) for all of it again")
    var b = [UInt8](repeating: 0, count: 1000); check(f?.read(0, 1000, into: &b, Stop()) == 1000, "whoever was reading it reads on")

    (id, f) = await play(6); s.keep([(v.id, id)], true); await rest(0.5); check(anew(id) == 0, "another one: not fetched beside it")
    desk.plan([StreamDesk.url(v.id, h.all.songs[9].id)]); await until(4) { anew(id) == 1 }; line(h.bad, "rate=0"); await until(12) { desk.store.isKept(v.id, id) }
    check(anew(id) == 1 && right(id, 6), "left in the middle: then it comes by itself")

    (id, f) = await play(7); s.keep([(v.id, id)], true); await rest(0.5); let before = anew(id); Keeper.shared.sleeps(true); await until(4) { anew(id) == 1 }; line(h.bad, "rate=0"); await until(12) { desk.store.isKept(v.id, id) }
    check(before == 0 && anew(id) == 1 && right(id, 7), "the app stands still: by itself as well"); Keeper.shared.sleeps(false)

    (id, f) = await play(8); s.keep([(v.id, id)], true); await rest(0.5); s.keep([(v.id, id)], false); line(h.bad, "rate=0"); await until(12) { f?.isWhole == true }; await rest(0.5)
    check(f?.isWhole == true && !desk.store.isKept(v.id, id) && s.toCome == 0, "no longer wanted: played, and not kept")

    // What is played smaller than it is to be kept is no help.
    s.quality = .low; (id, f) = await play(10); let small = f?.name.quality != .original
    s.keep([(v.id, id)], true); await until(4) { anew(id) > 0 }; line(h.bad, "rate=0"); await until(15) { desk.store.isKept(v.id, id) }
    check(!small || desk.store.isKept(v.id, id) && right(id, 10), small ? "played smaller: kept as it is on the server" : "(it is small already)"); s.quality = .original
    desk.plan([]); line(h.bad, "clear=1"); s.leave(v); await rest(1)
}
print("no such part:", what); exit(2)
