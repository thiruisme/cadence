// Service — what the player asks of a music server, whichever kind it is.
//
//   Jellyfin ─┐
//   Navidrome ┴─► MusicService ─► Catalogue (what there is) ─► the library
//                              └► StreamFile (its bytes)    ─► the player
//
// Nothing above this line knows one kind of server from the other. A new kind is one file like Jellyfin.swift or Navidrome.swift and
// its name in `Services.all`: how it is found, how one signs in, and what is asked of it are all in that file. This folder has no
// interface in it and is the same on the phone and the Mac. Checks/streaming holds every kind to the same promises.

import Foundation

enum Services {
    static let all: [any MusicService.Type] = [Jellyfin.self, Navidrome.self]
    static func of(_ kind: String) -> (any MusicService.Type)? { all.first { $0.kind.id == kind } }
    static var ports: [Int] { all.map { $0.kind.port } }
}
struct ServiceKind: Sendable, Equatable { let id: String, name: String, port: Int }          // the id is written down with an account: it never changes

/// A server someone has signed in to. What opens it lies in the Keychain, not here.
struct Account: Codable, Sendable, Identifiable, Equatable {
    var id: String                       // eight letters of its own; the ids of its songs are only unique within it
    var kind: String
    var server: String                   // what the server calls itself, or its address
    var user: String
    var userID = "", serverID = ""       // where the server has such a thing
    var addresses: [URL]                 // the first that answers is used: at home one, elsewhere another
    var trusted: Data? = nil             // the certificate that was accepted by hand (SHA-256), where nobody vouches for it
    var marks: [Mark] = []               // by these it is known again, where it has no id
    var known: [String] = []             // the networks it was said to be ours in, for one that has neither
    var open: [String] = []              // the networks its open line over the internet may be used in
    var kindName: String { Services.of(kind)?.kind.name ?? kind }
}
/// Something only this server can give, and gives to anyone who asks in the right way: a picture, and what it looks like (SHA-256).
struct Mark: Codable, Sendable, Equatable { var path: String, size: String, print: Data }
/// Whether the server at an address is the one someone has signed in to, as far as it can show that without being told anything.
enum Same: Sendable, Equatable { case ours(fresh: Bool), unsure, other }          // fresh: what it is known by needs no renewing

extension Account {
    /// What an older version did not write is no reason to lose the server.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), kind: try c.decode(String.self, forKey: .kind), server: try c.decodeIfPresent(String.self, forKey: .server) ?? "",
                  user: try c.decodeIfPresent(String.self, forKey: .user) ?? "", userID: try c.decodeIfPresent(String.self, forKey: .userID) ?? "", serverID: try c.decodeIfPresent(String.self, forKey: .serverID) ?? "",
                  addresses: try c.decode([URL].self, forKey: .addresses), trusted: try c.decodeIfPresent(Data.self, forKey: .trusted),
                  marks: try c.decodeIfPresent([Mark].self, forKey: .marks) ?? [], known: try c.decodeIfPresent([String].self, forKey: .known) ?? [], open: try c.decodeIfPresent([String].self, forKey: .open) ?? [])
        if addresses.isEmpty { throw DecodingError.dataCorruptedError(forKey: .addresses, in: c, debugDescription: "none") }
    }
}

struct Secret: Codable, Sendable, Equatable { var token: String, salt = "" }

/// A song as the server describes it. A number that no song can have counts as not said, wherever it comes from: everything after this may calculate with them.
struct RemoteSong: Sendable, Equatable {
    static let largest: Int64 = 1 << 40, longest = 30 * 86_400.0          // a terabyte; a month
    var id: String
    var title = "", artist = "", album = "", albumArtist = "", albumID = ""
    var track = 0 { didSet { if !(0..<100_000).contains(track) { track = 0 } } }
    var disc = 0 { didSet { if !(0..<100_000).contains(disc) { disc = 0 } } }
    var year = 0 { didSet { if !(0..<100_000).contains(year) { year = 0 } } }
    var duration = 0.0 { didSet { if !(0...Self.longest).contains(duration) { duration = 0 } } }          // seconds
    var added = 0.0 { didSet { if !(0...1e11).contains(added) { added = 0 } } }                           // seconds since 1970
    var kind = ""                         // of file: "flac", "mp3", "m4a" …
    var size: Int64 = 0 { didSet { if !(0...Self.largest).contains(size) { size = 0 } } }                 // 0: not said
    var bitRate = 0 { didSet { if !(0..<1_000_000).contains(bitRate) { bitRate = 0 } } }                  // thousands of bits a second; 0: not said
    var cover = ""                        // what to ask for its cover by; changes with the picture
    var words = false                     // the server has its lyrics. False can also mean that it does not say
    var gain: Float?, peak: Float?        // decibels to bring it to -18 LUFS, if the server has measured it
}

