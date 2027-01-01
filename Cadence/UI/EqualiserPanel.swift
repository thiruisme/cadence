// Crescendo's panel. At the top, by name, what is worn and what it is to sound like instead. Under it one's own curve: one solid shape
// with a few points in its edge. A finger anywhere on it takes the nearest point along: up and down is how much, sideways where.

import SwiftUI
import UniformTypeIdentifiers

struct CrescendoPanel: View {
    let above: CGFloat, foot: CGFloat, high: CGFloat
    private let sound = Sound.shared
    private enum Side { case graph, choose(Sound.Place), type(Field) }
    enum Field { case pitch, gain, width, name }
    @State private var side = Side.graph
    @State private var held = 0                              // the point the numbers are about
    private static let move = Animation.easeOut(duration: 0.2)

    var body: some View {
        let p = AppModel.shared.chrome
        switch side {
        case .graph: front(p)
        case .choose(let x): CurveChoice(place: x, inks: p, above: above, foot: foot, high: high) { side = .graph }
        case .type(let f): TypeIn(title: title(f), text: value(f), number: f != .name, inks: p, above: above, foot: foot, high: high) { if let t = $0 { take(f, t) }; side = .graph }
        }
    }

    private var bands: [Band] { sound.own.bands }
    private var at: Int { min(held, max(0, bands.count - 1)) }
    private var band: Band? { bands.isEmpty ? nil : bands[at] }

