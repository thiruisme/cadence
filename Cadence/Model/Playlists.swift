// Playlists — the lists a listener makes. They are kept in a small file of their own, apart from the music, and
// shown as pages of the library like everything else.
//
// Of every song a playlist remembers its id, which is where its file lies, and what the song says of itself. So a song
// whose file has been moved or renamed is found again, and one whose file is gone for a while returns to its place with it.
//
// The favourites are one of them, with a name and a place of its own: always first, and never deleted.
//
// The file is never written before it has been read, and one that cannot be understood is put aside, not written over.

import Foundation

struct Playlist: Codable, Sendable, Identifiable {
    struct Song: Codable, Sendable {
        var id: String, title: String, artist: String, album: String, duration: Double
        init(_ t: Track) { id = t.id; title = t.title; artist = t.artist; album = t.album; duration = t.duration }
        var about: String { Self.about(title, artist, album) }
        static func about(_ title: String, _ artist: String, _ album: String) -> String { "\(title)\u{1f}\(artist)\u{1f}\(album)".lowercased() }
    }
    var id = UUID().uuidString
    var name: String
    var songs: [Song] = []
    var used = Date.now.timeIntervalSince1970                // when it was last added to
}

@MainActor
final class Playlists {
    static let shared = Playlists()
    static let favourites = "favourites"
    private(set) var all: [Playlist] = [] { didSet { loved = Set(all.first { $0.id == Self.favourites }?.songs.map(\.id) ?? []) } }
    private(set) var loved: Set<String> = []                 // the favourites, by their ids. Whoever shows them looks at `Library.lists` as well
    /// The ones that were made by hand.
    var own: [Playlist] { all.filter { $0.id != Self.favourites } }
    private var known = false                                // the file has been read (or there is none yet)
    nonisolated private static let file = Library.dataDir.appending(path: "playlists.json")
    private static let writer = DispatchQueue(label: "cadence.playlists", qos: .userInitiated)

    /// What is on file. Nil: there is a file, and it cannot be read now (before the first unlock after a restart).
    nonisolated static func read() -> [Playlist]? {
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return [] }
        guard let data = try? Data(contentsOf: file) else { return nil }
        if let kept = try? JSONDecoder().decode([Playlist].self, from: data) { return kept }
        let aside = file.deletingLastPathComponent().appending(path: "playlists-damaged-\(Int(Date.now.timeIntervalSince1970)).json")
        log.error("playlists: the file is damaged and was put aside")
        try? FileManager.default.moveItem(at: file, to: aside)
        return []
    }
    /// Take over what was read, if that has not happened yet.
    func take(_ kept: [Playlist]?) {
        guard !known, let kept else { return }
        all = kept; known = true
        if Library.shared.loaded { Library.shared.playlistsChanged() }          // it could not be read when the library came
    }

    private func change(_ what: () -> Void) {
        if !known { take(Self.read()) }
        guard known else { return }
        what()
        save()
        Library.shared.playlistsChanged()
    }
    private func save() {
        guard known, !Trial.on else { return }
        let all = all
        Self.writer.async {
            let e = JSONEncoder(); e.outputFormatting = .withoutEscapingSlashes
            do { try e.encode(all).write(to: Self.file, options: .atomic) } catch { log.error("playlists: \(error.localizedDescription, privacy: .public)") }
        }
    }

    // ---------- What can be done with them ----------

    @discardableResult func make(_ name: String, _ tracks: [Track]) -> String {
        var p = Playlist(name: name)
        p.songs = Self.once(tracks, not: [])
        change { all.append(p) }
        return p.id
    }
    /// Returns how many of the songs were not in it yet.
    @discardableResult func add(_ tracks: [Track], to id: String) -> Int {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return 0 }
        let new = Self.once(tracks, not: Set(all[i].songs.map(\.id)))
        change { all[i].songs += new; all[i].used = Date.now.timeIntervalSince1970 }
        return new.count
    }
    func remove(_ song: String, from id: String) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        change { all[i].songs.removeAll { $0.id == song } }
    }
    /// These songs of it in this order. What it holds besides, whose file is not there now, keeps its place.
    func arrange(_ order: [String], in id: String) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        var songs = all[i].songs, seen = Set<String>()
        let shown = Set(order), places = songs.indices.filter { shown.contains(songs[$0].id) && seen.insert(songs[$0].id).inserted }
        let known = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), new = order.compactMap { known[$0] }
        guard new.count == places.count else { return }                    // it has changed meanwhile
        for (p, s) in zip(places, new) { songs[p] = s }
        guard songs.map(\.id) != all[i].songs.map(\.id) else { return }
        change { all[i].songs = songs }
    }
    func isFavourite(_ t: Track) -> Bool { loved.contains(t.id) }
    /// The newest stands first.
    func favourite(_ t: Track, _ on: Bool) {
        guard on != isFavourite(t) else { return }
        change {
            if !all.contains(where: { $0.id == Self.favourites }) { all.insert(Playlist(id: Self.favourites, name: "Favourites"), at: 0) }
            let i = all.firstIndex { $0.id == Self.favourites }!
            if on { all[i].songs.insert(.init(t), at: 0); all[i].used = Date.now.timeIntervalSince1970 } else { all[i].songs.removeAll { $0.id == t.id } }
        }
    }
    func rename(_ id: String, _ name: String) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        change { all[i].name = name }
    }
    func delete(_ id: String) { change { all.removeAll { $0.id == id } } }

    /// A song is in a playlist once.
    private static func once(_ tracks: [Track], not there: Set<String>) -> [Playlist.Song] {
        var seen = there
        return tracks.filter { seen.insert($0.id).inserted }.map(Playlist.Song.init)
    }

    // ---------- As pages of the library ----------

    /// The page of all playlists, made of the songs as they are now.
    func page() -> Node {
        let lib = Library.shared, page = Node(.category, "Playlists", key: "playlists", viewKey: "playlists")
        var moved = false
        for p in all.indices.sorted(by: { a, b in all[a].id == Self.favourites || all[b].id != Self.favourites && natLess(all[a].name, all[b].name) }) {
            let n = Node(.playlist, all[p].name, key: all[p].id, viewKey: "playlist")
            var seen = Set<String>(), covers = Set<String>()
            for s in all[p].songs.indices {
                guard let t = lib.song(all[p].songs[s]) else { continue }
                if t.id != all[p].songs[s].id { all[p].songs[s].id = t.id; moved = true }       // its file has moved: go by the new place from now on
                guard seen.insert(t.id).inserted else { continue }
                n.add(.song(t, t.artistName))
                if n.covers.count < 4, covers.insert(t.hasArt ? t.artKey : t.albumName).inserted { n.covers.append(t) }
            }
            n.subtitle = plural(n.children.count, "song")
            page.add(n)
        }
        page.subtitle = plural(all.count, "playlist")
        if moved { save() }
        return page
    }
}
