// Lyrics — the words of a song, out of what is on the phone: a file beside it (.lrc, or .txt), its own tags, or what the Music app knows.
// Where they say when each line is sung (LRC), the page goes along with the song. Nothing is looked up anywhere else.

import AVFoundation
import MediaPlayer
import Observation

struct Lyric: Sendable, Equatable {
    struct Line: Sendable, Equatable { var at: Double, text: String }          // seconds; for words without times 0
    var lines: [Line]
    var timed: Bool

    /// The line that is sung at `t`; nil before the first, or where nobody says when.
    func line(at t: Double) -> Int? { timed ? lines.lastIndex { $0.at <= t } : nil }

    /// "[01:23.45]words", several times before one line if it comes back, "[offset:-200]", and perhaps a time before every word, which is left out.
    init?(_ raw: String) {
        let rows = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: CharacterSet(charactersIn: "\n\r\u{2028}\u{2029}")).map { $0.trimmingCharacters(in: .whitespaces.union(.controlCharacters)) }
        var sung: [Line] = [], plain: [String] = [], offset = 0.0
        for row in rows {
            var rest = Substring(row), times: [Double] = []
            while let m = rest.prefixMatch(of: /\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]\s*/) {
                times.append((Double(m.1) ?? 0) * 60 + (Double(m.2) ?? 0) + (m.3.map { (Double($0) ?? 0) / pow(10, Double($0.count)) } ?? 0))
                rest = rest[m.range.upperBound...]
            }
            if times.isEmpty, let m = row.wholeMatch(of: /\[([A-Za-z#]+):(.*)\]/) {          // who wrote it, how long it is
                if m.1.lowercased() == "offset" { offset = (Double(m.2.trimmingCharacters(in: .whitespaces)) ?? 0) / 1000 }
                continue
            }
            let words = String(rest).replacing(/<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>\s*/, with: "").trimmingCharacters(in: .whitespaces)
            for t in times { sung.append(Line(at: t, text: words)) }
            if times.isEmpty { plain.append(words) }
        }
        if sung.count > 1 {
            // Two lines at one time are the same words in two scripts, or a translation: one under the other.
            var out: [Line] = []
            for l in sung.enumerated().sorted(by: { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }).map(\.element) {
                let at = max(0, l.at - offset)
                if let last = out.last, last.at == at { out[out.count - 1].text = [last.text, l.text].filter { !$0.isEmpty }.joined(separator: "\n") }
                else if !l.text.isEmpty || out.last?.text.isEmpty == false { out.append(Line(at: at, text: l.text)) }
            }
            guard out.contains(where: { !$0.text.isEmpty }) else { return nil }
            (lines, timed) = (out, true)
            return
        }
        // Without times: verses, with one empty line between them.
        var out: [Line] = []
        for w in plain + sung.map(\.text) where !w.isEmpty || out.last?.text.isEmpty == false { out.append(Line(at: 0, text: w)) }
        if out.last?.text.isEmpty == true { out.removeLast() }
        guard !out.isEmpty else { return nil }
        (lines, timed) = (out, false)
    }
    init?(lines: [Line]) {
        guard lines.contains(where: { !$0.text.isEmpty }) else { return nil }
        self.lines = lines.sorted { $0.at < $1.at }; timed = true
    }
}

@MainActor @Observable
final class Lyrics {
    static let shared = Lyrics()
    var on = UserDefaults.standard.object(forKey: "lyrics") as? Bool ?? true {
        didSet { if !Trial.on { UserDefaults.standard.set(on, forKey: "lyrics") }; if !on { open = false; now = nil; song = nil } }
    }
    private(set) var now: Lyric?                             // of the song that plays; nil: it has none
    private(set) var song: Track?                            // whose they are
    var open = false {                                       // they lie over the poster
        didSet {
            guard open != oldValue else { return }
            covers = false; rest?.cancel()
            if open { rest = Task { try? await Task.sleep(for: .milliseconds(400)); if !Task.isCancelled, open { covers = true } } }
        }
    }
    @ObservationIgnored private var rest: Task<Void, Never>?
    private(set) var covers = false                          // and have come to rest: nothing under them has to be drawn

    /// The words of this song, read when the player shows it.
    func look(_ t: Track?) async {
        guard on, let t else { now = nil; song = nil; open = false; return }
        guard song != t else { return }
        let found = await Task.detached(priority: .utility) { await Words.of(t) }.value
        guard !Task.isCancelled, on, Player.shared.current == t else { return }
        song = t
        if now != found { now = found }
        if found == nil, open { open = false }
    }
}

/// Where the words are found. Those that say when they are sung come first.
enum Words {
    static func of(_ t: Track) async -> Lyric? {
        if let (a, s) = t.served { return await StreamWords.of(a, s).flatMap(Lyric.init) }
        guard let url = t.url else { return nil }
        var all: [Lyric] = []
        if t.isFile {
            let bare = url.deletingPathExtension()
            for ext in ["lrc", "LRC"] { if let l = text(bare.appendingPathExtension(ext)).flatMap(Lyric.init) { if l.timed { return l }; all.append(l) } }
            if url.pathExtension.lowercased() == "flac" { for s in flac(url) { if let l = Lyric(s) { if l.timed { return l }; all.append(l) } } }
            let asset = AVURLAsset.song(url)
            for item in (try? await asset.load(.metadata)) ?? [] {
                if item.identifier == .id3MetadataSynchronizedLyric, let d = (try? await item.load(.dataValue)) ?? nil, let l = sylt(d) { return l }
                guard item.identifier == .iTunesMetadataLyrics || item.identifier == .id3MetadataUnsynchronizedLyric || ["lyrics", "unsyncedlyrics", "syncedlyrics", "ult"].contains(((item.key as? String) ?? "").lowercased()),
                      let s = (try? await item.load(.stringValue)) ?? nil, let l = Lyric(Scanner.readable(s)) else { continue }
                if l.timed { return l }
                all.append(l)
            }
            if all.isEmpty, let l = text(bare.appendingPathExtension("txt")).flatMap(Lyric.init) { all.append(l) }
        } else if MPMediaLibrary.authorizationStatus() == .authorized {
            let q = MPMediaQuery(filterPredicates: [MPMediaPropertyPredicate(value: t.mediaID, forProperty: MPMediaItemPropertyPersistentID)])
            if let l = q.items?.first?.lyrics.flatMap(Lyric.init) { return l }
        }
        return all.max { $0.lines.count < $1.lines.count }
    }

