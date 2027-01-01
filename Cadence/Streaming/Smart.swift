// Smart — the songs that are fetched ahead because they are likely to be played, for when there is no network. If the listener wants that.
//
// What to fetch is worked out by `Habits`, from what the app knows of its listener (`past`) and from what the servers have counted
// on other devices. It never leaves the device. This file sees to the rest: that it is worked out now and then and not all the time,
// that never more room is taken than was given, that what was asked for by hand comes first, that nothing comes over a phone network,
// and that on battery only a little is fetched in a day. What is no longer likely is not deleted at once: it goes to the songs heard
// lately, and makes room there in its turn.

import Foundation
import Observation

@MainActor @Observable
final class Smart {
    static let shared = Smart()
    /// All the songs the app shows and what it knows of their plays, the oldest first. `Play.song` is a place in `songs`.
    struct Past: Sendable {
        struct Song: Sendable { var url: URL?; var album: String, artist: String, loved = false, added = 0.0 }          // no address: it is on the device anyway
        var songs: [Song], plays: [Habits.Play]
    }
    /// Given by the app.
    @ObservationIgnored var past: (@MainActor () async -> Past?)?
    @ObservationIgnored var plugged: @MainActor () -> Bool = { true }

    var on = UserDefaults.standard.bool(forKey: "smartOn") { didSet { guard on != oldValue else { return }; UserDefaults.standard.set(on, forKey: "smartOn"); if on { think(now: true) } else { take([], Habits.Plan()) } } }
    /// Gigabytes.
    var room = UserDefaults.standard.object(forKey: "smartRoom") as? Int ?? 5 { didSet { guard room != oldValue else { return }; UserDefaults.standard.set(room, forKey: "smartRoom"); soon() } }

    private struct Kept: Codable { var names: [String] = [], known = Habits.Known(), albums = 0, day = 0, fetched: Int64 = 0 }          // "account/song", the most wanted first
    private struct Theirs: Codable { var at = 0.0, songs: [RemoteHeard] = [] }
    private var kept = Kept()
    @ObservationIgnored private var set: Set<String> = []
    @ObservationIgnored private var theirs: [String: Theirs] = [:]
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var begun = false
    @ObservationIgnored private var thought = -1e9
    @ObservationIgnored private var wait: Task<Void, Never>?
    nonisolated private static let files = DispatchQueue(label: "cadence.smart", qos: .utility)          // one after the other, so that the newest is what stays
    nonisolated private static let file = StreamPlaces.data.appending(path: "smart.json"), theirFile = StreamPlaces.data.appending(path: "heard.json")
    /// How much is fetched in a day while the device is on battery.
    static let onBattery: Int64 = 300 << 20

    /// Whether enough has been heard to go by, and how far it is until then.
    var known: Habits.Known { kept.known }
    /// How many of its songs are here, how many it wants, and the room they take.
    var stock: (here: Int, wanted: Int, size: Int64) {
        _ = Streams.shared.arrivals
        let store = StreamDesk.shared.store
        var n = 0, size: Int64 = 0
        for k in kept.names { if let (a, s) = Self.parts(k), store.isKept(a, s) { n += 1; size += store.size(a, s) } }
        return (n, kept.names.count, size)
    }

    private static func parts(_ s: String) -> (String, String)? { let p = s.split(separator: "/", maxSplits: 1).map(String.init); return p.count == 2 ? (p[0], p[1]) : nil }
    private func save() { let k = kept; Self.files.async { try? JSONEncoder().encode(k).write(to: Self.file, options: .atomic) } }

    func begin() {
        guard !begun else { return }
        begun = true
        if let d = try? Data(contentsOf: Self.file), let k = try? JSONDecoder().decode(Kept.self, from: d) { kept = k; set = Set(k.names) }
        if let d = try? Data(contentsOf: Self.theirFile), let t = try? JSONDecoder().decode([String: Theirs].self, from: d) { theirs = t }
    }
    func has(_ account: String, _ song: String) -> Bool { set.contains(account + "/" + song) }
    func forget(_ account: String) {
        guard kept.names.contains(where: { $0.hasPrefix(account + "/") }) || theirs[account] != nil else { return }
        kept.names.removeAll { $0.hasPrefix(account + "/") }; set = Set(kept.names); theirs[account] = nil
        save(); saveTheirs()
    }
    private func saveTheirs() { let t = theirs; Self.files.async { try? JSONEncoder().encode(t).write(to: Self.theirFile, options: .atomic) } }

