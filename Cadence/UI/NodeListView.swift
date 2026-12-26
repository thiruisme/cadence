// One page of the library: a list (or grid) of what a node holds.
//
// The list is a native List, so a library of thousands of songs scrolls like any system list, and the
// strip down the side (ListScrubber) goes by whatever it is ordered by. Swipes and holds are read in Swipes.
// Rows are plain values; a cover is decoded off the main thread at the size it is shown.

import SwiftUI

/// The ordered, sectioned form of a node's list, remembered while the library and the settings stay the same.
@MainActor
final class ContentCache {
    static let shared = ContentCache()
    private var generation = -1
    private var store: [String: ListContent] = [:]
    /// Playlists change without the rest of the library.
    private func stamp(_ n: Node) -> Int { n.keyPath.first == "playlists" ? Library.shared.lists : 0 }

    func content(_ node: Node, _ setting: ViewSetting) -> ListContent {
        let gen = Library.shared.generation
        if gen != generation { generation = gen; store = [:] }
        let key = "\(node.keyPath.joined(separator: "\u{1f}"))|\(setting.mode.rawValue)|\(setting.sort)|\(setting.reverse)|\(stamp(node))"
        if let hit = store[key] { return hit }
        if store.count > 12 { store = [:] }
        let c = ListContent.build(node: node, setting: setting)
        store[key] = c
        return c
    }
}

extension Node {
    /// What its page shows, in the order it shows it.
    @MainActor var shownItems: [Node] { ContentCache.shared.content(self, ViewSettings.shared.get(viewKey)).items }
    /// And all the songs in it, that way round.
    @MainActor var shownTracks: [Track] { track.map { [$0] } ?? shownItems.flatMap { $0.track.map { [$0] } ?? $0.allTracks } }
}

struct NodeListView: View {
    let keys: [String]
    private let library = Library.shared
    private let settings = ViewSettings.shared

    var body: some View {
        let _ = library.generation, _ = keys.isEmpty || keys[0] == "playlists" ? library.lists : 0
        if keys == [SearchPage.key] { SearchPage() }
        else if let node = library.node(keyPath: keys) {
            if node.kind == .root { LibraryHome(node: node) }
            else {
                let setting = settings.get(node.viewKey)
                NodePage(node: node, setting: setting, content: ContentCache.shared.content(node, setting))
            }
        } else {
            let c = AppModel.shared.chrome
            VStack { Blank(title: "Not found", inks: c, on: c.poster[0]).padding(.top, 60); Spacer() }
                .background(c.base)
                .navigationBarBackButtonHidden()
                .background { SwipeBack() }
        }
    }
}

// ---------- The top of the library ----------

/// Five posters, one for each way into the music, in the colours of the album that is playing.
/// Above them, out of sight until the page is pulled down, are the search bar and the options.
private struct LibraryHome: View {
    let node: Node
    private let library = Library.shared
    private let app = AppModel.shared
    private let player = Player.shared
    @State private var at = ScrollPosition()
    @State private var down = false
    private let arriving = Import.shared
    /// How far the page comes down. The bar then lies where the clock's row of the first poster has moved to, so it takes no more room than this.
    private static let pull: CGFloat = 64

    var body: some View {
        let c = app.chrome
        GeometryReader { geo in
            // All alike, and the first goes on up to the edge of the screen, under the clock.
            let top = geo.safeAreaInsets.top, room = geo.size.height - (player.hasCurrent ? MiniPlayer.height : 0)
            ScrollView {
                VStack(spacing: 0) {
                    if bare { empty(c).padding(.top, top + Self.pull) }
                    else {
                        c.poster[0].color.frame(height: Self.pull)
                        ForEach(Array(node.children.enumerated()), id: \.element.id) { i, n in
                            NavigationLink(value: NodePath(keys: n.keyPath)) {
                                HomeBlock(node: n, place: i, inks: c, above: i == 0 ? top : 0).frame(height: max(104, room / CGFloat(max(1, node.children.count))) + (i == 0 ? top : 0))
                            }
                            .buttonStyle(Pressed())
                        }
                    }
                }
                .overlay(alignment: .top) { bar(on: bare ? c.poster[4] : c.poster[0], hides: !bare).padding(.top, top).allowsHitTesting(bare || down) }
            }
            .scrollPosition($at)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y < Self.pull / 2 } action: { _, now in down = now }
            .scrollTargetBehavior(Drawer(high: bare ? 0 : Self.pull))
            .scrollIndicators(.hidden)
            .contentMargins(.bottom, player.hasCurrent ? MiniPlayer.height : 0, for: .automatic)
            .ignoresSafeArea(.container, edges: .top)
            .background(alignment: .top) { (bare ? c.ink : c.poster[0].color).frame(height: geo.size.height / 2).ignoresSafeArea() }          // pulled down further still, the first poster goes on
            .onAppear { shut() }
            .onChange(of: bare) { shut() }
            .onChange(of: library.loaded) { shut() }
        }
        .background(c.ink)
        .onAppear { if app.path.isEmpty { app.paleTop = pale; app.pastHead = false } }
        .onChange(of: pale) { if app.path.isEmpty { app.paleTop = pale } }
        .background { SwipeBack() }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var bare: Bool { library.trackCount == 0 && (library.loaded || library.slow) }
    /// The clock stands on the first poster: dark where that is pale.
    private var pale: Bool { !bare && app.chrome.over(app.chrome.poster[0]) == app.chrome.poster[4] }

