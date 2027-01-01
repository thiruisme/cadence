// PosterType — names set the way a poster sets them: broken into lines, every line as wide as the
// box, every letter as tall as its line. The lines share the height between them and the cuts
// between lines may slope, so the words always fill their box edge to edge like cut paper.
//
// The player cuts the lines anew on the beat (Stage/); lists use the same setting standing still.

import CoreText
import SwiftUI
import UIKit

struct PosterLine: @unchecked Sendable {
    /// One letter: its outline in a unit box (0...1 across the letter, 0...1 down the line) and where it stands in the line (0...1).
    struct Letter { var path: CGPath; var x0: CGFloat, x1: CGFloat }
    var letters: [Letter]
}

func mixHash(_ a: Int, _ b: Int = 0) -> Int {
    var x = UInt64(bitPattern: Int64(a)) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(bitPattern: Int64(b)) &* 0xC2B2_AE3D_27D4_EB4F
    x ^= x >> 29; x = x &* 0xBF58_476D_1CE4_E5B9; x ^= x >> 32
    return Int(x & 0x7FFF_FFFF)
}
func nameHash(_ s: String) -> Int {
    var h: UInt32 = 2166136261
    for b in s.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
    return Int(h & 0x7FFF_FFFF)
}

enum PosterType {
    /// What a poster would print: long notes in brackets ("From …", "Background Score", "Original Motion
    /// Picture Soundtrack") are left off, short ones that tell songs apart ("Reprise") stay, and it is all capitals.
    static func words(_ title: String) -> String {
        let s = plain(title)
        // A little picture has no outline to set. A name that is nothing else is printed as what it shows: FIRE.
        let pictures = s.unicodeScalars.filter { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0x2000) }
        if !pictures.isEmpty, !s.contains(where: { $0.isLetter || $0.isNumber }) { return pictures.compactMap(\.properties.name).joined(separator: " ").uppercased() }
        return s.uppercased()
    }

    /// The same, as it is written.
    static func plain(_ title: String) -> String {
        var s = title.replacingOccurrences(of: #"(?<=\S)\s*[\(\[]([^\(\)\[\]]{13,}|\s*(from|feat\.?|ft\.?)\s[^\(\)\[\]]*)[\)\]]"#, with: "", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "_", with: " ")
        s = s.replacingOccurrences(of: #"\s+-?\s*original\s+(motion picture|background score|soundtrack|score).*$"#, with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? title : s
    }

    // ---------- Lines ----------

    /// Letters that are not of the narrow Latin kind (nor Greek or Cyrillic, which the same fonts have).
    static func broad(_ c: Character) -> Bool { (c.unicodeScalars.first?.value ?? 0) >= 0x590 && c.isLetter }
    private static func unspaced(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x3005...0x30FF).contains(v) || (0x3400...0x9FFF).contains(v) || (0xF900...0xFAFF).contains(v) || (0xFF66...0xFF9F).contains(v) || (0x0E00...0x0E7F).contains(v)
    }

    // ---------- Faces ----------

    /// The face for writing that has a poster face of its own here: Tamil (Oi; small, where Oi's hairline gaps would close up, Coiny)
    /// and Japanese (Mochiy Pop). Nil: the system's heaviest, in its widths.
    static func face(_ s: String, _ size: CGFloat) -> UIFont? {
        for u in s.unicodeScalars {
            if (0x0B80...0x0BFF).contains(u.value) { return UIFont(name: size < 40 ? "Coiny-Regular" : "Oi-Regular", size: size) }
            if (0x3005...0x30FF).contains(u.value) || (0x3400...0x9FFF).contains(u.value) { return UIFont(name: "MochiyPopPOne-Regular", size: size) }
        }
        return nil
    }
    /// The face an artist's name is set in: Futura, or for writing Futura does not have, that writing's own.
    static func byline(_ s: String, _ size: CGFloat) -> UIFont {
        face(s, size) ?? (s.contains(where: broad) ? nil : UIFont(name: "Futura-Bold", size: size)) ?? .systemFont(ofSize: size, weight: .black)
    }

    /// Where a line may be broken: at spaces, and in writing that has none (Japanese, Chinese, Thai) between its words.

    struct Piece { var text: String; var spaced: Bool }
    static func pieces(_ s: String) -> [Piece] {
        var out: [Piece] = []
        for w in s.split(whereSeparator: \.isWhitespace).map(String.init) {
            var parts: [String] = []
            if w.count > 2, w.contains(where: unspaced) {
                let all = w as NSString
                let k = CFStringTokenizerCreate(nil, w as CFString, CFRange(location: 0, length: all.length), kCFStringTokenizerUnitWordBoundary, Locale(identifier: "ja") as CFLocale)
                while CFStringTokenizerAdvanceToNextToken(k) != [] {
                    let r = CFStringTokenizerGetCurrentTokenRange(k), t = all.substring(with: NSRange(location: r.location, length: r.length))
                    // What cannot begin a line stays with what is before it, and what opens a bracket with what comes after.
                    if let f = t.first, let l = parts.last, !f.isLetter && !f.isNumber && !"「『（【〈《".contains(f) || "ーぁぃぅぇぉっゃゅょァィゥェォッャュョ々".contains(f) || "「『（【〈《".contains(l.last!)
                        || (t.count == 1 && (0x3041...0x309F).contains(f.unicodeScalars.first!.value)) { parts[parts.count - 1] += t } else { parts.append(t) }
                }
            }
            if parts.joined() != w { parts = [w] }
            for (i, p) in parts.enumerated() { out.append(Piece(text: p, spaced: i == 0)) }
        }
        return out
    }
    static func join(_ p: some Collection<Piece>) -> String { p.enumerated().map { ($0.offset > 0 && $0.element.spaced ? " " : "") + $0.element.text }.joined() }

    /// The pieces in at most `n` lines, the longest line as short as it can be. A broad letter counts for two.
    private static func broken(_ all: [Piece], _ n: Int) -> [String] {
        func long(_ s: String) -> Int { s.reduce(0) { $0 + (broad($1) ? 2 : 1) } }
        func fits(_ limit: Int) -> [String]? {
            var lines: [String] = [], line = ""
            for w in all {
                let more = line + (w.spaced ? " " : "") + w.text
                if line.isEmpty { line = w.text } else if long(more) <= limit { line = more } else { lines.append(line); line = w.text }
                if long(line) > limit { return nil }
            }
            lines.append(line)
            return lines.count <= n ? lines : nil
        }
        var limit = all.map { long($0.text) }.max() ?? 1
        while true { if let l = fits(limit) { return l }; limit += 1 }
    }

    /// `title` as lines that fill `box`. A single line with room to spare is printed several times over (`repeats`).
    static func lines(_ title: String, box: CGSize, most: Int = 4, repeats: Bool = false) -> [PosterLine] {
        let w = pieces(words(title))
        guard !w.isEmpty, box.width > 8, box.height > 8 else { return [] }
        // How high a line would be if it were as wide as the box and its letters as they are drawn: known for the narrow letters, measured for others.
        func natural(_ s: String) -> CGFloat {
            guard s.contains(where: broad) else { return box.width / (CGFloat(max(2, s.count)) * 0.55) }
            let m = set(s, face(s, 100) ?? .systemFont(ofSize: 100, weight: .black))
            return box.width / max(m.width, 60) * (m.high - m.low)
        }
        var best: (score: CGFloat, lines: [String]) = (.infinity, [])
        for n in 1...min(most, w.count) {
            let l = broken(w, n)
            let score = abs(Foundation.log(l.reduce(0) { $0 + natural($1) } / box.height))
            if score < best.score { best = (score, l) }
        }
        var texts = best.lines
        if repeats, texts.count == 1 { texts = Array(repeating: texts[0], count: max(1, min(4, Int((box.height / (natural(texts[0]) * 1.1)).rounded())))) }
        let share = box.height / CGFloat(texts.count)
        var made: [String: PosterLine] = [:]
        return texts.map { t in
            if let hit = made[t] { return hit }
            let widths: [UIFont.Width] = [.compressed, .condensed, .standard, .expanded]
            let all = face(t, 100).map { [set(t, $0)] } ?? widths.map { set(t, UIFont.systemFont(ofSize: 100, weight: .black, width: $0)) }
            func off(_ s: Setting) -> CGFloat { abs(Foundation.log(box.width / s.width * (s.high - s.low) / share)) }
            let line = unit(all.min { off($0) < off($1) }!)
            made[t] = line
            return line
        }
    }

    // ---------- Letters ----------

    private struct Cluster { var path: CGPath; var box: CGRect; var pen: CGFloat }
    private struct Setting { var clusters: [Cluster]; var left: CGFloat, width: CGFloat, low: CGFloat, high: CGFloat }

    private static func outlines(_ run: CTRun, _ each: (Int, CGPath) -> Void) {
        let n = CTRunGetGlyphCount(run)
        guard n > 0, let f = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] else { return }
        var glyphs = [CGGlyph](repeating: 0, count: n), at = [CGPoint](repeating: .zero, count: n), index = [CFIndex](repeating: 0, count: n)
        CTRunGetGlyphs(run, CFRange(), &glyphs); CTRunGetPositions(run, CFRange(), &at); CTRunGetStringIndices(run, CFRange(), &index)
        for i in 0..<n {
            var m = CGAffineTransform(translationX: at[i].x, y: at[i].y)
            if let p = CTFontCreatePathForGlyph(f as! CTFont, glyphs[i], &m) { each(index[i], p) }
        }
    }

    /// The letters of `s`, each with its outline.
    private static func set(_ s: String, _ font: UIFont) -> Setting {
        var out: [Cluster] = [], pen: CGFloat = 0
        if s.contains(where: broad) {
            // Writing whose letters lean on each other (Tamil, Hindi, Arabic …) is set as a whole line and then taken apart: what the
            // reader sees as one letter, its vowel signs before, over and under it, stays one; and letters that melt into one do too.
            var starts: [Int] = [], n = 0
            for c in s { starts.append(n); n += String(c).utf16.count }
            var paths: [Int: CGMutablePath] = [:]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: font]))
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                outlines(run) { index, p in
                    let k = (starts.lastIndex { $0 <= index }) ?? 0
                    if paths[k] == nil { paths[k] = CGMutablePath() }
                    paths[k]!.addPath(p)
                }
            }
            out = paths.values.filter { !$0.isEmpty }.map { Cluster(path: $0, box: $0.boundingBoxOfPath, pen: 0) }.sorted { $0.box.minX < $1.box.minX }
        } else {
            for ch in s {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(ch), attributes: [.font: font]))
                let advance = CTLineGetTypographicBounds(line, nil, nil, nil) - 1.5
                defer { pen += ch.isWhitespace ? advance * 0.8 : advance }
                if ch.isWhitespace { continue }
                var path = CGMutablePath()
                for run in CTLineGetGlyphRuns(line) as! [CTRun] { outlines(run) { path.addPath($1) } }
                guard !path.isEmpty else { continue }
                // Brackets are drawn to reach under the line. On a poster they stand on it, as tall as the capitals.
                if "()[]{}".contains(ch) {
                    let b = path.boundingBoxOfPath, k = font.capHeight / b.height
                    var m = CGAffineTransform(a: 1, b: 0, c: 0, d: k, tx: 0, ty: -b.minY * k)
                    if let p = path.mutableCopy(using: &m) { path = p }
                }
                out.append(Cluster(path: path, box: path.boundingBoxOfPath, pen: pen))
            }
        }
        guard let first = out.first, let last = out.last else { return Setting(clusters: [], left: 0, width: 1, low: 0, high: 1) }
        // The line reaches from capital foot to capital top. What hangs lower or stands higher (a comma, an accent, another script) makes room for itself.
        let other = s.contains(where: broad), over: CGFloat = other ? 0 : 3         // round Latin letters may run over by a hair
        let low = min(0, out.map(\.box.minY).min()! + over), high = max(other ? 0 : font.capHeight, out.map(\.box.maxY).max()! - over)
        let left = first.pen + first.box.minX, right = max(last.pen + last.box.maxX, out.map { $0.pen + $0.box.maxX }.max()!)
        return Setting(clusters: out, left: left, width: max(1, right - left), low: low, high: high)
    }

    private static func unit(_ s: Setting) -> PosterLine {
        PosterLine(letters: s.clusters.compactMap { c in
            let w = max(0.5, c.box.width)
            var m = CGAffineTransform(a: 1 / w, b: 0, c: 0, d: -1 / (s.high - s.low), tx: -c.box.minX / w, ty: s.high / (s.high - s.low))
            guard let p = c.path.copy(using: &m) else { return nil }
            let x = (c.pen + c.box.minX - s.left) / s.width
            return PosterLine.Letter(path: p, x0: x, x1: x + w / s.width)
        })
    }

    // ---------- Cutting the height between the lines ----------

    /// Where the cuts between `n` lines run at the left and at the right edge, 0...1 down the box (n + 1 values each).
    /// One line is given the most room, a different one at either edge, so the cuts slope.
    static func cuts(_ n: Int, turn: Int, seed: Int, lean: Float) -> (left: [Float], right: [Float]) {
        if n <= 1 {
            let up = mixHash(seed, turn) % 2 == 0
            return ([up ? lean * 0.45 : 0, 1], [up ? 0 : lean * 0.45, 1])
        }
        let first = (mixHash(seed) + turn) % n, step = mixHash(seed, turn / n) % 2 == 0 ? 1 : n - 1
        func edge(_ big: Int) -> [Float] {
            var shares = (0..<n).map { i in 1 + lean * (i == big ? 1.5 : -0.42 + 0.25 * Float(mixHash(seed + i, turn) % 100) / 100) }
            let sum = shares.reduce(0, +)
            for i in 0..<n { shares[i] /= sum }
            var out: [Float] = [0]
            for s in shares { out.append(out.last! + s) }
            out[n] = 1
            return out
        }
        return (edge(first), edge((first + step) % n))
    }
}

