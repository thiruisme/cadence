// StreamDesk — where the player goes for a song of a server. It is asked with an address of our own, "cadence-song://<account>/<song>",
// which stays the same wherever the bytes happen to be, and answers with a file on this device or with one that is filling.
//
// Any thread may ask. Which songs are fetched, and in which order, follows from what the player says it will play (`plan`):
// the song that plays, then the whole of the next, then the first moments of those a swipe can lead to.

import AVFoundation
import Foundation
import os

final class StreamDesk: @unchecked Sendable {
    static let shared = StreamDesk()
    static let scheme = "cadence-song"

    /// How we are connected.
    enum Way: Int, Sendable { case none, mobile, free }
    struct Wishes: Sendable, Equatable { var free = Quality.original, mobile = Quality.high, room: Int64 = 4 << 30 }

    let store = SongStore(passing: StreamPlaces.caches.appending(path: "Songs"), lasting: StreamPlaces.data.appending(path: "Songs"))
    /// Every file somebody still reads from, so that there are never two of the same song; `files` are those we hold on to ourselves.
    private struct Weak { weak var file: StreamFile? }
    private struct State {
        var services: [String: any MusicService] = [:], songs: [String: [String: RemoteSong]] = [:]
        var files: [SongStore.Name: StreamFile] = [:], live: [SongStore.Name: Weak] = [:], plan: [URL] = [], fails: [URL: Int] = [:], way = Way.free, wishes = Wishes()
        var news: (@Sendable (URL, StreamFile.News) -> Void)?
        var same: [URL: [URL]] = [:], away: Set<String> = [], odd = Set(UserDefaults.standard.stringArray(forKey: "streamOdd") ?? [])
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let line = DispatchQueue(label: "cadence.desk", qos: .userInitiated)

    // ---------- Addresses ----------

    static func url(_ account: String, _ song: String) -> URL {
        var c = URLComponents(); c.scheme = scheme; c.host = account; c.path = "/" + song
        return c.url!
    }
    static func parts(_ u: URL) -> (account: String, song: String)? {
        guard u.scheme == scheme, let h = u.host() else { return nil }
        return (h, String(u.path(percentEncoded: false).dropFirst()))
    }
    static func isOurs(_ u: URL) -> Bool { u.scheme == scheme }

    // ---------- What it works with ----------

