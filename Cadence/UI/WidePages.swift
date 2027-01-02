// The library on two pages: an open iPhone Duo, or an iPad on its side. Its own layout, and not the phone's drawn wider.
//
//   Home       five spines on a shelf, and beside them the search, the settings and what plays
//   Browse     whatever is in the library, its name on a spine, in the order asked for; years or letters down the right to jump by
//   Album      the sleeve lies open: its poster to the left, its songs to the right, and the discs' spine in the fold
//
// On an open Duo the clock stands to the right of the pages. That column is never left empty: it belongs to the page beside it.

import SwiftUI
import UIKit

enum WideRoom {
    static let spine: CGFloat = 88
    /// The column on the right: the clock's, where there is one. That stands 48.5 from the edge, and the column is as wide as puts it in the middle.
    @MainActor static var column: CGFloat { side > 0 ? side : 58 }
    /// The same, or nothing on an iPad.
    @MainActor static var side: CGFloat { AppModel.shared.clear.trailing > 0 ? max(97, AppModel.shared.clear.trailing) : 0 }
    /// The middle of the clock, in that column: whatever stands under it stands in one line with it.
    @MainActor static var line: CGFloat { AppModel.shared.clear.trailing > 0 ? column - 48.5 : column / 2 }
    @MainActor static var top: CGFloat { AppModel.shared.clear.top }
    /// An iPad has its clock at the left and its battery at the right: they stand on the ink, and the colours begin under them.
    @MainActor static var bar: CGFloat { AppModel.shared.clear.trailing > 0 ? 0 : AppModel.shared.clear.top }
    /// What the bar at the foot takes.
    @MainActor static var foot: CGFloat { Player.shared.hasCurrent ? WideBar.high + max(0, AppModel.shared.clear.bottom - 14) : 0 }
    @MainActor static var clock: CGFloat { AppModel.shared.clear.trailing > 0 ? 112 : AppModel.shared.clear.top }
}

// ---------- Home ----------

struct WideHome: View {
    let node: Node
    private let app = AppModel.shared
    private let player = Player.shared

    var body: some View {
        let c = app.chrome
        GeometryReader { geo in
            let side = max(260, geo.size.width * 0.376).rounded(), whole = geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom
            HStack(spacing: 0) {
                ForEach(Array(node.children.enumerated()), id: \.element.id) { i, n in
                    NavigationLink(value: NodePath(keys: n.keyPath)) { Shelf(node: n, place: i, inks: c) }.buttonStyle(Pressed())
                }
                beside(c, side, whole).frame(width: side)
            }
        }
        .overlay(alignment: .top) { c.ink.frame(height: WideRoom.bar) }
        .ignoresSafeArea()
        .background(c.ink)
        .onAppear { clock(c) }
        .onChange(of: under(c)) { clock(c) }
        .background { SwipeBack() }
        .toolbar(.hidden, for: .navigationBar)
    }
    private func clock(_ c: Palette) { if app.path.isEmpty { app.paleTop = app.clear.trailing > 0 && c.over(under(c)) == c.poster[4]; app.pastHead = false } }
    /// What the Duo's clock stands on: the page beside the shelf.
    private func under(_ c: Palette) -> RGB { Look(c, name: player.current?.albumName ?? "home", number: player.current?.trackNo ?? 0).block }

