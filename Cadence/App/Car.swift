// Car — Cadence on the screen of a car. CarPlay draws the lists and the player itself, the same for every music app: what is given to it here
// is what is in them. Albums, artists, playlists and songs stand in the order their pages on the iPhone have.
//
// Apple has to allow an app this (the entitlement com.apple.developer.carplay-audio). Without it all of this lies idle.

import CarPlay
import Observation
import UIKit

final class CarScene: UIResponder, CPTemplateApplicationSceneDelegate, @MainActor CPNowPlayingTemplateObserver {
    private var car: CPInterfaceController?, watches = 0
    private var pages: [(page: CPListTemplate, keys: [String])] = []            // the tabs, and what has been opened from them
    private var pictures: [ObjectIdentifier: Task<Void, Never>] = [:]
    private static let tabs = [("albums", "Albums", "square.stack.fill"), ("artists", "Artists", "music.microphone"), ("playlists", "Playlists", "music.note.list"), ("songs", "Songs", "music.note")]

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect controller: CPInterfaceController) {
        car = controller
        Task {
            await Library.shared.waitUntilLoaded()
            _ = await Player.shared.ready()
            guard car === controller else { return }
            pages = Self.tabs.prefix(CPTabBarTemplate.maximumTabCount).map { key, title, symbol in
                let page = CPListTemplate(title: title, sections: [])
                page.tabTitle = title; page.tabImage = UIImage(systemName: symbol)
                page.emptyViewTitleVariants = ["Nothing here yet"]
                return (page, [key])
            }
            fill()
            _ = try? await controller.setRootTemplate(CPTabBarTemplate(templates: pages.map(\.page)), animated: false)
            let now = CPNowPlayingTemplate.shared
            now.add(self)
            now.isUpNextButtonEnabled = true; now.upNextTitle = "Queue"
            now.isAlbumArtistButtonEnabled = true
            now.updateNowPlayingButtons([CPNowPlayingShuffleButton { _ in Player.shared.setShuffle(!Player.shared.shuffle) }, CPNowPlayingRepeatButton { _ in Player.shared.cycleRepeat() }])
            watch()
        }
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController controller: CPInterfaceController) {
        CPNowPlayingTemplate.shared.remove(self)
        for t in pictures.values { t.cancel() }
        pictures = [:]; pages = []; car = nil
    }

    // ---------- Keeping the lists right ----------

    /// Another song, another library, another order on the iPhone: the lists are made again.
    private func watch() {
        guard car != nil else { return }
        watches += 1; let mine = watches                                   // only the last look counts: every page that is opened takes another
        withObservationTracking {
            _ = (Library.shared.generation, Library.shared.lists, Player.shared.current?.id)
            for p in pages { if let n = Library.shared.node(keyPath: p.keys) { _ = ViewSettings.shared.get(n.viewKey) } }
        } onChange: { [weak self] in Task { @MainActor in guard let self, self.watches == mine else { return }; self.fill(); self.watch() } }
    }

    private func fill() {
        if let car { pages.removeAll { p in !Self.tabs.contains { [$0.0] == p.keys } && !car.templates.contains { $0 === p.page } } }          // gone back from
        for p in pages { fill(p.page, p.keys) }
    }

    private func fill(_ page: CPListTemplate, _ keys: [String]) {
        let id = ObjectIdentifier(page)
        pictures[id]?.cancel()
        guard let node = Library.shared.node(keyPath: keys) else { page.updateSections([]); return }
        let content = ContentCache.shared.content(node, ViewSettings.shared.get(node.viewKey)), all = content.items
        var wanted: [(CPListItem, Node)] = [], sections: [CPListSection] = []
        if node.kind != .category || node.key == "songs", !all.isEmpty {
            let mix = CPListItem(text: "Shuffle", detailText: nil, image: UIImage(systemName: "shuffle"))
            mix.handler = { [weak self] _, done in Player.shared.playNode(node, shuffle: true); self?.playing(); done() }
            sections.append(CPListSection(items: [mix]))
        }
        // A car takes only so many rows. What is beyond them is still in the queue once something is played.
        let room = max(0, Int(CPListTemplate.maximumItemCount) - 1), shown = Array(all.prefix(room))
        // The strip of letters down the side goes by the same marks as the one on the iPhone.
        let marks = content.marks.filter { $0.first < shown.count }, cuts = marks.count > 1 && marks.count < Int(CPListTemplate.maximumSectionCount) ? marks : []
        let starts = cuts.isEmpty ? [0] : cuts.map(\.first)
        for (k, from) in starts.enumerated() where !shown.isEmpty {
            let to = k + 1 < starts.count ? starts[k + 1] : shown.count
            guard from < to else { continue }
            let rows = shown[from..<to].map { n in let r = row(n, in: node); if node.kind != .album { wanted.append((r, n)) }; return r }
            sections.append(CPListSection(items: rows, header: nil, sectionIndexTitle: cuts.isEmpty ? nil : cuts[k].label))
        }
        page.updateSections(sections)
        pictures[id] = Task { await Self.picture(wanted) }
    }

    private func row(_ n: Node, in list: Node) -> CPListItem {
        if let t = n.track {
            let r = CPListItem(text: t.title, detailText: list.kind == .album ? formatTime(t.duration) : t.artistName)
            r.isPlaying = Player.shared.current == t
            r.playingIndicatorLocation = .trailing
            r.handler = { [weak self] _, done in
                let p = Player.shared, songs = list.shownItems.compactMap(\.track)
                if !(p.current == t && p.context === list) { p.play(songs, startAt: songs.firstIndex(of: t), context: list) } else { p.resume() }
                self?.playing(); done()
            }
            return r
        }
        let r = CPListItem(text: n.title, detailText: n.subtitle.isEmpty ? nil : n.subtitle)
        r.accessoryType = .disclosureIndicator
        r.isPlaying = n.kind == .album && Player.shared.current.map { t in n.allTracks.contains(t) } == true
        r.handler = { [weak self] _, done in self?.open(n); done() }
        return r
    }

    /// The covers, one after the other, each picture once however many rows show it.
    private static func picture(_ rows: [(CPListItem, Node)]) async {
        let px = max(CPListItem.maximumImageSize.width, 44) * 3
        for (row, n) in rows {
            if Task.isCancelled { return }
            var img = await ArtStore.shared.image(n.cover, px: ArtStore.bucket(px))
            if img == nil { let name = Sleeve.name(n.cover, n.title); img = await ArtStore.shared.sleeve(name, id: name, px: 160) }
            if let img, !Task.isCancelled { row.setImage(img) }
        }
    }

    // ---------- Going somewhere ----------

    private func open(_ n: Node) {
        let page = CPListTemplate(title: n.title, sections: [])
        pages.append((page, n.keyPath))
        fill(page, n.keyPath)
        push(page)
        watch()
    }

    private func playing() {
        guard let car, car.topTemplate !== CPNowPlayingTemplate.shared else { return }
        push(CPNowPlayingTemplate.shared)
    }

    private func push(_ t: CPTemplate) {
        guard let car else { return }
        Task { _ = try? await car.pushTemplate(t, animated: true) }
    }

    func nowPlayingTemplateAlbumArtistButtonTapped(_ template: CPNowPlayingTemplate) {
        if let t = Player.shared.current, let n = Library.shared.keyPath(for: t, in: "albums").flatMap(Library.shared.node(keyPath:)) { open(n) }
    }

    func nowPlayingTemplateUpNextButtonTapped(_ template: CPNowPlayingTemplate) {
        let p = Player.shared, rows = p.coming.prefix(min(60, Int(CPListTemplate.maximumItemCount))).compactMap { i in
            p.queued(i).map { t in
                let r = CPListItem(text: t.title, detailText: t.artistName)
                r.handler = { [weak self] _, done in
                    if Player.shared.queued(i) == t { Player.shared.playQueued(i) }          // the queue may have moved on meanwhile
                    done()
                    if let car = self?.car { Task { _ = try? await car.popTemplate(animated: true) } }
                }
                return r
            }
        }
        let page = CPListTemplate(title: "Queue", sections: [CPListSection(items: rows)])
        page.emptyViewTitleVariants = ["Nothing in the queue"]
        push(page)
    }
}

