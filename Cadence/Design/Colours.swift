// Colours — how the covers' colours are found and printed, as it was chosen. Whoever shows colours of a cover reads `turn`.

import SwiftUI

@MainActor @Observable
final class Colours {
    static let shared = Colours()
    private(set) var style = Style(rawValue: UserDefaults.standard.integer(forKey: "colourStyle")) ?? .poster
    private(set) var pick = Pick(rawValue: UserDefaults.standard.integer(forKey: "colourPick")) ?? .strongest
    /// Goes up with every choice.
    private(set) var turn = 0
    @ObservationIgnored var changed: (() -> Void)?           // for the stage, which draws outside of SwiftUI

    func choose(_ s: Style, _ p: Pick) {
        guard s != style || p != pick else { return }
        UserDefaults.standard.set(s.rawValue, forKey: "colourStyle"); UserDefaults.standard.set(p.rawValue, forKey: "colourPick")
        ArtStore.shared.print(p, s)
        withAnimation(Motion.shared.still ? nil : AppModel.blend) {
            style = s; pick = p; turn += 1
            AppModel.shared.restyle()
        }
        changed?()
        Glancer.shared.restyle()
    }
}