    private struct Shelf: View {
        let node: Node, place: Int, inks: Palette
        var body: some View {
            let ground = inks.poster[[0, 4, 3, 1, 4][place % 5]], type = inks.over(ground).color
            VStack(spacing: 0) {
                Upright(text: node.title, lean: 0.5).fill(type).padding(EdgeInsets(top: WideRoom.top + 20, leading: 14, bottom: 48, trailing: 14))
                PatternView(look: Look(inks, name: node.key + "\(place)", number: place)).frame(height: 108)
                    .overlay(alignment: .top) { Tally(count: node.children.count, inks: inks, on: ground, seed: place, side: 74).offset(y: -37) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(ground.color).contentShape(.rect)
            .accessibilityElement(children: .ignore).accessibilityLabel("\(node.title), \(node.subtitle)")
        }
    }

    @ViewBuilder private func beside(_ c: Palette, _ wide: CGFloat, _ high: CGFloat) -> some View {
        let t = player.current, look = Look(c, name: t?.albumName ?? "home", number: t?.trackNo ?? 0), type = look.type.color, art = max(60, min(wide - 58, high - WideRoom.top - 356))          // in a low window the cover gives way
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                way("Search", "magnifyingglass", type) { app.search() }
                way("Settings", "gearshape.fill", type) { app.settings() }
            }
            .padding(EdgeInsets(top: WideRoom.top + 10, leading: 29, bottom: 10, trailing: 0))
            if t != nil {
                Button { app.openPlayer() } label: {
                    VStack(alignment: .leading, spacing: 14) {
                        CoverTile(track: t, name: t?.albumName ?? "", side: art).flies(Flight.home)
                        PosterText(text: t?.title ?? "", most: 2, lean: 0.45).fill(type).frame(width: art).frame(maxHeight: 96)
                    }
                    .padding(.top, 22).frame(maxWidth: .infinity)
                    .background(alignment: .top) { PatternView(look: look).frame(height: art * 0.44) }
                }
                .buttonStyle(Pressed()).accessibilityLabel("\(t?.title ?? ""), \(t?.artistName ?? "")").accessibilityHint("Opens the player")
                Spacer(minLength: 0)
                let third = look.third, on = c.over(third).color
                WaveStrip(played: on, ahead: on.opacity(0.36), needle: on, tall: 40, top: 16, mirror: 44, overshoot: 8, signs: true, live: !app.playerOpen).frame(height: 116).background(third.color)
            } else { PatternView(look: look).frame(maxHeight: .infinity) }
        }
        .frame(maxHeight: .infinity).background(look.block.color)
    }
    private func way(_ s: String, _ symbol: String, _ type: Color, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 21, weight: .black)).frame(width: 28, alignment: .leading)
                Text(s.uppercased()).font(.tall(36))
            }
            .foregroundStyle(type).frame(height: 46).contentShape(.rect)
        }
        .buttonStyle(Pressed(shrink: true)).accessibilityLabel(s)
    }
}

/// Poster letters running up a spine.
struct Upright: Shape {
    let text: String
    var lean: Float = 0.45
    func path(in r: CGRect) -> Path {
        PosterText(text: text, most: 1, lean: lean).path(in: CGRect(x: 0, y: 0, width: r.height, height: r.width))
            .applying(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: r.minX, ty: r.maxY))
    }
}

/// The spine every page of the library has on its left: the way back, what it is, and how many.
struct WideSpine: View {
    let title: String, ground: RGB, inks: Palette
    var count = 0
    var body: some View {
        let type = inks.over(ground)
        VStack(spacing: 6) {
            Button { AppModel.shared.back() } label: { Key(symbol: "chevron.left", inks: inks, side: 40, ground: ground).frame(width: WideRoom.spine, height: 56).contentShape(.rect) }
                .buttonStyle(Pressed(shrink: true)).accessibilityLabel("Back")
            if count > 0 { Tally(count: count, inks: inks, on: ground, seed: 1, side: 70) }
            Upright(text: title).fill(type.color).padding(.horizontal, 13).frame(maxHeight: 640)
                .accessibilityElement().accessibilityLabel(title).accessibilityAddTraits(.isHeader)
        }
        .padding(.top, WideRoom.top).padding(.bottom, 14).frame(width: WideRoom.spine).frame(maxHeight: .infinity).background(ground.color)
    }
}

// ---------- To browse ----------

struct WideBrowse: View {
    let node: Node, setting: ViewSetting, content: ListContent
    private let app = AppModel.shared
    private let player = Player.shared
    @State private var at = ScrollPosition(idType: Int.self)
    @State private var place = Place()               // where it has got to
    @State private var deal = 0                      // how often the order has been changed: with each the covers are laid anew
    @State private var before: [Node] = []           // what stood there until then, from the first in view on: the new covers go over it
    @State private var cleared: Task<Void, Never>?
    @Namespace private var lit