    private func empty(_ c: Palette) -> some View {
        Blank(title: arriving.copying ? "Adding music" : library.scanning ? "Looking for music" : "No music", inks: c, high: 240) {
            if !library.scanning, !arriving.copying {
                Slab(title: "Add from Files", symbol: "folder.fill", ground: c.poster[3], type: c.over(c.poster[3])) {
                    arriving.picking = true
                }
                if !library.useMediaLibrary {
                    Slab(title: "Use iPhone Music", symbol: "music.note", ground: c.poster[0], type: c.over(c.poster[0])) {
                        library.useMediaLibrary = true
                        Task { await app.askForMusicLibraryOnce() }
                    }
                }
            }
        }
    }

    private func shut() { at.scrollTo(y: bare ? 0 : Self.pull) }

    /// Laid out as the posters are: the field takes the letters' part, up to the line where the pattern begins, and the options stand over the pattern.
    private func bar(on ground: RGB, hides: Bool) -> some View {
        let field = app.chrome.over(ground), type = app.chrome.over(field)
        return HStack(spacing: 0) {
            Button { app.search() } label: {
                HStack(spacing: 11) {
                    Image(systemName: "magnifyingglass").font(.system(size: 20, weight: .black)).padding(.leading, -2)          // so that it stands under the letters' edge
                    Text("SEARCH").font(.tall(32))
                    Spacer(minLength: 0)
                }
                .padding(.leading, 16).frame(height: Self.pull - 8)
                .foregroundStyle(type.color).background(field.color).contentShape(.rect)
            }
            .buttonStyle(Pressed()).accessibilityLabel("Search")
            Button { Panels.shared.show(.options) } label: { Key(symbol: "ellipsis", inks: app.chrome, side: 40, ground: ground).frame(width: HomeBlock.pattern, height: Self.pull - 8).contentShape(.rect) }
                .buttonStyle(Pressed(shrink: true)).accessibilityLabel("Library options")
        }
        // At rest it lies behind the clock, and is not to be seen there. It is all there when the page is down.
        .visualEffect { [pull = Self.pull] view, geo in
            let out = geo.bounds(of: .scrollView).map { -$0.minY } ?? 0          // where its top is on the screen
            return view.opacity(hides ? max(0, min(1, (out - 20) / (pull - 28))) : 1)
        }
    }
}

/// The page rests either with the bar in view or without it, never in between.
private struct Drawer: ScrollTargetBehavior {
    let high: CGFloat
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let to = target.rect.minY, open = context.originalTarget.rect.minY < high * 0.5
        guard to < high else { return }
        target.rect.origin.y = to > high * (open ? 0.3 : 0.7) ? high : 0          // a third of the way is meant, whichever way it goes
    }
}

private struct HomeBlock: View {
    let node: Node
    let place: Int
    let inks: Palette
    var above: CGFloat = 0              // the room the clock takes, on the first
    static let pattern: CGFloat = 74

