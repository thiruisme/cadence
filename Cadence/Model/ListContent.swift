// How a list is shown: its size (four view modes), its order, and the sections that order makes
// (first letters, or years).

import Foundation
import Observation

enum ViewMode: Int, CaseIterable, Sendable {
    case compact, list, grid3, grid2
    var label: String { ["Compact", "List", "Small grid", "Large grid"][rawValue] }
    var symbol: String { ["list.dash", "list.bullet", "square.grid.3x3", "square.grid.2x2"][rawValue] }
    var columns: Int { self == .grid3 ? 3 : (self == .grid2 ? 2 : 1) }
}

struct ViewSetting: Equatable, Sendable {
    var mode = ViewMode.list
    var sort = 0                 // 0 the list's own order, 1 title, 2 artist, 3 album, 4 year, 5 track number, 6 length, 7 when it was added, newest first, 8 how often it was played, most first
    var reverse = false
}

@MainActor @Observable
final class ViewSettings {
    static let shared = ViewSettings()
    private var stored: [String: [String: Int]] = UserDefaults.standard.dictionary(forKey: "views") as? [String: [String: Int]] ?? [:]

    /// An artist's page is the page of all albums with only theirs on it: same size, same order. What differs is that its own
    /// order (0) is by year where that of all albums is by title, so by title is 1 there.
    func get(_ viewKey: String) -> ViewSetting {
        if viewKey == "artist" { var s = get("albums"); if s.sort != 4, s.sort != 7, s.sort != 8 { s.sort = 1 }; return s }
        let v = stored[viewKey]
        var s = ViewSetting()
        s.mode = viewKey == "album" ? .compact : (viewKey == "albums" ? .grid2 : .list)
        if let v {
            s.mode = ViewMode(rawValue: v["mode"] ?? 1) ?? .list
            s.sort = v["sort"] ?? 0
            s.reverse = (v["reverse"] ?? 0) != 0
        }
        // Albums start out by year, newest first, until an order is chosen by hand.
        if viewKey == "albums" && (v?["chosen"] ?? 0) == 0 { s.sort = 4; s.reverse = true }
        return s
    }

    func set(_ viewKey: String, _ s: ViewSetting, choseOrder: Bool = true) {
        if viewKey == "artist" { var s = s; if s.sort == 1 { s.sort = !choseOrder && get("albums").sort == 2 ? 2 : 0 }; return set("albums", s, choseOrder: choseOrder) }
        let chosen = choseOrder || (stored[viewKey]?["chosen"] ?? 0) != 0
        stored[viewKey] = ["mode": s.mode.rawValue, "sort": s.sort, "reverse": s.reverse ? 1 : 0, "chosen": chosen ? 1 : 0]
        if !Trial.on { UserDefaults.standard.set(stored, forKey: "views") }
    }

    /// The orders a page can have, in one word each: three stand beside one another.
    static func sortChoices(_ node: Node) -> [(id: Int, label: String)] {
        switch node.viewKey {
        case "folders": node.holdsSongs ? [(0, "File"), (1, "Title"), (5, "Number")] : [(0, "Name")]
        case "artists": [(0, "Name"), (8, "Plays")]
        case "artist": [(4, "Year"), (1, "Title"), (7, "Added"), (8, "Plays")]
        case "album": [(0, "Number"), (1, "Title"), (6, "Length")]
        case "albums": [(4, "Year"), (7, "Added"), (0, "Title"), (2, "Artist"), (8, "Plays")]
        case "songs": [(0, "Title"), (2, "Artist"), (3, "Album"), (6, "Length"), (7, "Added"), (8, "Plays")]
        case "playlists": [(0, "Name")]
        case "playlist": [(0, "My order"), (1, "Title"), (2, "Artist"), (3, "Album"), (6, "Length"), (8, "Plays")]
        default: []
        }
    }
}

struct ListSection: Identifiable, Sendable {
    let id: Int
    let title: String            // what a divider shows: "A", "1998"
    let tail: String             // "3 albums"
    let rows: [ListRow]
}

struct ListRow: Identifiable, Sendable {
    let id: Int                  // index of its first item in the whole list
    let items: [Node]
}