    var body: some View {
        let c = app.chrome, look = Look(c, name: node.key), songs = node.holdsSongs
        GeometryReader { geo in
            HStack(spacing: 0) {
                WideSpine(title: node.title, ground: look.block, inks: c, count: node.children.count)
                VStack(spacing: 0) {
                    orders(c).padding(.top, WideRoom.top)
                    if content.items.isEmpty { empty(c); Spacer(minLength: 0) }
                    else if songs { WideSongs(node: node, setting: setting, content: content, inks: c, place: place) }
                    else { covers(c, geo.size.width - WideRoom.spine - WideRoom.column) }
                }
                Marks(marks: content.marks, place: place, across: songs ? 1 : columns(geo.size.width - WideRoom.spine - WideRoom.column), inks: c) { i in
                    if songs { app.leap = Leap(serial: (app.leap?.serial ?? 0) + 1, item: i) } else { at.scrollTo(id: i / columns(geo.size.width - WideRoom.spine - WideRoom.column), anchor: .top) }
                }
                .padding(.top, WideRoom.clock).frame(width: WideRoom.column)
            }
            .padding(.bottom, WideRoom.foot)
        }
        .overlay(alignment: .top) { c.ink.frame(height: WideRoom.bar) }
        .ignoresSafeArea()
        .background(c.ink)
        .onAppear { if app.path.last?.keys == node.keyPath { app.paleTop = false; app.pastHead = false } }
        .navigationBarBackButtonHidden().toolbar(.hidden, for: .navigationBar)
        .background { SwipeBack() }
    }

    private var across: Int { columns(app.across - WideRoom.spine - WideRoom.column) }
    private func columns(_ wide: CGFloat) -> Int { max(3, Int((wide - 14) / 186)) }

    /// The orders it can be in; the one it is in, chosen again, is turned round. And what can be done with all of it.
    private func orders(_ c: Palette) -> some View {
        HStack(spacing: 0) {
            // Five words are more than an open Duo has room for at full size: they move closer, and only then get smaller.
            ViewThatFits(in: .horizontal) { words(c, 32, 22); words(c, 32, 14); words(c, 26, 10) }
            Spacer(minLength: 12)
            if node.viewKey == "playlists" { sign("plus", "New playlist", c) { Panels.shared.show(.name(nil, [])) } }
            else if !content.items.isEmpty {
                sign("shuffle", "Shuffle", c) { player.playNode(node, shuffle: true) }
                sign("play.fill", "Play", c) { player.playNode(node, shuffle: false) }
            }
            sign("magnifyingglass", "Search", c) { app.search() }
        }
        .padding(.leading, 30).frame(height: 60)
    }
    private func words(_ c: Palette, _ size: CGFloat, _ gap: CGFloat) -> some View {
        let all = ViewSettings.sortChoices(node), ink = c.poster[4], pale = c.poster[3]
        return HStack(spacing: 0) {
            ForEach(all, id: \.id) { o in
                let on = o.id == setting.sort || all.count == 1
                Button {
                    var s = setting; s.reverse = on ? !setting.reverse : false; if !on { s.sort = o.id }
                    Haptics.shared.play(.tick)
                    // The covers are in their new places at once; it is only that each is laid over the one before.
                    var now = Transaction(); now.disablesAnimations = true
                    let old = Motion.shared.still || node.holdsSongs ? [] : Array(content.items.dropFirst(place.row * across).prefix(across * 6))
                    withTransaction(now) { before = old; ViewSettings.shared.set(node.viewKey, s); at.scrollTo(edge: .top); deal += 1 }
                    cleared?.cancel()
                    cleared = Task { try? await Task.sleep(for: .milliseconds(620)); if !Task.isCancelled { before = [] } }
                } label: {
                    Text(o.label.uppercased()).font(.tall(size)).lineLimit(1).fixedSize().foregroundStyle((on ? ink : pale).color.opacity(on ? 1 : 0.55)).padding(.horizontal, gap).frame(height: 60)
                        .background { if on { pale.color.matchedGeometryEffect(id: "lit", in: lit) } }.contentShape(.rect)
                        .animation(Motion.shared.still ? nil : .snappy(duration: 0.24, extraBounce: 0), value: setting.sort)
                }
                .buttonStyle(Pressed()).accessibilityAddTraits(on ? .isSelected : []).accessibilityValue(on ? (setting.reverse ? "Last first" : "In order") : "")
            }
        }
    }
    private func sign(_ s: String, _ name: String, _ c: Palette, _ act: @escaping () -> Void) -> some View {
        Button { act(); Haptics.shared.play(.tick) } label: { Key(symbol: s, inks: c, side: 38, ground: c.poster[4]).frame(width: 52, height: 60).contentShape(.rect) }
            .buttonStyle(Pressed(shrink: true)).accessibilityLabel(name)
    }

