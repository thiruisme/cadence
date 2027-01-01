// Navidrome — spoken to through the Subsonic API with OpenSubsonic's additions, as it answers since version 0.50 or so.
// What opens the server is the password mixed with a word of our own (MD5, as the API wants it), made once: the password itself is not kept.

import CryptoKit
import Foundation
import os

struct Navidrome: MusicService {
    static let kind = ServiceKind(id: "navidrome", name: "Navidrome", port: 4533)
    let wire: Wire, user: String, secret: Secret
    private let known = OSAllocatedUnfairLock(initialState: [String: (mark: String, at: ContinuousClock.Instant, list: RemoteList)]())
    init(_ a: Account, _ s: Secret) { wire = Wire(a.addresses[0], trusted: a.trusted); user = a.user; secret = s }

    static func meet(_ w: Wire) async throws -> Found? {
        let (d, a) = try await w.data(w.request("/rest/ping.view", who))          // without a name it says no, but it says who it is
        guard let i = try? JSONDecoder().decode(Envelope<Status>.self, from: d).body, i.type?.lowercased() == "navidrome" else { return nil }
        return Found(kind: kind.id, url: w.place(a, "/rest/ping.view"), name: kind.name, version: i.serverVersion ?? "")
    }
    /// It has no id and would say "yes" to being anybody's. But it signs the addresses of its covers with a word only it knows, opens those to
    /// everyone, and turns forged ones away: whoever can still show such covers is the one they came from. Two of them, as one may be the picture
    /// every server shows where there is none.
    static func same(_ w: Wire, _ a: Account) async throws -> Same {
        var said = !a.marks.contains { signed($0.path) }
        var right = 0
        for (i, m) in a.marks.enumerated() where signed(m.path) {
            do {
                let r = w.request(m.path, [("size", m.size)]), (d, h) = try await w.data(r)
                if let u = h.url, Wire.same(u, w.base), Data(SHA256.hash(data: d)) == m.print { right += 1; if right == 2 { return .ours(fresh: i == 1) } }
                said = true
            } catch let e as StreamError {
                switch e { case .gone, .refused, .answer(400), .answer(403): said = true; case .answer: continue; default: throw e }          // it may only be busy
            }
        }
        guard said else { throw StreamError.unreachable }
        return try await there(w) == nil ? .other : .unsure
    }
    /// An address as it makes them, and nothing else a server might say.
    private static func signed(_ p: String) -> Bool { p.hasPrefix("/share/img/") && p.utf8.count > 30 && p.utf8.dropFirst(11).allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0) } && !p.contains("..") }
    func marks(_ songs: [RemoteSong]) async -> [Mark]? {
        struct Info: Decodable { struct I: Decodable { var smallImageUrl: String? }; var albumInfo: I }
        var albums: [String] = [], seen = Set<String>()
        for s in songs where !s.cover.isEmpty && !s.albumID.isEmpty && seen.insert(s.cover).inserted { albums.append(s.albumID) }
        var out: [Mark] = []
        for a in albums.pieces(max(1, albums.count / 6)).prefix(6).compactMap(\.first) {
            do {
                guard let t = try await ask("getAlbumInfo2", [("id", a)], Info.self).albumInfo.smallImageUrl, let u = URLComponents(string: t), let at = u.percentEncodedPath.range(of: "/share/img/") else { continue }
                let path = String(u.percentEncodedPath[at.lowerBound...]); guard Self.signed(path) else { continue }
                let size = u.queryItems?.first { $0.name == "size" }?.value ?? "300", (d, h) = try await wire.data(wire.request(path, [("size", size)]))
                if d.count > 200, h.mimeType?.hasPrefix("image") == true { out.append(Mark(path: path, size: size, print: Data(SHA256.hash(data: d)))) }
            } catch StreamError.unreachable { return nil } catch { continue }
        }
        // The picture every server shows where there is none says nothing: it comes more than once, or is the only one that is no other server's.
        let count = Dictionary(out.map { ($0.print, 1) }, uniquingKeysWith: +), own = out.filter { count[$0.print] == 1 }
        return own.count < 2 ? [] : Array(own.prefix(3))
    }

    static func enter(_ f: Found, user: String, password: String) async throws -> (Account, Secret) {
        let a = Account(id: "", kind: kind.id, server: f.url.host() ?? f.name, user: user, addresses: [f.url], trusted: f.trusted), k = secret(password)
        let me = Navidrome(a, k); defer { me.wire.close() }
        try await me.say("ping", [])
        return (a, k)
    }

    static func secret(_ password: String) -> Secret {
        let salt = (0..<16).map { _ in String(UInt8.random(in: 0...15), radix: 16) }.joined()
        return Secret(token: Insecure.MD5.hash(data: Data((password + salt).utf8)).map { String(format: "%02x", $0) }.joined(), salt: salt)
    }

    // ---------- Asking ----------

    static let who = [("v", "1.16.1"), ("c", "Cadence"), ("f", "json")]
    private var me: [(String, String)] { [("u", user), ("t", secret.token), ("s", secret.salt)] + Self.who }

    private struct Envelope<T: Decodable>: Decodable {
        var body: T
        enum Keys: String, CodingKey { case body = "subsonic-response" }
        init(from d: Decoder) throws { body = try d.container(keyedBy: Keys.self).decode(T.self, forKey: .body) }
    }
    struct Status: Decodable { struct Fault: Decodable { var code: Int }; var status: String, error: Fault?, type: String?, serverVersion: String? }
    private struct Nothing: Decodable {}

    /// What is asked goes in the body, so that neither the key nor a long list of songs stands in an address.
    private func ask<T: Decodable>(_ what: String, _ q: [(String, String)] = [], _: T.Type = T.self) async throws -> T {
        var r = wire.request("/rest/" + what + ".view", method: "POST")
        r.httpBody = Data(Wire.form(me + q).utf8)
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let (d, _) = try await wire.data(r)
        guard let s = try? JSONDecoder().decode(Envelope<Status>.self, from: d).body else { throw StreamError.odd }
        if s.status != "ok" {
            switch s.error?.code { case 40, 41, 42, 43, 44: throw StreamError.refused; case 70: throw StreamError.gone; case 50: throw StreamError.answer(403); case let c: throw StreamError.answer(400 + (c ?? 0)) }
        }
        do { return try JSONDecoder().decode(Envelope<T>.self, from: d).body } catch { throw StreamError.odd }
    }
    private func say(_ what: String, _ q: [(String, String)]) async throws { _ = try await ask(what, q, Nothing.self) }

    // ---------- What there is ----------

    private struct Gain: Decodable { var trackGain: Float?, trackPeak: Float? }
    private struct Song: Decodable {
        var id: String, title: String?, album: String?, artist: String?, displayArtist: String?, displayAlbumArtist: String?, albumId: String?
        var track: Int?, discNumber: Int?, year: Int?, duration: Double?, created: String?, suffix: String?, size: Int64?, bitRate: Int?, coverArt: String?, replayGain: Gain?
    }
    private struct Album: Decodable { var id: String, coverArt: String?, artist: String?, displayArtist: String?, isCompilation: Bool? }
    private struct Results: Decodable { struct Result: Decodable { var song: [Song]?, album: [Album]? }; var searchResult3: Result }
    private struct Lists: Decodable { struct Some: Decodable { var playlist: [List]? }; var playlists: Some }
    private struct List: Decodable { var id: String, name: String?, owner: String?, readonly: Bool?, changed: String?, songCount: Int?, entry: [Song]? }
    private struct One: Decodable { var playlist: List }
    private struct Loved: Decodable { struct Some: Decodable { struct S: Decodable { var id: String, starred: String? }; var song: [S]? }; var starred2: Some }
    private struct Scan: Decodable { struct S: Decodable { var scanning: Bool?, count: Int?, lastScan: String? }; var scanStatus: S }
    private static let most = 500

    func catalogue(_ old: Catalogue?, tell: @escaping @Sendable (Double) -> Void) async throws -> Catalogue {
        let scan = try await ask("getScanStatus", [], Scan.self).scanStatus
        let mark = "\(scan.lastScan ?? "") \(scan.count ?? 0)", now = Date.now.timeIntervalSince1970
        var c = old ?? Catalogue()
        let known = c.lists
        async let lists = lists(known), loved = loved()
        // Its songs change when it looks through its folders, and it says when that was.
        if old == nil || c.mark != mark || scan.lastScan == nil || now - c.asked > 7 * 86_400 {
            var albums: [String: Album] = [:], at = 0
            while true {
                let p = try await ask("search3", [("query", ""), ("albumCount", "\(Self.most)"), ("albumOffset", "\(at)"), ("songCount", "0"), ("artistCount", "0")], Results.self).searchResult3.album ?? []
                for a in p { albums[a.id] = a }
                at += p.count
                if p.count < Self.most { break }
            }
            var out: [RemoteSong] = [], seen = Set<String>()
            at = 0
            while true {
                let p = try await ask("search3", [("query", ""), ("songCount", "\(Self.most)"), ("songOffset", "\(at)"), ("albumCount", "0"), ("artistCount", "0")], Results.self).searchResult3.song ?? []
                for s in p where seen.insert(s.id).inserted { out.append(Self.song(s, albums[s.albumId ?? ""])) }
                at += p.count
                if let n = scan.count, n > 0 { tell(min(1, Double(at) / Double(n))) }
                if p.count < Self.most { break }
            }
            c.songs = out; c.asked = now
            c.mark = scan.scanning == true ? "" : mark             // it is still looking: ask for all of it again the next time
        }
        c.lists = try await lists; c.loved = try await loved
        return c
    }
    private static func song(_ s: Song, _ a: Album?) -> RemoteSong {
        var r = RemoteSong(id: s.id)
        r.title = s.title ?? ""; r.album = s.album ?? ""; r.albumID = s.albumId ?? ""
        r.artist = s.displayArtist ?? s.artist ?? ""
        r.albumArtist = s.displayAlbumArtist ?? a?.displayArtist ?? a?.artist ?? ""
        r.track = s.track ?? 0; r.disc = s.discNumber ?? 0; r.year = s.year ?? 0
        r.duration = s.duration ?? 0; r.added = seconds(s.created)
        r.kind = Kinds.named(s.suffix ?? ""); r.size = s.size ?? 0; r.bitRate = s.bitRate ?? 0
        r.cover = a?.coverArt ?? s.coverArt ?? ""
        r.words = true                                              // it says so only when asked for them
        if let g = s.replayGain?.trackGain { r.gain = g; r.peak = s.replayGain?.trackPeak }
        return r
    }
    /// A list is only asked for again if it was changed, or after an hour: one that is made by a rule may not say that it was.
    private func lists(_ old: [RemoteList]) async throws -> [RemoteList] {
        var out: [RemoteList] = []
        for l in try await ask("getPlaylists", [], Lists.self).playlists.playlist ?? [] {
            let mark = "\(l.changed ?? "") \(l.songCount ?? -1) \(l.name ?? "")"
            if l.changed != nil, let k = known.withLock({ $0[l.id] }), k.mark == mark, k.at.duration(to: .now) < .seconds(3600) { out.append(k.list); continue }
            do {
                let p = try await ask("getPlaylist", [("id", l.id)], One.self).playlist
                out.append(RemoteList(id: l.id, name: p.name ?? l.name ?? "", songs: (p.entry ?? []).map(\.id), fixed: p.readonly ?? l.readonly ?? (l.owner.map { $0.lowercased() != user.lowercased() } ?? false)))
                known.withLock { [new = out.last!] in $0[l.id] = (mark, .now, new) }
            } catch StreamError.gone { continue }
        }
        return out
    }
    /// It tells how often only with the album a song is on: the albums heard last, then.
    func heard() async throws -> [RemoteHeard] {
        struct Few: Decodable { struct L: Decodable { struct A: Decodable { var id: String }; var album: [A]? }; var albumList2: L }
        struct Full: Decodable { struct A: Decodable { struct S: Decodable { var id: String, playCount: Int?, played: String? }; var song: [S]? }; var album: A }
        var out: [RemoteHeard] = []
        for a in try await ask("getAlbumList2", [("type", "recent"), ("size", "40")], Few.self).albumList2.album ?? [] {
            for s in try await ask("getAlbum", [("id", a.id)], Full.self).album.song ?? [] { if let n = s.playCount, n > 0 { out.append(RemoteHeard(song: s.id, count: n, last: seconds(s.played))) } }
        }
        return out
    }
    private func loved() async throws -> [String] {
        (try await ask("getStarred2", [], Loved.self).starred2.song ?? []).sorted { ($0.starred ?? "") > ($1.starred ?? "") }.map(\.id)
    }

    // ---------- One song ----------

    func sound(_ s: RemoteSong, _ q: Quality) -> SoundRequest {
        SoundRequest(request: wire.request("/rest/stream.view", me + [("id", s.id)] + (q == .original ? [("format", "raw")] : [("format", "mp3"), ("maxBitRate", "\(q.rawValue)")])), straight: q != .original)
    }
    func cover(_ c: String, px: Int) -> URLRequest? { c.isEmpty ? nil : wire.request("/rest/getCoverArt.view", me + [("id", c), ("size", "\(px)")]) }

    func words(_ song: String) async throws -> String? {
        struct Words: Decodable {
            struct Line: Decodable { var start: Double?, value: String? }
            struct Some: Decodable { var line: [Line]?, synced: Bool?, offset: Double? }
            struct All: Decodable { var structuredLyrics: [Some]? }
            var lyricsList: All
        }
        do {
            let all = try await ask("getLyricsBySongId", [("id", song)], Words.self).lyricsList.structuredLyrics ?? []
            guard let w = all.first(where: { $0.synced == true }) ?? all.first, let lines = w.line, !lines.isEmpty else { return nil }
            return lines.map { l in (w.synced == true ? l.start.map { clock(($0 - (w.offset ?? 0)) / 1000) } ?? "" : "") + (l.value ?? "") }.joined(separator: "\n")
        } catch StreamError.gone { return nil }
    }

    // ---------- What is told ----------

    private func change(_ list: String, _ how: ([String]) -> [String]) async throws {
        let now = (try await ask("getPlaylist", [("id", list)], One.self).playlist.entry ?? []).map(\.id), new = how(now)
        guard new != now else { return }
        if new.isEmpty { try await say("updatePlaylist", [("playlistId", list)] + now.indices.map { ("songIndexToRemove", "\($0)") }) }          // without a song the other would not touch it
        else { try await say("createPlaylist", [("playlistId", list)] + new.map { ("songId", $0) }) }
    }
    func tell(_ deed: Deed) async throws {
        switch deed {
        case .love(let s, let on): try await say(on ? "star" : "unstar", [("id", s)])
        case .began(let s): try await say("scrobble", [("id", s), ("submission", "false")])
        case .played(let s, let at): try await say("scrobble", [("id", s), ("submission", "true"), ("time", "\(Int(at * 1000))")])
        case .add(let s, let l): try await change(l) { now in now + s.filter { !now.contains($0) } }
        case .remove(let s, let l): try await change(l) { $0.filter { !s.contains($0) } }
        case .arrange(let s, let l): try await change(l) { arranged($0, s) }
        case .rename(let l, let n): try await say("updatePlaylist", [("playlistId", l), ("name", n)])
        case .drop(let l): try await say("deletePlaylist", [("id", l)])
        }
    }
    func make(_ name: String, _ songs: [String]) async throws -> String {
        try await ask("createPlaylist", [("name", name)] + songs.map { ("songId", $0) }, One.self).playlist.id
    }
}