    var body: some View {
        let ground = inks.poster[[0, 4, 3, 1, 4][place % 5]]
        let type = inks.over(ground)
        HStack(spacing: 0) {
            PosterText(text: node.title, most: 1, lean: 0.5).fill(type.color)
                .padding(EdgeInsets(top: above + (above > 0 ? 6 : 14), leading: 16, bottom: 14, trailing: 30))
            let look = Look(inks, name: node.key + "\(place)", number: place)
            PatternView(look: look).frame(width: Self.pattern)
                // Towards the top edge the pattern sinks into the poster, so that the clock's row, and the search bar that comes into it, stand on one colour.
                .overlay(alignment: .top) {
                    if above > 0 {
                        LinearGradient(stops: [.init(color: ground.color, location: 0.62), .init(color: ground.color.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom).frame(height: above + 34)
                    }
                }
                .overlay(alignment: .bottomTrailing) { if Marking.on { Key(symbol: "arrow.right", inks: inks, side: 40, ground: look.ground) } }
                // Lying across the edge between the letters and the pattern.
                .overlay(alignment: .topLeading) { Tally(count: node.children.count, inks: inks, on: ground, seed: place, side: 80).offset(x: -26, y: above > 0 ? above + 44 : 14) }
        }
        .background(ground.color)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(node.title), \(node.subtitle)")
    }
}

// ---------- A list ----------

private struct NodePage: View {
    let node: Node
    let setting: ViewSetting
    let content: ListContent
    private let player = Player.shared
    private let app = AppModel.shared
    @State private var pinchDone = false
    @State private var top = PageTop()
    @State private var reach = ListReach()
    @Environment(\.dismiss) private var dismiss

    private var inFront: Bool { app.path.last?.keys == node.keyPath }

    /// A page of songs that belong together, headed by their cover.
    private var isAlbum: Bool { node.kind == .album || node.kind == .playlist || (node.kind == .folder && node.holdsSongs) }

    var body: some View {
        // An album's page is printed in the album's own colours, the others in those of the album that is playing.
        GeometryReader { geo in
            let high = geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom
            if isAlbum { Inked(track: node.cover, name: node.title) { page($0, geo.safeAreaInsets, high) } } else { page(app.chrome, geo.safeAreaInsets, high) }
        }
    }

    private func page(_ c: Palette, _ safe: EdgeInsets, _ high: CGFloat) -> some View {
        let look = Look(c, name: isAlbum ? node.title : node.key)
        let head = isAlbum ? look.ground : look.block
        let pale = c.over(head) == c.poster[4]          // the clock has to be dark; scrolled, it is hidden, and nothing changes any more
        // Pictures in a grid have the same room on every side of them. On the right it is where the strip stands, on the left the years.
        let grid = setting.mode.columns > 1, gap = ListScrubber.width
        let lead = grid ? gap : content.dividers ? 34 : 0, trail = grid ? gap : 0
        // In a list the rows run on to the edge of the screen under the strip, and only what is in them keeps clear of it.
        let edge = grid || content.marks.isEmpty ? 0 : gap
        reach.spot = spot(c, lead, trail, grid ? gap : 0)
        reach.key = { [content] n in n > 0 ? content.row(n - 1)?.items.first?.key : nil }
        return ScrollViewReader { proxy in
            List {
                // The head of the page runs up under the clock and the buttons: nothing lies between them and the print.
                Group {
                    if isAlbum { AlbumHeader(node: node, look: look, inks: c, above: safe.top) { play(shuffle: $0) } } else { PageHeader(node: node, look: look, inks: c, above: safe.top) }
                }
                .background { ListReach.Finder(reach: reach) }
                .id(-1)
                .modifier(Printed())
                if content.items.isEmpty { nothing(c).background(c.ink).modifier(Printed()) }
                ForEach(content.sections) { section in
                    ForEach(section.rows) { row in
                        // The stack makes it one view. Without it the list cannot tell how many a row is, and builds every row there is to count them.
                        VStack(spacing: 0) { RowView(row: row, mode: setting.mode, numbered: content.numbered, activate: activate, inks: c, edge: edge) }
                            .padding(.trailing, trail)
                            .padding(.leading, lead)
                            .overlay(alignment: .topLeading) { if content.dividers, row.id == section.rows.first?.id { year(section, c, lead) } }
                            .padding(.top, grid ? gap : content.dividers && section.id > 0 && row.id == section.rows.first?.id ? 8 : 0)
                            .background(c.ink)
                            .id(row.id)
                            .modifier(Printed())
                    }
                }
            }
            .listStyle(.plain)
            .listSectionSpacing(0)
            .scrollIndicators(.hidden)
            .scrollContentBackground(.hidden)
            .scrollEdgeEffectHidden(true, for: .top)
            // The room the mini player keeps in RootView does not reach the pages inside the navigation stack: without this the last row stays under it.
            .contentMargins(.bottom, player.hasCurrent ? MiniPlayer.clear : 0, for: .automatic)
            .background { VStack(spacing: 0) { head.color.frame(height: 200); c.ink }.ignoresSafeArea() }       // pulled down, the page goes on in the colour of its head
            .environment(\.defaultMinListRowHeight, 10)
            .ignoresSafeArea(.container, edges: .top)
            .onScrollPhaseChange { _, now in Smooth.shared.hold(now != .idle, by: reach) }
            .onDisappear { Smooth.shared.hold(false, by: reach) }
            .onScrollGeometryChange(for: Int.self) { g in g.contentOffset.y > (isAlbum ? 470 : 210) ? 2 : (g.contentOffset.y > 64 ? 1 : 0) } action: { _, now in
                if top.past != (now == 2) { top.past = now == 2 }
                top.off = now > 0
                if inFront, app.pastHead != top.off { app.pastHead = top.off }
            }
            // Scrolled, the covers run under the buttons: towards the edge they sink into the page, as they do at the foot of the screen.
            .overlay(alignment: .top) {
                TopFade(top: top, ink: c.ink).frame(height: safe.top + 24).ignoresSafeArea(.container, edges: .top)
            }
            .overlay(alignment: .trailing) {
                if !content.marks.isEmpty {
                    ListScrubber(marks: content.marks, total: content.items.count, inks: c, reach: reach, on: types(c, head)) { i in
                        if i == 0 { proxy.scrollTo(-1, anchor: .top); return }
                        guard let row = content.row(of: i) else { return }
                        // It comes to rest just clear of the buttons.
                        var place = 1                                           // which row of the list that is, the head being the first
                        for x in content.sections {
                            if let k = x.rows.firstIndex(where: { $0.id == row }) { place += k; break }
                            place += x.rows.count
                        }
                        if !reach.bring(place, to: safe.top + 6) { proxy.scrollTo(row, anchor: .center) }
                    }
                    .padding(.top, isAlbum ? 60 : 176).padding(.bottom, player.hasCurrent ? MiniPlayer.clear : 10)
                }
            }
            .onChange(of: app.scrollRequest, initial: true) { _, request in
                guard let request, request.serial != app.answered, request.keys == node.keyPath, let row = content.position(ofKey: request.item) else { return }
                app.answered = request.serial
                proxy.scrollTo(row, anchor: .center)
            }
        }
        // Two fingers apart or together: the next larger or smaller view size.
        .simultaneousGesture(MagnifyGesture()
            .onChanged { g in
                guard !pinchDone, g.magnification > 1.25 || g.magnification < 0.8 else { return }
                pinchDone = true
                let next = setting.mode.rawValue + (g.magnification > 1 ? 1 : -1)
                if let m = ViewMode(rawValue: next) { setMode(m); UISelectionFeedbackGenerator().selectionChanged() }
            }
            .onEnded { _ in pinchDone = false })
        // A grid's posters are made ready off the main thread, ahead of the scroll: the names as outlines, and the colours of the covers.
        .task(id: "\(setting.mode)\(setting.sort)\(content.items.count)") {
            guard setting.mode.columns > 1, content.items.first?.kind != .album else { return }
            try? await Task.sleep(for: .milliseconds(120))
            let names = content.items.prefix(2000).map(\.title), big = setting.mode == .grid2          // as many as are remembered
            let work = Task.detached(priority: .userInitiated) { PosterText.warm(names, most: big ? 3 : 2, gap: big ? 4 : 3) }
            for i in content.items where !Task.isCancelled { if let t = i.cover, ArtStore.shared.cachedPalette(t) == nil { _ = await ArtStore.shared.palette(t) } }
            await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        }
        .navigationTitle(node.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        // The clock goes by the page in front, and not by those that lie under it.
        .onAppear { if inFront { app.paleTop = pale; app.pastHead = top.off } }
        .onChange(of: pale) { if inFront { app.paleTop = pale } }
        .navigationBarBackButtonHidden()
        .background { SwipeBack() }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { key("chevron.left", c, head) }.accessibilityLabel("Back") }
                .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1) }              // the name is on the page already, and a good deal larger
            ToolbarItemGroup(placement: .topBarTrailing) {
                if node.viewKey == "playlists" {
                    Button { Panels.shared.show(.name(nil, [])) } label: { key("plus", c, head) }.accessibilityLabel("New playlist")
                } else if !isAlbum {
                    Button { play(shuffle: true) } label: { key("shuffle", c, head) }.accessibilityLabel("Shuffle")
                    Button { play(shuffle: false) } label: { key("play.fill", c, head) }.accessibilityLabel("Play")
                }
                Button { Panels.shared.show(.page(node)) } label: { key("ellipsis", c, head) }.accessibilityLabel("View size and order")
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .tint(Color.primary)
    }

    /// The year a run of albums belongs to, running up the side of its first row.
    private func year(_ s: ListSection, _ c: Palette, _ wide: CGFloat) -> some View {
        let small = setting.mode == .compact, grid = setting.mode.columns > 1, known = Int(s.title) != nil
        return Text(known ? s.title : small ? "?" : "No year").font(.tall(small ? 22 : grid ? 27 : known ? 42 : 40)).foregroundStyle(c.pale).fixedSize()
            .rotationEffect(.degrees(-90)).offset(x: grid ? 1.5 : 0).frame(width: wide)
            .frame(height: small ? 50 : grid ? (known ? 54 : 78) : known ? 88 : 116)
            .accessibilityLabel("\(s.title), \(s.tail)")
    }

    /// A button of the bar: bare over the head of the page, on a square of its own once there are pictures under it.
    private func key(_ symbol: String, _ c: Palette, _ ground: RGB) -> some View {
        BarKey(top: top, symbol: symbol, inks: c, ground: ground)
    }

    /// A row with nothing of the system's own around it.
    private struct Printed: ViewModifier {
        func body(content: Content) -> some View {
            content.listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
        }
    }

    /// The colour of the letters in a row, which the strip's letters take where they lie on it; and the song whose cover it still waits for.
    private func types(_ c: Palette, _ head: RGB) -> (Int) -> (RGB, Track?) {
        { [content, playing = app.listedID, bands = setting.mode == .list] n in
            guard n > 0 else { return (c.over(head), nil) }
            guard let item = content.row(n - 1)?.items.first else { return (c.poster[3], nil) }
            if let t = item.track { return (c.poster[bands || setting.mode == .compact ? (t.id == playing ? 4 : 3) : 3], nil) }
            guard bands else { return (c.poster[3], nil) }
            let known = ArtStore.shared.cachedPalette(item.cover)
            return (Look(known ?? Palette.named(item.title), name: item.title).type, known == nil ? item.cover : nil)
        }
    }

    /// What a hand finds in a row of the list.
    private func spot(_ c: Palette, _ lead: CGFloat, _ trail: CGFloat, _ gap: CGFloat) -> (Int, CGFloat, CGFloat) -> ListReach.Spot? {
        { [content, node, setting] n, x, width in
            guard n > 0, let row = content.row(n - 1) else { return nil }                 // row 0 is the head
            let n = CGFloat(setting.mode.columns), wide = (width - lead - trail - gap * (n - 1)) / n, i = Int(floor((x - lead) / (wide + gap)))
            guard row.items.indices.contains(i) else { return nil }
            let item = row.items[i], from = lead + CGFloat(i) * (wide + gap)
            return ListReach.Spot(from: from, to: from + wide, inks: c, queue: item.track.map { t in { Player.shared.enqueue([t], $0) } }, hold: { Panels.shared.show(.item(item, in: node)) })
        }
    }

    @ViewBuilder private func nothing(_ c: Palette) -> some View {
        switch node.kind {
        case .playlist:
            Blank(title: node.key == Playlists.favourites ? "No favourites" : "Empty", inks: c, high: 96) {
                Slab(title: "Browse songs", symbol: "music.note", ground: c.poster[3], type: c.over(c.poster[3])) { app.path.append(NodePath(keys: ["songs"])) }
            }
        case .category where node.key == "playlists":
            Blank(title: "No playlists", inks: c) {
                Slab(title: "New playlist", symbol: "plus", ground: c.poster[3], type: c.over(c.poster[3])) { Panels.shared.show(.name(nil, [])) }
            }
        default: Blank(title: "Empty", inks: c)
        }
    }

    private func setMode(_ m: ViewMode) {
        app.size(m, of: node)
    }

    private func play(shuffle: Bool) {
        guard node.firstTrack != nil else { return }
        player.playNode(node, shuffle: shuffle)
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }

    /// A row was tapped: a song starts playing (and the player opens); anything else opens a level down.
    private func activate(_ item: Node) {
        guard let t = item.track else { app.path.append(NodePath(keys: item.keyPath)); return }
        let list = content.items.compactMap(\.track)
        let same = player.current == t && player.context === node
        if !same { player.play(list, startAt: list.firstIndex(of: t), context: node) }
        else if !player.isPlaying { player.toggle() }
        app.openPlayer()
    }
}

/// Whether a page is scrolled past its head. Read only by the few things that change with it, never by the page:
/// a page that is looked at again in the middle of a scroll costs four frames.
@MainActor @Observable
private final class PageTop {
    var past = false                                        // the head has gone by
    @ObservationIgnored var off = false                     // the page has been moved at all
}

private struct BarKey: View {
    let top: PageTop, symbol: String, inks: Palette, ground: RGB
    var body: some View { Key(symbol: symbol, inks: inks, side: 38, ground: top.past ? inks.poster[4] : ground).contentShape(.rect) }
}

private struct TopFade: View {
    let top: PageTop, ink: Color
    var body: some View {
        let k: [(Double, Double)] = [(0, 0.94), (0.3, 0.86), (0.55, 0.68), (0.72, 0.42), (0.86, 0.16), (1, 0)]
        LinearGradient(stops: k.map { .init(color: ink.opacity($0.1), location: $0.0) }, startPoint: .top, endPoint: .bottom)
            .opacity(top.past ? 1 : 0).animation(.easeOut(duration: 0.14), value: top.past).allowsHitTesting(false)
    }
}

/// The top of a page of albums, artists, songs, playlists or folders: its name, as large as it goes.
private struct PageHeader: View {
    let node: Node
    let look: Look
    let inks: Palette
    let above: CGFloat                  // the room the clock and the buttons take
    var body: some View {
        HStack(alignment: .bottom, spacing: 12) {
            PosterText(text: node.title, most: 2, lean: 0.5).fill(look.type.color)
            Tally(count: node.children.count, inks: inks, on: look.block, seed: look.seed, side: 92)
        }
        .frame(height: 136)
        .padding(EdgeInsets(top: above + 4, leading: 16, bottom: 16, trailing: 14))
        .frame(maxWidth: .infinity)
        .background(look.block.color)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(node.title), \(node.subtitle)")
    }
}

/// The top of an album's page, or a playlist's: its poster, and the two ways to start it.
private struct AlbumHeader: View {
    let node: Node
    let look: Look
    let inks: Palette
    let above: CGFloat
    let play: (Bool) -> Void
    var body: some View {
        let t = node.kind == .playlist ? nil : node.firstTrack, by = node.by
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                PatternView(look: look)
                    // Towards the top the pattern sinks into its ground, so that the clock and the buttons stand on one colour.
                    .overlay(alignment: .top) {
                        LinearGradient(stops: [.init(color: look.ground.color, location: 0.5), .init(color: look.ground.color.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom).frame(height: above + 34)
                    }
                look.block.color.frame(height: 40)
                NodeCover(node: node, side: 252)
            }
            .frame(height: above + 260)
            // Set as the song that is playing is: who above in Futura, the name, and under it the facts, very wide, one at either edge.
            VStack(spacing: 9) {
                if t != nil { Text(by.uppercased()).font(Font(PosterType.byline(by, 19))).lineLimit(1).minimumScaleFactor(0.66) }
                PosterText(text: node.title, most: 3).fill(look.type.color).frame(height: t == nil ? 166 : 138)
                HStack {
                    if let t, max(node.year, t.year) > 0 { Text(String(max(node.year, t.year))) }
                    if t == nil, !node.children.isEmpty { Text(long(node.children.reduce(0) { $0 + ($1.track?.duration ?? 0) })) }
                    Spacer(minLength: 12)
                    Tally(count: node.allTracks.count, inks: inks, on: look.block, seed: look.seed, side: 58)
                }
                .font(.system(size: 22, weight: .black).width(.expanded)).lineLimit(1).padding(.top, 4)
            }
            .foregroundStyle(look.type.color)
            .frame(maxWidth: .infinity)
            .padding(EdgeInsets(top: 14, leading: 16, bottom: 16, trailing: 16))
            if !node.children.isEmpty {
                HStack(spacing: 0) {
                    Slab(title: "Play", symbol: "play.fill", ground: inks.poster[3], type: inks.poster[4], high: 60) { play(false) }
                    Slab(title: "Shuffle", symbol: "shuffle", ground: inks.poster[4], type: inks.poster[3], high: 60) { play(true) }
                }
            }
        }
        .background(look.block.color)
    }

