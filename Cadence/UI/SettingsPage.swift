// The settings: a first page that is all in view, and a short page behind each of its names. At the top stands what is used often, with
// how it is now; under it the pages. A line is one setting, its name at the left and how it stands at the right, written as one writes.
// One of several is chosen from all of them, never stepped through. Poster letters are only in the titles, colour only in a switch that is on.

import MediaPlayer
import SwiftUI

struct SettingsPage: View {
    static let key = "\u{1f}settings"
    enum Page: String, CaseIterable { case playback = "Playback", colours = "Colours", display = "Display", library = "Library", servers = "Servers", downloads = "Downloads" }

    let page: Page?                                          // nil: the first one
    private let app = AppModel.shared
    private let player = Player.shared
    @State private var chosen: Page = .playback              // on two pages: the one at the right
    @State private var place: ScrollPosition
    @State private var began: CGFloat
    @State private var tall: CGFloat = 0                     // how much room there is under the title

    /// How far down each page is. They are all made anew when the arrows are switched, and the one that is open is to stay where it was.
    static var down: [Page?: CGFloat] = [:]
    /// What is pulled sideways by hand itself: no swipe back begins there.
    static var bar = CGRect.null

    init(_ keys: [String]) {
        let p = keys.dropFirst().first.flatMap(Page.init)
        page = p; _place = State(initialValue: ScrollPosition(y: Self.down[p] ?? 0)); _began = State(initialValue: Self.down[p] ?? 0)
    }

    private var keys: [String] { [Self.key] + (page.map { [$0.rawValue] } ?? []) }
    private static let top: CGFloat = 104