    private func front(_ p: Palette) -> some View {
        let top = p.poster[0]
        return VStack(spacing: 0) {
            HStack(spacing: 14) {
                PosterText(text: "Crescendo", most: 1, lean: 0.4).fill(p.over(top).color)
                    .accessibilityElement().accessibilityLabel("Crescendo").accessibilityAddTraits(.isHeader)
                Button { sound.turn(!sound.on); Haptics.shared.play(.tick) } label: { Toggle(on: sound.on, type: p.over(top), ground: top).frame(height: 80).contentShape(.rect) }
                    .buttonStyle(Pressed()).accessibilityLabel("Crescendo").accessibilityValue(sound.on ? "On" : "Off").accessibilityAddTraits(.isToggle)
            }
            .padding(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: AppModel.shared.wide ? 16 : max(16, AppModel.shared.clear.trailing))).frame(height: 92).background(top.color).contentShape(.rect)
            .modifier(PutAway())
            line("Headphones", sound.worn.name, p) { side = .choose(.worn) }
            line("Sound like", sound.likeName, p) { side = .choose(.like) }
            choices(p)
            Hill(bands: bands, live: sound.on, held: $held, inks: p).frame(height: max(180, min(268, high + above - 468)))          // on a low screen the head stays clear of the top
            HStack(spacing: 0) {
                Dial(name: "Frequency", value: value(.pitch), unit: "Hz", step: 7, type: p.poster[3]) { n, h in change(h) { $0.pitch = Self.round(Self.within(Band.pitches, $0.pitch * pow(2, Double(n) / 24))) } } tap: { side = .type(.pitch) }
                Dial(name: "Gain", value: value(.gain), unit: "dB", step: 4, type: p.poster[3]) { n, h in change(h) { $0.gain = Self.within(Band.gains, ($0.gain * 10 + Double(n)).rounded() / 10) } } tap: { side = .type(.gain) }
                Dial(name: "Width", value: value(.width), unit: "oct", step: 6, type: p.poster[3]) { n, h in change(h) { $0.q = Self.q(Self.width($0.q) * pow(1.04, Double(n))) } } tap: { side = .type(.width) }
            }
            HStack(spacing: 0) {
                small("minus", "Take the point out", p, bands.count <= 1) { let i = at; sound.edit { $0.remove(at: i) }; held = max(0, i - 1) }
                Text("\(bands.count) BANDS").font(.tall(24)).monospacedDigit().foregroundStyle(p.pale).fixedSize()
                small("plus", "Add a point", p, bands.count >= 31, act: add)
                Spacer(minLength: 0)
                Image(systemName: "arrow.uturn.backward").font(.system(size: 18, weight: .black)).foregroundStyle(p.pale.opacity(sound.canUndo ? 1 : 0.3)).frame(width: 60, height: 56).contentShape(.rect)
                    .onTapGesture { turnBack(sound.canUndo) { sound.undo() } }
                    .onLongPressGesture(minimumDuration: 0.4) { turnBack(sound.canRedo) { sound.redo() } }
                    .accessibilityElement().accessibilityLabel("Undo").accessibilityAddTraits(.isButton).accessibilityAction { turnBack(sound.canUndo) { sound.undo() } }
                    .accessibilityAction(named: "Redo") { turnBack(sound.canRedo) { sound.redo() } }
                word("Done", p) { Panels.shared.close() }
            }
            .frame(height: 56).overlay(alignment: .top) { hair(p) }
            .padding(.bottom, foot)
        }
        .background(p.ink)
    }

    private func hair(_ p: Palette) -> some View { Rectangle().fill(p.pale.opacity(0.16)).frame(height: 1).padding(.leading, 16) }

    private func line(_ name: String, _ value: String, _ p: Palette, act: @escaping () -> Void) -> some View {
        Button { act(); Haptics.shared.play(.tick) } label: {
            HStack(spacing: 12) {
                Text(name.uppercased()).foregroundStyle(p.pale).layoutPriority(1)
                Spacer(minLength: 0)
                Text(value.uppercased()).foregroundStyle(p.pale.opacity(0.6)).truncationMode(.tail)
                Image(systemName: "chevron.right").font(.system(size: 15, weight: .black)).foregroundStyle(p.pale.opacity(0.6))
            }
            .font(.tall(25)).lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 16).frame(height: 54).overlay(alignment: .bottom) { hair(p) }.contentShape(.rect)
        }
        .buttonStyle(Pressed()).accessibilityLabel(name).accessibilityValue(value)
    }

    /// The ready ones and one's own, a tap each.
    private func choices(_ p: Palette) -> some View {
        ScrollViewReader { to in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    if let c = sound.custom {
                        chip("Custom", sound.own.edited, p) { sound.choose(c) }.id(Self.custom)
                        if sound.own.edited {
                            Button { side = .type(.name); Haptics.shared.play(.tick) } label: {
                                HStack(spacing: 7) { Image(systemName: "plus").font(.system(size: 14, weight: .black)); Text("SAVE AS PRESET").font(.tall(25)) }
                                    .foregroundStyle(p.over(p.poster[0]).color).padding(.horizontal, 12).frame(height: 36).background(p.poster[0].color, ignoresSafeAreaEdges: []).frame(height: 60).contentShape(.rect)
                            }
                            .buttonStyle(Pressed()).accessibilityLabel("Save as preset")
                        }
                    }
                    ForEach(sound.all) { c in
                        chip(c.name, sound.isOn(c), p) { sound.choose(c) }.id(c.name)
                        if sound.isOn(c), sound.saved.contains(where: { $0.name == c.name }) {
                            Button { withAnimation(Self.move) { sound.forget(c) }; Haptics.shared.play(.tick) } label: { Image(systemName: "trash.fill").font(.system(size: 16, weight: .black)).foregroundStyle(p.ink).frame(width: 40, height: 36).background(p.pale, ignoresSafeAreaEdges: []).padding(.leading, 2).frame(height: 60).contentShape(.rect) }
                                .buttonStyle(Pressed()).accessibilityLabel("Delete \(c.name)")
                        }
                    }
                }
            }
            .contentMargins(.horizontal, 4, for: .scrollContent).scrollIndicators(.hidden)
            .onAppear { to.scrollTo(chosen, anchor: .center) }
            .onChange(of: chosen) { withAnimation(Self.move) { to.scrollTo(chosen, anchor: chosen == Self.custom ? .leading : .center) } }
        }
    }
    private static let custom = "\u{0}custom"
    private var chosen: String { sound.own.edited ? Self.custom : sound.own.name }
    private func chip(_ name: String, _ on: Bool, _ p: Palette, act: @escaping () -> Void) -> some View {
        Button { withAnimation(Self.move) { act(); held = bands.indices.max { abs(bands[$0].gain) < abs(bands[$1].gain) } ?? 0 }; Haptics.shared.play(.tick) } label: {
            Text(name.uppercased()).font(.tall(25, for: name)).foregroundStyle(on ? p.ink : p.pale).padding(.horizontal, 12).frame(height: 36).background(on ? p.pale : .clear, ignoresSafeAreaEdges: []).frame(height: 60).contentShape(.rect)
        }
        .buttonStyle(Pressed()).accessibilityAddTraits(on ? .isSelected : [])
    }
    private func turnBack(_ can: Bool, act: () -> Void) { guard can else { return }
        let was = bands
        withAnimation(Self.move) { act(); if was.count == bands.count, let i = bands.indices.first(where: { was[$0] != bands[$0] }) { held = i } }
        Haptics.shared.play(.tick) }

    private func small(_ symbol: String, _ label: String, _ p: Palette, _ off: Bool, act: @escaping () -> Void) -> some View {
        Button { withAnimation(Self.move) { act() }; Haptics.shared.play(.tick) } label: { Image(systemName: symbol).font(.system(size: 18, weight: .black)).foregroundStyle(p.pale.opacity(off ? 0.3 : 1)).frame(width: 54, height: 56).contentShape(.rect) }
            .buttonStyle(Pressed(shrink: true)).disabled(off).accessibilityLabel(label)
    }
    private func word(_ title: String, _ p: Palette, act: @escaping () -> Void) -> some View {
        Button { act(); Haptics.shared.play(.tick) } label: { Text(title.uppercased()).font(.tall(25)).foregroundStyle(p.ink).padding(.horizontal, 14).frame(height: 36).background(p.pale, ignoresSafeAreaEdges: []).padding(.trailing, 16).frame(height: 56).contentShape(.rect) }
            .buttonStyle(Pressed())
    }

    // ---------- What is done with a point ----------

    private func change(_ hold: Int? = nil, _ f: (inout Band) -> Void) {
        guard !bands.isEmpty else { return }
        let i = at; var all = bands
        f(&all[i])
        let it = all[i]
        all.sort { $0.pitch < $1.pitch }                      // one that was moved past another changes places with it
        sound.edit(in: hold) { $0 = all }
        held = all.firstIndex(of: it) ?? i
    }
    /// A new one stands in the widest gap there is, on the curve as it is.
    private func add() {
        let ends = [25.0] + bands.map(\.pitch).sorted() + [16_000], gap = zip(ends, ends.dropFirst()).max { $0.1 / $0.0 < $1.1 / $1.0 } ?? (250, 4000)
        let new = Band(pitch: Self.round((gap.0 * gap.1).squareRoot()), q: Self.q(min(2.2, max(0.5, log2(gap.1 / gap.0) / 2))))
        let i = bands.firstIndex { $0.pitch > new.pitch } ?? bands.count
        sound.edit { $0.insert(new, at: i) }
        held = i
    }

    static func within(_ r: ClosedRange<Double>, _ x: Double) -> Double { max(r.lowerBound, min(r.upperBound, x)) }
    static func round(_ f: Double) -> Double { let d = f < 100 ? 10.0 : f < 1000 ? 1 : f < 10_000 ? 0.1 : 0.01; return (f * d).rounded() / d }
    /// How wide a band is, in octaves, and the other way round.
    static func width(_ q: Double) -> Double { 2 * asinh(1 / (2 * q)) / 0.693147 }
    static func q(_ w: Double) -> Double { within(Band.widths, 1 / (2 * sinh(max(0.05, w) * 0.693147 / 2))) }
    private func title(_ f: Field) -> String { switch f { case .pitch: "Frequency"; case .gain: "Gain"; case .width: "Width"; case .name: "Preset" } }
    private func value(_ f: Field) -> String {
        guard f != .name else { return sound.own.name == "Flat" ? "My sound" : "My " + sound.own.name.lowercased() }
        guard let band else { return "" }
        switch f {
        case .pitch: return String(Int(band.pitch.rounded()))
        case .gain: return String(format: abs(band.gain) < 0.05 ? "0" : "%+.1f", band.gain)
        default: return String(format: "%.1f", Self.width(band.q))
        }
    }
    private func take(_ f: Field, _ t: String) {
        if f == .name { sound.keep(as: t); return }
        guard let x = Double(t.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")), x.isFinite else { return }
        switch f {
        case .pitch: change { $0.pitch = Self.within(Band.pitches, x) }
        case .gain: change { $0.gain = Self.within(Band.gains, x) }
        case .width: change { $0.q = Self.q(x) }
        case .name: break
        }
    }

    /// The switch in the head, in the two colours there are.
    private struct Toggle: View {
        let on: Bool, type: RGB, ground: RGB
        var body: some View {
            Rectangle().fill(type.color.opacity(on ? 1 : 0.3)).frame(width: 76, height: 42)
                .overlay(alignment: on ? .trailing : .leading) { Rectangle().fill(on ? ground.color : type.color).frame(width: 34, height: 34).padding(4) }
                .animation(.snappy(duration: 0.14), value: on)
        }
    }
}

