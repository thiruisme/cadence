// Streams — the servers as the app sees them: signing in and out, what each has, whether it can be reached, and what the listener does with it.
//
// What is done to a favourite or a playlist is shown at once and told to the server when it can be: it waits in `outbox.json` until then.
// Everything a server has is on this device as a list, so that looking through it needs no network; the list is brought up to date
// when the app comes to the front, when the network comes back, and when someone asks.

import CryptoKit
import Foundation
import Network
import Observation

/// One server someone has signed in to.
@MainActor @Observable
final class Server: Identifiable {
    /// strange: its certificate is another one now. unsure: something answers at this address, over an open line, and does not show that it is this server.
    /// open: it is this server, but the line to it leaves this house and is not encrypted, and nobody has said yet that it may be used in this network.
    enum Mood: Equatable { case fine, looking(Double), away, refused, strange(Data), unsure(URL), open(URL)
        /// The listener is asked something, and nothing goes out before the answer.
        var isUnsure: Bool { switch self { case .unsure, .open: true; default: false } }
    }
    nonisolated let id: String
    fileprivate(set) var account: Account
    fileprivate(set) var mood = Mood.fine { didSet { StreamDesk.shared.set(id, away: isAway); if mood != oldValue { Streams.shared.moved?() } } }
    /// Nothing can be had from it now.
    var isAway: Bool { switch mood { case .fine, .looking: false; default: true } }
    fileprivate(set) var songs = 0
    fileprivate(set) var albums = 0
    @ObservationIgnored fileprivate(set) var catalogue = Catalogue()
    @ObservationIgnored fileprivate var busy = false
    @ObservationIgnored fileprivate var again = false
    @ObservationIgnored fileprivate var asked = 0.0
    @ObservationIgnored fileprivate var doubt = false
    @ObservationIgnored fileprivate var turn = 0                  // goes up with whatever is done to the catalogue here
    @ObservationIgnored fileprivate var told = 0                  // goes up with whatever the server was told
    @ObservationIgnored fileprivate var misses = 0                // how often in a row it was not to be reached
    @ObservationIgnored fileprivate var later: Task<Void, Never>?
    @ObservationIgnored fileprivate var choosing: (path: String, task: Task<Void, Never>)?
    @ObservationIgnored fileprivate var round = 0                 // how often its addresses were looked at: only the last one counts
    @ObservationIgnored fileprivate var allowed: (path: String, url: URL)?
    @ObservationIgnored fileprivate var opened: (path: String, url: URL)?
    @ObservationIgnored fileprivate var askedIn = ""
    @ObservationIgnored fileprivate var settled: (path: String, url: URL)?          // where it was last seen
    @ObservationIgnored fileprivate var learnt = false
    fileprivate init(_ a: Account) { id = a.id; account = a }
    /// For the checks: what it is known by is something else.
    func forget(marks m: [Mark]) { account.marks = m }
    /// As it would be found now: for signing in once more.
    var found: Found { Found(kind: account.kind, url: StreamDesk.shared.service(id)?.wire.base ?? account.addresses[0], name: account.server, version: "", serverID: account.serverID, trusted: account.trusted) }
}

@MainActor @Observable
final class Streams {
    static let shared = Streams()
    private(set) var servers: [Server] = []
    private(set) var way = StreamDesk.Way.free
    /// Goes up when a song has come to stay, or one that was here is gone: whoever shows what is on the device looks again.
    private(set) var arrivals = 0
    /// Songs still to come that are to stay.
    private(set) var toCome = 0
    /// Called when what the servers have is not what it was. `lists`: only favourites or playlists.
    @ObservationIgnored var changed: (@MainActor (_ lists: Bool) -> Void)?
    /// Called for the songs that are on their way to the player.
    @ObservationIgnored var news: (@MainActor (URL, StreamFile.News) -> Void)?
    /// Called when a server, or the way to all of them, has come or gone.
    @ObservationIgnored var moved: (@MainActor () -> Void)?
    @ObservationIgnored private var started = false
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var path = ""
    @ObservationIgnored private var outbox: [Letter] = []
    @ObservationIgnored private var sending: Set<String> = []
    private struct Letter: Codable, Equatable { var account: String, deed: Deed, tries = 0 }
    private struct Kept: Codable { var songs: [String] = [], lists: Set<String> = [] }           // "account/song", in the order they were asked for
    @ObservationIgnored private var kept = Kept()
    @ObservationIgnored private var keptSet: Set<String> = []
    nonisolated private static let files = DispatchQueue(label: "cadence.streams", qos: .utility)

    var isEmpty: Bool { servers.isEmpty }
    func server(_ id: String) -> Server? { servers.first { $0.id == id } }

    // ---------- Settings ----------

