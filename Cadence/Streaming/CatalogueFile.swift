// CatalogueFile — what a server has, written down, so that the library is there at once and without a network.
// One line a song: a library of fifty thousand is read in a moment, which no ready-made format did.

import Foundation

enum CatalogueFile {
    private static func url(_ id: String) -> URL { StreamPlaces.data.appending(path: "server-\(id).songs") }
    private static func more(_ id: String) -> URL { StreamPlaces.data.appending(path: "server-\(id).lists") }          // changes with every heart, and is small
    private struct Rest: Codable { var lists: [RemoteList], loved: [String], mark: String, asked: Double }
    private static let version = "cadence songs 1"

    static func write(_ c: Catalogue, _ id: String) {
        var out = Data(); out.reserveCapacity(c.songs.count * 220 + 1000)
        func line(_ f: [String]) {
            for (i, s) in f.enumerated() { if i > 0 { out.append(9) }; if s.utf8.contains(where: { $0 < 32 }) { out.append(contentsOf: s.utf8.map { $0 < 32 ? 32 : $0 }) } else { out.append(contentsOf: s.utf8) } }
            out.append(10)
        }
        line([version])
        for s in c.songs {
            line([s.id, s.title, s.artist, s.album, s.albumArtist, s.albumID, "\(s.track)", "\(s.disc)", "\(s.year)", "\(s.duration)", "\(Int(s.added))", s.kind, "\(s.size)", "\(s.bitRate)", s.cover, s.words ? "1" : "", s.gain.map { "\($0)" } ?? "", s.peak.map { "\($0)" } ?? ""])
        }
        do { try out.write(to: url(id), options: .atomic) } catch { log.error("catalogue: \(error.localizedDescription)"); return }
        writeLists(c, id)                                      // after the songs: if this is cut short in between, the old mark has them asked for again
    }
    static func writeLists(_ c: Catalogue, _ id: String) {
        do { try JSONEncoder().encode(Rest(lists: c.lists, loved: c.loved, mark: c.mark, asked: c.asked)).write(to: more(id), options: .atomic) } catch { log.error("catalogue: \(error.localizedDescription)") }
    }

    static func read(_ id: String) -> Catalogue? {
        guard let d = try? Data(contentsOf: url(id), options: .mappedIfSafe) else { return nil }
        return d.withUnsafeBytes { b -> Catalogue? in
            let b = b.bindMemory(to: UInt8.self)
            var at = 0, c = Catalogue(), f: [Range<Int>] = []
            func next() -> Bool {                              // the next line, cut at its tabs
                guard at < b.count else { return false }
                f.removeAll(keepingCapacity: true)
                var from = at
                while at < b.count, b[at] != 10 { if b[at] == 9 { f.append(from..<at); from = at + 1 }; at += 1 }
                f.append(from..<at); at += 1
                return true
            }
            func text(_ i: Int) -> String { f[i].isEmpty ? "" : String(decoding: UnsafeBufferPointer(rebasing: b[f[i]]), as: UTF8.self) }
            func whole(_ i: Int) -> Int { var n = 0, minus = false; for k in f[i] { if b[k] == 45 { minus = true } else { n = n &* 10 &+ Int(b[k]) &- 48 } }; return minus ? 0 &- n : n }
            guard next(), text(0) == version else { return nil }
            // Without its lists the songs are still there; without a mark all of it is asked for again.
            if let r = (try? Data(contentsOf: more(id))).flatMap({ try? JSONDecoder().decode(Rest.self, from: $0) }) { c.lists = r.lists; c.loved = r.loved; c.mark = r.mark; c.asked = r.asked }
            c.songs.reserveCapacity(b.count / 180)
            while next() {
                guard f.count >= 18 else { continue }
                var s = RemoteSong(id: text(0))
                s.title = text(1); s.artist = text(2); s.album = text(3); s.albumArtist = text(4); s.albumID = text(5)
                s.track = whole(6); s.disc = whole(7); s.year = whole(8); s.duration = Double(text(9)) ?? 0; s.added = Double(whole(10))
                s.kind = text(11); s.size = Int64(whole(12)); s.bitRate = whole(13); s.cover = text(14); s.words = !f[15].isEmpty
                s.gain = f[16].isEmpty ? nil : Float(text(16)); s.peak = f[17].isEmpty ? nil : Float(text(17))
                c.songs.append(s)
            }
            return c
        }
    }
    static func drop(_ id: String) { for u in [url(id), more(id)] { try? FileManager.default.removeItem(at: u) } }
}
