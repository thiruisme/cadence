// A playlist, to be put in order: every song by the grip at its right, or out of it by the cross at its left.
// What is changed is kept at once; a swipe to the side goes back, as everywhere.

import SwiftUI
import UIKit

struct ArrangePage: View {
    static let key = "\u{1f}arrange"
    let id: String
    private let app = AppModel.shared
    private let library = Library.shared
    private let player = Player.shared
    @Environment(\.dismiss) private var dismiss

    /// To the page of this playlist, in the order the listener gave it: another one is laid off first.
    static func open(_ n: Node) {
        if ViewSettings.shared.get(n.viewKey).sort != 0 || ViewSettings.shared.get(n.viewKey).reverse {
            var s = ViewSettings.shared.get(n.viewKey); s.sort = 0; s.reverse = false
            ViewSettings.shared.set(n.viewKey, s)
        }
        AppModel.shared.path.append(NodePath(keys: [key, n.key]))
    }

    var body: some View {
        let _ = library.lists, _ = library.generation
        if let node = library.node(keyPath: ["playlists", id]) {
            Inked(track: node.cover, name: node.title) { p in
                let head = Look(p, name: node.title).block
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        if app.wide { WideSpine(title: node.title, ground: head, inks: p, count: node.children.count).padding(.bottom, WideRoom.foot) }
                        VStack(spacing: 0) {
                            if !app.wide {
                                HStack(spacing: 0) {
                                    Button { dismiss() } label: { Key(symbol: "chevron.left", inks: p, side: 38, ground: head).frame(width: 56, height: 104).contentShape(.rect) }
                                        .buttonStyle(Pressed(shrink: true)).accessibilityLabel("Back")
                                    PosterText(text: node.title, most: 2, lean: 0.45).fill(p.over(head).color).padding(EdgeInsets(top: 8, leading: 0, bottom: 16, trailing: 16))
                                        .accessibilityElement().accessibilityLabel(node.title).accessibilityAddTraits(.isHeader)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading).frame(height: 104).padding(.top, geo.safeAreaInsets.top).background(head.color)
                            }
                            if node.children.isEmpty { Blank(title: "Empty", inks: p); Spacer(minLength: 0) }
                            else {
                                Rows(id: id, songs: node.directTracks, inks: p, foot: app.wide ? 0 : player.hasCurrent ? MiniPlayer.clear : geo.safeAreaInsets.bottom)
                                    .padding(.top, app.wide ? WideRoom.top : 0).padding(.bottom, app.wide ? WideRoom.foot : 0)
                            }
                        }
                        if app.wide, WideRoom.side > 0 { PatternStrip(look: Look(p, name: node.title)).frame(width: WideRoom.side).padding(.bottom, WideRoom.foot).accessibilityHidden(true) }
                    }
                    .frame(width: app.wide ? geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing : nil)
                    .ignoresSafeArea(.container, edges: app.wide ? .all : [.top, .bottom])
                }
                .background(p.ink)
                .onAppear { clock(p, head) }.onChange(of: head) { clock(p, head) }
            }
            .toolbar(.hidden, for: .navigationBar).navigationBarBackButtonHidden()
            .background { SwipeBack() }
        } else { Color.clear.onAppear { if app.path.last?.keys.first == Self.key { app.path.removeLast() } } }          // deleted meanwhile
    }
    private func clock(_ p: Palette, _ head: RGB) {
        if app.path.last?.keys.first == Self.key { app.paleTop = (!app.wide || app.clear.trailing > 0) && p.over(head) == p.poster[4]; app.pastHead = false }
    }

    /// One song. While it is held it is printed the other way round.
    private struct Row: View {
        let track: Track, inks: Palette, held: Bool
        let out: () -> Void
        var body: some View {
            let type = held ? inks.ink : inks.pale
            HStack(spacing: 0) {
                Button(action: out) { Image(systemName: "xmark").font(.system(size: 15, weight: .black)).foregroundStyle(type.opacity(0.6)).frame(width: 50, height: Rows.high).contentShape(.rect) }
                    .buttonStyle(.plain).accessibilityLabel("Take out")
                CoverTile(track: track, name: track.albumName, side: 52)
                VStack(alignment: .leading, spacing: 0) {
                    SongName(title: track.title, size: 25)
                    Text(track.artistName).font(.note(13)).opacity(0.75).lineLimit(1)
                }
                .padding(.leading, 13)
                Spacer(minLength: 8)
                VStack(spacing: 5) { ForEach(0..<3, id: \.self) { _ in Rectangle().frame(width: 24, height: 4) } }.frame(width: Rows.grip, height: Rows.high)
            }
            .foregroundStyle(type).frame(height: Rows.high).background(held ? inks.pale : inks.ink)
        }
    }

    /// UIKit's own list: it moves its rows out of the way, and scrolls at its edges, while one of them is held.
    struct Rows: UIViewRepresentable {
        static let high: CGFloat = 64, grip: CGFloat = 68
        let id: String, songs: [Track], inks: Palette, foot: CGFloat

        func makeCoordinator() -> Hand { Hand() }
        func makeUIView(context: Context) -> UICollectionView {
            let flow = UICollectionViewFlowLayout()
            flow.minimumLineSpacing = 0; flow.minimumInteritemSpacing = 0
            let v = UICollectionView(frame: .zero, collectionViewLayout: flow)
            v.backgroundColor = .clear; v.showsVerticalScrollIndicator = false; v.alwaysBounceVertical = true; v.contentInsetAdjustmentBehavior = .never
            context.coordinator.lay(on: v)
            return v
        }
        func updateUIView(_ v: UICollectionView, context: Context) {
            v.contentInset.bottom = foot
            context.coordinator.show(id, songs, inks)
        }

        @MainActor
        final class Hand: NSObject, UICollectionViewDelegateFlowLayout, UIGestureRecognizerDelegate {
            private var source: UICollectionViewDiffableDataSource<Int, String>!
            private weak var list: UICollectionView?
            private var songs: [String: Track] = [:], id = "", inks = Palette(), held: String?, off: CGFloat = 0, last: IndexPath?

            func lay(on v: UICollectionView) {
                list = v
                let cell = UICollectionView.CellRegistration<UICollectionViewCell, String> { [weak self] cell, _, key in self?.fill(cell, key) }
                source = UICollectionViewDiffableDataSource(collectionView: v) { v, at, key in v.dequeueConfiguredReusableCell(using: cell, for: at, item: key) }
                source.reorderingHandlers.canReorderItem = { _ in true }
                source.reorderingHandlers.didReorder = { [weak self] t in
                    guard let self else { return }
                    let order = t.finalSnapshot.itemIdentifiers
                    MainActor.assumeIsolated { Playlists.shared.arrange(order, in: self.id) }
                }
                v.delegate = self
                let g = UILongPressGestureRecognizer(target: self, action: #selector(moved))
                g.minimumPressDuration = 0; g.delegate = self
                v.addGestureRecognizer(g)
                v.panGestureRecognizer.require(toFail: g)
            }
            private func fill(_ cell: UICollectionViewCell, _ key: String) {
                guard let t = songs[key] else { return }
                cell.contentConfiguration = UIHostingConfiguration { [inks, held] in
                    Row(track: t, inks: inks, held: held == key) { [weak self] in self?.out(key) }
                }.margins(.all, 0)
                cell.backgroundConfiguration = .clear()
                cell.accessibilityCustomActions = [("Move up", -1), ("Move down", 1)].map { name, d in UIAccessibilityCustomAction(name: name) { [weak self] _ in self?.step(key, d) ?? false } }
            }
            func show(_ id: String, _ tracks: [Track], _ inks: Palette) {
                let new = tracks.map(\.id), other = self.inks != inks
                self.id = id; self.inks = inks
                songs = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                guard held == nil else { return }
                var s = source.snapshot()
                let first = s.numberOfSections == 0
                if s.itemIdentifiers != new { s = .init(); s.appendSections([0]); s.appendItems(new) }
                if other, !first { s.reconfigureItems(new) }
                source.apply(s, animatingDifferences: !first && !Motion.shared.still)
            }
            private func out(_ key: String) { Haptics.shared.play(.tick); Playlists.shared.remove(key, from: id) }
            private func step(_ key: String, _ d: Int) -> Bool {
                var all = source.snapshot().itemIdentifiers
                guard let i = all.firstIndex(of: key), all.indices.contains(i + d) else { return false }
                all.swapAt(i, i + d); Playlists.shared.arrange(all, in: id)
                return true
            }
            private func again(_ key: String?) {
                guard let key, let at = source.indexPath(for: key), let cell = list?.cellForItem(at: at) else { return }
                fill(cell, key)
            }

            @objc private func moved(_ g: UILongPressGestureRecognizer) {
                guard let v = list else { return }
                let p = g.location(in: v)
                switch g.state {
                case .began:
                    guard let at = v.indexPathForItem(at: p), let key = source.itemIdentifier(for: at), let cell = v.cellForItem(at: at), v.beginInteractiveMovementForItem(at: at) else { return }
                    held = key; off = p.y - cell.center.y; last = at
                    again(key); Haptics.shared.play(.give); Smooth.shared.hold(true, by: self)
                case .changed:
                    guard held != nil else { return }
                    v.updateInteractiveMovementTargetPosition(CGPoint(x: v.bounds.midX, y: p.y - off))
                    if let at = v.indexPathForItem(at: CGPoint(x: v.bounds.midX, y: p.y)), at != last { last = at; Haptics.shared.play(.detent) }
                case .ended, .cancelled, .failed:
                    guard let key = held else { return }
                    held = nil
                    if g.state == .ended { v.endInteractiveMovement(); Haptics.shared.play(.land) } else { v.cancelInteractiveMovement() }
                    again(key); Smooth.shared.hold(false, by: self)
                default: break
                }
            }
            func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
                guard let v = list else { return false }
                return touch.location(in: v).x > v.bounds.width - Rows.grip
            }
            func collectionView(_ v: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt at: IndexPath) -> CGSize { CGSize(width: v.bounds.width, height: Rows.high) }
        }
    }
}
