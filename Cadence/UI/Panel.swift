// Panels — what the app offers and asks, laid over the page: flat slabs from edge to edge in the inks of whatever it is about,
// with its cover and its name on top. One at a time. A tap beside it, a swipe down or a small one to either side puts it away.

import MediaPlayer
import SwiftUI

@MainActor @Observable
final class Panels {
    static let shared = Panels()

    enum About {
        case item(Node, in: Node)           // something in a list
        case playing                        // the song in the player
        case queued(Int)                    // a song of the queue, by its place there
        case page(Node)                     // how a page shows its things
        case options                        // the library's
        case add([Track], to: Node?)        // songs into a playlist, and what they are together
        case name(String?, [Track])         // of a playlist: one there is, or (nil) a new one with these songs
        case delete(String)                 // a playlist
        case sleep                          // when the music ends by itself
        case icon                           // the app's on the home screen
        case listens                        // where songs are reported to, and as whom
        case privacy                        // what stays on the phone, and what does not
    }
    struct Open: Identifiable { let id: Int, about: About }

    private(set) var open: Open?
    @ObservationIgnored private var count = 0
    private static let move = Animation.spring(response: 0.26, dampingFraction: 0.96)

    func show(_ a: About) {
        count += 1
        Haptics.shared.prepare()
        withAnimation(Self.move) { open = Open(id: count, about: a) }
    }
    func close() {
        guard open != nil else { return }
        withAnimation(Self.move) { open = nil }
    }
}

struct PanelHost: View {
    private let panels = Panels.shared
    private let app = AppModel.shared
    @State private var pull: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                if let p = panels.open {
                    app.chrome.ink.opacity(0.72).contentShape(.rect)
                        .onTapGesture { panels.close() }
                        .accessibilityHidden(true)
                        .transition(.opacity)
                    PanelView(about: p.about, above: geo.safeAreaInsets.top, foot: geo.safeAreaInsets.bottom, high: geo.size.height)
                        .offset(y: pull)
                        .highPriorityGesture(DragGesture(minimumDistance: 12, coordinateSpace: .global).onChanged(pulled).onEnded(let_go))
                        .accessibilityAddTraits(.isModal)
                        .accessibilityAction(.escape) { panels.close() }
                        .id(p.id)
                        .transition(.move(edge: .bottom))
                }
            }
            // Its size is given and not left to what comes of ignoring the safe area: with the keyboard up that is too little by the height of the clock.
            .frame(width: geo.size.width, height: geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom, alignment: .bottom)
            .allowsHitTesting(panels.open != nil)   // one on its way out is in nobody's way
            .ignoresSafeArea()                      // a panel goes down to the edge of the glass, and is told how much of that is not for use
        }
        .onChange(of: panels.open?.id) { pull = 0 }
    }

    private func pulled(_ g: DragGesture.Value) {
        guard panels.open != nil else { return }
        if abs(g.translation.width) > abs(g.translation.height) * 1.4, pull < 8 { panels.close(); return }
        pull = max(0, g.translation.height)
    }
    private func let_go(_ g: DragGesture.Value) {
        if pull > 56 || g.velocity.height > 300 { panels.close() }
        else { withAnimation(.spring(response: 0.22, dampingFraction: 1)) { pull = 0 } }
    }
}

// ---------- What is on one ----------

private struct Offer {
    let title: String, symbol: String
    var label: String?                      // for VoiceOver, where the title says too little
    let act: () -> Void
}

private struct PanelView: View {
    let about: Panels.About
    let above: CGFloat, foot: CGFloat, high: CGFloat
    private let player = Player.shared
    private let app = AppModel.shared
    private let panels = Panels.shared
    private let library = Library.shared