    /// A new line to the same server: whatever is under way goes on over that one.
    func set(_ account: String, _ service: (any MusicService)?) {
        let live = state.withLock { st in
            st.services[account] = service; st.fails = [:]
            return st.live.compactMap { n, w -> (StreamFile, RemoteSong)? in guard n.account == account, let f = w.file, let s = st.songs[account]?[n.song] else { return nil }; return (f, s) }
        }
        if let service { for (f, s) in live { f.move(service.wire) { service.sound(s, f.name.quality).request } } }
    }
    func set(_ account: String, songs: [RemoteSong]?) {
        let m = songs.map { Dictionary($0.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
        // Another recording lies on the server under the same name now: what is here of the old one goes. New words in its tags are no reason.
        let (new, odd) = state.withLock { st -> ([String], Set<String>?) in
            let old = st.songs[account] ?? [:]; st.songs[account] = m; st.fails = [:]
            guard let m, !old.isEmpty else { return ([], nil) }
            let new = m.filter { id, s in old[id].map { Self.another($0, s) } == true }.map(\.key), before = st.odd.count
            for id in new { st.odd.remove(account + "/" + id); for q in Quality.allCases { let n = SongStore.Name(account: account, song: id, quality: q); st.files[n] = nil; st.live[n] = nil } }
            return (new, st.odd.count != before ? st.odd : nil)
        }
        if let odd { UserDefaults.standard.set(Array(odd), forKey: "streamOdd") }
        for id in new { for q in Quality.allCases { store.drop(.init(account: account, song: id, quality: q)) } }
    }
    static func another(_ a: RemoteSong, _ b: RemoteSong) -> Bool {
        a.size > 0 && b.size > 0 && a.size != b.size && (a.kind != b.kind || abs(a.duration - b.duration) > 1 || abs(a.bitRate - b.bitRate) > max(8, a.bitRate / 10))
    }
    func service(_ account: String) -> (any MusicService)? { state.withLock { $0.services[account] } }
    func song(_ account: String, _ id: String) -> RemoteSong? { state.withLock { $0.songs[account]?[id] } }
    var way: Way { state.withLock { $0.way } }
    func set(_ w: Way) { let was = state.withLock { s in defer { s.way = w }; return s.way }; if was != w { again(); line.async { self.drive() } } }
    func set(_ w: Wishes) { state.withLock { $0.wishes = w }; line.async { self.makeRoom() } }
    /// The song that plays and the next one stay, however little room there is: else they would be fetched again and again.
    private func makeRoom() { let (most, near) = state.withLock { ($0.wishes.room, Array($0.plan.prefix(2))) }; store.shrink(to: most, but: near.compactMap { Self.parts(place($0)) }) }
    /// Is told of what happens to the songs that are on their way. On any thread.
    func onNews(_ f: @escaping @Sendable (URL, StreamFile.News) -> Void) { state.withLock { $0.news = f } }

    // ---------- The same song in several places ----------

    /// The addresses a song has besides the one it goes by.
    func set(same: [URL: [URL]]) { state.withLock { $0.same = same } }
    /// Whether this server can be asked for anything now.
    func set(_ account: String, away: Bool) { state.withLock { if away { $0.away.insert(account) } else { $0.away.remove(account) } } }
    func all(_ u: URL) -> [URL] { state.withLock { [u] + ($0.same[u] ?? []) } }
    /// Where it is taken from now: where it is under way already, what is here, a server that can be reached, and else where it always was.
    private func place(_ u: URL) -> URL {
        let (all, away) = state.withLock { s -> ([URL], Set<String>) in
            guard let more = s.same[u] else { return ([u], []) }
            let all = [u] + more
            if let on = all.first(where: { v in Self.parts(v).map { p in Quality.allCases.contains { q in s.live[.init(account: p.account, song: p.song, quality: q)]?.file.map { !$0.isWhole && $0.fault == nil && !s.away.contains(p.account) } == true } } == true }) { return ([on], []) }
            return (all, s.away)
        }
        guard all.count > 1 else { return all[0] }
        return all.first { Self.parts($0).map { store.has($0.account, $0.song) } == true } ?? all.first { Self.parts($0).map { !away.contains($0.account) } == true } ?? u
    }
    /// The song as a file on this device, in whatever quality.
    func whole(_ u: URL) -> URL? { for v in all(u) { if let (a, s) = Self.parts(v), let w = store.whole(a, s) { return w.url } }; return nil }
    func isKept(_ u: URL) -> Bool { all(u).contains { Self.parts($0).map { store.isKept($0.account, $0.song) } == true } }
    /// It can be played now: it is here, or a server that has it can be reached.
    func reaches(_ u: URL) -> Bool {
        if whole(u) != nil { return true }
        return state.withLock { s in s.way != .none && ([u] + (s.same[u] ?? [])).contains { Self.parts($0).map { !s.away.contains($0.account) && s.services[$0.account] != nil } == true } }
    }

    /// It is under way from a server that is gone, and another one has it: whoever waits for it had better ask again.
    func isElsewhere(_ u: URL) -> Bool {
        state.withLock { s in
            guard let more = s.same[u], s.way != .none else { return false }
            let all = ([u] + more).compactMap(Self.parts)
            func flows(_ p: (account: String, song: String)) -> Bool { Quality.allCases.contains { s.live[.init(account: p.account, song: p.song, quality: $0)]?.file.map { $0.fault == nil } == true } }
            return !all.contains { !s.away.contains($0.account) && flows($0) } && all.contains { !s.away.contains($0.account) && s.services[$0.account] != nil }
        }
    }

    // ---------- Songs ----------

    /// The file of a song that is all here, if it is good enough for how we are connected now.
    func here(_ u: URL) -> URL? {
        guard let (a, s) = Self.parts(place(u)), let w = store.whole(a, s) else { return nil }
        if w.quality == .original { return w.url }
        let want = state.withLock { st -> Quality? in guard let song = st.songs[a]?[s] else { return nil }; return Self.quality(song, st, a) }
        guard let want, way != .none else { return w.url }
        return want != .original && want.rawValue <= w.quality.rawValue ? w.url : nil
    }
    private static func quality(_ s: RemoteSong, _ st: State, _ account: String) -> Quality {
        let want = st.way == .mobile ? st.wishes.mobile : st.wishes.free
        guard Kinds.played(s.kind) || s.kind.isEmpty, !st.odd.contains(account + "/" + s.id) else { return want == .original ? .high : want }
        // One that is that small already is taken as it is. Where the server has not said how large it is, it decides that itself.
        if want != .original, s.bitRate > 0, s.bitRate <= want.rawValue + want.rawValue / 10 { return .original }
        return want
    }

    /// The song's bytes, on their way: the same for everybody who asks. Nil: nobody knows it.
    func file(_ u: URL) -> StreamFile? {
        guard let (a, id) = Self.parts(place(u)) else { return nil }
        return state.withLock { st -> StreamFile? in
            guard let service = st.services[a], let song = st.songs[a]?[id] else { return nil }
            let q = Self.quality(song, st, a), n = SongStore.Name(account: a, song: id, quality: q)
            // What is playing is not begun again in another quality because the way has changed.
            for k in [n] + Quality.allCases.map({ SongStore.Name(account: a, song: id, quality: $0) }) { if let f = st.live[k]?.file, !f.isWhole, f.fault?.passing != false { st.files[k] = f; return f } }
            let straight = service.sound(song, q).straight
            let guess = q == .original ? (song.size > 0 ? song.size : Int64(max(song.duration, 60) * 180_000)) : Int64(song.duration * Double(q.rawValue) * 125 * 1.02) + 200_000
            let least = q == .original && song.size > 0 ? Double(song.size) * 0.5 : song.duration * Double(q == .original ? 32 : min(q.rawValue, song.bitRate > 0 ? song.bitRate : .max)) * 125 * 0.5
            let f = StreamFile(n, duration: song.duration, kind: q == .original ? song.kind : "", guess: guess, least: least, straight: straight, store: store, wire: service.wire, ask: { service.sound(song, q).request }) { [weak self] f, news in self?.heard(u, f, news) }
            st.files[n] = f
            st.live = st.live.filter { $0.value.file != nil }; st.live[n] = Weak(file: f)
            return f
        }
    }
    /// Its file as it lies on the server could not be read here, although the server has said that it can be.
    func isOdd(_ account: String, _ song: String) -> Bool { state.withLock { $0.odd.contains(account + "/" + song) } }
    /// What came of the song came well, and nothing here can read it. True: from now on the server is asked to turn it into an MP3, so it is worth another try.
    func unreadable(_ u: URL) -> Bool {
        guard let (a, s) = Self.parts(place(u)) else { return false }
        let n = SongStore.Name(account: a, song: s, quality: .original), stored = store.whole(n) != nil
        let all = state.withLock { st -> Set<String>? in
            let f = st.live[n]?.file
            guard !st.odd.contains(a + "/" + s), st.songs[a]?[s] != nil, stored || f.map({ $0.fault == nil && $0.length > 0 }) == true else { return nil }
            st.odd.insert(a + "/" + s); st.files[n] = nil; st.live[n] = nil
            return st.odd
        }
        guard let all else { return false }
        UserDefaults.standard.set(Array(all), forKey: "streamOdd")
        log.info("song asked for in another form")
        store.drop(n)
        return true
    }
    /// The song for one reader, wherever its bytes are. Never waits.
    func bytes(_ u: URL) -> SongBytes? { let p = place(u); state.withLock { $0.fails[p] = nil }; return here(u).flatMap { SongBytes($0) } ?? file(u).map { SongBytes($0) } }

    private func heard(_ u: URL, _ f: StreamFile, _ n: StreamFile.News) {
        line.async { [self] in
            if case .whole = n {
                state.withLock { if $0.files[f.name] === f { $0.files[f.name] = nil } }
                makeRoom()
            }
            if case .failed(.answer(507)) = n { makeRoom() }          // no room on the device: what was heard longest ago makes some
            // It is about the server the song is really taken from.
            let at = Self.url(f.name.account, f.name.song)
            // One that cannot be had is not asked for again and again; only where there was no room, once more.
            if case .failed(let e) = n { state.withLock { $0.fails[at, default: 0] += e == .answer(507) ? 1 : 2 } }
            // One that stumbles waits longer each time. To look at all of them again now would begin that anew, for ever.
            if case .halting = n {} else { drive() }
            state.withLock { $0.news }?(at, n)
        }
    }

    // ---------- In which order ----------

    /// What will be played, as far as one can know: the song that plays, the next one, and then those it could also be.
    func plan(_ urls: [URL]) {
        let ours = urls.filter(Self.isOurs)
        let same = state.withLock { st in defer { st.plan = ours }; return st.plan == ours }
        if !same { line.async { self.drive() } }
    }
    private func drive() {
        let (plan, way) = state.withLock { ($0.plan, $0.way) }
        var going = false, keep: [ObjectIdentifier] = []
        for (i, u) in plan.enumerated() {
            if i < 2, let (a, s) = Self.parts(place(u)), let w = store.whole(a, s) { store.used(.init(account: a, song: s, quality: w.quality)) }
            guard here(u) == nil else { continue }
            let p = place(u); guard state.withLock({ $0.fails[p, default: 0] }) < 2 else { continue }
            if i > 1, way != .free { break }                                // on a phone network nothing is fetched on the chance
            guard let f = file(u) else { continue }
            keep.append(ObjectIdentifier(f))
            if going { if !f.isAwaited { f.fetch(false) }; continue }
            f.fetch(true, most: i < 2 ? nil : 640 << 10)
            if i < 2 { going = !f.isWhole }
        }
        // Whatever nobody wants any more is left as far as it has come.
        let old = state.withLock { [keep] st in let o = st.files.filter { !keep.contains(ObjectIdentifier($0.value)) }; for n in o.keys { st.files[n] = nil }; return Array(o.values) }
        for f in old { f.fetch(false) }
    }
    /// The way there has changed: what was under way is begun again from where it was.
    func again() { for f in state.withLock({ $0.fails = [:]; return $0.live.values.compactMap(\.file) }) { f.anew() } }
    func forget(_ account: String) {
        let old = state.withLock { st in
            let o = st.files.filter { $0.key.account == account }
            for n in o.keys { st.files[n] = nil }
            st.services[account] = nil; st.songs[account] = nil; st.away.remove(account); st.plan.removeAll { Self.parts($0)?.account == account }
            return Array(o.values)
        }
        for f in old { f.fetch(false) }
        store.forget(account)
    }
}
