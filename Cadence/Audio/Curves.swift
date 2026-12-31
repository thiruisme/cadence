// Curves — where the curves of the equaliser come from: the ready ones, the list of headphones, and files. The Mac app has the same file.
//
// Every headphone in the list (AutoEq, by Jaakko Pasanen and those who measured) is there as the ten bands that make it sound balanced.
// Used as they are, they cancel the headphone out. Turned round, they make a balanced one sound like it.

import Foundation

struct SoundCurve: Codable, Sendable, Hashable, Identifiable {
    var name: String, bands: [Band]
    var level = 0.0                      // dB, so that a headphone's curve is not simply louder or softer
    var origin: [Band]?                  // what it was before a hand changed it
    var inEar: Bool?                     // a headphone that is taken out: which of the two balances is left
    var id: String { name }
    var edited: Bool { origin != nil && origin != bands }
    var isFlat: Bool { bands.allSatisfy(\.idle) }
    var title: String { edited ? name == "Flat" ? "Custom" : name + " edited" : name }
    init(name: String, bands: [Band], level: Double = 0) { self.name = name; self.bands = bands; self.level = level }

    // Written to be told apart, with some room kept free for them.
    static let ready: [SoundCurve] = [
        SoundCurve(name: "Flat", bands: []),
        SoundCurve(name: "Bass", bands: [Band(kind: .low, pitch: 110, gain: 9, q: 0.7), Band(pitch: 300, gain: -2.5, q: 0.9)]),
        SoundCurve(name: "Deep", bands: [Band(kind: .low, pitch: 48, gain: 9, q: 0.7), Band(pitch: 150, gain: -2, q: 1)]),
        SoundCurve(name: "Warm", bands: [Band(kind: .low, pitch: 240, gain: 4.5, q: 0.6), Band(pitch: 3200, gain: -3, q: 0.8), Band(kind: .high, pitch: 8000, gain: -4.5, q: 0.7)]),
        SoundCurve(name: "Vocal", bands: [Band(kind: .low, pitch: 160, gain: -5, q: 0.7), Band(pitch: 420, gain: -2, q: 1), Band(pitch: 2400, gain: 5, q: 0.7)]),
        SoundCurve(name: "Bright", bands: [Band(kind: .low, pitch: 200, gain: -2, q: 0.7), Band(pitch: 4200, gain: 3, q: 0.9), Band(kind: .high, pitch: 7500, gain: 6.5, q: 0.7)]),
        SoundCurve(name: "Lively", bands: [Band(kind: .low, pitch: 85, gain: 7, q: 0.7), Band(pitch: 700, gain: -4, q: 0.6), Band(kind: .high, pitch: 7000, gain: 6, q: 0.7)]),
        SoundCurve(name: "Soft", bands: [Band(pitch: 3000, gain: -4, q: 0.7), Band(kind: .high, pitch: 6000, gain: -7, q: 0.7)]),
        SoundCurve(name: "Speaker", bands: [Band(kind: .lowCut, pitch: 90, q: 0.7), Band(pitch: 220, gain: 5, q: 0.8), Band(pitch: 3000, gain: 3.5, q: 0.8), Band(kind: .high, pitch: 9000, gain: 3, q: 0.7)]),
    ]

    /// A ready one or one's own on so many bands: to go from one to the next only moves them.
    func on(_ n: Int) -> SoundCurve { SoundCurve(name: name, bands: SoundCurve.spread(n, like: isFlat ? [] : bands)) }

    /// So many bands, evenly spread over what can be heard, with this curve on them as well as they can hold it.
    static func spread(_ n: Int, like bands: [Band] = []) -> [Band] {
        let first = 31.5, last = 16_000.0, step = pow(last / first, 1 / Double(max(1, n - 1))), q = step.squareRoot() / (step - 1)
        let at = (0..<n).map { first * pow(step, Double($0)) }
        // The outermost go on as shelves: below the first and above the last there is still something to hear.
        let fresh = at.enumerated().map { i, f in i == 0 && n > 2 ? Band(kind: .low, pitch: f * step.squareRoot(), q: 0.7) : i == n - 1 && n > 2 ? Band(kind: .high, pitch: f / step.squareRoot(), q: 0.7) : Band(pitch: f, q: q) }
        return bands.isEmpty ? fresh : CurveFit.bands(fresh) { bands.gain(at: $0) }
    }
}

