// Jellyfin — its API as of version 10.9 and later. A song's id there is one for everybody; lists, favourites and counts are the user's.

import Foundation

struct Jellyfin: MusicService {
    static let kind = ServiceKind(id: "jellyfin", name: "Jellyfin", port: 8096)
    let wire: Wire, user: String
    init(_ a: Account, _ s: Secret) { wire = Wire(a.addresses[0], header: Self.header(s.token), trusted: a.trusted); user = a.userID }

    static func meet(_ w: Wire) async throws -> Found? {
        struct Info: Decodable { var ServerName: String?, Version: String?, ProductName: String?, Id: String? }
        let (d, a) = try await w.data(w.request("/System/Info/Public"))
        guard let i = try? JSONDecoder().decode(Info.self, from: d), let id = i.Id, i.ProductName?.localizedCaseInsensitiveContains("jellyfin") != false else { return nil }
        return Found(kind: kind.id, url: w.place(a, "/System/Info/Public"), name: i.ServerName ?? kind.name, version: i.Version ?? "", serverID: id)
    }

    /// Who is asking. The server lists us under this name, and keeps one key for each device.
    static func header(_ key: String?) -> [String: String] {
        func clean(_ s: String) -> String { String(s.unicodeScalars.filter { $0.isASCII && $0 != "\"" && $0.value >= 32 }.map(Character.init)) }
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1"
        #if os(macOS)
        let device = "Mac"
        #else
        let device = "iPhone"
        #endif
        var h = "MediaBrowser Client=\"Cadence\", Device=\"\(device)\", DeviceId=\"\(Accounts.device)\", Version=\"\(clean(v))\""
        if let key { h += ", Token=\"\(clean(key))\"" }
        return ["Authorization": h]
    }

    // ---------- Signing in ----------

    private struct Entry: Decodable { struct User: Decodable { var Id: String, Name: String }; var User: User, AccessToken: String }
    private static func post(_ f: Found, _ path: String, _ body: [String: String]) async throws -> (Account, Secret) {
        let w = Wire(f.url, header: header(nil), trusted: f.trusted); defer { w.close() }
        var r = w.request(path, method: "POST")
        r.httpBody = try JSONEncoder().encode(body); r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (d, _) = try await w.data(r)
        guard let e = try? JSONDecoder().decode(Entry.self, from: d) else { throw StreamError.odd }
        return (Account(id: "", kind: kind.id, server: f.name, user: e.User.Name, userID: e.User.Id, serverID: f.serverID, addresses: [f.url], trusted: f.trusted), Secret(token: e.AccessToken))
    }
    static func enter(_ f: Found, user: String, password: String) async throws -> (Account, Secret) { try await post(f, "/Users/AuthenticateByName", ["Username": user, "Pw": password]) }
    /// Quick Connect, where the server has it switched on.
    private struct Quick: Decodable { var Authenticated: Bool, Secret: String, Code: String }
    static func ticket(_ f: Found) async -> Ticket? {
        let w = Wire(f.url, header: header(nil), trusted: f.trusted); defer { w.close() }
        guard let on = try? await w.data(w.request("/QuickConnect/Enabled")).0, String(decoding: on, as: UTF8.self).lowercased() == "true",
              let d = try? await w.data(w.request("/QuickConnect/Initiate", method: "POST")).0, let q = try? JSONDecoder().decode(Quick.self, from: d) else { return nil }
        return Ticket(code: q.Code, secret: q.Secret)
    }
    static func enter(_ f: Found, _ t: Ticket) async throws -> (Account, Secret)? {
        let w = Wire(f.url, header: header(nil), trusted: f.trusted); defer { w.close() }
        let (d, _) = try await w.data(w.request("/QuickConnect/Connect", [("secret", t.secret)]))
        guard let q = try? JSONDecoder().decode(Quick.self, from: d) else { throw StreamError.odd }
        return q.Authenticated ? try await post(f, "/Users/AuthenticateWithQuickConnect", ["Secret": t.secret]) : nil
    }
    func leave() async { _ = try? await wire.data(wire.request("/Sessions/Logout", method: "POST")) }

    // ---------- What there is ----------

    private struct Page: Decodable { var Items: [Item], TotalRecordCount: Int? }
    private struct Item: Decodable {
        struct Mine: Decodable { var IsFavorite: Bool?, PlayCount: Int?, LastPlayedDate: String? }
        struct Named: Decodable { var Name: String? }
        struct Source: Decodable { var Size: Int64?, Bitrate: Int?, Container: String? }
        var Id: String, Name: String?, `Type`: String?
        var Artists: [String]?, Album: String?, AlbumArtist: String?, AlbumArtists: [Named]?, AlbumId: String?
        var IndexNumber: Int?, ParentIndexNumber: Int?, ProductionYear: Int?, RunTimeTicks: Int64?, DateCreated: String?
        var Container: String?, HasLyrics: Bool?, AlbumPrimaryImageTag: String?, ImageTags: [String: String]?, NormalizationGain: Float?
        var UserData: Mine?

