// SongStore — the songs of the servers that are on this device.
//
//   Caches/Songs/<account>/<song>[~320].flac      heard lately: the system may take it, and we do when it grows too large
//   Caches/Songs/<account>/<song>[~320].part/.map  still coming: its bytes where they belong, and which of them are there
//   Application Support/Cadence/Songs/<account>/…  kept on purpose: stays until it is let go
//
// Which there are is known from the folders themselves, read once. A complete song is a file like any other.

import Foundation
import os

final class SongStore: Sendable {
    struct Name: Hashable, Sendable {
        var account: String, song: String, quality = Quality.original
        /// Safe as a file's name, whatever the server uses for ids.
        var file: String { SongStore.safe(song) + (quality == .original ? "" : "~\(quality.rawValue)") }
    }
    private struct Entry { var url: URL, size: Int64, used: Double, kept: Bool }
    private struct State { var whole: [Name: Entry] = [:], busy: [Name: Int] = [:] }
    private let state = OSAllocatedUnfairLock(initialState: State())
    let passing: URL, lasting: URL

    init(passing p: URL, lasting l: URL) {
        passing = p; lasting = l
        for d in [p, l] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        var l = l, v = URLResourceValues(); v.isExcludedFromBackup = true; try? l.setResourceValues(v)          // it can all be had again
        var found: [Name: Entry] = [:]
        for (root, kept) in [(p, false), (l, true)] {
            for dir in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
                let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
                for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))) ?? [] where !["part", "map"].contains(f.pathExtension) {
                    guard let n = Self.name(dir.lastPathComponent, f), let r = try? f.resourceValues(forKeys: keys) else { continue }
                    if found[n]?.kept == true { continue }
                    found[n] = Entry(url: f, size: Int64(r.fileSize ?? 0), used: r.contentModificationDate?.timeIntervalSince1970 ?? 0, kept: kept)
                }
            }
        }
        state.withLock { [found] in $0.whole = found }
    }

    static func safe(_ s: String) -> String {
        s.utf8.map { b in (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b) || b == 45 ? String(UnicodeScalar(b)) : "_" + String(format: "%02x", b) }.joined()
    }
    private static func name(_ account: String, _ f: URL) -> Name? {
        let p = f.deletingPathExtension().lastPathComponent.split(separator: "~", maxSplits: 1).map(String.init)
        guard let first = p.first else { return nil }
        var bytes: [UInt8] = [], i = first.utf8.makeIterator()
        while let b = i.next() {
            if b != 95 { bytes.append(b); continue }
            guard let x = i.next(), let y = i.next(), let v = UInt8(String(decoding: [x, y], as: UTF8.self), radix: 16) else { return nil }
            bytes.append(v)
        }
        return Name(account: account, song: String(decoding: bytes, as: UTF8.self), quality: p.count > 1 ? Int(p[1]).flatMap(Quality.init) ?? .original : .original)
    }

    // ---------- What is there ----------

    /// The best there is of a song.
    func whole(_ account: String, _ song: String) -> (url: URL, quality: Quality)? {
        state.withLock { s in for q in Quality.allCases { if let e = s.whole[Name(account: account, song: song, quality: q)] { return (e.url, q) } }; return nil }
    }
    func whole(_ n: Name) -> URL? { state.withLock { $0.whole[n]?.url } }
    func has(_ account: String, _ song: String) -> Bool { whole(account, song) != nil }
    func isKept(_ account: String, _ song: String) -> Bool { state.withLock { s in Quality.allCases.contains { s.whole[Name(account: account, song: song, quality: $0)]?.kept == true } } }
    /// How much room the best copy takes; 0: there is none.
    func size(_ account: String, _ song: String) -> Int64 { state.withLock { s in for q in Quality.allCases { if let e = s.whole[Name(account: account, song: song, quality: q)] { return e.size } }; return 0 } }
    /// All that is there to stay.
    var kept: [(account: String, song: String)] { state.withLock { $0.whole.filter(\.value.kept).map { ($0.key.account, $0.key.song) } } }
    /// Every song that is there, by account.
    func all(_ account: String) -> Set<String> { state.withLock { Set($0.whole.keys.filter { $0.account == account }.map(\.song)) } }
    /// How much room they take: what is kept on purpose, and the rest.
    var room: (kept: Int64, passing: Int64) { state.withLock { $0.whole.values.reduce(into: (0, 0)) { r, e in if e.kept { r.0 += e.size } else { r.1 += e.size } } } }

    // ---------- Coming and going ----------

    func place(_ n: Name, kept: Bool = false) -> URL {
        let d = (kept ? lasting : passing).appending(path: Self.safe(n.account), directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appending(path: n.file)
    }
    /// A song is complete: it gets its proper ending, and counts from now on.
    @discardableResult func landed(_ n: Name, from part: URL, kind: String, kept: Bool = false) -> URL? {
        let to = place(n, kept: kept).appendingPathExtension(kind)
        try? FileManager.default.removeItem(at: to)
        do { try FileManager.default.moveItem(at: part, to: to) } catch { log.error("song store: \(error.localizedDescription)"); return nil }
        let size = (try? to.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let old = state.withLock { s -> Entry? in let o = s.whole[n]; if !kept, let o, o.kept, o.url != to { return o }; s.whole[n] = Entry(url: to, size: size, used: Date.now.timeIntervalSince1970, kept: kept || o?.kept == true && o?.url == to); return o }
        // It was heard and fetched to stay at the same time, and the one that stays was first: that one counts.
        if !kept, let old, old.kept, old.url != to { try? FileManager.default.removeItem(at: to); return old.url }
        if let old, old.url != to { try? FileManager.default.removeItem(at: old.url) }
        return to
    }
    /// It is of no use here, whether it is all there or not.
    func drop(_ n: Name) {
        let e = state.withLock { s in defer { s.whole[n] = nil }; return s.whole[n] }
        let part = place(n)
        away((e.map { [$0.url] } ?? []) + [part.appendingPathExtension("part"), part.appendingPathExtension("map")])
    }
    /// Heard just now: it goes last.
    func used(_ n: Name) {
        let now = Date.now
        guard let e = state.withLock({ s in s.whole[n]?.used = now.timeIntervalSince1970; return s.whole[n] }) else { return }
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: e.url.path(percentEncoded: false))
    }
    /// Kept on purpose, or no longer.
    func keep(_ account: String, _ song: String, _ on: Bool) {
        for q in Quality.allCases {
            let n = Name(account: account, song: song, quality: q)
            guard let e = state.withLock({ $0.whole[n] }), e.kept != on else { continue }
            let to = place(n, kept: on).appendingPathExtension(e.url.pathExtension)
            try? FileManager.default.removeItem(at: to)
            guard (try? FileManager.default.moveItem(at: e.url, to: to)) != nil else { continue }
            state.withLock { $0.whole[n] = Entry(url: to, size: e.size, used: e.used, kept: on) }
        }
    }
    /// The songs being played or read just now are not to be taken away.
    func hold(_ n: Name, _ on: Bool) { state.withLock { let k = ($0.busy[n] ?? 0) + (on ? 1 : -1); $0.busy[n] = k > 0 ? k : nil } }

    /// Songs that were begun, not finished, and that nobody is at: they take room as well.
    private func pieces() -> [(files: [URL], size: Int64, used: Double)] {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .contentModificationDateKey], fm = FileManager.default
        var out: [(files: [URL], size: Int64, used: Double)] = []
        for dir in (try? fm.contentsOfDirectory(at: passing, includingPropertiesForKeys: nil)) ?? [] {
            for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))) ?? [] where f.pathExtension == "part" {
                guard let n = Self.name(dir.lastPathComponent, f), state.withLock({ $0.busy[n] }) == nil, let r = try? f.resourceValues(forKeys: keys) else { continue }
                out.append(([f, f.deletingPathExtension().appendingPathExtension("map")], Int64(r.totalFileAllocatedSize ?? 0), r.contentModificationDate?.timeIntervalSince1970 ?? 0))
            }
        }
        return out
    }
    private func away(_ urls: [URL]) { for u in urls { try? FileManager.default.removeItem(at: u) } }

    /// Down to so many bytes, the ones not heard for longest first. What is kept on purpose does not count and does not go.
    func shrink(to most: Int64, but near: [(account: String, song: String)] = []) {
        // What was begun gets an eighth of the room, and goes after two weeks in any case.
        let old = Date.now.timeIntervalSince1970 - 14 * 86_400
        var begun: Int64 = 0
        for p in pieces().sorted(by: { $0.used > $1.used }) { if p.used < old || begun + p.size > max(0, most / 8) { away(p.files) } else { begun += p.size } }
        let free = (try? passing.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity).map(Int64.init) ?? .max
        let out = state.withLock { [begun] s -> [URL] in
            var sum = s.whole.values.reduce(begun) { $0 + ($1.kept ? 0 : $1.size) }, out: [URL] = []
            let goal = max(0, min(most, sum - max(0, (1 << 30) - free)))                  // the device is to have a gigabyte left
            guard sum > goal else { return [] }
            for (n, e) in s.whole.filter({ e in !e.value.kept && s.busy[e.key] == nil && !near.contains { $0.account == e.key.account && $0.song == e.key.song } }).sorted(by: { $0.value.used < $1.value.used }) {
                if sum <= goal { break }
                sum -= e.size; s.whole[n] = nil; out.append(e.url)
            }
            return out
        }
        away(out)
    }
    /// All that was only passing through.
    func clear() {
        let out = state.withLock { s in let o = s.whole.filter { !$0.value.kept && s.busy[$0.key] == nil }; for n in o.keys { s.whole[n] = nil }; return o.values.map(\.url) }
        away(out + pieces().flatMap(\.files))
    }
    /// Nothing stays of servers that are not there any more: the app may have been closed in the middle of signing out.
    func tidy(_ accounts: Set<String>) {
        let there = Set(accounts.map(Self.safe))
        for r in [passing, lasting] { for d in (try? FileManager.default.contentsOfDirectory(at: r, includingPropertiesForKeys: nil)) ?? [] where d.hasDirectoryPath && !there.contains(d.lastPathComponent) { try? FileManager.default.removeItem(at: d) } }
        state.withLock { s in s.whole = s.whole.filter { accounts.contains($0.key.account) } }
    }
    /// The server was signed out of: nothing of it stays.
    func forget(_ account: String) {
        state.withLock { s in s.whole = s.whole.filter { $0.key.account != account } }
        for r in [passing, lasting] { try? FileManager.default.removeItem(at: r.appending(path: Self.safe(account))) }
    }
}