/// A name in poster lettering, filling whatever frame it is given.
struct PosterText: Shape {
    let text: String
    var most = 3
    var lean: Float = 0.55
    var gap: CGFloat = 5
    var repeats = false

    private final class Box: NSObject, @unchecked Sendable { let path: Path; init(_ p: Path) { path = p } }
    nonisolated(unsafe) private static let cache: NSCache<NSString, Box> = { let c = NSCache<NSString, Box>(); c.countLimit = 3000; c.totalCostLimit = full; return c }()
    private static let full = 24 << 20
    /// Out of sight hardly any of them are kept.
    static func rest(_ on: Bool) { cache.totalCostLimit = on ? 1 << 20 : full }

    /// The box the tiles of a grid give their names: the same for all of them, so that the names further down can be set before they come into view.
    nonisolated(unsafe) private static var box: [Int: CGSize] = [:]
    private static let lock = NSLock()
    static func warm(_ names: [String], most: Int, gap: CGFloat) {
        guard let size = lock.withLock({ box[most * 100 + Int(gap)] }) else { return }
        for n in names { if Task.isCancelled { return }; _ = PosterText(text: n, most: most, gap: gap).path(in: CGRect(origin: .zero, size: size)) }
    }

    func path(in rect: CGRect) -> Path {
        guard rect.width > 8, rect.height > 8 else { return Path() }
        if gap < 5 { Self.lock.withLock { Self.box[most * 100 + Int(gap)] = rect.size } }
        let key = "\(text)|\(Int(rect.width))x\(Int(rect.height))|\(most)|\(lean)|\(repeats)|\(gap)" as NSString
        if let hit = Self.cache.object(forKey: key) { return hit.path.offsetBy(dx: rect.minX, dy: rect.minY) }
        let lines = PosterType.lines(text, box: rect.size, most: most, repeats: repeats)
        let cut = PosterType.cuts(lines.count, turn: 0, seed: nameHash(text), lean: lean)
        var out = Path(), parts = 0
        for (i, line) in lines.enumerated() {
            func at(_ v: [Float], _ k: Int) -> CGFloat { CGFloat(v[k]) * rect.height }
            let above = i > 0 ? gap / 2 : 0, below = i < lines.count - 1 ? gap / 2 : 0
            let tl = at(cut.left, i) + above, tr = at(cut.right, i) + above, bl = at(cut.left, i + 1) - below, br = at(cut.right, i + 1) - below
            for l in line.letters {
                func place(_ p: CGPoint) -> CGPoint {
                    let u = l.x0 + p.x * (l.x1 - l.x0), top = tl + (tr - tl) * u, bottom = bl + (br - bl) * u
                    return CGPoint(x: u * rect.width, y: top + (bottom - top) * p.y)
                }
                l.path.applyWithBlock { e in
                    let p = e.pointee.points; parts += 1
                    switch e.pointee.type {
                    case .moveToPoint: out.move(to: place(p[0]))
                    case .addLineToPoint: out.addLine(to: place(p[0]))
                    case .addQuadCurveToPoint: out.addQuadCurve(to: place(p[1]), control: place(p[0]))
                    case .addCurveToPoint: out.addCurve(to: place(p[2]), control1: place(p[0]), control2: place(p[1]))
                    case .closeSubpath: out.closeSubpath()
                    @unknown default: break
                    }
                }
            }
        }
        Self.cache.setObject(Box(out), forKey: key, cost: 200 + parts * 56)
        return out.offsetBy(dx: rect.minX, dy: rect.minY)
    }
}
