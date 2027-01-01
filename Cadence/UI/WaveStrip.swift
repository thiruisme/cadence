// WaveStrip — the song's outline and a needle. The song begins at the left edge and stands still while the
// needle runs to the middle; from there on the needle stands still and the song moves. What has been played
// lies to the needle's left, in the loud ink; what is to come lies to its right. Swiped up it lifts the
// player's page off the queue, as beside it.
//
// Pulled by hand it follows the finger point for point, from wherever it is touched. Let go while
// it is moving it runs on a little and comes to a stop by itself; a finger catches it at any moment.
// The needle stays where it was, and the song may leave the edge. If it is far out for a second, both drift
// to the middle, where there is room either way. Let go, they return to their place.
// When the song rests the needle becomes a play sign in the middle; where the song is, its two inks tell. Pulled by hand, it is a needle again.
// The strip is two copies of one shape, each behind its own half of a window, so moving it costs nothing.

import SwiftUI
import UIKit

struct WaveStrip: UIViewRepresentable {
    var played: Color, ahead: Color, needle: Color
    var pitch: CGFloat = 5                          // from one bar to the next
    var tall: CGFloat = 58                          // how much of the view, from `top`, the bars take
    var top: CGFloat = 0
    var mirror: CGFloat = 0                         // how deep the reflection under them goes
    var overshoot: CGFloat = 0                      // how far the needle stands out over the bars
    var signs = false                               // the needle turns into a play sign when the song rests
    var live = true                                 // on screen
    var handles = true                              // can be pulled and tapped
    var bar = false                                 // in the bar at the foot of a page: pulled as anywhere, but a tap or a swipe up opens the player
    private let player = Player.shared

    init(played: Color, ahead: Color, needle: Color, pitch: CGFloat = 5, tall: CGFloat = 58, top: CGFloat = 0, mirror: CGFloat = 0, overshoot: CGFloat = 0, signs: Bool = false, live: Bool = true, handles: Bool = true, bar: Bool = false) {
        self.played = played; self.ahead = ahead; self.needle = needle
        self.pitch = pitch; self.tall = tall; self.top = top; self.mirror = mirror; self.overshoot = overshoot; self.signs = signs; self.live = live; self.handles = handles; self.bar = bar
    }

    /// A song is never shorter than the page: on a wide one its bars stand further apart, by whole points.
    static func pitch(_ least: CGFloat, across: CGFloat) -> CGFloat { max(least, (across / CGFloat(WAVE_N)).rounded(.up)) }

    func makeUIView(context: Context) -> WaveView { WaveView() }
    func updateUIView(_ v: WaveView, context: Context) {
        v.set(pitch: pitch, tall: tall, top: top, mirror: mirror, overshoot: overshoot)
        v.set(played: UIColor(played), ahead: UIColor(ahead), needle: UIColor(needle))
        v.signs = signs
        v.bar = bar
        v.isUserInteractionEnabled = handles
        v.isAccessibilityElement = handles
        v.wait(player.stalled)
        v.sync(player.current, playing: player.isPlaying, seeks: player.seekSerial, live: live)
    }
}

@MainActor
final class WaveView: UIView {
    private let windows = [CALayer(), CALayer()], strips = [CAShapeLayer(), CAShapeLayer()], echoes = [CAShapeLayer(), CAShapeLayer()], needle = CAShapeLayer()
    private let player = Player.shared
    private var link: CADisplayLink?
    private var pitch: CGFloat = 5, tall: CGFloat = 58, top: CGFloat = 0, mirror: CGFloat = 0, overshoot: CGFloat = 0
    private var track: Track?
    private var peaks: [UInt8]?
    private var loading: Task<Void, Never>?
    fileprivate var signs = false
    fileprivate var bar = false { didSet { if bar != oldValue { accessibilityTraits = bar ? [.adjustable, .updatesFrequently] : [.button, .adjustable, .updatesFrequently] } } }
    private var off: CGFloat = 0                     // how far the needle is from where the song has it: a hand has taken it there, and let go it returns
    private var far = 0.0, drift = 0.0               // how long the song has been far out, and how much of the way to the middle is done
    private var from: (at: CGFloat, gone: CGFloat)?  // where the needle was when the hand came, and how much of the song was behind it
    private var held: Bool { moved || glide != 0 || (touching && caught) }
    private var live = false, resting = false        // resting: the needle is a play sign
    private var sized = CGSize.zero, stale = false
    private var shown = 0.0                          // how far the song under the needle is, 0...1
    private var last: CFTimeInterval = 0
    private var span: CGFloat { CGFloat(WAVE_N) * pitch }

