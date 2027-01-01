// The words over the poster, down to the playing bar: large, in the song's own inks. The line that is sung is printed the other way round.
// A tap on a line goes there; a tap anywhere else, or a swipe to the side, puts them away.

import SwiftUI

/// Where the words lie, and how they come: up from the bar, or on two pages in from the right.
struct LyricsPlace: View {
    let high: CGFloat, wide: Bool, insets: EdgeInsets
    private let lyrics = Lyrics.shared
    var body: some View {
        ZStack {
            if lyrics.open, let words = lyrics.now, let t = lyrics.song { LyricsPage(words: words, track: t, wide: wide, insets: insets).transition(.move(edge: wide ? .trailing : .bottom)) }
        }
        .frame(maxWidth: .infinity).frame(height: high).clipped()
        .animation(Motion.shared.still ? nil : .snappy(duration: 0.24, extraBounce: 0), value: lyrics.open)
        .allowsHitTesting(lyrics.open)
    }
}

private struct LyricsPage: View {
    let words: Lyric, track: Track, wide: Bool, insets: EdgeInsets
    private let player = Player.shared
    private let app = AppModel.shared
    @Environment(\.scenePhase) private var phase
    @State private var at: Int?
    @State private var free = Date.distantPast                // until then a hand has it, and the page does not go along by itself

    var body: some View {
        let look = Look(app.palette, name: track.albumName, number: track.trackNo), ground = look.block, type = look.type
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                CoverTile(track: track, name: track.albumName, side: 64)
                VStack(alignment: .leading, spacing: 0) {
                    SongName(title: track.title, size: 28)
                    Text(track.artistName).font(.note(13.5)).opacity(0.85).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "xmark").font(.system(size: 18, weight: .black)).frame(width: 52, height: 64)
            }
            .foregroundStyle(app.palette.over(look.third).color).padding(.top, wide ? 0 : insets.top).padding(.trailing, wide ? insets.trailing : 0).background(look.third.color)
            .contentShape(.rect).onTapGesture(perform: close)
            .accessibilityElement(children: .ignore).accessibilityLabel("Lyrics, \(track.title)").accessibilityHint("Closes them").accessibilityAddTraits([.isHeader, .isButton]).accessibilityAction { close() }
            ScrollViewReader { page in
                ScrollView {
                    VStack(alignment: .leading, spacing: words.timed ? 4 : 0) {
                        ForEach(words.lines.indices, id: \.self) { i in line(i, ground, type).id(i) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(EdgeInsets(top: 20, leading: 8, bottom: 40, trailing: 8 + (wide ? insets.trailing : 0)))
                    .contentShape(.rect).onTapGesture(perform: close)
                }
                .scrollIndicators(.hidden)
                .onScrollPhaseChange { _, now in
                    Smooth.shared.hold(now != .idle, by: player)
                    if now == .interacting { free = .distantFuture } else if now == .idle, free == .distantFuture { free = Date(timeIntervalSinceNow: 3) }
                }
                .onChange(of: at) { _, i in
                    guard let i, Date.now > free else { return }
                    withAnimation(Motion.shared.still ? nil : .snappy(duration: 0.28, extraBounce: 0)) { page.scrollTo(i, anchor: UnitPoint(x: 0, y: 0.36)) }
                }
                .onAppear { if words.timed { at = words.line(at: player.time); if let at { page.scrollTo(at, anchor: UnitPoint(x: 0, y: 0.36)) } } }
            }
        }
        .background(ground.color)
        .overlay(alignment: .bottom) { type.color.frame(height: 3) }          // the words go under an edge, not into nothing
        .simultaneousGesture(DragGesture(minimumDistance: 24).onChanged { g in if abs(g.translation.width) > abs(g.translation.height) * 1.6 { close() } })
        .accessibilityAction(.escape, close)
        .onDisappear { Smooth.shared.hold(false, by: player) }
        // It wakes when the next line is due, and only while it plays and somebody can see it. The words of the song before wait for the new ones as they are.
        .task(id: Turn(song: track.id, plays: player.current?.id, seen: phase == .active, playing: player.isPlaying, seeks: player.seekSerial)) {
            guard words.timed, phase == .active else { return }
            while !Task.isCancelled, player.current == track {
                let t = player.time, now = words.line(at: t + 0.05)
                if now != at { at = now }
                guard player.isPlaying, let next = words.lines.first(where: { $0.at > t + 0.05 }) else { return }
                try? await Task.sleep(for: .seconds(min(2, max(0.03, next.at - t - 0.04))))
            }
        }
    }
    private struct Turn: Equatable { let song: String, plays: String?, seen: Bool, playing: Bool, seeks: Int }

    private func close() { Haptics.shared.play(.tick); Lyrics.shared.open = false }

    @ViewBuilder private func line(_ i: Int, _ ground: RGB, _ type: RGB) -> some View {
        let l = words.lines[i], on = i == at, plain = PosterType.plain(l.text)
        if l.text.isEmpty { Color.clear.frame(height: words.timed ? 14 : 26) }
        else {
            let text = Text(plain).textCase(.uppercase).font(.tall(words.timed ? 38 : 31, for: plain)).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                .foregroundStyle(on ? ground.color : type.color.opacity(words.timed ? 0.45 : 1))
                .padding(.horizontal, 10).padding(.vertical, words.timed ? 4 : 1).background(on ? type.color : .clear, ignoresSafeAreaEdges: [])
            if words.timed {
                text.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                    .onTapGesture { guard player.current == track else { return }; free = .distantPast; at = i; player.seek(to: l.at); Haptics.shared.play(.tick) }
                    .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            } else { text }
        }
    }
}
