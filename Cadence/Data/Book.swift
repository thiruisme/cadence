// The book: what is played is written into a database here, cadence.sqlite, beside the app's other things. It never leaves the phone.
//
// songs            every song that has ever been played or marked. The library itself is not in it.
// plays            one row for each time a song sounded for a second or more.
// marks            what was said about a song other than by playing it: loved, put into a playlist, downloaded.
// song_stats       for each song, what its plays come to.
// sittings         plays that belong together: no more than half an hour lies between them.
// hours            how much is heard in each hour of the week.
// history          the plays, with the names of the songs and the time as the clock on the wall showed it.
//
// Little is written. A play is put down once when it counts, so that nothing is lost whatever happens to the app, and once more
// when it is over; one that was passed over only then. In between the disk is left alone, nothing is timed or sampled for this,
// and all that can be worked out from the plays is worked out when somebody asks. The counts that are shown are read once, when
// the app opens, and carried on in memory from there. The Mac's book has the same tables, so that two can be laid together.

import Foundation
import Observation
import SQLite3
import UIKit

/// One time a song sounded. Kept with the place in the song as well, so that a play goes on after the app has been closed in the middle of it.
struct Play: Codable, Sendable {
    var song: String
    var seconds = 0.0                        // it has really sounded
    var started = 0.0, ended = 0.0           // seconds since 1970; 0 until it sounds
    var from = 0.0, to = 0.0                 // where in the song it began, and where it is
    var counted = false, sent = false        // heard for long enough; and told to ListenBrainz
    var pauses = 0, seeks = 0
    var again = 0.0, passed = 0.0, waited = 0.0          // seconds jumped back over, jumped ahead over, and spent waiting for a server
    var how = "", source = "", name = ""     // how it came to play, and out of what
    var origin = "", output = ""
    var shuffled = false, repeating = false
}

struct Count: Sendable { var plays = 0, last = 0.0 }

enum Schema {
    static let version = 2
    static let text = """
    CREATE TABLE songs(
      id INTEGER PRIMARY KEY, file TEXT NOT NULL UNIQUE, title TEXT NOT NULL, artist TEXT NOT NULL, album TEXT NOT NULL, album_artist TEXT NOT NULL,
      track INTEGER NOT NULL, disc INTEGER NOT NULL, year INTEGER NOT NULL, seconds REAL NOT NULL, added REAL NOT NULL, missing INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE plays(
      id INTEGER PRIMARY KEY, song INTEGER NOT NULL REFERENCES songs(id), started REAL NOT NULL, ended REAL NOT NULL, zone INTEGER NOT NULL DEFAULT 0,
      seconds REAL NOT NULL, from_second REAL NOT NULL DEFAULT 0, to_second REAL NOT NULL DEFAULT 0, counted INTEGER NOT NULL DEFAULT 1, outcome TEXT NOT NULL DEFAULT 'finished',
      pauses INTEGER NOT NULL DEFAULT 0, seeks INTEGER NOT NULL DEFAULT 0, source TEXT NOT NULL DEFAULT '', source_name TEXT NOT NULL DEFAULT '',
      shuffled INTEGER NOT NULL DEFAULT 0, repeating INTEGER NOT NULL DEFAULT 0, volume REAL, output TEXT NOT NULL DEFAULT '',
      how TEXT NOT NULL DEFAULT '', again REAL NOT NULL DEFAULT 0, passed REAL NOT NULL DEFAULT 0, waited REAL NOT NULL DEFAULT 0, origin TEXT NOT NULL DEFAULT '', device TEXT NOT NULL DEFAULT '');
    CREATE INDEX plays_song ON plays(song);
    CREATE INDEX plays_started ON plays(started);
    CREATE TABLE marks(id INTEGER PRIMARY KEY, song INTEGER NOT NULL REFERENCES songs(id), at REAL NOT NULL, what TEXT NOT NULL);
    CREATE INDEX marks_song ON marks(song);
    CREATE TABLE about(key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
    CREATE VIEW song_stats AS
      SELECT s.id AS song, COALESCE(SUM(p.counted), 0) AS plays, COALESCE(SUM(p.outcome = 'skipped' AND NOT p.counted), 0) AS skips, COALESCE(SUM(p.outcome = 'finished'), 0) AS finished,
             COALESCE(SUM(p.seconds), 0) AS seconds_heard, COALESCE(SUM(p.again), 0) AS again, MIN(p.started) AS first_played, MAX(p.started) AS last_played
      FROM songs s LEFT JOIN plays p ON p.song = s.id GROUP BY s.id;
    CREATE VIEW sittings AS
      SELECT sitting, MIN(started) AS began, MAX(ended) AS ended, COUNT(*) AS songs, SUM(counted) AS counted, SUM(seconds) AS seconds, COUNT(DISTINCT artist) AS artists, COUNT(DISTINCT album) AS albums
      FROM (SELECT p.*, s.artist, s.album, SUM(gap) OVER (ORDER BY p.started, p.id) AS sitting
            FROM (SELECT *, COALESCE(started - LAG(ended) OVER (ORDER BY started, id) > 1800, 1) AS gap FROM plays) p JOIN songs s ON s.id = p.song) GROUP BY sitting;
    CREATE VIEW hours AS
      SELECT CAST(strftime('%w', started + zone * 60, 'unixepoch') AS INTEGER) AS weekday, CAST(strftime('%H', started + zone * 60, 'unixepoch') AS INTEGER) AS hour, SUM(counted) AS plays, SUM(seconds) AS seconds
      FROM plays GROUP BY weekday, hour;
    CREATE VIEW history AS
      SELECT p.id AS play, datetime(p.started + p.zone * 60, 'unixepoch') AS local_time, s.title, s.artist, s.album, s.album_artist, s.year, p.seconds AS seconds_heard, s.seconds AS song_seconds,
             p.counted, p.outcome, p.from_second, p.to_second, p.pauses, p.seeks, p.again, p.passed, p.waited, p.how, p.source, p.source_name, p.shuffled, p.repeating, p.output, p.origin, p.device, p.song, p.started
      FROM plays p JOIN songs s ON s.id = p.song;
    """

