// Served — the servers' songs, as the library has them.
//
// A song of a server is a song like any other: it stands in the same albums, lists and searches, and is played the same way. What is
// different about it is in this file, and in the few lines elsewhere that ask `isServed`. How servers are spoken to is in Streaming/.
//
// Of a song that is in several places one is shown (see Twins). The others are remembered, so that a playlist or a favourite there
// still finds it, and it plays from whichever can be reached.

import Foundation
import Observation
import os
import UIKit

/// Where the servers' things are kept.
enum StreamPlaces {
    static let data = Library.dataDir
    static let caches = URL.cachesDirectory.appending(path: "Servers")
    static let secrets = (Bundle.main.bundleIdentifier ?? "cadence") + ".servers"
}

extension Track {
    /// "r/<account>/<song>"
    static func id(_ account: String, _ song: String) -> String { "r/\(account)/\(song)" }
    /// Which song of which server an id names.
    static func served(_ id: String) -> (account: String, song: String)? {
        guard id.hasPrefix("r/") else { return nil }
        let rest = id.dropFirst(2)
        guard let i = rest.firstIndex(of: "/") else { return nil }
        return (String(rest[..<i]), String(rest[rest.index(after: i)...]))
    }
    var isServed: Bool { server != nil }
    var served: (account: String, song: String)? { server == nil ? nil : Track.served(id) }
    /// The whole song as a file on this phone. Nil for one that is still on its server, or on its way.
    var file: URL? {
        guard isServed else { return url }
        return url.flatMap { StreamDesk.shared.whole($0) }
    }

    /// It can be played now: it is here, or its server can be reached.
    var isWithin: Bool { !isServed || url.map { StreamDesk.shared.reaches($0) } == true }
    /// Where it is had from, for the book.
    var origin: String {
        guard isServed, let url else { return "device" }
        return StreamDesk.shared.whole(url) == nil ? "server" : StreamDesk.shared.isKept(url) ? "kept" : "passing"
    }

    init(_ s: RemoteSong, on account: String) {
        self.init(id: Track.id(account, s.id), relPath: "")
        server = account
        title = s.title.isEmpty ? "Untitled" : s.title; artist = s.artist; album = s.album; albumArtist = s.albumArtist
        trackNo = s.track; discNo = s.disc; year = s.year; duration = s.duration
        if s.added > 0 { added = s.added }
        size = s.size
        if !s.cover.isEmpty { art = .served(account, s.cover); artKey = "S|\(account)|\(s.cover)" }
    }
}

final class Served: Sendable {
    static let shared = Served()
    private struct State { var all: [(account: String, songs: [Track])] = [], left: [(Account, Catalogue)]? }
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    var isEmpty: Bool { state.withLock { $0.all.allSatisfy { $0.songs.isEmpty } } }

    /// What the last run left. Off the main thread; false if it cannot be read yet.
    func read() -> Bool {
        guard let left = Streams.read() else { return false }
        set(left.map { ($0.0.id, $0.1.songs) })
        state.withLock { $0.left = left }
        return true
    }
    /// And that handed on to the main thread, once.
    @MainActor func begin() {
        guard let left = state.withLock({ s in defer { s.left = nil }; return s.left }) else { return }
        Streams.shared.changed = { lists in if lists { Playlists.shared.served(); Library.shared.playlistsChanged() } else { Library.shared.served() } }
        FarState.shared.begin()
        Smart.shared.past = { await Self.past() }
        // Whether it is on the mains is asked for only by those who have it fetch songs.
        Smart.shared.plugged = { let d = UIDevice.current; d.isBatteryMonitoringEnabled = true; return d.batteryState != .unplugged }
        Streams.shared.start(left)
        Player.shared.arrived()
    }

    /// Everything there is, and all that was played of it in the last year or so: for the songs that are fetched ahead.
    @MainActor private static func past() async -> Smart.Past? {
        let lib = Library.shared
        guard lib.loaded, let heard = await Book.shared.ask({ try Book.past($0, days: 400) }) else { return nil }
        let songs = lib.allSongs, loved = Playlists.shared.loved
        // A play knows its song by the name it had then: it may be had from somewhere else now.
        let now = Dictionary(heard.map { ($0.id, lib.song($0.asSong)?.id) }, uniquingKeysWith: { a, _ in a })
        return await Task.detached(priority: .utility) {
            var at: [String: Int] = [:], out: [Smart.Past.Song] = []
            out.reserveCapacity(songs.count)
            for (i, t) in songs.enumerated() {
                at[t.id] = i
                let who = Scanner.artistKey(t)
                out.append(.init(url: t.isServed ? t.url : nil, album: who + "\u{1f}" + t.albumName.lowercased(), artist: who, loved: loved.contains(t.id), added: t.added ?? 0))
            }
            return Smart.Past(songs: out, plays: heard.compactMap { p in (now[p.id] ?? nil).flatMap { at[$0] }.map { Habits.Play($0, at: p.at, weight: p.weight, p.shuffled ? .shuffled : .list) } })
        }.value
    }

    // What is played is told to the server it is had from, and to no other: else it would count twice.
    @MainActor func began(_ t: Track) { if let (a, s) = t.served { Streams.shared.did(.began(s), a) } }
    @MainActor func played(_ t: Track, _ at: Double) { if let (a, s) = t.served { Streams.shared.did(.played(s, at: at), a) } }

