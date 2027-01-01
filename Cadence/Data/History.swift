// How often everything has been played, for whoever shows it.

import Foundation
import Observation
import os

@MainActor @Observable
final class History {
    static let shared = History()
    private(set) var version = 0                              // goes up whenever a number has changed
    /// Whether the player says how often its song was heard, and whether the lists do.
    var shown = UserDefaults.standard.object(forKey: "playsShown") as? Bool ?? true { didSet { UserDefaults.standard.set(shown, forKey: "playsShown") } }
    var listed = UserDefaults.standard.bool(forKey: "playsListed") { didSet { UserDefaults.standard.set(listed, forKey: "playsListed") } }

    @ObservationIgnored private var loading = false
    @ObservationIgnored private var written: [Book.Entry]?                  // as the book had them when the app was opened
    @ObservationIgnored private var since: [String: Count] = [:]            // and what has come since
    @ObservationIgnored private var counts: [String: Count] = [:]           // both, by what the songs are called in the library as it is now
    @ObservationIgnored private var sums: [String: Int] = [:]

    /// Asked for again whenever the app comes to the front, for as long as it has not been read.
    func load() {
        guard written == nil, !loading else { return }
        loading = true
        Task {
            defer { loading = false }
            // Before the phone has been unlocked for the first time the book cannot be read.
            for wait in [0, 30, 60] {
                try? await Task.sleep(for: .seconds(wait))
                if let all = await Book.shared.ask(Book.entries) { written = all; since = since.filter { s in !all.contains { $0.id == s.key && $0.count.last >= s.value.last } }; settle(); return }
            }
        }
    }
    /// The library is another one, or the book has been read. A song that has been moved, or that is now had from somewhere else, keeps its number.
    func settle() {
        guard Library.shared.loaded else { return }
        let lib = Library.shared
        var new: [String: Count] = [:]
        func add(_ id: String, _ c: Count) { new[id, default: Count()].plays += c.plays; new[id]!.last = max(new[id]!.last, c.last) }
        for e in written ?? [] { add(lib.song(Playlist.Song(id: e.id, title: e.title, artist: e.artist, album: e.album, duration: e.seconds))?.id ?? e.id, e.count) }
        for (id, c) in since { add(lib.song(id)?.id ?? id, c) }
        #if DEBUG || TRIALS
        if Trial.has("-plays") { for (i, t) in lib.allSongs.enumerated() where i % 3 != 0 { new[t.id] = Count(plays: 1 + i * 7919 % (i % 11 == 0 ? 140 : 23), last: 1) } }          // numbers for a picture
        #endif
        counts = new; sums = [:]
        version += 1
        Smart.shared.think()
    }
    /// `began`: when this listen began. The book goes by that.
    func heard(_ t: Track, _ began: Double) {
        let c = Count(plays: 1, last: began)
        since[t.id] = Count(plays: (since[t.id]?.plays ?? 0) + 1, last: c.last)
        counts[t.id] = Count(plays: (counts[t.id]?.plays ?? 0) + 1, last: c.last); sums = [:]
        version += 1
        Smart.shared.think()
    }

    func plays(_ t: Track) -> Int { _ = version; return counts[t.id]?.plays ?? 0 }
    /// An album, an artist or a playlist: all its songs together.
    func plays(_ n: Node) -> Int {
        if let t = n.track { return plays(t) }
        _ = version
        let k = n.keyPath.joined(separator: "\u{1f}")
        if let s = sums[k] { return s }
        let s = n.allTracks.reduce(0) { $0 + (counts[$1.id]?.plays ?? 0) }
        sums[k] = s
        return s
    }
    var all: Int { _ = version; return counts.values.reduce(0) { $0 + $1.plays } }
}
