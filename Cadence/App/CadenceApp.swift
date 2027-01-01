// Cadence for iPhone.
//
// A library you drill into, a mini player, and a full player: a poster that the song itself draws
// (see Stage/).

import MediaPlayer
import Observation
import SwiftUI

@main
struct CadenceApp: App {
    @UIApplicationDelegateAdaptor(Woken.self) private var woken
    @Environment(\.scenePhase) private var phase
    @State private var away = false

    init() {
        #if DEBUG || TRIALS
        log.info("start: \(Load.age) ms")
        #endif
        Library.shared.start()
        Scrobbler.shared.start()
        History.shared.load()
        Intents.connect()
        Task { _ = Player.shared }                          // also when the phone starts the app without a screen, for a button on the headphones: the player answers those
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .task { await AppModel.shared.askForMusicLibraryOnce() }
        }
        .onChange(of: phase) { _, now in
            Player.shared.unseen = now == .background
            Smooth.shared.rest(now == .background)
            if now == .background { AppModel.shared.save(); away = true; ArtStore.shared.rest(true) }
            if now == .active { History.shared.load(); ListenBrainz.shared.wake() }
            if now == .active, away { away = false; ArtStore.shared.rest(false); Library.shared.rescan(); Streams.shared.refresh(); Smart.shared.think() }          // music may have been dropped in through Files or Finder meanwhile
        }
    }
}

/// iOS starts the app for this when songs it was fetching have come.
final class Woken: NSObject, UIApplicationDelegate {
    func application(_ a: UIApplication, handleEventsForBackgroundURLSession id: String, completionHandler done: @escaping () -> Void) {
        nonisolated(unsafe) let done = done
        Keeper.shared.onEnd { DispatchQueue.main.async { done() } }
    }
}

struct NodePath: Hashable, Sendable { let keys: [String] }

struct ScrollRequest: Equatable {
    var keys: [String]
    var item: String
    var serial: Int
}

