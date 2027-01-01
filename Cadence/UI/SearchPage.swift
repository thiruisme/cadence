// The search page. What is typed is set as large as it goes; under it whatever has those words in its name: artists, albums,
// playlists and folders in their covers' colours, then the songs. A song is played with its album; swipes and holds are those of any list.

import SwiftUI
import UIKit

struct SearchPage: View {
    static let key = "\u{1f}search"
    private let search = Search.shared
    private let app = AppModel.shared
    private let player = Player.shared
    private let library = Library.shared
    @FocusState private var typing: Bool
    @State private var reach = ListReach()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let c = app.chrome, look = Look(c, name: "search"), found = search.found, few = found.groups.prefix(6), more = found.groups.dropFirst(6)
        let rows = Array(few) + found.songs + Array(more)
        let _ = reach.spot = { n, _, width in
            guard rows.indices.contains(n - 1) else { return nil }
            let n = rows[n - 1]
            return ListReach.Spot(to: width, inks: c, queue: n.track.map { t in { Player.shared.enqueue([t], $0) } }, hold: { typing = false; Panels.shared.show(.item(n, in: n.parent ?? n)) })
        }
        let _ = reach.key = { n in rows.indices.contains(n - 1) ? rows[n - 1].key : nil }
        GeometryReader { geo in
            let wide = app.wide, half = (geo.size.width / 2).rounded()
            (wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))) {
                VStack(spacing: 0) {
                    field(look, c, (wide ? half : geo.size.width) - 116).padding(.top, geo.safeAreaInsets.top).background(look.block.color)
                    if wide { PatternView(look: look).accessibilityHidden(true).onTapGesture { typing.toggle() } }
                }
                .frame(width: wide ? half : nil)
                List {
                    Group {
                        Color.clear.frame(height: 1).background { ListReach.Finder(reach: reach) }
                        ForEach(rows) { n in VStack(spacing: 0) { FoundRow(node: n, inks: c) { open(n) } } }
                    }
                    .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .environment(\.defaultMinListRowHeight, 1)
                .scrollContentBackground(.hidden).scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.immediately)
                .contentMargins(.bottom, app.wide ? WideRoom.foot : player.hasCurrent ? MiniPlayer.clear : 0, for: .automatic)
                .padding(.trailing, wide ? WideRoom.side : 0).padding(.top, wide ? WideRoom.bar : 0)
                .overlay(alignment: .trailing) {
                    if wide, WideRoom.side > 0 { VStack(spacing: 0) { look.block.color.frame(height: WideRoom.clock); PatternStrip(look: look) }.frame(width: WideRoom.side).allowsHitTesting(false).accessibilityHidden(true) }
                }
                .onScrollPhaseChange { _, now in Smooth.shared.hold(now != .idle, by: reach) }
                .onDisappear { Smooth.shared.hold(false, by: reach) }
                .overlay(alignment: .top) {
                    if wide, search.query.trimmingCharacters(in: .whitespaces).isEmpty { EmptyView() }
                    else if search.query.trimmingCharacters(in: .whitespaces).isEmpty { PatternView(look: look).ignoresSafeArea().accessibilityHidden(true).onTapGesture { typing.toggle() } }
                    else if rows.isEmpty, search.answered == search.query { Blank(title: "No results", inks: c) }
                }
                .background(c.ink)
            }
            .overlay(alignment: .top) { if wide { c.ink.frame(height: WideRoom.bar) } }          // an iPad's clock stands on the dark bar, as on every page
            .ignoresSafeArea(.container, edges: wide ? .all : .top)
        }
        .background(c.ink)
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden()
        .background { SwipeBack() }
        .onAppear {
            search.ready()
            if app.path.last?.keys == [Self.key] { app.paleTop = !(app.wide && WideRoom.bar > 0) && c.over(look.block) == c.poster[4]; app.pastHead = false }
            if search.query.isEmpty { typing = true }
        }
        .onChange(of: library.version) { search.look() }
        // The keyboard gives capitals. What came in otherwise is set in them when nothing has been typed for a moment: to change it any sooner loses letters.
        .task(id: search.query) {
            guard search.query != search.query.uppercased(), (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
            search.query = search.query.uppercased()
        }
    }

    private func field(_ look: Look, _ c: Palette, _ room: CGFloat) -> some View {
        @Bindable var search = search
        let type = look.type.color, shown = search.query.isEmpty ? "SEARCH" : search.query.uppercased()
        return HStack(spacing: 0) {
            Button { dismiss() } label: { Key(symbol: "chevron.left", inks: c, side: 38, ground: look.block).frame(width: 56, height: 92).contentShape(.rect) }
                .buttonStyle(Pressed(shrink: true)).accessibilityLabel("Back")
            TextField("", text: $search.query, prompt: Text("SEARCH").foregroundStyle(type.opacity(0.32)))
                .font(.tall(Self.size(shown, room), for: shown))
                .foregroundStyle(type).tint(type)
                .textInputAutocapitalization(.characters).autocorrectionDisabled().submitLabel(.search)
                .focused($typing)
                .frame(maxWidth: .infinity).frame(height: 92)
                .environment(\.colorScheme, .dark)
                .accessibilityLabel("Search")
            Button { search.query = ""; typing = true; Haptics.shared.play(.tick) } label: { Key(symbol: "xmark", inks: c, side: 38, ground: look.block).frame(width: 60, height: 92).contentShape(.rect) }
                .buttonStyle(Pressed(shrink: true)).accessibilityLabel("Clear")
                .opacity(search.query.isEmpty ? 0 : 1)
        }
    }
    /// As large as the line allows.
    private static func size(_ s: String, _ room: CGFloat) -> CGFloat {
        let most: CGFloat = 68, f = PosterType.face(s, most * 0.8) ?? .systemFont(ofSize: most, weight: .black, width: .compressed)
        return min(most, max(30, most * (room - 6) / max(1, (s as NSString).size(withAttributes: [.font: f]).width)))
    }

    private func open(_ n: Node) {
        typing = false
        guard let t = n.track else { app.path.append(NodePath(keys: n.keyPath)); return }
        if player.current != t {
            let songs = search.found.songs.compactMap(\.track)          // the songs on this page, as on any other; one alone goes on with its album
            if songs.count > 1, let i = songs.firstIndex(of: t) { player.play(songs, startAt: i, context: nil) } else {
                let album = library.keyPath(for: t, in: "albums").flatMap(library.node(keyPath:)), all = album?.shownTracks ?? [t]
                player.play(all, startAt: all.firstIndex(of: t) ?? 0, context: album)
            }
        } else if !player.isPlaying { player.toggle() }
        app.openPlayer()
    }
}