    private func covers(_ c: Palette, _ wide: CGFloat) -> some View {
        let n = columns(wide), pitch = (wide - 14) / CGFloat(n), side = (pitch - 36).rounded(), items = content.items, rows = (items.count + n - 1) / n
        let first = Dictionary(content.marks.map { ($0.first, $0.label) }, uniquingKeysWith: { a, _ in a })
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(0..<rows, id: \.self) { r in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(r * n..<min(items.count, (r + 1) * n), id: \.self) { i in
                            tile(items[i], first[i], side, c)
                                .modifier(Laid(deal: deal, after: Double(i - r * n) * 0.028 + Double(r) * 0.045, over: before.indices.contains(i) ? before[i] : nil, side: side, inks: c))
                                .frame(width: pitch, alignment: .trailing)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 16)
                }
            }
            .scrollTargetLayout()
            .padding(.bottom, 24)
        }
        .scrollPosition($at)
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: Int.self) { [high = side + 66] g in max(0, Int((g.contentOffset.y + 24) / high)) } action: { _, now in place.row = now }
        .onScrollPhaseChange { _, now in Smooth.shared.hold(now != .idle, by: place); place.moving = now != .idle && now != .tracking; if now == .interacting { place.chosen = nil } }
        .onChange(of: app.scrollRequest, initial: true) { _, request in
            guard let request, request.serial != app.answered, request.keys == node.keyPath else { return }
            app.answered = request.serial
            if let i = items.firstIndex(where: { $0.key == request.item }) ?? items.firstIndex(where: { $0.allTracks.contains { $0.id == request.item } }) { at.scrollTo(id: i / n, anchor: .center) }
        }
        .onDisappear { Smooth.shared.hold(false, by: place) }
    }

    private func tile(_ n: Node, _ mark: String?, _ side: CGFloat, _ c: Palette) -> some View {
        let long = (mark?.count ?? 0) > 1
        return VStack(alignment: .leading, spacing: 0) {
            NodeCover(node: n, side: side).background { Flight.Spot(key: Flight.tile(n.keyPath)) }
            SongName(title: n.title, size: 23).foregroundStyle(c.pale).padding(.top, 5)
            Text(n.kind == .artist ? plural(n.children.count, "album") : n.subtitle.isEmpty ? plural(n.allTracks.count, "song") : n.subtitle).font(.note(13.5)).foregroundStyle(c.pale.opacity(0.7)).lineLimit(1)
        }
        .frame(width: side, height: side + 50, alignment: .topLeading)
        // The year, or the letter, stands where it begins.
        .overlay(alignment: .topLeading) {
            if let mark {
                Text(mark).font(.tall(26)).foregroundStyle(c.pale).fixedSize().rotationEffect(.degrees(long ? -90 : 0))
                    .frame(width: 26, height: long ? 58 : 28).offset(x: -29)
            }
        }
        .contentShape(.rect)
        .onTapGesture { app.open(n) }
        .gesture(Holding(may: { !place.moving }, down: { Panels.shared.ready(n.cover) }) { Panels.shared.show(.item(n, in: node)) })
        .accessibilityElement(children: .ignore).accessibilityLabel("\(n.title), \(n.subtitle)").accessibilityAddTraits(.isButton)
        .accessibilityAction { app.open(n) }
        .accessibilityAction(named: "More") { Panels.shared.show(.item(n, in: node)) }
    }

    @ViewBuilder private func empty(_ c: Palette) -> some View {
        Blank(title: node.key == "playlists" ? "No playlists" : "Empty", inks: c) {
            if node.key == "playlists" { Slab(title: "New playlist", symbol: "plus", ground: c.poster[3], type: c.over(c.poster[3])) { Panels.shared.show(.name(nil, [])) } }
        }
    }
}

/// Another order: every cover comes up over the one that stood there, one after the other from the left. The page is never empty.
private struct Laid: ViewModifier {
    let deal: Int, after: Double, over: Node?, side: CGFloat, inks: Palette
    @State private var shut = false
    func body(content: Content) -> some View {
        content
            .background(alignment: .topLeading) { if over != nil { inks.ink.padding(.leading, -34) } }          // the name and the year of the old one go under as well
            .clipShape(Rise(part: shut ? 0 : 1))              // a clip and not a mask: a mask is a picture of its own for every cover, all the time
            .background(alignment: .topLeading) {
                if let over {
                    VStack(alignment: .leading, spacing: 0) {
                        NodeCover(node: over, side: side)
                        SongName(title: over.title, size: 23).foregroundStyle(inks.pale).padding(.top, 5)
                    }
                    .frame(width: side, alignment: .topLeading).accessibilityHidden(true)
                }
            }
            .onChange(of: deal) {
                guard !Motion.shared.still else { return }
                var now = Transaction(); now.disablesAnimations = true
                withTransaction(now) { shut = true }
                withAnimation(.snappy(duration: 0.26, extraBounce: 0).delay(min(0.22, after))) { shut = false }
            }
    }
}

