// The queue — what plays next. It lies still under the player's page, and the page is lifted off it: by a swipe up that
// begins anywhere but on the covers. The page comes to rest with the song's name and the playing bar still in view.
// What was put in by hand is printed on the cover's second colour, the rest of the list on its dark ink.

import SwiftUI
import UIKit

/// The player's page, lifted.
@MainActor @Observable
final class Lift {
    static let shared = Lift()
    private(set) var y: CGFloat = 0                          // how far
    private(set) var open = false                            // it stays up
    private(set) var bare = false                            // some of the queue shows
    @ObservationIgnored private(set) var most: CGFloat = 400
    /// The window has another size. What is open stays all the way open.
    func size(_ new: CGFloat) {
        guard new != most else { return }
        most = new
        guard open else { return }
        if link != nil { spring.target = Float(new) } else { y = new; moves() }
    }
    /// On two pages the queue lies to the right instead, and `y` is how far it has come in from there. The page beside it folds up as it does.
    var aside = false { didSet { if aside != oldValue { y = 0; open = false; bare = false; link?.invalidate(); link = nil; Smooth.shared.hold(false, by: self) } } }
    var part: CGFloat { aside ? min(1, max(0, y / max(1, most))) : 0 }
    @ObservationIgnored var moves: () -> Void = {}           // the stage draws the fold and has to hear of every step
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var spring = Spring()
    @ObservationIgnored var seen: () -> CGFloat = { 0 }      // how far it is up on screen at this moment, on its way somewhere or not
    @ObservationIgnored private var from: CGFloat = 0
    @ObservationIgnored private var over = false
    private static let enough: CGFloat = 48

    /// It stands open, and nobody has hold of it: most of the page is off the top of the screen then, and need not be drawn.
    @ObservationIgnored private(set) var rested = false { didSet { if rested != oldValue, !aside { moves() } } }
    @ObservationIgnored private var inHand = false

    /// A finger has it.
    func began() {
        inHand = true; rested = false
        from = min(most, max(0, seen()))
        over = false
        var still = Transaction(); still.disablesAnimations = true
        link?.invalidate(); link = nil
        withTransaction(still) { bare = true; y = from }
        Haptics.shared.prepare()
        Smooth.shared.hold(true, by: self)
    }
    func moved(_ dy: CGFloat) {
        let to = from - dy
        y = to > most ? most + (to - most) * (aside ? 0 : 0.18) : max(0, to)
        if aside { moves() }
        let now = open ? y < most - Self.enough : y > Self.enough
        if now != over { over = now; Haptics.shared.play(now ? .give : .detent) }
    }
    func ended(_ speed: CGFloat) { go(abs(speed) > 240 ? speed < 0 : over != open, speed) }

    func show() { go(true) }
    func close() { if open || bare { go(false) } }
    private func go(_ up: Bool, _ speed: CGFloat = 0) {
        inHand = false; rested = false
        open = up
        if up { bare = true }
        let to = up ? most : 0, way = to - y, push = abs(way) > 1 ? min(14, max(0, -speed / way)) : 0
        if aside { slide(to, Float(-speed)); return }
        withAnimation(.interpolatingSpring(mass: 1, stiffness: 520, damping: 44, initialVelocity: push)) { y = to } completion: { self.settled() }
    }
    private func slide(_ to: CGFloat, _ speed: Float) {
        spring = Spring(value: Float(y), velocity: speed, target: Float(to), response: 0.3)
        link?.invalidate()
        let l = CADisplayLink(target: Turner { [weak self] dt in
            guard let self else { return }
            let more = spring.settle(dt, 0.3)
            y = more ? min(most, max(0, CGFloat(spring.value))) : open ? most : 0          // to the point: what lies on the page waits for it
            moves()
            if !more { link?.invalidate(); link = nil; settled() }
        }, selector: #selector(Turner.tick))
        l.preferredFrameRateRange = Thrift.motion
        l.add(to: .main, forMode: .common)
        link = l
    }
    private final class Turner: NSObject {
        let turn: (Float) -> Void
        init(_ t: @escaping (Float) -> Void) { turn = t }
        @objc func tick(_ l: CADisplayLink) { turn(Float(min(0.05, l.targetTimestamp - l.timestamp))) }
    }
    private func settled() {
        Smooth.shared.hold(false, by: self)
        if !open, y == 0 { bare = false }
        if open, !inHand { rested = true }
    }
    /// The player goes down: its page lies flat again by the time it is gone. Called inside that animation.
    func drop() { inHand = false; rested = false; link?.invalidate(); link = nil; open = false; y = 0; Smooth.shared.hold(false, by: self) }
    func dropped() { if !open { bare = false } }
}

/// The queue beside the page: it comes in from the right.
struct Beside: ViewModifier {
    private let lift = Lift.shared
    func body(content: Content) -> some View { content.offset(x: lift.aside ? max(0, lift.most - lift.y) : 0) }
}

/// Only this is looked at again while the page moves.
struct Lifted: ViewModifier {
    private let lift = Lift.shared
    func body(content: Content) -> some View { content.offset(y: lift.aside ? 0 : -lift.y) }
}

struct QueuePage: View {
    let high: CGFloat, foot: CGFloat
    private let lift = Lift.shared
    private let app = AppModel.shared
    @State private var made = false