    func set(_ all: [(String, [RemoteSong])]) {
        let new = all.map { (account: $0.0, songs: Self.tracks($0.1, $0.0)) }
        state.withLock { $0.all = new }
    }
    private static func tracks(_ songs: [RemoteSong], _ account: String) -> [Track] {
        var out = songs.map { Track($0, on: account) }
        // An album of several singers that nobody has put a name over is one album all the same.
        var singers: [String: Set<String>] = [:]
        for s in songs where s.albumArtist.isEmpty && !s.albumID.isEmpty { singers[s.albumID, default: []].insert(s.artist.lowercased()) }
        if singers.contains(where: { $0.value.count > 1 }) {
            for (i, s) in songs.enumerated() where s.albumArtist.isEmpty && (singers[s.albumID]?.count ?? 0) > 1 { out[i].filedUnder = "Various Artists" }
        }
        return out
    }

    /// Everything there is, and which of these songs stand for which others (see Twins).
    func joined(_ local: [Track]) -> (songs: [Track], twins: [String: String]) {
        let all = state.withLock { $0.all }.filter { !$0.songs.isEmpty }
        guard !all.isEmpty else { StreamDesk.shared.set(same: [:]); return (local, [:]) }
        let lists = [local] + all.map(\.songs)
        let a = Twins.match(lists.enumerated().map { l, s in s.map { t in
            let r = l == 0 ? nil : t.served.flatMap { StreamDesk.shared.song($0.account, $0.song) }
            return Twins.Entry(title: t.title, artist: t.artist, albumArtist: t.albumArtist.isEmpty ? t.filedUnder ?? "" : t.albumArtist, album: t.album, track: t.trackNo, disc: t.discNo, duration: t.duration, worth: r.map { Twins.Entry($0).worth } ?? 0)
        } }, own: true)
        var songs = local, twins: [String: String] = [:], same: [URL: [URL]] = [:]
        songs.reserveCapacity(lists.reduce(0) { $0 + $1.count })
        for l in lists.indices.dropFirst() {
            for i in lists[l].indices {
                let p = a.shown[l][i]
                guard p.list == l, p.at == i else {
                    let head = lists[p.list][p.at]
                    twins[lists[l][i].id] = head.id
                    if head.isServed, let u = head.url, let v = lists[l][i].url { same[u, default: []].append(v) }
                    continue
                }
                var t = lists[l][i]
                if let n = a.names[p] { t.album = n.album; if t.filedUnder == nil { t.albumArtist = n.albumArtist } }
                songs.append(t)
            }
        }
        StreamDesk.shared.set(same: same)
        return (songs, twins)
    }
}

/// What changes about the servers' songs while the app is open, for whoever shows them or works on them.
@MainActor @Observable
final class FarState {
    static let shared = FarState()
    private(set) var came = 0                                 // goes up when a whole song has come: what needs all of it can be done now
    func begin() {
        Streams.shared.news = { _, n in if case .whole = n { let s = FarState.shared; s.came += 1; for w in s.waiting.values { w.yield() } } }
        Streams.shared.moved = { Player.shared.arrived() }
    }

    /// The sign for it in the player.
    var signed = UserDefaults.standard.object(forKey: "downloadShown") as? Bool ?? true { didSet { UserDefaults.standard.set(signed, forKey: "downloadShown") } }
    /// How much of a song is here to stay because it was asked for: 0 none, 1 all. Nil: it is the phone's own.
    func saved(_ t: Track) -> Double? {
        guard let (a, s) = t.served else { return nil }
        let far = Streams.shared
        _ = far.arrivals
        guard far.isKept(a, s) else { return 0 }
        if let n = far.coming(a, s) { return min(0.99, max(0.01, n)) }
        return t.url.map(StreamDesk.shared.isKept) == true ? 1 : 0
    }
    /// Is to be here without a network, or no longer.
    func save(_ tracks: [Track], _ on: Bool) {
        Streams.shared.keep(tracks.compactMap(\.served), on)
        Book.shared.mark(tracks.filter(\.isServed), on ? "kept" : "unkept")
    }

    @ObservationIgnored private var waiting: [UUID: AsyncStream<Void>.Continuation] = [:]
    /// Waits until all of a song is here, for as long as somebody wants to know, but not for ever. Its outline and its map can be drawn only then.
    func whole(_ t: Track) async -> Bool {
        if !t.isServed || t.file != nil { return true }
        let id = UUID(), (all, more) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        waiting[id] = more
        let end = Task { try? await Task.sleep(for: .seconds(900)); more.finish() }
        defer { waiting[id] = nil; end.cancel() }
        for await _ in all { if t.file != nil { return true } }
        return false
    }

    /// How a song stands: on the phone to stay, only on its server, or not to be had at all just now. Nil: nothing worth a sign.
    enum Stand { case kept, away }
    /// How strongly a row is printed: one that cannot be had stands back.
    func ink(_ t: Track?) -> Double { t.map { $0.isServed && stand($0) == .away } ?? false ? 0.38 : 1 }
    func stand(_ t: Track) -> Stand? {
        guard let (a, _) = t.served else { return nil }
        let all = Streams.shared
        _ = all.arrivals
        if let u = t.url, StreamDesk.shared.isKept(u) { return .kept }
        return (all.way == .none || all.server(a)?.isAway != false) && !t.isWithin ? .away : nil
    }
}
