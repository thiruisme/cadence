// PlayingMark — the sign of the song that is playing, in a list: four flat bars that jump.
//
// The bars are moved by the system, outside the app, thirty times a second: the app itself does nothing for them. (The symbol with its
// built-in effect, which stood here before, woke the app five hundred times a second for as long as the list was there, seen or not.)

import SwiftUI
import UIKit

struct PlayingMark: View {
    let ink: Color
    var body: some View {
        Bars(on: Player.shared.isPlaying && !AppModel.shared.playerOpen && !Motion.shared.still, ink: ink).frame(width: Bars.wide, height: Bars.high).accessibilityHidden(true)
    }

    private struct Bars: UIViewRepresentable {
        static let wide: CGFloat = 23, high: CGFloat = 21
        let on: Bool, ink: Color
        func makeUIView(context: Context) -> BarsView { BarsView() }
        func updateUIView(_ v: BarsView, context: Context) { v.set(on, UIColor(ink)) }
    }
}

private final class BarsView: UIView {
    private static let count = 4, still: [CGFloat] = [0.45, 1, 0.65, 0.3]
    private static let steps: [[CGFloat]] = [[0.35, 0.9, 0.5, 1, 0.3, 0.7], [1, 0.4, 0.8, 0.25, 0.95, 0.55], [0.5, 1, 0.3, 0.75, 0.45, 0.9], [0.8, 0.3, 1, 0.5, 0.7, 0.25]]
    private let bars = (0..<count).map { _ in CALayer() }
    private var on = false

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        for (i, b) in bars.enumerated() { b.anchorPoint = CGPoint(x: 0.5, y: 1); b.transform = CATransform3DMakeScale(1, Self.still[i], 1); layer.addSublayer(b) }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let gap: CGFloat = 2.5, w = (bounds.width - gap * CGFloat(Self.count - 1)) / CGFloat(Self.count)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (i, b) in bars.enumerated() { b.bounds = CGRect(x: 0, y: 0, width: w, height: bounds.height); b.position = CGPoint(x: (w + gap) * CGFloat(i) + w / 2, y: bounds.height) }
        CATransaction.commit()
    }
    override func didMoveToWindow() { super.didMoveToWindow(); run() }

    func set(_ on: Bool, _ ink: UIColor) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for b in bars { b.backgroundColor = ink.cgColor }
        CATransaction.commit()
        guard on != self.on else { return }
        self.on = on
        run()
    }

    private func run() {
        for (i, b) in bars.enumerated() {
            guard on, window != nil else { b.removeAnimation(forKey: "jump"); continue }
            guard b.animation(forKey: "jump") == nil else { continue }
            let a = CAKeyframeAnimation(keyPath: "transform.scale.y"), v = Self.steps[i]
            a.values = v + [v[0]]
            a.duration = 1.5 + Double(i) * 0.17          // never twice the same together
            a.repeatCount = .infinity
            a.isRemovedOnCompletion = false              // it is still there after the app was away
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            b.add(a, forKey: "jump")
        }
    }
}
