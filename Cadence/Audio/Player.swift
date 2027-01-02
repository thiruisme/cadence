// Player — the playback engine.
//
// Playback always has a CONTEXT: the list it was started from (a folder, an album,
// an artist, the song list). "Next group" is the context's next sibling in the library tree, so one
// gesture is "next folder" in folder mode and "next album" in artist or album mode.
//
// Sound comes from AVPlayer: it plays local files and Music library items alike and keeps going
// in the background. Every song has its own AVPlayer, and the ones a swipe can lead to (the song
// before and after, the first song of the group before and after) are opened ahead of time and
// kept waiting, paused. Changing song is then only "stop this one, start that one". Opening a
// file at the moment of the swipe is what must not happen: when a freshly attached item finishes
// opening, AVFoundation calls back on the main thread and waits there for the item's own queue,
// which is busy starting playback, and the picture loses 30 to 80 ms of frames.
//
// With Crescendo on, or with songs of a server in the queue, none of that is used: a `Deck` reads the songs itself and plays them
// through its own engine (see Deck, Crescendo). Wherever the sound is touched here, the deck is asked first.
//
// Songs follow each other without a gap: a few seconds before the end of one, the next one's player is told to start
// at the very moment the sound of this one runs out (see `arm`). When the end comes, it only has to be taken over.

import AVFoundation
import MediaPlayer
import Observation
import UIKit

struct TrackChange: Equatable, Sendable {
    var serial = 0
    var dir = 0          // +1 next, -1 previous, 0 picked from a list
    var axis = 0         // 0 song, 1 group (album or folder)
}

@MainActor @Observable
final class Player {
    static let shared = Player()

    private(set) var current: Track?
    private(set) var hasCurrent = false                     // changes only when there starts or stops being a song at all
    private(set) var isPlaying = false { didSet { if isPlaying != oldValue { Keeper.shared.sleeps(unseen && !isPlaying) } } }           // what was asked for (the song may still be opening)
    private(set) var shuffle = false
    private(set) var repeatMode = 0              // 0 off, 1 the whole queue, 2 this song
    private(set) var change = TrackChange()
    private(set) var queueSerial = 0             // goes up when what is to come has changed
    private(set) var songRate = 0.0              // samples a second of the file, when Crescendo plays it
    private(set) var stalled = false             // it is to sound, and there is nothing to be had of it yet
    private(set) var seekSerial = 0              // goes up when the position jumps

    @ObservationIgnored var isScrubbing = false { didSet { if isScrubbing != oldValue, isScrubbing || deck != nil { disarm() } } }          // a hand is pulling the song along (or it is still running on from that)

    @ObservationIgnored private var av = Player.makePlayer(nil)          // the one that sounds
    @ObservationIgnored private var warm: [URL: AVPlayer] = [:]           // opened and waiting
    @ObservationIgnored private var armed: Armed?                         // the next song, with its moment to start
    // Crescendo's: the song it plays, the one it has been told comes next, and the number of the last place asked for.
    @ObservationIgnored private var deck: Deck?
    @ObservationIgnored private var cue: Cue?
    @ObservationIgnored private var following: Cue?
    @ObservationIgnored private var followingLength: Double?
    @ObservationIgnored private var followingRate: Double?
    @ObservationIgnored private var cues = 0
    @ObservationIgnored private var wish = 0
    @ObservationIgnored private var stuck = 0
    @ObservationIgnored private var flowing = false                       // a song has just run out, and the next is to be taken over as it is
    @ObservationIgnored private var stallSince = 0.0
    @ObservationIgnored private var stall: Task<Void, Never>?
    /// How loud, for going to sleep softly; 1 otherwise.
    @ObservationIgnored var level: Float = 1 { didSet { if level != oldValue { volume() } } }
    // What even volume and the equaliser do to the songs that are open (see Tone).
    @ObservationIgnored private var evened: Float = 0                      // decibels, of the sounding one
    @ObservationIgnored private var taps = NSMapTable<AVPlayerItem, ToneTap>.weakToStrongObjects()
    @ObservationIgnored private var playingURL: URL?
    @ObservationIgnored private var loadSerial = 0
    @ObservationIgnored private var awaitingPlayer = false                // the song's file is being opened; `av` is still the last song's
    // The position is never asked of AVPlayer on the main thread: while a player is starting, that
    // call waits on the player's own lock for tens of milliseconds. The player reports its position
    // ten times a second on a queue of its own, and the main thread reads the last report.
    @ObservationIgnored private let clock = Clock()
    @ObservationIgnored private let clockQueue = DispatchQueue(label: "player clock", qos: .userInitiated)
    @ObservationIgnored private var clockToken: (player: AVPlayer, token: Any)?
    @ObservationIgnored private var itemDuration: Double?                 // the file's own word on its length, once it is open
    @ObservationIgnored private var q = PlayQueue()
    @ObservationIgnored private var queueUnsaved = false
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var contextNode: Node?
    @ObservationIgnored private var contextPath: [String]?
    @ObservationIgnored private var contextGeneration = [-1]
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var interrupted = false                   // something else took the sound while this was playing
    @ObservationIgnored private var interruptedAt = 0.0
    @ObservationIgnored private var interruptions = 0
    @ObservationIgnored private var sessionActive = false
    @ObservationIgnored private var held = false                          // a hand holds the song at its end, and the player has stopped there
    @ObservationIgnored private var chaseTarget: Double?
    @ObservationIgnored private var chasing = false
    @ObservationIgnored private var pendingTime: Double?    // where we will be once the file has opened or the seek has landed
    @ObservationIgnored private var itemObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var saveTimer: Timer?
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    // The listening log: the song being heard, what there is to say of it so far, and since when it has been sounding.
    @ObservationIgnored private var heard: Track?
    @ObservationIgnored private var now = Play(song: "")
    @ObservationIgnored private var listenSince = 0.0
    /// A listen that goes on after the song had to be opened anew: the app was closed in the middle of it, say.
    @ObservationIgnored private var carried: Play?
    @ObservationIgnored private var how = ""                              // how the song that is being opened came to be the one
    @ObservationIgnored private var outcome = "skipped"                   // and what is said of the one that is left
    @ObservationIgnored private var pulledFrom: Double?                   // where the song was when a hand took hold of it

