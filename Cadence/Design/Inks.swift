// Inks — colours as plain numbers, the five that are taken from a cover, and which of them can be read on which.
// Shared with the widget, like the letters (PosterType).

import SwiftUI
import UIKit

/// A colour as three numbers, so a palette can be kept between runs.
struct RGB: Sendable, Equatable, Codable {
    var r: Double, g: Double, b: Double
    init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    init(hue: Double, sat: Double, val: Double) {
        var cr: CGFloat = 0, cg: CGFloat = 0, cb: CGFloat = 0
        UIColor(hue: hue, saturation: sat, brightness: val, alpha: 1).getRed(&cr, green: &cg, blue: &cb, alpha: nil)
        self.init(Double(cr), Double(cg), Double(cb))
    }
    var color: Color { Color(.displayP3, red: r, green: g, blue: b) }          // the numbers are taken as this display's own, wider colours
    var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
    static let white = RGB(1, 1, 1), black = RGB(0.06, 0.06, 0.06)
}

struct Palette: Sendable, Equatable, Codable {
    var accentRGB = RGB(1, 0.48, 0.27)              // the orange Cadence wears when a cover has no colour of its own
    // The player is a poster in five flat inks: the colour of the cover, a deep one to go with it,
    // a loud one against both, a pale one for the letters and a near-black one for everything's edges.
    var poster = [RGB(0.90, 0.88, 0.84), RGB(0.50, 0.49, 0.47), RGB(1, 0.27, 0.10), RGB(1, 0.985, 0.95), RGB(0.075, 0.07, 0.075)]

    var accent: Color { accentRGB.color }
    var base: Color { poster[0].color }
    var shade: Color { poster[1].color }
    var hot: Color { poster[2].color }
    var pale: Color { poster[3].color }
    var ink: Color { poster[4].color }

    /// Five inks from one hue, and a second if the cover has one well away from it.
    static func inks(hue h: Double, sat: Double, val: Double, second: Double?) -> [RGB] {
        func turn(_ x: Double) -> Double { x - floor(x) }
        // A full cyan is a screen's colour and not an ink's: the nearer to it, the more is held back.
        let most = 0.92 - 0.36 * max(0, 1 - abs(h - 0.52) / 0.10)
        let s = min(most, max(0.74, sat)), green = h > 0.19 && h < 0.42, v = min(green ? 0.80 : 0.97, max(green ? 0.68 : 0.84, val))          // green is the one hue that turns to neon when it is light
        var loud = turn(second ?? h + 0.42)
        if loud > 0.23, loud < 0.45 { loud = 0.18 }                  // a pure green is a warning light: a yellow with some lime in it instead
        if loud >= 0.45, loud < 0.59 { loud = 0.60 }                 // and a pure cyan is a screen's colour, not an ink's: cornflower blue
        let base = RGB(hue: h, sat: s, val: v)
        // The deep one leans towards blue or purple, as a shadow does; the loud one is lifted until it stands off the first.
        // Not a turquoise: its shadow would be a full blue that is nowhere on the cover, so it stays a deep teal.
        let teal = h > 0.42 && h < 0.57
        let deep = RGB(hue: teal ? h - 0.01 : turn(h + (h > 0.12 && h < 0.66 ? 0.07 : -0.06)), sat: 0.92, val: green ? 0.34 : teal ? 0.40 : base.luminance > 0.45 ? 0.62 : 0.44)
        var hot = RGB(hue: loud, sat: loud == 0.60 ? 0.48 : 0.80, val: 0.98)
        if abs(hot.luminance - base.luminance) < 0.12 {
            // As light as the first: a darker one on a light ground; on a dark one the next hue that is lighter, a red going to orange, before one is made pale.
            if base.luminance > 0.45 { hot = RGB(hue: loud, sat: 0.86, val: 0.74) } else {
                let other = [0.03, 0.05, 0.07, 0.09].lazy.map { RGB(hue: turn(loud + (loud < 0.17 || loud > 0.75 ? $0 : -$0)), sat: 0.80, val: 0.98) }.first { $0.luminance - base.luminance >= 0.12 }
                hot = other ?? RGB(hue: loud, sat: 0.50, val: 1)
            }
        }
        return [base, deep, hot, RGB(hue: loud, sat: 0.09, val: 1), RGB(hue: h, sat: 0.62, val: 0.12)]
    }

    /// Music without a cover: colours from the album's name (the same hue its made-up cover is printed in).
    static func named(_ name: String) -> Palette {
        let h = nameHue(name)
        var p = Palette()
        p.accentRGB = RGB(hue: h, sat: 0.55, val: 0.95)
        p.poster = inks(hue: h, sat: 0.9, val: 0.95, second: nil)
        return p
    }
    static func nameHue(_ name: String) -> Double {
        var h: UInt32 = 2166136261
        for b in name.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return Double(h % 360) / 360
    }
}

extension RGB {
    private static func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    var light: Double { 0.2126 * Self.lin(r) + 0.7152 * Self.lin(g) + 0.0722 * Self.lin(b) }
    func contrast(_ o: RGB) -> Double { let a = light, b = o.light; return (max(a, b) + 0.05) / (min(a, b) + 0.05) }
    /// As light in this display's own, wider colours.
    var linear: SIMD4<Float> { SIMD4(Float(Self.lin(r)), Float(Self.lin(g)), Float(Self.lin(b)), 1) }
}

extension Palette {
    /// Whichever of the pale and the dark ink reads better on `ground`.
    func over(_ ground: RGB) -> RGB { [poster[4], poster[3]].max { $0.contrast(ground) < $1.contrast(ground) }! }
}

extension Font {
    /// What goes with a name: written as one writes, light against the weight of the poster letters.
    static func note(_ size: CGFloat = 16, _ weight: Font.Weight = .medium) -> Font { .system(size: size, weight: weight) }
    /// Tall narrow letters, for numbers and rows.
    static func tall(_ size: CGFloat) -> Font { .system(size: size, weight: .black).width(.compressed) }
    /// The same for a name, which may be in writing that has a face of its own. Those are broad, and are set smaller.
    static func tall(_ size: CGFloat, for name: String) -> Font { PosterType.face(name, size * 0.8).map { Font($0) } ?? .tall(size) }
}