    var body: some View {
        ZStack {
            if made || lift.bare { QueueList(foot: foot) }
        }
        .frame(height: high)
        .opacity(lift.bare ? 1 : 0)
        .allowsHitTesting(lift.open)
        .accessibilityHidden(!lift.open)
        // Put together a moment after the player has opened, so that it is there when the finger comes, and opening does not wait for it.
        .task(id: app.playerOpen) {
            guard app.playerOpen, !made else { return }
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { made = true }
        }
    }
}

private struct QueueList: View {
    let foot: CGFloat
    private let player = Player.shared
    private let app = AppModel.shared
    private let lift = Lift.shared
    @State private var rows: [Int] = []
    @State private var again: [Int] = []
    @State private var stamp = 0
    @State private var reach = ListReach()
    @State private var pull = QueuePull()
    @State private var later: Task<Void, Never>?

    var body: some View {
        let c = lift.bare ? app.palette : app.chrome
        let _ = reach.spot = spot(c)
        List {
            Group {
                Color.clear.frame(height: 1).background { ListReach.Finder(reach: reach) }
                ForEach(rows, id: \.self) { i in VStack(spacing: 0) { QueueRow(place: i, stamp: stamp, inks: c) } }          // the stack makes it one view: else the list builds every row there is to count them
                if !again.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "repeat").font(.system(size: 15, weight: .black))
                        Text("AND AGAIN").font(.tall(22))
                        Spacer()
                    }
                    .padding(.horizontal, 16).frame(height: 40).foregroundStyle(c.over(c.poster[0]).color).background(c.base)
                    ForEach(again, id: \.self) { i in VStack(spacing: 0) { QueueRow(place: i, stamp: stamp, inks: c) } }
                }
            }
            .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
        }
        .listStyle(.plain)
        .listSectionSpacing(0)
        .environment(\.defaultMinListRowHeight, 1)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
        .contentMargins(.bottom, foot, for: .scrollContent)
        .onScrollPhaseChange { _, now in Smooth.shared.hold(now != .idle, by: reach); reach.moves(now != .idle && now != .tracking) }
        .onDisappear { Smooth.shared.hold(false, by: reach) }
        .onChange(of: lift.open) { _, on in if !on { Smooth.shared.hold(false, by: reach) } }
        .overlay(alignment: .top) {
            if rows.isEmpty, again.isEmpty { Blank(title: "Nothing next", inks: c) }
        }
        .background(c.ink)
        .background(Watcher { refresh() })
        .onAppear {
            reach.found = { [pull] in pull.join($0) }
            take()
        }
        .onChange(of: lift.bare) { _, on in if on { take() } }
    }

    /// Hears of every change of the queue, so that the list itself need not be looked at in the same frame.
    private struct Watcher: View {
        let changed: () -> Void
        var body: some View { Color.clear.onChange(of: Player.shared.queueSerial) { changed() } }
    }
    /// Under the player's page the list waits until the covers there have come to rest: those frames belong to them.
    private func refresh() {
        later?.cancel()
        if lift.bare { withAnimation(.snappy(duration: 0.24)) { take() }; return }
        later = Task {
            try? await Task.sleep(for: .milliseconds(400))
            for _ in 0..<25 where !Task.isCancelled && app.stageInTransit { try? await Task.sleep(for: .milliseconds(120)) }
            if !Task.isCancelled { take() }
        }
    }
    private func take() {
        guard stamp != player.queueSerial || rows.isEmpty else { return }
        rows = player.coming; again = player.comingAgain; stamp = player.queueSerial
    }

    private func spot(_ c: Palette) -> (Int, CGFloat, CGFloat) -> ListReach.Spot? {
        { [rows, again, player] row, _, width in
            var n = row - 1                                         // the list's head is its first row
            if n >= rows.count { n -= rows.count + 1; guard again.indices.contains(n) else { return nil }; n += rows.count }
            guard n >= 0 else { return nil }
            let i = n < rows.count ? rows[n] : again[n - rows.count]
            return ListReach.Spot(to: width, inks: c, leaves: true, song: player.queued(i), cover: player.queued(i), queue: { player.requeue(i, $0) }, hold: { Panels.shared.show(.queued(i)) })
        }
    }
}