    private static func text(_ url: URL) -> String? {
        guard let d = try? Data(contentsOf: url), !d.isEmpty, d.count < 1_000_000 else { return nil }
        if d.starts(with: [0xff, 0xfe]) || d.starts(with: [0xfe, 0xff]) { return String(data: d, encoding: .utf16) }
        let s = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1).map(Scanner.readable)
        return s.map { $0.hasPrefix("\u{feff}") ? String($0.dropFirst()) : $0 }
    }

    /// ID3's own way to say when a line is sung: its words, a nought, and four bytes of milliseconds, over and over.
    static func sylt(_ d: Data) -> Lyric? {
        let b = [UInt8](d)
        guard b.count > 7, b[0] < 4, b[4] == 2 else { return nil }                 // counted in frames of the file: nobody does
        let wide = b[0] == 1 || b[0] == 2, enc: String.Encoding = b[0] == 0 ? .isoLatin1 : b[0] == 1 ? .utf16 : b[0] == 2 ? .utf16BigEndian : .utf8
        var at = 6
        func words() -> String? {
            let from = at
            while at + (wide ? 1 : 0) < b.count { if b[at] == 0, !wide || b[at + 1] == 0 { break }; at += wide ? 2 : 1 }
            guard at < b.count else { return nil }
            defer { at += wide ? 2 : 1 }
            return String(data: Data(b[from..<at]), encoding: enc)
        }
        guard words() != nil else { return nil }                                   // what it is called
        var out: [Lyric.Line] = []
        while at < b.count, let w = words(), at + 4 <= b.count {
            let ms = b[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }; at += 4
            out.append(Lyric.Line(at: Double(ms) / 1000, text: w))
        }
        // Some write a syllable at a time, and say with a line break where a line begins or ends.
        func breaks(_ c: Character?) -> Bool { c?.isNewline == true }
        if out.dropFirst().contains(where: { breaks($0.text.first) || breaks($0.text.last) }) {
            var lines: [Lyric.Line] = [], new = true
            for l in out {
                let bare = l.text.trimmingCharacters(in: .newlines)
                if new || breaks(l.text.first) { lines.append(Lyric.Line(at: l.at, text: bare)) } else { lines[lines.count - 1].text += bare }
                new = breaks(l.text.last)
            }
            out = lines
        }
        return Lyric(lines: out.map { Lyric.Line(at: $0.at, text: $0.text.trimmingCharacters(in: .whitespaces)) })
    }

    /// FLAC's notes ("LYRICS=…"), of which AVFoundation leaves some out.
    private static func flac(_ url: URL) -> [String] {
        guard let f = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? f.close() }
        guard (try? f.read(upToCount: 4)) == Data("fLaC".utf8) else { return [] }
        while let head = try? f.read(upToCount: 4), head.count == 4 {
            let size = Int(head[1]) << 16 | Int(head[2]) << 8 | Int(head[3])
            if head[0] & 0x7f == 4 {
                guard let d = try? f.read(upToCount: size), d.count == size else { return [] }
                let b = [UInt8](d)
                var at = 0, out: [(rank: Int, text: String)] = []
                func number() -> Int { guard at + 4 <= b.count else { at = b.count; return 0 }; defer { at += 4 }; return Int(b[at]) | Int(b[at + 1]) << 8 | Int(b[at + 2]) << 16 | Int(b[at + 3]) << 24 }
                at += number()
                for _ in 0..<min(10_000, number()) {
                    let n = number()
                    guard n >= 0, at + n <= b.count else { break }
                    let s = String(decoding: b[at..<at + n], as: UTF8.self); at += n
                    guard let eq = s.firstIndex(of: "=") else { continue }
                    if let r = ["SYNCEDLYRICS", "LYRICS", "UNSYNCEDLYRICS", "UNSYNCED LYRICS"].firstIndex(of: s[..<eq].uppercased()) { out.append((r, String(s[s.index(after: eq)...]))) }
                }
                return out.sorted { $0.rank < $1.rank }.map(\.text)
            }
            if head[0] & 0x80 != 0 { return [] }
            guard let p = try? f.offset(), (try? f.seek(toOffset: p + UInt64(size))) != nil else { return [] }
        }
        return []
    }
}
