// The poster on screen: a song's page, the stack of covers on it, and how a finger moves them.
//
// Directions: dragging left brings the NEXT song, right the
// previous one; dragging up brings the NEXT album or folder, down the previous one. A drag is
// locked to one axis, follows the finger the whole way, can be dropped back, and a quick flick is
// enough to commit. "Previous" on a song that is past its first seconds starts it again.
//
// Sideways, the page is cut into rows that slide past each other, the one under the finger first.
// Up and down it is cut into columns the same way, while the covers are dealt like cards: the top
// one goes to the back of the stack, out of focus, and the next comes off it into focus. The pattern
// takes one quick step on every beat (Score); the letters are pushed about by what sounds. A tap goes
// back to the list.
//
// While the song is wound by hand the poster does not try to keep up: the letters come to rest, and
// the pattern goes on printing at an easy pace, only what it prints now comes from the new place.
// Nothing already printed is ever taken back, so there is no jump to reconcile when the hand lets go.
//
// Nothing here is a timed animation, and nothing swings: a movement is a position a finger can take
// over at any moment, and let go it runs straight to its place.

import MetalKit
import SwiftUI
import UIKit

struct Spring {
    var value: Float = 0
    var velocity: Float = 0
    var target: Float = 0
    var response: Float = 0.26          // seconds; critically damped, so it never goes past its target

    /// Step, and say whether it is still moving. Once it is as good as there, it is there.
    mutating func settle(_ dt: Float, _ slack: Float) -> Bool {
        if value == target && velocity == 0 { return false }
        let w = 2 * Float.pi / response, x = value - target, c = velocity + w * x, e = exp(-w * dt)      // the exact solution, whatever the frame rate
        value = target + (x + c * dt) * e
        velocity = (velocity - w * c * dt) * e
        if abs(target - value) < slack && abs(velocity) < slack * 20 { value = target; velocity = 0 }
        return true
    }
}

private func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }

/// The SwiftUI face of the stage. Reading the player here is what makes a song change reach the view.
struct Stage: View {
    var active: Bool
    var plans: [StagePlan]
    var barTop: CGFloat                 // from here down is the playing bar
    var onTap: () -> Void
    var onHold: () -> Void
    private let player = Player.shared

    var body: some View {
        Representable(active: active, plans: plans, barTop: barTop, track: player.current, change: player.change, playing: player.isPlaying,
                      seeks: player.seekSerial, queue: player.queueSerial, onTap: onTap, onHold: onHold, signed: FarState.shared.signed)
    }

    private struct Representable: UIViewRepresentable {
        var active: Bool
        var plans: [StagePlan], barTop: CGFloat
        var track: Track?
        var change: TrackChange
        var playing: Bool
        var seeks: Int, queue: Int
        var onTap: () -> Void
        var onHold: () -> Void
        var signed: Bool

        func makeUIView(context: Context) -> StageView { StageView() }
        func updateUIView(_ v: StageView, context: Context) {
            v.onTap = onTap; v.onHold = onHold; v.signed = signed
            v.place(plans, barTop: barTop)
            v.sync(track: track, change: change, playing: playing, queue: queue)
            v.setActive(active)
        }
    }
}