    var body: some View {
        switch about {
        case .item(let n, let list): Inked(track: n.cover, name: n.title) { sheet($0, n, rows: offers(n, list)) }
        case .playing: if let t = player.current { song(t, [[add([t], nil), favourite(t)], [sleep], places(t)]) }
        case .queued(let i): if let t = player.queued(i) { song(t, queueOffers(i, t)) }
        case .page(let n): PageChoices(node: n, foot: foot)
        case .options: Options(foot: foot)
        case .sleep: SleepChoice(foot: foot)
        case .icon: IconChoice(foot: foot)
        case .listens: ListenBrainzChoice(foot: foot, high: high)
        case .privacy: PrivacyNote(foot: foot)
        case .add(let tracks, let n): PlaylistChoice(tracks: tracks, node: n, foot: foot, high: high)
        case .name(let id, let tracks): Naming(id: id, tracks: tracks, above: above, foot: foot)
        case .delete(let id):
            if let n = library.node(keyPath: ["playlists", id]) {
                Inked(track: n.cover, name: n.title) { sheet($0, n, note: n.children.isEmpty ? nil : "Songs are kept", rows: [[
                    Offer(title: "Delete", symbol: "trash.fill", label: "Delete \(n.title)") { delete(id) }, Offer(title: "Keep it", symbol: "arrow.uturn.backward") {}]]) }
            }
        }
    }

    // ----- Laying it out -----

    private func sheet(_ p: Palette, _ n: Node, note: String? = nil, rows: [[Offer]]) -> some View {
        VStack(spacing: 0) {
            PanelHead(name: n.title, note: n.track.map { $0.artistName } ?? note, inks: p) { NodeCover(node: n, side: $0) }
            slabs(rows, p)
        }
    }
    private func song(_ t: Track, _ rows: [[Offer]]) -> some View {
        Inked(track: t, name: t.albumName) { p in
            VStack(spacing: 0) {
                PanelHead(name: t.title, note: t.artistName, inks: p) { CoverTile(track: t, name: t.albumName, side: $0) }
                slabs(rows, p)
            }
        }
    }
    /// No two slabs that touch are of one colour.
    private func slabs(_ rows: [[Offer]], _ p: Palette) -> some View {
        ForEach(rows.indices, id: \.self) { r in
            HStack(spacing: 0) {
                ForEach(rows[r].indices, id: \.self) { c in
                    let o = rows[r][c], ground = p.poster[[3, 4, 1, 0][(r % 2) * 2 + c % 2]]
                    Slab(title: o.title, symbol: o.symbol, ground: ground, type: p.over(ground), foot: r == rows.count - 1 ? foot : 0) { panels.close(); o.act() }
                        .accessibilityLabel(o.label ?? o.title)
                }
            }
        }
    }

    // ----- What can be done -----

    private func offers(_ n: Node, _ list: Node) -> [[Offer]] {
        let tracks = n.track.map { [$0] } ?? n.allTracks
        var out: [[Offer]] = []
        if n.track == nil, !tracks.isEmpty {
            out.append([Offer(title: "Play", symbol: "play.fill") { player.playNode(n, shuffle: false) }, Offer(title: "Shuffle", symbol: "shuffle") { player.playNode(n, shuffle: true) }])
        }
        if !tracks.isEmpty {
            out.append([Offer(title: "Play next", symbol: "arrow.up.to.line") { queue(tracks, .top) }, Offer(title: "Play last", symbol: "arrow.down.to.line") { queue(tracks, .bottom) }])
            out.append([add(tracks, n)] + (n.track.map { [favourite($0)] } ?? []))
            if list.kind == .playlist, list.key != Playlists.favourites, n.track != nil {
                out.append([Offer(title: "Take out", symbol: "xmark", label: "Take out of \(list.title)") {
                    withAnimation(.snappy) { Playlists.shared.remove(n.key, from: list.key) }
                    Haptics.shared.play(.tick)
                }])
            }
        }
        if n.kind == .playlist, n.key != Playlists.favourites { out.append(playlist(n)) }
        if let t = n.track { let p = places(t, but: list); if !p.isEmpty { out.append(p) } }
        return out
    }
    private func queueOffers(_ i: Int, _ t: Track) -> [[Offer]] {
        func change(_ what: @escaping () -> Void) -> () -> Void { { withAnimation(.snappy) { what() }; Haptics.shared.play(.tick) } }
        return [[Offer(title: "Play next", symbol: "arrow.up.to.line", act: change { player.requeue(i, .top) }), Offer(title: "Play last", symbol: "arrow.down.to.line", act: change { player.requeue(i, .bottom) })],
                [Offer(title: "Take out", symbol: "xmark", act: change { player.unqueue(i) }), Offer(title: "Clear all", symbol: "xmark.bin.fill", label: "Clear the queue", act: change { player.clearQueue() })],
                [add([t], nil), favourite(t)], places(t)]
    }

