// The app's icon: eleven colours in a row, and under them all fourteen designs in the one that is chosen. A pale frame is round what is chosen.

import SwiftUI
import UIKit

/// The icon that is on the Home Screen now.
@MainActor @Observable
final class AppIcon {
    static let shared = AppIcon()
    static let own = "dipped-red"                            // the one the app comes with: to the system it has no name
    private(set) var now = UIApplication.shared.alternateIconName ?? own

    func choose(_ name: String) {
        guard name != now else { return }
        let before = now
        now = name
        Haptics.shared.play(.land)
        UIApplication.shared.setAlternateIconName(name == Self.own ? nil : name) { e in
            if let e { log.error("icon: \(e.localizedDescription, privacy: .public)"); Task { @MainActor in AppIcon.shared.now = before } }
        }
    }
}

/// The panel they are chosen on.
struct IconChoice: View {
    let foot: CGFloat
    var body: some View {
        let p = AppModel.shared.chrome, top = p.poster[0]
        VStack(spacing: 0) {
            PosterText(text: "App icon", most: 1, lean: 0.4).fill(p.over(top).color).padding(16).frame(maxWidth: .infinity).frame(height: 104).background(top.color)
                .accessibilityElement().accessibilityLabel("App icon").accessibilityAddTraits(.isHeader)
            IconPicker(inks: p)
        }
        .padding(.bottom, foot).background(p.ink)
    }
}

struct IconPicker: View {
    let inks: Palette
    private let icon = AppIcon.shared
    private static let designs = ["dipped", "two", "word", "wave", "flowerC", "bigC", "flowerPlay", "waveC", "fine", "coarse", "dots", "ground", "narrow", "badge"]
    private struct Ink { let name: String, a: Int, b: Int }
    private static let inks = [Ink(name: "red", a: 0xFF3B14, b: 0xFF3B14), Ink(name: "pink", a: 0xF2056B, b: 0xF2056B), Ink(name: "yellow", a: 0xFFC800, b: 0xFFC800), Ink(name: "green", a: 0x00A85A, b: 0x00A85A),
                               Ink(name: "blue", a: 0x1546FF, b: 0x1546FF), Ink(name: "purple", a: 0x6B22E6, b: 0x6B22E6), Ink(name: "greenYellow", a: 0x00A85A, b: 0xFFE000), Ink(name: "purpleGreen", a: 0x6B22E6, b: 0x57F58B),
                               Ink(name: "blueYellow", a: 0x1546FF, b: 0xFFD600), Ink(name: "bluePink", a: 0x1546FF, b: 0xFF86C6), Ink(name: "black", a: 0x17090B, b: 0xFF3B14)]
    @State private var ink = String(AppIcon.shared.now.split(separator: "-").last ?? "red")

    var body: some View {
        let p = inks
        VStack(spacing: 18) {
            HStack(spacing: 5) {
                ForEach(Self.inks, id: \.name) { i in
                    Button { ink = i.name; Haptics.shared.play(.tick) } label: {
                        ZStack { colour(i.a); if i.a != i.b { Slope().fill(colour(i.b)) } }
                            .frame(height: 38).padding(4).overlay { if ink == i.name { Rectangle().strokeBorder(p.pale, lineWidth: 2.5) } }.contentShape(.rect)
                    }
                    .buttonStyle(Pressed()).accessibilityLabel(i.name).accessibilityAddTraits(ink == i.name ? .isSelected : [])
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                ForEach(Self.designs, id: \.self) { d in
                    let name = "\(d)-\(ink)", on = name == icon.now
                    Button { icon.choose(name) } label: {
                        Image("Icons/\(name)").resizable().aspectRatio(1, contentMode: .fit)
                            .padding(5).overlay { if on { Rectangle().strokeBorder(p.pale, lineWidth: 2.5) } }.contentShape(.rect)
                    }
                    .buttonStyle(Pressed()).accessibilityLabel("Icon \(d), \(ink)").accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .padding(EdgeInsets(top: 16, leading: 12, bottom: 14, trailing: 12)).background(p.ink)
    }
    private func colour(_ h: Int) -> Color { Color(.displayP3, red: Double(h >> 16 & 255) / 255, green: Double(h >> 8 & 255) / 255, blue: Double(h & 255) / 255) }
    private struct Slope: Shape { func path(in r: CGRect) -> Path { Path { p in p.move(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.closeSubpath() } } }
}
