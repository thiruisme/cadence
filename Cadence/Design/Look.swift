// Look — how one album or song is printed: which pattern, which ink goes where. Worked out from its
// name and track number, so it is the same every time and different from its neighbours.

import SwiftUI

struct Look: Equatable, Sendable {
    var seed: Int
    var pattern: Int                // one of Look.patterns, see `pattern` in Stage.metal
    var ground: RGB, first: RGB, second: RGB          // the pattern: what it is printed on, and the two ends of its gradient
    var block: RGB, type: RGB                         // the flat part, and the letters on it
    var ink: RGB, loud: RGB
    var third: RGB                                    // on two pages: the strip along the foot of both
    static let patterns = 8

    init(_ p: Palette, name: String, number: Int = 0) {
        let h = nameHash(name), c = p.poster
        seed = h &+ number
        pattern = (h % 997 + number * 3) % Self.patterns
        let base = c[0], shade = c[1], hot = c[2], pale = c[3], dark = c[4]
        // The flat parts are only ever the cover's own colours. The loud ink is often one the cover does not have
        // (it is made to stand against it), so it is for the lines of a pattern, never for a ground.
        switch (h / 7 + number) % 5 {
        case 0: (ground, first, second, block) = (base, hot, shade, pale)
        case 1: (ground, first, second, block) = (shade, base, hot, base)
        case 2: (ground, first, second, block) = (dark, hot, base, base)
        case 3: (ground, first, second, block) = (base, pale, shade, shade)
        default: (ground, first, second, block) = (pale, base, shade, shade)
        }
        ink = dark
        loud = hot
        let on = block
        type = [dark, pale].max { $0.contrast(on) < $1.contrast(on) }!
        let ground = ground, others = [shade, dark, base, pale].filter { $0 != on && $0 != ground }
        third = others.first { $0.contrast(on) > 1.25 && $0.contrast(ground) > 1.15 } ?? others.first ?? dark
    }
}

extension RGB {
    private static func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    var light: Double { 0.2126 * Self.lin(r) + 0.7152 * Self.lin(g) + 0.0722 * Self.lin(b) }
    func contrast(_ o: RGB) -> Double { let a = light, b = o.light; return (max(a, b) + 0.05) / (min(a, b) + 0.05) }
    /// As light in this display's own, wider colours.
    var linear: SIMD4<Float> { SIMD4(Float(Self.lin(r)), Float(Self.lin(g)), Float(Self.lin(b)), 1) }
}

/// A pattern standing still, drawn by the same code as the player's.
struct PatternView: View {
    let look: Look
    var body: some View {
        GeometryReader { geo in
            Rectangle().fill(look.ground.color)
                .colorEffect(ShaderLibrary.posterPattern(.float2(geo.size), .float(Float(look.pattern)), .float(Float(look.seed % 4096)),
                                                         .color(look.ground.color), .color(look.first.color), .color(look.second.color)))
        }
    }
}

/// Hands its content the colours of a track's cover, as soon as they are known.
struct Inked<Content: View>: View {
    let track: Track?
    let name: String
    @ViewBuilder let content: (Palette) -> Content
    @State private var found: (key: String, palette: Palette)?

    var body: some View {
        let kept = ArtStore.shared.cachedPalette(track), key = track?.artKey ?? ""
        content(kept ?? (found?.key == key ? found?.palette : nil) ?? Palette.named(name))
            .task(id: key) {
                // Asked for even if someone else has found the colours by now: this view was drawn without them.
                if kept == nil, track != nil { found = (key, await ArtStore.shared.palette(track)) }
            }
    }
}

extension Font {
    /// What goes with a name: written as one writes, light against the weight of the poster letters.
    static func note(_ size: CGFloat = 16, _ weight: Font.Weight = .medium) -> Font { .system(size: size, weight: weight) }
    /// Tall narrow letters, for numbers and rows.
    static func tall(_ size: CGFloat) -> Font { .system(size: size, weight: .black).width(.compressed) }
    /// The same for a name, which may be in writing that has a face of its own. Those are broad, and are set smaller.
    static func tall(_ size: CGFloat, for name: String) -> Font { PosterType.face(name, size * 0.8).map { Font($0) } ?? .tall(size) }
}