    // ----- The hand -----
    private var touchX: CGFloat = 0, grabbed = 0.0, moved = false, touching = false, began: CFTimeInterval = 0, caught = false
    private var down = CGPoint.zero, lifting = false                        // where the finger came down on screen; and it lifts the page
    private var trail: [(t: CFTimeInterval, x: CGFloat)] = []
    private var glide: CGFloat = 0                   // points a second, while it runs on by itself
    private var notch = 0

    init() {
        super.init(frame: .zero)
        isOpaque = false
        isMultipleTouchEnabled = false
        for i in 0..<2 {
            windows[i].masksToBounds = true
            strips[i].anchorPoint = .zero
            echoes[i].anchorPoint = .zero
            echoes[i].opacity = 0.32
            strips[i].addSublayer(echoes[i])
            windows[i].addSublayer(strips[i])
            layer.addSublayer(windows[i])
        }
        layer.addSublayer(needle)
        isAccessibilityElement = false
        accessibilityTraits = [.button, .adjustable, .updatesFrequently]
    }

    // ----- For whoever cannot see it: one button that plays and stops, and winds the song by ten seconds -----
    override var accessibilityLabel: String? { get { bar ? "Song position" : player.isPlaying ? "Pause" : "Play" } set {} }
    override var accessibilityValue: String? { get { "\(formatTime(player.time)) of \(formatTime(player.duration))" } set {} }
    override func accessibilityActivate() -> Bool { if bar { AppModel.shared.openPlayer() } else { player.toggle() }; return true }
    override func accessibilityIncrement() { player.seek(to: min(player.duration, player.time + 10)) }
    override func accessibilityDecrement() { player.seek(to: max(0, player.time - 10)) }
    required init?(coder: NSCoder) { fatalError() }

    func set(pitch: CGFloat, tall: CGFloat, top: CGFloat, mirror: CGFloat, overshoot: CGFloat) {
        guard pitch != self.pitch || tall != self.tall || top != self.top || mirror != self.mirror || overshoot != self.overshoot else { return }
        self.pitch = pitch; self.tall = tall; self.top = top; self.mirror = mirror; self.overshoot = overshoot
        stale = true
        setNeedsLayout()
    }

    func set(played: UIColor, ahead: UIColor, needle n: UIColor) {
        CATransaction.begin(); CATransaction.setAnimationDuration(0.2)
        strips[0].fillColor = played.cgColor; strips[1].fillColor = ahead.cgColor
        echoes[0].fillColor = played.cgColor; echoes[1].fillColor = ahead.cgColor; needle.fillColor = n.cgColor
        CATransaction.commit()
    }

