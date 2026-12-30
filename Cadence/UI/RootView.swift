// Root — the one surface: the stack of library pages, the mini player above them, the full player, which
// rises over everything as one sheet and goes back down the same way, and over all of it the panels.

import SwiftUI

struct RootView: View {
    @State private var app = AppModel.shared
    private let player = Player.shared
    private let library = Library.shared
    @State private var arriving = Import.shared

    var body: some View {
        ZStack {
            surface.ignoresSafeArea(.keyboard)
            PanelHost()
        }
        .tint(app.chrome.accent)
        .modifier(PhoneClock())
        .onChange(of: library.generation, initial: true) { app.restoreOnce() }
        .background(ChangeWatcher())
        .onOpenURL { url in                              // the widget
            guard url.scheme == "cadence" else { return }
            Task { await library.waitUntilLoaded(); if !app.playerOpen { app.openPlayer() } }
        }
        .fileImporter(isPresented: $arriving.picking, allowedContentTypes: [.audio, .folder], allowsMultipleSelection: true) { picked in
            if let urls = try? picked.get(), !urls.isEmpty { arriving.take(urls) }
        }
        #if DEBUG || TRIALS
        .task { ScrollTest.run() }
        #endif
    }

    private func size(_ w: CGFloat, _ h: CGFloat, _ s: EdgeInsets) {
        #if DEBUG || TRIALS
        log.notice("CADENCE-SIZE \(w) x \(h), clear of \(s.top) \(s.leading) \(s.bottom) \(s.trailing)")
        #endif
    }
    private var surface: some View {
        GeometryReader { geo in
            let height = geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom, across = geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing
            let wide = across > height && across >= 640
            let _ = app.wide == wide ? () : size(across, height, geo.safeAreaInsets)
            ZStack {
                Color.clear.onAppear {                      // the least a window of an iPad can be: a small iPhone's
                    for case let s as UIWindowScene in UIApplication.shared.connectedScenes { s.sizeRestrictions?.minimumSize = CGSize(width: 375, height: 600) }
                }.onChange(of: wide, initial: true) { app.wide = wide }.onChange(of: geo.safeAreaInsets, initial: true) { _, s in app.clear = s }.onChange(of: across, initial: true) { app.across = across }
                NavigationStack(path: $app.path) {                        // made anew when the version of the controls changes
                    NodeListView(keys: [])
                        .navigationDestination(for: NodePath.self) { NodeListView(keys: $0.keys) }
                }
                .id(app.marked)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if player.hasCurrent, !wide { MiniPlayer() }
                }
                .overlay { if wide, player.hasCurrent, !app.path.isEmpty { VStack(spacing: 0) { Spacer(minLength: 0).allowsHitTesting(false); WideBar() }.ignoresSafeArea() } }
                .accessibilityHidden(app.playerOpen)

                if player.hasCurrent {
                    PlayerScreen(insets: geo.safeAreaInsets)
                        .id(app.marked)
                        .ignoresSafeArea()
                        .offset(y: app.playerOpen ? 0 : height)
                        .allowsHitTesting(app.playerOpen)
                        .accessibilityHidden(!app.playerOpen)
                }
            }
        }
    }
}

/// The phone's own clock. Apart from the root, because it changes in the middle of a scroll, and the pages must not be looked at again for it.
private struct PhoneClock: ViewModifier {
    private let app = AppModel.shared
    func body(content: Content) -> some View {
        content.preferredColorScheme(app.paleTop ? .light : .dark)
            .statusBarHidden(app.playerOpen || app.pastHead)      // the player is a poster: nothing of the phone in it; and no clock is printed over covers
    }
}

/// Hears every change of song for the app model. A view of its own, so that a change of song
/// re-evaluates this and not the whole root: the lists under the player have no part in that frame.
private struct ChangeWatcher: View {
    private let player = Player.shared
    var body: some View {
        Color.clear.onChange(of: player.change, initial: true) { AppModel.shared.trackChanged() }          // at once, too: a song may have begun before there was a view to hear of it
    }
}

