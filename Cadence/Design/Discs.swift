// Discs — where one disc of an album ends and the next begins, told one of two ways:
//   Spine   the edge of a CD case, standing up beside the songs it holds.
//   Band    a poster across the page above them, as the doors of the home page are.
// Only albums that say they have more than one disc are marked, unless the settings ask for it on all of them.

import SwiftUI

/// The songs of one disc, as they follow each other in an album's list.
struct DiscRun: Sendable, Equatable {
    let number: Int, place: Int         // what the files say; and which one it is on the page
    let first: Int, count: Int

    /// An album in its own order. A song that does not say belongs to the first.
    static func runs(_ items: [Node]) -> [DiscRun] {
        var out: [DiscRun] = []
        for (i, x) in items.enumerated() {
            let n = max(1, x.track?.discNo ?? 1)
            if let l = out.last, l.number == n { out[out.count - 1] = DiscRun(number: n, place: l.place, first: l.first, count: l.count + 1) }
            else { out.append(DiscRun(number: n, place: out.count, first: i, count: 1)) }
        }
        return out
    }
    /// Each is printed in the next of the cover's own colours.
    func ground(_ p: Palette) -> RGB { p.poster[[0, 3, 1][place % 3]] }
}

@MainActor @Observable
final class DiscStyle {
    static let shared = DiscStyle()
    var band = UserDefaults.standard.bool(forKey: "discBand") { didSet { UserDefaults.standard.set(band, forKey: "discBand") } }
    var always = UserDefaults.standard.bool(forKey: "discAlways") { didSet { UserDefaults.standard.set(always, forKey: "discAlways") } }
    func marks(_ runs: [DiscRun]) -> Bool { runs.count > 1 || (always && !runs.isEmpty) }
}

struct DiscBand: View {
    static let high: CGFloat = 104
    let disc: DiscRun, name: String, inks: Palette
    var body: some View {
        let g = disc.ground(inks)
        HStack(spacing: 0) {
            PosterText(text: "Disc \(disc.number)", most: 1, lean: 0.5).fill(inks.over(g).color).padding(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 42))
            Group { if AppModel.shared.wide { PatternStrip(look: Look(inks, name: name)) } else { PatternView(look: Look(inks, name: name)) } }.frame(width: 96)
                .overlay(alignment: .leading) { Tally(count: disc.count, inks: inks, on: g, seed: disc.number, side: 66).offset(x: -33) }
        }
        .frame(height: Self.high).background(g.color)
        .accessibilityElement(children: .ignore).accessibilityLabel("Disc \(disc.number), \(plural(disc.count, "song"))").accessibilityAddTraits(.isHeader)
    }
}

/// A word running up a strip of colour, with a dark edge against what stands beside it.
struct Spine: View {
    static let wide: CGFloat = 55, edge: CGFloat = 3
    let word: String, ground: RGB, inks: Palette
    let high: CGFloat
    var body: some View {
        PosterText(text: word, most: 1, lean: 0).fill(inks.over(ground).color)
            .frame(width: high - 24, height: Self.wide - Self.edge - 18)
            .rotationEffect(.degrees(-90)).frame(width: Self.wide - Self.edge, height: high)
            .background(ground.color).padding(.trailing, Self.edge).background(inks.poster[4].color)
    }
}

/// One row's slice of the spine of its disc: a list makes and drops its rows one by one, so none can carry the whole of it.
/// The pattern at the head of the page runs down it, and moves on the beat of whatever plays. The word lies over it, see `StickyWords`.
struct DiscSpine: View {
    let disc: DiscRun, at: Int
    let alone: Bool                     // the only disc: there is nothing to tell apart
    let name: String, inks: Palette
    let row: CGFloat

    var body: some View {
        Slice(look: Look(inks, name: name), size: CGSize(width: Spine.wide - Spine.edge, height: CGFloat(disc.count) * row), from: CGFloat(at) * row, at: Beat.shared.at)
            .frame(width: Spine.wide - Spine.edge, height: row).padding(.trailing, Spine.edge).background(inks.poster[4].color)
            .accessibilityElement(children: .ignore).accessibilityLabel("Disc \(disc.number)").accessibilityHidden(at > 0 || alone)
    }

