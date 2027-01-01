// Track and Node: the library's data.
//
// The tree: Library > (Folders | Artists | Albums | Songs) > ... > track.
// It is built once, off the main thread, and never changed afterwards (a rescan builds a new tree), so
// nodes can be read from anywhere.

import Foundation

enum ArtSource: Codable, Hashable, Sendable {
    case none
    case embedded            // a picture inside the audio file
    case file(String)        // a picture next to it (path below the music folder)
    case media(UInt64)       // the artwork of an item in the iPhone's Music library
    case served(String, String)          // a server's, by the account and its own name for it
}

struct Track: Codable, Sendable, Identifiable {
    var id: String               // "f/<path below the music folder>", "m/<Music library id>" or "r/<account>/<song>"
    var relPath: String          // file tracks only
    var mediaID: UInt64 = 0      // Music library tracks only
    var mediaURL: URL?
    var title = "", artist = "", album = "", albumArtist = ""
    var trackNo = 0, discNo = 0, year = 0
    var duration = 0.0
    var art = ArtSource.none
    var artKey = ""              // songs that share a cover share this
    var mtime = 0.0
    var size: Int64 = 0
    var added: Double?           // when it came into the library, in seconds since 1970
    var filedUnder: String?      // the album artist the scan gave it, where its tags name none
    var server: String?          // a server's song: which account (see Served)

    var isFile: Bool { mediaID == 0 && server == nil }
    var url: URL? { isFile ? Library.musicRoot.appending(path: relPath) : served.map { StreamDesk.url($0.account, $0.song) } ?? mediaURL }
    /// Whose album it is on: what goes by artist goes by this.
    var groupArtist: String { albumArtist.isEmpty ? filedUnder ?? artistName : albumArtist }
    var artistName: String { artist.isEmpty ? "Unknown Artist" : artist }
    /// Songs that name no album belong together as far as they lie in one folder, and go by its name.
    var albumName: String {
        if !album.isEmpty { return album }
        let (dir, disc) = folder
        let name = ((disc > 0 ? (dir as NSString).deletingLastPathComponent : dir) as NSString).lastPathComponent
        return name.isEmpty ? "Unknown Album" : name
    }
    /// The folder it lies in, and which disc that is if it is one of several: "Album/CD2".
    var folder: (path: String, disc: Int) {
        let dir = (relPath as NSString).deletingLastPathComponent
        guard let m = (dir as NSString).lastPathComponent.wholeMatch(of: /(?i)(?:cd|disc|disk)[ _-]*(\d{1,2})(?!\d).*/) else { return (dir, 0) }
        return (dir, Int(m.1) ?? 0)
    }
    var fileName: String { (relPath as NSString).lastPathComponent }
    var byline: String { album.isEmpty ? artistName : "\(artistName) — \(album)" }

    /// The same song (which is all that == asks), and nothing that is shown of it or played from it is different either.
    func looks(like o: Track) -> Bool {
        id == o.id && title == o.title && artist == o.artist && album == o.album && albumArtist == o.albumArtist && artKey == o.artKey && art == o.art
            && filedUnder == o.filedUnder && trackNo == o.trackNo && discNo == o.discNo && year == o.year && duration == o.duration && mediaURL == o.mediaURL
            && mtime == o.mtime && size == o.size && added == o.added
    }
}

extension Track: Hashable {
    static func == (a: Track, b: Track) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

enum NodeKind: Sendable { case root, category, folder, artist, album, playlist, track }

final class Node: @unchecked Sendable, Identifiable {
    let kind: NodeKind
    let title: String
    let key: String              // unique among its siblings; a path of keys finds a node again after a rescan
    let viewKey: String          // which remembered view settings its list uses
    let track: Track?
    var subtitle = ""
    var detail = ""
    var year = 0
    var added = 0.0                      // when it came in; an album: the last of its songs
    var covers: [Track] = []             // a playlist: up to four songs of different albums, whose covers make up its own
    var children: [Node] = []
    weak var parent: Node?
    private var allTracksCache: [Track]?
    private var childIndex: [String: Node]?

    init(_ kind: NodeKind, _ title: String, key: String, viewKey: String = "", track: Track? = nil) {
        self.kind = kind; self.title = title; self.key = key; self.viewKey = viewKey; self.track = track
    }

    var id: ObjectIdentifier { ObjectIdentifier(self) }

    func add(_ child: Node) { child.parent = self; children.append(child) }

    /// A song as it stands in a list.
    static func song(_ t: Track, _ subtitle: String) -> Node {
        let n = Node(.track, t.title, key: t.id, track: t)
        n.year = t.year; n.added = t.added ?? 0; n.subtitle = subtitle; n.detail = formatTime(t.duration)
        return n
    }

    /// Put `child` in the place of the one with the same key, or before the one with the key `next`. The one change that is made to a finished
    /// tree, for the playlists; main thread only.
    func put(_ child: Node, before next: String) {
        child.parent = self
        if let i = children.firstIndex(where: { $0.key == child.key }) { children[i] = child }
        else { children.insert(child, at: children.firstIndex { $0.key == next } ?? children.count) }
        childIndex = nil; allTracksCache = nil; coverCache = nil
    }

    /// Every song at or below this node, in list order. Main thread only (it remembers its answer).
    var allTracks: [Track] {
        if let c = allTracksCache { return c }
        var out: [Track] = []
        collect(&out)
        allTracksCache = out
        return out
    }
    private func collect(_ into: inout [Track]) {
        if let t = track { into.append(t) }
        for c in children { c.collect(&into) }
    }
    var directTracks: [Track] { children.compactMap(\.track) }
    var holdsSongs: Bool { children.last?.track != nil }               // songs stand after folders
    var firstTrack: Track? {
        if let t = track { return t }
        for c in children { if let t = c.firstTrack { return t } }
        return nil
    }
    /// Whose songs they are.
    var by: String {
        let first = firstTrack?.groupArtist ?? ""
        return children.contains { $0.track.map { $0.groupArtist != first } ?? false } ? "Various Artists" : first
    }
    /// The song whose cover stands for all of it: the first that has one. Main thread only (it remembers its answer).
    var cover: Track? {
        if let t = track { return t }
        if let c = coverCache { return c }
        let c = pictured ?? firstTrack
        coverCache = c
        return c
    }
    private var pictured: Track? {
        if let t = track { return t.artKey.isEmpty ? nil : t }
        for c in children { if let t = c.pictured { return t } }
        return nil
    }
    private var coverCache: Track??
    var keyPath: [String] {
        var a: [String] = []
        var n: Node? = self
        while let x = n, x.parent != nil { a.insert(x.key, at: 0); n = x.parent }
        return a
    }
    func child(key: String) -> Node? {
        if childIndex == nil { childIndex = Dictionary(children.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a }) }
        return childIndex?[key]
    }
}

// ---------- Ordering ----------

/// "Track 2" before "Track 10", case ignored: the order Finder uses.
@inline(__always) func natLess(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }
@inline(__always) func natCompare(_ a: String, _ b: String) -> Int {
    switch a.localizedStandardCompare(b) { case .orderedAscending: -1; case .orderedDescending: 1; default: 0 }
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0 else { return "0:00" }
    let s = Int(seconds + 0.5)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

func plural(_ n: Int, _ one: String) -> String { "\(n) \(one)\(n == 1 ? "" : "s")" }
