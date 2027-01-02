// Swipes — what a finger does to a page as a whole, read in UIKit so that nothing of the page has to be looked at
// again while it moves:
//   a short flick to either side, or in from the left edge       back one level, whatever is under it
//   a song swiped to the right     to the top of the queue
//   a song swiped to the left      to the bottom of it
// Only the way it goes tells the two apart, never the speed: a clean quick swipe queues like a slow one. Far enough, the band
// under the song lights up and it is felt; a song let go before that is never queued.
//   anything held down             what can be done with it (UI/Panel)
//   a finger on a song             its first seconds are asked of its server at once: most likely it is played when the finger is lifted
// Up and down belongs to the list and is let go at once, so that scrolling never waits for any of this.

import SwiftUI
import UIKit

// ---------- What lies where ----------

/// A hand on a page's list: which of its things is at a point, and any of them brought to any height. SwiftUI brings a row to the
/// top edge or to the middle and nowhere between; the strip at the side wants it just under the buttons, sixty times a second.
@MainActor
final class ListReach {
    /// A thing in a list and what a hand can do to it.
    struct Spot {
        var from: CGFloat = 0, to: CGFloat                  // the part of its row it takes
        var above: CGFloat = 0                              // what stands over it in the same row and has no part in it
        var inks: Palette
        var leaves = false                                  // it changes its place when it is queued (in the queue's own list)
        var song: Track?                                    // what a tap on it plays
        var cover: Track?                                   // whose cover and colours its panel has
        var queue: ((PlayQueue.Place) -> Void)?             // a song
        var hold: () -> Void
    }
    struct Hit { let spot: Spot, frame: CGRect, cell: UICollectionViewCell, list: UICollectionView, moving: Bool }

    weak var list: UICollectionView? { didSet { if let list, list !== oldValue { found?(list); words.lay(on: list) } } }
    let words = StickyWords()                              // the discs' names, on an album's page
    var found: ((UICollectionView) -> Void)?
    /// Filled in by the page: what is in a row (the head is row 0) at `x`, the row being so wide.
    var spot: (_ row: Int, _ x: CGFloat, _ width: CGFloat) -> Spot? = { _, _, _ in nil }

    /// Filled in by the page: the key of the thing in a row.
    var key: (_ row: Int) -> String? = { _ in nil }

    /// Songs of a server that can be seen while the page stands still are made ready: each could be the one that is tapped.
    private(set) var moving = false
    private var resting: Task<Void, Never>?
    private static weak var watched: ListReach?
    func moves(_ on: Bool, first: Track? = nil) { moving = on; if on { resting?.cancel() } else { rest(first) } }
    /// `first`: what the page begins with when all of it is played.
    func rest(_ first: Track?) {
        resting?.cancel()
        resting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled, !AppModel.shared.playerOpen else { return }
            Self.watched = self
            StreamDesk.shared.watch(([first] + inView).compactMap { $0.flatMap { $0.isServed ? $0.url : nil } })
        }
    }
    /// Another page is in front, or the player.
    func leave() {
        resting?.cancel()
        if Self.watched === self || Self.watched == nil { StreamDesk.shared.watch([]) }
    }
    private var inView: [Track] {
        guard let l = list else { return [] }
        var all: [Track] = []
        for at in l.indexPathsForVisibleItems.sorted() {
            guard let row = l.layoutAttributesForItem(at: at) else { continue }
            for part in [0.1, 0.35, 0.6, 0.85] { if let t = spot(at.item, row.frame.width * part, row.frame.width)?.song, !all.contains(t) { all.append(t) } }
        }
        return all
    }

    private static let all = NSHashTable<ListReach>.weakObjects()
    init() { Self.all.add(self) }

    /// The key of what stands in the middle of the page in front.
    static var middle: String? {
        for r in all.allObjects {
            if let l = r.list, l.window != nil, let at = l.indexPathForItem(at: CGPoint(x: l.bounds.midX, y: l.bounds.midY)), let k = r.key(at.item) { return k }
        }
        return nil
    }

    static func hit(_ p: CGPoint, in view: UIView) -> Hit? {
        for r in all.allObjects {
            guard let l = r.list, l.window != nil, l.isDescendant(of: view) else { continue }
            let q = view.convert(p, to: l)
            guard l.bounds.contains(q), let at = l.indexPathForItem(at: q), let cell = l.cellForItem(at: at), let s = r.spot(at.item, q.x - cell.frame.minX, cell.frame.width), q.y >= cell.frame.minY + s.above else { continue }
            return Hit(spot: s, frame: CGRect(x: cell.frame.minX + s.from, y: cell.frame.minY + s.above, width: s.to - s.from, height: cell.frame.height - s.above), cell: cell, list: l, moving: r.moving || l.isDecelerating)
        }
        return nil
    }

    /// Put row `n` at `y` from the top. False if there is no telling where it is.
    func bring(_ n: Int, to y: CGFloat) -> Bool {
        guard let list, list.numberOfSections == 1, n < list.numberOfItems(inSection: 0) else { return false }
        if list.isDecelerating { list.stopScrollingAndZooming() }            // or it would glide on from here
        let at = IndexPath(item: n, section: 0)
        for _ in 0..<2 {                                    // the first time by the list's guess at heights it has not seen, then by the real ones
            guard let row = list.layoutAttributesForItem(at: at) else { return false }
            let most = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height
            list.contentOffset.y = max(-list.adjustedContentInset.top, min(most, row.frame.minY - y))
            list.layoutIfNeeded()
        }
        return true
    }

    /// Goes into the head of the list, and tells the hand which list it is in.
    struct Finder: UIViewRepresentable {
        let reach: ListReach
        final class Probe: UIView {
            var reach: ListReach?
            override func didMoveToWindow() {
                super.didMoveToWindow()
                var v = superview
                while let u = v { if let c = u as? UICollectionView { reach?.list = c; return }; v = u.superview }
            }
        }
        func makeUIView(context: Context) -> Probe { let p = Probe(); p.reach = reach; p.isUserInteractionEnabled = false; return p }
        func updateUIView(_ v: Probe, context: Context) {}
    }
}

