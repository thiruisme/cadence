// StreamCovers — the servers' covers, in two sizes: one for lists and one for the player. Kept on the device, so that the library looks the same without a network.

import Foundation

actor StreamCovers {
    static let shared = StreamCovers()
    private var running: [String: Task<Data?, Never>] = [:], failed: [String: Double] = [:]
    private let root = StreamPlaces.caches.appending(path: "Covers")
    static let small = 400, large = 1200

    private func file(_ account: String, _ cover: String, _ px: Int) -> URL { root.appending(path: SongStore.safe(account)).appending(path: "\(SongStore.safe(cover))-\(px).img") }

    /// The picture as it came, at least so large if it can be had; smaller where there is nothing better on the device and no way to the server.
    func data(_ account: String, _ cover: String, px: Int) async -> Data? {
        let size = px <= Self.small ? Self.small : Self.large, f = file(account, cover, size)
        if let d = try? Data(contentsOf: f, options: .mappedIfSafe) { return d }
        let other = file(account, cover, size == Self.small ? Self.large : Self.small)
        if size == Self.small, let d = try? Data(contentsOf: other, options: .mappedIfSafe) { return d }
        let key = f.path
        if let t = running[key] { return await t.value }
        if let at = failed[key], Date.now.timeIntervalSince1970 - at < 60 { return try? Data(contentsOf: other) }
        let t = Task { () -> Data? in
            guard let s = StreamDesk.shared.service(account), let r = s.cover(cover, px: size), let (d, a) = try? await s.wire.data(r), d.count > 60, a.mimeType?.hasPrefix("image") != false else { return nil }
            try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: f, options: .atomic)
            return d
        }
        running[key] = t
        let d = await t.value
        running[key] = nil
        if d == nil { failed[key] = Date.now.timeIntervalSince1970 } else { failed[key] = nil }
        return d ?? (try? Data(contentsOf: other))
    }
    /// It could not be had, and that is no longer a reason not to ask.
    func again() { failed = [:] }
    /// The pictures of these covers stay, and no others.
    func keep(_ account: String, _ covers: Set<String>) {
        let dir = root.appending(path: SongStore.safe(account)), names = Set(covers.flatMap { c in [Self.small, Self.large].map { "\(SongStore.safe(c))-\($0).img" } })
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where !names.contains(f.lastPathComponent) { try? FileManager.default.removeItem(at: f) }
    }
    func forget(_ account: String) { try? FileManager.default.removeItem(at: root.appending(path: SongStore.safe(account))) }
}

/// The words of songs, kept as they came. An empty file: the server was asked, and has none.
enum StreamWords {
    private static func file(_ a: String, _ s: String) -> URL { StreamPlaces.caches.appending(path: "Words").appending(path: SongStore.safe(a)).appending(path: SongStore.safe(s) + ".lrc") }
    static func of(_ account: String, _ song: String) async -> String? {
        let f = file(account, song)
        if let d = try? Data(contentsOf: f), !d.isEmpty || (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map({ $0.timeIntervalSinceNow > -7 * 86_400 }) == true { return d.isEmpty ? nil : String(decoding: d, as: UTF8.self) }
        guard let s = StreamDesk.shared.service(account) else { return nil }
        do {
            let w = try await s.words(song) ?? ""
            try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(w.utf8).write(to: f, options: .atomic)
            return w.isEmpty ? nil : w
        } catch { return nil }
    }
    static func forget(_ account: String) { try? FileManager.default.removeItem(at: StreamPlaces.caches.appending(path: "Words").appending(path: SongStore.safe(account))) }
}