/// A place in a list the strip at its side can go to.
struct ListMark: Sendable {
    let label: String            // on the strip: "A", "2016", "4"
    let title: String            // beside the thumb: "A", "2016", "4 min"
    let tail: String             // "3 albums"
    let first: Int               // its first item
}

struct ListContent: Sendable {
    var items: [Node] = []
    var sections: [ListSection] = []
    var dividers = false         // sections are announced by a divider (year order)
    var marks: [ListMark] = []   // empty: the list is too short, or in no order one could look something up by
    var numbered = false         // an album in track order: rows show track numbers
    var discs: [DiscRun] = []    // and then: which songs are on which disc

    func disc(of i: Int) -> DiscRun? { discs.last { $0.first <= i } }

    /// The id of the row that holds this item, or the album or artist this song is in. Main thread only.
    func position(ofKey key: String) -> Int? {
        (items.firstIndex { $0.key == key } ?? items.firstIndex { $0.track == nil && $0.allTracks.contains { $0.id == key } }).flatMap(row(of:))
    }
    func row(of i: Int) -> Int? {
        for s in sections { for r in s.rows where i >= r.id && i < r.id + r.items.count { return r.id } }
        return nil
    }

    /// Row `n`, counted from the top.
    func row(_ n: Int) -> ListRow? {
        var n = n
        for s in sections { if n < s.rows.count { return s.rows[n] }; n -= s.rows.count }
        return nil
    }

    @MainActor static func build(node: Node, setting: ViewSetting) -> ListContent {
        var c = ListContent()
        let sort = setting.sort, reverse = setting.reverse
        c.items = sorted(node.children, by: sort, reverse: reverse)
        c.numbered = node.viewKey == "album" && sort == 0
        if c.numbered { c.discs = DiscRun.runs(c.items) }
        let vk = node.viewKey
        // What the order groups by: 0 nothing, 1 title, 2 artist, 3 album, 4 year, 5 file or folder name, 6 length, 7 when it was added.
        var kind = 0
        let periods = Periods()
        func code(_ x: Node, _ kind: Int) -> String { kind == 7 ? periods.name(x.added) : Self.code(x, kind) }
        if (1...4).contains(sort) { kind = sort }
        else if sort == 6 || sort == 7 { kind = sort }
        else if sort == 0 { kind = ["artists", "albums", "songs", "playlists"].contains(vk) ? 1 : (vk == "artist" ? 4 : (vk == "folders" ? 5 : 0)) }
        if kind == 4 || kind == 7 {                              // whatever has no year or day goes last, in either direction
            func dated(_ n: Node) -> Bool { kind == 4 ? n.year > 0 : n.added > 0 }
            let known = c.items.filter(dated), unknown = c.items.filter { !dated($0) }
            if !known.isEmpty && !unknown.isEmpty { c.items = known + unknown }
        }

        // Split into runs of the same letter or year. No sections if the order does not keep them together.
        var firsts: [Int] = [], codes: [String] = []
        var together = kind != 0 && !c.items.isEmpty
        if together {
            var prev: String?
            var seen = Set<String>()
            for (i, x) in c.items.enumerated() {
                let code = code(x, kind)
                if code != prev {
                    if seen.contains(code) { together = false; break }
                    seen.insert(code); firsts.append(i); codes.append(code); prev = code
                }
            }
        }
        let cols = setting.mode.columns
        func rows(_ from: Int, _ to: Int) -> [ListRow] {
            stride(from: from, to: to, by: cols).map { ListRow(id: $0, items: Array(c.items[$0..<min($0 + cols, to)])) }
        }
        if together && !firsts.isEmpty {
            // In a grid only the years, which are announced, start a row of their own. Letters run on: a row counts
            // as the first letter that begins in it, and one that begins later in the same row has no place in the index.
            let runsOn = kind != 4 && kind != 7 && cols > 1
            for (s, first) in firsts.enumerated() {
                if runsOn, s > 0, first % cols != 0, firsts[s - 1] / cols == first / cols || firsts[s - 1] > first / cols * cols { continue }
                let end = s + 1 < firsts.count ? firsts[s + 1] : c.items.count
                let sample = c.items[first]
                let word = word(sample)
                let code = codes[s]
                let title = code.isEmpty ? (kind == 4 ? "No year" : "No date") : code
                c.sections.append(ListSection(id: s, title: title, tail: plural(end - first, word), rows: runsOn ? [] : rows(first, end)))
            }
            if runsOn {
                let starts = c.sections.map { firsts[$0.id] / cols * cols }
                c.sections = c.sections.enumerated().map { i, x in
                    ListSection(id: x.id, title: x.title, tail: x.tail, rows: rows(starts[i], i + 1 < starts.count ? starts[i + 1] : c.items.count))
                }
            }
            c.dividers = kind == 7 ? firsts.count > 1 : kind == 4 && !(firsts.count == 1 && codes[0].isEmpty)      // nothing has a year: dividers would say nothing
        } else {
            c.sections = [ListSection(id: 0, title: "", tail: "", rows: rows(0, c.items.count))]
        }
        // The strip at the side: every run of the same letter, year or minute, in lists longer than a screen and a half.
        let rowCount = c.sections.reduce(0) { $0 + $1.rows.count }
        let rowHeight = [50, node.children.first?.kind == .track ? 64 : 116, 185, 305][setting.mode.rawValue]
        if kind != 0, rowCount * rowHeight + (c.dividers ? c.sections.count * 58 : 0) > 860 {
            var runs: [(code: String, first: Int)] = []
            for (i, x) in c.items.enumerated() { let k = code(x, kind); if k != runs.last?.code { runs.append((k, i)) } }
            if runs.count > 1 {
                c.marks = runs.enumerated().map { i, r in
                    let n = (i + 1 < runs.count ? runs[i + 1].first : c.items.count) - r.first, x = c.items[r.first]
                    let word = word(x)
                    return ListMark(label: r.code.isEmpty ? "?" : r.code, title: r.code.isEmpty ? (kind == 7 ? "No date" : "No year") : (kind == 6 ? "\(r.code) min" : r.code), tail: plural(n, word), first: r.first)
                }
            }
        }
        return c
    }

