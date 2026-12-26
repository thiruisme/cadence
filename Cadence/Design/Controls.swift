// Controls — what a finger can press, as against what is only printed.
//
// Two versions of the app live side by side, switched in the library's options:
//   Quiet    a control is a bare sign, printed like everything else.
//   Marked   whatever opens carries an arrow.
// In both: no sign ever stands in a box, hard edges, and no colour that is not the cover's.

import SwiftUI

enum Marking {
    /// Read by Look, which is worked out off the main thread too; the views that depend on it are made anew when it changes.
    nonisolated(unsafe) static var on = UserDefaults.standard.bool(forKey: "marked")
}

/// Every button and row answers the finger at once, and lets go quickly.
struct Pressed: ButtonStyle {
    var shrink = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay { if !shrink { Color.white.opacity(configuration.isPressed ? 0.16 : 0).allowsHitTesting(false) } }
            .scaleEffect(shrink && configuration.isPressed ? 0.94 : 1)
            .animation(configuration.isPressed ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// A control's sign, bare: no box, no line round it, no shadow. `ground` is the flat colour it stands on, which is why it never stands on a picture.
struct Key: View {
    let symbol: String
    let inks: Palette
    var side: CGFloat = 34
    let ground: RGB
    var body: some View {
        Image(systemName: symbol).font(.system(size: side * 0.52, weight: .black))
            .foregroundStyle(inks.over(ground).color)
            .frame(width: side, height: side)
    }
}

extension Palette {
    /// Whichever of the pale and the dark ink reads better on `ground`.
    func over(_ ground: RGB) -> RGB { [poster[4], poster[3]].max { $0.contrast(ground) < $1.contrast(ground) }! }
}