    private static func setting(_ k: String, _ d: Int) -> Int { UserDefaults.standard.object(forKey: k) as? Int ?? d }
    var quality = Quality(rawValue: Streams.setting("streamFree", 0)) ?? .original { didSet { UserDefaults.standard.set(quality.rawValue, forKey: "streamFree"); wishes() } }
    var mobileQuality = Quality(rawValue: Streams.setting("streamMobile", 320)) ?? .high { didSet { UserDefaults.standard.set(mobileQuality.rawValue, forKey: "streamMobile"); wishes() } }
    var keptQuality = Quality(rawValue: Streams.setting("streamKept", 0)) ?? .original { didSet { UserDefaults.standard.set(keptQuality.rawValue, forKey: "streamKept"); wishes(); Smart.shared.think(now: true) } }
    var keepOnMobile = UserDefaults.standard.bool(forKey: "streamKeepMobile") { didSet { UserDefaults.standard.set(keepOnMobile, forKey: "streamKeepMobile"); wishes(); keepUp() } }
    /// Gigabytes for songs heard lately; 0: as many as there is room for.
    var room = Streams.setting("streamRoom", 4) { didSet { UserDefaults.standard.set(room, forKey: "streamRoom"); wishes() } }
    /// The next five songs and the last five that were heard are fetched whole.
    var wide = StreamDesk.Wide(rawValue: Streams.setting("streamWide", 0)) ?? .off { didSet { UserDefaults.standard.set(wide.rawValue, forKey: "streamWide"); wishes() } }
    private func wishes() {
        StreamDesk.shared.set(StreamDesk.Wishes(free: quality, mobile: mobileQuality, room: room == 0 ? .max : Int64(room) << 30, wide: wide))
        Keeper.shared.set(quality: keptQuality, mobile: keepOnMobile)
    }

    // ---------- Beginning ----------

    /// What was there the last time, with what has been done since. Off the main thread; for whoever builds the library.
    /// Nil: it cannot be read yet, and is to be asked for again later.
    nonisolated static func read() -> [(Account, Catalogue)]? {
        guard let all = Accounts.read() else { return nil }
        let deeds = letters()
        return all.map { a in
            let c = with(CatalogueFile.read(a.id) ?? Catalogue(), deeds.filter { $0.account == a.id }.map(\.deed))
            StreamDesk.shared.set(a.id, songs: c.songs)
            return (a, c)
        }
    }
    nonisolated private static func letters() -> [Letter] { (try? Data(contentsOf: outboxFile)).flatMap { try? JSONDecoder().decode(Lenient<Letter>.self, from: $0).all } ?? [] }

