// Twins — the same song in several places: on this device, on one server, on another. It is shown once.
//
// Which copy is shown is decided for a whole album at a time, so that one album does not come half from here and half from there: the
// device's own first, then the server that has most of it, then the one that has it in the better quality, then the one signed in to
// first. What only another has is put to it. Which copy is played is another matter, and settled when it is played (see `StreamDesk`): one that
// is on this device already, else one whose server can be reached.
//
// Two songs are the same if title, album, number and artist agree and they are equally long to within two seconds. A live take, a
// remix or the same song on a compilation is another song.

import Foundation

enum Twins {
    struct Entry: Sendable {
        var title: String, artist: String, albumArtist: String, album: String, track: Int, disc: Int, duration: Double
        var worth = 0                                  // of two copies the one that is worth more is shown
        init(title: String, artist: String, albumArtist: String, album: String, track: Int, disc: Int, duration: Double, worth: Int = 0) {
            self.title = title; self.artist = artist; self.albumArtist = albumArtist; self.album = album; self.track = track; self.disc = disc; self.duration = duration; self.worth = worth
        }
        init(_ s: RemoteSong) {
            self.init(title: s.title, artist: s.artist, albumArtist: s.albumArtist, album: s.album, track: s.track, disc: s.disc, duration: s.duration, worth: Kinds.lossless(s.kind) ? 5000 : s.bitRate)
        }
    }
    struct Names: Sendable, Equatable { var albumArtist: String, album: String }
    struct Answer: Sendable {
        /// For every song of every list the one that is shown for it: (list, place). Itself, if it is shown.
        var shown: [[Place]]
        /// Where the same album is written in two ways, the way it is written here.
        var names: [Place: Names]
    }
    struct Place: Hashable, Sendable { var list: Int, at: Int }

    /// `lists`: the songs of each place in the order they were added. If `own`, the first are the device's, which nothing is put before.
    static func match(_ lists: [[Entry]], own: Bool) -> Answer {
        var a = Answer(shown: lists.enumerated().map { l, s in s.indices.map { Place(list: l, at: $0) } }, names: [:])
        guard lists.count(where: { !$0.isEmpty }) > 1 else { return a }
        var albums: [String: [Place]] = [:]
        for (l, s) in lists.enumerated() { for i in s.indices { albums[plain(s[i].album), default: []].append(Place(list: l, at: i)) } }
        for (name, all) in albums where Set(all.map(\.list)).count > 1 {
            let by = Dictionary(grouping: all, by: \.list)
            func rank(_ l: Int) -> (Int, Int, Int) {
                if own, l == 0 { return (.max, 0, 0) }
                let s = by[l]!
                return name.isEmpty ? (0, 0, -l) : (s.count, s.reduce(0) { $0 + lists[l][$1.at].worth } / s.count, -l)
            }
            var there: [String: [Place]] = [:], heads: [String: Names] = [:]
            for l in by.keys.sorted(by: { rank($0) > rank($1) }) {
                for p in by[l]! {
                    let e = lists[l][p.at], t = title(e.title)
                    if let q = there[t]?.first(where: { $0.list != l && same(lists[$0.list][$0.at], e) }) { a.shown[l][p.at] = q; continue }
                    there[t, default: []].append(p)
                    let whose = e.albumArtist.isEmpty ? e.artist : e.albumArtist, k = plain(whose)
                    if let h = heads[k] { if h.album != e.album || h.albumArtist != whose { a.names[p] = h } } else { heads[k] = Names(albumArtist: whose, album: e.album) }
                }
            }
        }
        return a
    }

    private static func same(_ a: Entry, _ b: Entry) -> Bool {
        guard abs(a.duration - b.duration) < 2 || a.duration == 0 || b.duration == 0, a.track == b.track || a.track == 0 || b.track == 0, a.disc == b.disc || a.disc < 2 && b.disc < 2 else { return false }
        let x = [plain(a.artist), plain(a.albumArtist)].filter { !$0.isEmpty }, y = [plain(b.artist), plain(b.albumArtist)].filter { !$0.isEmpty }
        return x.isEmpty || y.isEmpty || x.contains { p in y.contains { $0 == p || $0.contains(p) || p.contains($0) } }
    }

    /// Without what two people write differently: capitals, accents, the kind of quotation mark or dash, "&" for "and".
    static func plain(_ s: String) -> String {
        var out = "", gap = false, latin = true
        out.reserveCapacity(s.utf8.count)
        for u in s.unicodeScalars {
            switch u.value {
            case 0x20, 0x09, 0xa0, 0x3000: gap = !out.isEmpty; continue
            default: break
            }
            if gap { out.unicodeScalars.append(" "); gap = false }
            switch u.value {
            case 0x2018, 0x2019, 0x02bc, 0x60, 0xb4: out.unicodeScalars.append("'")
            case 0x201c, 0x201d: out.unicodeScalars.append("\"")
            case 0x2010...0x2015: out.unicodeScalars.append("-")
            case 0x2026: out += "..."
            case 0x26: out += "and"
            default: out.unicodeScalars.append(u); if u.value > 0x24f, !(0x300...0x36f).contains(u.value) { latin = false }
            }
        }
        // Only in Latin letters is an accent something that is left out. In Tamil a vowel would go with it, in Japanese the sound of the consonant.
        return latin ? out.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) : out.lowercased().precomposedStringWithCanonicalMapping
    }
    /// And without who else sings, which some write into the title.
    private static func title(_ s: String) -> String {
        let p = plain(s)
        for mark in [" (feat", " [feat", " feat. ", " (ft.", " [ft.", " ft. ", " (with ", " (featuring", " featuring "] { if let r = p.range(of: mark), r.lowerBound > p.startIndex { return String(p[..<r.lowerBound]) } }
        return p
    }
}
