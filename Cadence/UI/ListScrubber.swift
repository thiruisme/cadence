// ListScrubber — the strip down the side of a long list. It carries whatever the list is ordered by:
// letters, years, minutes. A thumb put on it takes the list there and pulls it along; where it is shows
// beside the thumb, large enough to read past it. It has no ground of its own: its letters take the colour
// of the letters in whatever row they lie on, and where two rows meet a letter is in both colours.

import SwiftUI
import UIKit

struct ListScrubber: View {
    static let width: CGFloat = 24, reach: CGFloat = 44          // as seen; and as touched
    let marks: [ListMark]
    let total: Int                                  // items in the list
    let inks: Palette
    let reach: ListReach
    let on: (Int) -> (RGB, Track?)                  // the colour of the letters in a row, and the song whose cover would still change it
    let go: (Int) -> Void                           // bring this item to the top
    @State private var held: (mark: Int, y: CGFloat)?
    @State private var item = -1
    @GestureState private var touched = false       // goes back by itself even when the system takes the finger away, of which `onEnded` hears nothing

    var body: some View {
        GeometryReader { geo in
            let n = marks.count, long = marks.contains { $0.label.count > 2 }, slot = max(1, min(long ? 46 : 38, geo.size.height / CGFloat(n))), high = slot * CGFloat(n), top = (geo.size.height - high) / 2
            let every = max(1, Int(((long ? 34 : 15) / slot).rounded(.up)))
            let pale = inks.pale, ink = inks.ink
            ZStack(alignment: .topTrailing) {
                // Where there is no room for every name, some are left out, and nothing stands in for them.
                Letters(column: Column(names: marks.indices.map { $0 % every == 0 ? marks[$0].label : "" }, slot: slot, long: long), reach: reach, on: on)
                    .frame(width: Self.width, height: high).offset(y: top)
                if let held, marks.indices.contains(held.mark) {
                    Column.name(marks[held.mark].label, long).foregroundStyle(ink)
                        .frame(width: Self.width, height: long ? slot : max(22, min(slot, 28))).background(pale)
                        .frame(height: slot).offset(y: top + slot * CGFloat(held.mark))
                }

                if let held, marks.indices.contains(held.mark) {          // the list may have become shorter under the thumb
                    let m = marks[held.mark]
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.title).font(.tall(76)).lineLimit(1).fixedSize()
                        Text(m.tail).font(.note(16))
                    }
                    .padding(EdgeInsets(top: 6, leading: 18, bottom: 14, trailing: 22))
                    .foregroundStyle(ink).background(pale)
                    .fixedSize()
                    .offset(x: -Self.width - 20, y: min(geo.size.height - 124, max(-60, held.y - 62)))
                    .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topTrailing)          // the flag is wider than the strip, and hangs out to the left
            .contentShape(Band(from: top - 22, high: high + 44))          // above and below the letters a finger means the list
            .gesture(DragGesture(minimumDistance: 0).updating($touched) { _, on, _ in on = true }.onChanged { g in
                let x = min(CGFloat(n) - 0.001, max(0, (g.location.y - top) / slot)), i = Int(x)
                let first = marks[i].first, next = i + 1 < n ? marks[i + 1].first : total
                if held?.mark != i { Haptics.shared.play(.tick) }
                held = (i, g.location.y)
                // Within a letter the thumb goes through its names; the first half of the way is the letter itself.
                let f = max(0, Double(x - CGFloat(i)) * 1.6 - 0.6), want = slot > 12 ? first + Int(f * Double(max(0, next - first - 1))) : first
                if want != item { item = want; go(want) }
            })
            .onChange(of: touched) { _, on in if !on { held = nil; item = -1 } }
        }
        .frame(width: Self.reach)
        .accessibilityElement()
        .accessibilityLabel("Jump to")
        .accessibilityValue(marks.last { $0.first <= max(0, item) }?.title ?? "")
        .accessibilityAdjustableAction { d in
            let i = min(marks.count - 1, max(0, (marks.lastIndex { $0.first <= max(0, item) } ?? 0) + (d == .increment ? 1 : -1)))
            item = marks[i].first; go(item)
        }
    }

    /// The names one under another, each in its place.
    private struct Column: View, Equatable {
        let names: [String], slot: CGFloat, long: Bool
        static func name(_ s: String, _ long: Bool) -> some View { Text(s).font(.tall(17)).fixedSize().rotationEffect(.degrees(long && s.count > 1 ? -90 : 0)) }
        var body: some View {
            VStack(spacing: 0) { ForEach(names.indices, id: \.self) { Self.name(names[$0], long).frame(width: ListScrubber.width, height: slot) } }
        }
    }

    /// The names cut out of bands of colour, one to each row there is on the screen. The bands go with the list, in the same frame.
    private struct Letters: UIViewRepresentable {
        let column: Column
        let reach: ListReach
        let on: (Int) -> (RGB, Track?)
        func makeUIView(context: Context) -> Bands { Bands() }
        func updateUIView(_ v: Bands, context: Context) {
            v.on = on; v.reach = reach
            if v.column != column {
                v.column = column
                let r = ImageRenderer(content: column); r.scale = context.environment.displayScale
                v.cut = r.cgImage
            }
            v.setNeedsLayout()
        }

        final class Bands: UIView {
            var column: Column?
            var on: (Int) -> (RGB, Track?) = { _ in (RGB(1, 1, 1), nil) }
            weak var reach: ListReach?
            var cut: CGImage? { didSet { stencil.contents = cut } }
            private let stencil = CALayer()
            private var bands: [CALayer] = []
            private weak var list: UICollectionView?
            private var watch: NSKeyValueObservation?
            private var asked: Set<String> = []

            override init(frame: CGRect) {
                super.init(frame: frame)
                isUserInteractionEnabled = false
                layer.mask = stencil
            }
            required init?(coder: NSCoder) { fatalError() }

            override func layoutSubviews() {
                super.layoutSubviews()
                if list == nil || list !== reach?.list {
                    list = reach?.list
                    watch = list?.observe(\.contentOffset) { [weak self] _, _ in MainActor.assumeIsolated { self?.setNeedsLayout() } }
                    if list == nil { Task { [weak self] in try? await Task.sleep(for: .milliseconds(50)); if let self, self.window != nil { self.setNeedsLayout() } } }          // its head has not come up yet
                }
                CATransaction.begin(); CATransaction.setDisableActions(true)
                defer { CATransaction.commit() }
                stencil.frame = bounds
                var n = 0
                func band(_ r: CGRect, _ c: RGB) {
                    if n == bands.count { let l = CALayer(); layer.addSublayer(l); bands.append(l) }
                    bands[n].frame = r; bands[n].backgroundColor = UIColor(c.color).cgColor; bands[n].isHidden = false
                    n += 1
                }
                if let list {
                    list.layoutIfNeeded()                  // the rows of this frame, and not those of the last
                    for at in list.indexPathsForVisibleItems {
                        guard let cell = list.cellForItem(at: at) else { continue }
                        let r = convert(cell.frame, from: list)
                        guard r.maxY > 0, r.minY < bounds.maxY else { continue }
                        let (c, waits) = on(at.item)
                        band(CGRect(x: 0, y: r.minY, width: bounds.width, height: r.height), c)
                        if let waits, asked.insert(waits.artKey).inserted { Task { [weak self] in _ = await ArtStore.shared.palette(waits); self?.setNeedsLayout() } }
                    }
                }
                for l in bands[n...] { l.isHidden = true }
            }
        }
    }

    private struct Band: Shape {
        let from: CGFloat, high: CGFloat
        func path(in r: CGRect) -> Path { Path(CGRect(x: r.minX, y: r.minY + from, width: r.width, height: high)) }
    }
}