/// A number to pull to either side, or to tap and type.
private struct Dial: View {
    let name: String, value: String, unit: String, step: CGFloat, type: RGB
    let turn: (Int, Int?) -> Void, tap: () -> Void
    @State private var hold = 0
    @State private var gone = 0
    @State private var pulled = false
    @GestureState private var touched = false          // goes back by itself when the system takes the finger away, of which `onEnded` hears nothing
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).font(.note(12, .medium)).foregroundStyle(type.color.opacity(0.6))
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.tall(32)).monospacedDigit().contentTransition(.identity)
                Text(unit).font(.note(12, .medium)).opacity(0.6)
            }
            .foregroundStyle(type.color)
        }
        .lineLimit(1).padding(.leading, 16).frame(maxWidth: .infinity, alignment: .leading).frame(height: 68).background(type.color.opacity(pulled ? 0.14 : 0)).contentShape(.rect)
        .onChange(of: touched) { _, on in if !on { pulled = false; gone = 0 } }
        .gesture(DragGesture(minimumDistance: 0).updating($touched) { _, on, _ in on = true }.onChanged { g in
            if !pulled, abs(g.translation.width) > 5 { pulled = true; hold = Sound.shared.hold(); gone = Int(g.translation.width / step) }
            guard pulled else { return }
            let n = Int((g.translation.width / step).rounded())
            if n != gone { turn(n - gone, hold); gone = n; Haptics.shared.play(.detent) }
        }.onEnded { g in
            if !pulled, abs(g.translation.height) < 12 { tap(); Haptics.shared.play(.tick) }
            pulled = false; gone = 0
        })
        .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityValue("\(value) \(unit)").accessibilityAddTraits(.isButton)
        .accessibilityAdjustableAction { turn($0 == .increment ? 2 : -2, nil) }.accessibilityAction { tap() }
    }
}

