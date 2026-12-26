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

    var body: some View {
        GeometryReader { geo in
            let foot = max(0, insets.bottom - 12), bar = geo.size.height - foot - PlayBar.height
            let plan = StagePlan(width: Float(geo.size.width), top: Float(insets.top), bar: Float(bar)), lift = plan.lift(insets.top)
            ZStack(alignment: .bottom) {
                QueuePage(high: lift + 1, foot: insets.bottom)
                ZStack(alignment: .bottom) {
                    // Drawn only while the app is in front. Behind the lock screen or the app switcher the
                    // system stops taking frames, and asking for the next one would hold the main thread.
                    Stage(active: app.playerOpen && phase == .active, topInset: insets.top, barTop: bar, onTap: { app.leavePlayer() }, onHold: { Panels.shared.show(.playing) })
                        .accessibilityAction(.escape) { app.closePlayer() }
                        .accessibilityAction(named: "Queue") { Lift.shared.show() }
                        .accessibilityAction(named: "More") { Panels.shared.show(.playing) }
                    PlayBar(foot: foot)
                    Margins(plan: plan)
                }
                .modifier(Lifted())
            }
            .onChange(of: lift, initial: true) { Lift.shared.most = lift }
        }
    }
}

// ---------- The playing bar ----------
// The one thing on the poster that keeps still: the song's outline, standing on a line and reflected below
// it down to the edge of the screen. The whole of it is the handle (WaveStrip), and a tap on it plays and stops.

struct PlayBar: View {
    static let height: CGFloat = 122
    var foot: CGFloat = 0
    private let player = Player.shared
    private let app = AppModel.shared

    var body: some View {
        // It has no ground of its own: the page's flat colour runs on under it, down to the edge of the screen.
        let c = Look(app.palette, name: player.current?.albumName ?? "", number: player.current?.trackNo ?? 0)
        ZStack(alignment: .top) {
            WaveStrip(played: c.type.color, ahead: c.type.color.opacity(0.36), needle: c.type.color, tall: 56, top: 14, mirror: Self.height + foot - 70, overshoot: 14, signs: true, live: app.playerOpen)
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

    var body: some View {
        let c = Look(AppModel.shared.palette, name: player.current?.albumName ?? "", number: player.current?.trackNo ?? 0)
        GeometryReader { geo in
            let gutter = (geo.size.width - CGFloat(plan.side)) / 2, middle = CGFloat(plan.middle), line = CGFloat(plan.label + StagePlan.labelHigh / 2)
            Clock(left: false, look: c).rotationEffect(.degrees(-90)).position(x: gutter / 2, y: middle)
            Clock(left: true, look: c).rotationEffect(.degrees(90)).position(x: geo.size.width - gutter / 2, y: middle)
            sign("shuffle", on: player.shuffle, c) { player.setShuffle(!player.shuffle) }
                .accessibilityLabel("Shuffle").accessibilityValue(player.shuffle ? "On" : "Off")
                .position(x: 28, y: line)
            sign(player.repeatMode == 2 ? "repeat.1" : "repeat", on: player.repeatMode != 0, c) { player.cycleRepeat() }
                .accessibilityLabel("Repeat").accessibilityValue(["Off", "All", "One"][player.repeatMode])
                .position(x: geo.size.width - 28, y: line)
            let _ = Library.shared.lists
            if let t = player.current {
                let on = Playlists.shared.isFavourite(t)
                sign("heart.fill", on: on, c) { Playlists.shared.favourite(t, !on) }
                    .accessibilityLabel("Favourite").accessibilityValue(on ? "On" : "Off")
                    .symbolEffect(.bounce.up, options: .speed(2), value: on)
                    .position(x: geo.size.width - CGFloat(StagePlan.margin) - (t.trackNo > 0 ? CGFloat(StagePlan.foot) + 8 : 0) - 14, y: CGFloat(plan.album))
            }
        }
        // They belong to the page that is still. While one is moving they are gone.
        .opacity(AppModel.shared.turning ? 0 : 1)
        .animation(.easeOut(duration: AppModel.shared.turning ? 0.07 : 0.16), value: AppModel.shared.turning)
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
            .onChanged { g in
                let app = AppModel.shared, lift = Lift.shared, dy = g.translation.height
                if lifting { lift.moved(dy); return }
                guard app.playerOpen, !passed else { return }
                if abs(dy) > abs(g.translation.width), dy < 0 || lift.open { lifting = true; lift.began(); lift.moved(dy) } else { passed = true; app.leavePlayer() }
            }
            .onEnded { g in if lifting { Lift.shared.ended(g.velocity.height) }; lifting = false; passed = false })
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
