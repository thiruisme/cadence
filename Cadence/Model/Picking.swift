// Picking — which colours a cover is said to have. Six ways, each after one that is published or in wide use, and the same six as on the
// Mac (Model/Picking there): one is changed in both or in none. All of them look at the same 64 by 64 pixels, are the same every time,
// and are worked out together, once per cover: choosing another is then only a matter of looking it up.

import CoreGraphics
import Foundation

enum Pick: Int, CaseIterable, Sendable {
    case strongest, dominant, focus, edge, vibrant, balanced
    var name: String { ["Strongest", "Dominant", "Focus", "Edge", "Vibrant", "Balanced"][rawValue] }
    var what: String { ["The hue with the most colour in it", "The colour that covers the most", "The colour that draws the eye", "The colour along the border", "The brightest of the common colours", "Common colours, spread round the circle"][rawValue] }
}

enum Picker {
    static let side = 64

    /// The colours found in each of the ways, the leading one first.
    static func all(_ image: CGImage) -> [[RGB]] {
        let n = side
        guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return [] }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let bytes = ctx.data else { return [] }
        return all([UInt8](UnsafeRawBufferPointer(start: bytes, count: n * n * 4)))
    }
    static func all(_ px: [UInt8]) -> [[RGB]] {
        let c = stride(from: 0, to: px.count, by: 4).map { RGB(Double(px[$0]) / 255, Double(px[$0 + 1]) / 255, Double(px[$0 + 2]) / 255) }, lab = c.map(\.lab)
        let groups = means(lab, .init(repeating: 1, count: lab.count), 8)
        let most = dominant(groups)
        // A picture of one colour has nothing that stands out in it, and no border: then it is that colour.
        return [strongest(px), most, focus(lab), edge(lab, groups), vibrant(c), balanced(c)].map { $0.isEmpty ? most : $0 }
    }

    struct Group { var lab: SIMD3<Double>, weight: Double; var chroma: Double { (lab.y * lab.y + lab.z * lab.z).squareRoot() } }
    private static func gap(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { let d = a - b; return (d * d).sum() }
    /// Black, white, or as good as.
    private static func plain(_ g: SIMD3<Double>) -> Bool { let c = (g.y * g.y + g.z * g.z).squareRoot(); return c < 0.022 || g.x < 0.22 && c < 0.045 || g.x > 0.95 && c < 0.035 }

    /// Lloyd's k-means in OKLab. It starts from the middle and then each time from the point that is worst served (weighted), so there is no
    /// chance in it. Groups that ended up looking the same are made one.
    static func means(_ p: [SIMD3<Double>], _ w: [Double], _ k: Int) -> [Group] {
        let all = w.reduce(0, +); guard all > 0 else { return [] }
        var mid = [zip(p, w).reduce(SIMD3<Double>()) { $0 + $1.0 * $1.1 } / all]
        var far = p.map { gap($0, mid[0]) }
        while mid.count < k + 1 {
            guard let i = p.indices.max(by: { far[$0] * w[$0].squareRoot() < far[$1] * w[$1].squareRoot() }), far[i] > 0.0004 else { break }
            mid.append(p[i]); for j in p.indices { far[j] = min(far[j], gap(p[j], p[i])) }
        }
        if mid.count > 1 { mid.removeFirst() }
        var sum = [SIMD3<Double>](repeating: .zero, count: mid.count), n = [Double](repeating: 0, count: mid.count)
        for _ in 0..<14 {
            for i in mid.indices { sum[i] = .zero; n[i] = 0 }
            for j in p.indices where w[j] > 0 { var b = 0, d = Double.infinity; for i in mid.indices { let x = gap(p[j], mid[i]); if x < d { d = x; b = i } }; sum[b] += p[j] * w[j]; n[b] += w[j] }
            var moved = 0.0
            for i in mid.indices where n[i] > 0 { let m = sum[i] / n[i]; moved = max(moved, gap(m, mid[i])); mid[i] = m }
            if moved < 0.000004 { break }
        }
        var g = mid.indices.filter { n[$0] > 0 }.map { Group(lab: mid[$0], weight: n[$0] / all) }.sorted { $0.weight > $1.weight }, i = 0
        while i < g.count { var j = i + 1; while j < g.count { if gap(g[i].lab, g[j].lab) < 0.0049 { let s = g[i].weight + g[j].weight; g[i].lab = (g[i].lab * g[i].weight + g[j].lab * g[j].weight) / s; g[i].weight = s; g.remove(at: j) } else { j += 1 } }; i += 1 }
        return g.sorted { $0.weight > $1.weight }
    }

    // ---------- The most of it ----------

    /// The largest group. Black, white and grey give way to a colour that covers at least three tenths as much (the rule of Panic's ColorArt).
    private static func dominant(_ g: [Group]) -> [RGB] { led(g) { $0.weight } }
    private static func led(_ g: [Group], _ worth: (Group) -> Double) -> [RGB] {
        var g = g.sorted { worth($0) > worth($1) }; guard let f = g.first else { return [] }
        if plain(f.lab), let i = g.firstIndex(where: { !plain($0.lab) }), worth(g[i]) > worth(f) * 0.3 { g.insert(g.remove(at: i), at: 0) }
        return g.filter { $0.weight > 0.012 }.prefix(5).map { RGB(lab: $0.lab) }
    }

    // ---------- What draws the eye ----------

    /// Lin and Hanrahan (2013) found that people choose the colours that serve the salient parts of a picture, far more than those that cover much of it.
    /// What is salient is worked out after Cheng and others (2011): a colour stands out by how far it is from all others, each counted by its
    /// area, and more so towards the middle. The pixels are then grouped by that weight.
    private static func focus(_ lab: [SIMD3<Double>]) -> [RGB] {
        let g = means(lab, .init(repeating: 1, count: lab.count), 14), n = Double(side)
        let out = g.map { a in g.reduce(0) { $0 + $1.weight * gap(a.lab, $1.lab).squareRoot() } }, most = max(0.001, out.max() ?? 1)
        var w = [Double](repeating: 0, count: lab.count)
        for i in lab.indices {
            let x = (Double(i % side) + 0.5) / n - 0.5, y = (Double(i / side) + 0.5) / n - 0.5, near = exp(-(x * x + y * y) / 0.11)
            let j = g.indices.min { gap(lab[i], g[$0].lab) < gap(lab[i], g[$1].lab) }!, c = (lab[i].y * lab[i].y + lab[i].z * lab[i].z).squareRoot()
            w[i] = pow(out[j] / most, 1.6) * (0.15 + 0.85 * near) * (0.12 + min(1, c / 0.13))          // a colour is looked at before a grey
        }
        return led(means(lab, w, 7)) { $0.weight }
    }

    // ---------- Along the border ----------

    /// As iTunes 11 did it, after Panic's ColorArt: the colour that is found most along the edge, then those that stand off it and off one another.
    /// All four sides count here and not only the left; a plain frame round the picture, or bars at two of its sides, are passed over.
    private static func edge(_ lab: [SIMD3<Double>], _ g: [Group]) -> [RGB] {
        // Each side goes in as long as its line is one plain colour, but not past a third of the picture.
        var x0 = 0, x1 = side - 1, y0 = 0, y1 = side - 1
        func bare(_ l: [Int]) -> Bool { let m = l.reduce(SIMD3<Double>()) { $0 + lab[$1] } / Double(l.count); return plain(m) && l.filter { gap(lab[$0], m) < 0.0016 }.count > l.count * 9 / 10 }
        for _ in 0..<side / 3 {
            if bare((x0...x1).map { y0 * side + $0 }) { y0 += 1 }; if bare((x0...x1).map { y1 * side + $0 }) { y1 -= 1 }
            if bare((y0...y1).map { $0 * side + x0 }) { x0 += 1 }; if bare((y0...y1).map { $0 * side + x1 }) { x1 -= 1 }
        }
        if x0 >= side / 3 || y0 >= side / 3 || side - 1 - x1 >= side / 3 || side - 1 - y1 >= side / 3 { (x0, x1, y0, y1) = (0, side - 1, 0, side - 1) }          // no frame but a plain ground
        else { x0 = min(x0 + (x0 > 0 ? 1 : 0), side / 3); y0 = min(y0 + (y0 > 0 ? 1 : 0), side / 3); x1 -= x1 < side - 1 ? 1 : 0; y1 -= y1 < side - 1 ? 1 : 0 }          // and the blurred line next to it
        var r: [Int] = []
        for k in 0...1 {
            for x in x0...x1 { r.append((y0 + k) * side + x); r.append((y1 - k) * side + x) }
            for y in y0...y1 { r.append(y * side + x0 + k); r.append(y * side + x1 - k) }
        }
        let m = means(r.map { lab[$0] }, .init(repeating: 1, count: r.count), 6), base = led(m) { $0.weight }
        guard let b = base.first else { return [] }
        var l = [b]
        func far(_ a: RGB, _ b: RGB) -> Bool { abs(a.r - b.r) > 0.25 || abs(a.g - b.g) > 0.25 || abs(a.b - b.b) > 0.25 }
        for i in g { let x = RGB(lab: i.lab); if l.count < 5, x.contrast(b) > 1.6, l.allSatisfy({ far($0, x) }) { l.append(x) } }
        return l
    }

    // ---------- As Android does ----------

    /// Android's Palette: sixteen boxes by median cut, and of these the best for each of its targets, by how strong they are (0.24), how light (0.52) and
    /// how much of them there is (0.24). Its numbers.
    private static func vibrant(_ c: [RGB]) -> [RGB] {
        func hsl(_ c: RGB) -> (s: Double, l: Double) { let a = max(c.r, c.g, c.b), b = min(c.r, c.g, c.b), l = (a + b) / 2; return (a == b ? 0 : (a - b) / (1 - abs(2 * l - 1)), l) }
        var bins: [Int: (c: RGB, n: Double)] = [:]
        for x in c { let k = Int(x.r * 31) << 10 | Int(x.g * 31) << 5 | Int(x.b * 31), o = bins[k] ?? (RGB(0, 0, 0), 0); bins[k] = (RGB(o.c.r + x.r, o.c.g + x.g, o.c.b + x.b), o.n + 1) }
        let l = bins.sorted { $0.key < $1.key }.map { (c: RGB($0.value.c.r / $0.value.n, $0.value.c.g / $0.value.n, $0.value.c.b / $0.value.n), n: $0.value.n) }.filter { let v = hsl($0.c).l; return v > 0.05 && v < 0.95 }
        guard !l.isEmpty else { return dominant([Group(lab: mean(c), weight: 1)]) }
        typealias Box = [(c: RGB, n: Double)]
        let parts: [KeyPath<RGB, Double>] = [\.r, \.g, \.b]
        func wide(_ b: Box, _ p: KeyPath<RGB, Double>) -> Double { var lo = 1.0, hi = 0.0; for x in b { let v = x.c[keyPath: p]; lo = min(lo, v); hi = max(hi, v) }; return max(0, hi - lo) }
        func room(_ b: Box) -> Double { var v = 1.0; for p in parts { v *= 1.0 / 31 + wide(b, p) }; return v }
        var boxes: [Box] = [l]
        while boxes.count < 16 {
            guard let i = boxes.indices.filter({ boxes[$0].count > 1 }).max(by: { room(boxes[$0]) < room(boxes[$1]) }) else { break }
            let box = boxes[i], k = parts.max { wide(box, $0) < wide(box, $1) }!, b = box.sorted { $0.c[keyPath: k] < $1.c[keyPath: k] }, half = b.reduce(0) { $0 + $1.n } / 2
            var s = 0.0, at = 1; for (j, x) in b.enumerated() { s += x.n; if s >= half { at = min(b.count - 1, max(1, j)); break } }
            boxes[i] = Array(b[..<at]); boxes.append(Array(b[at...]))
        }
        let sw: Box = boxes.map { b in
            var r = 0.0, g = 0.0, u = 0.0, n = 0.0
            for x in b { r += x.c.r * x.n; g += x.c.g * x.n; u += x.c.b * x.n; n += x.n }
            return (c: RGB(r / n, g / n, u / n), n: n)
        }
        let top = sw.map(\.n).max() ?? 1
        var used = Set<Int>(), out: [RGB] = []
        // vibrant, light vibrant, dark vibrant, muted, light muted, dark muted: saturation from, at, to; lightness from, at, to
        let targets: [(Double, Double, Double, Double, Double, Double)] = [(0.35, 1.0, 1.0, 0.3, 0.5, 0.7), (0.35, 1.0, 1.0, 0.55, 0.74, 1.0), (0.35, 1.0, 1.0, 0.0, 0.26, 0.45), (0.0, 0.3, 0.4, 0.3, 0.5, 0.7), (0.0, 0.3, 0.4, 0.55, 0.74, 1.0), (0.0, 0.3, 0.4, 0.0, 0.26, 0.45)]
        for t in targets {
            let fit = sw.indices.filter { i in let v = hsl(sw[i].c); return !used.contains(i) && v.s >= t.0 && v.s <= t.2 && v.l >= t.3 && v.l <= t.5 }
            func score(_ i: Int) -> Double {
                let v = hsl(sw[i].c), strong = 1 - abs(v.s - t.1), light = 1 - abs(v.l - t.4), much = sw[i].n / top
                return 0.24 * strong + 0.52 * light + 0.24 * much
            }
            if let i = fit.max(by: { score($0) < score($1) }) { used.insert(i); out.append(sw[i].c) }
        }
        return out.isEmpty ? [RGB(lab: mean(c))] : Array(out.prefix(5))
    }
    private static func mean(_ c: [RGB]) -> SIMD3<Double> { c.reduce(SIMD3<Double>()) { $0 + $1.lab } / Double(max(1, c.count)) }

    // ---------- As Google's Material does ----------

    /// The score of Material's colour utilities: how common the hue and its neighbours are (0.7 per cent of the picture), and how near the chroma is to 48
    /// (0.1 below, 0.3 above); then the best ones that are as far apart round the circle as can be. Hue and chroma are CIELAB's here, not HCT's.
    private static func balanced(_ c: [RGB]) -> [RGB] {
        var bins: [Int: (c: RGB, n: Double)] = [:]
        for x in c { let k = Int(x.r * 15) << 8 | Int(x.g * 15) << 4 | Int(x.b * 15), o = bins[k] ?? (RGB(0, 0, 0), 0); bins[k] = (RGB(o.c.r + x.r, o.c.g + x.g, o.c.b + x.b), o.n + 1) }
        let l = bins.sorted { $0.key < $1.key }.map { (RGB($0.value.c.r / $0.value.n, $0.value.c.g / $0.value.n, $0.value.c.b / $0.value.n), $0.value.n) }
        typealias Tone = (c: RGB, n: Double, h: Double, k: Double)
        let g: [Tone] = means(l.map(\.0.lab), l.map(\.1), 40).map { x in let c = RGB(lab: x.lab), v = cie(c); return (c, x.weight, v.h, v.c) }
        var near = [Double](repeating: 0, count: 360)
        for x in g { for i in -14...15 { near[(Int(x.h) + i + 720) % 360] += x.n } }
        var s: [(Tone, Double)] = []
        for x in g {
            let common = near[Int(x.h) % 360], strong: Double = (x.k - 48) * (x.k < 48 ? 0.1 : 0.3)
            if x.k >= 5, common > 0.01 { s.append((x, common * 70 + strong)) }
        }
        s.sort { $0.1 > $1.1 }
        guard !s.isEmpty else { return dominant(means(c.map(\.lab), .init(repeating: 1, count: c.count), 5)) }
        var out: [Tone] = []
        for d in stride(from: 90.0, through: 15, by: -1) {
            out = []; for (x, _) in s where out.allSatisfy({ let v = abs($0.h - x.h); return min(v, 360 - v) >= d }) { out.append(x); if out.count == 4 { break } }
            if out.count == 4 { break }
        }
        return out.map(\.c)
    }
    private static func cie(_ c: RGB) -> (h: Double, c: Double) {
        let v = c.linear, r = Double(v.x), g = Double(v.y), b = Double(v.z)
        func f(_ t: Double) -> Double { t > 0.008856 ? cbrt(t) : 7.787 * t + 16.0 / 116 }
        let x = f((0.4124 * r + 0.3576 * g + 0.1805 * b) / 0.95047), y = f(0.2126 * r + 0.7152 * g + 0.0722 * b), z = f((0.0193 * r + 0.1192 * g + 0.9505 * b) / 1.08883)
        let p = 500 * (x - y), q = 200 * (y - z), h = atan2(q, p) * 180 / .pi
        return (h < 0 ? h + 360 : h, (p * p + q * q).squareRoot())
    }

    // ---------- The strongest hue: Cadence's own ----------

    /// What counts is how much colour there is, not how much room it takes: a small strong green goes before a wall of beige. Faint or dark
    /// covers have a hue too; only one that is grey through and through has none.
    private static func strongest(_ px: [UInt8]) -> [RGB] {
        let bins = 36, n = px.count / 4
        var sum = 0.0, light = 0.0                                        // how much colour there is, all in all
        for i in stride(from: 0, to: px.count, by: 4) { sum += Double(max(px[i], px[i + 1], px[i + 2]) - min(px[i], px[i + 1], px[i + 2])) / 255 / Double(n); light += Double(Int(px[i]) + Int(px[i + 1]) + Int(px[i + 2])) / 765 / Double(n) }
        guard sum > 0.012 else { let v = light > 0.35 ? max(0.6, light) : max(0.18, light); return [RGB(v, v, v), RGB(1 - v, 1 - v, 1 - v)] }
        typealias Bin = (w: Double, k: Double, r: Double, g: Double, b: Double)
        var hues = [Bin](repeating: (0, 0, 0, 0, 0), count: bins)          // w: how much of the hue there is; r, g, b by k, which goes by its strongest places
        for i in stride(from: 0, to: px.count, by: 4) {
            let r = Double(px[i]) / 255, g = Double(px[i + 1]) / 255, b = Double(px[i + 2]) / 255, hi = max(r, g, b), d = hi - min(r, g, b)
            guard hi > 0.12, d > 0.03 else { continue }                    // darker or greyer than that it is what the JPEG left there
            let hue = RGB(r, g, b).hsb.h * 6
            // On a cover with little colour a dull blue is the light of dusk and rain, on the road and in every shadow, and not the
            // colour of anything there: the eye leaves it out.
            let dusk = sum < 0.06 && hue > 2.9 && hue < 4.2 && d / hi < 0.7 ? 0.05 : 1
            let bin = min(bins - 1, Int(hue / 6 * Double(bins))), w = dusk * d * (d / hi).squareRoot() * (0.2126 * r + 0.7152 * g + 0.0722 * b + 0.02), k = w * d
            hues[bin].w += w; hues[bin].k += k; hues[bin].r += r * k; hues[bin].g += g * k; hues[bin].b += b * k
        }
        /// A hue with its neighbours: the borders between the bins are nobody's.
        let all: [Bin] = (0..<bins).map { i in
            [-2, -1, 0, 1, 2].reduce(into: (0, 0, 0, 0, 0) as Bin) { s, o in
                let x = hues[(i + o + bins) % bins], m = [1, 0.7, 0.35][abs(o)]
                s.w += x.w * m; s.k += x.k * m; s.r += x.r * m; s.g += x.g * m; s.b += x.b * m
            }
        }
        func away(_ a: Int, _ b: Int) -> Int { min(abs(a - b), bins - abs(a - b)) }
        let order = all.indices.filter { all[$0].k > 0 }.sorted { all[$0].w > all[$1].w }
        guard let first = order.first else { return [RGB(light, light, light)] }
        var taken = [first]
        // One well away from it, even if there is little: the eye finds the yellow of a few clouds in a blue sky.
        if let s = order.first(where: { all[$0].w > all[first].w * 0.07 && away($0, first) >= 8 }) ?? order.first(where: { all[$0].w > all[first].w * 0.018 && away($0, first) >= 6 }) { taken.append(s) }
        for o in order where all[o].w > all[first].w * 0.05 && taken.count < 5 && taken.allSatisfy({ away(o, $0) >= 4 }) { taken.append(o) }
        return taken.map { let x = all[$0]; return RGB(x.r / x.k, x.g / x.k, x.b / x.k) }
    }
}
