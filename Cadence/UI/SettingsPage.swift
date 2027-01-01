// The settings: one quiet list on one ground. A line is one setting, its name at the left and how it stands at the right:
// a switch is on or off, an arrow opens a panel, and a sign does something at once. Colour is only in a switch that is on.

import MediaPlayer
import SwiftUI

struct SettingsPage: View {
    static let key = "\u{1f}settings"
    private let library = Library.shared
    private let scrobbler = Scrobbler.shared
    private let sleep = SleepTimer.shared
    private let discs = DiscStyle.shared
    private let output = Output.shared
    private let even = EvenVolume.shared
    private let tone = Sound.shared
    private let lyrics = Lyrics.shared
    private let app = AppModel.shared
    private let player = Player.shared
    private let panels = Panels.shared
    private let arriving = Import.shared
    private let far = Streams.shared
    private let history = History.shared
    @State private var music = Library.shared.useMediaLibrary
    @State private var place = ScrollPosition(y: SettingsPage.down)
    @State private var began = SettingsPage.down
    @Environment(\.dismiss) private var dismiss
    /// How far down the page is. Every page is made anew when the arrows are switched, and this one is to stay where it was.
    static var down: CGFloat = 0

    var body: some View {
        let p = app.chrome, head = p.poster[0]
        GeometryReader { geo in
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Button { dismiss() } label: { Key(symbol: "chevron.left", inks: p, side: 38, ground: head).frame(width: 56, height: 104).contentShape(.rect) }
                        .buttonStyle(Pressed(shrink: true)).accessibilityLabel("Back")
                    PosterText(text: "Settings", most: 1, lean: 0.45).fill(p.over(head).color).padding(EdgeInsets(top: 8, leading: 0, bottom: 16, trailing: 16))
                        .accessibilityElement().accessibilityLabel("Settings").accessibilityAddTraits(.isHeader)
                }
                .frame(maxWidth: .infinity, alignment: .leading).frame(height: 104).padding(.top, geo.safeAreaInsets.top).padding(.trailing, app.wide ? WideRoom.side : 0).background(head.color)
                ScrollView {
                    if app.wide {
                        // Two columns, and the lines as high as lets all of it stand under the title.
                        let high = geo.size.height + geo.safeAreaInsets.bottom - 104 - WideRoom.foot, line = max(44, min(60, (high - Self.head * 2 - 12) / 8))
                        HStack(alignment: .top, spacing: 0) {
                            VStack(spacing: 0) { playback(p, line); if far.isEmpty { privacy(p, line) } else { looks(p, line) } }.frame(maxWidth: .infinity)
                            VStack(spacing: 0) { songs(p, line); servers(p, line); downloads(p, line); if far.isEmpty { looks(p, line) } else { privacy(p, line) } }.frame(maxWidth: .infinity)
                        }
                    } else {
                        VStack(spacing: 0) { playback(p, 56); songs(p, 56); servers(p, 56); downloads(p, 56); looks(p, 56); privacy(p, 56) }.padding(.bottom, 12)
                    }
                }
                .scrollIndicators(.hidden).scrollPosition($place)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in if y >= 0 { Self.down = y } }
                .contentMargins(.bottom, app.wide ? WideRoom.foot : player.hasCurrent ? MiniPlayer.clear : geo.safeAreaInsets.bottom, for: .automatic)
                .padding(.trailing, app.wide ? WideRoom.side : 0)
            }
            // Its width is given: left to itself the page stands in the middle of what the Duo's clock leaves free.
            .frame(width: app.wide ? geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing : nil)
            .ignoresSafeArea(.container, edges: app.wide ? .all : .top)
        }
        .background(p.ink)
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden()
        .background { SwipeBack() }
        .onAppear { if began > 0 { let y = began; began = 0; Task { place.scrollTo(y: y) } } }          // once more, when it is known what the bar at the foot takes
        .onAppear { if app.path.last?.keys == [Self.key] { app.paleTop = p.over(head) == p.poster[4]; app.pastHead = false } }
        .onChange(of: p) { if app.path.last?.keys == [Self.key] { app.paleTop = p.over(p.poster[0]) == p.poster[4] } }
    }

    // ---------- The four groups ----------

    private func playback(_ p: Palette, _ line: CGFloat) -> some View {
        group("Playback", p) {
            TimelineView(.periodic(from: .now, by: sleep.ends == nil ? 3600 : 15)) { _ in
                opens("Sleep timer", sleep.afterSong ? "After this song" : sleep.isOn ? "\(max(1, Int((sleep.left / 60).rounded(.up)))) min left" : "Off", p, line) { panels.show(.sleep) }
            }
            opens("Crescendo equaliser", tone.on ? tone.title : "Off", p, line) { panels.show(.equaliser) }
            if tone.on { row("Crescendo headroom", String(format: "%g dB", tone.room), p, line) {
                HStack(spacing: 0) { ForEach([-1.0, 1], id: \.self) { d in
                    Button { tone.leave(room: tone.room + d); Haptics.shared.play(.tick) } label: { sign(d < 0 ? "minus" : "plus", p).frame(width: 40, height: line).contentShape(.rect) }.buttonStyle(Pressed(shrink: true)).accessibilityLabel(d < 0 ? "Less headroom" : "More headroom")
                } }
            } }
            toggle("Even out song volume", even.on, p, line) { even.turn(!even.on) }
            toggle("Show lyrics", lyrics.on, p, line) { lyrics.on.toggle() }
            OutputButton { row("Playing on", tone.on && output.rate > 0 ? "\(output.name), \(String(format: "%g", (output.rate / 10).rounded() / 100)) kHz" : output.name, p, line) { sign("chevron.right", p) } }.buttonStyle(Pressed())
            toggle("Show device in player", output.shown, p, line) { output.shown.toggle() }
        }
    }

    /// Where the songs come from.
    private func songs(_ p: Palette, _ line: CGFloat) -> some View {
        group("Songs", p) {
            toggle("Use songs from Music app", music && MPMediaLibrary.authorizationStatus() != .denied, p, line) {
                if !music || MPMediaLibrary.authorizationStatus() != .denied { music.toggle(); library.useMediaLibrary = music }
                guard music else { return }
                if MPMediaLibrary.authorizationStatus() == .denied, let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }          // only iOS can let it in again
                else { Task { await app.askForMusicLibraryOnce() } }
            }
            does("Add files", arriving.copying ? "Adding" : "", "plus", p, line) { arriving.picking = true }
            does("Check for new songs", library.scanning ? "Checking" : plural(library.trackCount, "song"), "arrow.clockwise", p, line) { library.rescan(); far.refresh(now: true) }
        }
    }

    /// Music that is on a server, and how it comes from there.
    private func servers(_ p: Palette, _ line: CGFloat) -> some View {
        group("Servers", p) {
            ForEach(far.servers) { s in opens(s.account.server, Self.state(s), p, line) { panels.show(.server(s.id)) } }
            does(far.isEmpty ? "Add music server" : "Add another server", "", "plus", p, line) { panels.show(.serverNew) }
            if !far.isEmpty {
                steps("Wi-Fi quality", Self.qualities, far.quality, \.name, p, line) { far.quality = $0 }
                steps("Mobile quality", Self.qualities, far.mobileQuality, \.name, p, line) { far.mobileQuality = $0 }
                steps("Recent songs limit", [1, 2, 4, 8, 16, 32, 64, 0], far.room, { $0 == 0 ? "No limit" : "\($0) GB" }, p, line) { far.room = $0 }
                let _ = far.arrivals, now = StreamDesk.shared.store.room.passing
                does("Clear recent songs", now == 0 ? "None" : Self.size(now), "xmark", p, line) { far.forgetPassing() }
            }
        }
    }
    /// What of it is on the phone to stay.
    @ViewBuilder private func downloads(_ p: Palette, _ line: CGFloat) -> some View {
        if !far.isEmpty {
            group("Downloads", p) {
                let smart = Smart.shared
                steps("Download quality", Self.qualities, far.keptQuality, \.name, p, line) { far.keptQuality = $0 }
                toggle("Use mobile data", far.keepOnMobile, p, line) { far.keepOnMobile.toggle() }
                toggle("Smart downloads", smart.on, p, line) { smart.on.toggle() }
                if smart.on {
                    steps("Smart storage limit", [1, 2, 5, 10, 20, 50, 100], smart.room, { "\($0) GB" }, p, line) { smart.room = $0 }
                    row("Smart songs", Self.stock(smart), p, line) { EmptyView() }
                }
            }
        }
    }
    private static let qualities: [Quality] = [.low, .medium, .high, .original]
    private static func size(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
    private static func stock(_ s: Smart) -> String {
        let n = s.stock
        guard s.known.enough else {
            let k = s.known, left = max(0, Habits.Known.plays - k.plays)
            return left > 0 ? "After \(plural(left, "more play"))" : "After \(plural(max(1, Habits.Known.days - k.days), "more day"))"
        }
        return (n.here < n.wanted ? "\(n.here) of \(plural(n.wanted, "song"))" : plural(n.here, "song")) + ", " + size(n.size)
    }
    private static func state(_ s: Server) -> String {
        switch s.mood {
        case .fine: plural(s.songs, "song")
        case .looking(let d): d > 0 ? "\(Int(d * 100)) %" : "Checking"
        case .away: "Not reachable"
        case .refused: "Signed out"
        case .strange: "New certificate"
        case .unsure: "Is it yours?"
        case .open: "Use it here?"
        }
    }
    /// One of several, one step at a time.
    private func steps<T: Equatable>(_ title: String, _ all: [T], _ now: T, _ name: @escaping (T) -> String, _ p: Palette, _ line: CGFloat, set: @escaping (T) -> Void) -> some View {
        let i = all.firstIndex(of: now) ?? 0
        return row(title, name(now), p, line) {
            HStack(spacing: 0) { ForEach([-1, 1], id: \.self) { d in
                let there = all.indices.contains(i + d)
                Button { if there { set(all[i + d]); Haptics.shared.play(.tick) } else { Haptics.shared.play(.edge) } } label: { sign(d < 0 ? "minus" : "plus", p).opacity(there ? 1 : 0.35).frame(width: 40, height: line).contentShape(.rect) }
                    .buttonStyle(Pressed(shrink: true)).accessibilityLabel("\(title), \(d < 0 ? "less" : "more")").accessibilityValue(name(now))
            } }
        }
    }

    private func looks(_ p: Palette, _ line: CGFloat) -> some View {
        group("Look", p) {
            pressed("App icon", act: { panels.show(.icon) }) {
                row("App icon", "", p, line) { Image("Icons/\(AppIcon.shared.now)").resizable().frame(width: 36, height: 36); sign("chevron.right", p) }
            }
            row("Disc names", "", p, line) {
                HStack(spacing: 0) { ForEach([false, true], id: \.self) { band in
                    let on = discs.band == band
                    Button { withAnimation(.snappy(duration: 0.16)) { discs.band = band }; Haptics.shared.play(.tick) } label: {
                        Text(band ? "ABOVE" : "BESIDE").font(.tall(20)).foregroundStyle(on ? p.ink : p.pale.opacity(0.7)).frame(width: 72, height: 32).background(on ? p.pale : p.pale.opacity(0.14))
                            .frame(height: line).contentShape(.rect)
                    }
                    .buttonStyle(Pressed(shrink: true)).accessibilityLabel(band ? "Disc names above the songs" : "Disc names beside the songs").accessibilityAddTraits(on ? .isSelected : [])
                } }
            }
            toggle("Name single discs too", discs.always, p, line) { discs.always.toggle() }
            toggle("Play count in player", history.shown, p, line) { history.shown.toggle() }
            toggle("Play counts in lists", history.listed, p, line) { history.listed.toggle() }
            toggle("Show arrows in lists", app.marked, p, line) { app.marked.toggle() }
            toggle("Reduce motion", Motion.shared.still, p, line) { Motion.shared.toggle() }
        }
    }

    /// What can leave the phone.
    private func privacy(_ p: Palette, _ line: CGFloat) -> some View {
        let there = ListenBrainz.shared.isIn, waiting = scrobbler.isOn ? scrobbler.pending : 0
        return group("Account and privacy", p) {
            opens("ListenBrainz", !there ? "Off" : waiting > 0 ? "\(waiting) waiting" : "On", p, line) { panels.show(.listens) }
            opens("Privacy", "", p, line) { panels.show(.privacy) }
            row("Plays counted", history.all.formatted(), p, line) { EmptyView() }.accessibilityElement(children: .combine)
        }
    }

    // ---------- What they are made of ----------

    private static let head: CGFloat = 54, edge: CGFloat = 16

    private func group(_ name: String, _ p: Palette, @ViewBuilder _ lines: () -> some View) -> some View {
        VStack(spacing: 0) {
            Text(name.uppercased()).font(.tall(20)).foregroundStyle(p.pale.opacity(0.6)).padding(.horizontal, Self.edge).padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading).frame(height: Self.head, alignment: .bottom)
                .accessibilityLabel(name).accessibilityAddTraits(.isHeader)
            lines()
        }
    }
    private func sign(_ n: String, _ p: Palette) -> some View { Image(systemName: n).font(.system(size: 15, weight: .black)).foregroundStyle(p.pale.opacity(0.6)).frame(width: 18) }

    /// One line: what it is, how it stands, and what a tap does with it.
    private func row(_ title: String, _ now: String, _ p: Palette, _ line: CGFloat, @ViewBuilder end: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text(title.uppercased()).foregroundStyle(p.pale).layoutPriority(1)
            Spacer(minLength: 0)
            if !now.isEmpty { Text(now.uppercased()).foregroundStyle(p.pale.opacity(0.6)).monospacedDigit().contentTransition(.identity) }
            end()
        }
        .font(.tall(25)).lineLimit(1).minimumScaleFactor(0.7)
        .padding(.horizontal, Self.edge).frame(maxWidth: .infinity).frame(height: line)
        .overlay(alignment: .top) { Rectangle().fill(p.pale.opacity(0.16)).frame(height: 1).padding(.leading, Self.edge) }
        .contentShape(.rect)
    }
    private func pressed(_ title: String, act: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button { act(); Haptics.shared.play(.tick) } label: { label() }.buttonStyle(Pressed()).accessibilityElement(children: .combine).accessibilityLabel(title)
    }
    private func opens(_ title: String, _ now: String, _ p: Palette, _ line: CGFloat, act: @escaping () -> Void) -> some View {
        pressed(title, act: act) { row(title, now, p, line) { sign("chevron.right", p) } }.accessibilityValue(now)
    }
    private func does(_ title: String, _ now: String, _ symbol: String, _ p: Palette, _ line: CGFloat, act: @escaping () -> Void) -> some View {
        pressed(title, act: act) { row(title, now, p, line) { sign(symbol, p) } }.accessibilityValue(now)
    }
    private func toggle(_ title: String, _ on: Bool, _ p: Palette, _ line: CGFloat, act: @escaping () -> Void) -> some View {
        pressed(title, act: act) { row(title, "", p, line) { Switch(on: on, inks: p) } }.accessibilityValue(on ? "On" : "Off").accessibilityAddTraits(.isToggle)
    }
}

/// A switch with hard edges: filled and to the right is on.
struct Switch: View {
    let on: Bool, inks: Palette
    var body: some View {
        Rectangle().fill(on ? inks.base : inks.pale.opacity(0.22)).frame(width: 54, height: 30)
            .overlay(alignment: on ? .trailing : .leading) { Rectangle().fill(on ? (inks.poster[3].contrast(inks.poster[0]) > 1.8 ? inks.pale : inks.ink) : inks.pale.opacity(0.7)).frame(width: 24, height: 24).padding(3) }
            .animation(.snappy(duration: 0.14), value: on)
    }
}
