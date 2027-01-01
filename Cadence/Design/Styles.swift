// Styles — how the colours found on a cover are printed: four ways, and the same four as on the Mac (Model/Colour there). Poster is the
// iPhone's own, whose loud ink may be one that is not on the cover (Design/Inks); the other three print no hue that is not on it.

import SwiftUI

/// How the colours of a cover are printed.
enum Style: Int, CaseIterable, Sendable {
    case poster, natural, pale, rich
    var name: String { ["Poster", "Natural", "Pale", "Rich"][rawValue] }
}

extension RGB {
    var hsb: (h: Double, s: Double, v: Double) {
        let hi = max(r, g, b), d = hi - min(r, g, b)
        var h = 0.0
        if d > 0.0001 { h = hi == r ? (g - b) / d : hi == g ? 2 + (b - r) / d : 4 + (r - g) / d }
        if h < 0 { h += 6 }
        return (h / 6, hi <= 0 ? 0 : d / hi, hi)
    }

    /// OKLab: how light (x), and which way from grey (y, z). Equal steps in it look about equal.
    var lab: SIMD3<Double> {
        let r = Self.lin(r), g = Self.lin(g), b = Self.lin(b)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b), m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b), s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return SIMD3(0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s, 1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s, 0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s)
    }
    private static func raw(_ c: SIMD3<Double>) -> SIMD3<Double> {
        let l = pow(c.x + 0.3963377774 * c.y + 0.2158037573 * c.z, 3), m = pow(c.x - 0.1055613458 * c.y - 0.0638541728 * c.z, 3), s = pow(c.x - 0.0894841775 * c.y - 1.291485548 * c.z, 3)
        return SIMD3(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s, -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s, -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s)
    }
    init(lab c: SIMD3<Double>) {
        func f(_ v: Double) -> Double { let v = min(1, max(0, v)); return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        let v = Self.raw(c); self.init(f(v.x), f(v.y), f(v.z))
    }
    /// How far from grey, and in which direction (0...1 round).
    var chroma: Double { let c = lab; return (c.y * c.y + c.z * c.z).squareRoot() }
    var hue: Double { let c = lab, h = atan2(c.z, c.y) / (2 * .pi); return h < 0 ? h + 1 : h }
    /// As strong as asked for, or as strong as there is at this lightness: the hue and the lightness stay as they are.
    init(light l: Double, chroma c: Double, hue h: Double) {
        func at(_ c: Double) -> SIMD3<Double> { SIMD3(l, c * cos(h * 2 * .pi), c * sin(h * 2 * .pi)) }
        func fits(_ c: Double) -> Bool { let v = Self.raw(at(c)); return v.min() > -0.0005 && v.max() < 1.0005 }
        var lo = 0.0, hi = c
        if fits(c) { lo = c } else { for _ in 0..<14 { let m = (lo + hi) / 2; if fits(m) { lo = m } else { hi = m } } }
        self.init(lab: at(lo))
    }
    func apart(_ o: RGB) -> Double { let d = lab - o.lab; return (d * d).sum().squareRoot() }
    /// Round the circle from one hue to another, 0...0.5.
    static func turn(_ a: Double, _ b: Double) -> Double { let d = abs(a - b); return min(d, 1 - d) }
}

extension Palette {
    /// `found`: colours that are on the cover, the leading one first.
    init(_ found: [RGB], _ style: Style) {
        self.init()
        guard !found.isEmpty else { return }
        switch style {
        case .poster: posters(found); return          // its inks are made to be read on
        case .natural: natural(found)
        case .pale: soft(found)
        case .rich: rich(found)
        }
        // Letters are printed on the first two in the darkest or the palest ink: one of them has to be read there.
        for i in 0...1 { poster[i] = legible(poster[i]) }
        if poster[0].contrast(poster[1]) < 1.35 { poster[1] = legible(shifted(poster[1], poster[0].lab.x > 0.55 ? -0.16 : 0.16)) }
    }

    private func shifted(_ c: RGB, _ by: Double) -> RGB { RGB(light: min(0.97, max(0.12, c.lab.x + by)), chroma: c.chroma, hue: c.hue) }
    private func legible(_ c: RGB) -> RGB {
        var x = c; let way = c.contrast(poster[4]) >= c.contrast(poster[3]) ? 0.02 : -0.02
        for _ in 0..<20 where max(x.contrast(poster[4]), x.contrast(poster[3])) < 4.6 { x = shifted(x, way) }
        return x
    }
    /// The others that can be told from what has been taken, up to four in all.
    private static func apart(_ l: [RGB], _ least: Double) -> [RGB] { l.reduce(into: []) { s, c in if s.count < 4, s.allSatisfy({ $0.apart(c) > least }) { s.append(c) } } }

    // ---------- As they are ----------