    /// How long a playlist plays.
    private func long(_ seconds: Double) -> String {
        let m = max(1, Int((seconds / 60).rounded()))
        return m < 60 ? "\(m) MIN" : "\(m / 60) H \(m % 60)"
    }
}

// ---------- Rows ----------

private struct RowView: View {
    let row: ListRow
    let mode: ViewMode
    let numbered: Bool
    let activate: (Node) -> Void
    let inks: Palette
    let edge: CGFloat

    var body: some View {
        if mode.columns == 1 {
            ItemButton(item: row.items[0], mode: mode, numbered: numbered, activate: activate, inks: inks, edge: edge)
        } else {
            HStack(alignment: .top, spacing: ListScrubber.width) {
                ForEach(row.items) { item in
                    let tile = ItemButton(item: item, mode: mode, numbered: numbered, activate: activate, inks: inks)
                    if item.kind == .album { tile } else {
                        Color.clear.aspectRatio(ItemButton.shape(mode), contentMode: .fit).frame(maxWidth: .infinity).overlay { InTurn(item: item) { tile } }
                    }
                }
                // An empty place at the end of a row is printed over; among albums, which are only their covers, it stays empty.
                ForEach(0..<(mode.columns - row.items.count), id: \.self) { i in
                    if row.items[0].kind == .album { Color.clear.aspectRatio(1, contentMode: .fit).frame(maxWidth: .infinity) }
                    else { PatternView(look: Look(inks, name: "\(row.id)", number: i)).aspectRatio(ItemButton.shape(mode), contentMode: .fit).frame(maxWidth: .infinity) }
                }
            }
        }
    }
}

/// While the list moves, a tile is put together in a frame of its own; until then, for a hundredth of a second at the edge of the screen, its place is one flat colour.
private struct InTurn<Tile: View>: View {
    let item: Node
    @ViewBuilder let tile: () -> Tile
    @State private var ready = !Smooth.shared.moving
    @State private var id = UUID()
    var body: some View {
        if ready { tile() } else {
            Look(ArtStore.shared.cachedPalette(item.cover) ?? Palette.named(item.title), name: item.title).block.color
                .onAppear { Smooth.shared.later(id) { ready = true } }
                .onDisappear { Smooth.shared.never(id) }
        }
    }
}

private struct ItemButton: View {
    let item: Node
    let mode: ViewMode
    let numbered: Bool
    let activate: (Node) -> Void
    let inks: Palette
    var edge: CGFloat = 0               // on the right: the strip stands there, on the row's own colour
    private let player = Player.shared
    static func shape(_ m: ViewMode) -> CGFloat { m == .grid2 ? 0.66 : 0.72 }