    private func queue(_ tracks: [Track], _ place: PlayQueue.Place) { player.enqueue(tracks, place); Haptics.shared.play(.land) }
    private func add(_ tracks: [Track], _ n: Node?) -> Offer { Offer(title: "Add to playlist", symbol: "plus") { panels.show(Playlists.shared.own.isEmpty ? .name(nil, tracks) : .add(tracks, to: n)) } }
    private func favourite(_ t: Track) -> Offer {
        let on = Playlists.shared.isFavourite(t)
        return Offer(title: on ? "Unfavourite" : "Favourite", symbol: on ? "heart.slash.fill" : "heart.fill") {
            withAnimation(.snappy) { Playlists.shared.favourite(t, !on) }
            Haptics.shared.play(on ? .tick : .land)
        }
    }
    private var sleep: Offer {
        let s = SleepTimer.shared
        return Offer(title: s.afterSong ? "Sleeps after this song" : s.isOn ? "Sleeps in \(Int((s.left / 60).rounded(.up))) min" : "Sleep timer", symbol: "moon.fill") { panels.show(.sleep) }
    }
    private func playlist(_ n: Node) -> [Offer] {
        [Offer(title: "Rename", symbol: "pencil") { panels.show(.name(n.key, n.allTracks)) }, Offer(title: "Delete", symbol: "trash.fill") { panels.show(.delete(n.key)) }]
    }
    /// The pages a song is on, but for the one that is open.
    private func places(_ t: Track, but here: Node? = nil) -> [Offer] {
        var out: [Offer] = []
        if here?.kind != .album { out.append(Offer(title: "Album", symbol: "arrow.right", label: "Go to album") { app.go(to: "albums", for: t) }) }
        out.append(Offer(title: "Artist", symbol: "arrow.right", label: "Go to artist") { app.go(to: "artists", for: t) })
        if t.isFile, here?.viewKey != "folders" { out.append(Offer(title: "Folder", symbol: "arrow.right", label: "Go to folder") { app.go(to: "folders", for: t) }) }
        return out
    }
    private func delete(_ id: String) {
        if app.path.last?.keys == ["playlists", id] { app.path.removeLast() }
        withAnimation(.snappy) { Playlists.shared.delete(id) }
        Haptics.shared.play(.splash)
    }
}