// ---------- The curve ----------

private struct Hill: View {
    let bands: [Band], live: Bool
    @Binding var held: Int
    let inks: Palette
    @State private var grip: (band: Int, from: Band, db: Double)?
    @State private var pinch: Double?
    @GestureState private var touched = false
    @State private var hold = 0
    private static let most = 15.0, over: CGFloat = 16, under: CGFloat = 52

    private static func x(_ f: Double, _ w: CGFloat) -> CGFloat { log10(f / 20) / 3 * w }
    private static func y(_ db: Double, _ h: CGFloat) -> CGFloat { let half = (h - over - under) / 2; return over + half - CGFloat(max(-most, min(most, db)) / most) * half }

    var body: some View {
        GeometryReader { geo in
            let s = geo.size, n = 120
            ZStack(alignment: .topLeading) {
                Relief(heights: Heights((0...n).map { Double(Self.y(bands.gain(at: 20 * pow(1000, Double($0) / Double(n))), s.height)) }), zero: Self.y(0, s.height), top: Self.y(Self.most, s.height), live: live, inks: inks)
                Rectangle().fill(inks.pale.opacity(0.3)).frame(height: 1).offset(y: Self.y(0, s.height))
                HStack(spacing: 0) { ForEach(["BASS", "VOICE", "TREBLE"], id: \.self) { Text($0).font(.tall(24)).foregroundStyle(inks.over(inks.poster[1]).color.opacity(live ? 1 : 0.6)).frame(maxWidth: .infinity) } }
                    .frame(height: Self.under - 8).offset(y: s.height - Self.under + 8).accessibilityHidden(true)
                ForEach(bands.indices, id: \.self) { i in
                    let on = i == held, side: CGFloat = on ? 26 : bands.count > 12 ? 10 : 16
                    Circle().fill(live ? inks.pale : inks.pale.opacity(0.6)).frame(width: side, height: side)
                        .position(x: max(14, min(s.width - 14, Self.x(bands[i].pitch, s.width))), y: Self.y(bands.gain(at: bands[i].pitch), s.height))
                        .accessibilityElement().accessibilityLabel("\(Int(bands[i].pitch)) hertz").accessibilityValue(String(format: "%.1f decibels", bands[i].gain))
                        .accessibilityAdjustableAction { d in Sound.shared.edit { $0[i].gain = max(-Self.most, min(Self.most, $0[i].gain + (d == .increment ? 1 : -1))) } }
                }
            }
            .frame(width: s.width, height: s.height).contentShape(.rect)
            .onChange(of: touched) { _, on in if !on { grip = nil; pinch = nil } }
            .gesture(DragGesture(minimumDistance: 0).updating($touched) { _, on, _ in on = true }.onChanged { pull($0, s) }.onEnded { _ in grip = nil })
            .simultaneousGesture(MagnifyGesture(minimumScaleDelta: 0.02).onChanged { m in
                guard bands.indices.contains(held) else { return }
                grip = nil
                if pinch == nil { pinch = bands[held].q; hold = Sound.shared.hold() }
                let q = max(Band.widths.lowerBound, min(Band.widths.upperBound, pinch! / Double(m.magnification)))          // fingers apart: wider
                Sound.shared.edit(in: hold) { $0[held].q = q }
            }.onEnded { _ in pinch = nil })
        }
        .clipped()
    }