    var body: some View {
        let p = app.chrome, head = p.poster[0]
        GeometryReader { geo in
            Group {
                if app.wide {
                    // The names at the left, and at the right the page that is open.
                    HStack(spacing: 0) {
                        VStack(spacing: 0) { title("Settings", p, head, geo.safeAreaInsets.top); list(p, geo, now: chosen) }.frame(width: (geo.size.width * 0.42).rounded())
                        Rectangle().fill(p.pale.opacity(0.16)).frame(width: 1)
                        VStack(spacing: 0) {
                            title(chosen.rawValue, p, p.poster[1], geo.safeAreaInsets.top, back: false)
                            if chosen == .colours { Example(p: p, side: WideRoom.side) }
                            ScrollView { lines(chosen, p).padding(.bottom, 12) }.scrollIndicators(.hidden).contentMargins(.bottom, WideRoom.foot, for: .automatic).id(chosen)
                                .padding(.trailing, WideRoom.side)
                        }
                    }
                } else {
                    VStack(spacing: 0) {
                        title(page?.rawValue ?? "Settings", p, head, geo.safeAreaInsets.top)
                        if page == .colours { Example(p: p) }          // it stays in sight, whatever is pulled under it
                        if let page {
                            ScrollView { lines(page, p).padding(.bottom, 12) }
                                .scrollIndicators(.hidden).scrollPosition($place)
                                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in if y >= 0 { Self.down[page] = y } }
                                .contentMargins(.bottom, player.hasCurrent ? MiniPlayer.clear : geo.safeAreaInsets.bottom, for: .automatic)
                        } else { list(p, geo, now: nil) }
                    }
                }
            }
            // Its width is given: left to itself the page stands in the middle of what the Duo's clock leaves free.
            .frame(width: app.wide ? geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing : nil)
            .ignoresSafeArea(.container, edges: app.wide ? .all : .top)
        }
        .background(p.ink)
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden()
        .background { SwipeBack() }
        .accessibilityAction(.escape) { app.back() }
        .onAppear { if began > 0 { let y = began; began = 0; Task { place.scrollTo(y: y) } } }          // once more, when it is known what the bar at the foot takes
        .onAppear { if app.path.last?.keys == keys { clock(p); app.pastHead = false } }
        .onChange(of: p) { if app.path.last?.keys == keys { clock(p) } }
        .onChange(of: app.wide) { if app.path.last?.keys == keys { clock(p) } }
        // Opened out, the page that was open is the one at the right.
        .onChange(of: app.wide, initial: true) { if app.wide, page != nil, app.path.last?.keys == keys { Self.opened = page; app.path.removeLast() } }
        .onAppear { if app.wide, page == nil, let o = Self.opened { chosen = o }; Self.opened = nil }
    }
    private static var opened: Page?
    /// The clock is to be read on what is under it: on two pages that is the title at the right.
    private func clock(_ p: Palette) { let g = p.poster[app.wide ? 1 : 0]; app.paleTop = p.over(g) == p.poster[4] }

    private func title(_ name: String, _ p: Palette, _ ground: RGB, _ above: CGFloat, back: Bool = true) -> some View {
        HStack(spacing: 0) {
            if back {
                Button { app.back() } label: { Key(symbol: "chevron.left", inks: p, side: 38, ground: ground).frame(width: 56, height: Self.top).contentShape(.rect) }
                    .buttonStyle(Pressed(shrink: true)).accessibilityLabel("Back")
            }
            PosterText(text: name, most: 1, lean: 0.45).fill(p.over(ground).color).padding(EdgeInsets(top: 8, leading: back ? 0 : Self.edge, bottom: 16, trailing: back ? 16 : WideRoom.side + 16))
                .accessibilityElement().accessibilityLabel(name).accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, alignment: .leading).frame(height: Self.top).padding(.top, above).background(ground.color)
    }

    /// The first page. Its lines are as high as lets all of it stand in view.
    private func list(_ p: Palette, _ geo: GeometryProxy, now: Page?) -> some View {
        let foot = app.wide ? WideRoom.foot : player.hasCurrent ? MiniPlayer.clear : 12, pages = Page.allCases.filter { $0 != .downloads || !Streams.shared.isEmpty }
        let line = max(44, min(58, (tall - foot - Self.gap) / CGFloat(pages.count + 5)))
        return ScrollView {
            First(p: p, line: line, gap: Self.gap, pages: pages, now: now) { open($0) }
        }
        .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
        .contentMargins(.bottom, app.wide ? WideRoom.foot : player.hasCurrent ? MiniPlayer.clear : geo.safeAreaInsets.bottom, for: .automatic)
        .onGeometryChange(for: CGFloat.self) { $0.size.height - $0.safeAreaInsets.bottom } action: { tall = $0 }
    }
    private func open(_ x: Page) {
        if app.wide { chosen = x; return }
        Self.down[x] = 0
        app.path.append(NodePath(keys: [Self.key, x.rawValue]))
    }
    @ViewBuilder private func lines(_ x: Page, _ p: Palette) -> some View {
        switch x {
        case .playback: PlaybackLines(p: p)
        case .colours: ColourLines(p: p)
        case .display: DisplayLines(p: p)
        case .library: LibraryLines(p: p)
        case .servers: ServerLines(p: p)
        case .downloads: DownloadLines(p: p)
        }
    }
    fileprivate static let edge: CGFloat = 16, gap: CGFloat = 22
}

// ---------- The first page ----------

private struct First: View {
    let p: Palette, line: CGFloat, gap: CGFloat, pages: [SettingsPage.Page], now: SettingsPage.Page?, open: (SettingsPage.Page) -> Void
    private let sleep = SleepTimer.shared, tone = Sound.shared, output = Output.shared, panels = Panels.shared, library = Library.shared, far = Streams.shared, scrobbler = Scrobbler.shared