/// The cover and the name of what the panel is about.
private struct PanelHead<Cover: View>: View {
    let name: String
    var note: String?
    let inks: Palette
    @ViewBuilder let cover: (CGFloat) -> Cover
    var body: some View {
        let ground = inks.poster[0], type = inks.over(ground).color
        HStack(spacing: 0) {
            cover(124)
            VStack(alignment: .leading, spacing: 8) {
                PosterText(text: name, most: note == nil ? 3 : 2, lean: 0.4).fill(type)
                if let note { Text(note).font(.note(14.5, .semibold)).lineLimit(1).foregroundStyle(type) }
            }
            .padding(EdgeInsets(top: 14, leading: 14, bottom: note == nil ? 14 : 11, trailing: 16))
        }
        .frame(height: 124)
        .background(ground.color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(note.map { "\(name), \($0)" } ?? name)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One thing to press: a flat piece of colour with its sign and its word.
struct Slab: View {
    let title: String
    var symbol: String?
    let ground: RGB, type: RGB
    var high: CGFloat = 66, foot: CGFloat = 0
    let act: () -> Void
    var body: some View {
        Button(action: act) {
            HStack(spacing: 11) {
                if let symbol { Image(systemName: symbol).font(.system(size: 17, weight: .black)).frame(width: 22) }
                Text(title.uppercased()).font(.tall(30)).lineLimit(1).minimumScaleFactor(0.6)
                Spacer(minLength: 0)
            }
            .padding(.leading, 16).padding(.trailing, 8)
            .frame(maxWidth: .infinity).frame(height: high)
            .padding(.bottom, foot)
            .foregroundStyle(type.color).background(ground.color)
            .contentShape(.rect)
        }
        .buttonStyle(Pressed())
    }
}

// ---------- How a page is shown ----------

private struct PageChoices: View {
    let node: Node
    let foot: CGFloat
    private let settings = ViewSettings.shared
    private let panels = Panels.shared

    var body: some View {
        let setting = settings.get(node.viewKey), own = node.kind == .album || node.kind == .playlist || (node.kind == .folder && node.holdsSongs)
        if own { Inked(track: node.cover, name: node.title) { choices($0, setting) } } else { choices(AppModel.shared.chrome, setting) }
    }

    /// The sizes on one band, the orders on another: what is chosen is lit.
    private func choices(_ p: Palette, _ setting: ViewSetting) -> some View {
        let orders = ViewSettings.sortChoices(node), two = orders.count > 3
        return VStack(spacing: 0) {
            Slab(title: "Search", symbol: "magnifyingglass", ground: p.poster[3], type: p.over(p.poster[3])) { panels.close(); AppModel.shared.search() }
            if node.kind == .playlist, node.key != Playlists.favourites {
                HStack(spacing: 0) {
                    Slab(title: "Rename", symbol: "pencil", ground: p.poster[0], type: p.over(p.poster[0])) { panels.show(.name(node.key, node.allTracks)) }
                    Slab(title: "Delete", symbol: "trash.fill", ground: p.poster[4], type: p.over(p.poster[4])) { panels.show(.delete(node.key)) }
                }
            }
            HStack(spacing: 0) {
                ForEach(ViewMode.allCases, id: \.self) { m in
                    let on = m == setting.mode, ground = p.poster[on ? 3 : 1]
                    Button {
                        AppModel.shared.size(m, of: node)
                        Haptics.shared.play(.tick); panels.close()
                    } label: { Sizes(mode: m).fill(p.over(ground).color).frame(width: 46, height: 46).frame(maxWidth: .infinity).frame(height: 96).background(ground.color).contentShape(.rect) }
                        .buttonStyle(Pressed())
                        .accessibilityLabel(m.label).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            let rows = two ? stride(from: 0, to: orders.count, by: 2).map { Array(orders[$0..<min($0 + 2, orders.count)]) } : [orders]
            ForEach(rows.indices, id: \.self) { r in
                HStack(spacing: 0) {
                    ForEach(rows[r], id: \.id) { o in
                        let on = o.id == setting.sort || orders.count == 1, ground = p.poster[on ? 0 : 4]
                        Slab(title: o.label, symbol: on ? (setting.reverse ? "arrow.down" : "arrow.up") : nil, ground: ground, type: p.over(ground), foot: r == rows.count - 1 ? foot : 0) {
                            var s = setting
                            s.reverse = on ? !setting.reverse : false          // the order there is, chosen again, is turned round
                            if !on { s.sort = o.id }
                            withAnimation(.snappy) { settings.set(node.viewKey, s) }
                            Haptics.shared.play(.tick); panels.close()
                        }
                        .accessibilityValue(on ? (setting.reverse ? "Last first" : "In order") : "").accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
        }
    }
}

/// A picture of each view size: lines, lines with covers, three to a row, two to a row.
private struct Sizes: Shape {
    let mode: ViewMode
    func path(in r: CGRect) -> Path {
        Path { p in
            func add(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) { p.addRect(CGRect(x: r.minX + x * r.width, y: r.minY + y * r.height, width: w * r.width, height: h * r.height)) }
            func grid(_ n: Int) { let gap: CGFloat = 0.08, s = (1 - gap * CGFloat(n - 1)) / CGFloat(n); for i in 0..<n { for j in 0..<n { add(CGFloat(i) * (s + gap), CGFloat(j) * (s + gap), s, s) } } }
            switch mode {
            case .compact: for i in 0..<5 { add(0, CGFloat(i) * 0.22, 1, 0.12) }
            case .list: for i in 0..<3 { add(0, CGFloat(i) * 0.36, 0.28, 0.28); add(0.36, CGFloat(i) * 0.36, 0.64, 0.28) }
            case .grid3: grid(3)
            case .grid2: grid(2)
            }
        }
    }
}

// ---------- The library's options ----------

private struct Options: View {
    let foot: CGFloat
    private let library = Library.shared
    private let scrobbler = Scrobbler.shared
    private let app = AppModel.shared
    @State private var music = Library.shared.useMediaLibrary

    var body: some View {
        let p = app.chrome
        VStack(spacing: 0) {
            Button { library.rescan(); Haptics.shared.play(.tick) } label: {
                HStack(spacing: 11) {
                    Image(systemName: "arrow.clockwise").font(.system(size: 17, weight: .black)).frame(width: 22)
                    Text(library.scanning ? "LOOKING FOR MUSIC" : "LOOK FOR NEW MUSIC").font(.tall(30)).lineLimit(1).minimumScaleFactor(0.6).contentTransition(.interpolate)
                    Spacer(minLength: 0)
                    Tally(count: library.trackCount, inks: p, on: p.poster[0], seed: 2, side: 62)
                }
                .padding(.leading, 16).padding(.trailing, 12).frame(height: 88)
                .foregroundStyle(p.over(p.poster[0]).color).background(p.poster[0].color).contentShape(.rect)
            }
            .buttonStyle(Pressed())
            .accessibilityLabel("Look for new music").accessibilityValue(library.scanning ? "Looking" : plural(library.trackCount, "song"))
            Switch(title: "iPhone Music", symbol: "music.note", on: music && MPMediaLibrary.authorizationStatus() != .denied, inks: p, ground: p.poster[4]) {
                if !music || MPMediaLibrary.authorizationStatus() != .denied { music.toggle(); library.useMediaLibrary = music }
                guard music else { return }
                if MPMediaLibrary.authorizationStatus() == .denied, let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }          // only iOS can let it in again
                else { Task { await app.askForMusicLibraryOnce() } }
            }
            Switch(title: "ListenBrainz", symbol: "dot.radiowaves.left.and.right", on: ListenBrainz.shared.isIn, inks: p, ground: p.poster[1], waiting: scrobbler.isOn ? scrobbler.pending : 0, off: "SIGN IN") { Panels.shared.show(.listens) }
            Switch(title: "Marked controls", symbol: "hand.tap.fill", on: app.marked, inks: p, ground: p.poster[4]) { app.marked.toggle() }
            HStack(spacing: 0) {
                Slab(title: SleepTimer.shared.isOn ? "Sleep on" : "Sleep timer", symbol: "moon.fill", ground: p.poster[3], type: p.over(p.poster[3])) { Panels.shared.show(.sleep) }
                Slab(title: "App icon", symbol: "app.fill", ground: p.poster[0], type: p.over(p.poster[0])) { Panels.shared.show(.icon) }
            }
            HStack(spacing: 0) {
                Slab(title: "Add files", symbol: "folder.fill", ground: p.poster[1], type: p.over(p.poster[1]), foot: foot) { Panels.shared.close(); Import.shared.picking = true }
                Slab(title: "Privacy", symbol: "hand.raised.fill", ground: p.poster[4], type: p.over(p.poster[4]), foot: foot) { Panels.shared.show(.privacy) }
            }
        }
    }

    /// On is a lit block with the word in it, off is only the word.
    private struct Switch: View {
        let title: String, symbol: String, on: Bool
        let inks: Palette, ground: RGB
        var waiting = 0, foot: CGFloat = 0, off = "OFF"
        let act: () -> Void
        var body: some View {
            let type = inks.over(ground), lit = inks.poster[ground == inks.poster[3] ? 4 : 3]
            Button { act(); Haptics.shared.play(.tick) } label: {
                HStack(spacing: 11) {
                    Image(systemName: symbol).font(.system(size: 17, weight: .black)).frame(width: 22)
                    Text(title.uppercased()).font(.tall(30)).lineLimit(1).minimumScaleFactor(0.6)
                    if waiting > 0 { Tally(count: waiting, inks: inks, on: ground, seed: 1, side: 44) }
                    Spacer(minLength: 0)
                    Text(on ? "ON" : off).font(.tall(30)).fixedSize().padding(.horizontal, 12).frame(minWidth: 92).frame(maxHeight: .infinity)
                        .foregroundStyle(on ? inks.over(lit).color : type.color.opacity(off == "OFF" ? 0.5 : 1)).background(on ? lit.color : .clear)
                }
                .padding(.leading, 16).frame(height: 66)
                .foregroundStyle(type.color)
                .padding(.bottom, foot)
                .background(ground.color).contentShape(.rect)
            }
            .buttonStyle(Pressed())
            .accessibilityLabel(title).accessibilityValue((on ? "On" : off.capitalized) + (waiting > 0 ? ", \(waiting) waiting" : "")).accessibilityAddTraits(.isToggle)
        }
    }
}

// ---------- Playlists ----------

/// Which playlist: a new one, or one there is, the last one used first.
private struct PlaylistChoice: View {
    let tracks: [Track]
    let node: Node?
    let foot: CGFloat, high: CGFloat
    private let panels = Panels.shared
    private let library = Library.shared

    var body: some View {
        let _ = library.lists
        let used = Dictionary(Playlists.shared.all.map { ($0.id, $0.used) }, uniquingKeysWith: { a, _ in a })
        let lists = (library.node(keyPath: ["playlists"])?.children ?? []).filter { $0 !== node && $0.key != Playlists.favourites }.sorted { (used[$0.key] ?? 0) > (used[$1.key] ?? 0) }
        let t = tracks.first, name = node?.title ?? t?.title ?? ""
        Inked(track: t, name: t?.albumName ?? name) { p in
            VStack(spacing: 0) {
                PanelHead(name: name, note: "Add to a playlist", inks: p) { side in
                    if let node { NodeCover(node: node, side: side) } else { CoverTile(track: t, name: t?.albumName ?? "", side: side) }
                }
                Slab(title: "New playlist", symbol: "plus", ground: p.poster[3], type: p.over(p.poster[3]), foot: lists.isEmpty ? foot : 0) { panels.show(.name(nil, tracks)) }
                if !lists.isEmpty {
                    ScrollView {
                        VStack(spacing: 0) { ForEach(lists) { row($0) } }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollIndicators(.hidden)
                    .contentMargins(.bottom, foot, for: .scrollContent)
                    .frame(height: min(CGFloat(lists.count) * Self.row + foot, high * 0.5))
                    .background(p.ink)
                }
            }
        }
    }
    private static let row: CGFloat = 74

    private func row(_ n: Node) -> some View {
        let there = tracks.allSatisfy { t in n.child(key: t.id) != nil }
        return Inked(track: n.cover, name: n.title) { p in
            let look = Look(p, name: n.title)
            Button {
                guard !there else { Haptics.shared.play(.edge); return }
                Playlists.shared.add(tracks, to: n.key)
                Haptics.shared.play(.land); panels.close()
            } label: {
                HStack(spacing: 13) {
                    NodeCover(node: n, side: Self.row)
                    Text(PosterType.plain(n.title)).textCase(.uppercase).font(.tall(32, for: n.title)).lineLimit(1).minimumScaleFactor(0.6)
                    Spacer(minLength: 6)
                    if there { Image(systemName: "checkmark").font(.system(size: 20, weight: .black)).frame(width: 52) }
                    else { Tally(count: n.children.count, inks: p, on: look.block, seed: look.seed, side: 52) }
                }
                .padding(.trailing, 12).frame(height: Self.row)
                .foregroundStyle(look.type.color).background(look.block.color).contentShape(.rect)
            }
            .buttonStyle(Pressed())
            .accessibilityLabel("\(n.title), \(n.subtitle)").accessibilityValue(there ? "Already in it" : "")
        }
    }
}

/// The name of a playlist, set as a poster while it is typed.
private struct Naming: View {
    let id: String?
    let tracks: [Track]
    let above: CGFloat, foot: CGFloat           // the keyboard is in `foot`
    @State private var text = ""
    @FocusState private var typing: Bool
    private let panels = Panels.shared

    /// What it is called if nothing is typed.
    private var otherwise: String {
        if let id, let p = Playlists.shared.all.first(where: { $0.id == id }) { return p.name }
        let taken = Set(Playlists.shared.all.map { $0.name.lowercased() })
        return (1...).lazy.map { $0 == 1 ? "Mix" : "Mix \($0)" }.first { !taken.contains($0.lowercased()) }!
    }

    var body: some View {
        let given = text.trimmingCharacters(in: .whitespacesAndNewlines)
        Inked(track: tracks.first, name: given.isEmpty ? otherwise : given) { q in
            let p = tracks.isEmpty ? AppModel.shared.chrome : q, ground = p.poster[0], type = p.over(ground)
            VStack(spacing: 0) {
                PosterText(text: given.isEmpty ? otherwise : given, most: 4, lean: 0.5).fill(type.color.opacity(given.isEmpty ? 0.28 : 1))
                    .padding(EdgeInsets(top: 58, leading: 16, bottom: 18, trailing: 16))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .topLeading) {
                        Button { panels.close() } label: { Key(symbol: "xmark", inks: p, side: 38, ground: ground).frame(width: 60, height: 50).contentShape(.rect) }.accessibilityLabel("Cancel")
                    }
                HStack(spacing: 0) {
                    TextField("", text: $text, prompt: Text(otherwise.uppercased()).foregroundStyle(p.pale.opacity(0.4)))
                        .font(.tall(32, for: text)).foregroundStyle(p.pale).tint(p.pale)
                        .textInputAutocapitalization(.words).autocorrectionDisabled().submitLabel(.done)
                        .focused($typing).onSubmit(save)
                        .padding(.horizontal, 16).frame(maxWidth: .infinity).frame(height: 66).background(p.ink)
                        .environment(\.colorScheme, .dark)               // the keyboard goes by it
                        .accessibilityLabel("Name of the playlist")
                    Slab(title: "Save", symbol: "checkmark", ground: p.poster[3], type: p.over(p.poster[3]), act: save).frame(width: 128)
                }
            }
            .padding(.top, above).padding(.bottom, foot)
            .background { VStack(spacing: 0) { ground.color; p.ink.frame(height: foot) } }
        }
        .onAppear {
            if id != nil { text = otherwise }
            typing = true
        }
    }

    private func save() {
        let given = text.trimmingCharacters(in: .whitespacesAndNewlines), name = given.isEmpty ? otherwise : given
        withAnimation(.snappy) { if let id { Playlists.shared.rename(id, name) } else { Playlists.shared.make(name, tracks) } }
        Haptics.shared.play(.land)
        typing = false
        panels.close()
    }
}

// ---------- Where there is nothing ----------

/// One word for it, and under it what can be done about it, as things to press. Never how to go about it.
struct Blank<Acts: View>: View {
    let title: String
    let inks: Palette
    var on: RGB?                            // what it stands on; else the page's own dark ink
    var high: CGFloat = 150
    @ViewBuilder var acts: Acts
    var body: some View {
        let type = inks.over(on ?? inks.poster[4]).color
        VStack(spacing: 0) {
            PosterText(text: title, most: 2, lean: 0.5).fill(type).frame(height: high)
                .padding(16)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
            acts
        }
        .frame(maxWidth: .infinity)
    }
}
extension Blank where Acts == EmptyView {
    init(title: String, inks: Palette, on: RGB? = nil, high: CGFloat = 150) { self.init(title: title, inks: inks, on: on, high: high) { EmptyView() } }
}