// ---------- The swipes ----------

/// A finger that rests on something for a quarter of a second. One that is on its way, however slowly, is the beginning of a swipe
/// or of a scroll, and is waited for. A row's own press begins at once and would keep a hold from being read: this one is read all the
/// same, and then ends whatever else has the finger. One that has been there as long and is not still is no tap any more either: what
/// a tap would do is taken from it then, a swipe and a scroll are not.
final class Hold: UIGestureRecognizer {
    static let long = 0.25
    private weak var touch: UITouch?
    private var from = CGPoint.zero, last = CGPoint.zero, moved = 0.0, gone = false, due: Task<Void, Never>?
    /// `may`: it is read at all. `counts`: there is something under it. `down`, `off`: the finger has come down; it was no hold, or is gone.
    var may: () -> Bool = { true }, counts: () -> Bool = { true }, down: (CGPoint) -> Void = { _ in }, off: () -> Void = {}
    private static let still: CGFloat = 2.5, most: CGFloat = 9, pause = 0.1

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard touch == nil, touches.count == 1, let t = touches.first, state == .possible, may() else { if state == .possible { state = .failed }; return }
        touch = t; from = t.location(in: nil); last = from; moved = 0; gone = false
        down(t.location(in: view))
        wait(until: max(t.timestamp + Self.long, CACurrentMediaTime() + 0.05))
    }
    private func wait(until end: Double) {
        due = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, end - CACurrentMediaTime())))
            guard let self, !Task.isCancelled, state == .possible else { return }
            let now = CACurrentMediaTime()
            // The page was busy, and what the finger has done since has not been heard of yet.
            if now - end > 0.03 { return wait(until: now + 0.05) }
            guard gone || hypot(last.x - from.x, last.y - from.y) > Self.still && now - moved < Self.pause else { state = .began; return }
            if counts() { touch?.let_go(but: self, only: { !($0 is UIPanGestureRecognizer || $0 is PageSwipe) }) }
            if !gone { wait(until: moved + Self.pause + 0.01) }
        }
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = touch, touches.contains(t) else { return }
        let p = t.location(in: nil)
        if state != .possible { return }
        if hypot(p.x - last.x, p.y - last.y) >= 0.5 { last = p; moved = t.timestamp }
        if hypot(p.x - from.x, p.y - from.y) > Self.most { gone = true }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard state == .possible else { state = .ended; return }
        touch = nil; state = .failed
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = state == .possible ? .failed : .cancelled }
    override func reset() { super.reset(); due?.cancel(); due = nil; if touch != nil { off() }; touch = nil }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { other is UIPanGestureRecognizer || other is PageSwipe }
    func take() { touch?.let_go(but: self) }
}
/// The same on a view of its own. `may`: not while the page runs, for a finger that stops it means nothing that is on it.
struct Holding: UIGestureRecognizerRepresentable {
    var may: () -> Bool = { true }, down: () -> Void = {}
    let act: () -> Void
    func makeUIGestureRecognizer(context: Context) -> Hold { Hold() }
    func updateUIGestureRecognizer(_ g: Hold, context: Context) { g.may = may; g.down = { [down] _ in down() } }
    func handleUIGestureRecognizerAction(_ g: Hold, context: Context) { if g.state == .began { g.take(); Panels.felt(); act() } }
}
private extension UITouch {
    /// Everything else that has this finger loses it: no button goes off when it is lifted.
    func let_go(but mine: UIGestureRecognizer, only: (UIGestureRecognizer) -> Bool = { _ in true }) {
        for g in gestureRecognizers ?? [] where g !== mine && g.isEnabled && only(g) { g.isEnabled = false; g.isEnabled = true }
    }
}