/// The lower part of it, with the room at the left where the year stands.
private struct Rise: Shape {
    var part: CGFloat
    var animatableData: CGFloat { get { part } set { part = newValue } }
    func path(in r: CGRect) -> Path { Path(CGRect(x: r.minX - 34, y: r.maxY - r.height * part, width: r.width + 34, height: r.height * part)) }
}

struct Leap: Equatable { var serial: Int, item: Int }

/// Where a page has got to. Apart from the page: only the strip is looked at again when a row goes by.
@MainActor @Observable
private final class Place {
    var row = 0                                      // the first in view
    @ObservationIgnored var moving = false
    var chosen: Int?                                 // the mark that was gone to, until a hand moves the page
}

/// Years, letters or minutes down the right side, in one line with the clock. A thumb on it takes the page there.
private struct Marks: View {
    let marks: [ListMark], place: Place, across: Int, inks: Palette
    let go: (Int) -> Void
    @GestureState private var held = false           // goes back by itself even when the system takes the finger away
    private var here: Int { place.chosen.flatMap { marks.indices.contains($0) ? $0 : nil } ?? marks.lastIndex { $0.first <= place.row * across } ?? 0 }
    private func choose(_ i: Int) {
        guard marks.indices.contains(i) else { return }
        place.chosen = i; Haptics.shared.play(.tick); go(marks[i].first)
    }
    var body: some View {
        GeometryReader { geo in
            let n = marks.count, slot = geo.size.height / CGFloat(max(1, n)), here = here, every = max(1, Int((23 / max(1, slot)).rounded(.up)))
            ZStack(alignment: .top) {
                ForEach(marks.indices, id: \.self) { i in
                    let on = i == here
                    if on || (i % every == 0 && abs(CGFloat(i - here)) * slot > 25) {
                        Text(marks[i].label).font(.tall(on ? 25 : 19)).foregroundStyle((on ? inks.poster[4] : inks.poster[3]).color).lineLimit(1).fixedSize()
                            .frame(width: 58, height: on ? 28 : 20).background(on ? inks.pale : .clear, ignoresSafeAreaEdges: [])          // else it runs on to the edge of the screen
                            .position(x: WideRoom.line, y: (CGFloat(i) + 0.5) * slot)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).updating($held) { _, on, _ in on = true }.onChanged { g in
                guard n > 0 else { return }
                let i = min(n - 1, max(0, Int(g.location.y / slot)))
                if i != place.chosen || !held { choose(i) }
            })
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore).accessibilityLabel("Jump to").accessibilityValue(marks.isEmpty ? "" : marks[here].title)
        .accessibilityAdjustableAction { choose(here + ($0 == .increment ? 1 : -1)) }
        .accessibilityHidden(marks.isEmpty)
    }
}

// ---------- Songs ----------

/// Songs under one another: a list of the system's own, so that they can be swiped into the queue and held as everywhere.
private struct WideSongs: View {
    let node: Node, setting: ViewSetting, content: ListContent, inks: Palette
    var place: Place? = nil
    var edge: Look? = nil                            // the strip under the clock belongs to this list: the discs are named on it, and not beside the songs
    private let app = AppModel.shared
    private let player = Player.shared
    @State private var reach = ListReach()