    private static func word(_ x: Node) -> String {
        switch x.kind { case .album: "album"; case .track: "song"; case .artist: "artist"; case .playlist: "playlist"; default: "folder" }
    }

    /// What an item is filed under.
    private static func code(_ x: Node, _ kind: Int) -> String {
        switch kind {
        case 2: sectionLetter(x.track?.artist ?? x.subtitle)
        case 3: sectionLetter(x.track?.album ?? "")
        case 4: x.year > 0 ? String(x.year) : ""
        case 5: sectionLetter(x.track?.fileName ?? x.title)
        case 6: String(Int(x.track?.duration ?? 0) / 60)
        default: sectionLetter(x.title)
        }
    }

    @MainActor private static func sorted(_ src: [Node], by: Int, reverse: Bool) -> [Node] {
        if by == 0 && !reverse { return src }
        @MainActor func ordered(_ x: [Node]) -> [Node] {
            if by == 0 { return x }
            func number(_ n: Node) -> Int { n.track.map { $0.discNo * 10_000 + $0.trackNo } ?? 0 }
            let title = places(x.map(\.title)), none = [Int](repeating: 0, count: x.count)
            let first: [Int], second: [Int], third: [Int]
            switch by {
            case 2: (first, second, third) = (places(x.map { $0.track?.artist ?? $0.subtitle }), none, none)
            case 3: (first, second, third) = (places(x.map { $0.track?.album ?? "" }), places(x.map { $0.track?.groupArtist ?? "" }), x.map(number))         // an album's songs as the album has them
            case 4: (first, second, third) = (x.map { reverse ? -$0.year : $0.year }, none, none)                      // newest first still reads A-Z within a year
            case 5: (first, second, third) = (x.map(number), none, none)
            case 7:                                              // newest first; what came in on one day stands together by album, the last album first
                let day = x.map { Int(($0.added + Double(TimeZone.current.secondsFromGMT())) / 86400) }
                let album = x.map { $0.track.map { $0.groupArtist + "\u{1f}" + $0.albumName } ?? $0.key }
                var last: [String: Double] = [:]
                for i in x.indices { last["\(day[i])" + album[i], default: 0] = max(last["\(day[i])" + album[i], default: 0], x[i].added) }
                (first, second, third) = (x.indices.map { i in let t = Int(last["\(day[i])" + album[i]]!); return reverse ? t : -t }, places(album), x.map(number))
            case 8: (first, second, third) = (x.map { (reverse ? 1 : -1) * History.shared.plays($0) }, none, none)          // and by name among those heard as often
            case 6: (first, second, third) = (x.map { Int(($0.track?.duration ?? 0) * 1000) }, none, none)
            default: (first, second, third) = (none, none, none)
            }
            return x.indices.sorted { (first[$0], second[$0], third[$0], title[$0], $0) < (first[$1], second[$1], third[$1], title[$1], $1) }.map { x[$0] }
        }
        var groups = ordered(src.filter { $0.kind != .track }), tracks = ordered(src.filter { $0.kind == .track })      // folders stay above songs whatever the order
        if reverse && by != 4 && by != 7 && by != 8 { groups.reverse(); tracks.reverse() }
        return groups + tracks
    }