final class PageSwipe: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private let mayGoBack: () -> Bool, back: (_ toLeft: Bool) -> Void
    private let leaves: (CGPoint) -> Bool                   // a place that is moved by hand itself
    private var from = CGPoint.zero, start: CGFloat = 0, hit: ListReach.Hit?, pulled: Pulled?, going = false, toLeft = false, halted = false
    private var trail: [(t: TimeInterval, x: CGFloat)] = [], finger: UITouch?          // the one that began it: any other is not listened to
    private static let edge: CGFloat = 44                   // begun this near the left edge, a swipe goes back whatever is there

    init(mayGoBack: @escaping () -> Bool, leaves: @escaping (CGPoint) -> Bool = { _ in false }, back: @escaping (Bool) -> Void) {
        self.mayGoBack = mayGoBack; self.leaves = leaves; self.back = back
        super.init(target: nil, action: nil)
        addTarget(self, action: #selector(act))
    }

    /// Put the two of them, the swipe and the hold, on a view.
    func lay(on view: UIView) {
        view.addGestureRecognizer(self)
        let hold = Hold(target: self, action: #selector(held))
        hold.delegate = self
        hold.down = { [weak self, weak view] p in
            guard let self, let view else { return }
            halted = false
            guard let h = ListReach.hit(p, in: view) else { return }
            if h.moving { halted = true; return }               // a finger that stops a running list means none of its rows
            Panels.shared.ready(h.spot.cover ?? h.spot.song)
            if let u = h.spot.song, u.isServed { StreamDesk.shared.touch(u.url) }
        }
        hold.off = { StreamDesk.shared.touch(nil) }
        hold.counts = { [weak self, weak view, weak hold] in
            guard let self, let view, let hold else { return false }
            return pulled == nil && ListReach.hit(hold.location(in: view), in: view) != nil
        }
        view.addGestureRecognizer(hold)
    }

    /// The system's two ways back stay out of it. A hold is only read on something that can be held.
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g is Hold, let view else { return false }
        return pulled == nil && !halted && ListReach.hit(g.location(in: view), in: view) != nil
    }
    /// A list that has begun to move a little on a slanting swipe gives way.
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { other is Hold }

    @objc private func held(_ g: UIGestureRecognizer) {
        guard g.state == .began, let view, let h = ListReach.hit(g.location(in: view), in: view) else { return }
        (g as? Hold)?.take()
        Panels.felt()
        h.spot.hold()
    }

    // ----- Reading it -----

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard state == .possible, let view, let t = touches.first, numberOfTouches <= 1, event.touches(for: self)?.count == 1 else { if state == .possible { state = .failed }; return }
        finger = t
        from = t.location(in: view)
        if leaves(from) { state = .failed; return }
        hit = from.x > Self.edge ? ListReach.hit(from, in: view) : nil
        if hit?.spot.queue == nil { hit = nil; if !mayGoBack() { state = .failed } }
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = finger, touches.contains(t) else { return }
        if pulled != nil { pull(t); return }
        read(t, least: 16)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = finger, touches.contains(t) else { return }
        if let p = pulled {
            pull(t)
            var speed: CGFloat = 0
            if let a = trail.first, let b = trail.last, b.t - a.t > 0.008 { speed = (b.x - a.x) / CGFloat(b.t - a.t) }
            pulled = nil
            if let left = p.end(speed: speed), mayGoBack() { toLeft = left; going = true }
            state = .ended
            return
        }
        if hit == nil { read(t, least: 10) }                     // a flick back that was over before it had gone far
        if state == .possible { state = .failed }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        if let p = pulled { _ = p.end(speed: 0, dropped: true); pulled = nil; state = .cancelled } else { state = .failed }
    }
    override func reset() { super.reset(); hit = nil; if let p = pulled { _ = p.end(speed: 0, dropped: true) }; pulled = nil; trail = []; finger = nil }

    private func read(_ t: UITouch, least: CGFloat) {
        guard state == .possible else { return }
        let p = t.location(in: view), dx = abs(p.x - from.x), dy = abs(p.y - from.y)
        if dy >= 8, dy > dx { state = .failed; return }
        guard hypot(dx, dy) >= least else { return }
        guard dx > dy * 1.4 else { state = .failed; return }
        t.let_go(but: self)                                      // the list stands still under it, and the row is not pressed
        if let hit, let row = Pulled(hit) {
            start = p.x; pulled = row                            // the points it took to read the swipe are not a jump
            trail = [(t.timestamp, p.x)]
            state = .began
        } else {
            toLeft = p.x < from.x; going = true
            state = .recognized
        }
    }

    private func pull(_ t: UITouch) {
        let x = t.location(in: view).x
        trail.append((t.timestamp, x)); trail.removeAll { t.timestamp - $0.t > 0.08 }
        pulled?.move(x - start)
        if state == .began || state == .changed { state = .changed }
    }

    @objc private func act() { if going, state == .ended { going = false; back(toLeft) } }
}