    /// The nearest point goes with the finger from wherever it was touched, and the edge of the shape with it.
    private func pull(_ g: DragGesture.Value, _ s: CGSize) {
        guard pinch == nil, !bands.isEmpty else { return }
        if grip == nil {
            let i = bands.indices.min { abs(Self.x(bands[$0].pitch, s.width) - g.startLocation.x) < abs(Self.x(bands[$1].pitch, s.width) - g.startLocation.x) }!
            if held != i { held = i; Haptics.shared.play(.tick) }
            grip = (i, bands[i], bands.gain(at: bands[i].pitch)); hold = Sound.shared.hold()
        }
        guard let grip, bands.indices.contains(grip.band) else { return }
        let i = grip.band, was = bands[i], w = g.translation.width, slack: CGFloat = 14          // a pull straight up stays straight
        var all = bands
        let aside = abs(w) < slack ? 0 : w - (w > 0 ? slack : -slack)
        let low = i > 0 ? bands[i - 1].pitch * 1.06 : Band.pitches.lowerBound, top = i < bands.count - 1 ? bands[i + 1].pitch / 1.06 : Band.pitches.upperBound
        all[i].pitch = aside == 0 ? grip.from.pitch : CrescendoPanel.round(max(low, min(max(low, top), grip.from.pitch * pow(1000, Double(aside / s.width)))))
        if abs(g.translation.height) > 3 {
            var to = max(-Self.most, min(Self.most, grip.db - Double(g.translation.height / ((s.height - Self.over - Self.under) / 2)) * Self.most))
            if abs(to) < 0.4 { to = 0 }                               // nought is easy to find
            // The edge is to be where the finger is. The others reach in there too, and a shelf does only half of it at its own pitch.
            for _ in 0..<4 { all[i].gain = max(-Self.most, min(Self.most, all[i].gain + (to - all.gain(at: all[i].pitch)) * (all[i].kind == .bell ? 1 : 1.8))) }
            all[i].gain = (all[i].gain * 10).rounded() / 10
        }
        guard all[i] != was else { return }
        if floor(all[i].gain) != floor(was.gain) || Int(log2(all[i].pitch / 20) * 6) != Int(log2(was.pitch / 20) * 6) { Haptics.shared.play(.detent) }
        Sound.shared.edit(in: hold) { $0 = all }
    }