/// What is on screen: the stack of library pages, whether the player is open, the colours in use.
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    var path: [NodePath] = []
    var playerOpen = false
    var paleTop = false                                      // the page in front is pale at the top: the clock has to be dark
    var pastHead = false                                     // and it is scrolled: pictures are where the clock would be
    var palette = AppModel.savedPalette                     // the player's colours: follow the cover at once
    var chrome = AppModel.savedPalette                      // everything else's colours: follow when the stage is still
    private static let savedPalette = UserDefaults.standard.data(forKey: "palette-3").flatMap { try? JSONDecoder().decode(Palette.self, from: $0) } ?? Palette()
    var scrollRequest: ScrollRequest?
    var clear = EdgeInsets()                                // what the screen keeps for itself at its edges
    var across: CGFloat = 0                                 // how wide it is
    var leap: Leap?                                         // a page of songs is to go to this one
    var wide = false                                        // two pages side by side: an open iPhone Duo, an iPad on its side
    var turning = false                                     // a page of the player is on its way: what is laid over it steps out
    var marked = Marking.on {                               // which of the two versions of the controls (Design/Controls)
        didSet { Marking.on = marked; UserDefaults.standard.set(marked, forKey: "marked") }
    }
    private(set) var restored = false
    @ObservationIgnored private var greeted = false          // the first song's colours have been put on
    @ObservationIgnored private var paletteTask: Task<Void, Never>?
    var listedID: String?                                   // the song the lists mark as playing
    @ObservationIgnored private var listTask: Task<Void, Never>?
    @ObservationIgnored var stageInTransit = false           // set by the stage every frame: a cover is on its way somewhere
    @ObservationIgnored private var requests = 0
    @ObservationIgnored var answered = 0                     // the last of them that a page has gone by: one that is opened later has no part in it

    /// The page in front has the strip of letters down its side.
    var hasStrip: Bool {
        guard let keys = path.last?.keys, let n = Library.shared.node(keyPath: keys) else { return false }
        return !ContentCache.shared.content(n, ViewSettings.shared.get(n.viewKey)).marks.isEmpty
    }

    /// Make the stack show `node`: a page for every ancestor.
    func show(_ node: Node, centerOn item: String? = nil) {
        let keys = node.keyPath
        path = keys.indices.map { NodePath(keys: Array(keys[...$0])) }
        if let item { requests += 1; scrollRequest = ScrollRequest(keys: keys, item: item, serial: requests) }
    }

    func search() {
        if path.last?.keys == [SearchPage.key] { return }
        Search.shared.query = ""
        path.append(NodePath(keys: [SearchPage.key]))
    }

    func settings() {
        if path.last?.keys.first != SettingsPage.key { path.append(NodePath(keys: [SettingsPage.key])) }
    }

    func openPlayer() {
        guard Player.shared.current != nil else { return }
        Haptics.shared.prepare()
        let flight = Flight.shared
        if flight.can, !playerOpen {
            // From wherever the song's cover is to be seen: its album's page, the home page, the bar at the foot.
            let page = Flight.page(path.last?.keys ?? []), t = Player.shared.current, here = path.last.flatMap { Library.shared.node(keyPath: $0.keys) }
            let a = here?.kind == .album && here?.allTracks.contains { $0.id == t?.id } == true && flight.there(page) ? page : path.isEmpty ? Flight.home : Flight.bar
            flight.go(from: a, to: Flight.player, track: t, opens: true) { [self] in playerOpen = true }
            return
        }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) { playerOpen = true }
    }

    func closePlayer() {
        listTask?.cancel()
        follow()
        withAnimation(.interpolatingSpring(mass: 1, stiffness: 520, damping: 42)) { playerOpen = false; Lift.shared.drop() } completion: { Lift.shared.dropped() }
    }

    /// One step back from the player: the queue is covered again, and from there it is back to the list that is playing, centred on this song.
    func leavePlayer() {
        if Lift.shared.open { Lift.shared.close(); return }
        if Lyrics.shared.open { Lyrics.shared.open = false; return }
        let flight = Flight.shared, ctx = Player.shared.context, t = Player.shared.current
        if flight.can, playerOpen {
            let b = (ctx?.keyPath ?? path.last?.keys).map(Flight.page) ?? Flight.home
            flight.go(from: Flight.player, to: ctx?.kind == .album ? b : path.isEmpty && ctx == nil ? Flight.home : Flight.bar, track: t, opens: false) { [self] in
                if let ctx, let t { show(ctx, centerOn: t.id) }
                listTask?.cancel(); follow()
                playerOpen = false; Lift.shared.drop(); Lift.shared.dropped()
            }
            return
        }
        if let ctx, let t { show(ctx, centerOn: t.id) }
        closePlayer()
    }

    /// Something on a wall of covers was tapped.
    func open(_ n: Node) {
        guard path.last?.keys != n.keyPath else { return }
        let sleeve = n.kind == .album || n.kind == .playlist || (n.kind == .folder && n.holdsSongs)
        Flight.shared.go(from: Flight.tile(n.keyPath), to: Flight.page(n.keyPath), track: n.kind == .playlist ? nil : n.cover, cover: sleeve, opens: true) { [self] in path.append(NodePath(keys: n.keyPath)) }
    }
    /// One page back; a cover goes back to where it hung.
    func back() {
        guard let keys = path.last?.keys else { return }
        let page = Flight.page(keys), n = Library.shared.node(keyPath: keys), hung = path.count > 1 && n?.kind != .category
        if Flight.shared.can, hung, Flight.shared.there(page) {
            Flight.shared.go(from: page, to: Flight.tile(keys), track: n?.kind == .playlist ? nil : n?.cover, opens: false) { [self] in path.removeLast() }
        } else { path.removeLast() }
    }

    func go(to category: String, for t: Track) {
        guard var keys = Library.shared.keyPath(for: t, in: category) else { return }
        let item = category == "artists" ? keys.removeLast() : t.id          // an artist's page shows albums: this song's is brought to the middle
        guard let n = Library.shared.node(keyPath: keys) else { return }
        show(n, centerOn: item)
        closePlayer()
    }

    /// Another view size. What stood in the middle of the page still does.
    func size(_ m: ViewMode, of node: Node) {
        let settings = ViewSettings.shared, kept = pastHead ? ListReach.middle : nil
        var s = settings.get(node.viewKey)
        guard s.mode != m else { return }
        s.mode = m
        withAnimation(.snappy) { settings.set(node.viewKey, s, choseOrder: false) }
        if let kept { requests += 1; scrollRequest = ScrollRequest(keys: node.keyPath, item: kept, serial: requests) }
    }

    func trackChanged() {
        let t = Player.shared.current
        // The lists mark the playing song. While the player covers them, that waits until the covers
        // have come to rest: the frames of a change belong to the stage.
        followWhenStill()
        if let p = ArtStore.shared.cachedPalette(t) { use(p); return }
        paletteTask?.cancel()
        paletteTask = Task {
            let p = await ArtStore.shared.palette(t)
            guard !Task.isCancelled, Player.shared.current == t else { return }
            use(p)
        }
    }

    /// The covers are printed in another way from now on: what is in sight goes over to it like to another song.
    func restyle() {
        let t = Player.shared.current
        guard let p = ArtStore.shared.cachedPalette(t) else { trackChanged(); return }
        palette = p; chrome = p
        keepColours()
    }
    private func keepColours() { if let data = try? JSONEncoder().encode(palette) { UserDefaults.standard.set(data, forKey: "palette-3") } }       // so the next launch opens in these colours at once

    /// From one song's colours to the next one's.
    static let blend = Animation.easeInOut(duration: 0.5)

    private func use(_ p: Palette) {
        guard p != palette else { return }
        // Under the player the stage changes the colours, page by page. A page that lies over it stays where it is, and goes from the old ones to the new.
        if playerOpen, Lift.shared.bare || Lyrics.shared.open { withAnimation(Self.blend) { palette = p } } else { palette = p }
        followWhenStill()
    }

    /// Everything outside the player (the lists' mark on the playing song, the spine, the tint of
    /// every control) follows the song at once when it can be seen, and once the covers have come to
    /// rest when the player hides it: re-tinting the whole app costs frames, and those belong to the stage.
    private func followWhenStill() {
        listTask?.cancel()
        guard playerOpen, Panels.shared.open == nil else { follow(); return }
        listTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            for _ in 0..<25 where !Task.isCancelled && stageInTransit { try? await Task.sleep(for: .milliseconds(120)) }
            if !Task.isCancelled { follow() }
        }
    }

    private func follow() {
        let id = Player.shared.current?.id
        if listedID != id { listedID = id }
        guard chrome != palette else { return }
        if playerOpen && Panels.shared.open == nil && !Lift.shared.bare || !greeted { chrome = palette } else { withAnimation(Self.blend) { chrome = palette } }       // under the player nobody sees them change; and at launch the mini player, only just arriving, would miss an animated change
        keepColours()
    }

    // ---------- Picking up where the last run stopped ----------

    func save() {
        guard !Trial.on else { return }
        UserDefaults.standard.set(path.last?.keys ?? [], forKey: "path")
        UserDefaults.standard.set(playerOpen, forKey: "playerOpen")
        Player.shared.saveState()
    }

    func restoreOnce() {
        guard !restored, Library.shared.loaded else { return }
        restored = true
        if let keys = UserDefaults.standard.stringArray(forKey: "path"), !keys.isEmpty, let n = Library.shared.node(keyPath: keys), n.kind != .track {
            var at_once = Transaction(); at_once.disablesAnimations = true          // it opens where it was left, and does not go there
            withTransaction(at_once) { show(n) }
        }
        if Player.shared.restoreState() {
            trackChanged()
            Task { greeted = true }
            if UserDefaults.standard.bool(forKey: "playerOpen") { playerOpen = true }
        }
        #if DEBUG || TRIALS
        if let i = Trial.words.firstIndex(of: "-settings") { path = [NodePath(keys: [SettingsPage.key])] + (Trial.words.dropFirst(i + 1).first.flatMap(SettingsPage.Page.init).map { [NodePath(keys: [SettingsPage.key, $0.rawValue])] } ?? []) }
        if let i = Trial.words.firstIndex(of: "-with"), let name = Trial.words.dropFirst(i + 1).first, let n = Library.shared.root.child(key: "albums")?.children.first(where: { $0.title.localizedCaseInsensitiveContains(name) }) {          // an album put on, unheard
            Player.shared.level = 0; Player.shared.playNode(n, shuffle: false); trackChanged()
            if Trial.has("-up") { playerOpen = true; if Trial.has("-queue") { Task { try? await Task.sleep(for: .seconds(2)); Lift.shared.show() } } }
        }
        if Trial.has("-arrange"), let n = Library.shared.node(keyPath: path.last?.keys ?? []) { ArrangePage.open(n) }
        if Trial.has("-panel"), let n = path.last.flatMap({ Library.shared.node(keyPath: $0.keys) }) { Panels.shared.show(.page(n)) }
        if Trial.has("-equaliser") { Panels.shared.show(.equaliser) }
        if Trial.has("-smart") { Task { try? await Task.sleep(for: .seconds(1)); log.info("REHEARSE smart \(Smart.shared.on) \(UserDefaults.standard.bool(forKey: "smartOn")) \(String(describing: Smart.shared.stock)) \(String(describing: Smart.shared.known))") } }
        if Trial.has("-server") { Task { try? await Task.sleep(for: .seconds(1)); Panels.shared.show(Trial.has("-newserver") ? .serverNew : (Trial.has("-last") ? Streams.shared.servers.last : Streams.shared.servers.first).map { .server($0.id) } ?? .serverNew) } }
        if let i = Trial.words.firstIndex(of: "-mix"), let v = Optional(Trial.words.dropFirst(i + 1).prefix(2).compactMap { Int($0) }), v.count == 2, let s = Style(rawValue: v[0]), let k = Pick(rawValue: v[1]) { Colours.shared.choose(s, k) }
        if Trial.has("-tone") { Sound.shared.turn(true) }
        if Trial.has("-next") { Task { try? await Task.sleep(for: .seconds(5)); Player.shared.step(1) } }
        if Trial.has("-lyrics") { Task { try? await Task.sleep(for: .seconds(2)); Lyrics.shared.open = true } }
        if Trial.has("-page"), let keys = path.last?.keys, let n = Library.shared.node(keyPath: keys) {          // the page it opened on, playing: scrolled to its middle, or (-up) with the player over it
            Player.shared.level = 0                          // nobody asked to hear it
            Player.shared.playNode(n, shuffle: false)
            if Trial.has("-up") { trackChanged(); playerOpen = true; if Trial.has("-queue") { Task { try? await Task.sleep(for: .seconds(2)); Lift.shared.show() } } } else if let t = n.allTracks.dropFirst(n.allTracks.count / 2).first { show(n, centerOn: t.id) }
        }
        if Trial.has("-demo") {          // the test run: an album playing, the player open
            let player = Player.shared
            if let albums = Library.shared.root.child(key: "albums"), albums.children.count > 2 { player.playNode(albums.children[albums.children.count / 2], shuffle: false) }
            else { player.resume() }
            if player.current != nil { trackChanged(); playerOpen = true }
        }
        #endif
        #if TRIALS
        if let i = Trial.words.firstIndex(of: "-rehearse") { let parts = Trial.words.dropFirst(i + 1).first ?? "play"; Task { await Rehearsal.run(parts) } }
        if Trial.has("-ending") { Task { await Player.shared.trialEnding() } }
        if Trial.has("-car") { Task { await CarScene.trial() } }
        if Trial.has("-pretend") { Streams.shared.trialServer() }          // a server that is nowhere, for the pages that only come with one
        if Trial.has("-crescendo") { Task { try? await Task.sleep(for: .seconds(3)); Player.shared.trialCrescendo() } }
        #endif
    }

    func askForMusicLibraryOnce() async {
        guard Library.shared.useMediaLibrary, MPMediaLibrary.authorizationStatus() == .notDetermined else { return }
        let status = await MPMediaLibrary.requestAuthorization()
        if status == .authorized { Library.shared.rescan() }
    }
}
