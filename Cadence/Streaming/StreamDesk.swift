// StreamDesk — where the player goes for a song of a server. It is asked with an address of our own, "cadence-song://<account>/<song>",
// which stays the same wherever the bytes happen to be, and answers with a file on this device or with one that is filling.
//
// Any thread may ask. Which songs are fetched, and in which order, follows from what the player says it will play (`plan`), from what is
// on the screen (`watch`) and from where a finger comes down (`touch`). One after the other, each at full speed, and then the line rests:
//
//   1  the song that plays, whole; if its start is here already, not before it has played for two seconds: many a song is left sooner
//   2  the starts of those a swipe can lead to, the next one first      a start: the index and ten seconds of sound (SongStart)
//   3  the starts of the songs on an open page                          not over a phone network
//   4  the next song, whole
//   5  if it is wished for: the next five, and the last five that were heard, whole
//
// The start of a song under a finger is fetched beside all that.

import AVFoundation
import Foundation
import os

final class StreamDesk: @unchecked Sendable {
    static let shared = StreamDesk()
    static let scheme = "cadence-song"

    /// How we are connected.
    enum Way: Int, Sendable { case none, mobile, free }
    struct Wishes: Sendable, Equatable { var free = Quality.original, mobile = Quality.high, room: Int64 = 4 << 30, wide = Wide.off }
    /// Whether whole songs are fetched far ahead, and over which networks.
    enum Wide: Int, Sendable, CaseIterable { case off, free, always }
    /// What will be played, as far as one can know. Songs that are this device's own are left out.
    struct Plan: Sendable, Equatable {
        var now: URL?, next: URL?
        var near: [URL?] = []                     // what a swipe can lead to besides the next one: these over a phone network too
        var far: [URL?] = []                      // and these not
        var after: [URL?] = [], before: [URL?] = []          // for fetching far ahead: what comes, in its order, and what was heard, the last one first
        var settled = true                        // the song has played for a while: now there is time for that
    }

