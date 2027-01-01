// Motion — whether the posters move. With less of it a poster is a print: the pattern, the letters and the badge stand still
// and nothing flashes, and a page that is swiped goes in one piece. What tells something still moves, as the waveform does,
// and so does whatever a finger has hold of.

import Observation
import UIKit

/// What a view listens to: it ends with the view.
final class Listeners {
    var all: [any NSObjectProtocol] = []
    deinit { for o in all { NotificationCenter.default.removeObserver(o) } }
}

@MainActor @Observable
final class Motion {
    static let shared = Motion()
    /// What was chosen here. Nothing chosen: as the iPhone's own settings have it.
    private var chosen = UserDefaults.standard.object(forKey: "still") as? Bool
    private var phone = UIAccessibility.isReduceMotionEnabled
    @ObservationIgnored var changed: (() -> Void)?           // for the stage, which draws outside of SwiftUI

    var still: Bool { chosen ?? phone }

    func toggle() {
        chosen = !still
        UserDefaults.standard.set(chosen, forKey: "still")
        changed?()
    }
    private init() {
        NotificationCenter.default.addObserver(forName: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Motion.shared.phone = UIAccessibility.isReduceMotionEnabled; Motion.shared.changed?() }
        }
    }
}
