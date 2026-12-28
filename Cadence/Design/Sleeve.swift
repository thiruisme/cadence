// Sleeve — the cover of an album that has none: one of twelve designs in flat colours, with the
// album's name set as part of it. Which design and which colours follow from the name, so an album
// always wears the same one. Lists and the player draw it with the same code.

import SwiftUI
import UIKit

enum Sleeve {
    static let designs = 12
    private static let wide = CGColorSpace(name: CGColorSpace.displayP3)!

    static func name(_ t: Track?, _ other: String) -> String { let n = t?.albumName ?? other; return n.isEmpty ? "No name" : n }

    static func image(_ name: String, px: CGFloat, design: Int? = nil) -> CGImage? {
        let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = true; f.preferredRange = .standard
        return UIGraphicsImageRenderer(size: CGSize(width: px, height: px), format: f).image { draw(name, design: design, in: $0.cgContext, side: px) }.cgImage
    }

    /// The same with all the colours the screen has, for the pages.
    static func full(_ name: String, px: Int) -> CGImage? {
        guard let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.translateBy(x: 0, y: CGFloat(px)); c.scaleBy(x: 1, y: -1)
        draw(name, in: c, side: CGFloat(px))
        return c.makeImage()
    }

    /// Into a square with its origin at the top left. Everything is measured in a square of 100.
    static func draw(_ name: String, design: Int? = nil, in c: CGContext, side: CGFloat) {
        let h = nameHash(name), kind = design ?? mixHash(h, 5) % designs, p = Palette.named(name).poster
        // Two grounds that stand well apart, and a third ink for what lies between them.
        let sets: [(Int, Int, Int)] = [(0, 4, 3), (3, 0, 4), (4, 0, 3), (1, 3, 0), (3, 1, 0), (0, 3, 1), (4, 3, 0)]
        let set = sets[mixHash(h, 3) % sets.count], ground = p[set.0], shape = p[set.1], third = p[set.2]
        func over(_ g: RGB) -> RGB { [p[4], p[3]].max { $0.contrast(g) < $1.contrast(g) }! }
        func fill(_ x: RGB) { c.setFillColor(CGColor(colorSpace: wide, components: [x.r, x.g, x.b, 1])!) }          // the same colours as `RGB.color`
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ k: RGB) { fill(k); c.fill(CGRect(x: x, y: y, width: w, height: h)) }
        func disc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ k: RGB) { fill(k); c.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)) }
        func word(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, on g: RGB, most: Int = 3) {
            fill(over(g)); c.addPath(PosterText(text: name, most: most, gap: 2.2).path(in: CGRect(x: x, y: y, width: w, height: h)).cgPath); c.fillPath()
        }
        c.saveGState()
        c.clip(to: CGRect(x: 0, y: 0, width: side, height: side))
        c.scaleBy(x: side / 100, y: side / 100)
        rect(0, 0, 100, 100, ground)

        switch kind {
        case 0:                                                             // rings out of a corner
            for (i, r) in stride(from: CGFloat(57), to: 0, by: -9.5).enumerated() { disc(100, 100, r, i % 2 == 0 ? shape : ground) }
            word(7, 7, 86, 34, on: ground, most: 2)
        case 1:                                                             // a sun behind the name
            fill(shape)
            for i in 0..<12 {
                let a = CGFloat(i) * .pi / 6, b = a + .pi / 12
                c.move(to: CGPoint(x: 50, y: 56)); c.addLine(to: CGPoint(x: 50 + cos(a) * 120, y: 56 + sin(a) * 120)); c.addLine(to: CGPoint(x: 50 + cos(b) * 120, y: 56 + sin(b) * 120)); c.closePath()
            }
            c.fillPath()
            disc(50, 56, 21, third)
            rect(0, 64, 100, 36, ground); word(7, 69, 86, 25, on: ground, most: 2)
        case 2:                                                             // quarter rounds, thrown like tiles
            for y in 0..<2 { for x in 0..<4 {
                let r = mixHash(h, x * 5 + y * 31), q = CGFloat(x) * 25, t = CGFloat(y) * 25
                rect(q, t, 25, 25, r % 3 == 0 ? third : ground)
                c.saveGState(); c.clip(to: CGRect(x: q, y: t, width: 25, height: 25))
                disc(q + (r / 3 % 2 == 0 ? 0 : 25), t + (r / 6 % 2 == 0 ? 0 : 25), 25, shape); c.restoreGState()
            } }
            word(7, 56, 86, 37, on: ground)
        case 3:                                                             // slanting stripes, the name on a band across them
            fill(shape)
            for x in stride(from: CGFloat(-100), to: 100, by: 20) { c.addLines(between: [CGPoint(x: x, y: 100), CGPoint(x: x + 10, y: 100), CGPoint(x: x + 110, y: 0), CGPoint(x: x + 100, y: 0)]); c.closePath() }
            c.fillPath()
            rect(0, 31, 100, 38, third); word(7, 36, 86, 28, on: third, most: 2)
        case 4:                                                             // one disc, the name in it
            disc(50, 50, 47, shape); word(18, 24, 64, 52, on: shape)
        case 5:                                                             // a chequer that flattens as it falls
            var y: CGFloat = 0, high: CGFloat = 20
            for r in 0..<7 { for x in 0..<5 where (x + r) % 2 == 0 { rect(CGFloat(x) * 20, y, 20, high, shape) }; y += high; high *= 0.62 }
            rect(0, y, 100, 100 - y, ground); word(7, y + 6, 86, 88 - y, on: ground)
        case 6:                                                             // stairs
            for i in 0..<6 { rect(CGFloat(i) * 100 / 6, 88 - CGFloat(i) * 9, 100 / 6 + 0.3, 100, i % 2 == 0 ? shape : third) }
            word(7, 7, 86, 31, on: ground, most: 2)
        case 7:                                                             // dots that swell towards the foot
            for r in 0..<6 { for x in 0..<9 { disc(CGFloat(x) * 12.5, 52 + CGFloat(r) * 9.4, 1.4 + CGFloat(r) * 0.95, shape) } }
            word(7, 7, 86, 36, on: ground)
        case 8:                                                             // waves
            for i in 0..<5 {
                let top = 46 + CGFloat(i) * 11.5
                c.move(to: CGPoint(x: 0, y: 101)); for x in stride(from: CGFloat(0), through: 100, by: 1) { c.addLine(to: CGPoint(x: x, y: top + sin(x / 100 * 4 * .pi + CGFloat(i) * 1.1) * 4.5)) }
                c.addLine(to: CGPoint(x: 100, y: 101)); c.closePath(); fill([shape, ground, third][i % 3]); c.fillPath()
            }
            word(7, 7, 86, 31, on: ground, most: 2)
        case 9:                                                             // a flower
            let n: CGFloat = 9
            for (r, k) in [(CGFloat(33), shape), (12, third)] {
                for i in 0...360 {
                    let a = CGFloat(i) * .pi / 180, w = abs(cos(a * n / 2)), d = r * (0.8 + 0.2 * (sqrt(w * w + 0.05) - 0.22) / 0.8)
                    let q = CGPoint(x: 63 + cos(a) * d, y: 72 + sin(a) * d); if i == 0 { c.move(to: q) } else { c.addLine(to: q) }
                }
                c.closePath(); fill(k); c.fillPath()
            }
            word(7, 7, 86, 29, on: ground, most: 2)
        case 10:                                                            // the first letter, larger than the sleeve
            let first = PosterType.plain(name).first { $0.isLetter || $0.isNumber }.map(String.init) ?? "?"
            fill(shape); c.addPath(PosterText(text: first, most: 1, lean: 0).path(in: CGRect(x: 16, y: -14, width: 98, height: 92)).cgPath); c.fillPath()
            rect(0, 68, 100, 32, third); word(7, 73, 86, 22, on: third, most: 2)
        default:                                                            // half rounds, one above the other
            for i in 0..<3 {
                let y = CGFloat(i + 1) * 20
                c.saveGState(); c.clip(to: CGRect(x: 0, y: y - 20, width: 100, height: 20))
                for x in 0..<4 { disc(CGFloat(x) * 40 - (i % 2 == 0 ? 0 : 20), y, 20, (x + i) % 2 == 0 ? shape : third) }
                c.restoreGState()
            }
            word(7, 66, 86, 27, on: ground, most: 2)
        }
        c.restoreGState()
    }
}

/// It is drawn once, beside the page's own work, and kept with the covers: drawn anew for every row, a long wall without covers did not run smoothly.
struct SleeveView: View {
    let name: String, side: CGFloat
    @State private var held = Held()
    @State private var came = 0
    @Environment(\.displayScale) private var scale
    private final class Held { var image: UIImage?, id = "" }

    var body: some View {
        let px = ArtStore.bucket(side * scale), id = "\(name)#\(px)", _ = came
        if held.id != id, let kept = ArtStore.shared.keptSleeve(id) { let _ = (held.image = kept, held.id = id) }
        ZStack {
            if held.id == id, let image = held.image { Image(uiImage: image).resizable() } else { Palette.named(name).poster[1].color }
        }
        .task(id: id) {
            guard held.id != id, let img = await ArtStore.shared.sleeve(name, id: id, px: px), !Task.isCancelled else { return }
            held.image = img; held.id = id; came += 1
        }
    }
}