    var body: some View {
        VStack(spacing: 0) {
            TimelineView(.periodic(from: .now, by: sleep.ends == nil ? 3600 : 15)) { _ in
                Opens("Sleep timer", sleep.afterSong ? "After this song" : sleep.isOn ? "\(max(1, Int((sleep.left / 60).rounded(.up)))) min left" : "Off", p, line, ruled: false) { panels.show(.sleep) }
            }
            Opens("Crescendo", tone.on ? tone.title : "Off", p, line) { panels.show(.equaliser) }
            OutputButton { Line("Playing on", tone.on && output.rate > 0 ? "\(output.name), \(String(format: "%g", (output.rate / 10).rounded() / 100)) kHz" : output.name, p, line) { Sign("chevron.right", p) } }.buttonStyle(Pressed())
            Color.clear.frame(height: gap)
            ForEach(pages, id: \.self) { x in
                Opens(x.rawValue, value(x), p, line, ruled: x != pages.first) { open(x) }
                    .background(p.pale.opacity(x == now ? 0.14 : 0)).accessibilityAddTraits(x == now ? .isSelected : [])
            }
            Opens("ListenBrainz", !ListenBrainz.shared.isIn ? "Off" : scrobbler.isOn && scrobbler.pending > 0 ? "\(scrobbler.pending) waiting" : "On", p, line) { panels.show(.listens) }
            Opens("Privacy", "", p, line) { panels.show(.privacy) }
        }
    }
    private func value(_ x: SettingsPage.Page) -> String {
        switch x {
        case .colours: Colours.shared.style.name + (Colours.shared.pick == .strongest ? "" : ", " + Colours.shared.pick.name)
        case .library: library.scanning ? "Checking" : plural(library.trackCount, "song")
        case .servers: far.servers.first { $0.mood != .fine }.map(ServerLines.state) ?? (far.servers.count > 1 ? "\(far.servers.count)" : far.servers.first?.account.server ?? "None")
        case .downloads: Smart.shared.on ? "Smart" : ""
        default: ""
        }
    }
}

// ---------- The pages ----------

private struct PlaybackLines: View {
    let p: Palette
    private let even = EvenVolume.shared, tone = Sound.shared, lyrics = Lyrics.shared, output = Output.shared
    var body: some View {
        VStack(spacing: 0) {
            Turns("Even volume", even.on, p, ruled: false) { even.turn(!even.on) }
            if tone.on { Headroom(p: p) }
            Turns("Lyrics", lyrics.on, p) { lyrics.on.toggle() }
            Turns("Device in player", output.shown, p) { output.shown.toggle() }
            if !Streams.shared.isEmpty { Turns("Download in player", FarState.shared.signed, p) { FarState.shared.signed.toggle() } }
        }
    }
}

/// The song the colours are shown on: the one that plays, or else the first album there is.
@MainActor private var shown: Track? { Player.shared.current ?? Library.shared.root.child(key: "albums")?.children.lazy.compactMap(\.cover).first { $0.hasArt } }

/// A poster as it is printed now.
private struct Example: View {
    let p: Palette
    var side: CGFloat = 0                                    // what the clock keeps for itself at the right
    private static let high: CGFloat = 176
    var body: some View {
        let t = shown, name = t?.albumName ?? "Cadence"
        Inked(track: t, name: name) { c in
            let look = Look(c, name: name, number: t?.trackNo ?? 0)
            HStack(spacing: 0) {
                ZStack { PatternView(look: look); CoverTile(track: t, name: name, side: Self.high * 0.74) }.frame(width: Self.high)
                VStack(alignment: .leading, spacing: 8) {
                    PosterText(text: t?.title ?? name, most: 3, gap: 5).fill(look.type.color)
                    if let t { Text(t.artistName).font(.note(15)).lineLimit(1).foregroundStyle(look.type.color).dynamicTypeSize(...DynamicTypeSize.xxxLarge) }
                }
                .padding(EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 16 + side)).frame(maxWidth: .infinity, maxHeight: .infinity).background(look.block.color)
            }
            .frame(height: Self.high)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("The colours on \(t?.title ?? name)")
    }
}

