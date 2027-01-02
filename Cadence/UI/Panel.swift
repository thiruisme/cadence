// Panels — what the app offers and asks, laid over the page: flat slabs from edge to edge in the inks of whatever it is about,
// with its cover and its name on top. One at a time. A tap beside it, a swipe down or a small one to either side puts it away.

import SwiftUI

@MainActor @Observable
final class Panels {
    static let shared = Panels()

    enum About {
        case item(Node, in: Node)           // something in a list
        case playing                        // the song in the player
        case queued(Int)                    // a song of the queue, by its place there
        case page(Node)                     // how a page shows its things
        case add([Track], to: Node?)        // songs into a playlist, and what they are together
        case name(String?, [Track])         // of a playlist: one there is, or (nil) a new one with these songs
        case delete(String)                 // a playlist
        case sleep                          // when the music ends by itself
        case equaliser
        case listens                        // where songs are reported to, and as whom
        case privacy                        // what stays on the phone, and what does not
        case serverNew                      // music on a server: finding one and signing in
        case server(String), serverAgain(String), serverAddress(String)          // one of them; signing in again; another way to it

        var isDrawnOn: Bool { if case .equaliser = self { true } else { false } }
    }
    struct Open: Identifiable { let id: Int, about: About }

    private(set) var open: Open?
    var pull: CGFloat = 0                    // how far a finger has it down
    @ObservationIgnored private var count = 0
    private static let move = Animation.spring(response: 0.26, dampingFraction: 0.96)

    func show(_ a: About) {
        count += 1
        Haptics.shared.prepare()
        withAnimation(Self.move) { open = Open(id: count, about: a) }
    }
    /// A finger has come down on something: if it stays, its panel is to rise at once.
    func ready(_ t: Track?) {
        Self.bump.prepare()
        guard let t else { return }
        Task { _ = await ArtStore.shared.palette(t); _ = await ArtStore.shared.image(t, px: 384) }
    }
    private static let bump = UIImpactFeedbackGenerator(style: .medium)
    static func felt() { bump.impactOccurred() }
    func close() {
        guard open != nil else { return }
        withAnimation(Self.move) { open = nil }
    }
}

struct PanelHost: View {
    private let panels = Panels.shared
    private let app = AppModel.shared
    @State private var tall: CGFloat = 0                     // how high the open one would like to be

    var body: some View {
        GeometryReader { geo in
            let room = geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom, small = tall > room && room > 0 ? room / tall : 1          // a low window on an iPad: all of it is there, only smaller
            ZStack(alignment: .bottom) {
                if let p = panels.open {
                    app.chrome.ink.opacity(0.72).contentShape(.rect)
                        .onTapGesture { panels.close() }
                        .accessibilityHidden(true)
                        .transition(.opacity)
                    // On two pages a panel is a card of the phone's width, at the foot of the right one.
                    PanelView(about: p.about, above: geo.safeAreaInsets.top, foot: geo.safeAreaInsets.bottom, high: geo.size.height)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
                        .scaleEffect(small, anchor: app.wide ? .bottomTrailing : .bottom)
                        .frame(maxWidth: app.wide || geo.size.width > 560 ? 460 : .infinity).frame(maxWidth: .infinity, alignment: app.wide ? .trailing : .center).padding(.trailing, app.wide ? WideRoom.side : 0)
                        .offset(y: panels.pull)
                        .modifier(PutAway(all: true, by: p.about.isDrawnOn ? .subviews : .all))
                        .accessibilityAddTraits(.isModal)
                        .accessibilityAction(.escape) { panels.close() }
                        .id(p.id)
                        .transition(.move(edge: .bottom))
                }
            }
            // Its size is given and not left to what comes of ignoring the safe area: with the keyboard up that is too little by the height of the clock.
            .frame(width: geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing, height: geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom, alignment: .bottom)
            .allowsHitTesting(panels.open != nil)   // one on its way out is in nobody's way
            .ignoresSafeArea()                      // a panel goes down to the edge of the glass, and is told how much of that is not for use
        }
        .onChange(of: panels.open?.id) { panels.pull = 0 }
    }

    /// What puts a panel away. One that is drawn on with a finger has it on its head alone.
    fileprivate static var pull: some Gesture<DragGesture.Value> { DragGesture(minimumDistance: 12, coordinateSpace: .global).onChanged(pulled).onEnded(let_go) }
    /// The system has taken the finger away: nobody let go, and the panel goes back to where it was.
    fileprivate static func lost() {
        let panels = Panels.shared
        if panels.open != nil, panels.pull > 0 { withAnimation(.spring(response: 0.22, dampingFraction: 1)) { panels.pull = 0 } }
    }