    private var waits = false
    /// Its server is slow: the needle goes out and on again until there is something to hear.
    func wait(_ on: Bool) {
        guard on != waits else { return }
        waits = on
        guard on else { needle.removeAnimation(forKey: "wait"); return }
        let a = CAKeyframeAnimation(keyPath: "opacity")
        a.values = [1, 0.2]; a.keyTimes = [0, 0.5, 1]; a.calculationMode = .discrete
        a.duration = 0.9; a.repeatCount = .infinity; a.beginTime = CACurrentMediaTime() + 0.35          // a short wait is no news
        a.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 10)
        needle.add(a, forKey: "wait")
    }

    func sync(_ t: Track?, playing: Bool, seeks: Int, live: Bool) {
        let same = t == track
        if !same {
            // A finger that lies on it already goes on with the new song: a swipe to the next one and a pull can follow each other closely.
            let still = touching && !lifting ? trail.last?.x : nil, was = moved
            track = t
            letGo()
            if let still, t != nil { touching = true; caught = false; touchX = still; shown = now; if was { began = 0 } }          // and is no tap any more, once it has moved
            loading?.cancel()
            if let t {
                loading = Task { [weak self] in
                    // Known ones are there at once. While a new one is worked out it is a flat line, and not the last song's outline.
                    let flat = Task { [weak self] in try? await Task.sleep(for: .milliseconds(250)); if !Task.isCancelled, let self, self.track == t { self.peaks = nil; self.redraw(animated: true) } }
                    var p = await WaveformStore.shared.peaks(for: t)
                    if p == nil, t.isServed, t.file == nil { _ = await FarState.shared.whole(t); if !Task.isCancelled { p = await WaveformStore.shared.peaks(for: t) } }          // flat until all of it is here
                    flat.cancel()
                    guard !Task.isCancelled, let self else { return }
                    peaks = p
                    redraw(animated: true)
                }
            }
        }
        if live != self.live { self.live = live; if !live { letGo(landing: same) } else { shown = now } }
        run()
        turn()
    }

    /// The needle, or the play sign it turns into: four corners either way, two of which meet in the sign's tip.
    /// Between the two it is a short upright bar, as high as the sign (`half`).
    private func needlePath(_ sign: Bool, half: Bool = false) -> CGPath {
        let mid = (bounds.width / 2).rounded(), p = CGMutablePath()
        if half {
            let y = top + tall + 1, h: CGFloat = 25
            p.addLines(between: [CGPoint(x: mid - 5, y: y - h), CGPoint(x: mid + 5, y: y - h), CGPoint(x: mid + 5, y: y + h), CGPoint(x: mid - 5, y: y + h)])
        } else if sign {
            let y = top + tall + 1, h: CGFloat = 25, back = mid - 17, tip = CGPoint(x: mid + 27, y: y)
            p.addLines(between: [CGPoint(x: back, y: y - h), tip, tip, CGPoint(x: back, y: y + h)])
        } else {
            let y0 = top - overshoot, y1 = top + tall + mirror
            p.addLines(between: [CGPoint(x: mid - 1.5, y: y0), CGPoint(x: mid + 1.5, y: y0), CGPoint(x: mid + 1.5, y: y1), CGPoint(x: mid - 1.5, y: y1)])
        }
        p.closeSubpath()
        return p
    }

    private func turn(animated: Bool = true) {
        let sign = signs && track != nil && !player.isPlaying && !moved && glide == 0
        guard sign != resting || !animated else { return }
        let x = needle.position.x
        resting = sign
        place()
        let p = needlePath(sign)
        if animated {
            // The line draws in to a bar, and the bar opens into the sign; or back.
            let a = CAKeyframeAnimation(keyPath: "path")
            a.values = [needle.presentation()?.path ?? needle.path ?? p, needlePath(sign, half: true), p]
            a.keyTimes = [0, 0.45, 1]; a.duration = 0.34
            a.timingFunctions = [CAMediaTimingFunction(name: .easeIn), CAMediaTimingFunction(name: .easeOut)]
            a.preferredFrameRateRange = Thrift.motion
            needle.add(a, forKey: "path")
            if needle.position.x != x {
                let b = CABasicAnimation(keyPath: "position.x")
                b.isAdditive = true; b.fromValue = x - needle.position.x; b.toValue = 0; b.duration = 0.34; b.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                b.preferredFrameRateRange = Thrift.motion
                needle.add(b, forKey: "aside")
            }
        } else { needle.removeAnimation(forKey: "path") }
        CATransaction.begin(); CATransaction.setDisableActions(true); needle.path = p; CATransaction.commit()
        CATransaction.begin(); CATransaction.setAnimationDuration(animated ? 0.34 : 0)
        for w in windows { w.opacity = sign ? 0.5 : 1 }                // the song steps back behind the sign
        CATransaction.commit()
    }

    private var now: Double { let d = player.duration; return d > 0 ? min(1, max(0, player.time / d)) : 0 }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for w in windows { w.bounds.size.height = tall + mirror }
        CATransaction.commit()
        let other = stale || strips[0].path == nil               // the outline does not change with the width
        if bounds.size != sized || stale { sized = bounds.size; stale = false; turn(animated: false) }       // not on every pass: that would cut the needle's turn short
        if other { redraw(animated: false) }
        place()
    }

    private func redraw(animated: Bool) {
        let p = CGMutablePath(), q = CGMutablePath(), w = pitch * 0.62, gap: CGFloat = 2
        for i in 0..<WAVE_N {
            var a: CGFloat = 0
            if let peaks, peaks.count == WAVE_N { let v = CGFloat(peaks[i]) / 255; a = v * v }
            let h = max(w, tall * a)
            p.addRect(CGRect(x: CGFloat(i) * pitch + (pitch - w) / 2, y: tall - h, width: w, height: h))
            if mirror > 0 { q.addRect(CGRect(x: CGFloat(i) * pitch + (pitch - w) / 2, y: tall + gap, width: w, height: max(w, (mirror - gap) * a))) }
        }
        for (s, p) in [(strips[0], p), (strips[1], p), (echoes[0], q), (echoes[1], q)] {
            if animated, let old = s.presentation()?.path ?? s.path {        // one song's outline becomes the next one's
                let a = CABasicAnimation(keyPath: "path")
                a.fromValue = old; a.duration = 0.18; a.timingFunction = CAMediaTimingFunction(name: .easeOut)
                a.preferredFrameRateRange = Thrift.motion
                s.add(a, forKey: "path")
            }
            CATransaction.begin(); CATransaction.setDisableActions(true); s.path = p; CATransaction.commit()
        }
    }

    private func place() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let mid = (bounds.width / 2).rounded(), gone = CGFloat(shown) * span, dot = max(1, traitCollection.displayScale)
        let rest = min(mid, gone)
        if let from {
            off = from.at + (mid - from.at) * CGFloat(drift * drift * (3 - 2 * drift)) - rest
        }
        let at = rest + off, line = (at * dot).rounded() / dot         // the needle falls on whole dots
        windows[0].frame = CGRect(x: 0, y: top, width: line, height: tall + mirror)
        windows[1].frame = CGRect(x: line, y: top, width: max(0, bounds.width - line), height: tall + mirror)
        strips[0].position = CGPoint(x: at - gone, y: 0)
        strips[1].position = CGPoint(x: at - gone - line, y: 0)
        needle.position = CGPoint(x: resting ? 0 : max(1.5, line) - mid, y: 0)       // the sign stands in the middle, wherever the song is
        CATransaction.commit()
    }

    // ----- Moving with the song -----

    deinit { loading?.cancel() }          // it may be waiting for a song that is still on its way

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { link?.invalidate(); link = nil } else {
            away = UIApplication.shared.applicationState == .background
            run()
        }
    }

    /// In the background nothing is drawn. iOS is not to be relied on for that: while a song plays it lets the display link run on.
    private var away = false { didSet { if away != oldValue { if away { letGo(landing: true) }; run() } } }
    private let watch = Listeners()
    private func watchForeground() {
        guard watch.all.isEmpty else { return }
        for (name, gone) in [(UIApplication.didEnterBackgroundNotification, true), (UIApplication.willEnterForegroundNotification, false)] {
            watch.all.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.away = gone } })
        }
    }

    private func run() {
        guard window != nil else { return }
        watchForeground()
        let live = live && !away
        if link == nil {
            let l = CADisplayLink(target: self, selector: #selector(tick))
            l.add(to: .main, forMode: .common)
            link = l
        }
        let byHand = held || off != 0
        link?.preferredFrameRateRange = byHand ? Thrift.motion : idle
        if live, link?.isPaused == true { last = 0 }
        link?.isPaused = !live
    }

    private var idle: CAFrameRateRange { signs ? Thrift.ribbon : CAFrameRateRange(minimum: 10, maximum: 30, preferred: 20) }

    @objc private func tick(_ l: CADisplayLink) {
        #if DEBUG || TRIALS
        if Load.resting { Load.ribbonTicks += 1 }
        #endif
        if !held, off == 0, l.preferredFrameRateRange != idle { l.preferredFrameRateRange = idle }
        let dt = last == 0 ? 1.0 / 60 : min(0.1, l.timestamp - last)
        last = l.timestamp
        if let from, held, drift < 1 {
            let out = abs(CGFloat(shown) * span - from.gone) > 90          // about twenty seconds of a song
            if drift > 0 || (out && far > 1) { drift = min(1, drift + dt / 1.4); if moved { place() } } else { far = out ? far + dt : 0 }
        }
        if !held { from = nil; far = 0; drift = 0; off *= CGFloat(exp(-15 * dt)); if abs(off) < 0.3 { off = 0 } }
        if moved { return }                                             // the hand places it
        if glide != 0 {
            let k: CGFloat = 7.5
            shown -= Double(glide * CGFloat(1 - exp(-Double(k) * dt)) / k / span)
            glide *= CGFloat(exp(-Double(k) * dt))
            if shown <= 0 || shown >= 1 { shown = min(1, max(0, shown)); glide = 0; Haptics.shared.play(.edge) }
            if abs(glide) < 14 { glide = 0 }
            place(); follow()
            if glide == 0 { land() }
            return
        }
        let target = now, behind = target - shown
        if player.isPlaying, player.duration > 0 { shown += dt / player.duration }
        shown += behind * (1 - exp(-dt / (abs(behind) * Double(span) > 3 ? 0.045 : 0.4)))
        if abs(target - shown) * Double(span) < 0.05 { shown = target }
        place()
        if !player.isPlaying, shown == target, off == 0 { link?.isPaused = true; last = 0 }
    }

    // ----- The hand -----

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        caught = glide != 0                                            // it was still running: this touch stops it, and is not a tap
        glide = 0
        touching = true; moved = false; lifting = false
        touchX = t.location(in: self).x; began = t.timestamp
        down = t.location(in: nil)
        grabbed = shown
        trail = [(t.timestamp, touchX)]
        Haptics.shared.prepare()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard touching, let t = touches.first else { return }
        if !moved {
            let p = t.location(in: nil), dy = p.y - down.y
            if lifting {
                trail.append((t.timestamp, p.y)); trail.removeAll { t.timestamp - $0.t > 0.09 }
                Lift.shared.moved(dy)
                return
            }
            if abs(dy) > 12, abs(dy) > abs(p.x - down.x) * 1.2 {
                if caught { land(); caught = false }
                guard AppModel.shared.playerOpen else { touching = false; if bar, dy < 0 { AppModel.shared.openPlayer() }; return }          // on a page of the library there is nothing to leave
                guard !Lift.shared.aside, dy < 0 || Lift.shared.open else { touching = false; AppModel.shared.leavePlayer(); return }
                lifting = true; down = p; trail = [(t.timestamp, p.y)]
                Lift.shared.began()
                return
            }
        }
        guard player.duration > 0 else { return }
        let x = t.location(in: self).x
        if !moved {
            guard abs(x - touchX) > 5 else { return }
            moved = true
            touchX = x                                                 // the points it took to be sure are not a jump
            grabbed = shown
            if from == nil { let mid = (bounds.width / 2).rounded(), gone = CGFloat(shown) * span; from = (min(mid, gone) + off, gone) }
            player.isScrubbing = true
            run()
            turn()
        }
        for c in event?.coalescedTouches(for: t) ?? [t] { trail.append((c.timestamp, c.location(in: self).x)) }
        trail.removeAll { t.timestamp - $0.t > 0.09 }
        shown = min(1, max(0, grabbed - Double((x - touchX) / span)))
        if shown == 0 || shown == 1 { grabbed = shown; touchX = x }    // at an end the hand slips over it, and has it again the moment it turns back
        place(); follow()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard touching else { return }
        touching = false
        if lifting { endLift(); return }
        guard moved else {
            if caught { land() } else if let t = touches.first, t.timestamp - began < 0.6 { if bar { AppModel.shared.openPlayer() } else { player.toggle(); Haptics.shared.play(.give) } }
            return
        }
        moved = false
        if let a = trail.first, let b = trail.last, let t = touches.first, b.t - a.t > 0.012, t.timestamp - b.t < 0.06 {
            let v = (b.x - a.x) / CGFloat(b.t - a.t)
            if abs(v) > 220 { glide = max(-3600, min(3600, v)); last = 0; run(); return }
        }
        land()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard touching else { return }
        touching = false
        if lifting { endLift(); return }
        if moved || caught { moved = false; land() }
    }

    private func endLift() {
        lifting = false
        var speed: CGFloat = 0
        if let a = trail.first, let b = trail.last, b.t - a.t > 0.008 { speed = (b.x - a.x) / CGFloat(b.t - a.t) }
        Lift.shared.ended(speed)
    }

    /// The sound and the poster go where the strip is.
    private func follow() {
        guard player.current == track else { return }                  // the song has changed under the hand, and this has not been told yet
        player.scrub(to: shown * player.duration)
        let n = Int(shown * Double(WAVE_N) / 4)
        if n != notch { notch = n; Haptics.shared.play(.detent) }
    }

    private func land() {
        player.isScrubbing = false
        if player.current == track { player.seek(to: shown * player.duration) }
        Haptics.shared.play(.tick)
        run()
        turn()
    }

    /// The song has changed, or the player has gone: whatever the hand was doing is over. If the song goes on (`landing`),
    /// it does so from where the strip is.
    private func letGo(landing: Bool = false) {
        if lifting { endLift() }
        let wound = moved || glide != 0 || (touching && caught), to = shown * player.duration, song = track
        glide = 0; moved = false; touching = false
        player.isScrubbing = false
        if landing, wound { Task { if player.current == song { player.seek(to: to) } } }           // not in the middle of a view's update
    }
}