@MainActor
final class StageView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metal: CAMetalLayer { layer as! CAMetalLayer }
    private let renderer = StageRenderer()
    private let wardrobe: Wardrobe?
    private let player = Player.shared
    private var link: CADisplayLink?
    private var lastTarget: CFTimeInterval = 0
    private var lastStamp: CFTimeInterval = 0
    private var active = false
    private var needsDraw = true
    private var touched: CFTimeInterval = 0          // when a finger last came down

    var onTap: () -> Void = {}
    var onHold: () -> Void = {}
    private var plans: [StagePlan] = [], barTop: CGFloat = 0           // the page's; and, on two pages, the one it folds into beside the queue
    private var plan = StagePlan(width: 100, top: 0, bar: 100)
    private var fold: Float { plans.count > 1 ? Float(Lift.shared.part) : 0 }
    private var set: Int { fold < 0.5 ? 0 : 1 }

    // ----- Who is on stage -----
    @MainActor private final class Act {
        let track: Track?
        private(set) var look: Look
        private(set) var ink = SIMD4<Float>.zero, page = PageDraw(), type = SIMD4<Float>.zero, paper = SIMD4<Float>.zero, badge = SIMD4<Float>.zero, numeral = SIMD4<Float>.zero
        var turn: Float = 0                                      // how far the badge has gone round
        let spare: Score

        // What has been printed: the last rows of the pattern, how many there have been, and how long ago the newest was.
        private(set) var rows = [UInt8](repeating: 0, count: 64 * 16)
        private(set) var roll = 64, since = 1.0
        private var step = 0
        private var score: Score?

        /// Fill the page as it stands at `time`.
        func set(_ s: Score, _ time: Double) {
            score = s; step = s.step(time); since = 1; roll = 64 + (step & 63)
            rows.withUnsafeMutableBufferPointer { b in for r in (step - 60)...(step + 2) { s.write(r, into: b.baseAddress! + (r & 63) * 16) } }
        }
        /// The page of a song that is not playing: as its first moment has it.
        func wait(_ s: Score) { if score !== s { set(s, 0) } }
        /// The song is at `time`: if that is another step than the last one printed, print one more row. The rows still to come are made two ahead.
        func print(_ s: Score, _ time: Double, _ dt: Double, unhurried: Bool) {
            if score == nil { set(s, time) }
            score = s
            since += dt
            let now = s.step(time)
            guard now != step, !unhurried || since > 0.15 else { return }
            step = now; roll += 1; since = 0
            rows.withUnsafeMutableBufferPointer { s.write(now + 2, into: $0.baseAddress! + ((roll + 2) & 63) * 16) }
        }

        /// The page keeps to what is printed on it.
        func keep(_ s: Score, _ dt: Double) { if score == nil { set(s, 0) }; since += dt }

        // The letters: how much each end of each line is being pushed, 0...1, and by what it is measured.
        var push = [Float](repeating: 0, count: 8), usual = [Float](repeating: 0.3, count: 8)
        var lift: Float = 0                                      // 0: standing as a page that waits, 1: moved by the song

        init(_ t: Track?) {
            track = t
            spare = Score(seed: nameHash(t?.id ?? ""))
            look = Look(Palette(), name: "")
            dress(ArtStore.shared.cachedPalette(t) ?? Palette())
        }
        func dress(_ p: Palette) {
            look = Look(p, name: track?.albumName ?? "", number: track?.trackNo ?? 0)
            page.pattern = look.pattern
            page.ground = look.ground.linear; page.first = look.first.linear; page.second = look.second.linear; page.block = look.block.linear; page.third = look.third.linear
            ink = look.ink.linear; type = look.type.linear; paper = p.poster[3].linear
            // The badge is in another of the cover's inks than the block it lies on and the letters beside it.
            let on = [p.poster[0], p.poster[3], p.poster[1], p.poster[4]].first { $0 != look.block && $0 != look.type && $0.contrast(look.block) > 1.7 } ?? look.type
            badge = on.linear; numeral = p.over(on).linear
        }
    }

    private var act = Act(nil)                       // the song that is playing
    private var row: [Int: Act] = [:]                // the songs beside it, by place: 1 is to the right
    private var column: [Int: Act] = [:]             // the albums under (1) and over (-1) it
    private var peeks: [Int: Track] = [:]            // the covers that show above and below the playing one
    private var slide = Spring(), rise = Spring()    // how far the page has been moved, in points
    private var from: Float = 0                      // where it was when the finger took it
    private var way = [1, 1]                         // which way each axis is going: 1 the next, -1 the previous
    private var settled = true
    private var fresh: Float = 1                     // how far the farthest cover, new since the last album change, has come in
    private var missed: CGFloat = 0                  // how far the finger went while the other axis was still on its way home

    // ----- The song -----
    private var heard = 0.0                          // where in the song the picture is; follows the sound smoothly
    private var moment = SongMap.Moment()
    private var fast = [Float](repeating: 0, count: 16)
    private var sleep = Spring(value: 0, velocity: 0, target: 0, response: 0.24)        // 0 playing, 1 paused
    private var grip = CGPoint.zero

    private var panUndecided = false, axisLocked = false
    private var beside = false, lifting = false     // the drag began beside the covers; and it lifts the page off the queue
    private var dragAxis = -1                       // 0: songs sideways, 1: albums up and down
    private var dragStart: CGFloat = 0
    private var overLine = false                    // the drag has gone far enough to change something
    private var restartBack = false
    private var calm = Spring()                     // 1: the song is being wound, and the letters keep still
    private var lastSerial = -1, lastQueue = -1
    private var expecting = false

    // ----- The layout, in points -----
    private var side: Float = 300, middle = SIMD2<Float>(0, 0), split: Float = 0
    private var titleBox = SIMD4<Float>.zero, printBox = SIMD4<Float>.zero, labelBox = SIMD4<Float>.zero
    private static let margin: Float = 16
    private var gapX: Float { plan.page }
    private var gapY: Float { side }                 // the travel that deals one cover off the stack
    private static let rows = 13, columns = 6

    init() {
        wardrobe = renderer.map { Wardrobe(device: $0.device) }
        super.init(frame: .zero)
        metal.device = renderer?.device
        metal.pixelFormat = StageRenderer.pixelFormat
        metal.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        metal.preferredDynamicRange = .high
        metal.isOpaque = true
        metal.framebufferOnly = true
        metal.maximumDrawableCount = 3
        backgroundColor = .black
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
        let hold = Hold(target: self, action: #selector(held))
        hold.down = { _ in Panels.shared.ready(Player.shared.current) }
        addGestureRecognizer(hold)
        isAccessibilityElement = true
        accessibilityTraits = [.image, .allowsDirectInteraction]
        accessibilityHint = "Tap to go back to the list. Swipe sideways for another song, up or down for another album."
        wardrobe?.changed = { [weak self] in self?.wake() }
        for (name, gone) in [(UIApplication.didEnterBackgroundNotification, true), (UIApplication.willEnterForegroundNotification, false), (UIApplication.didBecomeActiveNotification, false)] {
            watch.all.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.away = gone; self?.refreshNeighbours() } })
        }
        Motion.shared.changed = { [weak self] in self?.wake() }
        Colours.shared.changed = { [weak self] in self?.reprint() }
        Lift.shared.moves = { [weak self] in self?.wake() }
        Lift.shared.seen = { [weak self] in Lift.shared.aside ? Lift.shared.y : self.map { -$0.convert(CGPoint.zero, to: nil).y } ?? 0 }
    }
    required init?(coder: NSCoder) { fatalError() }

    // ----- Being on screen -----

    func place(_ p: [StagePlan], barTop: CGFloat) {
        guard p != plans || barTop != self.barTop else { return }
        plans = p; self.barTop = barTop
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, let first = plans.first else { return }
        let scale = window?.screen.scale ?? traitCollection.displayScale
        contentScaleFactor = scale
        metal.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        take(plans.count > 1 ? StagePlan.mix(first, plans[1], fold) : first)
        wardrobe?.room(plans.map { p in
            Wardrobe.Room(title: CGSize(width: CGFloat(p.title.z), height: CGFloat(p.title.w)),
                          print: Credits.Room(width: CGFloat(p.print.z), label: CGFloat(p.label.w), foot: CGFloat(p.print.w), who: p.lead == 0 ? CGFloat(p.label.z) : nil, signs: Credits.heart * (signed ? 2 : 1)))
        }, scale: scale)
        grip = CGPoint(x: CGFloat(middle.x), y: CGFloat(middle.y))
        // While a window is being resized the letters are not set anew at every step of it.
        sizing?.cancel()
        if laid { sizing = Task { [weak self] in if (try? await Task.sleep(for: .milliseconds(120))) != nil { self?.refreshNeighbours(); self?.wake() } } } else { laid = true; refreshNeighbours() }
        wake()
    }
    /// The player shows a sign for the download: the album's name leaves room for it.
    var signed = FarState.shared.signed { didSet { if signed != oldValue { setNeedsLayout() } } }
    private var laid = false, sizing: Task<Void, Never>?
    private func take(_ p: StagePlan) {
        plan = p
        side = p.side; middle = SIMD2(p.centre, p.middle); split = p.split
        printBox = p.print; labelBox = p.label; titleBox = p.title
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { link?.invalidate(); link = nil }
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { setActive(active, force: true) }
    }

    var isDrawing: Bool { active && window != nil }
    private let watch = Listeners()

    /// With the app out of sight the songs change without covers, letters or maps being made ready for them. What is missing then is made on the way back.
    private var away = UIApplication.shared.applicationState == .background

    func setActive(_ on: Bool, force: Bool = false) {
        guard on != active || force else { return }
        active = on
        guard window != nil, renderer != nil else { return }
        if on {
            if link == nil {
                let l = CADisplayLink(target: self, selector: #selector(tick))
                l.add(to: .main, forMode: .common)
                link = l
                run(at: Thrift.motion)
            }
            lastTarget = 0
            heard = player.time
            sleep.target = player.isPlaying ? 0 : 1
            sleep.value = sleep.target; sleep.velocity = 0
            refreshNeighbours()
            render()                                      // now, not at the link's next turn: the sheet is already rising
            wake()
            #if DEBUG || TRIALS
            if Trial.has("-demo") { Demo.run(self) }
            if Trial.has("-load") { Load.run(self) }
            if Load.resting { Load.rest(self) }
            #endif
        } else {
            link?.isPaused = true
            AppModel.shared.stageInTransit = false
            settleEverything()
            if UIApplication.shared.applicationState != .background { render() }          // left showing the right page, at rest, for when it rises again
        }
    }

    private func wake() {
        needsDraw = true
        if active { link?.isPaused = false }
    }

    // ----- What the player is doing -----

    func sync(track: Track?, change: TrackChange, playing: Bool, queue: Int) {
        sleep.target = playing ? 0 : 1
        defer { lastQueue = queue }
        if change.serial != lastSerial {
            lastSerial = change.serial
            let mine = expecting && act.track == track
            expecting = false
            if mine {}
            else if active, window != nil, change.dir != 0, change.axis == 0, act.track != nil, let track, dragAxis < 0 {
                row[change.dir] = Act(track)                            // the song ended, or a button on the headphones: the same swipe, by itself
                way[0] = change.dir
                grip = CGPoint(x: CGFloat(middle.x), y: CGFloat(middle.y))
                commitSong(change.dir, velocity: 0)
            } else { show(track) }
            refreshNeighbours()
            accessibilityLabel = track.map { "\($0.title), \($0.byline)" } ?? "Nothing playing"
        } else if act.track == nil, let track { show(track); refreshNeighbours() }
        else if queue != lastQueue { refreshNeighbours() }                 // the same song, but another one comes after it
        wake()
    }

    private func show(_ t: Track?) {
        act = Act(t); act.lift = 1
        settleEverything()
        heard = player.time
    }

    private func settleEverything() {
        dragAxis = -1
        row = [:]; column = [:]
        slide = Spring(); rise = Spring()
        settled = true
    }

    /// Have the four neighbours dressed before a finger asks for them.
    private func refreshNeighbours() {
        guard !away, active || act.track != nil else { return }
        peeks = [:]
        for d in [1, -1] { if let t = player.peekGroup(d), t != act.track { peeks[d] = t } }
        let onStage = (Array(row.values) + Array(column.values)).compactMap(\.track)
        let needed = [act.track, player.peekTrack(1), player.peekTrack(-1), peeks[1], peeks[-1]].compactMap { $0 } + onStage
        wardrobe?.keep(needed)
        for t in needed {
            wardrobe?.want(t, playing: t == act.track)
            if ArtStore.shared.cachedPalette(t) == nil {
                Task { let p = await ArtStore.shared.palette(t); recolour(t, p) }
            }
        }
    }

    /// A cover's colours have arrived after its page was already on stage.
    private func recolour(_ t: Track, _ p: Palette) {
        for a in [act] + Array(row.values) + Array(column.values) where a.track == t { a.dress(p) }
        wake()
    }

    /// Colours are made in another way from now on.
    private func reprint() {
        for a in [act] + Array(row.values) + Array(column.values) { if let p = ArtStore.shared.cachedPalette(a.track) { a.dress(p) } }
        refreshNeighbours(); wake()
    }

    // ----- Fingers -----

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        // While the page still rises it is under the finger with a place that was not meant: the second of two quick taps on the mini player would shut it again.
        guard dragAxis < 0, convert(CGPoint.zero, to: nil).y < 24, g.location(in: self).y < barTop else { return }
        Haptics.shared.play(.tick)
        onTap()
    }
    @objc private func held(_ g: UIGestureRecognizer) { if g.state == .began { (g as? Hold)?.take(); Panels.felt(); onHold() } }

    private func onCovers(_ p: CGPoint) -> Bool {
        abs(p.x - CGFloat(middle.x)) < CGFloat(side) / 2 + 12 && abs(p.y - CGFloat(middle.y)) < CGFloat(side) / 2 + CGFloat(Self.peek[1]) + 4
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: window), v = g.velocity(in: window)             // the page itself may be moving under the finger
        switch g.state {
        case .began:
            let at = g.location(in: self)
            if slide.value == 0, rise.value == 0 { grip = at }                    // caught on its way, the page keeps its strips
            // Only the covers are swiped to change what plays.
            beside = !onCovers(CGPoint(x: at.x - t.x, y: at.y - t.y))
            panUndecided = true; axisLocked = false; lifting = false
            if beside { aside(g, t, v) } else { decide(g, t, v) }
        case .changed:
            if lifting { Lift.shared.moved((plans.count > 1 ? t.x : t.y) - dragStart); return }
            if panUndecided { if beside { aside(g, t, v) } else { decide(g, t, v) }; return }
            guard dragAxis >= 0 else { return }
            reconsider(t)
            dragMoved((dragAxis == 0 ? t.x : t.y) - dragStart)
        case .ended:
            if panUndecided { if beside { aside(g, t, v, now: true) } else { decide(g, t, v, now: true) } }          // a flick too short to have been read yet
            if lifting { lifting = false; Lift.shared.ended(plans.count > 1 ? v.x : v.y); return }
            guard dragAxis >= 0 else { return }
            let speed = dragAxis == 0 ? v.x : v.y
            var gone = (dragAxis == 0 ? t.x : t.y) - dragStart
            if abs(gone) < 1, abs(speed) > 1 { gone = speed < 0 ? -1 : 1 }      // read only now, on its last point: the way it is going says which song
            dragMoved(gone)                                                     // so that the page it leads to is there
            dragEnded(gone, velocity: speed)
        case .cancelled, .failed:
            panUndecided = false
            if lifting { lifting = false; Lift.shared.ended(0) }
            if dragAxis >= 0 { dragEnded(0, velocity: 0) }
        default: break
        }
    }

    /// Begun beside the covers: upwards it lifts the page off the queue, and down again while that is open. Any other way it goes back.
    private func aside(_ g: UIPanGestureRecognizer, _ t: CGPoint, _ v: CGPoint, now: Bool = false) {
        let gone = hypot(t.x, t.y), speed = hypot(v.x, v.y)
        guard now || gone >= 14 else { return }
        panUndecided = false
        var dx = abs(t.x) / max(gone, 1), dy = abs(t.y) / max(gone, 1)
        if speed > 100 { dx += abs(v.x) / speed; dy += abs(v.y) / speed }
        if plans.count > 1 {
            // Two pages: the queue comes in from the right, and goes back there.
            if dx > dy * 1.2, t.x < 0 || Lift.shared.open { lifting = true; dragStart = t.x; Lift.shared.began(); return }
            if !now { g.isEnabled = false; g.isEnabled = true }
            onTap()
            return
        }
        if dy * 1.25 >= dx, t.y < 0 || Lift.shared.open {
            lifting = true; dragStart = t.y
            Lift.shared.began()
        } else {
            if !now { g.isEnabled = false; g.isEnabled = true }
            onTap()
        }
    }

    /// Which way is this swipe going? Not asked of its first few points: a thumb sets off on an arc,
    /// and a swipe up or down starts out leaning sideways. The answer waits until the finger has gone
    /// 16 points, goes by where it is heading (its velocity) as much as by where it has been, and
    /// gives up-and-down the benefit of the doubt: sideways has to lead clearly.
    private func decide(_ g: UIPanGestureRecognizer, _ t: CGPoint, _ v: CGPoint, now: Bool = false) {
        let gone = hypot(t.x, t.y), speed = hypot(v.x, v.y)
        guard now || gone >= 16 else { return }
        panUndecided = false
        var dx = abs(t.x) / max(gone, 1), dy = abs(t.y) / max(gone, 1)
        if speed > 100 { dx += abs(v.x) / speed; dy += abs(v.y) / speed }
        let axis = dx > dy * 1.25 ? 0 : 1
        dragStart = axis == 0 ? t.x : t.y                    // the points it took to read the swipe are not a jump
        dragBegan(axis)
    }

    /// Early in a swipe the reading can still be put right: if the finger turns out to be travelling
    /// across the way it was read, the swipe changes over before anything has been decided by it.
    private func reconsider(_ t: CGPoint) {
        guard !axisLocked, dragAxis == 0 || dragAxis == 1 else { return }
        let along = abs(dragAxis == 0 ? t.x : t.y), across = abs(dragAxis == 0 ? t.y : t.x)
        if along > 52 { axisLocked = true; return }
        guard across > 26, across > along * 1.6 else { return }
        let other = 1 - dragAxis
        dragEnded(0, velocity: 0)                            // what the misread swipe had moved goes back: only a few points, so at once
        if other == 1 { slide = Spring(); row = [:] } else { rise = Spring(); column = [:] }
        dragStart = other == 0 ? t.x : t.y
        dragBegan(other)
        axisLocked = true
    }

    // ----- Changing songs and albums -----

    func dragBegan(_ axis: Int) {
        dragAxis = axis
        overLine = false; missed = 0
        if axis == 0 {
            from = slide.value; slide.target = slide.value; slide.velocity = 0       // it is taken where it is, even on its way somewhere
            // The usual rule of a "previous" button, decided when the finger lands.
            restartBack = player.time > 3 || player.peekTrack(-1) == nil
        } else {
            from = rise.value; rise.target = rise.value; rise.velocity = 0
        }
        Haptics.shared.prepare()
        wake()
    }

    func dragMoved(_ offset: CGFloat) {
        guard dragAxis >= 0 else { return }
        if (dragAxis == 1 ? slide.value : rise.value) != 0 { missed = offset; wake(); return }       // only one axis can be shown: this one sets off when the other is home
        let total = Float(offset - missed), next = total < 0 ? 1 : -1                // 1: the next one is coming in
        var able = true
        if dragAxis == 0 {
            var n = player.peekTrack(next)
            if next == -1 && restartBack { n = nil }
            if let n { if row[next]?.track != n { row[next] = Act(n); wardrobe?.want(n) } }
            else { able = next == -1 && player.current != nil }
            slide.value = from + (n != nil ? total : total * 0.25)          // nothing that way (or the same song again): it resists
            slide.target = slide.value
            if abs(from) < 1 { way[0] = next }
        } else {
            let n = player.peekGroup(next)
            if let n { if column[next]?.track != n { column[next] = Act(n); wardrobe?.want(n) } } else { able = false }
            rise.value = from + (n != nil ? total : total * 0.2)
            rise.target = rise.value
            if abs(from) < 1 { way[1] = next }
        }
        let over = able && abs(total) > (dragAxis == 0 ? 64 : 72)
        if over != overLine { overLine = over; Haptics.shared.play(over ? .give : .detent) }       // felt: from here on, letting go changes it
        wake()
    }

    func dragEnded(_ offset: CGFloat, velocity v: CGFloat) {
        guard dragAxis >= 0 else { return }
        let axis = dragAxis
        dragAxis = -1
        let total = Float(offset - missed), speed = Float(v)
        let next = total < 0 ? 1 : -1
        let sameWay = (speed < 0) == (total < 0)
        let far = (abs(total) > (axis == 0 ? 64 : 72) || (abs(speed) > 260 && sameWay)) && !(abs(speed) > 250 && !sameWay)
        wake()
        if axis == 0 {
            slide.target = 0; slide.velocity = speed; slide.response = 0.24
            if far && next == -1 && restartBack && player.current != nil {       // from the beginning
                player.seek(to: 0)
                slide.velocity = 0
                Haptics.shared.play(.tick)
                return
            }
            if far, let p = row[next], p.track == player.peekTrack(next) {
                expecting = true
                if player.step(next) { commitSong(next, velocity: speed); return }
                expecting = false
            }
            if far { slide.velocity = 0; Haptics.shared.play(.edge) }
        } else {
            rise.target = 0; rise.velocity = speed; rise.response = 0.26
            if far, column[next] != nil, player.peekGroup(next) != nil {
                expecting = true
                if player.stepGroup(next) { commitAlbum(next, velocity: speed); return }
                expecting = false
            }
            if far { rise.velocity = 0; Haptics.shared.play(.edge) }
        }
    }

    /// Everyone on this axis moves up one place; the page carries on from where it is.
    private func shift(_ all: [Int: Act], _ next: Int) -> [Int: Act] {
        var out: [Int: Act] = [:]
        for (k, a) in all where abs(k - next) <= 2 && k != next { out[k - next] = a }
        out[-next] = act
        return out
    }

    private func commitSong(_ next: Int, velocity: Float) {
        guard let p = row[next] else { return }
        act.lift *= awake                                    // it leaves in the pose it has
        row = shift(row, next)
        act = p
        column = [:]
        slide.value += Float(next) * gapX
        slide.target = 0; slide.velocity = min(0, velocity * Float(next)) * Float(next) - Float(next) * 500; slide.response = 0.30
        landed()
    }

    private func commitAlbum(_ next: Int, velocity: Float) {
        guard let p = column[next] else { return }
        act.lift *= awake
        if column[-next] == nil, let t = peeks[-next] { column[-next] = Act(t) }       // the cover on the far side goes out with the rest
        column = shift(column, next)
        fresh = 0
        act = p
        row = [:]; slide = Spring()
        rise.value += Float(next) * gapY
        rise.target = 0; rise.velocity = min(0, velocity * Float(next)) * Float(next) - Float(next) * 300; rise.response = 0.32
        landed()
    }

    private func landed() {
        settled = false
        heard = player.time
        refreshNeighbours()
        wake()
    }

    // ----- One frame -----

    @objc private func tick(_ l: CADisplayLink) {
        let dt = lastTarget == 0 ? Float(l.targetTimestamp - l.timestamp) : Float(min(0.05, max(0.002, l.targetTimestamp - lastTarget)))
        if lastTarget != 0 { renderer?.stats.tick(interval: l.timestamp - lastStamp, expected: l.targetTimestamp - l.timestamp) }
        lastTarget = l.targetTimestamp; lastStamp = l.timestamp
        let moving = advance(dt)
        AppModel.shared.stageInTransit = dragAxis >= 0 || slide.value != 0 || rise.value != 0
        if moving || needsDraw { render() }
        if !moving { l.isPaused = true; lastTarget = 0 }      // nothing plays and nothing moves: no frames at all until something does
        run(at: quick || l.timestamp - touched < 0.4 ? Thrift.motion : Thrift.poster)
    }

    private func run(at range: CAFrameRateRange) {
        if let link, link.preferredFrameRateRange != range { link.preferredFrameRateRange = range }
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        touched = CACurrentMediaTime()
        if active { run(at: Thrift.motion) }
    }
    private var quick: Bool {
        dragAxis >= 0 || slide.value != 0 || rise.value != 0 || player.isScrubbing || calm.value != calm.target || sleep.value != sleep.target
    }

    /// Step everything by `dt`. Returns whether anything is still moving.
    private func advance(_ dt: Float) -> Bool {
        let playing = player.isPlaying, still = Motion.shared.still
        let was = heard
        if playing { heard += Double(dt); if !player.isScrubbing, !still { act.turn += dt * 0.55 } }
        let off = player.time - heard
        heard += abs(off) > 2 && !player.isScrubbing ? off : off * Double(1 - exp(-dt / (abs(off) > 0.25 ? 0.05 : 0.5)))       // from the beginning again: at once
        var moving = !still && (playing || abs(heard - was) > 0.0005) || dragAxis >= 0          // a print is drawn once
        func go(_ m: Bool) { if m { moving = true } }

        if let map = wardrobe?.map(act.track) { map.read(heard, into: &moment) } else { moment = SongMap.Moment() }
        for b in 0..<16 { fast[b] += (moment.bands[b] - fast[b]) * (1 - exp(-dt / (moment.bands[b] > fast[b] ? 0.012 : 0.07))) }
        let winding = player.isScrubbing
        calm.target = winding ? 1 : 0; calm.response = winding ? 0.22 : 0.5
        go(calm.settle(dt, 0.002))
        let score = wardrobe?.score(act.track) ?? act.spare
        if still { act.keep(score, Double(dt)) } else { act.print(score, heard, Double(dt), unhurried: winding) }
        if act.since < 0.4 { moving = true }
        listen(dt)

        if dragAxis != 0 {
            if dragAxis == 1 { slide.response = 0.12 }                       // the finger wants the other axis: this one hurries home
            go(slide.settle(dt, 0.2))
            if slide.value == 0 { row = [:] }
        }
        if dragAxis != 1 {
            if dragAxis == 0 { rise.response = 0.12 }
            go(rise.settle(dt, 0.2))
            if rise.value == 0, !column.isEmpty { column = [:]; refreshNeighbours() }
        }
        if !settled, abs(slide.value) < 16, abs(rise.value) < 14 {
            settled = true
            if active { Haptics.shared.play(column.isEmpty ? .land : .splash) }
        }
        go(sleep.settle(dt, 0.002))
        if fresh < 1 { fresh = min(1, fresh + dt / 0.15); moving = true }
        return moving
    }

    /// What sounds pushes the letters: the lowest line belongs to the bass, the top one to the cymbals, whatever
    /// lies between to the voices, and either end of a line to its own half of that. It is what stands out from the
    /// last few seconds that pushes; it strikes at once and falls away quickly. Smoothing it further, even from
    /// knowledge of what comes next, was tried and looked out of time with the song.
    private func listen(_ dt: Float) {
        let n = min(4, max(1, wardrobe?.title(act.track, set)?.lines ?? 1)), width = 16 / n
        act.lift += (1 - act.lift) * (1 - exp(-dt / 0.12))
        for i in 0..<n {
            for end in 0..<2 {
                let lo = n == 1 ? end * 8 : (n - 1 - i) * width + end * (width / 2), hi = lo + (n == 1 ? 8 : max(1, width / 2))
                var sum: Float = 0, top: Float = 0
                for b in lo..<min(16, hi) { sum += moment.bands[b]; top = max(top, moment.bands[b]) }
                let loud = (sum / Float(hi - lo) + top) / 2, k = i * 2 + end
                act.usual[k] += (loud - act.usual[k]) * (1 - exp(-dt / 2))
                let want = player.isPlaying ? min(1, max(0, 0.3 * loud + 1.5 * (loud - act.usual[k] * 0.92))) : 0
                act.push[k] += (want - act.push[k]) * (1 - exp(-dt / (want > act.push[k] ? 0.022 : 0.15)))
            }
        }
    }

    /// Where the lines of a title are cut: its own standing pose, and on top of that what the song does to it.
    private func cuts(_ a: Act, _ n: Int) -> (left: [Float], right: [Float]) {
        let still = PosterType.cuts(n, turn: 0, seed: a.look.seed, lean: 0.34)
        let k = Motion.shared.still ? 0 : a.lift * (a === act ? awake : 1)
        if n <= 1 {
            func top(_ rest: Float, _ p: Float) -> Float { max(0, mix(rest, 0.46 * (1 - p), k * 0.85)) }
            return ([top(still.left[0], a.push[0]), 1], [top(still.right[0], a.push[1]), 1])
        }
        func edge(_ rest: [Float], _ end: Int) -> [Float] {
            var mean: Float = 0
            for i in 0..<n { mean += a.push[i * 2 + end] / Float(n) }
            var share = [Float](repeating: 0, count: n), sum: Float = 0
            for i in 0..<n { share[i] = (rest[i + 1] - rest[i]) * exp(2.1 * k * (a.push[i * 2 + end] - mean)); sum += share[i] }
            var out: [Float] = [0]
            for s in share { out.append(out.last! + s / sum) }
            out[n] = 1
            return out
        }
        return (edge(still.left, 0), edge(still.right, 1))
    }
    private func s1(_ sleep: Float) -> Float { 1 - max(0, min(1, sleep)) }
    private var awake: Float { (1 - max(0, min(1, calm.value))) * s1(sleep.value) }

    // ----- Laying it out -----

    /// How far a strip has got when the finger has gone `u` (1: a whole page). The strips `far` from the finger set off later and all arrive together.
    private func strip(_ u: Float, _ way: Int, _ far: Float) -> Float {
        if u == 0 { return 0 }
        let k = Float(way), v = u * k                                         // measured so that going on is downwards, from 0 to -1
        let whole = floor(v), gone = 1 - (v - whole)                         // how much of this change is done
        let lag = Motion.shared.still ? 1 : 1 + 0.17 * min(far, 6)
        return k * (whole + 1 - pow(gone, lag))
    }

    private static let peek: [Float] = [0, 44, 52]                            // how much of a card shows past the top one, by its place in the stack
    private static let size: [Float] = [1, 0.88, 0.74]

    /// Where the card `d` places from the top of the stack lies (its middle's height), and how large it is.
    private func lie(_ d: Float) -> (y: Float, size: Float) {
        let a = min(2, abs(d)), i = min(1, Int(a)), f = a - Float(i)
        let size = mix(Self.size[i], Self.size[i + 1], f)
        func rest(_ i: Int) -> Float { side / 2 + Self.peek[i] - side * Self.size[i] / 2 }
        var y = mix(i == 0 ? 0 : rest(i), rest(i + 1), f)
        if a < 1 {                                                              // off the top of the stack and round to the back: clear of the others half way
            let half = side * (1 + mix(1, Self.size[1], 0.5)) / 4 + 14
            y = a < 0.5 ? mix(0, half, a * 2) : mix(half, rest(1), (a - 0.5) * 2)
        }
        return (d < 0 ? -y : y, size)
    }

    private func render() {
        guard let renderer, bounds.width > 0 else { return }
        needsDraw = false
        let W = Float(bounds.width), H = Float(bounds.height)
        var s = StageDraw()
        let folded = fold
        if plans.count > 1 { take(StagePlan.mix(plans[0], plans[1], folded)) }
        s.size = SIMD2(W, H); s.split = split; s.middle = middle; s.right = plan.right; s.strip = plan.strip; s.page = plan.page
        s.awake = 1 - max(0, min(1, sleep.value)) * 0.86
        let still = Motion.shared.still
        s.bands = still ? [Float](repeating: 0.6, count: 16) : fast
        let light = min(1.4, Float((window?.screen.currentEDRHeadroom ?? 1) - 1) * 0.7) + 0.12
        let colour = 1 - max(0, min(1, sleep.value))

        func add(_ a: Act) -> Int {
            var p = a.page
            if a !== act { a.wait(wardrobe?.score(a.track) ?? a.spare) }
            p.at = Float(a.roll & 63) + 64 - Float(pow(1 - min(1, a.since / Score.quick), 3))        // the rows are kept in a ring of 64
            p.steps = a.rows
            p.flash = a === act && !still ? Float(exp(-a.since / 0.10)) * light * s.awake * (1 - calm.value) : 0
            // Folding, the letters of one page go down on their line, and those of the other get up.
            let up = folded == 0 ? 1 : folded < 0.5 ? max(0, 1 - folded / 0.42) : max(0, (folded - 0.58) / 0.42)
            if up > 0, let art = wardrobe?.title(a.track, set) {
                p.type.append(TypeDraw(art: art, box: SIMD4(titleBox.x, titleBox.y + titleBox.w * (1 - up), titleBox.z, titleBox.w * up), cuts: cuts(a, art.lines), gap: 6, colour: a.type))
            }
            if up > 0.02, let c = wardrobe?.print(a.track, set) {
                func plain(_ art: TypeArt, _ box: SIMD4<Float>, _ colour: SIMD4<Float>) { p.type.append(TypeDraw(art: art, box: box, cuts: ([0, 1], [0, 1]), gap: 0, colour: colour)) }
                if let who = c.who {
                    plain(who, SIMD4(labelBox.x + (labelBox.z - c.whoWidth) * plan.lead, labelBox.y, c.whoWidth, labelBox.w), a.type)
                }
                if let album = c.album { plain(album, SIMD4(printBox.x, printBox.y, c.albumWidth, printBox.w), a.type) }
                if let number = c.number {
                    let box = SIMD4(printBox.x + printBox.z - printBox.w, printBox.y, printBox.w, printBox.w)
                    let kind: [(Float, Float)] = [(12, 0.17), (10, 0.2), (14, 0.14), (11, 0.19)]
                    let (petals, depth) = kind[a.look.seed & 3]
                    p.shapes.append(ShapeDraw(box: box, petals: petals, depth: depth, turn: a.turn, colour: a.badge))
                    plain(number, box, a.numeral)
                }
            }
            s.pages.append(p)
            return s.pages.count - 1
        }
        func card(_ a: Act?, _ t: Track?, at m: SIMD2<Float>, _ size: Float, back: Float = 0, away: Float = 1, fade: Float = 1, window: SIMD4<Float>? = nil) {
            if back == 0, away == 0, Flight.shared.hides == Flight.player { return }          // it is still on its way here
            let w = side * size
            let there = fade * min(1, 2 - back) * (1 - 0.4 * min(1, back) * (1 - colour))              // while the song rests, the ones behind step back
            s.cards.append(CardDraw(at: m - SIMD2(w / 2, w / 2), side: w, cover: wardrobe?.cover(t), there: there,
                                    colour: 1 - (1 - colour) * max(0, 1 - away), ink: (a ?? act).ink, paper: (a ?? act).paper, window: window))
        }

        let x = slide.value / gapX, y = rise.value / gapY, turning = x != 0 || y != 0
        if AppModel.shared.turning != turning { AppModel.shared.turning = turning }
        // With the queue standing open only the foot of the page shows. A good piece more is drawn, for the moment it comes down again.
        let gone = Lift.shared.rested && !Lift.shared.aside ? max(0, min(H - 1, Float(Lift.shared.y) - 140)) : 0
        let me = add(act)
        if x == 0 && y == 0 {
            s.strips = [StripDraw(window: SIMD4(0, gone, W, H - gone), pages: [(me, .zero)])]
        } else if x != 0 {
            let beside = row.filter { abs(Float($0.key) + x) < 1.5 }.map { (slot: $0.key, page: add($0.value)) }
            let h = H / Float(Self.rows)
            for i in 0..<Self.rows {
                let top = h * Float(i), d = strip(x, way[0], abs(top + h / 2 - Float(grip.y)) / h) * plan.page
                s.strips.append(StripDraw(window: SIMD4(0, top, W, h), pages: ([(0, me)] + beside.map { ($0.slot, $0.page) }).map { ($0.1, SIMD2(d + Float($0.0) * plan.page, 0)) }))
            }
        } else {
            let beside = column.filter { abs(Float($0.key) + y) < 1.5 }.map { (slot: $0.key, page: add($0.value)) }
            let w = W / Float(Self.columns)
            for i in 0..<Self.columns {
                let left = w * Float(i), d = strip(y, way[1], abs(left + w / 2 - Float(grip.x)) / w * 1.6) * H
                s.strips.append(StripDraw(window: SIMD4(left, 0, w, H), pages: ([(0, me)] + beside.map { ($0.slot, $0.page) }).map { ($0.1, SIMD2(0, d + Float($0.0) * H)) }))
            }
        }

        // The stack, from the back. Upwards it is dealt; sideways every song has a whole stack of its own, which goes with its page.
        if x == 0 {
            var stack: [(d: Float, act: Act?, track: Track?)] = [(y, act, act.track)]
            for k in [-2, -1, 1, 2] {
                guard let t = column[k]?.track ?? (abs(k) == 1 ? peeks[k] : nil) else { continue }
                stack.append((Float(k) + y, column[k], t))
            }
            let still = y == 0 && Thrift.on                                    // then what lies under the front cover need not be drawn at all
            if still, Flight.shared.hides != Flight.player { s.hidden = SIMD4(middle.x - side / 2 + 1, middle.y - side / 2 + 1, middle.x + side / 2 - 1, middle.y + side / 2 - 1) }
            for c in stack.sorted(by: { abs($0.d) > abs($1.d) }) where abs(c.d) < 2 {
                let (oy, size) = lie(c.d)
                if gone > 0, middle.y + oy + side * size / 2 < gone { continue }
                let shows: SIMD4<Float>? = !still || c.d == 0 ? nil : c.d < 0 ? SIMD4(0, 0, W, middle.y - side / 2 + 1) : SIMD4(0, middle.y + side / 2 - 1, W, H)
                let fade = c.act == nil && c.d * Float(way[1]) > 1 ? fresh : 1
                card(c.act, c.track, at: middle + SIMD2(0, oy), size, back: abs(c.d), away: abs(c.d), fade: fade, window: shows)
            }
        } else {
            let h = H / Float(Self.rows), reach = side / 2 + Self.peek[1]
            for i in 0..<Self.rows {
                let window = SIMD4<Float>(0, h * Float(i), W, h), d = s.strips[i].pages[0].offset.x
                guard window.y < middle.y + reach, window.y + h > middle.y - reach else { continue }
                for (slot, a) in [(0, act)] + row.map({ ($0.key, $0.value) }) {
                    let ox = d + Float(slot) * plan.page
                    guard abs(ox) < plan.page else { continue }
                    for k in [-1, 1] {
                        guard let t = peeks[k] else { continue }
                        let (oy, size) = lie(Float(k)), half = side * size / 2
                        guard window.y < middle.y + oy + half, window.y + h > middle.y + oy - half else { continue }
                        card(nil, t, at: middle + SIMD2(ox, oy), size, back: 1, window: window)
                    }
                    card(a, a.track, at: middle + SIMD2(ox, 0), 1, away: abs(ox) / plan.page, window: window)
                }
            }
        }
        renderer.draw(s, scale: Float(contentScaleFactor), in: metal)
    }

    // ----- For the test driver (-demo): the same paths a finger takes -----

    fileprivate func script(axis: Int, distance: CGFloat, seconds: Double, velocity: CGFloat? = nil) async {
        grip = CGPoint(x: CGFloat(middle.x) + 40, y: CGFloat(middle.y) + 60)
        dragBegan(axis)
        let began = CACurrentMediaTime()
        while true {
            let p = min(1, (CACurrentMediaTime() - began) / seconds)
            dragMoved(distance * p)
            if p >= 1 { break }
            try? await Task.sleep(for: .milliseconds(4))
        }
        dragEnded(distance, velocity: velocity ?? distance / seconds)
    }

    var stats: Stats? { renderer?.stats }
    fileprivate var bass: Float { moment.bands[0..<4].reduce(0, +) / 4 }
    fileprivate var lean: [Float] { let c = cuts(act, max(1, wardrobe?.title(act.track, set)?.lines ?? 1)); return c.left + c.right }
}