    private struct Slice: View {
        let look: Look, size: CGSize, from: CGFloat, at: Double
        var body: some View {
            Rectangle().fill(look.ground.color)
                .colorEffect(ShaderLibrary.spinePattern(.float2(size), .float(from), .float(Float(look.pattern)), .float(Float(look.seed % 4096)), .float(at),
                                                        .color(look.ground.color), .color(look.first.color), .color(look.second.color)))
        }
    }
}

/// The strip under the clock of an open iPhone Duo: a window on the same pattern, and never the whole of it pressed into so narrow a place.
struct PatternStrip: View {
    let look: Look
    var body: some View {
        GeometryReader { geo in
            Rectangle().fill(look.ground.color)
                .colorEffect(ShaderLibrary.spinePattern(.float2(geo.size), .float(0), .float(Float(look.pattern)), .float(Float(look.seed % 4096)), .float(Beat.shared.at),
                                                        .color(look.ground.color), .color(look.first.color), .color(look.second.color)))
        }
    }
}

// ---------- The beat ----------

/// Steps, counted on from one song to the next. A pattern goes by it as the player's does: one quick step on every beat, and still in between.
@MainActor @Observable
final class Beat {
    static let shared = Beat()
    private(set) var at = 20.0
    /// Taken in four pictures, thirty a second, as the player's poster is: every one of them is a page of the list drawn again.
    fileprivate func step() async {
        let from = at.rounded(.down)
        for k in [0.62, 0.9, 0.99, 1] { at = from + k; if k < 1 { try? await Task.sleep(for: .milliseconds(33)) } }
    }
}

/// Counts the beats of the song that plays, for as long as it is on a page that is seen.
struct BeatKeeper: View {
    private let player = Player.shared, app = AppModel.shared
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let on = player.isPlaying && !app.playerOpen && phase == .active && !Motion.shared.still, song = on ? player.current : nil
        Color.clear.accessibilityHidden(true).task(id: song?.id) {
            guard let song else { return }
            _ = await FarState.shared.whole(song)
            let seed = nameHash(song.id), score = await SongMapStore.shared.map(for: song).map { Score($0, seed: seed) } ?? Score(seed: seed)
            var last = score.step(player.time)
            while !Task.isCancelled {
                let now = score.step(player.time)
                if now != last { last = now; await Beat.shared.step() }
                let next = now + 1 < score.times.count ? score.times[now + 1] - player.time : 0.6
                try? await Task.sleep(for: .seconds(max(0.05, min(1.4, next + 0.004))))
            }
        }
    }
}

// ---------- The word ----------

/// "Disc 1" on the spine, or on the strip under the clock where there is one (`Rail`). It scrolls with its songs until it comes to the buttons, and there it stays; the next disc, coming up, pushes it out and takes its place.
/// It is laid into the list itself and moved with every step of the scroll, in the same frame.
@MainActor
final class StickyWords {
    struct Plan: Equatable { var runs: [DiscRun], name: String, inks: Palette, row: CGFloat, stick: CGFloat }
    private weak var list: UICollectionView?, rail: UIView?
    private var plan: Plan?, words: [Word] = [], watch: [NSKeyValueObservation] = []