    private init() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let resume = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
            Task { @MainActor in Player.shared.interruption(began: type == .began, resume: resume) }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            if reason == .oldDeviceUnavailable { Task { @MainActor in Player.shared.pause() } }       // headphones pulled out
        }
        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in Player.shared.startOver() }
        }
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in let p = Player.shared; p.saveState(); p.note("playing") }
        }
        setUpRemoteCommands()
        _ = Output.shared                                      // the first curve goes by the device
        if Sound.shared.on { deck = makeDeck() }
    }

    // ---------- What is playing ----------

    var time: Double {
        if let p = pendingTime { return p }
        if let deck { return deck.time }
        let (t, at) = clock.read()
        return max(0, t + (isPlaying ? min(unseen ? 1.2 : 0.3, max(0, CACurrentMediaTime() - at)) : 0))
    }
    var duration: Double {
        itemDuration ?? current?.duration ?? 0            // never asked of the item on the spot: that can wait on its queue
    }
    var hasQueue: Bool { !q.isEmpty }

    var context: Node? {
        if contextGeneration != Library.shared.version {             // the library was rebuilt, or a playlist changed: find the same place in the tree as it is now
            contextGeneration = Library.shared.version
            if let path = contextPath { contextNode = Library.shared.node(keyPath: path) }
        }
        return contextNode
    }
    private func setContext(_ n: Node?) {
        contextNode = n
        contextPath = n?.keyPath
        contextGeneration = Library.shared.version
    }

    // ---------- Queue ----------

    func play(_ tracks: [Track], startAt index: Int?, context: Node?, shuffle wanted: Bool? = nil, whole: Bool = false) {
        guard !tracks.isEmpty else { return }
        if let wanted { shuffle = wanted }
        q.start(tracks, at: index, shuffle: shuffle)
        how = whole || index == nil ? "started" : "picked"
        queueUnsaved = true
        setContext(context)
        isPlaying = true; interrupted = false
        load(at: 0)
        announce(dir: 0, axis: 0)
    }

    /// All of an album, an artist, a folder …, in the order its page shows it in.
    func playNode(_ node: Node, shuffle: Bool) {
        play(node.shownTracks, startAt: shuffle ? nil : 0, context: node, shuffle: shuffle, whole: true)
    }

    /// By hand, to the top of what is to come or to the bottom. With nothing there yet it plays.
    func enqueue(_ tracks: [Track], _ place: PlayQueue.Place) {
        guard !tracks.isEmpty else { return }
        guard hasQueue else { play(tracks, startAt: 0, context: nil); return }
        q.add(tracks, place)
        queueChanged()
    }

    // The queue as the player's page shows it: its songs go by their places in it (see PlayQueue).
    var coming: [Int] { Array(q.coming) }
    var comingAgain: [Int] { repeatMode == 1 ? Array(q.again) : [] }
    func queued(_ i: Int) -> Track? { q.songs.indices.contains(i) ? q.songs[i] : nil }
    func byHand(_ i: Int) -> Bool { q.hand[i] != nil }

    func playQueued(_ i: Int) {
        guard q.jump(to: i) else { return }
        how = "picked"
        isPlaying = true; interrupted = false
        load(at: 0)
        announce(dir: 0, axis: 0)
    }
    func requeue(_ i: Int, _ place: PlayQueue.Place) { q.move(i, place); queueChanged() }
    func unqueue(_ i: Int) { q.take(out: i); queueChanged() }
    func clearQueue() { q.clear(); queueChanged() }

    private func queueChanged() {
        if let a = armed, repeatMode == 2 || peekTrack(1)?.url != a.url { disarm() }
        queueUnsaved = true
        saveSoon()
        queueSerial += 1
        updateNowPlaying(full: false)
        warmNeighbours()
    }

    /// The library has been read again: names and covers may be others now, and songs may be gone.
    func libraryChanged() {
        guard hasQueue else { return }
        let changed = q.refresh(Library.shared.song)
        // Its server has been signed out of: on to what is left, or there is nothing.
        if let c = current, let (account, _) = c.served, Library.shared.song(c.id) == nil, Streams.shared.server(account) == nil { if !step(1) { empty() }; return }
        guard changed else { return }
        if let t = q.current, let c = current, !t.looks(like: c) {
            current = nil                                     // the same song counts as no change, and nobody would look again
            current = t
            change = TrackChange(serial: change.serial + 1)
            updateNowPlaying(full: true)
        }
        queueChanged()
    }

    /// Nothing is playing, and nothing is to come.
    private func empty() {
        AppModel.shared.closePlayer()
        isPlaying = false; interrupted = false
        listenBegin(nil); carried = nil
        q = PlayQueue(); setContext(nil)
        load(at: 0)                                           // with nothing in the queue: all that is open is closed
        change(false)
        current = nil; hasCurrent = false; change = TrackChange(serial: change.serial + 1)
        queueSerial += 1; queueUnsaved = true
        armSaveTimer(); Glancer.shared.gone()
        UserDefaults.standard.removeObject(forKey: "player")
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func peekTrack(_ d: Int) -> Track? { q.peek(d, round: repeatMode == 1, can: \.isWithin) }

    @discardableResult func step(_ d: Int) -> Bool {
        guard q.step(d, round: repeatMode == 1, can: \.isWithin) else { return false }
        how = q.isHand ? "queue" : flowing ? "next" : d > 0 ? "skipped" : "back"
        load(at: 0)
        announce(dir: d, axis: 0)
        return true
    }

    /// The context's next (or previous) sibling that has something to play, in the order their page shows them.
    private func groupNeighbour(_ d: Int) -> Node? {
        guard let ctx = context, let parent = ctx.parent, parent.kind != .root else { return nil }
        let line = parent.shownItems
        guard var i = line.firstIndex(where: { $0 === ctx }) else { return nil }
        i += d
        while i >= 0 && i < line.count {
            let c = line[i]
            if c.kind != .track && c.firstTrack != nil { return c }
            i += d
        }
        return nil
    }
    private func tracks(ofGroup n: Node) -> [Track] { n.directTracks.isEmpty ? n.shownTracks : n.shownItems.compactMap(\.track) }

    func peekGroup(_ d: Int) -> Track? { groupNeighbour(d).flatMap { tracks(ofGroup: $0).first } }
    func peekGroupNode(_ d: Int) -> Node? { groupNeighbour(d) }

    @discardableResult func stepGroup(_ d: Int) -> Bool {
        guard let n = groupNeighbour(d) else { return false }
        q.start(tracks(ofGroup: n), at: 0, shuffle: shuffle)
        how = "started"
        queueUnsaved = true
        setContext(n)
        load(at: 0)
        announce(dir: d, axis: 1)
        return true
    }

    private func announce(dir: Int, axis: Int) {
        current = q.current
        if hasCurrent != (current != nil) { hasCurrent = current != nil }
        change = TrackChange(serial: change.serial + 1, dir: dir, axis: axis)
        queueSerial += 1
        updateNowPlaying(full: true)
        saveSoon()
        if !unseen, let next = peekTrack(1) { Task.detached(priority: .utility) { _ = await WaveformStore.shared.peaks(for: next) } }
        warmNeighbours()
    }

    private nonisolated static func makePlayer(_ url: URL?) -> AVPlayer {
        let p = AVPlayer()
        p.automaticallyWaitsToMinimizeStalling = false       // local files: start at once
        p.allowsExternalPlayback = false
        if let url {
            let item = AVPlayerItem(asset: AVURLAsset.song(url))
            item.audioTimePitchAlgorithm = .timeDomain
            p.replaceCurrentItem(with: item)
        }
        return p
    }

    /// Open the songs a swipe can lead to from here: the next two the way the last change went
    /// first (a run of quick swipes keeps going that way), then the one behind and the groups on
    /// either side. Each is made off the main thread, one at a time. With nobody looking there are no
    /// swipes: the next song is enough.
    private func warmNeighbours() {
        if let deck {
            line()
            var urls: [URL] = []
            for u in (unseen ? [peekTrack(1)] : [peekGroup(-1), peekGroup(1), peekTrack(-1), peekTrack(2), peekTrack(1)]).compactMap({ $0?.url }) where u != playingURL && !urls.contains(u) { urls.append(u) }
            deck.near(urls.filter { !StreamDesk.isOurs($0) })
            plan()
            return
        }
        let serial = queueSerial
        let dir = change.dir < 0 ? -1 : 1
        Task {
            let wanted = unseen ? [peekTrack(1)] : [peekTrack(dir), peekTrack(dir * 2), peekTrack(-dir), peekGroup(dir), peekGroup(-dir)]
            var urls: [URL] = []
            for u in wanted.compactMap({ $0.flatMap { $0.isServed ? nil : $0.url } }) where u != playingURL && !urls.contains(u) { urls.append(u) }
            warm = warm.filter { urls.contains($0.key) }
            for u in urls where warm[u] == nil && armed?.url != u {
                let made = await Task.detached(priority: .userInitiated) { Handed(Self.makePlayer(u)) }.value
                guard queueSerial == serial, deck == nil else { return }              // the song or the queue has changed again: that change opens its own
                if u != playingURL, armed?.url != u { warm[u] = made.player }
            }
        }
    }

    /// What is fetched from the servers: this song, the next one, and the starts of those a swipe can lead to.
    private func plan() {
        func url(_ t: Track?) -> URL? { t.flatMap { $0.isServed ? $0.url : nil } }
        let on = repeatMode != 2
        var p = StreamDesk.Plan(now: url(current ?? q.current), next: on ? url(peekTrack(1)) : nil)
        if on { p.near.append(url(peekTrack(2))) }
        if !unseen { p.near.append(url(peekTrack(-1))); p.far = [on ? url(peekTrack(3)) : nil, url(peekGroup(1)), url(peekGroup(-1))] }
        if on { p.after = (1...5).map { url(peekTrack($0)) } }
        p.before = lately.filter { $0 != current?.id }.prefix(5).map { url(Library.shared.song($0)) }
        p.settled = settled
        StreamDesk.shared.plan(p)
    }
    /// The songs that were really heard, the last one first. What was only passed by is not among them.
    @ObservationIgnored private var lately = UserDefaults.standard.stringArray(forKey: "lately") ?? []
    /// This song has sounded for ten seconds: it is meant, and there is time to fetch more.
    @ObservationIgnored private var settled = false
    @ObservationIgnored private var settling: Task<Void, Never>?
    private func settle() {
        guard !settled, let heard else { return }
        settling?.cancel(); settling = nil
        guard now.seconds >= 10 else {
            if listenSince > 0 { let left = 10.05 - now.seconds; settling = Task { try? await Task.sleep(for: .seconds(left)); if !Task.isCancelled { listenMark() } } }
            return
        }
        settled = true
        lately = Array(([heard.id] + lately.filter { $0 != heard.id }).prefix(6))
        if !Trial.on { UserDefaults.standard.set(lately, forKey: "lately") }
        plan()
    }

    // ---------- Even volume ----------

    /// The album that is being played from front to back, whose songs keep the difference between them.
    private func album(peek: Bool = false) -> [Track]? {
        guard !shuffle, let c = context, c.kind == .album, !(peek ? q.nextIsHand : q.isHand) else { return nil }
        return c.directTracks
    }

    /// How a player is to sound. Its sound is only taken in hand (`ToneTap`) when it has to be; to be turned down is something it can do itself.
    private func tone(_ p: AVPlayer, _ d: Float) {
        guard let item = p.currentItem else { return }
        let tap = taps.object(forKey: item)
        if let tap, item.audioMix != nil {
            if d <= 0 { taps.removeObject(forKey: item); item.audioMix = nil } else { tap.set(gain: pow(10, d / 20)); p.volume = level; return }
        }
        p.volume = level * pow(10, min(0, d) / 20)
        guard d > 0 else { taps.removeObject(forKey: item); return }
        let tap2 = tap ?? ToneTap()
        tap2.set(gain: pow(10, d / 20))
        guard tap == nil else { return }                      // it is on its way
        taps.setObject(tap2, forKey: item)
        Task {
            guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first, taps.object(forKey: item) === tap2 else { return }
            item.audioMix = ToneTap.mix(for: track, tap2)
            if item.audioMix == nil { taps.removeObject(forKey: item) } else { volume() }
        }
    }
    private func volume() {
        if let deck { deck.volume = Double(level); return }
        for (p, d) in [(av, evened)] + (armed.map { [($0.player, $0.evened)] } ?? []) {
            p.volume = p.currentItem?.audioMix != nil ? level : level * pow(10, min(0, d) / 20)
        }
    }
    /// Something has been set differently: every song that is open is to sound that way at once.
    func retune(measuring: Bool = false) {
        guard let t = current else { return }
        evened = EvenVolume.shared.change(t, album: album()) ?? evened
        if !EvenVolume.shared.on { evened = 0 }
        if let deck {
            if let cue { deck.gain(pow(10, Double(evened) / 20), for: cue.serial) }
            if let f = following, let n = peekTrack(1), n.url == f.url { deck.gain(gain(of: n), for: f.serial) }
            if measuring { measure() }
            return
        }
        tone(av, evened)
        if let a = armed { if let n = peekTrack(1) { a.evened = EvenVolume.shared.change(n, album: album(peek: true)) ?? evened }; tone(a.player, a.evened) }
        if measuring { measure() }
    }
    /// The songs that come next are measured before they are needed; this one, if it never was, now.
    private func measure() {
        guard EvenVolume.shared.on, let t = current else { return }
        var all = [t]
        for x in [peekTrack(1), peekTrack(-1), peekTrack(2)].compactMap({ $0 }) + (album() ?? []) where !all.contains(x) { all.append(x) }
        EvenVolume.shared.ready(all) { [weak self] done in
            guard let self else { return }
            if let deck, let f = following, done.url == f.url { deck.gain(gain(of: done), for: f.serial) }
            guard done == current, let d = EvenVolume.shared.change(done, album: nil) else { return }
            ease(to: d)
        }
    }
    /// The song is sounding already: its new loudness comes in over half a second.
    private func ease(to d: Float) {
        let from = evened, serial = loadSerial
        Task {
            for i in 1...20 {
                guard loadSerial == serial else { return }
                evened = from + (d - from) * Float(i) / 20
                if let deck { if let cue { deck.gain(pow(10, Double(evened) / 20), for: cue.serial) } } else { tone(av, evened) }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    // ---------- Sound ----------

    private static let sessionQueue = DispatchQueue(label: "cadence.session", qos: .userInitiated)

    /// Let the sounding player run. The first time, and whenever something else has had the sound in between, the system is
    /// asked for it. It answers when it likes, so not on the main thread, which is drawing the player's opening just then.
    private func sound() {
        guard !sessionActive else { run(); return }
        let turn = interruptions
        Self.sessionQueue.async {
            let s = AVAudioSession.sharedInstance()
            try? s.setCategory(.playback, mode: .default, policy: .longFormAudio)
            var given = true
            do { try s.setActive(true) } catch { given = false; log.error("audio session: \(error.localizedDescription)") }
            Task { @MainActor [given] in
                let p = Player.shared
                guard p.interruptions == turn else { return }                    // it has been taken away since
                guard given else { p.interruption(began: true, resume: false); return }       // a call holds it: as if it had just interrupted
                p.sessionActive = true
                if p.isPlaying, !p.awaitingPlayer { p.run() }
            }
        }
    }
    private func run() { if let deck { deck.run() } else { av.play() } }
    private func hold() { if let deck { deck.hold() } else { av.pause() } }
    private var isHeard: Bool { deck?.sounding ?? (av.rate != 0) }
    /// Until the song can be heard, two seconds at the most. Whoever asked from outside the app waits for this: the phone may put it to sleep right after.
    func untilHeard() async {
        for _ in 0..<40 where isPlaying && (awaitingPlayer || !sessionActive || !isHeard) { try? await Task.sleep(for: .milliseconds(50)) }
    }

    // ---------- One song straight after the other ----------

    /// A song that has been told when to start. What is done to its player is done on one queue, in order: starting can take a while.
    private final class Armed: @unchecked Sendable {
        static let queue = DispatchQueue(label: "cadence.next", qos: .userInitiated)
        let url: URL, player: AVPlayer
        private let lock = NSLock()
        private var off = false, at: CMTime?
        @MainActor var evened: Float = 0
        init(_ u: URL, _ p: AVPlayer) { url = u; player = p }

        /// Have it ready to sound from its first sample, and start it when `item` has come to its end.
        func follow(_ item: AVPlayerItem) {
            let p = player
            p.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                Self.queue.async {
                    guard !self.isOff, p.currentItem?.status == .readyToPlay else { return }
                    p.preroll(atRate: 1) { ready in
                        Self.queue.async {
                            guard ready, !self.isOff, let base = item.timebase, CMTimebaseGetRate(base) > 0, item.duration.isNumeric else { return }
                            let end = CMSyncConvertTime(item.duration, from: base, to: CMClockGetHostTimeClock())
                            guard end.isNumeric, end > CMClockGetTime(CMClockGetHostTimeClock()) else { return }
                            p.setRate(1, time: .zero, atHostTime: end)
                            self.lock.withLock { self.at = end }
                        }
                    }
                }
            }
        }
        private var isOff: Bool { lock.withLock { off } }
        /// How long it has been sounding; nil: it was never started.
        var since: Double? { lock.withLock { at.map { max(0, (CMClockGetTime(CMClockGetHostTimeClock()) - $0).seconds) } } }
        func stop() { lock.withLock { off = true }; Self.queue.async { self.player.pause() } }
    }

    /// The song is about to end. Called again and again until it can be done.
    private func arm() {
        guard armed == nil, isPlaying, !awaitingPlayer, !isScrubbing, !held, pendingTime == nil, sessionActive, repeatMode != 2, !SleepTimer.shared.afterSong,
              av.rate == 1, let item = av.currentItem, let next = peekTrack(1)?.url, next != playingURL,
              let p = warm[next], p.currentItem?.status == .readyToPlay else { clock.again(); return }
        warm[next] = nil
        p.isMuted = Trial.on
        let a = Armed(next, p)
        if let t = peekTrack(1) { a.evened = EvenVolume.shared.change(t, album: album(peek: true)) ?? evened }
        tone(p, a.evened)
        armed = a
        a.follow(item)
    }
    /// Something else is to happen than was thought. That player is not used again: another is opened in its place.
    private func disarm() {
        if deck != nil { line(); return }
        guard let a = armed else { return }
        armed = nil
        a.stop()
        clock.again()
        warmNeighbours()
    }
    func stopsAfterSong() { disarm() }

    private func load(at start: Double) {
        let running = flowing && isPlaying ? armed : nil, since = running?.since
        if since != nil { armed = nil } else if deck == nil { disarm() }
        listenBegin(nil); carried = nil                       // the song that was sounding until now is settled
        for o in itemObservers { NotificationCenter.default.removeObserver(o) }
        itemObservers = []
        statusObservation = nil
        av.pause()
        loadSerial += 1
        awaitingPlayer = false
        chaseTarget = nil; chasing = false; isScrubbing = false; held = false             // the hand was pulling at the song before
        stalled = false; stall?.cancel(); stallSince = 0
        fit()
        guard let track = q.current, let url = track.url else { av.replaceCurrentItem(with: nil); deck?.hold(); cue = nil; playingURL = nil; return }
        Streams.shared.look()
        if let deck { running?.stop(); load(track, url, at: start, on: deck); return }          // the other one has gone on to this song already
        pendingTime = start
        clock.set(start)
        itemDuration = nil
        if let running, let since, running.url == url {      // it sounds already
            take(running.player, for: url)
            evened = running.evened
            pendingTime = nil
            begin(track, url, since: since)
            return
        }
        running?.stop()
        if url == playingURL, av.currentItem != nil { begin(track, url); return }          // the same song again
        if let ready = warm.removeValue(forKey: url) {
            take(ready, for: url)
            begin(track, url)
            return
        }
        // Not opened ahead (a run of swipes faster than files open, or a song picked from a list):
        // it is opened off the main thread all the same, and starts a few milliseconds later.
        let serial = loadSerial
        awaitingPlayer = true
        Task {
            let made = await Task.detached(priority: .userInitiated) { Handed(Self.makePlayer(url)) }.value
            guard loadSerial == serial else { return }        // another change has overtaken this one
            awaitingPlayer = false
            take(made.player, for: url)
            begin(track, url)
        }
    }

    /// Which of the two plays. The deck costs a little more, so it is there only for what Apple's player cannot do.
    private func fit() {
        let need = Sound.shared.on || q.songs.contains(where: \.isServed)
        if need, deck == nil { change(true) }
        else if !need, deck != nil, !(flowing && isPlaying && following?.url == q.current?.url) { change(false) }
    }
    /// All that is open is closed, and the other one made ready.
    private func change(_ toDeck: Bool) {
        if let d = deck { d.close(); deck = nil; cue = nil; following = nil; StreamDesk.shared.plan(StreamDesk.Plan()) }
        for (_, p) in warm { p.replaceCurrentItem(with: nil) }
        warm = [:]; armed?.stop(); armed = nil
        if let c = clockToken { c.player.removeTimeObserver(c.token); clockToken = nil }
        av.pause(); av = Self.makePlayer(nil); playingURL = nil
        if toDeck { deck = makeDeck() } else {
            songRate = 0
            Self.sessionQueue.async { try? AVAudioSession.sharedInstance().setPreferredSampleRate(0) }          // as iOS likes it
        }
    }

    // ---------- On the deck ----------

    private func makeDeck() -> Deck {
        let d = Deck(silent: Trial.on) { word in Task { @MainActor in Player.shared.said(word) } }
        d.volume = Double(level)
        Sound.shared.shape(d)
        return d
    }
    private func gain(of t: Track) -> Double { pow(10, Double(EvenVolume.shared.change(t, album: album(peek: true)) ?? evened) / 20) }

    private func load(_ track: Track, _ url: URL, at start: Double, on deck: Deck) {
        let serial = loadSerial
        evened = EvenVolume.shared.change(track, album: album()) ?? evened
        playingURL = url
        stuck = 0
        if flowing, isPlaying, let f = following, f.url == url {          // it sounds already
            cue = f; itemDuration = followingLength
            if let r = followingRate, r != songRate { songRate = r }
            pendingTime = nil
        } else {
            cues += 1; wish += 1
            let c = Cue(serial: cues, url: url, gain: pow(10, Double(evened) / 20), length: track.duration)
            cue = c; itemDuration = nil
            pendingTime = start
            deck.play(c, from: start, wish: wish, running: isPlaying && sessionActive)
            if isPlaying, !sessionActive { sound() }
        }
        following = nil; followingLength = nil; followingRate = nil
        line()
        measure()
        armSaveTimer()
        Task { if loadSerial == serial, itemDuration != nil { ready(track) } }          // when it is known what is playing
    }

    /// The deck is told what comes next as soon as that is known, and again when it changes.
    private func line() {
        guard let deck, cue != nil else { return }
        let t = isScrubbing || repeatMode == 2 || SleepTimer.shared.afterSong ? nil : peekTrack(1)
        guard t?.url != following?.url else { return }
        followingLength = nil
        following = t.flatMap { t in t.url.map { cues += 1; return Cue(serial: cues, url: $0, gain: gain(of: t), length: t.duration) } }
        deck.follow(following)
    }

    private func said(_ word: Deck.Word) {
        guard deck != nil else { return }
        switch word {
        case .length(let s, let d, let rate):
            if s == following?.serial { followingLength = d; followingRate = rate }
            guard s == cue?.serial, let t = current ?? q.current else { return }
            let first = itemDuration == nil
            if songRate != rate { songRate = rate }
            itemDuration = d
            if abs(d - t.duration) > 0.5, first { seekSerial += 1 }          // the file knows better than its tags: have the strip redrawn
            if first { ready(t) }
        case .landed(let n):
            guard n == wish else { return }
            if chaseTarget == nil { pendingTime = nil }
            chase()
            updateNowPlaying(full: false)
        case .began(let s):
            guard s != cue?.serial else { return }
            if s != following?.serial { following = nil }            // what came next was changed in the very moment it began
            finished()
        case .ended(let s): if s == cue?.serial { finished() }
        case .failed(let s):
            if s == cue?.serial { failed() } else if s == following?.serial { following = nil; followingLength = nil }          // it is tried again when its turn comes
        case .lost(let s, let at): if s == cue?.serial { elsewhere(at) }
        case .dry(let s, let on): if s == cue?.serial || s == following?.serial { dry(on) }
        case .moved:
            // Another device. If it was the headphones that went, word of that comes within a moment, and the song is paused.
            Task {
                try? await Task.sleep(for: .milliseconds(150))
                if isPlaying, !awaitingPlayer { sound() }
            }
        case .stuck:
            stuck += 1; sessionActive = false; interruptions += 1
            guard isPlaying else { return }
            guard stuck < 4 else { log.error("the engine does not start"); toggle(); return }
            Task { try? await Task.sleep(for: .milliseconds(250)); if isPlaying { sound() } }
        }
    }

    /// Crescendo has been switched on or off: the same song, the same moment, the other way.
    func switched() {
        let need = Sound.shared.on || q.songs.contains(where: \.isServed)
        if need, let deck { Sound.shared.shape(deck); return }          // it is there for the servers' songs anyway: only its sound changes
        let at = time, was = listen
        change(need)
        guard hasQueue else { return }
        load(at: at)
        carried = was
        warmNeighbours()
        updateNowPlaying(full: false)
    }
    /// The curves, or the room above them, are others now.
    func reshape() { if let deck { Sound.shared.shape(deck) } }

    // ---------- Songs that are still coming ----------

    /// The song has run dry, or there is something of it again.
    private func dry(_ on: Bool) {
        guard on != stalled else { return }
        listenMark()
        stalled = on
        stall?.cancel(); stall = nil
        if on { stallSince = CACurrentMediaTime() } else if stallSince > 0 { if heard != nil { now.waited += CACurrentMediaTime() - stallSince }; stallSince = 0 }
        listenMark()
        updateNowPlaying(full: false)
        guard on else { return }
        // For a while it is waited for. Then it is had from another place, or the next one that can be played takes its turn.
        let serial = loadSerial
        stall = Task {
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, loadSerial == serial, stalled, isPlaying else { return }
            elsewhere(time)
        }
    }
    /// This copy of the song gives no more.
    private func elsewhere(_ at: Double) {
        guard let t = current, let url = t.url, let c = cue, let deck else { return }
        // At its end is good enough: a file can be a little shorter than it says.
        if duration > 0, at > duration - 3 { finished(); return }
        if t.isWithin, failures < 2 {                          // asked anew, the desk takes the one that can be reached
            failures += 1
            wish += 1; pendingTime = at
            deck.play(Cue(serial: c.serial, url: url, gain: c.gain, length: c.length), from: at, wish: wish, running: isPlaying && sessionActive)
            following = nil; line(); plan()
            stalled = false; dry(true)
            return
        }
        guard isPlaying else { return }
        if step(1) { return }
        // Nothing can be reached: it stands where it is, and goes on from there when it is asked to.
        isPlaying = false; interrupted = false
        stalled = false; stall?.cancel(); stall = nil; stallSince = 0
        hold(); pendingTime = at; playingURL = nil             // "play" asks for it anew
        listenMark()
        updateNowPlaying(full: false)
        armSaveTimer(); saveState()
    }
    /// A server has come back, or a song is here now: what has been given up is asked for again.
    func arrived() {
        guard deck != nil, hasQueue else { return }
        if stalled {
            failures = 0
            if let u = current?.url, StreamDesk.shared.isElsewhere(u) { elsewhere(time); return }
        }
        line(); plan()
    }

    // ---------- On AVPlayer ----------

    /// Make `player` the one that sounds. The song just left is where a swipe back leads: it stays open, rewound.
    private func take(_ player: AVPlayer, for url: URL) {
        let old = av, oldURL = playingURL
        av = player
        playingURL = url
        if let oldURL, oldURL != url, old.currentItem?.status == .readyToPlay { old.seek(to: .zero); warm[oldURL] = old }
    }

    /// Start the sounding player on its song, from `pendingTime`; or take it as it is, sounding for `since` already.
    private func begin(_ track: Track, _ url: URL, since: Double? = nil) {
        guard let item = av.currentItem else { return }
        let start = since ?? pendingTime ?? 0
        clock.end(.infinity)
        if clockToken?.player !== av { watchClock() }
        clock.set(start)
        let asset = item.asset, serial = loadSerial           // what is reported about a song after the next one has begun is no longer of interest
        Task {                                                // the file's own length, asked without waiting for it
            guard let d = try? await asset.load(.duration).seconds, d.isFinite, d > 0, playingURL == url else { return }
            itemDuration = d
            clock.end(d)
            if abs(d - track.duration) > 0.5 { seekSerial += 1 }     // the file knows better than its tags: have the strip redrawn
        }
        let nc = NotificationCenter.default
        itemObservers.append(nc.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { _ in
            Task { @MainActor in if Player.shared.loadSerial == serial { Player.shared.finished() } }
        })
        itemObservers.append(nc.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { _ in
            Task { @MainActor in if Player.shared.loadSerial == serial { Player.shared.failed() } }
        })
        statusObservation = item.observe(\.status, options: [.initial]) { item, _ in
            let status = item.status
            Task { @MainActor in
                guard Player.shared.loadSerial == serial else { return }
                if status == .failed { Player.shared.failed() }
                else if status == .readyToPlay { Player.shared.ready(track) }
            }
        }
        av.isMuted = Trial.on
        if since == nil { evened = EvenVolume.shared.change(track, album: album()) ?? evened }          // not measured yet: like the last one, until it is
        tone(av, evened)
        measure()
        guard since == nil else { armSaveTimer(); return }
        // Always placed: a player that was waiting may have been left anywhere.
        av.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            Task { @MainActor in
                let p = Player.shared
                if p.pendingTime == start, p.playingURL == url { p.clock.set(start); p.pendingTime = nil }
            }
        }
        if isPlaying { sound() }
        armSaveTimer()
    }

    /// Hear from the player where it is: often while there is something to draw, once a second while nobody is looking,
    /// so that the processor is left to sleep through a song played with the screen off.
    private func watchClock() {
        if let c = clockToken { c.player.removeTimeObserver(c.token) }
        let clock = clock
        let token = av.addPeriodicTimeObserver(forInterval: unseen ? CMTime(value: 1, timescale: 1) : CMTime(value: 1, timescale: 10), queue: clockQueue) { t in
            guard t.seconds.isFinite else { return }
            clock.set(t.seconds)
            if clock.ending(t.seconds) { Task { @MainActor in Player.shared.arm() } }
        }
        clockToken = (av, token)
    }
    @ObservationIgnored var unseen = UIApplication.shared.applicationState == .background {
        didSet {
            guard unseen != oldValue else { return }
            if clockToken != nil { watchClock() }
            Keeper.shared.sleeps(unseen && !isPlaying)
            if !unseen, hasQueue { warmNeighbours() }
        }
    }

    private func ready(_ t: Track) {
        guard t == current else { return }
        failures = 0
        listenBegin(t)
        if let c = carried, c.song == t.id { now = c }
        carried = nil
        listenMark()
        updateNowPlaying(full: false)
    }

    private func failed() {
        // The server's file is of a kind nothing here reads: it is asked for again as an MP3, and goes on from the same place.
        if let u = current?.url, let c = cue, let deck, StreamDesk.shared.unreadable(u) {
            let at = pendingTime ?? time
            wish += 1; pendingTime = at
            deck.play(Cue(serial: c.serial, url: u, gain: c.gain, length: c.length), from: at, wish: wish, running: isPlaying && sessionActive)
            following = nil; line(); plan(); Streams.shared.keepUp()
            return
        }
        log.error("cannot play \(self.current?.title ?? "?")")
        failures += 1
        if isPlaying && failures < 5 && step(1) { return }
        isPlaying = false
        hold()                                                // of a file that is only half there the sound can run on
        playingURL = nil                                      // this player will never sound: "play" opens the file anew
        listenMark()
        updateNowPlaying(full: false)
        armSaveTimer(); saveState()
    }

    private func finished() {
        if isScrubbing { held = true; return }                // what becomes of it is decided when the hand lets go
        if SleepTimer.shared.songEnded() {                    // that was the last one for tonight: the next stands ready
            isPlaying = false; outcome = "finished"
            if repeatMode != 2, step(1) { armSaveTimer(); saveState(); return }
            stop()
            return
        }
        if repeatMode == 2 {                                  // the same song again: a new listen
            outcome = "finished"; how = "next"
            listenBegin(heard)
            again(playing: isPlaying)
            seekSerial += 1
            listenMark()
            updateNowPlaying(full: false)
            return
        }
        flowing = true; defer { flowing = false }
        outcome = "finished"
        if !step(1) { stop() }
    }
    /// The same song from its beginning.
    private func again(playing: Bool) {
        if let deck, let cue {
            wish += 1; pendingTime = 0
            deck.play(cue, from: 0, wish: wish, running: playing && sessionActive)
            following = nil; line()
            return
        }
        if !playing { av.pause() }
        av.seek(to: .zero); if playing { av.play() }
        clock.set(0)
    }
    /// The end of the queue: silent, rewound, on the last song.
    private func stop() {
        listenBegin(heard)
        isPlaying = false
        again(playing: false)
        seekSerial += 1
        updateNowPlaying(full: false)
        armSaveTimer(); saveState()
    }

    func toggle() {
        guard hasQueue else { return }
        interrupted = false
        disarm()
        if !isPlaying, !awaitingPlayer, playingURL == nil {   // it could not be opened the last time: once more, and on to the next if it still cannot
            failures = 0; isPlaying = true
            load(at: time)
            updateNowPlaying(full: false)
            return
        }
        if pendingTime == nil { clock.set(time) }             // pin the position where it is: the reports stop while paused
        isPlaying.toggle()
        if !isPlaying, heard != nil { now.pauses += 1 }
        if !awaitingPlayer { if isPlaying { sound() } else { hold() } }
        listenMark()
        updateNowPlaying(full: false)
        armSaveTimer()
        if !isPlaying { saveState() }
    }
    func pause() { interrupted = false; if isPlaying { toggle() } }
    func resume() { if !isPlaying { toggle() } }
    /// Playing, or silent only because something has just taken the sound: a voice that says "pause" is heard by silencing the music first.
    var isOn: Bool { isPlaying || interrupted && CACurrentMediaTime() - interruptedAt < 20 }

    /// The player with its queue as it was left. A button on the headphones or an intent may be what has started the app: then there is nothing in it yet.
    func ready() async -> Player {
        if !hasQueue { await Library.shared.waitUntilLoaded(); restoreState() }
        return self
    }

    func seek(to seconds: Double) {
        let s = max(0, min(seconds, max(0, duration - 0.25)))
        jumped(from: pulledFrom ?? time, to: s); pulledFrom = nil
        disarm()
        pendingTime = s
        seekSerial += 1
        chaseTarget = nil
        if awaitingPlayer { return }                          // it starts from there once it is open
        if held { held = false; if isPlaying { sound() } }
        if let deck { wish += 1; deck.seek(s, wish: wish); updateNowPlaying(full: false); return }
        let serial = loadSerial                               // the next song may wait for its own beginning by then
        av.seek(to: CMTime(seconds: s, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            Task { @MainActor in
                let p = Player.shared
                if p.loadSerial == serial, p.pendingTime == s { p.clock.set(s); p.pendingTime = nil }
                p.updateNowPlaying(full: false)
            }
        }
    }

    /// Scrubbing by hand: the position follows the hand at once, and the sound catches up as fast as
    /// it can, one seek at a time. Finish with `seek(to:)`, which lands exactly.
    func scrub(to seconds: Double) {
        let s = max(0, min(seconds, max(0, duration - 0.25)))
        if pulledFrom == nil { pulledFrom = time }
        disarm()
        pendingTime = s
        seekSerial += 1
        if awaitingPlayer { return }
        chaseTarget = s
        if !chasing { chase() }
    }
    private func chase() {
        guard let s = chaseTarget else { chasing = false; return }
        chaseTarget = nil; chasing = true
        if let deck {
            wish += 1; deck.seek(s, wish: wish)
            if held { held = false; if isPlaying { sound() } }
            return
        }
        let slack = CMTime(seconds: 0.15, preferredTimescale: 600), serial = loadSerial
        av.seek(to: CMTime(seconds: s, preferredTimescale: 600), toleranceBefore: slack, toleranceAfter: slack) { _ in
            Task { @MainActor in if Player.shared.loadSerial == serial { Player.shared.chase() } }
        }
        if held { held = false; if isPlaying { sound() } }
    }

    /// The usual rule of a "previous" button: early in a song it goes to the song before; later it starts this one again.
    func previousOrRestart() {
        if time > 3 || !step(-1) { seek(to: 0) }
    }

    func setShuffle(_ on: Bool) {
        guard on != shuffle else { return }
        shuffle = on
        q.shuffle(on)                                         // the same song goes on playing; the rest is laid out anew around it
        queueChanged()
    }

    func cycleRepeat() {
        repeatMode = repeatMode == 2 ? 0 : repeatMode + 1
        queueChanged()
    }

    /// A call, an alarm, another app's music: the sound has been taken away, and that is what is shown. It comes back by itself
    /// if the system says it may and nobody has touched anything meanwhile. Often enough (another app plays on) no end is ever reported.
    private func interruption(began: Bool, resume: Bool) {
        if began {
            sessionActive = false; interruptions += 1
            disarm()
            if isPlaying { toggle(); interrupted = true; interruptedAt = CACurrentMediaTime() }
        } else {
            let was = interrupted
            interrupted = false
            guard resume else { return }
            if was { self.resume() } else if isPlaying, !awaitingPlayer { sound() }          // asked for in the meantime, by voice for one: now it can be heard
        }
    }

    /// The phone's sound server has gone down and come back: every player made until now is dead. New ones, the same song, the same second,
    /// and paused: it is for a person to start it again.
    private func startOver() {
        let at = time, listen = listen
        isPlaying = false; interrupted = false; sessionActive = false; interruptions += 1
        if let c = clockToken { c.player.removeTimeObserver(c.token); clockToken = nil }
        warm = [:]; playingURL = nil; armed = nil
        av = Self.makePlayer(nil)
        if let d = deck { d.close(); cue = nil; following = nil; deck = makeDeck() }
        guard hasQueue else { return }
        load(at: at)
        carried = listen
        warmNeighbours()
        updateNowPlaying(full: false)
        armSaveTimer()
    }

    // ---------- Listening ----------
    // A song counts once it has sounded for 40 % of its length, however that comes about: from the start, from the middle,
    // one part over and over. Paused time and jumping ahead add nothing. Only songs of thirty seconds or more count.
    // One listen is logged once. It lasts until another song starts, or the same one is started or repeated.

    private func listenCheck() {
        guard let heard, !now.counted || !now.sent else { return }
        let length = itemDuration ?? heard.duration           // the file knows better than its tags
        guard length > 0, now.seconds >= length * 0.4 else { return }
        if !now.sent, length >= 30 { now.sent = true; Scrobbler.shared.record(heard, startedAt: now.started) }
        guard !now.counted else { return }
        now.counted = true
        if !Trial.on { History.shared.heard(heard, now.started); Served.shared.played(heard, now.started) }
        note("playing")
    }
    /// What is known of this listen goes into the book. A song that sounded for less than a second was only passed by.
    private func note(_ outcome: String) {
        guard let heard, now.seconds >= 1, !Trial.on else { return }
        Book.shared.write(now, of: heard, outcome)
    }
    private func jumped(from a: Double, to b: Double) {
        guard heard != nil, abs(b - a) > 1 else { return }
        listenMark()
        now.seeks += 1; now.to = b
        if b < a { now.again += a - b } else { now.passed += b - a }
    }

    private func listenMark() {
        let t = CACurrentMediaTime()
        if listenSince > 0 { let d = t - listenSince; now.seconds += d; now.to += d; now.ended = Date.now.timeIntervalSince1970 }
        let sounding = heard != nil && isPlaying && !stalled
        listenSince = sounding ? t : 0
        if sounding, now.started == 0, let heard {
            now.started = Date.now.timeIntervalSince1970; now.from = time; now.to = now.from
            if !Trial.on { Served.shared.began(heard) }
        }
        listenCheck()
        settle()
    }

    private var listen: Play? {
        listenMark()
        return carried ?? (heard == nil ? nil : now)
    }

    private func listenBegin(_ t: Track?) {
        let sounding = listenSince > 0
        listenMark()
        // Left while it stood still, or not touched since the app was opened, it was not passed over: it was left.
        note(outcome == "finished" ? outcome : sounding ? "skipped" : "stopped")
        outcome = "skipped"; pulledFrom = nil
        heard = t
        now = Play(song: t?.id ?? ""); listenSince = 0; settled = false
        guard let t else { return }
        let c = context
        now.how = how; how = ""
        now.source = q.isHand ? "queue" : c.map { "\($0.kind)" } ?? "search"; now.name = q.isHand ? "" : c?.title ?? ""
        now.shuffled = shuffle; now.repeating = repeatMode == 2; now.output = Output.shared.kind; now.origin = t.origin
    }

    // ---------- Lock screen, Control Center, headphones ----------

    // The system may call these handlers on any thread: they belong to no actor and hand the work to the main one.
    nonisolated private func setUpRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @Sendable @MainActor (Double, Int) -> Void) {
            command.isEnabled = true
            command.addTarget { event in
                var seconds = 0.0, mode = 0
                if let e = event as? MPChangePlaybackPositionCommandEvent { seconds = e.positionTime }
                if let e = event as? MPChangeShuffleModeCommandEvent { mode = e.shuffleType == .off ? 0 : 1 }
                if let e = event as? MPChangeRepeatModeCommandEvent { mode = e.repeatType == .off ? 0 : (e.repeatType == .all ? 1 : 2) }
                Task { @MainActor in
                    if !Player.shared.hasQueue { _ = await Player.shared.ready() }
                    action(seconds, mode)
                }
                return .success
            }
        }
        on(c.playCommand) { _, _ in Player.shared.resume() }
        on(c.pauseCommand) { _, _ in Player.shared.pause() }
        on(c.togglePlayPauseCommand) { _, _ in Player.shared.toggle() }
        on(c.nextTrackCommand) { _, _ in Player.shared.step(1) }
        on(c.previousTrackCommand) { _, _ in Player.shared.previousOrRestart() }
        on(c.changePlaybackPositionCommand) { seconds, _ in Player.shared.seek(to: seconds) }
        on(c.changeShuffleModeCommand) { _, mode in Player.shared.setShuffle(mode != 0) }
        on(c.changeRepeatModeCommand) { _, mode in
            for _ in 0..<3 where Player.shared.repeatMode != mode { Player.shared.cycleRepeat() }
        }
    }

    nonisolated private static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }      // called on any thread: must not belong to the main actor
    }

    private func updateNowPlaying(full: Bool) {
        Glancer.shared.tell()
        let center = MPNowPlayingInfoCenter.default()
        guard let t = current else { center.nowPlayingInfo = nil; return }
        var info: [String: Any] = full ? [:] : (center.nowPlayingInfo ?? [:])
        info[MPMediaItemPropertyTitle] = t.title
        info[MPMediaItemPropertyArtist] = t.artistName
        info[MPMediaItemPropertyAlbumTitle] = t.album
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = time
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying && !stalled ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = q.pos
        info[MPNowPlayingInfoPropertyPlaybackQueueCount] = q.order.count
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        if full, let img = ArtStore.shared.cached(t, px: 600) { info[MPMediaItemPropertyArtwork] = Self.artwork(img) }          // no gap where the same album goes on
        center.nowPlayingInfo = info
        let c = MPRemoteCommandCenter.shared()
        c.changeShuffleModeCommand.currentShuffleType = shuffle ? .items : .off
        c.changeRepeatModeCommand.currentRepeatType = repeatMode == 0 ? .off : (repeatMode == 1 ? .all : .one)
        guard full else { return }
        artworkTask?.cancel()
        guard info[MPMediaItemPropertyArtwork] == nil else { return }
        artworkTask = Task {
            var img = await ArtStore.shared.image(t, px: 600)
            if img == nil { img = await Task.detached { Sleeve.image(Sleeve.name(t, ""), px: 600).map { UIImage(cgImage: $0) } }.value }     // no cover: the one the app draws for it
            guard let img, !Task.isCancelled, Player.shared.current == t else { return }
            var now = center.nowPlayingInfo ?? [:]
            now[MPMediaItemPropertyArtwork] = Player.artwork(img)
            center.nowPlayingInfo = now
        }
    }

    // ---------- Remembering where we were ----------
    // A paused app in the background can be ended by the system at any time, so every launch picks
    // up exactly where the last one stopped: same queue, same track, same second, paused.

    private func armSaveTimer() {
        if isPlaying && saveTimer == nil {
            let t = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in
                Task { @MainActor in
                    Player.shared.saveState()
                    Scrobbler.shared.sync()
                }
            }
            t.tolerance = 6                                   // whenever the processor is awake anyway
            saveTimer = t
        } else if !isPlaying, let t = saveTimer { t.invalidate(); saveTimer = nil }
    }

    /// A run of swipes is one change. With nobody looking at once: the app may be put to sleep the moment this is done.
    private func saveSoon() {
        saving?.cancel()
        if unseen { saveState(); return }
        saving = Task { try? await Task.sleep(for: .seconds(2)); if !Task.isCancelled { saveState() } }
    }

    nonisolated private static let queueFile = Library.dataDir.appending(path: "queue.plist")
    private static let files = DispatchQueue(label: "cadence.queue", qos: .userInitiated)

    /// Where we are goes into the settings, often. The queue itself, which may be thousands of songs, only when it is another one.
    func saveState() {
        guard let t = current, !Trial.on else { return }
        var state: [String: Any] = ["track": t.id, "time": time, "shuffle": shuffle, "repeat": repeatMode, "context": contextPath ?? [], "hasContext": contextPath != nil, "pos": q.pos]
        if let l = listen, l.song == t.id { state["listen"] = try? PropertyListEncoder.binary.encode(l) }
        UserDefaults.standard.set(state, forKey: "player")
        guard queueUnsaved else { return }
        queueUnsaved = false
        let q = q
        Self.files.async { if let data = try? PropertyListEncoder.binary.encode(q.kept) { try? data.write(to: Self.queueFile, options: .atomic) } }
    }

    @discardableResult func restoreState() -> Bool {
        if hasQueue { return true }
        guard let state = UserDefaults.standard.dictionary(forKey: "player"), let id = state["track"] as? String else { return false }
        let lib = Library.shared
        var ctx = (state["hasContext"] as? Bool ?? false) ? lib.node(keyPath: state["context"] as? [String] ?? []) : nil
        let wasShuffled = state["shuffle"] as? Bool ?? false
        if let data = try? Data(contentsOf: Self.queueFile), let kept = try? PropertyListDecoder().decode(PlayQueue.Kept.self, from: data),
           let was = PlayQueue(kept, on: id, near: state["pos"] as? Int ?? 0, lib.song) {
            q = was                                           // as it was, with what was added by hand and in the same shuffled order
        } else {
            if ctx == nil { ctx = lib.root.child(key: "songs") }
            guard let ctx else { return false }
            var ts = ctx.directTracks
            var at = ts.firstIndex { $0.id == id }
            if at == nil { ts = ctx.allTracks; at = ts.firstIndex { $0.id == id } }
            guard let at else { return false }                // the file is gone
            q.start(ts, at: at, shuffle: wasShuffled)
            queueUnsaved = true
        }
        shuffle = q.shuffled
        repeatMode = state["repeat"] as? Int ?? 0
        setContext(ctx)
        isPlaying = false
        how = "resumed"
        load(at: state["time"] as? Double ?? 0)
        carried = (state["listen"] as? Data).flatMap { try? PropertyListDecoder().decode(Play.self, from: $0) }
        announce(dir: 0, axis: 0)
        return true
    }
}