        var song: RemoteSong {
            var s = RemoteSong(id: Id)
            s.title = Name ?? ""; s.album = Album ?? ""; s.albumID = AlbumId ?? ""
            s.artist = Artists?.joined(separator: ", ") ?? ""
            let whose = (AlbumArtists ?? []).compactMap(\.Name).joined(separator: ", ")
            s.albumArtist = whose.isEmpty ? AlbumArtist ?? "" : whose
            if s.artist.isEmpty { s.artist = s.albumArtist }
            s.track = IndexNumber ?? 0; s.disc = ParentIndexNumber ?? 0; s.year = ProductionYear ?? 0
            s.duration = Double(RunTimeTicks ?? 0) / 1e7; s.added = seconds(DateCreated)
            s.kind = Kinds.named(Container ?? "")
            if let a = AlbumId, let t = AlbumPrimaryImageTag { s.cover = a + "/" + t } else if let t = ImageTags?["Primary"] { s.cover = Id + "/" + t }
            s.words = HasLyrics ?? false; s.gain = NormalizationGain
            return s
        }
    }
    private func page(_ q: [(String, String)]) async throws -> Page {
        do { return try JSONDecoder().decode(Page.self, from: await wire.data(wire.request("/Items", [("userId", user), ("recursive", "true")] + q)).0) } catch is DecodingError { throw StreamError.odd }
    }
    private static let songs = [("includeItemTypes", "Audio"), ("fields", "DateCreated"), ("enableImageTypes", "Primary"), ("imageTypeLimit", "1"), ("enableUserData", "false"), ("sortBy", "DateCreated,SortName")]
    private static let bare = [("enableImages", "false"), ("enableUserData", "false")]
    private static let most = 1000

    /// All songs, or those that were changed since a moment, page after page.
    private func songs(since: Double?, tell: (Double) -> Void) async throws -> [RemoteSong] {
        var out: [RemoteSong] = [], seen = Set<String>(), at = 0, total = Int.max
        while at < total {
            var q = Self.songs + [("startIndex", "\(at)"), ("limit", "\(Self.most)"), ("enableTotalRecordCount", at == 0 ? "true" : "false")]
            if let since { q.append(("minDateLastSaved", stamp(since))) }
            let p = try await page(q)
            if at == 0 { total = p.TotalRecordCount ?? 0; out.reserveCapacity(max(0, min(total, 100_000))) }
            for i in p.Items where seen.insert(i.Id).inserted { out.append(i.song) }
            guard !p.Items.isEmpty else { break }
            at += p.Items.count
            tell(Double(at) / Double(max(1, total)))
        }
        return out
    }

    func catalogue(_ old: Catalogue?, tell: @escaping @Sendable (Double) -> Void) async throws -> Catalogue {
        let (_, a) = try await wire.data(wire.request("/System/Info/Public"))
        // The server's own clock says since when. Two minutes are asked for twice, in case something was being written just then.
        let now = a.value(forHTTPHeaderField: "Date").flatMap(Self.date) ?? Date.now.timeIntervalSince1970
        var c = old ?? Catalogue()
        let since = Double(c.mark)
        async let lists = lists(), loved = loved()
        var whole = true
        if let since, now - c.asked < 7 * 86_400, now >= since {
            let new = try await songs(since: since - 120) { _ in }
            let total = try await page([("includeItemTypes", "Audio"), ("limit", "0"), ("enableTotalRecordCount", "true")]).TotalRecordCount ?? 0
            var at = Dictionary(c.songs.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            for s in new { if let i = at[s.id] { c.songs[i] = s } else { at[s.id] = c.songs.count; c.songs.append(s) } }
            whole = c.songs.count != total                      // some are gone: which, only the whole list can say
        }
        if whole { c.songs = try await songs(since: nil, tell: tell); c.asked = now }
        c.lists = try await lists; c.loved = try await loved
        c.mark = "\(Int(now))"
        return c
    }
    private static func date(_ s: String) -> Double? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f.date(from: s)?.timeIntervalSince1970
    }
    private func loved() async throws -> [String] {
        try await page([("includeItemTypes", "Audio"), ("isFavorite", "true")] + Self.bare).Items.map(\.Id)
    }
    func heard() async throws -> [RemoteHeard] {
        try await page([("includeItemTypes", "Audio"), ("filters", "IsPlayed"), ("sortBy", "DatePlayed"), ("sortOrder", "Descending"), ("limit", "500"), ("enableImages", "false"), ("enableTotalRecordCount", "false")]).Items.compactMap { i in
            guard let u = i.UserData, let n = u.PlayCount, n > 0 else { return nil }
            return RemoteHeard(song: i.Id, count: n, last: seconds(u.LastPlayedDate))
        }
    }
    private func lists() async throws -> [RemoteList] {
        var out: [RemoteList] = []
        for p in try await page([("includeItemTypes", "Playlist")] + Self.bare).Items {
            do {
                let ids = try await ids(p.Id)
                if !ids.songs.isEmpty || !ids.other { out.append(RemoteList(id: p.Id, name: p.Name ?? "", songs: ids.songs, fixed: ids.other)) }          // one of films is none of ours
            } catch let e as StreamError where !e.passing && e != .refused { continue }
        }
        return out
    }
    private func ids(_ list: String) async throws -> (songs: [String], other: Bool) {
        let (d, _) = try await wire.data(wire.request("/Playlists/\(Wire.part(list))/Items", [("userId", user)] + Self.bare))
        guard let p = try? JSONDecoder().decode(Page.self, from: d) else { throw StreamError.odd }
        let songs = p.Items.filter { $0.Type == "Audio" }.map(\.Id)
        return (songs, songs.count < p.Items.count)
    }