// ---------- Tunings ----------

/// A sound to put in place of the headphone's own: Cadence's, and the curves that headphones are tuned to and talked about by.
///
/// With the headphone taken out what is left is not a straight line but AutoEq's balance: the Harman over-ear target, or for what goes into
/// the ear one within a decibel of the Harman in-ear target. So these say how another curve differs from that, each worked out from two
/// targets for the same measuring rig, and held still over 12 kHz, where the rigs disagree.
struct Tuning: Sendable, Hashable, Identifiable {
    var name: String, note: String
    private var ear: [Band], over: [Band]
    var id: String { name }
    /// What it does to a headphone that goes into the ear, and to one that goes over it.
    func curve(inEar: Bool = true) -> SoundCurve { let b = inEar ? ear : over; return SoundCurve(name: name, bands: b, level: own ? 0 : -b.louder) }
    /// Cadence's own is as loud as it was made: brought down to the others, most of what it does would be gone.
    private var own: Bool { name.hasPrefix("Cadence ") }
    static func named(_ n: String) -> Tuning? { n == flat.name ? flat : ready.first { $0.name == n } }

    private init(_ n: String, _ t: String, _ b: [Band]) { name = n; note = t; ear = b; over = b }
    /// Bands as `SoundCurve.spread` lays them out, by their gains.
    private init(_ n: String, _ t: String, target e: [Double], over o: [Double]? = nil) {
        func made(_ g: [Double]) -> [Band] { zip(SoundCurve.spread(g.count), g).map { var b = $0; b.gain = $1; return b } }
        name = n; note = t; ear = made(e); over = made(o ?? e)
    }
    /// A straight line at the eardrum: the balance itself taken out again. Within about 1 dB up to 5 kHz and 2 dB up to 10. Over that the
    /// balance falls away and is left to: lifting it back would take 20 dB.
    /// It only means something when the headphone is taken out too.
    static let flat = Tuning("None", "Flat line", target: [-5.4, -3.3, -1.4, 1.9, 2.4, 2, 1.8, -1.1, -5.9, -4.6, 0.8, 0.7], over: [-2.7, -1.2, 0.1, 2.8, 2.7, 1.6, 1.9, -0.8, -6.6, -4.4, 1.3, 1])
    static let ready: [Tuning] = [
        // Made by ear on an in-ear headphone that was taken out first.
        Tuning("Cadence House", "Deep bass, open treble", [Band(kind: .low, pitch: 69, gain: 5, q: 0.7), Band(pitch: 149.542, gain: -1.5, q: 0.58143), Band(pitch: 709.93, gain: 2.5, q: 0.75178),
                                                           Band(pitch: 2970, gain: -1.5, q: 0.58143), Band(kind: .high, pitch: 7343.343, gain: 3, q: 0.7)]),
        Tuning("Harman in-ear 2019", "Strong bass, clear voices", target: [1.3, -0.2, 0.1, -0.3, -0.4, -0.3, 0.5, 1.5, 0.1, -0.3], over: [4, 2, 1.2, 0.3, -0.9, -0.1, 0.5, 0.9, 0.9, -0.6]),
        Tuning("Harman over-ear 2018", "Moderate bass, clear voices", target: [-2.6, -2.2, -1.1, -0.6, 0.5, -0.2, 0, 0.6, -0.9, 0.3], over: [Double](repeating: 0, count: 10)),
        Tuning("Optimum Hi-Fi", "Light bass, by oratory1990", target: [-5.8, -3.6, -0.9, 0.7, 0, 0, 0, -0.2, -0.9, -0.5]),
        Tuning("Tilted diffuse field", "Light bass, soft treble", target: [-3.2, -2.8, -0.3, 0.9, -0.1, -0.4, 0.2, -0.1, -1.4, -1.9]),
        Tuning("Diffuse field", "Very light bass, bright", target: [-8.8, -5.3, -2.7, -0.6, -0.8, -0.3, 1, 1.6, 0.8, 2]),
    ]
}

// ---------- Headphones ----------