    /// Nil: it is of a newer version of the app, and is left alone.
    static func open(_ file: URL) throws -> SQL? {
        let db = try SQL(file, write: true, make: true)
        try db.run("PRAGMA journal_mode = WAL")
        let has = Int(try db.one("PRAGMA user_version")?.int ?? 0)
        if has > version { return nil }
        if has == 0 {
            try db.whole { try db.script(text); try db.run("INSERT INTO about VALUES('plays_since', strftime('%Y-%m-%d', 'now', 'localtime'))"); try db.run("PRAGMA user_version = \(version)") }
        }
        return db
    }
}

/// The file, on a queue of its own. Everything is done in the order in which it was asked for.
final class Book: @unchecked Sendable {
    static let shared = Book(Library.dataDir.appending(path: "cadence.sqlite"))
    let file: URL
    private let line = DispatchQueue(label: "cadence.book", qos: .utility)
    private var db: SQL?, bad = 0.0, waiting: [@Sendable (SQL) throws -> Void] = []
    init(_ f: URL) { file = f }

    /// It cannot be read before the phone has been unlocked for the first time: then it is tried again, a little later.
    private func open() -> SQL? {
        if let db { return db }
        guard Date.now.timeIntervalSince1970 > bad + 20 else { return nil }
        let path = file.path(percentEncoded: false)
        for _ in 0..<2 {
            do {
                db = try Schema.open(file)
                if db == nil { log.error("book: it is of a newer version"); bad = .infinity }
                let all = waiting; waiting = []
                if let db { for f in all { run(f, db) } }
                return db
            } catch let e as SQLError where e.code == SQLITE_NOTADB || e.code == SQLITE_CORRUPT {          // no database, or a damaged one: it is put aside, not written over
                log.error("book: \(e.description, privacy: .public); put aside")
                let aside = "\(path).damaged-\(Int(Date.now.timeIntervalSince1970))"
                for x in ["", "-wal", "-shm"] { try? FileManager.default.moveItem(atPath: path + x, toPath: aside + x) }
            } catch { log.error("book: \(String(describing: error), privacy: .public)"); bad = Date.now.timeIntervalSince1970; return nil }
        }
        bad = Date.now.timeIntervalSince1970
        return nil
    }
    /// Later, without anybody waiting for it.
    func later(_ f: @escaping @Sendable (SQL) throws -> Void) {
        line.async {
            guard let db = self.open() else { if self.bad < .infinity, self.waiting.count < 500 { self.waiting.append(f) }; return }          // for when it can be opened
            self.run(f, db)
        }
    }
    private func run(_ f: @Sendable (SQL) throws -> Void, _ db: SQL) {
        do { try f(db) } catch { log.error("book: \(String(describing: error), privacy: .public)") }
    }
    /// With an answer; nil if there is none to be had.
    func ask<T: Sendable>(_ f: @escaping @Sendable (SQL) throws -> T) async -> T? {
        await withCheckedContinuation { done in
            line.async {
                guard let db = self.open() else { return done.resume(returning: nil) }
                do { done.resume(returning: try f(db)) } catch { log.error("book: \(String(describing: error), privacy: .public)"); done.resume(returning: nil) }
            }
        }
    }

    // ---------- Writing ----------