/// The last position the sounding player reported, and when. Written on the player's clock queue, read on the main thread.
private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = 0.0, at = 0.0
    func set(_ t: Double) { lock.lock(); time = t; at = CACurrentMediaTime(); lock.unlock() }
    func read() -> (Double, Double) { lock.lock(); defer { lock.unlock() }; return (time, at) }

    // The song's last few seconds. That they have begun is said once, and again when asked to.
    private var length = Double.infinity, said = false
    func end(_ t: Double) { lock.lock(); length = t; said = false; lock.unlock() }
    func again() { lock.lock(); said = false; lock.unlock() }
    func ending(_ t: Double) -> Bool { lock.lock(); defer { lock.unlock() }; guard !said, t > length - 6, t < length - 0.6 else { return false }; said = true; return true }
}

/// Carries a player that was made on another thread back to the main one, which is the only one to use it from then on.
private struct Handed: @unchecked Sendable {
    let player: AVPlayer
    init(_ p: AVPlayer) { player = p }
}

#if TRIALS
extension Player {
    func trialEar(_ f: @escaping @Sendable (UnsafePointer<Float>, Int) -> Void) { deck?.listen(f) }
    var trialOnDeck: Bool { deck != nil }
    var trialLanded: Bool { deck != nil && pendingTime == nil && !stalled }
    /// `-crescendo` (with `-page`, which is silent): on, a headphone for either curve, and then all that is done with a song, written down as it goes.
    func trialCrescendo() {
        Task {
            @MainActor func say(_ w: String) {
                func n(_ x: Double) -> String { String(format: "%.2f", x) }
                let l = "\(w): \(current?.title ?? "-") at \(n(time)) of \(n(duration)) heard \(isHeard) deck \(deck != nil) rate \(songRate) out \(Output.shared.rate) level \(level) listened \(n(now.seconds))"
                log.info("crescendo \(l, privacy: .public)")
            }
            func rest(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
            say("off"); Sound.shared.turn(true); await rest(1.5); say("on")
            if let h = await Headphones.shared.find("moondrop aria").first { Sound.shared.set(.worn, h.cancelled) }
            if let h = await Headphones.shared.find("beyerdynamic dt 990 pro").first { Sound.shared.set(.like, h.imitated) }
            Sound.shared.choose(SoundCurve.ready[1])
            await rest(1); say("two curves")
            seek(to: 60); say("seek asked"); await rest(1); say("seek done")
            for i in 0..<30 { scrub(to: 80 + Double(i)); try? await Task.sleep(for: .milliseconds(16)) }; seek(to: 110); await rest(1); say("scrubbed to 110")
            step(1); await rest(1); say("next"); step(-1); await rest(1); say("previous")
            toggle(); await rest(0.5); say("paused"); await rest(0.7); say("still paused"); toggle(); await rest(1); say("goes on")
            seek(to: duration - 3); await rest(5); say("into the next by itself")
            cycleRepeat(); cycleRepeat(); say("repeat \(repeatMode)"); seek(to: duration - 2); await rest(4); say("the same again"); cycleRepeat()
            Sound.shared.turn(false); await rest(1.5); say("off again"); Sound.shared.turn(true); await rest(1.5); say("on again")
        }
    }
    /// `-ending`: jumps to four seconds before the end and writes down, four times a second, what sounds and how loud it is to be.
    func trialEnding() async {
        try? await Task.sleep(for: .seconds(4))
        seek(to: duration - 4)
        for _ in 0..<28 {
            try? await Task.sleep(for: .milliseconds(250))
            log.info("ending \(self.current?.title ?? "-", privacy: .public) \(self.av.currentTime().seconds, format: .fixed(precision: 2)) shown \(self.time, format: .fixed(precision: 2)) even \(self.evened) volume \(self.av.volume) mix \(self.av.currentItem?.audioMix != nil) rate \(self.av.rate) next \(self.armed?.evened ?? 99) deck \(self.deck?.time ?? -1)")
        }
    }
}
#endif