struct Headphone: Codable, Sendable, Hashable, Identifiable {
    var name: String, bands: [Band]
    var by = ""                          // who measured it
    var kind = Kind.other
    /// The headphone taken out of the sound; the headphone put into it.
    var cancelled: SoundCurve { var c = SoundCurve(name: name, bands: bands, level: -bands.louder); c.inEar = kind == .other ? nil : kind != .over; return c }
    var imitated: SoundCurve { SoundCurve(name: name, bands: bands.undone, level: -bands.undone.louder) }
    enum Kind: String, Codable, Sendable { case ear = "i", over = "o", bud = "e", other = "" }
    var id: String { name + by }
}

/// The list, read when it is first asked for: a few hundredths of a second.
actor Headphones {
    static let shared = Headphones()
    private var all: [(low: String, one: Headphone)] = []

    private func read() {
        guard all.isEmpty, let url = Bundle.main.url(forResource: "Headphones", withExtension: "z"),
              let packed = try? NSData(contentsOf: url).decompressed(using: .zlib) as Data, let text = String(data: packed, encoding: .utf8) else { return }
        all = Self.parse(text)
    }
    static func parse(_ text: String) -> [(low: String, one: Headphone)] {
        text.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count > 3 else { return nil }
            let bands: [Band] = f[3...].compactMap { x in
                let n = x.dropFirst().split(separator: ",")
                guard n.count == 3, let p = Double(n[0]), let g = Double(n[1]), let q = Double(n[2]) else { return nil }
                return Band(kind: x.first == "L" ? .low : x.first == "H" ? .high : .bell, pitch: p, gain: g, q: q)
            }
            return (plain(String(f[0])), Headphone(name: String(f[0]), bands: bands, by: String(f[2]), kind: .init(rawValue: String(f[1])) ?? .other))
        }
    }
    private static func plain(_ s: String) -> String { String(s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).filter { !"-_'.".contains($0) }) }

    var count: Int { read(); return all.count }
    /// Every word has to be there, in any order. The nearest come first.
    func find(_ words: String, most: Int = 80) -> [Headphone] {
        read()
        let w = Self.plain(words).split(separator: " ")
        guard let first = w.first else { return all.prefix(most).map(\.one) }
        // Whole words before parts of words: a 990 before a 1990.
        let hits = all.compactMap { h -> (Int, Headphone)? in
            guard w.allSatisfy({ h.low.contains($0) }) else { return nil }
            let own = h.low.split(separator: " ")
            return (w.reduce(0) { n, x in n + (own.contains(x) ? 0 : own.contains { $0.hasPrefix(x) } ? 1 : 3) } * 100 + (h.low.hasPrefix(first) ? 0 : 50) + min(49, own.count), h.one)
        }
        return hits.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.prefix(most).map(\.element.1)
    }
}

// ---------- Files ----------

enum CurveFile {
    /// What a file holds. A correction says what is to be done to the sound; a measurement, how something sounds.
    enum Found: Sendable { case bands([Band]), points([Point]), measured([Point]) }
    struct Point: Sendable, Hashable { var f: Double, db: Double }
    enum Trouble: Error { case unreadable }

    /// Reads what AutoEq, Equalizer APO, Peace, Wavelet, Poweramp, REW and squig.link write.
    static func read(_ text: String) throws -> Found {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        var bands: [Band] = []
        for l in lines {
            let low = l.lowercased()
            if low.hasPrefix("graphiceq:") {
                let p = l.dropFirst(10).split(separator: ";").compactMap { point($0.split(whereSeparator: { $0 == " " || $0 == "\t" })) }
                if p.count > 1 { return .points(p.sorted { $0.f < $1.f }) }
            }
            if low.hasPrefix("filter"), let b = band(low) { bands.append(b) }
        }
        if !bands.isEmpty { return .bands(bands) }
        return try table(lines)
    }