struct RemoteList: Codable, Sendable, Equatable, Identifiable {
    var id: String, name: String
    var songs: [String] = []
    var fixed = false                     // someone else's, or made by a rule: it can only be looked at
}

/// Everything a server has for this listener.
struct Catalogue: Sendable, Equatable {
    var songs: [RemoteSong] = []
    var lists: [RemoteList] = []
    var loved: [String] = []              // the newest first, where the server says when
    var mark = ""                         // how the server told us apart from any earlier state
    var asked = 0.0                       // when all of it was last asked for, in seconds since 1970
}

/// In which quality a song comes.
enum Quality: Int, Codable, Sendable, CaseIterable {
    case original = 0, high = 320, medium = 192, low = 128
    var name: String { self == .original ? "Original" : "\(rawValue) kbps" }
}

enum StreamError: Error, Equatable, Sendable {
    case unreachable                      // no way to it now
    case refused                          // it does not know us, or no longer
    case gone                             // it does not have this
    case answer(Int)                      // it answered with an error
    case odd                              // not what was expected: another kind of server, or none
    case unknown(certificate: Data, host: String)          // nobody vouches for its certificate
    case elsewhere(Found)                 // the address leads to a server on another host, which nobody has said yes to

    /// Only the listener can say how it goes on.
    var asks: Bool { switch self { case .unknown, .elsewhere: true; default: false } }
    /// Trying again later can help.
    var passing: Bool {
        switch self { case .unreachable: true; case .answer(let c): c == 408 || c == 429 || c >= 500; default: false }
    }
}

/// Something the listener did that the server is to know. Kept until it has been told.
enum Deed: Codable, Sendable, Equatable {
    case love(String, Bool)
    case began(String)                                        // plays now; of no interest later
    case played(String, at: Double)                           // counts as heard; when it began
    case add([String], list: String)
    case remove([String], list: String)
    case arrange([String], list: String)
    case rename(list: String, String)
    case drop(list: String)
}

/// Where a server was found, and what it says of itself.
struct Found: Sendable, Equatable, Identifiable {
    var kind: String, url: URL, name: String, version: String, serverID = "", trusted: Data? = nil
    var id: String { serverID.isEmpty ? url.absoluteString : serverID }
    var kindName: String { Services.of(kind)?.kind.name ?? kind }
}
/// Signing in without a password: a number is shown here, and typed in where one is signed in already.
struct Ticket: Sendable, Equatable { var code: String, secret: String }

/// The bytes of a song, and how they come. `straight`: from the beginning only, because the server makes them as it goes. `free`: it gives them without our key as well.
struct SoundRequest: Sendable { var request: URLRequest, straight = false, free = false }

protocol MusicService: Sendable {
    static var kind: ServiceKind { get }
    /// Is it one of ours? Nil: something else answers there. Throws if nothing does.
    static func meet(_ wire: Wire) async throws -> Found?
    /// Is this the server of that account? Found out without anything that opens it. Throws if nobody answers.
    static func same(_ wire: Wire, _ account: Account) async throws -> Same
    /// What it can be known by again, for a kind that has no id. Nil: it cannot be asked now.
    func marks(_ songs: [RemoteSong]) async -> [Mark]?
    /// Throws `refused` if the name or the password is wrong. The id of the account is given later.
    static func enter(_ found: Found, user: String, password: String) async throws -> (Account, Secret)
    static func ticket(_ found: Found) async -> Ticket?
    /// Nil: the number has not been typed in yet.
    static func enter(_ found: Found, _ ticket: Ticket) async throws -> (Account, Secret)?
    init(_ account: Account, _ secret: Secret)