    func lay(on l: UICollectionView?) {
        guard l !== list else { return }
        list = l
        watch = l.map { l in
            [l.observe(\.contentOffset) { [weak self] _, _ in MainActor.assumeIsolated { self?.place() } }, l.observe(\.contentSize) { [weak self] _, _ in MainActor.assumeIsolated { self?.place() } }]
        } ?? []
        make()
    }
    /// A strip of its own to stand on, outside the list.
    struct Rail: UIViewRepresentable {
        let words: StickyWords
        func makeUIView(context: Context) -> Board { let v = Board(); v.words = words; v.clipsToBounds = true; v.isUserInteractionEnabled = false; words.rail = v; words.make(); return v }
        func updateUIView(_ v: Board, context: Context) {}
        final class Board: UIView {
            weak var words: StickyWords?
            private var wide: CGFloat = 0
            override func layoutSubviews() { super.layoutSubviews(); if bounds.width != wide { wide = bounds.width; words?.make() } else { words?.place() } }
        }
    }
    func set(_ p: Plan?) {
        guard p != plan else { return }
        plan = p
        make()
    }

    private func make() {
        words.forEach { $0.removeFromSuperview() }
        words = []
        guard let plan, let list, rail.map({ $0.bounds.width > 0 }) ?? true else { return }
        let alone = plan.runs.count == 1
        words = plan.runs.map { r in
            // One song leaves no room for a word: the number alone. An only disc carries the album's name, for a number would say nothing.
            let rows = min(alone ? 5 : rail == nil ? 3 : 4, r.count), text = alone ? (rows > 1 ? plan.name : "") : rows > 1 ? "Disc \(r.number)" : "\(r.number)", g = r.ground(plan.inks)
            let w = Word(text, high: CGFloat(rows) * plan.row, ground: UIColor(g.color), type: UIColor(plan.inks.over(g).color), wide: rail?.bounds.width ?? Spine.wide - Spine.edge)
            w.isHidden = true
            (rail ?? list).addSubview(w)
            return w
        }
        place()
    }

    private func place() {
        guard let plan, let list, words.count == plan.runs.count else { return }
        let seen = list.bounds, rest = rail.map { list.convert(CGPoint(x: 0, y: plan.stick), from: $0).y } ?? seen.minY + plan.stick
        var above = rail == nil ? -CGFloat.infinity : plan.stick          // on the strip the first begins under the clock, though its songs begin higher up
        for (r, w) in zip(plan.runs, words) {
            // The head of the page is the list's first row.
            guard r.first + r.count < list.numberOfItems(inSection: 0), let a = list.layoutAttributesForItem(at: [0, r.first + 1]), let b = list.layoutAttributesForItem(at: [0, r.first + r.count]) else { w.isHidden = true; continue }
            let top = max(a.frame.minY, above), foot = max(b.frame.maxY, top + w.bounds.height), y = min(max(top, rest), foot - w.bounds.height)
            above = foot
            w.center = CGPoint(x: w.bounds.midX, y: (rail.map { list.convert(CGPoint(x: 0, y: y), to: $0).y } ?? y) + w.bounds.midY)
            w.isHidden = w.empty || y > seen.maxY || y + w.bounds.height < seen.minY
        }
    }

    private final class Word: UIView {
        let empty: Bool
        init(_ text: String, high: CGFloat, ground: UIColor, type: UIColor, wide: CGFloat) {
            empty = text.isEmpty
            super.init(frame: CGRect(x: 0, y: 0, width: wide, height: high))
            backgroundColor = ground
            isUserInteractionEnabled = false
            layer.zPosition = 40                            // over the rows, under a song in the hand
            let s = CAShapeLayer(), box = CGRect(x: 0, y: 0, width: high - 24, height: min(50, wide - 18))          // broad letters, on the broad strip too
            s.bounds = box; s.position = CGPoint(x: wide / 2, y: high / 2)
            s.path = PosterText(text: text, most: 1, lean: 0).path(in: box).cgPath
            s.fillColor = type.cgColor
            s.contentsScale = 3
            // A lone number stands upright.
            if high >= 100 { s.setAffineTransform(CGAffineTransform(rotationAngle: -.pi / 2)) }
            else { s.bounds = CGRect(x: 0, y: 0, width: min(38, wide - 24), height: high - 22); s.path = PosterText(text: text, most: 1, lean: 0).path(in: s.bounds).cgPath }
            layer.addSublayer(s)
        }
        required init?(coder: NSCoder) { fatalError() }
    }
}