    let store = SongStore(passing: StreamPlaces.caches.appending(path: "Songs"), lasting: StreamPlaces.data.appending(path: "Songs"))
    /// Every file somebody still reads from, so that there are never two of the same song; `files` are those we hold on to ourselves.
    private struct Weak { weak var file: StreamFile? }
    private struct State {
        var services: [String: any MusicService] = [:], songs: [String: [String: RemoteSong]] = [:]
        var files: [SongStore.Name: StreamFile] = [:], live: [SongStore.Name: Weak] = [:], plan = Plan(), page: [URL] = [], touched: URL?, touches = 0, began = ContinuousClock.now, fails: [URL: Int] = [:], way = Way.free, sparing = false, wishes = Wishes()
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
    /// `sparing`: the system has been asked to use little data.
    func set(_ w: Way, sparing: Bool = false) {
        let was = state.withLock { s in defer { s.way = w; s.sparing = sparing }; return (s.way, s.sparing) }
        if was.0 != w { again() }
        if was != (w, sparing) { line.async { self.drive() } }
    }
    func set(_ w: Wishes) { let was = state.withLock { s in defer { s.wishes = w }; return s.wishes }; line.async { self.makeRoom(); if was != w { self.drive() } } }
    /// The song that plays and the next one stay, however little room there is: else they would be fetched again and again. Those that are fetched far ahead stay within half the room.
    private func makeRoom() {
        let (most, plan) = state.withLock { ($0.wishes.room, $0.plan) }
        store.shrink(to: most, but: ([plan.now, plan.next].compactMap(\.self) + wide()).compactMap { Self.parts(place($0)) })
    }
    /// The songs that are to be here whole, far ahead and behind, as many as half the room holds.
    private func wide() -> [URL] {
        let (plan, way, sparing, wishes) = state.withLock { ($0.plan, $0.way, $0.sparing, $0.wishes) }
        guard !sparing, wishes.wide == .always && way != .none || wishes.wide == .free && way == .free else { return [] }
        var left = wishes.room / 2, out: [URL] = []
        for u in (plan.after + plan.before).compactMap(\.self) where u != plan.now && u != plan.next && !out.contains(u) {
            guard let (a, id) = Self.parts(place(u)), let s = song(a, id) else { continue }
            if !store.isKept(a, id) { left -= store.size(a, id) > 0 ? store.size(a, id) : Keeper.size(s, way == .mobile ? wishes.mobile : wishes.free) }
            if left < 0 { break }
            out.append(u)
        }
        return out
    }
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
            switch n { case .whole, .failed: Keeper.shared.look(); default: break }
            state.withLock { $0.news }?(at, n)
        }
    }

    // ---------- In which order ----------

    func plan(_ p: Plan) {
        var p = p
        func ours(_ u: URL?) -> URL? { u.flatMap { Self.isOurs($0) ? $0 : nil } }
        p.now = ours(p.now); p.next = ours(p.next); p.near = p.near.map(ours).filter { $0 != nil }; p.far = p.far.map(ours).filter { $0 != nil }; p.after = p.after.map(ours).filter { $0 != nil }; p.before = p.before.map(ours).filter { $0 != nil }
        let (same, other) = state.withLock { [p] st in defer { st.plan = p }; let o = st.plan.now != p.now; if o { st.began = .now }; return (st.plan == p, o) }
        if !same { line.async { self.drive(); if other { Keeper.shared.look() } } }
    }
    /// The song that plays, the next one, and then those it could also be.
    func plan(_ urls: [URL]) { plan(Plan(now: urls.first, next: urls.count > 1 ? urls[1] : nil, far: urls.dropFirst(2).map { $0 })) }
    /// The songs that can be seen on a page that stands still, the likeliest first. None: it has been left.
    func watch(_ urls: [URL]) {
        let urls = Array(urls.filter(Self.isOurs).prefix(12))
        let same = state.withLock { st in defer { st.page = urls }; return st.page == urls }
        if !same { line.async { self.drive() } }
    }
    /// A finger has come down on a song: most likely it is wanted in a tenth of a second. Nil: it was not meant.
    func touch(_ u: URL?) {
        let u = u.flatMap { Self.isOurs($0) ? $0 : nil }
        let n = state.withLock { st -> Int? in guard u != nil || st.touched != nil else { return nil }; st.touched = u; st.touches += 1; return st.touches }
        guard let n else { return }
        line.async { self.drive() }
        // Whoever taps it plays it, and then it is in the plan. If not, that was all.
        if u != nil { line.asyncAfter(deadline: .now() + 4) { if self.state.withLock({ st in guard st.touches == n else { return false }; st.touched = nil; return true }) { self.drive() } } }
    }
    /// It can begin at once.
    func isReady(_ u: URL) -> Bool { here(u) != nil || under(place(u))?.isReady == true }
    /// Its file, if there is one already.
    private func under(_ u: URL) -> StreamFile? {
        guard let (a, s) = Self.parts(u) else { return nil }
        let all = state.withLock { st in Quality.allCases.compactMap { st.live[.init(account: a, song: s, quality: $0)]?.file } }
        return all.first { !$0.isWhole }
    }

    /// The song that plays is on its way, good enough to be kept as it comes: how much of it is here. To fetch it a second time would be for nothing.
    func arriving(_ account: String, _ song: String, for want: Quality) -> Double? {
        let now = state.withLock { $0.plan.now }
        guard let now, let at = Self.parts(place(now)), at == (account, song), let f = under(Self.url(account, song)), f.fault == nil else { return nil }
        return f.name.quality == .original || want != .original && f.name.quality.rawValue >= want.rawValue ? f.share : nil
    }

    private static let pause = Duration.seconds(2)
    /// It has not failed before.
    private func hopeful(_ u: URL) -> Bool { state.withLock { $0.fails[u, default: 0] < 2 } }

    private func drive() {
        let s = state.withLock { (plan: $0.plan, page: $0.page, touched: $0.touched, way: $0.way, sparing: $0.sparing, wishes: $0.wishes, began: $0.began) }
        enum Kind { case whole, start, page, wide }
        var jobs: [(u: URL, kind: Kind)] = [], keep: [ObjectIdentifier] = [], going = false
        func add(_ u: URL?, _ k: Kind) { if let u, !jobs.contains(where: { $0.u == u && ($0.kind == k || $0.kind == .whole) }) { jobs.append((u, k)) } }
        let young = Self.pause - s.began.duration(to: .now), passing = young > .zero && s.plan.now.map { here($0) == nil && under(place($0))?.isReady == true } == true
        if passing { line.asyncAfter(deadline: .now() + Double(young.components.attoseconds) / 1e18 + Double(young.components.seconds) + 0.02) { self.drive() } }
        add(s.plan.now, passing ? .start : .whole)
        if s.way != .none, !s.sparing {
            add(s.plan.next, .start); for u in s.plan.near { add(u, .start) }
            if s.way == .free { for u in s.plan.far { add(u, .start) }; if s.wishes.free == .original { for u in s.page { add(u, .page) } } }          // a server is not made to turn a whole page into MP3
        }
        if !passing { add(s.plan.next, .whole) }
        // Not where the device is nearly full: what is fetched would be thrown away again.
        let far = passing || !s.plan.settled ? [] : wide(), free = far.isEmpty ? 0 : (try? store.passing.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity).map(Int64.init) ?? .max
        if free > 2 << 30 { for u in far { add(u, .wide) } }

        if let u = s.touched, here(u) == nil, hopeful(place(u)), let f = file(u) { keep.append(ObjectIdentifier(f)); if !f.isReady, u != s.plan.now { f.fetch(true, brief: true) } }
        for (u, kind) in jobs {
            let p = place(u)
            if kind == .whole, let (a, s) = Self.parts(p), let w = store.whole(a, s) { store.used(.init(account: a, song: s, quality: w.quality)) }
            guard here(u) == nil, hopeful(p) else { continue }
            let brief = kind == .start || kind == .page
            // One that can only be opened when it is all there has no start: on a page, or over a phone network, it is left.
            if brief, kind == .page || s.way != .free, let (a, id) = Self.parts(p), let x = song(a, id), SongStart.takesAll(x.kind) { continue }
            // After the one that is under way the others wait, as far as they have come.
            if going { if let f = under(p), !keep.contains(ObjectIdentifier(f)) { keep.append(ObjectIdentifier(f)); if !f.isAwaited { f.fetch(false) } }; continue }
            guard let f = file(u) else { continue }
            let held = keep.contains(ObjectIdentifier(f)); if !held { keep.append(ObjectIdentifier(f)) }
            if brief, f.isReady { continue }
            f.fetch(true, brief: brief)
            // A server that does not answer does not hold up what another one has.
            going = brief ? !f.isReady && f.fault == nil : !f.isWhole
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
            st.services[account] = nil; st.songs[account] = nil; st.away.remove(account); 
            func gone(_ u: URL?) -> Bool { u.flatMap(Self.parts)?.account == account }
            if gone(st.plan.now) { st.plan.now = nil }; if gone(st.plan.next) { st.plan.next = nil }; if gone(st.touched) { st.touched = nil }
            for k in [\Plan.near, \.far, \.after, \.before] { st.plan[keyPath: k].removeAll(where: gone) }; st.page.removeAll(where: gone)
            return Array(o.values)
        }
        for f in old { f.fetch(false) }
        store.forget(account)
    }
}