    /// The heights along the edge, so that one curve can turn into another.
    private struct Heights: VectorArithmetic {
        var v: [Double]
        init(_ x: [Double]) { v = x }
        static var zero: Heights { Heights([]) }
        private static func both(_ a: Heights, _ b: Heights, _ f: (Double, Double) -> Double) -> Heights {
            let n = max(a.v.count, b.v.count)
            return Heights((0..<n).map { f($0 < a.v.count ? a.v[$0] : 0, $0 < b.v.count ? b.v[$0] : 0) })
        }
        static func + (a: Heights, b: Heights) -> Heights { both(a, b, +) }
        static func - (a: Heights, b: Heights) -> Heights { both(a, b, -) }
        mutating func scale(by x: Double) { for i in v.indices { v[i] *= x } }
        var magnitudeSquared: Double { v.reduce(0) { $0 + $1 * $1 } }
    }
    /// The shape and its colours, which go by its edge and so have to move with it.
    private struct Relief: View, @MainActor Animatable {
        var heights: Heights
        let zero: CGFloat, top: CGFloat, live: Bool
        private var base: Tint, deep: Tint, hot: Tint
        init(heights h: Heights, zero z: CGFloat, top t: CGFloat, live l: Bool, inks: Palette) {
            heights = h; zero = z; top = t; live = l; base = Tint(inks.poster[0]); deep = Tint(inks.poster[1]); hot = Tint(inks.poster[2])
        }
        var animatableData: AnimatablePair<Heights, AnimatablePair<Tint.AnimatableData, AnimatablePair<Tint.AnimatableData, Tint.AnimatableData>>> {
            get { .init(heights, .init(base.animatableData, .init(deep.animatableData, hot.animatableData))) }
            set { heights = newValue.first; base.animatableData = newValue.second.first; deep.animatableData = newValue.second.second.first; hot.animatableData = newValue.second.second.second }
        }
        var body: some View {
            GeometryReader { geo in
                Edge(heights: heights).fill(.white)
                    .colorEffect(ShaderLibrary.hill(.float2(geo.size), .float(zero), .float(top), .color(Color(base)), .color(Color(deep)), .color(Color(hot)), .float(live ? 1 : 0.35), .floatArray(heights.v.map(Float.init))))
            }
        }
    }
    private struct Edge: Shape {
        let heights: Heights
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.minX, y: r.maxY))
            for (i, h) in heights.v.enumerated() { p.addLine(to: CGPoint(x: r.minX + r.width * CGFloat(i) / CGFloat(max(1, heights.v.count - 1)), y: CGFloat(h))) }
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.closeSubpath()
            return p
        }
    }
}

// ---------- Choosing a headphone ----------

private struct CurveChoice: View {
    let place: Sound.Place, inks: Palette, above: CGFloat, foot: CGFloat, high: CGFloat
    let done: () -> Void
    private let sound = Sound.shared
    @State private var words = ""
    @State private var found: [Headphone] = []
    @State private var opening = false
    @State private var trouble = false
    @State private var measured: (name: String, what: CurveFile.Found)?
    @FocusState private var typing: Bool

