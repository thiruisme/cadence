// The widget: the song that plays, as a small poster in its cover's colours. Play and pause on it, and on the wide one the next song as well.
// Anywhere else it opens the player.

import AppIntents
import CoreText
import SwiftUI
import WidgetKit

@main
struct CadenceWidgets: WidgetBundle {
    init() {
        // The faces for Tamil and Japanese lie in the app, two folders up: they are not packed a second time.
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        for f in ["Coiny-Regular", "Oi-Regular", "MochiyPopPOne-Regular"] { CTFontManagerRegisterFontsForURL(app.appending(path: f + ".ttf") as CFURL, .process, nil) }
    }
    var body: some Widget { Playing() }
}

struct Playing: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Glance.kind, provider: Source()) { Poster(shown: $0) }
            .configurationDisplayName("Now playing")
            .description("The song that plays, with its cover.")
            .supportedFamilies([.systemSmall, .systemMedium])
            .contentMarginsDisabled()
    }
}

struct Shown: TimelineEntry {
    let date = Date.now
    var glance: Glance?
    var cover: UIImage?
}

struct Source: TimelineProvider {
    private var now: Shown { Shown(glance: Glance.read(), cover: Glance.cover.flatMap { UIImage(contentsOfFile: $0.path(percentEncoded: false)) }) }
    func placeholder(in context: Context) -> Shown { Shown() }
    func getSnapshot(in context: Context, completion: @escaping (Shown) -> Void) { completion(now) }
    /// It is good until the app says otherwise.
    func getTimeline(in context: Context, completion: @escaping (Timeline<Shown>) -> Void) { completion(Timeline(entries: [now], policy: .never)) }
}

struct Poster: View {
    let shown: Shown
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var mode

    private var g: Glance { shown.glance ?? Glance(title: "Cadence") }
    /// Tinted by the phone, all colours are one: the blocks are then only hinted at, and the letters stand on them in white.
    private var flat: Bool { mode != .fullColor }

    var body: some View {
        GeometryReader { geo in if family == .systemSmall { small(geo.size) } else { medium(geo.size) } }
            .containerBackground(for: .widget) { g.inks.poster[0].color }
            .widgetURL(URL(string: "cadence://player"))
    }

    private func ground(_ i: Int) -> Color { flat ? .white.opacity([0.08, 0.14, 0.14, 0.24, 0.16][i]) : g.inks.poster[i].color }
    private func type(_ i: Int) -> Color { flat ? .white : g.inks.over(g.inks.poster[i]).color }

    @ViewBuilder private func cover(_ side: CGFloat, _ high: CGFloat) -> some View {
        Group {
            if let c = shown.cover { Image(uiImage: c).resizable().widgetAccentedRenderingMode(.fullColor).scaledToFill() }
            else { Rectangle().fill(ground(1)).overlay { Flower().fill(ground(3)).padding(side * 0.18) } }
        }
        .frame(width: side, height: high).clipped().accessibilityHidden(true)
    }

    private func small(_ s: CGSize) -> some View {
        let foot: CGFloat = 50
        return VStack(spacing: 0) {
            cover(s.width, s.height - foot)
            HStack(spacing: 0) {
                Text(PosterType.plain(g.title)).textCase(.uppercase).font(.tall(25, for: g.title)).lineLimit(1).minimumScaleFactor(0.55)
                    .padding(.leading, 13).padding(.trailing, 6).frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(type(0))
                button(PlayPauseIntent(), g.playing ? "pause.fill" : "play.fill", g.playing ? "Pause" : "Play", 3).frame(width: 54)
            }
            .frame(height: foot).background(ground(0))
        }
        .accessibilityElement(children: .contain)
    }

    private func medium(_ s: CGSize) -> some View {
        HStack(spacing: 0) {
            cover(s.height, s.height)
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 7) {
                    PosterText(text: g.title, most: 3, lean: 0.45).fill(type(0)).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityElement().accessibilityLabel(g.title)
                    if !g.artist.isEmpty { Text(g.artist).font(.note(13, .semibold)).lineLimit(1).foregroundStyle(type(0)) }
                }
                .padding(EdgeInsets(top: 14, leading: 14, bottom: 9, trailing: 16)).background(ground(0))
                HStack(spacing: 0) {
                    button(PlayPauseIntent(), g.playing ? "pause.fill" : "play.fill", g.playing ? "Pause" : "Play", 3)
                    button(NextSongIntent(), "forward.fill", "Next song", 4)
                }
                .frame(height: 50)
            }
        }
    }

    private func button(_ intent: some AppIntent, _ symbol: String, _ name: String, _ ink: Int) -> some View {
        Button(intent: intent) {
            Image(systemName: symbol).font(.system(size: 20, weight: .black)).foregroundStyle(type(ink)).frame(maxWidth: .infinity, maxHeight: .infinity).background(ground(ink)).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityLabel(name)
    }
}

/// The player's badge, for music that has no cover yet.
private struct Flower: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            let big = min(r.width, r.height) / 2
            for i in 0..<200 {
                let a = Double(i) / 200 * 2 * .pi, d = big * (0.86 + 0.14 * abs(cos(a * 6)))
                let at = CGPoint(x: r.midX + d * cos(a), y: r.midY + d * sin(a))
                if i == 0 { p.move(to: at) } else { p.addLine(to: at) }
            }
            p.closeSubpath()
        }
    }
}