private struct FoundRow: View {
    let node: Node, inks: Palette
    let act: () -> Void
    private static let high: CGFloat = 72

    var body: some View {
        Button(action: act) {
            if let t = node.track {
                let on = AppModel.shared.listedID == t.id, type = on ? inks.ink : inks.pale, ground = on ? inks.pale : inks.ink
                HStack(spacing: 13) {
                    CoverTile(track: t, name: t.albumName, side: Self.high)
                    words("\(t.artistName), \(PosterType.plain(t.albumName))")
                    Spacer(minLength: 8)
                    if on { PlayingMark(ink: type) }
                    Text(formatTime(t.duration)).font(.tall(23)).monospacedDigit().fixedSize()
                }
                .padding(.trailing, 16).frame(height: Self.high).foregroundStyle(type).opacity(FarState.shared.ink(t)).background(ground)
                .overlay(alignment: .bottom) { Rectangle().fill(type.opacity(0.22)).frame(height: 1).padding(.leading, Self.high) }
            } else {
                Inked(track: node.cover, name: node.title) { p in
                    let look = Look(p, name: node.title)
                    HStack(spacing: 13) {
                        NodeCover(node: node, side: Self.high)
                        words(kind)
                        Spacer(minLength: 8)
                        Tally(count: node.children.count, inks: p, on: look.block, seed: look.seed, side: 50)
                    }
                    .padding(.trailing, 12).frame(height: Self.high).foregroundStyle(look.type.color).background(look.block.color)
                    .overlay(alignment: .bottom) { Rectangle().fill(look.type.color.opacity(0.22)).frame(height: 1).padding(.leading, Self.high) }
                }
            }
        }
        .buttonStyle(Pressed())
        .contentShape(.rect)
        .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(node.title), \(node.track.map(\.artistName) ?? kind)")
        .accessibilityAction { act() }
        .accessibilityAction(named: "Play next") { Player.shared.enqueue(node.track.map { [$0] } ?? node.allTracks, .top) }
        .accessibilityAction(named: "Play last") { Player.shared.enqueue(node.track.map { [$0] } ?? node.allTracks, .bottom) }
        .accessibilityAction(named: "More") { Panels.shared.show(.item(node, in: node.parent ?? node)) }
    }
    private var kind: String {
        switch node.kind { case .album: "Album, \(node.by)"; case .artist: "Artist"; case .playlist: "Playlist"; default: "Folder" }
    }
    private func words(_ note: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SongName(title: node.title, size: 28)
            Text(note).font(.system(size: 14, weight: .medium)).lineLimit(1).opacity(0.85)
        }
        .layoutPriority(1)
    }
}