    var body: some View {
        let p = inks, top = p.poster[0]
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button { Haptics.shared.play(.tick); done() } label: { Key(symbol: "chevron.left", inks: p, side: 38, ground: top).frame(width: 56, height: 76).contentShape(.rect) }.buttonStyle(Pressed(shrink: true)).accessibilityLabel("Back")
                PosterText(text: place == .worn ? "Headphones" : "Sound like", most: 1, lean: 0.4).fill(p.over(top).color).padding(.vertical, 14).padding(.trailing, 16)
                    .accessibilityElement().accessibilityLabel(place == .worn ? "Headphones" : "Sound like").accessibilityAddTraits(.isHeader)
            }
            .frame(height: 76).padding(.top, AppModel.shared.wide ? 0 : above).padding(.trailing, AppModel.shared.wide ? 0 : AppModel.shared.clear.trailing).background(top.color)
            .contentShape(.rect).modifier(PutAway())
            HStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .black)).foregroundStyle(p.pale)
                    TextField("", text: $words, prompt: Text("SEARCH").foregroundStyle(p.pale.opacity(0.4))).font(.tall(28)).foregroundStyle(p.pale).tint(p.pale)
                        .autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search).focused($typing).environment(\.colorScheme, .dark).accessibilityLabel("Find headphones")
                    if !words.isEmpty { Button { words = "" } label: { Image(systemName: "xmark").font(.system(size: 15, weight: .black)).foregroundStyle(p.pale).frame(width: 40, height: 58).contentShape(.rect) }.accessibilityLabel("Clear") }
                }
                .padding(.leading, 16).frame(height: 58).background(p.ink)
                Slab(title: trouble ? "No curve" : "File", symbol: trouble ? "xmark" : "folder.fill", ground: p.poster[3], type: p.over(p.poster[3]), high: 58) { typing = false; opening = true; Haptics.shared.play(.tick) }.frame(width: trouble ? 150 : 104).accessibilityLabel(trouble ? "No curve in that file" : "Open a curve from a file")
            }
            if let measured {
                HStack(spacing: 0) { ForEach([true, false], id: \.self) { ear in
                    Slab(title: ear ? "In-ear" : "Over-ear", ground: p.poster[ear ? 1 : 0], type: p.over(p.poster[ear ? 1 : 0])) {
                        let b = CurveFile.bands(measured.what, inEar: ear), h = Headphone(name: measured.name, bands: b, kind: ear ? .ear : .over)
                        take(place == .worn ? h.cancelled : h.imitated)
                    }
                } }
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    if words.isEmpty {
                        if place == .worn { row("None", nil, sound.bare, p) { take(Sound.none) } }
                        else if sound.bare { row("None", nil, sound.plain, p) { take(Sound.balanced) } }
                        else {
                            row(Sound.balanced.name, "Close to Harman", sound.like == Sound.balanced, p) { take(Sound.balanced) }
                            row(Tuning.flat.name, Tuning.flat.note, sound.like.name == Tuning.flat.name, p) { take(Tuning.flat.curve(inEar: sound.worn.inEar ?? true)) }
                        }
                    }
                    if place == .like {
                        let t = Tuning.ready.filter { words.isEmpty || $0.name.localizedCaseInsensitiveContains(words.trimmingCharacters(in: .whitespaces)) }
                        if !t.isEmpty {
                            heading("Built in", p)
                            ForEach(t) { t in row(t.name, t.note, sound.like.name == t.name, p) { take(t.curve(inEar: sound.worn.inEar ?? true)) } }
                        }
                        if !found.isEmpty { heading("Headphones", p) }
                    }
                    ForEach(found) { h in
                        row(h.name, [h.kind == .ear ? "In-ear" : h.kind == .bud ? "Earbud" : h.kind == .over ? "Over-ear" : "", h.by].filter { !$0.isEmpty }.joined(separator: ", "), sound.curve(place).name == h.name, p) { take(place == .worn ? h.cancelled : h.imitated) }
                    }
                    Text("Headphone corrections: AutoEq by Jaakko Pasanen, MIT licence").font(.note(12, .medium)).foregroundStyle(p.pale.opacity(0.6)).frame(maxWidth: .infinity, alignment: .leading).padding(16)
                }
            }
            .scrollIndicators(.hidden).scrollDismissesKeyboard(.immediately).contentMargins(.bottom, foot, for: .scrollContent).background(p.ink)
        }
        .frame(height: AppModel.shared.wide ? min(high, 640) + foot : high + above + foot)
        .background(p.ink)
        .task(id: words) {
            if !words.isEmpty { try? await Task.sleep(for: .milliseconds(60)) }
            guard !Task.isCancelled else { return }
            let f = await Headphones.shared.find(words)
            if !Task.isCancelled { found = f }
        }
        .fileImporter(isPresented: $opening, allowedContentTypes: [.plainText, .commaSeparatedText, .tabSeparatedText, .text]) { if let u = try? $0.get() { open(u) } }
    }

    private func heading(_ name: String, _ p: Palette) -> some View {
        Text(name.uppercased()).font(.tall(22)).foregroundStyle(p.over(p.poster[1]).color).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).frame(height: 40).background(p.shade).accessibilityAddTraits(.isHeader)
    }
    private func take(_ c: SoundCurve) { typing = false; sound.set(place, c); Haptics.shared.play(.land); done() }

    private func row(_ name: String, _ note: String?, _ on: Bool, _ p: Palette, act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(name.uppercased()).font(.tall(25)).foregroundStyle(p.pale).lineLimit(1).minimumScaleFactor(0.6)
                    if let note { Text(note).font(.note(12, .medium)).foregroundStyle(p.pale.opacity(0.6)).lineLimit(1) }
                }
                Spacer(minLength: 0)
                if on { Image(systemName: "checkmark").font(.system(size: 17, weight: .black)).foregroundStyle(p.pale) }
            }
            .padding(.horizontal, 16).frame(height: 56).overlay(alignment: .top) { Rectangle().fill(p.pale.opacity(0.16)).frame(height: 1).padding(.leading, 16) }.contentShape(.rect)
        }
        .buttonStyle(Pressed()).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func open(_ u: URL) {
        measured = nil; trouble = false
        let name = u.deletingPathExtension().lastPathComponent.replacingOccurrences(of: " ParametricEQ", with: "").replacingOccurrences(of: " GraphicEQ", with: "")
        Task {
            guard let (what, b) = await Task.detached(priority: .userInitiated, operation: { Self.read(u) }).value else { trouble = true; Haptics.shared.play(.edge); return }
            if case .measured = what { measured = (name, what); return }
            take(SoundCurve(name: name, bands: b, level: -b.louder))
        }
    }
    nonisolated private static func read(_ u: URL) -> (CurveFile.Found, [Band])? {
        let inside = u.startAccessingSecurityScopedResource(); defer { if inside { u.stopAccessingSecurityScopedResource() } }
        var d: Data?, trouble: NSError?
        // Reading by way of the coordinator fetches what is still in iCloud.
        NSFileCoordinator().coordinate(readingItemAt: u, options: .withoutChanges, error: &trouble) { there in
            if let size = try? there.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 4_000_000 { d = try? Data(contentsOf: there) }
        }
        guard let d, let text = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .utf16) ?? String(data: d, encoding: .isoLatin1), let what = try? CurveFile.read(text) else { return nil }
        if case .measured = what { return (what, []) }
        return (what, CurveFile.bands(what))
    }
}