// ---------- A song in the hand ----------

/// A picture of the song's row goes with the finger and bares a dark band under it. Once it counts, the band is lit, with the
/// word across it for what letting go will do, and it is felt.
@MainActor
final class Pulled {
    private let hit: ListReach.Hit, box = UIView(), picture: UIView, word = CAShapeLayer()
    private var x: CGFloat = 0, side = 0, armed = false
    private static let unit: CGFloat = 100
    /// How far is far enough, from where the swipe was read (16 pt after the finger came down). Less to the left, where nobody's thumb goes to get back.
    private var far: CGFloat { x < 0 ? 40 : 56 }

    init?(_ h: ListReach.Hit) {
        let inCell = CGRect(x: h.spot.from, y: h.spot.above, width: h.frame.width, height: h.frame.height)
        guard h.spot.queue != nil, let pic = h.cell.resizableSnapshotView(from: inCell, afterScreenUpdates: false, withCapInsets: .zero) else { return nil }
        hit = h; picture = pic
        box.frame = h.frame
        box.clipsToBounds = true
        box.isUserInteractionEnabled = false
        box.layer.zPosition = 100
        box.layer.addSublayer(word)
        picture.frame = box.bounds
        box.addSubview(picture)
        paint()
        h.list.addSubview(box)
        Haptics.shared.prepare()
        Smooth.shared.hold(true, by: self)
    }

    private func paint() {
        let p = hit.spot.inks
        box.backgroundColor = UIColor(p.poster[armed ? 0 : 4].color)
        word.fillColor = UIColor(armed ? p.over(p.poster[0]).color : p.poster[3].color.opacity(0.4)).cgColor
    }
    /// Whether it counts by now.
    private func weigh() {
        let now = abs(x) >= (armed ? far - 16 : far)
        guard now != armed else { return }
        armed = now
        CATransaction.begin(); CATransaction.setDisableActions(true); paint(); CATransaction.commit()
        Haptics.shared.play(now ? .give : .detent)
    }

    func move(_ dx: CGFloat) {
        let free: CGFloat = min(150, box.bounds.width * 0.6), a = abs(dx)
        x = (dx < 0 ? -1 : 1) * (a <= free ? a : free + (a - free) * 0.25)          // beyond that it resists
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if (x < 0 ? -1 : 1) != side {
            side = x < 0 ? -1 : 1
            let high = box.bounds.height - (box.bounds.height > 100 ? 28 : 20)
            word.path = PosterText(text: side > 0 ? "Next" : "Last", most: 1, lean: 0, gap: 0).path(in: CGRect(x: 0, y: 0, width: Self.unit, height: high)).cgPath
        }
        place()
        CATransaction.commit()
        weigh()
    }

