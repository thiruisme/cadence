// The full player: a poster the song draws (Stage/), one solid thing on it, the playing bar, and under it the queue.
//
// On the covers:   sideways   previous / next song
//                  up / down  next / previous album, folder or playlist
// Anywhere else:   up         lifts the page off the queue (QueuePage)
//                  any other small swipe goes back
// Anywhere but on the bar:  tap  back to the list that is playing, centred on this song;  hold  what can be done with the song
// The bar: tap = play / pause, pull the song's outline along = seek.
// Shuffle and repeat are buttons at either end of the artist's line, the heart is at the end of the album's,
// and beside it, for a song of a server, what downloads it (unless that is switched off in the settings).
// Beside that, at its right end, the way to the words, for a song that has some (LyricsPage).
// Under the album stands what the sound comes out of (Output), unless that is switched off in the settings: a tap on it opens iOS's list.

import SwiftUI

struct PlayerScreen: View {
    var insets: EdgeInsets
    private let player = Player.shared
    private let app = AppModel.shared
    private let lyrics = Lyrics.shared
    @Environment(\.scenePhase) private var phase

    private static func plans(_ s: CGSize, _ wide: Bool, _ half: CGFloat, _ bar: CGFloat, _ top: Float, _ clock: Float, _ credit: Bool) -> [StagePlan] {
        guard wide else { return [StagePlan(width: Float(s.width), top: top, bar: Float(bar), credit: credit)] }
        return [StagePlan(wide: Float(s.width), height: Float(s.height), top: max(14, top), bar: Float(bar), trailing: clock, credit: credit),
                StagePlan(width: Float(half), top: max(10, top), bar: Float(bar), strip: true, credit: credit)]
    }

    var body: some View {
        GeometryReader { geo in
            let wide = app.wide, foot = max(0, insets.bottom - 12), bar = geo.size.height - foot - PlayBar.height, top = Float(insets.top)
            let half = (geo.size.width / 2).rounded()
            let plans = Self.plans(geo.size, wide, half, bar, top, Float(insets.trailing), Output.shared.shown || lyrics.on || History.shared.shown)
            let lift = wide ? geo.size.width - half : plans[0].lift(insets.top)
            ZStack(alignment: .bottom) {
                if !wide { QueuePage(high: lift + 1, foot: insets.bottom) }
                ZStack(alignment: .bottom) {
                    // Drawn only while the app is in front. Behind the lock screen or the app switcher the
                    // system stops taking frames, and asking for the next one would hold the main thread.
                    Stage(active: app.playerOpen && phase == .active && (wide || !lyrics.covers), plans: plans, barTop: bar, onTap: { app.leavePlayer() }, onHold: { Panels.shared.show(.playing) })
                        .accessibilityAction(.escape) { app.closePlayer() }
                        .accessibilityAction(named: "Queue") { Lift.shared.show() }
                        .accessibilityAction(named: "More") { Panels.shared.show(.playing) }
                    Folding(whole: geo.size.width, folded: half) { PlayBar(foot: foot, third: wide, across: geo.size.width) }
                    if !wide { Margins(plan: plans[0]) } else { Margins(plan: plans[0]).modifier(Seen(when: false)); Margins(plan: plans[1]).modifier(Seen(when: true)) }
                    LyricsPlace(high: bar, wide: wide, insets: insets).frame(width: wide ? geo.size.width - half : nil).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .modifier(Only(when: wide))
                }
                .modifier(Lifted())
                if wide {
                    QueuePage(high: geo.size.height, foot: insets.bottom).frame(width: geo.size.width - half).frame(maxWidth: .infinity, alignment: .trailing).modifier(Beside())
                }
            }
            .onChange(of: lift, initial: true) { Lift.shared.size(lift) }
            .onChange(of: plans[0], initial: true) { _, p in Flight.shared.stage = p.cover }
            .onChange(of: wide, initial: true) { Lift.shared.aside = wide }
            .onChange(of: app.playerOpen) { _, on in if !on { lyrics.open = false } }
            // The covers of a change come first.
            .task(id: app.playerOpen && phase == .active ? "\(lyrics.on)" + (player.current?.id ?? "") : "") {
                guard app.playerOpen, phase == .active else { return }
                if lyrics.song != nil { try? await Task.sleep(for: .milliseconds(350)) }
                if !Task.isCancelled { await lyrics.look(player.current) }
            }
        }
    }
}

/// On two pages the queue takes the place of the words.
private struct Only: ViewModifier {
    let when: Bool
    func body(content: Content) -> some View { if when { content.modifier(Seen(when: false)) } else { content } }
}

/// The bar takes the width of the page: both, or the one that is left beside the queue.
private struct Folding<Bar: View>: View {
    let whole: CGFloat, folded: CGFloat
    @ViewBuilder let bar: () -> Bar
    private let lift = Lift.shared
    var body: some View { bar().frame(width: whole + (folded - whole) * lift.part).frame(maxWidth: .infinity, alignment: .leading) }
}