private struct QueueRow: View {
    let place: Int, stamp: Int
    let inks: Palette
    private let player = Player.shared

    var body: some View {
        if let t = player.queued(place) {
            let hand = player.byHand(place), ground = inks.poster[hand ? 1 : 4], type = inks.over(ground)
            Button { player.playQueued(place); Haptics.shared.play(.land) } label: {
                HStack(spacing: 13) {
                    CoverTile(track: t, name: t.albumName, side: 64)
                    VStack(alignment: .leading, spacing: 0) {
                        SongName(title: t.title, size: 27)
                        Text(t.artistName).font(.system(size: 14, weight: .medium)).lineLimit(1).opacity(0.85)
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 8)
                    Text(formatTime(t.duration)).font(.tall(23)).monospacedDigit().fixedSize()
                }
                .padding(.trailing, 16).frame(height: 64)
                .foregroundStyle(type.color).opacity(FarState.shared.ink(t)).background(ground.color)
                .overlay(alignment: .bottom) { Rectangle().fill(type.color.opacity(0.22)).frame(height: 1).padding(.leading, 64) }
                .contentShape(.rect)
            }
            .buttonStyle(Pressed())
            .accessibilityLabel("\(t.title), \(t.artistName)")
            .accessibilityAction(named: "Play next") { player.requeue(place, .top) }
            .accessibilityAction(named: "Play last") { player.requeue(place, .bottom) }
            .accessibilityAction(named: "Take out") { player.unqueue(place) }
            .accessibilityAction(named: "More") { Panels.shared.show(.queued(place)) }
        }
    }
}

/// A song's name in a row, set as in the mini player: tall, narrow and heavy, and a little smaller before it is cut short.
struct SongName: View {
    let title: String, size: CGFloat
    var body: some View {
        let t = PosterType.plain(title)
        Text(t).textCase(.uppercase).font(.tall(size, for: t)).lineLimit(1).minimumScaleFactor(0.62)
    }
}

/// The queue pulled down when it is at its top takes the player's page down with it; and its songs are swiped and held as in any list.
@MainActor
final class QueuePull: NSObject {
    private var has = false, start: CGFloat = 0

    func join(_ list: UICollectionView) {
        list.panGestureRecognizer.addTarget(self, action: #selector(panned))
        PageSwipe(mayGoBack: { Lift.shared.open }, back: { _ in Lift.shared.close() }).lay(on: list)
    }
    @objc private func panned(_ g: UIPanGestureRecognizer) {
        guard !Lift.shared.aside else { return }                 // beside the page there is nothing to pull down
        guard let list = g.view as? UIScrollView else { return }
        let lift = Lift.shared, top = -list.adjustedContentInset.top, y = g.translation(in: list.window).y
        switch g.state {
        case .changed:
            if !has, lift.open, list.contentOffset.y <= top, g.velocity(in: list.window).y > 0 { has = true; start = y; lift.began() }
            if has { list.contentOffset.y = top; lift.moved(y - start) }
        case .ended, .cancelled, .failed:
            guard has else { return }
            has = false
            list.setContentOffset(CGPoint(x: 0, y: top), animated: false)
            lift.ended(g.velocity(in: list.window).y)
        default: break
        }
    }
}