/// Each choice is printed in the colours it gives this cover.
private struct ColourLines: View {
    let p: Palette
    private let chosen = Colours.shared
    @State private var looked = 0
    var body: some View {
        let t = shown, _ = looked
        VStack(spacing: 0) {
            tiles("Style", 4, Style.allCases.map { s in (s.name, "", t.flatMap { ArtStore.shared.palette($0, chosen.pick, s) }) }, chosen.style.rawValue) { chosen.choose(Style(rawValue: $0)!, chosen.pick) }
            Color.clear.frame(height: 12)
            tiles("Picked by", 3, Pick.allCases.map { k in (k.name, k.what, t.flatMap { ArtStore.shared.palette($0, k, chosen.style) }) }, chosen.pick.rawValue) { chosen.choose(chosen.style, Pick(rawValue: $0)!) }
        }
        .task(id: t?.artKey) { if let t { await ArtStore.shared.look(t); looked += 1 } }
    }

    @Environment(\.dynamicTypeSize) private var size
    private func tiles(_ title: String, _ across: Int, _ all: [(name: String, what: String, inks: Palette?)], _ now: Int, _ choose: @escaping (Int) -> Void) -> some View {
        VStack(spacing: 0) {
            Line(title, "", p, 42, ruled: title != "Style") { EmptyView() }.accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: size.isAccessibilitySize ? 2 : across), spacing: 10) {
                ForEach(all.indices, id: \.self) { i in
                    let on = i == now, c = all[i].inks ?? p
                    Button { Haptics.shared.play(.tick); choose(i) } label: {
                        VStack(spacing: 5) {
                            VStack(spacing: 0) {
                                c.base
                                HStack(spacing: 0) { c.shade; c.hot; c.pale }.frame(height: 14)
                            }
                            .frame(height: 46).padding(4).overlay { Rectangle().strokeBorder(p.pale.opacity(on ? 1 : 0), lineWidth: 2) }
                            Text(all[i].name).font(.footnote).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(p.pale.opacity(on ? 1 : 0.7))
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(Pressed(shrink: true)).accessibilityLabel("\(title), \(all[i].name)").accessibilityHint(all[i].what).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, SettingsPage.edge - 4)
        }
    }
}

private struct DisplayLines: View {
    let p: Palette
    private let discs = DiscStyle.shared, history = History.shared, app = AppModel.shared
    var body: some View {
        VStack(spacing: 0) {
            OneOf("Disc names", ["Beside", "Above"], discs.band ? 1 : 0, p, spoken: ["Beside the songs", "Above the songs"], ruled: false) { discs.band = $0 == 1 }
            Turns("Name single discs", discs.always, p) { discs.always.toggle() }
            Turns("Play count in player", history.shown, p) { history.shown.toggle() }
            Turns("Play counts in lists", history.listed, p) { history.listed.toggle() }
            Turns("Arrows in lists", app.marked, p) { app.marked.toggle() }
            Turns("Reduce motion", Motion.shared.still, p) { Motion.shared.toggle() }
            Line("App icon", "", p) { EmptyView() }.accessibilityAddTraits(.isHeader)
            IconPicker(inks: p).frame(maxWidth: 460).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Where the songs come from.
private struct LibraryLines: View {
    let p: Palette
    private let library = Library.shared, arriving = Import.shared, history = History.shared
    @State private var music = Library.shared.useMediaLibrary
    var body: some View {
        VStack(spacing: 0) {
            Turns("Music app", music && MPMediaLibrary.authorizationStatus() != .denied, p, ruled: false) {
                if !music || MPMediaLibrary.authorizationStatus() != .denied { music.toggle(); library.useMediaLibrary = music }
                guard music else { return }
                if MPMediaLibrary.authorizationStatus() == .denied, let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }          // only iOS can let it in again
                else { Task { await AppModel.shared.askForMusicLibraryOnce() } }
            }
            Opens("Add files", arriving.copying ? "Adding" : "", p, sign: "plus") { arriving.picking = true }
            Opens("Check for new songs", library.scanning ? "Checking" : plural(library.trackCount, "song"), p, sign: "arrow.clockwise") { library.rescan(); Streams.shared.refresh(now: true) }
            Line("Plays counted", history.all.formatted(), p) { EmptyView() }.accessibilityElement(children: .combine)
        }
    }
}

private let qualities: [Quality] = [.low, .medium, .high, .original]
private func inBytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
private extension Quality { var short: String { self == .original ? "Original" : "\(rawValue)" } }

/// Music that is on a server, and how it comes from there.
private struct ServerLines: View {
    let p: Palette
    private let far = Streams.shared, panels = Panels.shared
    private static let rooms = [1, 2, 4, 8, 16, 32, 64, 0]
    var body: some View {
        VStack(spacing: 0) {
            ForEach(far.servers) { s in Opens(s.account.server, Self.state(s), p, ruled: s.id != far.servers.first?.id) { panels.show(.server(s.id)) } }
            Opens(far.isEmpty ? "Add music server" : "Add another server", "", p, sign: "plus", ruled: !far.isEmpty) { panels.show(.serverNew) }
            if !far.isEmpty {
                OneOf("Wi-Fi quality", qualities.map(\.short), qualities.firstIndex(of: far.quality), p, value: far.quality.name, spoken: qualities.map(\.name)) { far.quality = qualities[$0] }
                OneOf("Mobile quality", qualities.map(\.short), qualities.firstIndex(of: far.mobileQuality), p, value: far.mobileQuality.name, spoken: qualities.map(\.name)) { far.mobileQuality = qualities[$0] }
                OneOf("Aggressive caching", ["Off", "Wi-Fi", "Always"], [.off, .free, .always].firstIndex(of: far.wide), p, spoken: ["Off", "On Wi-Fi", "Always"]) { far.wide = [.off, .free, .always][$0] }
                OneOf("Recent songs limit", Self.rooms.map { $0 == 0 ? "∞" : "\($0)" }, Self.rooms.firstIndex(of: far.room), p, value: Self.room(far.room), spoken: Self.rooms.map(Self.room)) { far.room = Self.rooms[$0] }
                let _ = far.arrivals, now = StreamDesk.shared.store.room.passing
                Opens("Clear recent songs", now == 0 ? "None" : inBytes(now), p, sign: "xmark") { far.forgetPassing() }
            }
        }
    }
    private static func room(_ n: Int) -> String { n == 0 ? "No limit" : "\(n) GB" }
    static func state(_ s: Server) -> String {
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
}

/// What of it is on the phone to stay.
private struct DownloadLines: View {
    let p: Palette
    private let far = Streams.shared, smart = Smart.shared
    private static let rooms = [1, 2, 5, 10, 20, 50, 100]
    var body: some View {
        VStack(spacing: 0) {
            OneOf("Download quality", qualities.map(\.short), qualities.firstIndex(of: far.keptQuality), p, value: far.keptQuality.name, spoken: qualities.map(\.name), ruled: false) { far.keptQuality = qualities[$0] }
            Turns("Mobile data", far.keepOnMobile, p) { far.keepOnMobile.toggle() }
            Turns("Smart downloads", smart.on, p) { smart.on.toggle() }
            if smart.on {
                OneOf("Smart storage limit", Self.rooms.map(String.init), Self.rooms.firstIndex(of: smart.room), p, value: "\(smart.room) GB", spoken: Self.rooms.map { "\($0) GB" }) { smart.room = Self.rooms[$0] }
                Line("Smart songs", Self.stock(smart), p) { EmptyView() }.accessibilityElement(children: .combine)
            }
        }
    }
    private static func stock(_ s: Smart) -> String {
        let n = s.stock
        guard s.known.enough else {
            let k = s.known, left = max(0, Habits.Known.plays - k.plays)
            return left > 0 ? "After \(plural(left, "more play"))" : "After \(plural(max(1, Habits.Known.days - k.days), "more day"))"
        }
        return (n.here < n.wanted ? "\(n.here) of \(plural(n.wanted, "song"))" : plural(n.here, "song")) + ", " + inBytes(n.size)
    }
}

// ---------- What they are made of ----------

private struct Sign: View {
    let name: String, p: Palette
    init(_ n: String, _ p: Palette) { name = n; self.p = p }
    var body: some View { Image(systemName: name).font(.system(size: 14, weight: .semibold)).foregroundStyle(p.pale.opacity(0.5)).frame(width: 18) }
}

/// One line: what it is, how it stands, and what there is at its end. With very large letters the value goes under the name.
private struct Line<End: View>: View {
    let title: String, now: String, p: Palette, high: CGFloat, ruled: Bool, end: End
    @Environment(\.dynamicTypeSize) private var size
    init(_ t: String, _ n: String, _ p: Palette, _ high: CGFloat = 54, ruled: Bool = true, @ViewBuilder end: () -> End) { title = t; now = n; self.p = p; self.high = high; self.ruled = ruled; self.end = end() }
    var body: some View {
        HStack(spacing: 12) {
            if size.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) { name; if !now.isEmpty { value } }.padding(.vertical, 8)
                Spacer(minLength: 0)
            } else { name.lineLimit(1).minimumScaleFactor(0.8).layoutPriority(1); Spacer(minLength: 0); if !now.isEmpty { value } }
            end
        }
        .font(.body).padding(.horizontal, SettingsPage.edge).frame(maxWidth: .infinity, minHeight: high)
        .overlay(alignment: .top) { if ruled { Rule(p: p) } }
        .contentShape(.rect)
    }
    private var name: some View { Text(title).foregroundStyle(p.pale) }
    private var value: some View { Text(now).foregroundStyle(p.pale.opacity(0.6)).monospacedDigit().lineLimit(1).truncationMode(.middle).contentTransition(.identity) }
}
private struct Rule: View {
    let p: Palette
    var body: some View { Rectangle().fill(p.pale.opacity(0.14)).frame(height: 1).padding(.leading, SettingsPage.edge) }
}

/// Opens something, or does something at once: the sign says which.
private struct Opens: View {
    let title: String, now: String, p: Palette, high: CGFloat, sign: String, ruled: Bool, act: () -> Void
    init(_ t: String, _ n: String, _ p: Palette, _ high: CGFloat = 54, sign: String = "chevron.right", ruled: Bool = true, act: @escaping () -> Void) { title = t; now = n; self.p = p; self.high = high; self.sign = sign; self.ruled = ruled; self.act = act }
    var body: some View {
        Button { act(); Haptics.shared.play(.tick) } label: { Line(title, now, p, high, ruled: ruled) { Sign(sign, p) } }
            .buttonStyle(Pressed()).accessibilityElement(children: .combine).accessibilityLabel(title).accessibilityValue(now)
    }
}

private struct Turns: View {
    let title: String, on: Bool, p: Palette, ruled: Bool, act: () -> Void
    init(_ t: String, _ on: Bool, _ p: Palette, ruled: Bool = true, act: @escaping () -> Void) { title = t; self.on = on; self.p = p; self.ruled = ruled; self.act = act }
    var body: some View {
        Button { act(); Haptics.shared.play(.tick) } label: { Line(title, "", p, ruled: ruled) { Switch(on: on, inks: p) } }
            .buttonStyle(Pressed()).accessibilityElement(children: .combine).accessibilityLabel(title).accessibilityValue(on ? "On" : "Off").accessibilityAddTraits(.isToggle)
    }
}

/// One of several, all of them in view. Two stand beside the name, more in a row under it, and the value is said beside the name.
private struct OneOf: View {
    let title: String, all: [String], now: Int?, p: Palette, value: String, spoken: [String], ruled: Bool, pick: (Int) -> Void
    @Environment(\.dynamicTypeSize) private var size
    init(_ t: String, _ all: [String], _ now: Int?, _ p: Palette, value: String = "", spoken: [String], ruled: Bool = true, pick: @escaping (Int) -> Void) { title = t; self.all = all; self.now = now; self.p = p; self.value = value; self.spoken = spoken; self.ruled = ruled; self.pick = pick }
    var body: some View {
        if all.count < 3, !size.isAccessibilitySize {
            Line(title, "", p, ruled: ruled) { row(36).frame(width: 160) }
        } else {
            VStack(spacing: 0) {
                Line(title, value, p, 50, ruled: ruled) { EmptyView() }.accessibilityHidden(true)
                row(44).padding(.horizontal, SettingsPage.edge).padding(.bottom, 14)
            }
        }
    }
    private func row(_ high: CGFloat) -> some View {
        HStack(spacing: 1) {
            ForEach(all.indices, id: \.self) { i in
                let on = i == now
                Button { withAnimation(.snappy(duration: 0.16)) { pick(i) }; Haptics.shared.play(.tick) } label: {
                    Text(all[i]).font(.subheadline.weight(.medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6).dynamicTypeSize(...DynamicTypeSize.accessibility1)
                        .foregroundStyle(on ? p.ink : p.pale.opacity(0.8)).frame(maxWidth: .infinity).frame(height: high).background(on ? p.pale : p.pale.opacity(0.14)).frame(minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(Pressed(shrink: true)).accessibilityLabel("\(title), \(spoken[i])").accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

/// How much is left free for a curve that makes something louder: thirteen steps are too many to stand side by side, so it is a bar to pull.
private struct Headroom: View {
    let p: Palette
    private let tone = Sound.shared
    var body: some View {
        let said = String(format: "%g dB", tone.room)
        VStack(spacing: 0) {
            Line("Crescendo headroom", said, p, 50) { EmptyView() }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(p.pale.opacity(0.14))
                    Rectangle().fill(p.pale).frame(width: max(3, g.size.width * tone.room / 12))
                }
                .frame(height: 14).frame(maxHeight: .infinity).contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 4).onChanged { set($0.location.x / g.size.width) })
                .simultaneousGesture(SpatialTapGesture().onEnded { set($0.location.x / g.size.width) })
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { SettingsPage.bar = $0 }
            .onDisappear { SettingsPage.bar = .null }
            .frame(height: 44).padding(.horizontal, SettingsPage.edge).padding(.bottom, 10)
        }
        .accessibilityElement().accessibilityLabel("Crescendo headroom").accessibilityValue(said)
        .accessibilityAdjustableAction { set((tone.room + ($0 == .increment ? 1 : -1)) / 12) }
    }
    private func set(_ x: Double) {
        let v = (min(1, max(0, x)) * 12).rounded()
        if v != tone.room { tone.leave(room: v); Haptics.shared.play(.tick) }
    }
}

/// A switch with hard edges: filled and to the right is on.
struct Switch: View {
    let on: Bool, inks: Palette
    var body: some View {
        // A cover's own colour may be as dark as the page (Style.natural): then it is the pale one.
        let seen = inks.poster[0].contrast(inks.poster[4]) > 1.9, knob = seen && inks.poster[3].contrast(inks.poster[0]) > 1.8 ? inks.pale : inks.ink
        Rectangle().fill(on ? (seen ? inks.base : inks.pale) : inks.pale.opacity(0.22)).frame(width: 54, height: 30)
            .overlay(alignment: on ? .trailing : .leading) { Rectangle().fill(on ? knob : inks.pale.opacity(0.7)).frame(width: 24, height: 24).padding(3) }
            .animation(.snappy(duration: 0.14), value: on)
    }
}
