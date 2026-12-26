// Tally — how many things are inside, told the poster's way: no "8 albums, 69 songs" in small print. A flower with
// the number in it, the same as the one that carries the track number in the player.

import SwiftUI

/// The player's badge as a shape (see `shapeF` in Stage.metal): broad round petals with softer valleys between them.
struct Flower: Shape {
    var petals = 12.0, depth = 0.17, turn = 0.0
    static func kind(_ seed: Int) -> Flower {
        let k: [(Double, Double)] = [(12, 0.17), (10, 0.2), (14, 0.14), (11, 0.19)], (p, d) = k[seed & 3]
        return Flower(petals: p, depth: d, turn: Double((seed >> 2) & 15) * 0.05)
    }
    func path(in r: CGRect) -> Path {
        let R = min(r.width, r.height) / 2, soft = 0.07, low = soft.squareRoot(), high = (1 + soft).squareRoot(), n = 220
        return Path { p in
            for i in 0..<n {
                let a = Double(i) / Double(n) * 2 * .pi, c = cos((a + turn) * petals / 2)
                let d = R * (1 - depth + depth * ((c * c + soft).squareRoot() - low) / (high - low))
                let at = CGPoint(x: r.midX + d * cos(a), y: r.midY + d * sin(a))
                if i == 0 { p.move(to: at) } else { p.addLine(to: at) }
            }
            p.closeSubpath()
        }
    }
}

struct Tally: View {
    let count: Int
    let inks: Palette
    let on: RGB                         // what it lies on
    var seed = 0
    var side: CGFloat = 64

    var body: some View {
        if count > 0 {
            let ground = inks.badge(on: on), text = String(count)
            Flower.kind(seed).fill(ground.color)
                .overlay {
                    Text(text).font(.tall(side * (text.count < 3 ? 0.56 : text.count == 3 ? 0.46 : 0.36)))
                        .foregroundStyle(inks.over(ground).color).contentTransition(.numericText())
                }
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        }
    }
}

extension Palette {
    /// The ink for a badge lying on `ground`: another of the cover's inks than the ground and the letters beside it.
    func badge(on ground: RGB) -> RGB {
        let letters = over(ground)
        let rest = [poster[0], poster[1], poster[3], poster[4]].filter { $0 != ground && $0 != letters }
        guard let best = rest.max(by: { $0.contrast(ground) < $1.contrast(ground) }), best.contrast(ground) > 1.35 else { return letters }
        return best
    }
}
