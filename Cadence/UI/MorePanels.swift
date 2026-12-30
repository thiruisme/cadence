// One more panel: when the music goes to sleep.

import SwiftUI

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