/// One thing to type, with the keyboard under it.
private struct TypeIn: View {
    let title: String
    @State var text: String
    let number: Bool, inks: Palette, above: CGFloat, foot: CGFloat, high: CGFloat
    let done: (String?) -> Void
    @FocusState private var typing: Bool
    var body: some View {
        let p = inks, top = p.poster[0]
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                Button { done(nil) } label: { Key(symbol: "xmark", inks: p, side: 38, ground: top).frame(width: 56, height: 76).contentShape(.rect) }.accessibilityLabel("Cancel")
                PosterText(text: title, most: 1, lean: 0.4).fill(p.over(top).color).padding(.vertical, 14).padding(.trailing, 16)
            }
            .frame(height: 76).background(top.color)
            HStack(spacing: 0) {
                TextField("", text: $text).font(.tall(36)).foregroundStyle(p.pale).tint(p.pale).keyboardType(number ? .numbersAndPunctuation : .default).autocorrectionDisabled().submitLabel(.done)
                    .focused($typing).onSubmit(save).padding(.horizontal, 16).frame(maxWidth: .infinity).frame(height: 70).background(p.ink).environment(\.colorScheme, .dark).accessibilityLabel(title)
                Slab(title: number ? "Set" : "Save", symbol: "checkmark", ground: p.poster[3], type: p.over(p.poster[3]), high: 70, act: save).frame(width: 128)
            }
        }
        .padding(.bottom, foot)
        .background(alignment: .bottom) { p.ink.frame(height: foot) }
        .onAppear { typing = true; Task { UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil) } }
    }
    private func save() { let t = text.trimmingCharacters(in: .whitespacesAndNewlines); typing = false; done(t.isEmpty ? nil : t) }
}