    private static func pulled(_ g: DragGesture.Value) {
        let panels = Panels.shared
        guard panels.open != nil else { return }
        if abs(g.translation.width) > abs(g.translation.height) * 1.4, panels.pull < 8 { panels.close(); return }
        panels.pull = max(0, g.translation.height)
    }
    private static func let_go(_ g: DragGesture.Value) {
        let panels = Panels.shared
        if panels.pull > 56 || g.velocity.height > 300 { panels.close() }
        else { withAnimation(.spring(response: 0.22, dampingFraction: 1)) { panels.pull = 0 } }
    }
}

// ---------- What is on one ----------

private struct Offer {
    let title: String, symbol: String
    var label: String?                      // for VoiceOver, where the title says too little
    let act: () -> Void
}

/// Dragged down it is put away.
struct PutAway: ViewModifier {
    var all = false, by = GestureMask.all
    @GestureState private var touched = false
    func body(content: Content) -> some View {
        let pull = PanelHost.pull.updating($touched) { _, on, _ in on = true }
        Group { if all { content.highPriorityGesture(pull, including: by) } else { content.gesture(pull) } }
            .onChange(of: touched) { _, on in if !on { PanelHost.lost() } }
    }
}

/// What a panel was about is there no more: it goes too, and does not leave the page in the dark.
private struct Gone: View {
    var body: some View { Color.clear.frame(height: 1).onAppear { Panels.shared.close() } }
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
        case .playing: if let t = player.current { song(t, [[add([t], nil)] + [download([t], nil)].compactMap(\.self), [sleep, equaliser]] + (Lyrics.shared.song == t && Lyrics.shared.now != nil ? [[lyrics]] : []) + [places(t)]) } else { Gone() }
        case .queued(let i): if let t = player.queued(i) { song(t, queueOffers(i, t)) } else { Gone() }
        case .page(let n): PageChoices(node: n, foot: foot)
        case .sleep: SleepChoice(foot: foot)
        case .equaliser: CrescendoPanel(above: above, foot: foot, high: high)
        case .listens: ListenBrainzChoice(foot: foot, high: high)
        case .privacy: PrivacyNote(foot: foot)
        case .serverNew: ServerEntry(foot: foot, high: high)
        case .server(let id): if let s = Streams.shared.server(id) { ServerCard(server: s, foot: foot, high: high) } else { Gone() }
        case .serverAgain(let id): if let s = Streams.shared.server(id) { ServerEntry(to: s, again: s.found, foot: foot, high: high) } else { Gone() }
        case .serverAddress(let id): if let s = Streams.shared.server(id) { ServerEntry(to: s, foot: foot, high: high) } else { Gone() }
        case .add(let tracks, let n): PlaylistChoice(tracks: tracks, node: n, foot: foot, high: high)
        case .name(let id, let tracks): Naming(id: id, tracks: tracks, above: app.wide ? 0 : above, foot: foot, high: high)
        case .delete(let id):
            if let n = library.node(keyPath: ["playlists", id]) {
                Inked(track: n.cover, name: n.title) { sheet($0, n, note: n.children.isEmpty ? nil : "Songs are kept", rows: [[
                    Offer(title: "Delete", symbol: "trash.fill", label: "Delete \(n.title)") { delete(id) }, Offer(title: "Keep it", symbol: "arrow.uturn.backward") {}]]) }
            } else { Gone() }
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
            .animation(AppModel.blend, value: p)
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
            if let d = download(tracks, n) { out.append([d]) }
            if list.kind == .playlist, list.key != Playlists.favourites, !Playlists.shared.fixed.contains(list.key), n.track != nil {
                out.append([Offer(title: "Take out", symbol: "xmark", label: "Take out of \(list.title)") {
                    withAnimation(.snappy) { Playlists.shared.remove(n.key, from: list.key) }
                    Haptics.shared.play(.tick)
                }])
            }
        }
        if n.kind == .playlist, n.key != Playlists.favourites, !Playlists.shared.fixed.contains(n.key) { out.append(playlist(n)) }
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
    /// Songs of a server can be had on the phone for good.
    private func download(_ tracks: [Track], _ n: Node?) -> Offer? {
        let far = tracks.compactMap(\.served)
        guard !far.isEmpty else { return nil }
        let s = Streams.shared, list = n.flatMap { Playlist.served($0.key) }, on = list.map { s.isKept(list: $0.list, $0.account) } ?? far.allSatisfy { s.isKept($0.account, $0.song) }
        return Offer(title: on ? "Remove download" : "Download", symbol: on ? "xmark" : "arrow.down") {
            if let list { s.keep(list: list.list, list.account, !on); Book.shared.mark(tracks.filter(\.isServed), on ? "unkept" : "kept") } else { FarState.shared.save(tracks, !on) }
            Haptics.shared.play(on ? .tick : .land)
        }
    }
    private func favourite(_ t: Track) -> Offer {
        let on = Playlists.shared.isFavourite(t)
        return Offer(title: on ? "Unfavourite" : "Favourite", symbol: on ? "heart.slash.fill" : "heart.fill") {
            withAnimation(.snappy) { Playlists.shared.favourite(t, !on) }
            Haptics.shared.play(on ? .tick : .land)
        }
    }
    private var sleep: Offer {
        let s = SleepTimer.shared
        return Offer(title: s.afterSong ? "This song" : s.isOn ? "\(Int((s.left / 60).rounded(.up))) min" : "Sleep timer", symbol: "moon.fill",
                     label: s.afterSong ? "Sleeps after this song" : s.isOn ? "Sleeps in \(Int((s.left / 60).rounded(.up))) minutes" : nil) { panels.show(.sleep) }
    }
    private var lyrics: Offer { Offer(title: "Lyrics", symbol: "quote.opening") { Lyrics.shared.open = true } }
    private var equaliser: Offer { Offer(title: "Crescendo", symbol: "slider.vertical.3", label: "Crescendo equaliser") { panels.show(.equaliser) } }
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
        let orders = ViewSettings.sortChoices(node), two = orders.count > 3, fixed = Playlists.shared.fixed.contains(node.key)          // someone else's, on a server
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                Slab(title: "Search", symbol: "magnifyingglass", ground: p.poster[3], type: p.over(p.poster[3])) { panels.close(); AppModel.shared.search() }
                if node.kind == .playlist, !fixed, !node.children.isEmpty {
                    Slab(title: "Move songs", symbol: "arrow.up.arrow.down", ground: p.poster[1], type: p.over(p.poster[1])) { panels.close(); ArrangePage.open(node) }
                }
            }
            if node.kind == .playlist, !fixed, node.key != Playlists.favourites {
                HStack(spacing: 0) {
                    Slab(title: "Rename", symbol: "pencil", ground: p.poster[0], type: p.over(p.poster[0])) { panels.show(.name(node.key, node.allTracks)) }
                    Slab(title: "Delete", symbol: "trash.fill", ground: p.poster[4], type: p.over(p.poster[4])) { panels.show(.delete(node.key)) }
                }
            }
            if !AppModel.shared.wide {                           // two pages have a size of their own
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
            }
            let rows = two ? stride(from: 0, to: orders.count, by: 2).map { Array(orders[$0..<min($0 + 2, orders.count)]) } : [orders]
            ForEach(rows.indices, id: \.self) { r in
                HStack(spacing: 0) {
                    ForEach(rows[r], id: \.id) { o in
                        let on = o.id == setting.sort || orders.count == 1, ground = p.poster[on ? 0 : 4]
                        Slab(title: o.label, symbol: on ? (setting.reverse != (o.id >= 7) ? "arrow.down" : "arrow.up") : nil, ground: ground, type: p.over(ground), foot: r == rows.count - 1 ? foot : 0) {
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
        let lists = (library.node(keyPath: ["playlists"])?.children ?? []).filter { $0 !== node && $0.key != Playlists.favourites && !Playlists.shared.fixed.contains($0.key) && Playlists.shared.takes($0.key, tracks) }.sorted { (used[$0.key] ?? 0) > (used[$1.key] ?? 0) }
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
    let above: CGFloat, foot: CGFloat, high: CGFloat           // the keyboard is in `foot`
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
                    .padding(EdgeInsets(top: 58, leading: 16, bottom: 18, trailing: AppModel.shared.wide ? 16 : max(16, AppModel.shared.clear.trailing)))          // and not under the clock of a closed Duo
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
            .frame(height: AppModel.shared.wide ? min(high, 330) + foot : high + above + foot)          // all there is over the keyboard; on two pages a card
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
