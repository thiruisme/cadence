// The equaliser: eight bars, and one stroke across them draws the whole curve. Under them the ready ones, and off.

import SwiftUI

struct EqualiserPanel: View {
    let foot: CGFloat
    private let tone = Equaliser.shared
    private let panels = Panels.shared

    var body: some View {
        let p = AppModel.shared.chrome, top = p.poster[0]
        VStack(spacing: 0) {
            PosterText(text: "Equaliser", most: 1, lean: 0.4).fill(p.over(top).color)
                .padding(EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)).frame(maxWidth: .infinity).frame(height: 104).background(top.color).contentShape(.rect)
                .gesture(PanelHost.pull)
                .accessibilityElement().accessibilityLabel("Equaliser").accessibilityAddTraits(.isHeader)
            Curve(inks: p)
            ForEach(0..<2, id: \.self) { r in
                HStack(spacing: 0) {
                    ForEach(0..<3, id: \.self) { c in
                        let i = r * 3 + c - 1, on = i < 0 ? !tone.on : tone.on && tone.curve == i, ground = p.poster[on ? 3 : 4]
                        Slab(title: i < 0 ? "Off" : Equaliser.curves[i].name, ground: ground, type: p.over(ground), foot: r == 1 ? foot : 0) {
                            withAnimation(.snappy(duration: 0.16)) { if i < 0 { tone.turn(false) } else { tone.set(Equaliser.curves[i].bands) } }
                            Haptics.shared.play(.tick)
                        }
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
        }
    }

    private struct Curve: View {
        let inks: Palette
        private let tone = Equaliser.shared
        @State private var last: (band: Int, value: Int)?
        private static let high: CGFloat = 232, name: CGFloat = 34

        var body: some View {
            let n = Equaliser.pitches.count, most = Equaliser.most, on = tone.on
            GeometryReader { geo in
                let wide = geo.size.width / CGFloat(n), step = (Self.high - 12) / CGFloat(most * 2)
                HStack(spacing: 0) {
                    ForEach(0..<n, id: \.self) { i in
                        let v = tone.bands[i], ground = inks.poster[4]
                        VStack(spacing: 0) {
                            ZStack {
                                Rectangle().fill(i % 2 == 0 ? ground.color : inks.ink)
                                // From the middle up or down; at nought a line is left of it to take hold of.
                                Rectangle().fill((on ? inks.poster[i % 2 == 0 ? 3 : 0] : inks.poster[3]).color.opacity(on ? 1 : 0.3))
                                    .frame(height: max(6, CGFloat(abs(v)) * step + 3)).offset(y: -CGFloat(v) * step / 2)
                            }
                            .frame(height: Self.high)
                            Text(Equaliser.names[i]).font(.tall(17)).foregroundStyle(inks.pale.opacity(on ? 1 : 0.5)).lineLimit(1).fixedSize().frame(maxWidth: .infinity).frame(height: Self.name).background(i % 2 == 0 ? ground.color : inks.ink)
                        }
                        .accessibilityElement(children: .ignore).accessibilityLabel(Equaliser.names[i] + " hertz").accessibilityValue("\(v) decibels")
                        .accessibilityAdjustableAction { d in var b = tone.bands; b[i] = max(-most, min(most, v + (d == .increment ? 2 : -2))); tone.set(b) }
                    }
                }
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    let i = max(0, min(n - 1, Int(g.location.x / wide)))
                    var v = max(-most, min(most, Int(((Self.high / 2 - g.location.y) / step).rounded())))
                    if abs(v) == 1 { v = 0 }                              // nought is easy to find
                    guard last?.band != i || last?.value != v else { return }
                    var b = tone.bands
                    // A quick stroke leaves bars out between two places it is seen at: they lie on the line between.
                    if let l = last, abs(l.band - i) > 1 { for k in min(l.band, i) + 1..<max(l.band, i) { b[k] = l.value + (v - l.value) * (k - l.band) / (i - l.band) } }
                    b[i] = v; last = (i, v)
                    if b != tone.bands || !on { tone.set(b); Haptics.shared.play(v == 0 ? .tick : .detent) }
                }.onEnded { _ in last = nil })
            }
            .frame(height: Self.high + Self.name)
        }
    }
}