    /// The number of a song in here; it gets one when it is first needed.
    private static func number(_ db: SQL, _ t: Track) throws -> Int64 {
        if let n = try db.one("SELECT id FROM songs WHERE file = ?", [.of(Self.file(t.id))]) { return n.int }
        let v: [Value] = [.of(t.title), .of(t.artist), .of(t.album), .of(t.groupArtist), .of(t.trackNo), .of(t.discNo), .of(t.year), .of((t.duration * 1000).rounded() / 1000)]
        try db.run("INSERT INTO songs(file, title, artist, album, album_artist, track, disc, year, seconds, added) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", [.of(Self.file(t.id))] + v + [.of(Date.now.timeIntervalSince1970)])
        return db.last
    }

    /// The same play may come several times: it is known by its song and the moment it began.
    func write(_ p: Play, of t: Track, _ outcome: String) {
        @Sendable func r(_ x: Double) -> Value { .of((x * 10).rounded() / 10) }
        let zone = TimeZone.current.secondsFromGMT() / 60
        later { db in
            let song = try Self.number(db, t), key: [Value] = [.int(song), .of(p.started)]
            let v: [Value] = [.of(p.ended), r(p.seconds), r(p.from), r(p.to), .of(p.counted), .of(outcome), .of(p.pauses), .of(p.seeks), r(p.again), r(p.passed), r(p.waited)]
            let before = db.changes
            try db.run("UPDATE plays SET ended = ?, seconds = ?, from_second = ?, to_second = ?, counted = ?, outcome = ?, pauses = ?, seeks = ?, again = ?, passed = ?, waited = ? WHERE song = ? AND started = ?", v + key)
            guard db.changes == before else { return }
            try db.run("INSERT INTO plays(ended, seconds, from_second, to_second, counted, outcome, pauses, seeks, again, passed, waited, song, started, zone, source, source_name, shuffled, repeating, output, how, origin, device) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'iPhone')",
                       v + key + [.of(zone), .of(p.source), .of(p.name), .of(p.shuffled), .of(p.repeating), .of(p.output), .of(p.how), .of(p.origin)])
        }
    }
    /// What was said about songs.
    func mark(_ all: [Track], _ what: String) {
        guard !Trial.on, !all.isEmpty else { return }
        let at = Date.now.timeIntervalSince1970
        later { db in try db.whole { for t in all { try db.run("INSERT INTO marks(song, at, what) VALUES(?, ?, ?)", [.int(try Self.number(db, t)), .of(at), .of(what)]) } } }
    }

    // ---------- Reading ----------

    /// A song that has been played: how it is called here, what it says of itself, and how often.
    struct Entry: Sendable { let id: String, title: String, artist: String, album: String, seconds: Double, count: Count }
    static func entries(_ db: SQL) throws -> [Entry] {
        var out: [Entry] = []
        try db.each("SELECT s.file, s.title, s.artist, s.album, s.seconds, p.n, p.at FROM (SELECT song, SUM(counted) AS n, MAX(started) AS at FROM plays GROUP BY song) p JOIN songs s ON s.id = p.song") {
            out.append(Entry(id: Self.id($0[0].text), title: $0[1].text, artist: $0[2].text, album: $0[3].text, seconds: $0[4].real, count: Count(plays: Int($0[5].int), last: $0[6].real))); return true
        }
        return out
    }
    /// What was played in the last days, the oldest first, and how much each of these says for the song. Whoever chooses a song by hand
    /// wants it; whoever passes over it after some seconds does not.
    struct Heard: Sendable {
        let id: String, title: String, artist: String, album: String, seconds: Double, at: Double, weight: Double, shuffled: Bool
        var asSong: Playlist.Song { Playlist.Song(id: id, title: title, artist: artist, album: album, duration: seconds) }
    }
    static func past(_ db: SQL, days: Double) throws -> [Heard] {
        var out: [Heard] = []
        try db.each("""
        SELECT s.file, s.title, s.artist, s.album, s.seconds, p.started, p.counted, p.outcome, p.how, p.shuffled, p.again FROM plays p JOIN songs s ON s.id = p.song WHERE p.started > ? ORDER BY p.started
        """, [.of(Date.now.timeIntervalSince1970 - days * 86_400)]) { r in
            let counted = r[6].int == 1, skipped = r[7].text == "skipped"
            let w = counted ? 1 + (r[8].text == "picked" ? 0.3 : 0) + (r[10].real > 20 ? 0.2 : 0) : skipped ? -0.4 : 0
            if w != 0 { out.append(Heard(id: Self.id(r[0].text), title: r[1].text, artist: r[2].text, album: r[3].text, seconds: r[4].real, at: r[5].real, weight: w, shuffled: r[9].int == 1)) }
            return true
        }
        return out
    }
    static func id(_ file: String) -> String { file.hasPrefix("m/") || file.hasPrefix("r/") ? file : "f/" + file }
    static func file(_ id: String) -> String { id.hasPrefix("f/") ? String(id.dropFirst(2)) : id }
}
