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

/// A colour on its way to another.
typealias Tint = Color.Resolved
extension Tint { @MainActor init(_ c: RGB) { self = c.color.resolve(in: EnvironmentValues()) } }

/// A pattern standing still, drawn by the same code as the player's. What a shader is given is not animated by itself, so its colours are here.
struct PatternView: View, @MainActor Animatable {
    let look: Look
    private var ground: Tint, first: Tint, second: Tint
    init(look l: Look) { look = l; ground = Tint(l.ground); first = Tint(l.first); second = Tint(l.second) }
    var animatableData: AnimatablePair<Tint.AnimatableData, AnimatablePair<Tint.AnimatableData, Tint.AnimatableData>> {
        get { .init(ground.animatableData, .init(first.animatableData, second.animatableData)) }
        set { ground.animatableData = newValue.first; first.animatableData = newValue.second.first; second.animatableData = newValue.second.second }
    }
    var body: some View {
        GeometryReader { geo in
            Rectangle().fill(Color(ground))
                .colorEffect(ShaderLibrary.posterPattern(.float2(geo.size), .float(Float(look.pattern)), .float(Float(look.seed % 4096)),
                                                         .color(Color(ground)), .color(Color(first)), .color(Color(second))))
        }
    }
}

/// Hands its content the colours of a track's cover, as soon as they are known.
struct Inked<Content: View>: View {
    let track: Track?
    let name: String
    @ViewBuilder let content: (Palette) -> Content
    @State private var found: (key: String, turn: Int, palette: Palette)?

    var body: some View {
        let turn = Colours.shared.turn, kept = ArtStore.shared.cachedPalette(track), key = track?.artKey ?? ""
        content(kept ?? (found?.key == key && found?.turn == turn ? found?.palette : nil) ?? ArtStore.shared.named(name))
            .task(id: "\(turn) \(key)") {
                // Asked for even if someone else has found the colours by now: this view was drawn without them.
                if kept == nil, track != nil { found = (key, turn, await ArtStore.shared.palette(track)) }
            }
    }
}