    var body: some View {
        let playing = item.track != nil && AppModel.shared.listedID == item.track?.id
        let _ = Library.shared.lists                        // for the hearts
        Button { activate(item) } label: {
            switch mode {
            case .compact: compact(playing)
            case .list: listRow(playing)
            default: if item.kind == .album { art } else { tile(playing) }
            }
        }
        .buttonStyle(Pressed())
        // What the swipes and the hold do, for whoever cannot see them.
        .accessibilityAction(named: "Play next") { player.enqueue(item.track.map { [$0] } ?? item.allTracks, .top) }
        .accessibilityAction(named: "Play last") { player.enqueue(item.track.map { [$0] } ?? item.allTracks, .bottom) }
        .accessibilityAction(named: "More") { Panels.shared.show(.item(item, in: item.parent ?? item)) }
    }

    /// The row that is playing is printed the other way round: flat and square, so it is never taken for the mini player.
    private func colours(_ playing: Bool) -> (type: Color, ground: Color) {
        guard playing else { return (inks.pale, inks.ink) }
        return (inks.ink, inks.pale)
    }
    /// Numbers and times are in one of the cover's own colours, beside a name in the pale or the dark ink.
    private func second(_ playing: Bool) -> Color {
        let on = playing ? inks.poster[3] : inks.poster[4], c = inks.badge(on: on)
        return (c.contrast(on) > 3 ? c : inks.over(on)).color
    }
    private func name(_ size: CGFloat) -> some View { SongName(title: item.title, size: size).layoutPriority(1) }
    private func time(_ playing: Bool) -> some View { Text(item.detail).font(.tall(23)).monospacedDigit().lineLimit(1).fixedSize().foregroundStyle(second(playing)) }
    @ViewBuilder private func heart(_ playing: Bool) -> some View {
        if let t = item.track, item.parent?.key != Playlists.favourites, Playlists.shared.isFavourite(t) {
            Image(systemName: "heart.fill").font(.system(size: 13, weight: .black)).foregroundStyle(second(playing)).padding(.trailing, mode == .compact ? 9 : 0).accessibilityLabel("Favourite")
        }
    }
    private func rule(_ c: Color) -> some View { Rectangle().fill(c.opacity(0.22)).frame(height: 1) }