    /// The songs still to be fetched, as many as may be just now.
    func jobs(but others: Set<Keeper.Job>) -> [Keeper.Job] {
        guard on, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return [] }
        let desk = StreamDesk.shared, day = Int(Date.now.timeIntervalSince1970 / 86_400), q = Streams.shared.keptQuality
        var left = plugged() ? Int64.max : Self.onBattery - (kept.day == day ? kept.fetched : 0), out: [Keeper.Job] = []
        for k in kept.names {
            guard let (a, s) = Self.parts(k), !desk.store.isKept(a, s), let song = desk.song(a, s) else { continue }
            let j = Keeper.Job(account: a, song: s)
            guard !others.contains(j) else { continue }
            left -= desk.store.has(a, s) ? 0 : Keeper.size(song, q)
            if left < 0 { break }
            out.append(j)
        }
        return out
    }
    /// One of its songs has come, or cannot be had. False: it was none of these.
    func came(_ j: Keeper.Job, _ ok: Bool) -> Bool {
        guard has(j.account, j.song), !Streams.shared.isKept(j.account, j.song) else { return false }
        guard ok else { return true }
        let day = Int(Date.now.timeIntervalSince1970 / 86_400)
        if kept.day != day { kept.day = day; kept.fetched = 0 }
        kept.fetched += StreamDesk.shared.store.size(j.account, j.song); save()
        if stock.size > Int64(room) << 30 { soon() }                        // they are larger than was thought
        return true
    }

    private func soon() { wait?.cancel(); wait = Task { try? await Task.sleep(for: .seconds(0.8)); if !Task.isCancelled { think(now: true) } } }

    /// Whether other songs are likely now. The app may ask as often as it likes; it is looked at every three hours, or `now`.
    func think(now: Bool = false) {
        guard on, begun, let past, !Streams.shared.isEmpty else { return }
        let up = ProcessInfo.processInfo.systemUptime
        guard now || up - thought > 3 * 3600 else { Streams.shared.keepUp(); return }
        guard !busy else { again = again || now; return }
        busy = true; thought = up
        Task {
            await ask()
            if let past = await past(), on {
                let heard = theirs.mapValues(\.songs), quality = Streams.shared.keptQuality, old = set, most = Int64(room) << 30, away = Set(Streams.shared.servers.filter(\.isAway).map(\.id))
                let (names, plan) = await Task.detached(priority: .utility) { Self.plan(past, heard, quality, old, most, away) }.value
                if on { take(names, plan) }
            }
            busy = false
            if again { again = false; think(now: true) }
        }
    }
    /// What the servers have counted, once a day.
    private func ask() async {
        let now = Date.now.timeIntervalSince1970
        for s in Streams.shared.servers where !s.isAway && now - (theirs[s.id]?.at ?? 0) > 20 * 3600 {
            guard let service = StreamDesk.shared.service(s.id), let h = try? await service.heard() else { continue }
            guard Streams.shared.server(s.id) != nil else { continue }
            theirs[s.id] = Theirs(at: now, songs: h); saveTheirs()
        }
    }

    nonisolated static func plan(_ past: Past, _ theirs: [String: [RemoteHeard]], _ quality: Quality, _ old: Set<String>, _ most: Int64, _ away: Set<String>, now: Double = Date.now.timeIntervalSince1970) -> ([String], Habits.Plan) {
        let desk = StreamDesk.shared, store = desk.store
        var ids: [String: Int] = [:], artists: [String: Int] = [:], at: [String: Int] = [:], songs: [Habits.Song] = [], names: [String] = [], here: Int64 = 0
        songs.reserveCapacity(past.songs.count); names.reserveCapacity(past.songs.count)
        for (i, p) in past.songs.enumerated() {
            let album = ids[p.album] ?? ids.count; ids[p.album] = album
            let artist = artists[p.artist] ?? artists.count; artists[p.artist] = artist
            // Of several copies the one that is here, else one whose server is there.
            let all = p.url.map { desk.all($0).compactMap(StreamDesk.parts) } ?? []
            for c in all { at[c.account + "/" + c.song] = i }
            let c = all.first { old.contains($0.account + "/" + $0.song) } ?? all.first { store.has($0.account, $0.song) } ?? all.first { !away.contains($0.account) } ?? all.first
            guard let c, let song = desk.song(c.account, c.song) else { names.append(""); songs.append(.init("", album: album, artist: artist, size: 0, loved: p.loved, added: p.added, own: true)); continue }
            let name = c.account + "/" + c.song, was = old.contains(name), size = store.size(c.account, c.song)
            // What is to stay because someone said so is no business of ours.
            let byHand = !was && store.isKept(c.account, c.song)
            if was { here += size }
            names.append(name); songs.append(.init(name, album: album, artist: artist, size: size > 0 ? size : Keeper.size(song, quality), loved: p.loved, added: p.added, own: byHand, here: was))
        }
        // What was played elsewhere. A server counts what was played here too: only what goes beyond that is added.
        var plays = past.plays, mine: [Int: (n: Int, first: Double, last: Double)] = [:]
        for p in plays where p.weight > 0 { let m = mine[p.song] ?? (0, p.at, p.at); mine[p.song] = (m.n + 1, min(m.first, p.at), max(m.last, p.at)) }
        for (account, all) in theirs { for h in all where h.last > 0 && h.last < now + 86_400 {
            guard let i = at[account + "/" + h.song] else { continue }
            let m = mine[i], more = min(8, h.count - (m?.n ?? 0))
            guard more > 0 else { continue }
            let last = m.map { abs($0.last - h.last) < 1200 ? $0.first - 3 * 86_400 : h.last } ?? h.last
            for k in 0..<more { plays.append(.init(i, at: last - Double(5 * k * k) * 86_400, .sum)) }          // when the earlier ones were it does not say: further and further apart
        } }
        plays.sort { $0.at < $1.at }
        // The device itself is to have two gigabytes left.
        let free = (try? StreamPlaces.data.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity).map(Int64.init) ?? .max / 2
        let plan = Habits.plan(songs, plays, room: max(0, min(most, free + here - 2 << 30)), now: now)
        return (plan.known.enough ? plan.songs.map { names[$0] } : [], plan)
    }
    /// These from now on.
    private func take(_ names: [String], _ plan: Habits.Plan) {
        let new = Set(names), gone = set.subtracting(new)
        kept.names = names; kept.known = on ? plan.known : kept.known; kept.albums = plan.whole.count; set = new
        save()
        let leave = gone.compactMap(Self.parts).filter { !Streams.shared.isKept($0.0, $0.1) }
        if !leave.isEmpty { Task { await Task.detached(priority: .utility) { for (a, s) in leave { StreamDesk.shared.store.keep(a, s, false) } }.value; Streams.shared.forgotten() } }
        log.info("smart: \(names.count) songs, \(gone.count) no longer, \(plan.known.plays) plays on \(plan.known.days) days")
        Streams.shared.keepUp()
    }
}
