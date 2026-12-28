// The full player: a poster the song draws (Stage/), one solid thing on it, the playing bar, and under it the queue.
//
// On the covers:   sideways   previous / next song
//                  up / down  next / previous album, folder or playlist
// Anywhere else:   up         lifts the page off the queue (QueuePage)
//                  any other small swipe goes back
// Anywhere but on the bar:  tap  back to the list that is playing, centred on this song;  hold  what can be done with the song
// The bar: tap = play / pause, pull the song's outline along = seek.
// Shuffle and repeat are buttons at either end of the artist's line, the heart is at the end of the album's.

import SwiftUI

struct PlayerScreen: View {
    var insets: EdgeInsets
    private let player = Player.shared
    private let app = AppModel.shared
    @Environment(\.scenePhase) private var phase

    private static func plans(_ s: CGSize, _ wide: Bool, _ half: CGFloat, _ bar: CGFloat, _ top: Float, _ clock: Float) -> [StagePlan] {
        guard wide else { return [StagePlan(width: Float(s.width), top: top, bar: Float(bar))] }
        return [StagePlan(wide: Float(s.width), height: Float(s.height), top: max(14, top), bar: Float(bar), trailing: clock),
                StagePlan(width: Float(half), top: max(10, top), bar: Float(bar), strip: true)]
    }

    var body: some View {
        GeometryReader { geo in
            let wide = app.wide, foot = max(0, insets.bottom - 12), bar = geo.size.height - foot - PlayBar.height, top = Float(insets.top)
            let half = (geo.size.width / 2).rounded()
            let plans = Self.plans(geo.size, wide, half, bar, top, Float(insets.trailing))
            let lift = wide ? geo.size.width - half : plans[0].lift(insets.top)
            ZStack(alignment: .bottom) {
                if !wide { QueuePage(high: lift + 1, foot: insets.bottom) }
                ZStack(alignment: .bottom) {
                    // Drawn only while the app is in front. Behind the lock screen or the app switcher the
                    // system stops taking frames, and asking for the next one would hold the main thread.
                    Stage(active: app.playerOpen && phase == .active, plans: plans, barTop: bar, onTap: { app.leavePlayer() }, onHold: { Panels.shared.show(.playing) })
                        .accessibilityAction(.escape) { app.closePlayer() }
                        .accessibilityAction(named: "Queue") { Lift.shared.show() }
                        .accessibilityAction(named: "More") { Panels.shared.show(.playing) }
                    Folding(whole: geo.size.width, folded: half) { PlayBar(foot: foot, third: wide, across: geo.size.width) }
                    if !wide { Margins(plan: plans[0]) } else { Margins(plan: plans[0]).modifier(Seen(when: false)); Margins(plan: plans[1]).modifier(Seen(when: true)) }
                }
                .modifier(Lifted())
                if wide {
                    QueuePage(high: geo.size.height, foot: insets.bottom).frame(width: geo.size.width - half).frame(maxWidth: .infinity, alignment: .trailing).modifier(Beside())
                }
            }
            .onChange(of: lift, initial: true) { Lift.shared.size(lift) }
            .onChange(of: plans[0], initial: true) { _, p in Flight.shared.stage = p.cover }
            .onChange(of: wide, initial: true) { Lift.shared.aside = wide }
        }
    }
}

/// The bar takes the width of the page: both, or the one that is left beside the queue.
private struct Folding<Bar: View>: View {
    let whole: CGFloat, folded: CGFloat
    @ViewBuilder let bar: () -> Bar
    private let lift = Lift.shared
    var body: some View { bar().frame(width: whole + (folded - whole) * lift.part).frame(maxWidth: .infinity, alignment: .leading) }
}

/// What is laid over the poster belongs to one way it is laid out, and is gone while it folds.
private struct Seen: ViewModifier {
    let when: Bool
    private let lift = Lift.shared
    func body(content: Content) -> some View {
        let on = lift.part == (when ? 1 : 0)
        content.opacity(on ? 1 : 0).allowsHitTesting(on).accessibilityHidden(!on).animation(.easeOut(duration: on ? 0.16 : 0.05), value: on)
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
    @State private var lifting = false
    @State private var passed = false
    @GestureState private var held = false

    var body: some View {
        let c = Look(AppModel.shared.palette, name: player.current?.albumName ?? "", number: player.current?.trackNo ?? 0)
        GeometryReader { geo in
            let left = CGFloat(plan.centre - plan.side / 2), right = CGFloat(plan.centre + plan.side / 2), room = CGFloat(plan.right) - right, middle = CGFloat(plan.middle), line = CGFloat(plan.line), wide = plan.lead == 0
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
                let on = Playlists.shared.isFavourite(t)
                sign("heart.fill", on: on, c) { Playlists.shared.favourite(t, !on) }
                    .accessibilityLabel("Favourite").accessibilityValue(on ? "On" : "Off")
                    .symbolEffect(.bounce.up, options: .speed(2), value: on && !Motion.shared.still)
                    .position(x: CGFloat(plan.print.x + plan.print.z) - (t.trackNo > 0 ? CGFloat(StagePlan.foot) + 8 : 0) - 14, y: CGFloat(plan.album))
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
        // A swipe that happens to begin on a sign does what it does beside it.
        .highPriorityGesture(DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($held) { _, on, _ in on = true }
            .onChanged { g in
                // Upwards; on two pages, from the right.
                let app = AppModel.shared, lift = Lift.shared, dy = lift.aside ? g.translation.width : g.translation.height, across = lift.aside ? g.translation.height : g.translation.width
                if lifting { lift.moved(dy); return }
                guard app.playerOpen, !passed else { return }
                if abs(dy) > abs(across), dy < 0 || lift.open { lifting = true; lift.began(); lift.moved(dy) } else { passed = true; app.leavePlayer() }
            }
            .onEnded { g in if lifting { Lift.shared.ended(Lift.shared.aside ? g.velocity.width : g.velocity.height) }; lifting = false; passed = false })
    }

    /// It follows the hand while the song is wound.
    private struct Clock: View {
        let left: Bool
        let look: Look
        private let player = Player.shared
        var body: some View {
            TimelineView(.periodic(from: .now, by: AppModel.shared.playerOpen && player.isPlaying ? 0.5 : 3600)) { _ in      // out of sight, or while the song rests, it stands still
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