#if DEBUG || TRIALS
/// A scripted run of every transition, with the frame pacing of each printed. Launch with -demo.
@MainActor
enum Demo {
    private static var running = false

    /// How the letters move over a few seconds: how often a line turns round, and how far it goes.
    private static func watch(_ view: StageView, _ seconds: Double) async -> String {
        var rows: [[Float]] = [], sound: [Float] = []; let began = CACurrentMediaTime()
        while CACurrentMediaTime() - began < seconds { rows.append(view.lean); sound.append(view.bass); try? await Task.sleep(for: .milliseconds(16)) }
        var turns = 0, way: Float = 0, far: Float = 0, low: Float = 1, high: Float = 0
        guard let n = rows.first?.count, n > 3 else { return "" }
        for c in stride(from: 1, to: n, by: n / 2) {
            var mark = rows[0][c]; way = 0
            for v in rows.map({ $0[c] }) {
                far = max(far, abs(v - mark)); low = min(low, v); high = max(high, v)
                if abs(v - mark) > 0.006 { let w: Float = v > mark ? 1 : -1; if way != 0, w != way { turns += 1 }; way = w; mark = v }
            }
        }
        // Against the bare sound of the bass: by how much the letters come after it, and how well they agree.
        var best: Float = -1, late = 0
        func score(_ d: Int) -> Float {
            var x: [Float] = [], y: [Float] = []
            for i in 0..<sound.count where i + d >= 0 && i + d < rows.count { x.append(sound[i]); y.append(1 - rows[i + d][n / 2 - 2]) }
            let mx = x.reduce(0, +) / Float(x.count), my = y.reduce(0, +) / Float(y.count)
            var a: Float = 0, b: Float = 0, c: Float = 0
            for i in x.indices { a += (x[i] - mx) * (y[i] - my); b += (x[i] - mx) * (x[i] - mx); c += (y[i] - my) * (y[i] - my) }
            return a / max(1e-6, (b * c).squareRoot())
        }
        for d in -20...30 { let v = score(d); if v > best { best = v; late = d } }
        return String(format: "turns/s %.1f, range %.2f, late by %.0f ms, agreement %.2f", Double(turns) / 2 / seconds, high - low, Double(late) * seconds / Double(rows.count) * 1000, best)
    }