    // "Filter 3: ON PK Fc 105 Hz Gain -3.5 dB Q 0.70"
    private static func band(_ line: String) -> Band? {
        let w = line.split(whereSeparator: { " \t:".contains($0) }).map(String.init)
        guard let on = w.firstIndex(of: "on"), w.count > on + 1 else { return nil }
        func number(_ after: String) -> Double? { w.firstIndex(of: after).flatMap { w.indices.contains($0 + 1) ? Double(w[$0 + 1].replacingOccurrences(of: ",", with: ".")) : nil } }
        guard let f = number("fc"), f >= 10, f <= 24_000 else { return nil }
        let kind: Band.Kind
        switch w[on + 1] {
        case "pk", "peq", "modal": kind = .bell
        case "ls", "lsc", "lsq": kind = .low
        case "hs", "hsc", "hsq": kind = .high
        case "hp", "hpq": kind = .lowCut
        case "lp", "lpq": kind = .highCut
        default: return nil
        }
        var q = number("q")
        if q == nil, let o = number("oct") ?? number("bw"), o > 0 { q = 1 / (2 * sinh(Foundation.log(2) / 2 * o)) }
        return Band(kind: kind, pitch: f, gain: max(-30, min(30, number("gain") ?? 0)), q: max(0.1, min(20, q ?? 0.707)))
    }

    private static func point(_ w: [Substring]) -> Point? {
        guard w.count >= 2, let f = Double(w[0]), let d = Double(w[1]), f >= 5, f <= 48_000, d.isFinite, abs(d) < 300 else { return nil }
        return Point(f: f, db: d)
    }
    private static func table(_ lines: [String]) throws -> Found {
        func cells(_ l: String) -> [Substring] {
            if l.contains("\t") { return l.split(separator: "\t") }
            if l.contains(";") { return l.replacingOccurrences(of: ",", with: ".").split(separator: ";").map { Substring($0) } }
            return l.split(whereSeparator: { $0 == "," || $0 == " " })
        }
        // A table with names over its columns: what is to be done is in "equalization", or it is the "error" turned round.
        var column = 1, turned = false, does = false
        if let head = lines.first(where: { $0.lowercased().contains("freq") }) {
            let names = cells(head.lowercased().replacingOccurrences(of: "\"", with: "")).map { $0.trimmingCharacters(in: .whitespaces) }
            if let i = names.firstIndex(of: "equalization") ?? names.firstIndex(of: "parametric_eq") { column = i; does = true }
            else if let i = names.firstIndex(of: "error_smoothed") ?? names.firstIndex(of: "error") { column = i; does = true; turned = true }
            else if let i = names.firstIndex(of: "raw") ?? names.firstIndex(of: "spl") { column = i }
        }
        let p = lines.compactMap { l -> Point? in
            let c = cells(l).map { Substring($0.trimmingCharacters(in: .whitespaces)) }
            guard c.count > column, var x = point([c[0], c[column]]) else { return nil }
            if turned { x.db = -x.db }
            return x
        }.sorted { $0.f < $1.f }
        guard p.count >= 5, p[0].f < 500, p[p.count - 1].f > 2000 else { throw Trouble.unreadable }
        return does ? .points(p) : .measured(p)
    }

    /// The curve of a file as bands that do it. From a measurement: whatever takes it to a balanced sound.
    static func bands(_ found: Found, inEar: Bool = true) -> [Band] {
        switch found {
        case .bands(let b): return b
        case .points(let p): let m = p.middle; return CurveFit.many { p.at($0) - m }
        case .measured(let p):
            let goal = inEar ? Balanced.inEar : Balanced.overEar, a = p.middle, b = goal.middle
            // Over 7000 Hz a measurement says more about the ear it was made with than about the headphone: only its broad shape is taken.
            return CurveFit.many { f in max(-12, min(12, (goal.at(f) - b) - (p.mean(f, octaves: f > 7000 ? 1 : 1 / 3.0) - a))) }
        }
    }
}

extension [CurveFile.Point] {
    func at(_ f: Double) -> Double {
        guard let a = first, let z = last else { return 0 }
        if f <= a.f { return a.db }; if f >= z.f { return z.db }
        var lo = 0, hi = count - 1
        while hi - lo > 1 { let m = (lo + hi) / 2; if self[m].f <= f { lo = m } else { hi = m } }
        return self[lo].db + (self[hi].db - self[lo].db) * Foundation.log(f / self[lo].f) / Foundation.log(self[hi].f / self[lo].f)
    }
    func mean(_ f: Double, octaves o: Double) -> Double { (0..<9).reduce(0) { $0 + at(f * pow(2, o * (Double($1) / 8 - 0.5))) } / 9 }
    /// What it is between 300 and 3000 Hz: that is called nought.
    var middle: Double { (0..<24).reduce(0) { $0 + at(300 * pow(10, Double($1) / 23)) } / 24 }
}