/// What is laid over the poster belongs to one way it is laid out, and is gone while it folds.
private extension EnvironmentValues { @Entry var shown = true }
private struct Seen: ViewModifier {
    let when: Bool
    private let lift = Lift.shared
    func body(content: Content) -> some View {
        let on = lift.part == (when ? 1 : 0)
        content.environment(\.shown, on).opacity(on ? 1 : 0).allowsHitTesting(on).accessibilityHidden(!on).animation(.easeOut(duration: on ? 0.16 : 0.05), value: on)
    }
}

// ---------- The playing bar ----------
// The one thing on the poster that keeps still: the song's outline, standing on a line and reflected below
// it down to the edge of the screen. The whole of it is the handle (WaveStrip), and a tap on it plays and stops.

struct PlayBar: View {
    static let height: CGFloat = 122
    var foot: CGFloat = 0
    var third = false                   // it runs on a shade of its own
    var across: CGFloat = 0             // the whole page, also while the bar has only half of it
    private let player = Player.shared
    private let app = AppModel.shared

    var body: some View {
        // It has no ground of its own: the page's flat colour runs on under it, down to the edge of the screen.
        let c = Look(app.palette, name: player.current?.albumName ?? "", number: player.current?.trackNo ?? 0)
        let type = (third ? app.palette.over(c.third) : c.type).color
        ZStack(alignment: .top) {
            WaveStrip(played: type, ahead: type.opacity(0.36), needle: type, pitch: WaveStrip.pitch(5, across: across), tall: 56, top: 14, mirror: Self.height + foot - 70, overshoot: 14, signs: true, live: app.playerOpen)
                .frame(height: Self.height + foot)
        }
        .frame(height: Self.height + foot, alignment: .top)
    }

}

// ---------- On the poster ----------
// Shuffle and repeat stand at either end of the artist's line; the time gone runs up the left side of the
// cover, the time left down the right. The clocks are only read: a touch on them is a touch on the poster.

private struct Margins: View {
    let plan: StagePlan
    private let player = Player.shared
    private let output = Output.shared
    private let lyrics = Lyrics.shared
    @State private var lifting = false
    @State private var passed = false
    @GestureState private var held = false

    var body: some View {
        let c = Look(AppModel.shared.palette, name: player.current?.albumName ?? "", number: player.current?.trackNo ?? 0)
        GeometryReader { geo in
            let left = CGFloat(plan.centre - plan.side / 2), right = CGFloat(plan.centre + plan.side / 2), room = CGFloat(plan.right) - right, words = lyrics.now != nil && lyrics.song == player.current, heard = History.shared.shown ? player.current.map(History.shared.plays) ?? 0 : 0, middle = CGFloat(plan.middle), line = CGFloat(plan.line), wide = plan.lead == 0
            Clock(left: false, look: c).rotationEffect(.degrees(-90)).position(x: left / 2, y: middle)
            Clock(left: true, look: c).rotationEffect(.degrees(90)).position(x: right + room / 2, y: middle)
            sign("shuffle", on: player.shuffle, c) { player.setShuffle(!player.shuffle) }
                .accessibilityLabel("Shuffle").accessibilityValue(player.shuffle ? "On" : "Off")
                .position(x: wide ? CGFloat(plan.signs) - 48 : 28, y: line)
            sign(player.repeatMode == 2 ? "repeat.1" : "repeat", on: player.repeatMode != 0, c) { player.cycleRepeat() }
                .accessibilityLabel("Repeat").accessibilityValue(["Off", "All", "One"][player.repeatMode])
                .position(x: CGFloat(plan.signs), y: line)
            let _ = Library.shared.lists
            if let t = player.current {
                let on = Playlists.shared.isFavourite(t), end = CGFloat(plan.print.x + plan.print.z) - (t.trackNo > 0 ? CGFloat(StagePlan.foot) + 8 : 0) - 14
                sign("heart.fill", on: on, c) { Playlists.shared.favourite(t, !on) }
                    .accessibilityLabel("Favourite").accessibilityValue(on ? "On" : "Off")
                    .symbolEffect(.bounce.up, options: .speed(2), value: on && !Motion.shared.still)
                    .position(x: end, y: CGFloat(plan.album))
                if FarState.shared.signed, t.isServed {
                    Saving(track: t, type: c.type.color).highPriorityGesture(swipe).position(x: end - Credits.heart, y: CGFloat(plan.album))
                }
            }
            if output.shown {
                OutputButton {
                    HStack(spacing: 8) {
                        Image(systemName: output.symbol).font(.system(size: 16, weight: .heavy)).contentTransition(.symbolEffect(.replace))
                        Text(output.name.uppercased()).font(.system(size: 13, weight: .black).width(.expanded)).lineLimit(1)
                    }
                    .foregroundStyle(c.type.color).padding(.trailing, 16).frame(height: 40).contentShape(.rect)
                }
                .buttonStyle(Pressed(shrink: true)).highPriorityGesture(swipe)
                .frame(maxWidth: CGFloat(plan.print.z) - 56 - (heard > 0 ? 58 : 0), alignment: .leading).frame(width: CGFloat(plan.print.z), alignment: .leading).position(x: CGFloat(plan.print.x + plan.print.z / 2), y: CGFloat(plan.device))
            }
            // How often it was heard: at the end of that line, or before the way to the words.
            if heard > 0 {
                Text("\(heard)×").font(.system(size: 13, weight: .black).width(.expanded).monospacedDigit()).foregroundStyle(c.type.color).lineLimit(1).fixedSize()
                    .frame(width: 110, alignment: .trailing).position(x: CGFloat(plan.print.x + plan.print.z) - 55 - (words ? 34 : 0), y: CGFloat(plan.device))
                    .allowsHitTesting(false).accessibilityLabel(plural(heard, "play"))
            }
            if words {
                sign("quote.opening", on: true, c) { lyrics.open = true }.accessibilityLabel("Lyrics").position(x: CGFloat(plan.print.x + plan.print.z) - 14, y: CGFloat(plan.device))
            }
        }
        // They belong to the page that is still. While one is moving they are gone.
        .opacity(AppModel.shared.turning ? 0 : 1)
        .animation(.easeOut(duration: AppModel.shared.turning ? 0.07 : 0.16), value: AppModel.shared.turning)
        // A finger the system takes away (a call, Control Center) is not said to have ended: the page comes to rest all the same.
        .onChange(of: held) { _, on in if !on { if lifting { Lift.shared.ended(0) }; lifting = false; passed = false } }
    }