    var wire: Wire { get }
    /// All there is. `old` is what is known already: if nothing has changed since, that comes back without all of it being sent again. `tell`: how much of it has come, 0…1.
    func catalogue(_ old: Catalogue?, tell: @escaping @Sendable (Double) -> Void) async throws -> Catalogue
    /// The song as it is, or made smaller.
    func sound(_ song: RemoteSong, _ quality: Quality) -> SoundRequest
    func cover(_ cover: String, px: Int) -> URLRequest?
    /// As in an .lrc file, or without times. Nil: it has none.
    func words(_ song: String) async throws -> String?
    func tell(_ deed: Deed) async throws
    /// A new playlist. Returns its id.
    func make(_ name: String, _ songs: [String]) async throws -> String
    /// What was played there, on whatever device: the latest few hundred songs.
    func heard() async throws -> [RemoteHeard]
    /// The listener signs out: what opened the server is to be worth nothing any more.
    func leave() async
}
extension MusicService {
    static func same(_ wire: Wire, _ a: Account) async throws -> Same {
        guard let f = try await there(wire) else { return .other }
        // One that sends us on to the right one is not the right one.
        guard a.serverID.isEmpty || f.serverID == a.serverID else { return .other }
        return a.serverID.isEmpty || !Wire.same(f.url, wire.base) ? .unsure : .ours(fresh: true)
    }
    /// As `meet`, where something else that answers is no error.
    static func there(_ wire: Wire) async throws -> Found? {
        do { return try await meet(wire) } catch let e as StreamError { switch e { case .gone, .refused, .odd: return nil; case .answer(let c) where c < 500 && !e.passing: return nil; default: throw e } }
    }
    func marks(_ songs: [RemoteSong]) async -> [Mark]? { [] }
    static func ticket(_ found: Found) async -> Ticket? { nil }
    static func enter(_ found: Found, _ ticket: Ticket) async throws -> (Account, Secret)? { nil }
    func heard() async throws -> [RemoteHeard] { [] }
    func leave() async {}
}
struct RemoteHeard: Codable, Sendable, Equatable { var song: String, count: Int, last: Double }

// ---------- Small things for both ----------

/// "2026-12-31T19:47:15.4378203Z" to seconds since 1970. Both servers write it so, and thousands of them are read at a time.
func seconds(_ s: String?) -> Double {
    guard let s, s.utf8.count >= 19 else { return 0 }
    var n = [0, 0, 0, 0, 0, 0], at = 0
    for b in s.utf8.prefix(19) { if b >= 48, b <= 57 { n[at] = n[at] * 10 + Int(b) - 48; if n[at] > 99_999 { return 0 } } else { at += 1; if at > 5 { return 0 } } }
    guard at == 5, n[0] > 1900 else { return 0 }
    // Days since 1970, counted in years that begin in March.
    let y = n[1] <= 2 ? n[0] - 1 : n[0], m = (n[1] + 9) % 12, era = y / 400, yoe = y - era * 400
    let days = era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + (153 * m + 2) / 5 + n[2] - 1 - 719_468
    var zone = 0
    if let i = s.utf8.dropFirst(19).firstIndex(where: { $0 == 43 || $0 == 45 }) {          // "+05:30"
        let p = s[s.index(after: i)...].split(separator: ":").compactMap { Int($0) }
        if p.count == 2, p.allSatisfy({ (0..<100).contains($0) }) { zone = (p[0] * 60 + p[1]) * 60 * (s.utf8[i] == 45 ? -1 : 1) }
    }
    return Double(days * 86_400 + n[3] * 3600 + n[4] * 60 + n[5] - zone)
}
func stamp(_ t: Double) -> String { Date(timeIntervalSince1970: t).formatted(.iso8601) }

/// "[01:23.45]"
func clock(_ s: Double) -> String { let c = (0..<360_000).contains(s) ? Int((s * 100).rounded()) : 0; return String(format: "[%02d:%02d.%02d]", c / 6000, c / 100 % 60, c % 100) }

/// A list of which one entry nobody understands any more is not lost with all the others.
struct Lenient<T: Decodable>: Decodable {
    var all: [T] = []
    private struct Whatever: Decodable {}
    init(from d: Decoder) throws {
        var c = try d.unkeyedContainer()
        while !c.isAtEnd { if let x = try? c.decode(T.self) { all.append(x) } else { _ = try? c.decode(Whatever.self) } }
    }
}

extension Array {
    func pieces(_ n: Int) -> [ArraySlice<Element>] { stride(from: 0, to: count, by: n).map { self[$0..<Swift.min($0 + n, count)] } }
}