    private func compact(_ playing: Bool) -> some View {
        let c = colours(playing)
        return HStack(spacing: 0) {
            if numbered, let t = item.track {
                Group { if playing { PlayingMark(ink: c.type) } else { Text(t.trackNo > 0 ? "\(t.trackNo)" : "·").font(.tall(40)).lineLimit(1).minimumScaleFactor(0.5).padding(.trailing, 5).foregroundStyle(second(playing)) } }
                    .frame(width: 48, alignment: .leading)
            }
            name(34)
            Spacer(minLength: 10)
            if item.kind == .track { heart(playing); time(playing) }
            else { Tally(count: item.children.count, inks: inks, on: inks.poster[4], seed: nameHash(item.title), side: 38) }
        }
        .padding(.leading, 16).padding(.trailing, 16 + edge)
        .frame(height: 60)
        .foregroundStyle(c.type).background(c.ground)
        .overlay(alignment: .bottom) { rule(c.type).padding(.trailing, edge) }
        .contentShape(.rect)
    }

    @ViewBuilder private func listRow(_ playing: Bool) -> some View {
        if item.kind == .track {
            let c = colours(playing)
            HStack(spacing: 13) {
                CoverTile(track: item.track, name: item.title, side: 72)
                VStack(alignment: .leading, spacing: 0) {
                    name(28)
                    if let t = item.track { Text("\(t.artistName), \(PosterType.plain(t.albumName))").font(.system(size: 14, weight: .medium)).lineLimit(1).opacity(0.8) }
                }
                .layoutPriority(1)
                Spacer(minLength: 8)
                if playing { PlayingMark(ink: c.type) }
                heart(playing)
                if !item.detail.isEmpty { time(playing) }
            }
            .padding(.trailing, 16 + edge)
            .frame(height: 72)
            .foregroundStyle(c.type).background(c.ground)
            .overlay(alignment: .bottom) { rule(c.type).padding(.leading, 72).padding(.trailing, edge) }
            .contentShape(.rect)
        } else {
            Inked(track: item.cover, name: item.title) { p in
                let look = Look(p, name: item.title)
                HStack(spacing: 0) {
                    NodeCover(node: item, side: 116)
                    HStack(spacing: 10) {
                        PosterText(text: item.title, most: 2).fill(look.type.color)
                        VStack(spacing: 4) {
                            Tally(count: item.children.count, inks: p, on: look.block, seed: look.seed, side: Marking.on ? 54 : 66)
                            if Marking.on { Key(symbol: "arrow.right", inks: p, side: 32, ground: look.block) }
                        }
                    }
                    .padding(EdgeInsets(top: 12, leading: 13, bottom: 12, trailing: 11 + edge))
                }
                .frame(height: 116)
                .background(look.block.color)
                .contentShape(.rect)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(item.title), \(item.subtitle)")
            }
        }
    }

