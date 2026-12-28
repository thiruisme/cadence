// Flight — on an open iPhone Duo a cover is one thing. (On an iPad pages come and go as they do on the phone.) Tapped on the wall it flies to its place on the album's page, from there into the
// player, and all the way back; and the new page runs out from under it until it is the screen, with hard edges.
//
// The page that is left lies on top as a picture with a hole in it that grows (going back it is a piece that shrinks), and the
// cover over both. As soon as the new page is there it can be used, while the cover is still on its way.

import SwiftUI
import UIKit

@MainActor @Observable
final class Flight {
    static let shared = Flight()
    private(set) var hides: String?                          // the place whose own cover is not there yet
    @ObservationIgnored private var over: UIView?
    @ObservationIgnored private var turn = 0
    private static let long = 0.4, curve = CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.2, 1)

    static let player = "\u{1f}player", bar = "\u{1f}bar", home = "\u{1f}home"
    static func page(_ keys: [String]) -> String { "page " + keys.joined(separator: "\u{1f}") }
    static func tile(_ keys: [String]) -> String { "tile " + keys.joined(separator: "\u{1f}") }
    /// Where the cover lies in the player.
    @ObservationIgnored var stage = CGRect.zero

    var can: Bool { AppModel.shared.wide && UIDevice.current.userInterfaceIdiom == .phone && !Motion.shared.still && window != nil }
    private var window: UIWindow? { UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first }

    /// From `a` to `b`: `change` puts the other page there, at once.
    /// `opens`: it runs out from under the cover; else the page that is left shrinks back into it.
    func go(from a: String, to b: String, track: Track?, cover: Bool = true, opens: Bool, change: @escaping () -> Void) {
        func at_once(_ f: () -> Void) { var t = Transaction(); t.disablesAnimations = true; withTransaction(t, f) }
        guard can, let window, let start = place(a), start.intersects(window.bounds) else { change(); return }
        end()
        turn += 1
        let mine = turn, box = UIView(frame: window.bounds), art = UIImageView(frame: start)
        box.isUserInteractionEnabled = true                  // until the other page is there: a second tap is not meant for this one
        art.isUserInteractionEnabled = false
        if cover {
            if let now = window.resizableSnapshotView(from: start, afterScreenUpdates: false, withCapInsets: .zero) { now.frame = art.bounds; now.autoresizingMask = [.flexibleWidth, .flexibleHeight]; art.addSubview(now) }
            box.addSubview(art)
            if let track { Task { if let i = await ArtStore.shared.cgImage(track, px: 1024) { art.image = UIImage(cgImage: i); art.subviews.forEach { $0.removeFromSuperview() } } } }
        }
        window.addSubview(box); over = box
        Smooth.shared.hold(true, by: self)
        Task {
            if cover, !opens { at_once { hides = a }; Lift.shared.moves(); try? await Task.sleep(for: .milliseconds(40)) }          // the picture of this page is to be without its cover
            guard mine == turn else { change(); return }
            guard let old = window.snapshotView(afterScreenUpdates: false) else { change(); end(); return }          // no picture, no flight: and nothing is left lying over the page
            box.insertSubview(old, at: 0)
            at_once { hides = cover ? b : nil; change() }
            try? await Task.sleep(for: .milliseconds(35))                                                       // the other page is laid out
            guard mine == turn else { return }
            box.isUserInteractionEnabled = false
            let whole = window.bounds, target = place(b).flatMap { $0.intersects(whole) ? $0 : nil } ?? CGRect(x: whole.midX, y: whole.maxY, width: 1, height: 1)
            let mask = CAShapeLayer()
            func path(_ r: CGRect) -> CGPath { let p = CGMutablePath(); if opens { p.addRect(whole) }; p.addRect(r); return p }
            mask.fillRule = .evenOdd
            mask.path = path(opens ? whole : target)
            old.layer.mask = mask
            CATransaction.begin()
            CATransaction.setAnimationDuration(Self.long); CATransaction.setAnimationTimingFunction(Self.curve)
            CATransaction.setCompletionBlock { MainActor.assumeIsolated { if mine == self.turn { self.end() } } }
            let hole = CABasicAnimation(keyPath: "path"); hole.fromValue = path(opens ? start : whole); hole.toValue = mask.path; mask.add(hole, forKey: nil)
            if cover {
                UIView.performWithoutAnimation { art.frame = target }
                for (key, x, y) in [("position", NSValue(cgPoint: CGPoint(x: start.midX, y: start.midY)), NSValue(cgPoint: CGPoint(x: target.midX, y: target.midY))),
                                    ("bounds", NSValue(cgRect: CGRect(origin: .zero, size: start.size)), NSValue(cgRect: CGRect(origin: .zero, size: target.size)))] {
                    let m = CABasicAnimation(keyPath: key); m.fromValue = x; m.toValue = y; art.layer.add(m, forKey: key)
                }
                // What it shows until the picture itself is there goes along with it.
                for s in art.subviews { let k = CABasicAnimation(keyPath: "transform"); s.frame = art.bounds; k.fromValue = CATransform3DMakeScale(start.width / max(1, target.width), start.height / max(1, target.height), 1); k.toValue = CATransform3DIdentity; s.layer.add(k, forKey: nil) }
            }
            CATransaction.commit()
        }
    }
    private func end() {
        if hides != nil { var t = Transaction(); t.disablesAnimations = true; withTransaction(t) { hides = nil }; Lift.shared.moves() }
        let gone = over; over = nil
        Smooth.shared.hold(false, by: self)
        // The page's own cover is drawn before the one that flew is taken away.
        DispatchQueue.main.async { gone?.removeFromSuperview() }
    }

    // ---------- Where the covers are ----------

    /// Every place there is, each knowing its name. (Not a table by name: a list may make a row twice, and it is not said which one stays.)
    private static let places = NSHashTable<Here>.weakObjects()
    private func place(_ k: String) -> CGRect? {
        if k == Self.player { return stage.width > 0 ? stage : nil }
        let found = Self.places.allObjects.filter { $0.key == k && $0.window != nil && $0.bounds.width > 1 }.map { $0.convert($0.bounds, to: $0.window) }
        return found.first { r in window.map { r.intersects($0.bounds) } ?? false } ?? found.first
    }
    func there(_ k: String) -> Bool { place(k).map { r in window.map { r.intersects($0.bounds) } ?? false } ?? false }

    struct Spot: UIViewRepresentable {
        let key: String
        func makeUIView(context: Context) -> Here { let v = Here(); v.isUserInteractionEnabled = false; Flight.places.add(v); return v }
        func updateUIView(_ v: Here, context: Context) { v.key = key }
    }
    final class Here: UIView { var key = "" }
}

extension View {
    /// Here lies a cover that can fly.
    func flies(_ key: String) -> some View { opacity(Flight.shared.hides == key ? 0 : 1).background { Flight.Spot(key: key) } }
}