    var body: some View {
        // Pictures of songs would only repeat the album's: a page of songs is lines, with covers where they differ.
        let c = inks, mode: ViewMode = node.kind == .album ? .compact : .list, high: CGFloat = mode == .compact ? 60 : 72
        let discs = DiscStyle.shared.marks(content.discs), band = DiscStyle.shared.band, items = content.items
        let _ = reach.spot = { [node] n, _, width in
            guard items.indices.contains(n - 1), let item = Optional(items[n - 1]) else { return nil }
            let above = discs && band && content.disc(of: n - 1)?.first == n - 1 ? DiscBand.high : 0
            return ListReach.Spot(from: discs && !band && edge == nil ? Spine.wide : 0, to: width, above: above, inks: c, song: item.track, cover: item.cover, queue: item.track.map { t in { Player.shared.enqueue([t], $0) } }, hold: { Panels.shared.show(.item(item, in: node)) })
        }
        let _ = reach.key = { n in items.indices.contains(n - 1) ? items[n - 1].key : nil }
        ScrollViewReader { proxy in
            List {
                Color.clear.frame(height: 1).background { ListReach.Finder(reach: reach) }.id(-1).modifier(Bare())
                ForEach(items.indices, id: \.self) { i in
                    VStack(spacing: 0) {
                        let disc = discs ? content.disc(of: i) : nil
                        if let disc, band, disc.first == i { DiscBand(disc: disc, name: node.title, inks: c) }
                        HStack(spacing: 0) {
                            if let disc, !band, edge == nil { DiscSpine(disc: disc, at: i - disc.first, alone: content.discs.count == 1, name: node.title, inks: c, row: high) }
                            RowView(row: ListRow(id: i, items: [items[i]]), mode: mode, numbered: content.numbered, activate: activate, inks: c, edge: 0).environment(\.counted, setting.sort == 8)
                        }
                    }
                    .overlay(alignment: .topTrailing) {          // the strip's words are drawn: here they are said
                        if discs, !band, edge != nil, content.discs.count > 1, let d = content.disc(of: i), d.first == i {
                            Color.clear.frame(width: 60, height: 30).allowsHitTesting(false).accessibilityElement().accessibilityLabel("Disc \(d.number)").accessibilityAddTraits(.isHeader)
                        }
                    }
                    .id(i).modifier(Bare())
                }
            }
            .listStyle(.plain).listSectionSpacing(0).environment(\.defaultMinListRowHeight, 1)
            .scrollIndicators(.hidden).scrollContentBackground(.hidden)
            .onChange(of: discs && !band ? StickyWords.Plan(runs: content.discs, name: node.title, inks: c, row: high, stick: edge == nil ? 0 : WideRoom.clock) : nil, initial: true) { _, plan in reach.words.set(plan) }
            .background { if discs, !band, edge == nil { BeatKeeper() } }
            // Folders stand above the songs, and higher.
            .onScrollGeometryChange(for: Int.self) { [folders = items.firstIndex { $0.track != nil } ?? items.count] g in
                let y = g.contentOffset.y + g.contentInsets.top, above = CGFloat(folders) * 116
                return max(0, y < above ? Int(y / 116) : folders + Int((y - above) / high))
            } action: { _, now in place?.row = now }
            .onScrollPhaseChange { _, now in if now == .interacting { place?.chosen = nil } }
            .modifier(Watching(reach: reach, first: node.kind == .album || node.kind == .playlist ? items.first?.track : nil, what: items.count))
            .onChange(of: app.leap) { _, l in if let l, place != nil { proxy.scrollTo(l.item, anchor: .top) } }
            .onChange(of: app.scrollRequest, initial: true) { _, request in
                guard let request, request.serial != app.answered, request.keys == node.keyPath, let i = items.firstIndex(where: { $0.key == request.item }) ?? items.firstIndex(where: { $0.track == nil && $0.allTracks.contains { $0.id == request.item } }) else { return }
                app.answered = request.serial
                proxy.scrollTo(i, anchor: .center)
            }
        }
        .padding(.top, edge == nil ? 0 : WideRoom.top).padding(.trailing, edge == nil ? 0 : WideRoom.side)
        .overlay(alignment: .trailing) {
            if let edge { ClockStrip(look: edge) { StickyWords.Rail(words: reach.words) } }
        }
    }
    private struct Bare: ViewModifier { func body(content: Content) -> some View { content.listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear) } }

    private func activate(_ item: Node) {
        guard let t = item.track else { app.path.append(NodePath(keys: item.keyPath)); return }
        let list = content.items.compactMap(\.track)
        if !(player.current == t && player.context === node) { player.play(list, startAt: list.firstIndex(of: t), context: node) } else if !player.isPlaying { player.toggle() }
        app.openPlayer()
    }
}

/// The other edge of the sleeve, where the clock has a column. An iPad has none.
private struct ClockStrip<Words: View>: View {
    let look: Look
    @ViewBuilder let words: () -> Words
    var body: some View {
        PatternStrip(look: look).overlay { words() }.overlay(alignment: .top) { look.ground.color.frame(height: WideRoom.clock) }.frame(width: WideRoom.side).background { BeatKeeper() }
    }
}