    /// When something was added, in one word: the month, for the last twelve of them, and before that the year.
    private struct Periods {
        private static let months = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]
        private let calendar = Calendar(identifier: .gregorian), now: Int
        init() { let c = calendar.dateComponents([.year, .month], from: .now); now = c.year! * 12 + c.month! - 1 }
        func name(_ t: Double) -> String {
            guard t > 0 else { return "" }
            let c = calendar.dateComponents([.year, .month], from: Date(timeIntervalSince1970: t)), m = c.year! * 12 + c.month! - 1
            return now - m < 12 ? Self.months[c.month! - 1] : String(c.year!)
        }
    }

    /// The place of each of these names among all of them. Comparing names is slow, so it is done once for every different one, and not at every step of a sort.
    /// What was worked out last is remembered: how often a song was heard changes with every song, and the names do not.
    @MainActor private static func places(_ names: [String]) -> [Int] {
        guard names.count > 400 else { return worked(names) }
        var h = Hasher(); h.combine(names); let k = h.finalize()
        if let i = known.firstIndex(where: { $0.key == k && $0.places.count == names.count }) { let x = known.remove(at: i); known.append(x); return x.places }
        let p = worked(names)
        known.append((k, p)); if known.count > 6 { known.removeFirst() }
        return p
    }
    @MainActor private static var known: [(key: Int, places: [Int])] = []
    private static func worked(_ names: [String]) -> [Int] {
        var index: [String: Int] = [:], different: [String] = []
        let which = names.map { n in
            if let k = index[n] { return k }
            index[n] = different.count; different.append(n)
            return different.count - 1
        }
        var place = [Int](repeating: 0, count: different.count), p = 0, last: String?
        for i in different.indices.sorted(by: { natLess(different[$0], different[$1]) }) {
            if let last, natCompare(last, different[i]) != 0 { p += 1 }
            last = different[i]; place[i] = p
        }
        return which.map { place[$0] }
    }

    /// Which section a name belongs to: its first letter (case and accents ignored), "#" for digits and signs.
    static func sectionLetter(_ s: String) -> String {
        guard let ch = s.first else { return "#" }
        if PosterType.broad(ch), let bare = ch.unicodeScalars.first {
            let plain = String(Character(bare)).folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
            guard let v = plain.unicodeScalars.first?.value, (0x3041...0x30FA).contains(v) else { return plain }
            let kana = (plain.applyingTransform(.hiraganaToKatakana, reverse: false) ?? plain).decomposedStringWithCanonicalMapping          // か, が and カ are one letter to the order the list is in
            return kana.unicodeScalars.first.map { String(Character($0)) } ?? plain
        }
        let plain = ch.isASCII ? String(ch) : String(ch).applyingTransform(StringTransform("Latin-ASCII"), reverse: false) ?? String(ch)          // Æ is with A and Ø with O, as in the list
        let folded = plain.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).uppercased()
        guard let f = folded.first, f.isLetter else { return "#" }
        return String(f)
    }
}
