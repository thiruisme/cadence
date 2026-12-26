// Two more panels: when the music goes to sleep, and which picture the app has on the home screen.

import SwiftUI
import UIKit

// ---------- The sleep timer ----------

/// Minutes as posters. While it runs, what is left of them stands on top.
struct SleepChoice: View {
    let foot: CGFloat
    private let timer = SleepTimer.shared
    private let panels = Panels.shared
    private static let minutes = [15, 30, 45, 60, 90, 120]

    var body: some View {
        let p = AppModel.shared.chrome, top = p.poster[0]
        VStack(spacing: 0) {
            Group {
                if let ends = timer.ends {
                    TimelineView(.periodic(from: .now, by: 1)) { now in
                        Text(formatTime(max(0, ends.timeIntervalSince(now.date)))).font(.tall(118)).monospacedDigit().contentTransition(.numericText(countsDown: true))
                    }
                    .accessibilityLabel("Sleeps in").accessibilityValue("\(Int((timer.left / 60).rounded(.up))) minutes")
                } else {
                    PosterText(text: timer.afterSong ? "After this song" : "Sleep in", most: 1, lean: 0.4).fill(p.over(top).color).padding(.vertical, 18)
                        .accessibilityElement().accessibilityLabel(timer.afterSong ? "Sleeps after this song" : "Sleep in")
                }
            }
            .padding(.horizontal, 16).frame(maxWidth: .infinity).frame(height: 128)
            .foregroundStyle(p.over(top).color).background(top.color)
            ForEach(0..<2, id: \.self) { r in
                HStack(spacing: 0) {
                    ForEach(0..<3, id: \.self) { c in
                        let m = Self.minutes[r * 3 + c], ground = p.poster[[3, 4, 1, 4, 1, 3][r * 3 + c]]
                        Button { set { timer.start(Double(m) * 60) } } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                PosterText(text: "\(m)", most: 1, lean: 0.35).fill(p.over(ground).color)
                                Text("MINUTES").font(.tall(19)).foregroundStyle(p.over(ground).color)
                            }
                            .padding(EdgeInsets(top: 14, leading: 14, bottom: 11, trailing: 14))
                            .frame(maxWidth: .infinity, alignment: .leading).frame(height: 122).background(ground.color).contentShape(.rect)
                        }
                        .buttonStyle(Pressed()).accessibilityLabel("\(m) minutes")
                    }
                }
            }
            HStack(spacing: 0) {
                let one = p.poster[timer.isOn ? 4 : 0], two = p.poster[3]
                if !timer.afterSong { Slab(title: "End of song", symbol: "music.note", ground: one, type: p.over(one), foot: foot) { set { timer.withSong() } } }
                if timer.isOn { Slab(title: "Stay awake", symbol: "xmark", ground: two, type: p.over(two), foot: foot) { set { timer.off() } } }
            }
        }
    }
    private func set(_ what: () -> Void) { what(); Haptics.shared.play(.land); panels.close() }
}

// ---------- The icon ----------

/// Eleven colourings on a band, and every design in the one that is chosen.
struct IconChoice: View {
    let foot: CGFloat
    private static let designs = ["dipped", "two", "word", "wave", "flowerC", "bigC", "flowerPlay", "waveC", "fine", "coarse", "dots", "ground", "narrow", "badge"]
    private static let own = "dipped-red"                    // the one the app comes with: to the system it has no name
    private struct Ink { let name: String, a: Int, b: Int }
    private static let inks = [Ink(name: "red", a: 0xFF3B14, b: 0xFF3B14), Ink(name: "pink", a: 0xF2056B, b: 0xF2056B), Ink(name: "yellow", a: 0xFFC800, b: 0xFFC800), Ink(name: "green", a: 0x00A85A, b: 0x00A85A),
                               Ink(name: "blue", a: 0x1546FF, b: 0x1546FF), Ink(name: "purple", a: 0x6B22E6, b: 0x6B22E6), Ink(name: "greenYellow", a: 0x00A85A, b: 0xFFE000), Ink(name: "purpleGreen", a: 0x6B22E6, b: 0x57F58B),
                               Ink(name: "blueYellow", a: 0x1546FF, b: 0xFFD600), Ink(name: "bluePink", a: 0x1546FF, b: 0xFF86C6), Ink(name: "black", a: 0x17090B, b: 0xFF3B14)]
    @State private var now = UIApplication.shared.alternateIconName ?? own
    @State private var ink = String((UIApplication.shared.alternateIconName ?? own).split(separator: "-").last ?? "red")

    var body: some View {
        let p = AppModel.shared.chrome
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(Self.inks, id: \.name) { i in
                    Button { ink = i.name; Haptics.shared.play(.tick) } label: {
                        ZStack { colour(i.a); if i.a != i.b { Slope().fill(colour(i.b)) } }
                            .frame(height: ink == i.name ? 74 : 52).frame(maxWidth: .infinity).contentShape(.rect)
                    }
                    .buttonStyle(Pressed()).accessibilityLabel(i.name).accessibilityAddTraits(ink == i.name ? .isSelected : [])
                }
            }
            .frame(height: 74, alignment: .bottom)
            .animation(.snappy(duration: 0.16), value: ink)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 4), spacing: 0) {
                ForEach(Self.designs, id: \.self) { d in
                    let name = "\(d)-\(ink)", on = name == now
                    Button { choose(name) } label: {
                        Image("Icons/\(name)").resizable().aspectRatio(1, contentMode: .fit)
                            .overlay(alignment: .bottomTrailing) {
                                if on { Flower.kind(1).fill(p.pale).overlay { Image(systemName: "checkmark").font(.system(size: 15, weight: .black)).foregroundStyle(p.ink) }.frame(width: 38, height: 38).padding(5) }
                            }
                    }
                    .buttonStyle(Pressed()).accessibilityLabel("Icon \(d), \(ink)").accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .overlay {                                       // fourteen of them: two places are left
                GeometryReader { g in
                    let one = g.size.width / 4
                    PosterText(text: "App icon", most: 2, lean: 0.5, gap: 4).fill(p.pale).padding(12).frame(width: one * 2, height: one)
                        .offset(x: one * 2, y: g.size.height - one).accessibilityHidden(true)
                }
            }
            .padding(.bottom, foot).background(p.ink)
        }
    }
    private func colour(_ h: Int) -> Color { Color(.displayP3, red: Double(h >> 16 & 255) / 255, green: Double(h >> 8 & 255) / 255, blue: Double(h & 255) / 255) }
    private struct Slope: Shape { func path(in r: CGRect) -> Path { Path { p in p.move(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.closeSubpath() } } }

    private func choose(_ name: String) {
        guard name != now else { return }
        let before = now
        now = name
        Haptics.shared.play(.land)
        UIApplication.shared.setAlternateIconName(name == Self.own ? nil : name) { e in
            if let e { log.error("icon: \(e.localizedDescription, privacy: .public)"); Task { @MainActor in now = before } }
        }
    }
}