    private func sign(_ symbol: String, on: Bool, _ c: Look, _ act: @escaping () -> Void) -> some View {
        Button { act(); Haptics.shared.play(.tick) } label: {
            Image(systemName: symbol).font(.system(size: 18, weight: .black))
                .foregroundStyle(c.type.color.opacity(on ? 1 : 0.4))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 52, height: 46).contentShape(.rect)
        }
        .buttonStyle(Pressed(shrink: true))
        .highPriorityGesture(swipe)
    }
    /// A swipe that happens to begin on a sign does what it does beside it.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($held) { _, on, _ in on = true }
            .onChanged { g in
                // Upwards; on two pages, from the right.
                let app = AppModel.shared, lift = Lift.shared, dy = lift.aside ? g.translation.width : g.translation.height, across = lift.aside ? g.translation.height : g.translation.width
                if lifting { lift.moved(dy); return }
                guard app.playerOpen, !passed else { return }
                if abs(dy) > abs(across), dy < 0 || lift.open { lifting = true; lift.began(); lift.moved(dy) } else { passed = true; app.leavePlayer() }
            }
            .onEnded { g in if lifting { Lift.shared.ended(Lift.shared.aside ? g.velocity.width : g.velocity.height) }; lifting = false; passed = false }
    }

    /// Whether the song is on the phone to stay. While it comes, the arrow fills.
    private struct Saving: View {
        let track: Track, type: Color
        private let far = FarState.shared
        var body: some View {
            let now = far.saved(track) ?? 0, coming = now > 0 && now < 1
            Button { far.save([track], now == 0); Haptics.shared.play(.tick) } label: {
                TimelineView(.periodic(from: .now, by: coming ? 0.25 : 3600)) { _ in
                    let part = far.saved(track) ?? 0
                    arrow.opacity(0.4).overlay { arrow.mask(alignment: .bottom) { Rectangle().frame(height: part == 1 ? 46 : 18 * part).padding(.bottom, part == 1 ? 0 : 14) } }
                }
                .frame(width: 40, height: 46).contentShape(.rect)
            }
            .buttonStyle(Pressed(shrink: true))
            .accessibilityLabel("Download").accessibilityValue(now == 0 ? "Off" : coming ? "On its way" : "On")
        }
        private var arrow: some View { Image(systemName: "arrow.down").font(.system(size: 18, weight: .black)).foregroundStyle(type).frame(width: 40, height: 46) }
    }

    /// It follows the hand while the song is wound.
    private struct Clock: View {
        let left: Bool
        let look: Look
        @Environment(\.shown) private var shown
        private let player = Player.shared
        private var runs: Bool { AppModel.shared.playerOpen && player.isPlaying && shown && (AppModel.shared.wide || !Lyrics.shared.covers) }
        var body: some View {
            TimelineView(.periodic(from: .now, by: runs ? 0.5 : 3600)) { _ in      // out of sight, or while the song rests, it stands still
                let _ = (player.seekSerial, player.change)
                let t = player.time
                Text(left ? "-" + formatTime(max(0, player.duration - t)) : formatTime(t))
                    .font(.system(size: 17, weight: .heavy).monospacedDigit()).foregroundStyle(look.type.color)
                    .padding(.horizontal, 9).frame(height: 26).background(look.block.color)
                    .fixedSize()
            }
            .allowsHitTesting(false)
        }
    }
}