    /// `left`: what `read` gave.
    func start(_ left: [(Account, Catalogue)]) {
        guard !started else { return }
        started = true
        outbox = Self.letters()
        if let d = try? Data(contentsOf: Self.keptFile) { if let k = try? JSONDecoder().decode(Kept.self, from: d) { kept = k; keptSet = Set(k.songs) } else { sure = false } } else { sure = !FileManager.default.fileExists(atPath: Self.keptFile.path(percentEncoded: false)) }
        for (a, c) in left {
            let s = Server(a); s.catalogue = c; s.songs = c.songs.count
            servers.append(s); open(s)
            Task { s.albums = await Task.detached { Self.albums(c.songs) }.value }
        }
        wishes()
        // Songs of servers that are signed out of. What is asked is the list itself, not `left`: that may be empty because it could not be read.
        if let ids = Accounts.sure()?.union(servers.map(\.id)) { Task.detached(priority: .utility) { StreamDesk.shared.store.tidy(ids) } } else { log.error("servers: the list cannot be read, nothing is tidied") }
        StreamDesk.shared.onNews { u, n in Task { @MainActor in Streams.shared.heard(u, n) } }
        guard !servers.isEmpty else { return }
        begin()
    }
    #if TRIALS
    func trialServer() { let s = Server(Account(id: "pretendx", kind: "jellyfin", server: "Living room", user: "anna", addresses: [URL(string: "http://127.0.0.1:9")!])); s.songs = 1204; servers.append(s) }
    #endif
    @ObservationIgnored private var begun = false
    @ObservationIgnored private var sure = true                   // the list of what is to stay could be read
    /// The rest, which costs something, only once there is a server.
    private func begin() {
        guard !begun else { return }
        begun = true
        Keeper.shared.set(quality: keptQuality, mobile: keepOnMobile) { j, ok in Task { @MainActor in Streams.shared.kept(j, ok) } }
        nonisolated(unsafe) var last: NWPath?                     // only on the monitor's queue
        monitor.pathUpdateHandler = { p in
            let new = last != p; last = p
            let w: StreamDesk.Way = p.status != .satisfied ? .none : p.isExpensive || p.isConstrained ? .mobile : .free
            let spot = Self.spot(p), sparing = p.isConstrained
            let name = "\(w) " + spot + p.availableInterfaces.map(\.name).joined(separator: ",") + p.gateways.map { "\($0)" }.joined(separator: ",")
            Task { @MainActor in Streams.shared.met(w, name, Self.router(p.gateways), spot, new, sparing: sparing) }
        }
        monitor.start(queue: DispatchQueue(label: "cadence.way", qos: .utility))
        Smart.shared.begin()
        // What was to stay and is on no list any more, because the app was closed in the middle of it, only passes through.
        if sure { for k in StreamDesk.shared.store.kept where !isKept(k.account, k.song) && !Smart.shared.has(k.account, k.song) { StreamDesk.shared.store.keep(k.account, k.song, false) } }
        keepUp()
    }
    /// What tells one network from another: the router's own number in IPv6, which is made from its hardware. 192.168.1.1 is everybody's, and says nothing. Empty: it has none.
    nonisolated private static func router(_ g: [NWEndpoint]) -> String {
        g.compactMap { e -> String? in
            guard case .hostPort(.ipv6(let a), _) = e, a.isLinkLocal, a.rawValue.suffix(8).filter({ $0 != 0 }).count >= 5 else { return nil }
            return a.rawValue.map { String(format: "%02x", $0) }.joined()
        }.sorted().first ?? ""
    }
    /// The network as far as it can be told at all: its router, or else the router's address beside our own, as that of the router alone is the same in very many houses.
    nonisolated private static func spot(_ p: NWPath) -> String {
        guard p.status == .satisfied, let i = p.availableInterfaces.first else { return "" }
        if ["utun", "ipsec", "ppp", "tun"].contains(where: i.name.hasPrefix) { return tunnel }
        if i.type == .cellular { return "mobile" }
        let r = router(p.gateways); if !r.isEmpty { return r }
        var own: [String] = [], list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return "" }; defer { freeifaddrs(list) }
        var at = list
        while let a = at {
            if String(cString: a.pointee.ifa_name) == i.name, let to = a.pointee.ifa_addr, to.pointee.sa_family == UInt8(AF_INET) { own.append(to.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { String($0.pointee.sin_addr.s_addr) }) }
            at = a.pointee.ifa_next
        }
        let g = p.gateways.map { "\($0)" }.sorted().joined(separator: ",")
        return g.isEmpty || own.isEmpty ? "" : g + " " + own.sorted().joined(separator: ",")
    }
    /// Everything goes through a tunnel: whoever is near hears nothing of it.
    nonisolated static let tunnel = "tunnel"
    private func open(_ s: Server) {
        guard let k = Accounts.secret(s.id), let type = Services.of(s.account.kind) else { s.mood = .refused; return }
        let service = type.init(s.account, k), id = s.id
        service.wire.guarded { [weak wire = service.wire] in Task { @MainActor in if let s = Streams.shared.server(id), StreamDesk.shared.service(id)?.wire === wire { await Streams.shared.choose(s, quick: true) } else { wire?.settle(false) } } }
        StreamDesk.shared.set(s.id, service)
        s.choosing = nil                                      // a look that is under way is for the old line, and would leave this one waiting
    }

    // ---------- The way there ----------

    func met(_ w: StreamDesk.Way, _ name: String, _ where: String, _ at: String, _ new: Bool, sparing: Bool = false) {
        place = `where`; spot = at
        // Whatever comes after no network at all may be another one, even if it looks the same.
        if w == .none { for s in servers { if s.allowed?.path.isEmpty == false { s.allowed = nil }; if s.opened?.path.isEmpty == false { s.opened = nil } } }
        if new, !path.isEmpty { for s in servers { StreamDesk.shared.service(s.id)?.wire.doubt() }; Keeper.shared.callBack() }
        // The same where the app was closed in the meantime and starts in another one: the system has gone on with what was under way.
        let here = at.isEmpty ? "" : Self.sign(at, URL(string: "x:")!)
        if path.isEmpty, here.isEmpty || here != UserDefaults.standard.string(forKey: "streamSpot") { Keeper.shared.callBack() }
        if w != .none { UserDefaults.standard.set(here, forKey: "streamSpot") }
        guard name != path else { StreamDesk.shared.set(w, sparing: sparing); return }
        let first = path.isEmpty
        path = name
        for s in servers { if let a = s.allowed, a.path.isEmpty { allow(s, a.url); Accounts.write(servers.map(\.account)) } else if let o = s.opened, o.path.isEmpty { open(s, o.url); Accounts.write(servers.map(\.account)) } }          // signed in before anybody had said which network this is
        if way != w { way = w; moved?() }
        StreamDesk.shared.set(w, sparing: sparing)
        guard w != .none else { for s in servers { if let v = StreamDesk.shared.service(s.id)?.wire, v.base.scheme != "https" { s.round += 1; s.choosing = nil; v.settle(false) } }; return }
        Task { await StreamCovers.shared.again() }
        for s in servers { Task { await choose(s); if !first { StreamDesk.shared.again() }; if isThere(s) { refresh(s); send(s.id) } } }
        keepUp()
    }
    /// Which of its addresses is used: the first, in the order they were given, where the server answers and is ours. Where the line is not encrypted
    /// it has to show that in every network anew, as the same numbers are somebody else's there; nothing that opens it goes out before.
    /// `quick`: only the time has run out. If it still answers where it was, in the same network, nobody waits for its other addresses.
    private func choose(_ s: Server, quick: Bool = false) async {
        if let c = s.choosing, c.path == path { await c.task.value; return }
        let t = Task { await chosen(s, quick) }
        s.choosing = (path, t); await t.value
        if s.choosing?.task == t { s.choosing = nil }
    }
    private func chosen(_ s: Server, _ quick: Bool) async {
        guard let wire = StreamDesk.shared.service(s.id)?.wire else { return }
        s.round += 1
        guard s.account.addresses.count > 1 || wire.base.scheme != "https" else { wire.settle(true); return }
        let a = s.account, round = s.round, was = wire.isShut || s.mood.isUnsure
        await wire.hold()
        let free = Set(a.addresses.filter { mayOpen(s, $0) }), here = path
        let stay = quick ? s.settled.flatMap { $0.path == here ? a.addresses.firstIndex(of: $0.url) : nil } : nil
        typealias Look = (same: Same, far: Bool)
        @Sendable func good(_ k: Int, _ said: [Int: Look]) -> Bool { if let x = said[k], case .ours = x.same { !x.far || free.contains(a.addresses[k]) } else { false } }
        let said = await withTaskGroup(of: (Int, Look?).self) { g -> [Int: Look] in
            for (i, u) in a.addresses.enumerated() { g.addTask { (i, try? await Self.look(a, u)) } }
            var heard: Set<Int> = [], said: [Int: Look] = [:]
            for await (i, x) in g { heard.insert(i); said[i] = x; if let stay, good(stay, said) { g.cancelAll(); return [stay: said[stay]!] }; for k in a.addresses.indices { guard heard.contains(k) else { break }; if good(k, said) { g.cancelAll(); return said } } }
            return said
        }
        guard server(s.id) === s, s.round == round, StreamDesk.shared.service(s.id)?.wire === wire else { return }          // a later one settles it, or a new wire asks for itself
        let all = a.addresses.indices
        let doubtful = all.first { said[$0]?.same == .unsure }, open = all.first { if case .ours? = said[$0]?.same { !good($0, said) } else { false } }
        if let k = all.first(where: { good($0, said) }) ?? doubtful.flatMap({ allowed(s, a.addresses[$0]) ? $0 : nil }) {
            let u = a.addresses[k], other = wire.base != u
            if !a.marks.isEmpty { s.learnt = said[k]?.same == .ours(fresh: true) }          // what it is known by still holds, or is to be learnt again
            wire.settle(true, at: u); s.settled = (here, u)
            if s.mood.isUnsure { s.mood = .away }                               // until it has been asked
            if other { StreamDesk.shared.again(); Keeper.shared.moved(s.id, to: u) }
            if was { Task { await StreamCovers.shared.again() } }
            keepUp()
        } else if let k = open ?? doubtful {
            wire.settle(false); s.later?.cancel(); s.later = nil; s.askedIn = here; s.mood = open != nil ? .open(a.addresses[k]) : .unsure(a.addresses[k]); keepUp()
        } else if wire.base.scheme != "https" || s.mood.isUnsure {
            wire.settle(false); s.mood = .away; later(s); keepUp()
        } else { wire.settle(true) }                                            // nobody answers on an encrypted line: whoever waits hears of it himself
    }
    /// Whether the server of an account is at an address. Nothing that opens it is sent there. Throws if nobody answers.
    nonisolated static func same(_ a: Account, _ u: URL, trusted: Data? = nil) async throws -> Same { try await look(a, u, trusted: trusted).same }
    /// `far`: and whether others can read what goes there, as it goes over the internet in the open.
    nonisolated private static func look(_ a: Account, _ u: URL, trusted: Data? = nil) async throws -> (same: Same, far: Bool) {
        guard let type = Services.of(a.kind) else { return (.other, false) }
        let w = Wire(u, trusted: trusted ?? a.trusted, patience: 5); defer { w.close() }
        let x = try await type.same(w, a)
        // Of several encrypted addresses someone has given, one that has a proper certificate is the one that was meant.
        return (x == .unsure && u.scheme == "https" && a.addresses.contains(u) ? .ours(fresh: true) : x, u.scheme != "https" && w.far)
    }
    /// The router of the network we are in, where it can be told from others.
    @ObservationIgnored private var place = ""
    /// The network we are in, where it only has to be told as well as it can be.
    @ObservationIgnored private var spot = ""
    private func allowed(_ s: Server, _ u: URL) -> Bool { s.allowed.map { $0.path == path && $0.url == u } == true || s.account.marks.isEmpty && s.account.serverID.isEmpty && !place.isEmpty && s.account.known.contains(place + " " + u.absoluteString) }
    /// The listener says that it is theirs, here.
    private func allow(_ s: Server, _ u: URL) {
        s.allowed = (path, u)
        let k = place + " " + u.absoluteString
        if !place.isEmpty, !s.account.known.contains(k) { s.account.known = (s.account.known + [k]).suffix(20) }
        open(s, u)
    }
    /// An open line over the internet may be used in this network. Only what cannot be read back is written down of it.
    private func open(_ s: Server, _ u: URL) {
        s.opened = (path, u)
        let k = Self.sign(spot, u)
        if u.scheme != "https", !spot.isEmpty, !s.account.open.contains(k) { s.account.open = (s.account.open + [k]).suffix(40) }
    }
    private func mayOpen(_ s: Server, _ u: URL) -> Bool { u.scheme == "https" || spot == Self.tunnel || s.opened.map { $0.path == path && $0.url == u } == true || !spot.isEmpty && s.account.open.contains(Self.sign(spot, u)) }
    private static func sign(_ spot: String, _ u: URL) -> String { SHA256.hash(data: Data((spot + " " + u.absoluteString).utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() }
    /// The listener has been asked about the address of a server, and says yes: it is theirs, or its open line may be used here.
    func vouch(_ s: Server) {
        switch s.mood {
        case _ where s.askedIn != path: break                               // the question was about another network
        case .unsure(let u): allow(s, u); Accounts.write(servers.map(\.account))
        case .open(let u): open(s, u); Accounts.write(servers.map(\.account))
        default: return
        }
        Task { await find(s) }
    }
    /// Look where it is, and then what it has.
    private func find(_ s: Server) async { await choose(s); if isThere(s) { refresh(s, now: true) } }
    private func isThere(_ s: Server) -> Bool { !s.mood.isUnsure && StreamDesk.shared.service(s.id)?.wire.isShut != true }
    /// What it can be known by in another network, once it has been asked what it has.
    private func learn(_ s: Server) {
        guard !s.learnt, let service = StreamDesk.shared.service(s.id) else { return }
        s.learnt = true
        let songs = s.catalogue.songs
        Task {
            guard let m = await Task.detached(priority: .utility, operation: { await service.marks(songs) }).value else { s.learnt = false; return }
            guard server(s.id) === s else { return }
            if !m.isEmpty { s.allowed = nil }                                   // from now on it can show it itself, and nobody's word is needed
            guard s.account.marks != m else { return }
            s.account.marks = m; Accounts.write(servers.map(\.account))
        }
    }

    // ---------- What there is ----------

    nonisolated private static func albums(_ s: [RemoteSong]) -> Int { Set(s.map { $0.albumID.isEmpty ? $0.album + "\u{1f}" + $0.albumArtist : $0.albumID }).count }
    /// What the listener has done and the server does not know yet, done to what it says.
    nonisolated private static func with(_ c: Catalogue, _ deeds: [Deed]) -> Catalogue { deeds.reduce(into: c) { _ = apply($1, &$0) } }
    private func deeds(_ account: String) -> [Deed] { outbox.filter { $0.account == account }.map(\.deed) }
    /// Whether that made any difference.
    @discardableResult nonisolated private static func apply(_ d: Deed, _ c: inout Catalogue) -> Bool {
        func list(_ id: String, _ f: (inout RemoteList) -> Void) -> Bool {
            guard let i = c.lists.firstIndex(where: { $0.id == id }) else { return false }
            let was = c.lists[i]; f(&c.lists[i]); return c.lists[i] != was
        }
        switch d {
        case .love(let s, let on):
            guard c.loved.contains(s) != on else { return false }
            if on { c.loved.insert(s, at: 0) } else { c.loved.removeAll { $0 == s } }
            return true
        case .add(let s, let l): return list(l) { p in p.songs += s.filter { !p.songs.contains($0) } }
        case .remove(let s, let l): return list(l) { $0.songs.removeAll { s.contains($0) } }
        case .arrange(let s, let l): return list(l) { $0.songs = arranged($0.songs, s) }
        case .rename(let l, let n): return list(l) { $0.name = n }
        case .drop(let l): let n = c.lists.count; c.lists.removeAll { $0.id == l }; return c.lists.count != n
        case .began, .played: return false
        }
    }

    /// Everything is looked at again. `now`: someone has asked for it; else not more often than every few minutes.
    func refresh(now: Bool = false) { for s in servers { refresh(s, now: now) } }
    func refresh(_ s: Server, now: Bool = false) {
        let t = ProcessInfo.processInfo.systemUptime
        guard now || t - s.asked > 240 || s.mood == .away else { return }
        guard !s.busy else { s.again = s.again || now; return }
        if StreamDesk.shared.service(s.id) == nil { open(s) }                   // the Keychain may have been locked
        guard let service = StreamDesk.shared.service(s.id) else { return }
        if !isThere(s) { s.asked = t; Task { await find(s) }; return }          // it has not been found here yet
        s.busy = true; s.asked = t
        let old = s.catalogue.songs.isEmpty ? nil : s.catalogue, id = s.id
        if old == nil { s.mood = .looking(0) }
        let round = s.round
        Task {
            var mood = Server.Mood.fine, tries = 0
            do {
                var c: Catalogue, told: Int
                // What it was told while it was answering may be missing in the answer.
                repeat {
                    told = s.told; tries += 1
                    c = try await Task.detached(priority: .utility) { try await service.catalogue(old) { p in Task { @MainActor in if let s = Streams.shared.server(id), case .looking = s.mood { s.mood = .looking(p) } } } }.value
                } while s.told != told && tries < 4
                await settle(s, c)
            } catch let e as StreamError {
                mood = switch e { case .refused: .refused; case .unknown(let c, _): .strange(c); default: .away }
                log.info("server: \(String(describing: e), privacy: .public)")
            } catch { mood = .away }
            guard server(id) === s else { return }
            s.busy = false
            // The network has changed in the middle of it: whoever looks for the server there asks again.
            if mood == .away, !isThere(s) { if case .looking = s.mood { s.mood = .away }; return }
            if mood == .away, s.round != round { refresh(s, now: true); return }
            if mood == .fine { learn(s) }
            // A server that has been asked with wrong passwords says no to everybody for a while: it is asked once more before it is shown.
            if mood == .refused, !s.doubt { s.doubt = true; s.mood = .away; Task { try? await Task.sleep(for: .seconds(25)); refresh(s, now: true) }; return }
            s.doubt = false
            if s.mood != mood { s.mood = mood }
            if mood == .away { later(s) } else { s.misses = 0; s.later?.cancel(); s.later = nil }
            if s.again { s.again = false; refresh(s, now: true) }
        }
    }
    /// It was not to be reached: once more after a while, after a longer one each time. A server that was switched off is found again like that.
    private func later(_ s: Server) {
        s.later?.cancel()
        let wait = min(300, 2 * pow(2, Double(min(s.misses, 8)))); s.misses += 1
        s.later = Task { try? await Task.sleep(for: .seconds(wait)); if !Task.isCancelled, server(s.id) === s { s.later = nil; await find(s) } }
    }
    /// The server has said what it has. All that takes long with a large library is done elsewhere, and the main thread only takes the result.
    private func settle(_ s: Server, _ c: Catalogue) async {
        struct News: Sendable { var new: Catalogue, songs: Bool, lists: Bool, asked: Bool, albums: Int, covers: Set<String> }
        let id = s.id
        while server(id) === s {
            let was = s.catalogue, turn = s.turn, deeds = deeds(id), first = s.songs == 0
            let n = await Task.detached(priority: .utility) {
                let new = Self.with(c, deeds), songs = new.songs != was.songs || first
                return News(new: new, songs: songs, lists: new.lists != was.lists || new.loved != was.loved, asked: new.asked != was.asked, albums: songs ? Self.albums(new.songs) : 0, covers: songs ? Set(new.songs.map(\.cover)) : [])
            }.value
            guard server(id) === s else { return }
            guard s.turn == turn else { continue }                               // something was done meanwhile: once more, with that
            s.catalogue = n.new
            if n.songs {
                s.songs = n.new.songs.count; s.albums = n.albums
                await Task.detached { StreamDesk.shared.set(id, songs: n.new.songs) }.value
                Task { await StreamCovers.shared.keep(id, n.covers) }
            }
            if n.songs || n.asked { Self.files.async { CatalogueFile.write(n.new, id) } } else if n.lists { Self.files.async { CatalogueFile.writeLists(n.new, id) } }
            if n.songs { changed?(false) } else if n.lists { changed?(true) }
            keepUp(); send(id)
            return
        }
    }

    // ---------- Signing in and out ----------

    /// Throws `refused` if the name or the password is wrong.
    func enter(_ f: Found, user: String, password: String) async throws {
        guard let type = Services.of(f.kind) else { throw StreamError.odd }
        let (a, k) = try await type.enter(f, user: user.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
        add(a, k)
    }
    /// A number to be typed in where one is signed in already, if this server knows such a thing.
    func ticket(_ f: Found) async -> Ticket? { await Services.of(f.kind)?.ticket(f) }
    /// Waits until it has been typed in; ends when the task is cancelled or the number is worth nothing any more.
    func enter(_ f: Found, _ t: Ticket) async throws {
        guard let type = Services.of(f.kind) else { throw StreamError.odd }
        while true {
            try await Task.sleep(for: .seconds(2))
            do { if let (a, k) = try await type.enter(f, t) { add(a, k); return } } catch let e as StreamError where e.passing { continue }
        }
    }
    private func add(_ a: Account, _ k: Secret) {
        var a = a
        // The same person at the same server again: a new key for the old door.
        if let s = servers.first(where: { $0.account.kind == a.kind && $0.account.user.lowercased() == a.user.lowercased() && (a.serverID.isEmpty ? $0.account.addresses.contains(a.addresses[0]) : $0.account.serverID == a.serverID) }) {
            a.id = s.id; a.addresses = a.addresses + s.account.addresses.filter { !a.addresses.contains($0) }
            Accounts.keep(k, a.id)
            a.marks = s.account.marks; a.known = s.account.known; a.open = s.account.open
            s.account = a; s.mood = .fine; allow(s, a.addresses[0])
            let old = StreamDesk.shared.service(s.id)?.wire; open(s); old?.close(); Accounts.write(servers.map(\.account)); refresh(s, now: true); send(s.id)
            return
        }
        a.id = String((0..<8).map { _ in "abcdefghijklmnopqrstuvwxyz".randomElement()! })
        Accounts.keep(k, a.id)
        let s = Server(a)
        servers.append(s); allow(s, a.addresses[0]); open(s); Accounts.write(servers.map(\.account))
        begin()
        refresh(s, now: true)
    }
    func trust(_ s: Server, _ certificate: Data) { s.account.trusted = certificate; Accounts.write(servers.map(\.account)); let old = StreamDesk.shared.service(s.id)?.wire; open(s); old?.close(); refresh(s, now: true) }
    /// Another way to the same server, for when one is away from home.
    /// `sure`: the first could not show that it is the same server, and the listener says that it is.
    func set(_ s: Server, addresses: [URL], sure: Bool = false) {
        guard !addresses.isEmpty else { return }
        for u in addresses where !s.account.addresses.contains(u) { open(s, u) }          // who adds it here means to use it here
        s.account.addresses = addresses; if sure { allow(s, addresses[0]) }
        Accounts.write(servers.map(\.account))
        s.choosing = nil
        let wire = StreamDesk.shared.service(s.id)?.wire
        if let wire, !addresses.contains(wire.base) { wire.base = addresses[0]; wire.doubt() }
        Task { await find(s) }
    }
    /// Nothing of it stays on this device.
    func leave(_ s: Server) {
        let id = s.id, service = StreamDesk.shared.service(id)
        s.later?.cancel()
        servers.removeAll { $0 === s }
        outbox.removeAll { $0.account == id }; saveOutbox()
        kept.songs.removeAll { $0.hasPrefix(id + "/") }; kept.lists = kept.lists.filter { !$0.hasPrefix(id + "/") }; keptSet = Set(kept.songs); saveKept(); Smart.shared.forget(id)
        Accounts.write(servers.map(\.account)); Accounts.drop(id)
        changed?(false)
        keepUp()
        StreamDesk.shared.forget(id); Self.files.async { CatalogueFile.drop(id) }; StreamWords.forget(id)
        Task {
            await StreamCovers.shared.forget(id)
            // Its key is made worthless there, if it is there, and if the line may be used: it would not be worth showing the key to everybody for that.
            if let w = service?.wire, w.base.scheme != "https" { let u = w.base; var ours = false; if let x = try? await Self.look(s.account, u), case .ours = x.same { ours = !x.far || mayOpen(s, u) }; w.settle(ours) }
            await service?.leave(); service?.wire.close()
        }
    }

    // ---------- What the listener does ----------

    nonisolated private static let outboxFile = StreamPlaces.data.appending(path: "outbox.json")
    private func saveOutbox() { let o = outbox; Self.files.async { try? JSONEncoder().encode(o).write(to: Self.outboxFile, options: .atomic) } }

    /// Shown at once, told when it can be.
    func did(_ d: Deed, _ account: String) {
        guard let s = server(account) else { return }
        if case .began = d { if way != .none, let v = StreamDesk.shared.service(account) { Task { try? await v.tell(d) } }; return }
        // To love and not to love the same song before the server has heard of either: only the last word counts.
        if case .love(let x, _) = d { outbox.removeAll { l in if l.account == account, case .love(x, _) = l.deed { !sending.contains(account) } else { false } } }
        outbox.append(Letter(account: account, deed: d)); saveOutbox()
        s.turn += 1
        if Self.apply(d, &s.catalogue) { let c = s.catalogue, id = s.id; Self.files.async { CatalogueFile.writeLists(c, id) }; changed?(true); keepUp() }
        send(account)
    }
    /// A new playlist on the server. It can only be made with a way to it.
    func make(_ name: String, _ songs: [String], _ account: String) async -> String? {
        guard let s = server(account), let v = StreamDesk.shared.service(account), let id = try? await v.make(name, songs) else { return nil }
        s.catalogue.lists.append(RemoteList(id: id, name: name, songs: songs)); s.turn += 1; s.told += 1          // what is being fetched just now may be older than this
        changed?(true)
        return id
    }
    private func send(_ account: String) {
        guard way != .none, !sending.contains(account), outbox.contains(where: { $0.account == account }), let v = StreamDesk.shared.service(account) else { return }
        sending.insert(account)
        Task {
            defer { sending.remove(account) }
            while let l = outbox.first(where: { $0.account == account }) {
                do { try await v.tell(l.deed) } catch let e as StreamError {
                    if e == .refused { return }               // whether the key is really worth nothing is found out when the server is next looked at
                    if e.passing {
                        // One that the server stumbles over every time must not hold up all the others for ever.
                        if e != .unreachable, let i = outbox.firstIndex(of: l) { outbox[i].tries += 1; if outbox[i].tries > 8 { outbox.remove(at: i) }; saveOutbox() }
                        if let s = server(account), s.later == nil { later(s) }
                        return
                    }
                    log.info("server will not have it: \(String(describing: e), privacy: .public)")
                } catch { return }
                if let i = outbox.firstIndex(of: l) { outbox.remove(at: i) }
                saveOutbox(); server(account)?.told += 1
            }
        }
    }

    // ---------- What stays on the device ----------

    nonisolated private static let keptFile = StreamPlaces.data.appending(path: "kept.json")
    private func saveKept() { let k = kept; Self.files.async { try? JSONEncoder().encode(k).write(to: Self.keptFile, options: .atomic) } }

    /// Wherever it is taken from: a song has several names if several servers have it.
    private func names(_ account: String, _ song: String) -> [String] { StreamDesk.shared.all(StreamDesk.url(account, song)).compactMap { StreamDesk.parts($0).map { $0.account + "/" + $0.song } } }
    /// Some of what was here to stay is no longer.
    func forgotten() { arrivals += 1; wishes() }
    /// What was heard lately and is still here is let go of.
    func forgetPassing() { Task { await Task.detached { StreamDesk.shared.store.clear() }.value; arrivals += 1 } }
    func isKept(_ account: String, _ song: String) -> Bool { !keptSet.isEmpty && names(account, song).contains(where: keptSet.contains) }
    /// A song that is to stay and is still on its way: how much of it has come. Nil: it is here, or nobody wants it, or it could not be had.
    func coming(_ account: String, _ song: String) -> Double? {
        let jobs = names(account, song).filter(keptSet.contains).map { $0.split(separator: "/", maxSplits: 1).map(String.init) }.filter { $0.count == 2 }.map { Keeper.Job(account: $0[0], song: $0[1]) }
        guard !jobs.isEmpty, !jobs.contains(where: { StreamDesk.shared.store.isKept($0.account, $0.song) }), !jobs.allSatisfy(Keeper.shared.isLost) else { return nil }
        return jobs.map(Keeper.shared.part).max()
    }
    func isKept(list: String, _ account: String) -> Bool { kept.lists.contains(account + "/" + list) }
    /// These songs are to be there without a network, or no longer.
    func keep(_ songs: [(account: String, song: String)], _ on: Bool) {
        if on { Keeper.shared.find(songs.map { .init(account: $0.account, song: $0.song) }); for s in songs where !isKept(s.account, s.song) { let n = s.account + "/" + s.song; kept.songs.append(n); keptSet.insert(n) } } else {
            let gone = Set(songs.flatMap { names($0.account, $0.song) })
            kept.songs.removeAll { gone.contains($0) }; keptSet.subtract(gone)
            for n in gone { let p = n.split(separator: "/", maxSplits: 1).map(String.init); if p.count == 2 { StreamDesk.shared.store.keep(p[0], p[1], false) } }
        }
        saveKept(); arrivals += 1
        keepUp()
    }
    /// A playlist with whatever will be put into it later.
    func keep(list: String, _ account: String, _ on: Bool) {
        if on { kept.lists.insert(account + "/" + list) } else { kept.lists.remove(account + "/" + list) }
        guard let l = server(account)?.catalogue.lists.first(where: { $0.id == list }) else { saveKept(); return }
        keep(l.songs.map { (account, $0) }, on)
    }
    func keepUp() {
        guard begun else { return }
        var more = false
        for l in kept.lists {
            let p = l.split(separator: "/", maxSplits: 1).map(String.init)
            guard p.count == 2, let list = server(p[0])?.catalogue.lists.first(where: { $0.id == p[1] }) else { continue }
            for s in list.songs where keptSet.insert(p[0] + "/" + s).inserted { kept.songs.append(p[0] + "/" + s); more = true }
        }
        if more { saveKept() }
        let store = StreamDesk.shared.store
        let jobs = kept.songs.compactMap { k -> Keeper.Job? in
            let p = k.split(separator: "/", maxSplits: 1).map(String.init)
            guard p.count == 2, !store.isKept(p[0], p[1]), StreamDesk.shared.song(p[0], p[1]) != nil, !Keeper.shared.isLost(.init(account: p[0], song: p[1])) else { return nil }
            return .init(account: p[0], song: p[1])
        }
        // After what was asked for, what is likely to be.
        let guesses = Smart.shared.jobs(but: Set(jobs))
        if toCome != jobs.count { toCome = jobs.count }
        // Nothing more is fetched from where the server is not, and what is under way is called back: a server's key may stand in the question.
        let shut = Set(servers.filter { StreamDesk.shared.service($0.id)?.wire.isShut == true || $0.mood == .refused }.map(\.id))
        Keeper.shared.want((jobs + guesses).filter { !shut.contains($0.account) && !Keeper.shared.isLost($0) }, easy: Set(guesses))
    }
    private func kept(_ j: Keeper.Job, _ ok: Bool) {
        if !ok, StreamDesk.shared.service(j.account)?.wire.isShut == true || server(j.account)?.mood == .refused { return }          // called back, and still to come
        if Smart.shared.came(j, ok) {} else if toCome > 0 { toCome -= 1 }
        if ok { arrivals += 1; news?(StreamDesk.url(j.account, j.song), .whole(StreamPlaces.data)) }
    }
    private func heard(_ u: URL, _ n: StreamFile.News) {
        if case .whole = n { arrivals += 1 }
        if case .failed(.refused) = n, let s = StreamDesk.parts(u).flatMap({ server($0.account) }), s.mood == .fine { refresh(s, now: true) }          // it is asked itself whether the key is worth nothing
        // Twice in a row or more it gave nothing. Is it there at all? If not, the songs are had from another that has them.
        if case .halting = n, let s = StreamDesk.parts(u).flatMap({ server($0.account) }), s.mood == .fine, ProcessInfo.processInfo.systemUptime - s.asked > 5 { refresh(s, now: true) }
        // A server that was thought to be away gives songs: it is there. Not while its answer is doubted, as some give songs to anyone.
        switch n { case .began, .whole: if let s = StreamDesk.parts(u).flatMap({ server($0.account) }), s.mood == .away, !s.doubt { s.mood = .fine; s.misses = 0; refresh(s, now: true) }; default: break }
        news?(u, n)
    }
    /// Someone wants to hear something: servers that were not to be reached a moment ago are looked for again now, not when their turn comes.
    func look() {
        guard StreamDesk.shared.way != .none else { return }
        let t = ProcessInfo.processInfo.systemUptime
        for s in servers where s.mood == .away && !s.busy && !s.doubt && t - s.asked > 2 { s.asked = t; s.later?.cancel(); s.later = nil; Task { await find(s) } }
    }
}
