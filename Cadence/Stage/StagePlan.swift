// StagePlan — where things are on the poster, for what is drawn on it and for what is laid over it.
//
//   Tall    a phone's: the pattern with the covers, the block with the name, the playing bar.
//   Wide    two pages: the covers on their pattern to the left, the name on its block to the right, and along the foot of both
//           a strip in a third of the cover's shades, where the song runs.
// With the queue out, the wide one is folded up into a tall one on the left page. Between the two it is any mixture of them.

import CoreGraphics

struct StagePlan: Equatable {
    static let labelHigh: Float = 28, peek: Float = 44, margin: Float = 16, foot: Float = 60, credit: Float = 30
    var page: Float                                  // how wide the page is
    var side: Float, first: Float, centre: Float     // the cover: its size, its top, its middle across
    var split: Float, right: Float                   // where the pattern ends, downwards and to the right
    var strip: Float                                 // where the third shade begins; under the screen: there is none
    var label: SIMD4<Float>, title: SIMD4<Float>, print: SIMD4<Float>          // who, the name, the album: x, y, width, height
    var lead: Float                                  // the artist's name stands in the middle of its line (0.5) or at its head (0)
    var signs: Float                                 // where the last of the signs beside it stands
    var middle: Float { first + side / 2 }
    var album: Float { print.y + print.w / 2 }       // the middle of the line under the title: the album, the heart, the number
    var line: Float { label.y + label.w / 2 }
    var device: Float { print.y + print.w + Self.credit / 2 }          // and of the one under that, where there is one: what the sound comes out of
    var cover: CGRect { CGRect(x: CGFloat(centre - side / 2), y: CGFloat(first), width: CGFloat(side), height: CGFloat(side)) }

    /// How far the page is lifted off the queue: the covers leave, and the artist's line comes to rest at the top.
    func lift(_ top: CGFloat) -> CGFloat { CGFloat(label.y) - top - 2 }

    /// `credit`: room for a line under the album's. The name gives way to it.
    init(width: Float, top: Float, bar: Float, strip: Bool = false, credit: Bool = false) {
        let under = credit ? Self.credit : 0
        page = width; right = width
        side = max(60, min(width - 84, (bar - top) * 0.48, bar - top - 268 - under)).rounded()          // in a low window the cover gives way to the name
        first = top - 4 + Self.peek; centre = width / 2
        split = (first + side - 34).rounded()
        self.strip = strip ? bar : 1e5
        print = SIMD4(Self.margin, bar - 8 - Self.foot - under, width - Self.margin * 2, Self.foot)
        label = SIMD4(Self.margin, first + side + Self.peek + 10, width - Self.margin * 2, Self.labelHigh)
        let y = label.y + label.w + 9
        title = SIMD4(Self.margin, y, width - Self.margin * 2, max(40, print.y - 9 - y))
        lead = 0.5; signs = width - 28
    }

    /// `trailing`: what the clock takes on the right, on a phone that has it there.
    init(wide width: Float, height: Float, top: Float, bar: Float, trailing: Float, credit: Bool = false) {
        page = width; strip = bar; split = bar
        let half = (width / 2).rounded(), x = half + 20, room = width - x - 20
        right = half
        side = max(60, min(half - 64, bar - top - Self.peek * 2 - 12)).rounded()
        first = (top + (bar - top - side) / 2).rounded(); centre = half / 2
        label = SIMD4(x, top + 14, room - max(0, trailing - 12) - 100, Self.labelHigh)
        print = SIMD4(x, bar - 10 - Self.foot - (credit ? Self.credit : 0), room, Self.foot)
        let y = max(label.y + label.w + 18, trailing > 0 ? 92 : 0)                        // and it goes under the clock
        title = SIMD4(x, y, room, max(40, print.y - 10 - y))
        lead = 0; signs = width - 28 - max(0, trailing - 12)
    }

    static func mix(_ a: StagePlan, _ b: StagePlan, _ t: Float) -> StagePlan {
        if t <= 0 { return a }; if t >= 1 { return b }
        func m(_ x: Float, _ y: Float) -> Float { x + (y - x) * t }
        func m(_ x: SIMD4<Float>, _ y: SIMD4<Float>) -> SIMD4<Float> { x + (y - x) * t }
        var p = a
        p.page = m(a.page, b.page); p.side = m(a.side, b.side); p.first = m(a.first, b.first); p.centre = m(a.centre, b.centre)
        p.split = m(a.split, b.split); p.right = m(a.right, b.right); p.strip = m(a.strip, b.strip)
        p.label = m(a.label, b.label); p.title = m(a.title, b.title); p.print = m(a.print, b.print); p.lead = m(a.lead, b.lead); p.signs = m(a.signs, b.signs)
        return p
    }
}
