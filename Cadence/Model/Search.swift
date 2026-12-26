// Search — finds artists, albums, playlists, folders and songs by any words of their names, in any order.
//
// Capitals, accents and signs do not count. A name in Tamil, Japanese or another writing is also found by how it sounds,
// typed in Latin letters: "mazhai" finds மழை, "yoru" finds 夜. For that the spelling is taken loosely, as everybody
// spells it differently: kadal, kadhal and kaadal are one.
//
// The library is read once into plain bytes, off the main thread, and looked through there with every letter typed.

import Foundation
import Observation

struct SearchIndex: Sendable {
    struct Entry: Sendable {
        let node: Node
        let title: [UInt8]                  // " blue hour": every word has a space before it
        let more: [UInt8]                   // whose it is and what it is on
        let sound: [UInt8]                  // loosely, for names in another writing
    }
    var groups: [Entry] = [], songs: [Entry] = []

    static func build(_ root: Node) -> SearchIndex {
        var out = SearchIndex()
        func entry(_ n: Node, _ more: String) -> Entry {
            let latin = latin(n.title), about = Self.latin(more)
            return Entry(node: n, title: words(n.title + " " + latin), more: words(more + " " + about), sound: latin.isEmpty ? [] : words(loose(fold(latin))))
        }
        func folders(_ n: Node) { for f in n.children where f.kind == .folder { out.groups.append(entry(f, "")); folders(f) } }
        for c in root.children {
            switch c.key {
            case "artists", "playlists": out.groups += c.children.map { entry($0, "") }
            case "albums": out.groups += c.children.map { entry($0, $0.subtitle) }
            case "folders": folders(c)
            case "songs": out.songs = c.children.map { n in entry(n, n.track.map { "\($0.artistName) \($0.albumArtist) \($0.albumName)" } ?? "") }
            default: break
            }
        }
        return out
    }

    // ---------- Names as bytes ----------

    static func fold(_ s: String) -> String {
        var t = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        if t.unicodeScalars.contains(where: { (0x3041...0x309F).contains($0.value) }) { t = t.applyingTransform(.hiraganaToKatakana, reverse: false) ?? t }
        var out = String.UnicodeScalarView()
        for u in t.unicodeScalars where u != "'" && u != "’" && u != "ʼ" { out.append(CharacterSet.alphanumerics.contains(u) || u.value == 0x30FC ? u : " ") }
        return String(out)
    }
    private static func words(_ s: String) -> [UInt8] { (" " + fold(s).split(separator: " ").joined(separator: " ")).utf8.map { $0 } }

    /// A name in another writing in Latin letters; empty for one that is in them already.
    static func latin(_ s: String) -> String {
        guard s.contains(where: PosterType.broad) else { return "" }
        var out = s.applyingTransform(.toLatin, reverse: false) ?? ""
        if s.unicodeScalars.contains(where: { (0x3041...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) }) {          // read as Japanese
            let all = s as NSString, k = CFStringTokenizerCreate(nil, s as CFString, CFRange(location: 0, length: all.length), kCFStringTokenizerUnitWord, Locale(identifier: "ja") as CFLocale)
            var read = ""
            while CFStringTokenizerAdvanceToNextToken(k) != [] {
                if let r = CFStringTokenizerCopyCurrentTokenAttribute(k, kCFStringTokenizerAttributeLatinTranscription) as? String { read += " " + r }
            }
            out += read + " " + read.replacingOccurrences(of: " ", with: "")
        }
        return out
    }
    /// The same letters for the same sound.
    static func loose(_ s: String) -> String {
        var t = s
        for (a, b) in [("zh", "l"), ("sh", "s"), ("ch", "c"), ("th", "t"), ("dh", "t"), ("kh", "k"), ("gh", "k"), ("bh", "p"), ("ph", "p"), ("ee", "i"), ("oo", "u"), ("ou", "o"), ("w", "v"), ("d", "t"), ("g", "k"), ("b", "p"), ("s", "c"), ("y", "i"), ("j", "c")] { t = t.replacingOccurrences(of: a, with: b) }
        var out = "", last: Character?
        for c in t { if c != last || c == " " { out.append(c) }; last = c }
        return out
    }

    // ---------- Looking ----------

    struct Found: Sendable { var groups: [Node] = [], songs: [Node] = [] }

    func look(for query: String) -> Found {
        let plain = Self.fold(query).split(separator: " ").map(String.init)
        guard !plain.isEmpty else { return Found() }
        struct Word { let start: [UInt8], inside: [UInt8], sound: [UInt8]? }
        let latin = !query.contains(where: PosterType.broad)
        let asked = plain.map { w in Word(start: Array((" " + w).utf8), inside: Array(w.utf8), sound: latin && w.count > 2 ? Array((" " + Self.loose(w)).utf8) : nil) }
        let whole = Array((" " + plain.joined(separator: " ")).utf8)
        func has(_ hay: [UInt8], _ needle: [UInt8]) -> Bool {
            hay.count >= needle.count && hay.withUnsafeBytes { h in needle.withUnsafeBytes { n in memmem(h.baseAddress!, h.count, n.baseAddress!, n.count) != nil } }
        }
        /// How far off it is; nil: it is not what was asked for.
        func score(_ e: Entry) -> Int? {
            var sum = 0
            for w in asked {
                if has(e.title, w.start) { continue }
                if w.inside.count > 1, has(e.title, w.inside) { sum += 4 }
                else if has(e.more, w.start) { sum += 3 }
                else if let s = w.sound, !e.sound.isEmpty, has(e.sound, s) { sum += 2 }
                else { return nil }
            }
            if e.title == whole { sum -= 6 } else if e.title.starts(with: whole) { sum -= 2 }
            return sum
        }
        func best(_ all: [Entry], _ most: Int) -> [Node] {
            all.enumerated().compactMap { i, e in score(e).map { ($0, i) } }.sorted { $0 < $1 }.prefix(most).map { all[$0.1].node }
        }
        return Found(groups: best(groups, 40), songs: best(songs, 300))
    }
}

@MainActor @Observable
final class Search {
    static let shared = Search()
    var query = "" { didSet { if query != oldValue { look() } } }
    private(set) var found = SearchIndex.Found()
    private(set) var answered = ""                           // the query that belongs to
    @ObservationIgnored private var index: (version: [Int], task: Task<SearchIndex, Never>)?
    @ObservationIgnored private var asked = 0

    /// The library as it is now, made ready. Called when the page opens, so that the first letter finds it done.
    @discardableResult func ready() -> Task<SearchIndex, Never> {
        let version = Library.shared.version
        if let index, index.version == version { return index.task }
        let root = Library.shared.root
        let songs = root.children                            // the list as it is on this thread: playlists are exchanged in it
        let task = Task.detached(priority: .userInitiated) {
            let copy = Node(.root, "", key: "")
            copy.children = songs
            return SearchIndex.build(copy)
        }
        index = (version, task)
        return task
    }
    func look() {
        asked += 1
        let turn = asked, q = query, index = ready()
        Task {
            let f = await Task.detached(priority: .userInitiated) { await index.value.look(for: q) }.value
            guard asked == turn else { return }              // another letter has been typed since
            found = f; answered = q
        }
    }
}