    /// The song pulled to and fro, as a hand on the waveform does it.
    private static func wind(_ seconds: Double) async {
        let player = Player.shared, from = player.time, began = CACurrentMediaTime()
        player.isScrubbing = true
        while CACurrentMediaTime() - began < seconds {
            player.scrub(to: from + player.duration * 0.08 * sin((CACurrentMediaTime() - began) * 3))
            try? await Task.sleep(for: .milliseconds(8))
        }
        player.isScrubbing = false
        player.seek(to: from)
    }

    static func run(_ view: StageView) {
        guard !running else { return }
        running = true
        Task {
            try? await Task.sleep(for: .seconds(1))
            Player.shared.seek(to: Player.shared.duration * 0.4)         // into the thick of the song
            try? await Task.sleep(for: .seconds(1))
            let steps: [(String, Int, CGFloat, Double)] = [("playing", -1, 0, 1.5), ("wound by hand", -1, 0, 3), ("next song (drag left)", 0, -240, 0.30), ("next song (flick)", 0, -90, 0.08), ("previous song (drag right)", 0, 240, 0.30),
                                                           ("next album (drag up)", 1, -300, 0.40), ("next album (flick)", 1, -120, 0.10), ("previous album (drag down)", 1, 300, 0.40),
                                                           ("song, dropped back", 0, -50, 0.4), ("album, dropped back", 1, -55, 0.4)]
            for (name, axis, distance, seconds) in steps where !Trial.has("-title") {
                while !view.isDrawing { try? await Task.sleep(for: .milliseconds(300)) }      // not while the app is behind the lock screen
                if name.hasPrefix("previous song") { Player.shared.seek(to: 0) }
                view.stats?.begin(name)
                if name.hasPrefix("wound") { await wind(seconds) }
                if axis >= 0 { await view.script(axis: axis, distance: distance, seconds: seconds, velocity: name.contains("dropped") ? 0 : nil) }
                try? await Task.sleep(for: .milliseconds(1500))
                let line = "CADENCE-DEMO \(view.stats?.report() ?? "") | now: \(Player.shared.current?.title ?? "-") / \(Player.shared.current?.album ?? "-")"
                print(line); log.notice("\(line, privacy: .public)")
            }
            for part in [0.3, 0.5, 0.7] where Trial.has("-title") {
                Player.shared.seek(to: Player.shared.duration * part)
                try? await Task.sleep(for: .milliseconds(900))
                print("CADENCE-DEMO title at \(part): \(await watch(view, 5))")
            }
            Player.shared.pause()
            print("CADENCE-DEMO done")
            running = false
        }
    }
}
#endif