// ---------- An album, or a playlist, lying open ----------

struct WideAlbum: View {
    let node: Node, setting: ViewSetting, content: ListContent
    private let app = AppModel.shared
    private let player = Player.shared

    var body: some View {
        Inked(track: node.cover, name: node.title) { c in
            let look = Look(c, name: node.title)
            GeometryReader { geo in
                let half = (geo.size.width / 2).rounded(), high = geo.size.height - WideRoom.foot
                HStack(spacing: 0) {
                    poster(c, look, half, high - WideRoom.bar).frame(width: half).padding(.top, WideRoom.bar)
                    if node.children.isEmpty {
                        Blank(title: node.key == Playlists.favourites ? "No favourites" : "Empty", inks: c) {
                            if node.kind == .playlist { Slab(title: "Browse songs", symbol: "music.note", ground: c.poster[3], type: c.over(c.poster[3])) { app.path.append(NodePath(keys: ["songs"])) } }
                        }
                        .frame(maxHeight: .infinity, alignment: .top).padding(.top, WideRoom.top)
                        if WideRoom.side > 0 { ClockStrip(look: look) { } }
                    }
                    else if WideRoom.side > 0 { WideSongs(node: node, setting: setting, content: content, inks: c, edge: look) }
                    else { WideSongs(node: node, setting: setting, content: content, inks: c).padding(.top, WideRoom.top) }
                }
                .frame(height: high)
            }
            .overlay(alignment: .top) { c.ink.frame(height: WideRoom.bar) }
            .ignoresSafeArea()
            .background(c.ink)
            .onAppear { clock(c, look) }
            .onChange(of: look.ground) { clock(c, look) }
        }
        .navigationBarBackButtonHidden().toolbar(.hidden, for: .navigationBar)
        .background { SwipeBack() }
    }

    private func clock(_ c: Palette, _ look: Look) { if app.path.last?.keys == node.keyPath { app.paleTop = app.clear.trailing > 0 && c.over(look.ground) == c.poster[4]; app.pastHead = false } }

    private func poster(_ c: Palette, _ look: Look, _ wide: CGFloat, _ high: CGFloat) -> some View {
        let list = node.kind == .playlist, t = list ? nil : node.firstTrack, type = look.type.color, art = min(wide - 132, high * 0.5).rounded(), above = WideRoom.top - WideRoom.bar + 34
        let year = max(node.year, t?.year ?? 0), slab: CGFloat = 66
        return VStack(spacing: 0) {
            ZStack(alignment: .top) {
                PatternView(look: look).frame(height: above + art * 0.8)
                NodeCover(node: node, side: art).flies(Flight.page(node.keyPath)).padding(.top, above)
            }
            VStack(spacing: 10) {
                if t != nil { Text(node.by.uppercased()).font(Font(PosterType.byline(node.by, 21))).lineLimit(1).minimumScaleFactor(0.6) }
                PosterText(text: node.title, most: 3).fill(type).frame(maxHeight: .infinity)
                    .accessibilityElement().accessibilityLabel("\(node.title), \(plural(node.allTracks.count, "song"))").accessibilityAddTraits(.isHeader)
                HStack {
                    if year > 0 { Text(String(year)) }
                    Spacer(minLength: 12)
                    Tally(count: node.allTracks.count, inks: c, on: look.block, seed: look.seed, side: 54)
                }
                .font(.system(size: 20, weight: .black).width(.expanded)).lineLimit(1)
            }
            .foregroundStyle(type).padding(EdgeInsets(top: 14, leading: 22, bottom: 12, trailing: 22))
            if !node.children.isEmpty {
                HStack(spacing: 0) {
                    Slab(title: "Play", symbol: "play.fill", ground: c.poster[3], type: c.poster[4], high: slab) { player.playNode(node, shuffle: false) }
                    Slab(title: "Shuffle", symbol: "shuffle", ground: c.poster[4], type: c.poster[3], high: slab) { player.playNode(node, shuffle: true) }
                }
            }
        }
        .background(look.block.color)
        .overlay(alignment: .topLeading) { sign("chevron.left", "Back", c, look) { app.back() } }
        .overlay(alignment: .topTrailing) { sign("ellipsis", "Order and more", c, look) { Panels.shared.show(.page(node)) } }
    }
    private func sign(_ s: String, _ name: String, _ c: Palette, _ look: Look, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Key(symbol: s, inks: c, side: 40, ground: look.ground).frame(width: 46, height: 46).background(look.ground.color).contentShape(.rect) }
            .buttonStyle(Pressed(shrink: true)).accessibilityLabel(name).padding(.top, WideRoom.top - WideRoom.bar)
    }
}