#if TRIALS
extension CarScene {
    /// `-car`: what a car would be given, written to the log, and one row of it tapped. No car is needed for that.
    static func trial() async {
        await Library.shared.waitUntilLoaded()
        let scene = CarScene()
        func say(_ keys: [String]) async -> CPListTemplate {
            let page = CPListTemplate(title: keys.last, sections: []), start = CACurrentMediaTime()
            scene.fill(page, keys)
            let ms = Int((CACurrentMediaTime() - start) * 1000)
            await scene.pictures[ObjectIdentifier(page)]?.value
            let rows = page.sections.flatMap(\.items).compactMap { $0 as? CPListItem }
            log.info("car \(keys.last ?? "", privacy: .public): \(page.sections.count) sections, \(rows.count) rows, \(rows.filter { $0.image != nil }.count) pictures, \(ms) ms; index \(page.sections.compactMap(\.sectionIndexTitle).joined(separator: " "), privacy: .public); \(rows.prefix(3).map { ($0.text ?? "") + " / " + ($0.detailText ?? "") }.joined(separator: " | "), privacy: .public); playing \(rows.filter(\.isPlaying).compactMap(\.text).joined(separator: ","), privacy: .public)")
            return page
        }
        for t in tabs { _ = await say([t.0]) }
        let album = await say(["albums", "disco uncle\u{1f}press play"])
        guard let third = album.sections.last?.items.dropFirst(2).first as? CPListItem else { return }
        third.handler?(third) {}
        try? await Task.sleep(for: .seconds(1))
        log.info("car tapped: \(Player.shared.current?.title ?? "-", privacy: .public), \(Player.shared.isPlaying), next \(Player.shared.peekTrack(1)?.title ?? "-", privacy: .public)")
        _ = await say(["albums", "disco uncle\u{1f}press play"])
        log.info("car most rows \(CPListTemplate.maximumItemCount), sections \(CPListTemplate.maximumSectionCount), tabs \(CPTabBarTemplate.maximumTabCount)")
    }
}
#endif