    private mutating func natural(_ l: [RGB]) {
        let a = l[0], h = a.hue, c = a.chroma
        func seen(_ x: RGB) -> RGB { let v = x.lab.x; return v < 0.32 ? shifted(x, 0.32 - v) : v > 0.93 ? shifted(x, 0.93 - v) : x }          // it has to stand off the window
        let own = Self.apart(l.map(seen), 0.09), base = own[0]
        poster[3] = RGB(light: 0.965, chroma: min(0.018, c), hue: h); poster[4] = RGB(light: 0.17, chroma: min(0.022, c), hue: h)
        let rest = own.dropFirst().sorted { $0.apart(base) > $1.apart(base) }
        poster[0] = base
        poster[1] = rest.first { base.contrast($0) > 1.5 } ?? shifted(base, base.lab.x > 0.55 ? -0.2 : 0.2)
        poster[2] = rest.first { $0 != poster[1] && $0.contrast(base) > 1.2 } ?? shifted(base, base.lab.x > 0.6 ? -0.34 : 0.3)
        accentRGB = base.lab.x < 0.7 ? RGB(light: 0.74, chroma: c, hue: h) : base
    }

    // ---------- Light and soft ----------

    private mutating func soft(_ l: [RGB]) {
        let h = l[0].hue, c = l[0].chroma, other = l.dropFirst().first { $0.chroma > 0.03 && RGB.turn($0.hue, h) > 0.09 }
        func tint(_ x: RGB, _ v: Double, _ most: Double) -> RGB { RGB(light: v, chroma: min(most, x.chroma * 0.62), hue: x.hue) }
        poster = [tint(l[0], 0.865, 0.07), tint(l[0], 0.73, 0.075), tint(other ?? l[0], other == nil ? 0.94 : 0.90, 0.075), RGB(light: 0.975, chroma: min(0.012, c), hue: h), RGB(light: 0.23, chroma: min(0.028, c), hue: h)]
        accentRGB = tint(l[0], 0.86, 0.085)
    }

    // ---------- Stronger than they are, and as dark or light as print can be: no screen's own red, green or cyan ----------

    private mutating func rich(_ l: [RGB]) {
        let h = l[0].hue, c = l[0].chroma, other = l.dropFirst().first { $0.chroma > 0.03 && RGB.turn($0.hue, h) > 0.09 }
        func full(_ x: RGB, _ v: Double, _ most: Double) -> RGB { let c = x.chroma; return RGB(light: v, chroma: c < 0.02 ? c : min(most, max(0.095, c * 1.45)), hue: x.hue) }
        func at(_ x: RGB) -> Double { let y = x.hue; return min(y > 0.2 && y < 0.34 ? 0.76 : 0.66, max(y > 0.2 && y < 0.34 ? 0.68 : 0.46, x.lab.x)) }          // a dark yellow is a brown
        poster[3] = RGB(light: 0.955, chroma: min(0.03, c), hue: h); poster[4] = RGB(light: 0.165, chroma: min(0.035, c), hue: h)
        let base = full(l[0], at(l[0]), 0.165)
        poster[0] = base; poster[1] = full(l[0], 0.34, 0.11); poster[2] = other.map { full($0, max(0.62, at($0)), 0.16) } ?? RGB(light: 0.84, chroma: min(0.09, c), hue: h)
        accentRGB = RGB(light: 0.74, chroma: min(0.15, max(base.chroma, 0)), hue: h)
    }

    // ---------- The poster ----------

    /// The iPhone's own inks, made from what another way of picking has found. (What `strongest` finds is printed by `ArtStore.colours`.)
    private mutating func posters(_ l: [RGB]) {
        let c = l[0].hsb, others = l.dropFirst().filter { $0.chroma > 0.03 }
        guard l[0].chroma >= 0.02 else {
            // Nothing but greys leads it: the plain inks, darker for a dark cover, and the one colour there may be.
            if l[0].lab.x <= 0.5 { poster[0] = RGB(0.36, 0.355, 0.35); poster[1] = RGB(0.80, 0.79, 0.77) }
            if let o = others.first?.hsb { let q = Self.print(hue: o.h, sat: o.s, val: o.v, second: nil); poster[2] = q.poster[0]; accentRGB = q.accentRGB }
            return
        }
        self = Self.print(hue: c.h, sat: c.s, val: c.v, second: others.first { RGB.turn($0.hsb.h, c.h) >= 0.215 }?.hsb.h)
    }

    /// What music without a cover wears: the inks its made-up cover is printed in, and in the other styles what they make of the two
    /// colours that are on it. The first is taken as a cover would have it, not as full as the ink.
    static func worn(_ name: String, _ style: Style) -> Palette {
        let p = named(name)
        return style == .poster ? p : Palette([RGB(hue: nameHue(name), sat: 0.75, val: 0.8), p.poster[1]], style)
    }
}