/// How a headphone measures that sounds balanced to most people: the Harman targets (in-ear 2019, over-ear 2018), six values to an octave.
enum Balanced {
    static let inEar = made([7.6, 7.7, 7.7, 7.7, 7.7, 7.6, 7.4, 7.1, 6.6, 6.1, 5.5, 4.9, 4.2, 3.5, 2.8, 2.1, 1.4, 0.7, 0.1, -0.4, -1.0, -1.4, -1.6, -1.7, -1.7, -1.7, -1.6, -1.5, -1.4, -1.3, -1.1, -0.9, -0.6, -0.4, 0.0, 0.5, 1.2, 2.1, 3.1, 4.3, 5.8, 7.2, 8.4, 9.1, 9.4, 9.3, 8.9, 8.3, 7.7, 7.1, 6.3, 5.2, 3.7, 1.6, -0.8, -3.2, -5.6, -7.7, -10.0, -14.1, -20.6]),
        overEar = made([3.9, 4.0, 4.0, 4.0, 3.9, 3.8, 3.7, 3.6, 3.3, 3.0, 2.7, 2.4, 2.0, 1.6, 1.0, 0.5, -0.1, -0.7, -1.1, -1.6, -1.9, -2.1, -2.0, -1.8, -1.5, -1.3, -1.1, -1.0, -0.8, -0.6, -0.4, -0.3, -0.2, -0.1, 0.0, 0.3, 0.9, 1.7, 2.6, 3.8, 5.3, 6.5, 7.5, 8.1, 8.5, 8.6, 8.2, 7.4, 6.4, 5.5, 4.7, 3.7, 2.5, 1.1, -0.7, -2.9, -5.2, -7.2, -9.0, -13.2, -22.9])
    private static func made(_ v: [Double]) -> [CurveFile.Point] { v.enumerated().map { CurveFile.Point(f: 20 * pow(1000, Double($0.offset) / Double(v.count - 1)), db: $0.element) } }
}

// ---------- Bands for any curve ----------

enum CurveFit {
    /// Thirty-one bands, a third of an octave apart.
    static func many(_ curve: (Double) -> Double) -> [Band] { bands((0..<31).map { Band(pitch: min(20 * pow(2, Double($0) / 3), 19_500), q: 3.2) }, curve).filter { !$0.idle } }

    /// How much each band has to do so that all of them together make this curve: they reach into each other, so it is worked out for all at once (least squares), four times over.
    static func bands(_ at: [Band], _ curve: (Double) -> Double) -> [Band] {
        let n = at.count, points = (0..<(n * 4)).map { 20 * pow(1000, Double($0) / Double(n * 4 - 1)) }, want = points.map(curve)
        var b = at.map { var x = $0; x.gain = 0; return x }
        for _ in 0..<4 {
            let off = points.indices.map { want[$0] - b.gain(at: points[$0]) }
            let reach = b.map { x in points.map { f in var y = x; y.gain = x.gain + 1; return 10 * log10(y.power(f) / x.power(f)) } }
            var m = (0..<n).map { i in (0..<n).map { j in zip(reach[i], reach[j]).reduce(0) { $0 + $1.0 * $1.1 } + (i == j ? 0.05 : 0) } + [zip(reach[i], off).reduce(0) { $0 + $1.0 * $1.1 }] }
            for i in 0..<n {
                let p = (i..<n).max { abs(m[$0][i]) < abs(m[$1][i]) }!; m.swapAt(i, p)
                for r in i + 1..<n { let k = m[r][i] / m[i][i]; if k != 0 { for c in i...n { m[r][c] -= k * m[i][c] } } }
            }
            var x = [Double](repeating: 0, count: n)
            for i in stride(from: n - 1, through: 0, by: -1) { x[i] = (m[i][n] - (i + 1..<n).reduce(0) { $0 + m[i][$1] * x[$1] }) / m[i][i] }
            for i in 0..<n { b[i].gain = max(-18, min(18, b[i].gain + x[i])) }
        }
        for i in 0..<n { b[i].gain = (b[i].gain * 10).rounded() / 10 }
        return b
    }
}