// ---------- What plays, along the foot ----------

/// One flat strip across both pages, down to the edge and under the clock's column.
struct WideBar: View {
    static let high: CGFloat = 66, names: CGFloat = 374
    private let player = Player.shared
    private let app = AppModel.shared
    @State private var slide: CGFloat = 0
    @State private var shown: Track?                 // the song that is on its way out
    @GestureState private var held = false

    var body: some View {
        let t = shown ?? player.current, c = app.chrome, on = c.over(c.base1).color, foot = max(0, app.clear.bottom - 14)
        HStack(alignment: .top, spacing: 0) {
            // The cover and the names go with the finger: to the left comes the next song, to the right the one before.
            HStack(spacing: 14) {
                CoverTile(track: t, name: t?.albumName ?? "", side: Self.high).flies(Flight.bar)
                VStack(alignment: .leading, spacing: 0) {
                    SongName(title: t?.title ?? "", size: 28)
                    Text(t?.artistName ?? "").font(.note(13.5)).opacity(0.85).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .offset(x: slide)
            .frame(width: Self.names, height: Self.high).padding(.bottom, foot).clipped().contentShape(.rect)
            .onTapGesture { app.openPlayer() }
            .gesture(DragGesture(minimumDistance: 12).updating($held) { _, on, _ in on = true }.onChanged(pulled).onEnded(let_go))
            .onChange(of: held) { _, on in if !on, shown == nil, slide != 0 { home() } }          // the system took the finger away
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(t?.title ?? ""), \(t?.artistName ?? "")").accessibilityHint("Opens the player").accessibilityAddTraits(.isButton)
            .accessibilityAction { app.openPlayer() }
            .accessibilityAction(named: "Next song") { player.step(1) }
            .accessibilityAction(named: "Previous song") { player.step(-1) }
            GeometryReader { geo in
                WaveStrip(played: on, ahead: on.opacity(0.38), needle: on, pitch: WaveStrip.pitch(4, across: geo.size.width), tall: 26, top: 13, mirror: 14, live: !app.playerOpen, bar: true)
            }
            .frame(height: Self.high + foot)
            Button { player.toggle(); Haptics.shared.play(.tick) } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 26, weight: .black)).position(x: WideRoom.line, y: Self.high / 2).frame(width: WideRoom.column, height: Self.high).contentShape(.rect)
            }
            .buttonStyle(Pressed(shrink: true)).accessibilityLabel(player.isPlaying ? "Pause" : "Play")
        }
        .foregroundStyle(on).background(c.base1.color)
        .accessibilityElement(children: .contain)
    }

    private func pulled(_ g: DragGesture.Value) {
        let dx = g.translation.width
        guard shown == nil, abs(dx) > abs(g.translation.height) else { return }
        slide = player.peekTrack(dx < 0 ? 1 : -1) != nil ? dx : dx * 0.3
    }
    private func let_go(_ g: DragGesture.Value) {
        let dx = g.translation.width, dy = g.translation.height, v = g.velocity.width, side = dx < 0 ? 1 : -1
        guard shown == nil else { return }
        if abs(dy) > abs(dx) { if dy < -20 { app.openPlayer() }; home(); return }
        guard abs(dx) > 70 || (abs(v) > 400 && (v < 0) == (dx < 0)), player.peekTrack(side) != nil else { home(); return }
        // The old one leaves the way the finger went, the new one comes in from the other side.
        shown = player.current
        withAnimation(.easeIn(duration: 0.09)) { slide = CGFloat(-side) * Self.names } completion: {
            shown = nil
            player.step(side); Haptics.shared.play(.land)
            slide = CGFloat(side) * 190
            withAnimation(.spring(response: 0.22, dampingFraction: 1)) { slide = 0 }
        }
    }
    private func home() { if slide != 0 { withAnimation(.interpolatingSpring(stiffness: 520, damping: 46)) { slide = 0 } } }
}
extension Palette { var base1: RGB { poster[0] } }