    // ---------- One song ----------

    func sound(_ s: RemoteSong, _ q: Quality) -> SoundRequest {
        q == .original ? SoundRequest(request: wire.request("/Audio/\(Wire.part(s.id))/stream", [("static", "true")]), free: true)
            : SoundRequest(request: wire.request("/Audio/\(Wire.part(s.id))/stream.mp3", [("audioCodec", "mp3"), ("audioBitRate", "\(q.rawValue * 1000)"), ("maxAudioChannels", "2")]), straight: true, free: true)
    }
    func cover(_ c: String, px: Int) -> URLRequest? {
        let p = c.split(separator: "/", maxSplits: 1)
        guard p.count == 2 else { return nil }
        return wire.request("/Items/\(Wire.part(String(p[0])))/Images/Primary", [("fillWidth", "\(px)"), ("fillHeight", "\(px)"), ("quality", "90"), ("tag", String(p[1]))])
    }
    func words(_ song: String) async throws -> String? {
        struct Words: Decodable { struct Line: Decodable { var Text: String?, Start: Double? }; var Lyrics: [Line] }
        do {
            let w = try JSONDecoder().decode(Words.self, from: await wire.data(wire.request("/Audio/\(Wire.part(song))/Lyrics")).0)
            return w.Lyrics.map { l in (l.Start.map { clock($0 / 1e7) } ?? "") + (l.Text ?? "") }.joined(separator: "\n")
        } catch StreamError.gone { return nil } catch is DecodingError { return nil }
    }

    // ---------- What is told ----------

    private func send(_ path: String, _ q: [(String, String)] = [], method: String = "POST", _ body: [String: Any]? = nil) async throws {
        var r = wire.request(path, q, method: method)
        if let body { r.httpBody = try JSONSerialization.data(withJSONObject: body); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        try await wire.data(r)
    }
    /// The server takes a list as a whole: so what it holds now is read first, and what the listener did is done to that.
    /// Two changes close together, and its own housekeeping now and then puts the older list back: so it is read again until nothing is left to do.
    private func change(_ list: String, _ how: ([String]) -> [String]) async throws {
        for _ in 0..<6 {
            let now = try await ids(list), new = how(now.songs)
            guard new != now.songs, !now.other else { return }
            try await send("/Playlists/\(Wire.part(list))", ["Ids": new])
            try? await Task.sleep(for: .milliseconds(350))
        }
        throw StreamError.answer(500)                          // later, then
    }
    private func send(_ path: String, _ body: [String: Any]) async throws { try await send(path, [], method: "POST", body) }

    func tell(_ deed: Deed) async throws {
        switch deed {
        case .love(let s, let on): try await send("/UserFavoriteItems/\(Wire.part(s))", [("userId", user)], method: on ? "POST" : "DELETE")
        // The server counts a song as soon as it is told that it plays; so that is only said of one that plays, and what was heard is written down by its date.
        case .began: break
        case .played(let s, let at): try await send("/UserPlayedItems/\(Wire.part(s))", [("userId", user), ("datePlayed", stamp(at))])
        case .add(let s, let l): try await change(l) { now in now + s.filter { !now.contains($0) } }
        case .remove(let s, let l): try await change(l) { $0.filter { !s.contains($0) } }
        case .arrange(let s, let l): try await change(l) { arranged($0, s) }
        case .rename(let l, let n): try await send("/Playlists/\(Wire.part(l))", ["Name": n])
        case .drop(let l): try await send("/Items/\(Wire.part(l))", method: "DELETE")
        }
    }
    func make(_ name: String, _ songs: [String]) async throws -> String {
        struct New: Decodable { var Id: String }
        var r = wire.request("/Playlists", method: "POST")
        // Left out, IsPublic counts as yes, and everybody with an account there would see the list.
        r.httpBody = try JSONSerialization.data(withJSONObject: ["Name": name, "Ids": songs, "UserId": user, "MediaType": "Audio", "IsPublic": false]); r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do { return try JSONDecoder().decode(New.self, from: await wire.data(r).0).Id } catch is DecodingError { throw StreamError.odd }
    }
}

/// These in this order; what is there besides keeps its place.
func arranged(_ now: [String], _ order: [String]) -> [String] {
    let there = Set(now), want = order.filter(there.contains), moved = Set(want)
    var i = 0
    return now.map { s in guard moved.contains(s), i < want.count else { return s }; i += 1; return want[i - 1] }
}