    /// An album is its cover, edge to edge, and nothing else.
    private var art: some View {
        Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay { GeometryReader { geo in CoverTile(track: item.cover, name: item.title, side: geo.size.width) } }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(item.title), \(item.subtitle)")
    }

    /// A poster for whatever it is, laid out one of three ways.
    private func tile(_ playing: Bool) -> some View {
        Inked(track: item.cover, name: item.title) { p in
            let look = Look(p, name: item.title)
            Color.clear.aspectRatio(Self.shape(mode), contentMode: .fit).overlay {
                GeometryReader { geo in
                    let w = geo.size.width, big = mode == .grid2, pad: CGFloat = big ? 11 : 7
                    let cover = NodeCover(node: item, side: w)
                    // In the cover's top corner: a cover made up for want of one has its name at the foot.
                    let count = Tally(count: item.children.count, inks: p, on: look.block, seed: look.seed, side: big ? 54 : 38).padding(big ? 9 : 5)
                    let words = HStack(alignment: .bottom, spacing: big ? 6 : 2) {
                        VStack(alignment: .leading, spacing: big ? 6 : 0) {
                            PosterText(text: item.title, most: big ? 3 : 2, gap: big ? 4 : 3).fill(look.type.color)
                            if big, let t = item.track { Text(t.artistName).font(.note(13.5)).lineLimit(1).foregroundStyle(look.type.color) }
                        }
                        if Marking.on, item.track == nil || playing { Key(symbol: playing ? "waveform" : "arrow.right", inks: p, side: big ? 26 : 20, ground: look.block) }
                    }.padding(pad)
                    switch look.seed % 3 {
                    case 0: VStack(spacing: 0) { cover.overlay(alignment: .topLeading) { count }; words }
                    case 1: VStack(spacing: 0) { words; cover.overlay(alignment: .topLeading) { count } }
                    default:
                        VStack(spacing: 0) {
                            ZStack { PatternView(look: look); NodeCover(node: item, side: w * 0.72) }.frame(height: w).overlay(alignment: .topLeading) { count }
                            words
                        }
                    }
                }
            }
            .background(look.block.color)
        }
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.title), \(item.subtitle)")
    }
}