    private func place() {
        picture.frame.origin.x = x
        let bare = max(0.5, abs(x) - 16), pad = box.bounds.height > 100 ? CGFloat(14) : 10
        word.setAffineTransform(CGAffineTransform(a: bare / Self.unit, b: 0, c: 0, d: 1, tx: side > 0 ? 8 : box.bounds.width - 8 - bare, ty: pad))
        word.opacity = Float(min(1, max(0, (abs(x) - 12) / 12)))
    }

    /// Let go: lit, it is queued. Not lit, it was no pull; and if it was a flick, the answer is the side it went to.
    func end(speed: CGFloat, dropped: Bool = false) -> Bool? {
        let does = !dropped && armed && !(abs(speed) > 250 && (speed < 0) != (x < 0))          // thrown back at the last moment, it stays
        if does, hit.spot.leaves {                              // the list itself moves the row
            leave()
            act()
            return nil
        }
        if does { act() }
        let left = x < 0, flicked = !dropped && !armed && abs(speed) > 250 && (speed < 0) == (x < 0)
        UIView.animate(springDuration: 0.24, bounce: 0) { self.x = 0; self.picture.frame.origin.x = 0 } completion: { _ in self.leave() }
        return flicked ? left : nil
    }
    private func act() {
        Haptics.shared.play(.land)
        hit.spot.queue?(side > 0 ? .top : .bottom)
    }
    private func leave() { box.removeFromSuperview(); Smooth.shared.hold(false, by: self) }
}

// ---------- On the library's pages ----------

struct SwipeBack: UIViewRepresentable {
    final class Probe: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var r: UIResponder? = self
            while let x = r, !(x is UINavigationController) { r = x.next }
            guard let nav = r as? UINavigationController else { return }
            let mine = nav.view.gestureRecognizers?.lazy.compactMap { $0 as? PageSwipe }.first ?? {
                let g = PageSwipe(mayGoBack: { !AppModel.shared.path.isEmpty }, leaves: { [weak nav] p in
                    guard let v = nav?.view else { return true }
                    if AppModel.shared.path.last?.keys.first == SettingsPage.key { return SettingsPage.bar.contains(v.convert(p, to: nil)) }
                    if AppModel.shared.path.last?.keys.first == ArrangePage.key { return p.x > v.bounds.width - ArrangePage.Rows.grip - (AppModel.shared.wide ? WideRoom.side : 0) }          // the grips
                    return p.x > v.bounds.width - (AppModel.shared.wide ? WideRoom.column : ListScrubber.reach) && p.y > v.safeAreaInsets.top + 50 && AppModel.shared.hasStrip          // the strip down the side
                }, back: { [weak nav] toLeft in Self.back(nav, toLeft) })
                g.lay(on: nav.view)
                return g
            }()
            for g in [nav.interactivePopGestureRecognizer, nav.interactiveContentPopGestureRecognizer] { g?.isEnabled = false; g?.delegate = mine }
        }

        private static func back(_ nav: UINavigationController?, _ toLeft: Bool) {
            let app = AppModel.shared
            guard !app.path.isEmpty else { return }
            if app.wide { app.back(); return }
            guard toLeft, let page = nav?.view, let old = page.snapshotView(afterScreenUpdates: false) else { app.path.removeLast(); return }
            // The page leaves the way the finger went: a picture of it slides off to the left, and the one before is already there.
            old.frame = page.bounds
            old.isUserInteractionEnabled = false
            page.addSubview(old)
            var now = Transaction(); now.disablesAnimations = true
            withTransaction(now) { _ = app.path.removeLast() }
            UIView.animate(springDuration: 0.3, bounce: 0) { old.frame.origin.x = -page.bounds.width - 20 } completion: { _ in old.removeFromSuperview() }
        }
    }
    func makeUIView(context: Context) -> Probe { let v = Probe(); v.isUserInteractionEnabled = false; return v }
    func updateUIView(_ v: Probe, context: Context) {}
}

// ---------- Ready before it is tapped ----------

/// On a page with songs: what is in view while it stands still is made ready, and no longer once it is left.
struct Watching: ViewModifier {
    let reach: ListReach
    var first: Track?
    var what = 0                                             // changes with what is on the page
    private let app = AppModel.shared
    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, now in Smooth.shared.hold(now != .idle, by: reach); reach.moves(now != .idle && now != .tracking, first: first) }
            .onAppear { reach.rest(first) }
            .onDisappear { Smooth.shared.hold(false, by: reach); reach.leave() }
            .onChange(of: app.playerOpen) { _, on in if on { reach.leave() } else { reach.rest(first) } }
            .onChange(of: what) { reach.rest(first) }
    }
}