/// The player, folded up: no box of its own, only the cover's colour rising from the foot of the screen and
/// thinning out over the list, with the song's name set as a poster's and the song itself running past.
/// Tap it to open the player; swipe it sideways to change song, in the same directions as in the player.
struct MiniPlayer: View {
    static let high: CGFloat = 64, height: CGFloat = 74               // itself; with the air around it
    static let clear: CGFloat = height + 16                           // what a list leaves free at its end
    private let player = Player.shared
    private let app = AppModel.shared
    @State private var slide: CGFloat = 0
    @State private var shown: Track?
    @GestureState private var held = false

    var body: some View {
        let t = shown ?? player.current
        let c = app.chrome, on = c.over(c.poster[0]).color
        HStack(spacing: 0) {
            HStack(spacing: 12) {
                CoverTile(track: t, name: t?.albumName ?? "", side: 54)
                VStack(alignment: .leading, spacing: 1) {
                    Text(PosterType.plain(t?.title ?? "")).textCase(.uppercase).font(.tall(27, for: t?.title ?? "")).lineLimit(1)
                    WaveStrip(played: on, ahead: on.opacity(0.38), needle: on, pitch: 3.4, tall: 14, mirror: 8, live: !app.playerOpen, handles: false).frame(height: 22)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 16)
            .offset(x: slide)
            Button { player.toggle(); Haptics.shared.play(.tick) } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 24, weight: .black)).contentTransition(.symbolEffect(.replace.downUp, options: .speed(2.4)))
                    .frame(width: 64, height: Self.high).contentShape(.rect)
            }
            .buttonStyle(Pressed(shrink: true))
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
        }
        .foregroundStyle(on)
        .frame(height: Self.high)
        .contentShape(.rect)
        .onTapGesture { AppModel.shared.openPlayer() }
        .gesture(DragGesture(minimumDistance: 12)
            .updating($held) { _, on, _ in on = true }
            .onChanged { g in
                guard abs(g.translation.width) > abs(g.translation.height) else { return }
                let can = player.peekTrack(g.translation.width < 0 ? 1 : -1) != nil
                slide = can ? g.translation.width : g.translation.width * 0.3
            }
            .onEnded { g in
                let dx = g.translation.width, v = g.velocity.width
                let side = dx < 0 ? 1 : -1
                let sameWay = (v < 0) == (dx < 0)
                if abs(dx) > abs(g.translation.height), abs(dx) > 70 || (abs(v) > 400 && sameWay), player.peekTrack(side) != nil {
                    // The old title leaves the way the swipe went; the new one springs in from the other side.
                    shown = player.current
                    withAnimation(.easeIn(duration: 0.08)) { slide = CGFloat(-side) * 260 } completion: {
                        shown = nil
                        player.step(side)
                        slide = CGFloat(side) * 150
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) { slide = 0 }
                    }
                } else {
                    withAnimation(.interpolatingSpring(stiffness: 520, damping: 42)) { slide = 0 }
                }
            })
        // A finger the system takes away (a call, Control Center) is not said to have ended: the title goes home all the same.
        .onChange(of: held) { _, on in if !on, shown == nil, slide != 0 { withAnimation(.interpolatingSpring(stiffness: 520, damping: 42)) { slide = 0 } } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(t?.title ?? ""), \(t?.artistName ?? "")").accessibilityHint("Opens the player")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { app.openPlayer() }
        .accessibilityAction(named: player.isPlaying ? "Pause" : "Play") { player.toggle() }
        .accessibilityAction(named: "Next song") { player.step(1) }
        .accessibilityAction(named: "Previous song") { player.step(-1) }
        .frame(height: Self.height, alignment: .bottom)
        .background(alignment: .bottom) {
            // It is full only halfway down the mini player: above that the list shows through, behind the name too.
            let k: [(Double, Double)] = [(0, 0), (0.1, 0.06), (0.2, 0.22), (0.3, 0.48), (0.4, 0.73), (0.5, 0.9), (0.6, 0.98), (0.7, 1), (1, 1)]
            LinearGradient(stops: k.map { .init(color: c.base.opacity($0.1), location: $0.0) }, startPoint: .top, endPoint: .bottom)
                .padding(.top, -34).ignoresSafeArea(edges: [.bottom, .horizontal]).allowsHitTesting(false)
        }
    }
}
