// Habits — which songs someone is likely to want next, worked out from what they have played. For the songs that are fetched ahead.
//
// Every song gets a number: about how likely it is to be played soon.
//
//   A song that was played   the sum over its plays of age^-d: each play counts for less as it gets older, fast at first and slowly
//                            later. Often and lately both count, and one play yesterday is worth several of last month. This is how
//                            memory is modelled in psychology (ACT-R), and it foretells what people play again better than counting
//                            plays or going by the last one.
//   A song that was not      has it from its album, if a good part of that has been played, and from its artist, if that is someone
//                            who is played a lot. How good a part, and how much is passed on, depends on the listener: whoever plays
//                            albums through gets whole albums early, whoever picks songs gets songs.
//
// Then the room is filled with what is worth most for its size. The rest of an album comes whole or not at all. What is there already
// is let go of only for something clearly better, so that nothing is fetched back and forth.
//
// Plain arithmetic on what is handed in: no clock, no files, no network. `Smart` does the rest.

import Foundation

enum Habits {
    struct Song: Sendable {
        var name: String, album: Int, artist: Int      // songs with the same number belong together
        var size: Int64
        var loved = false, added = 0.0                 // when, in seconds since 1970; 0: not known
        var own = false                                // it is on the device anyway: it tells something, and is never fetched
        var here = false                               // it was fetched before
        init(_ name: String, album: Int, artist: Int, size: Int64, loved: Bool = false, added: Double = 0, own: Bool = false, here: Bool = false) {
            self.name = name; self.album = album; self.artist = artist; self.size = size; self.loved = loved; self.added = added; self.own = own; self.here = here
        }
    }
    struct Play: Sendable {
        var song: Int, at: Double                      // which of the songs; when, in seconds since 1970
        var weight = 1.0                               // 1: heard; less than nothing: passed over
        var from = From.list
        enum From: Sendable { case list, shuffled, sum }          // sum: a server only said how often. Neither of the others says anything about what is played after what
        init(_ song: Int, at: Double, weight: Double = 1, _ from: From = .list) { self.song = song; self.at = at; self.weight = weight; self.from = from }
    }
    /// How someone listens: which part of it is albums, artists and single songs. Together 1.
    struct Manner: Sendable, Equatable, Codable { var albums = 1.0 / 3, artists = 1.0 / 3, songs = 1.0 / 3 }
    /// Whether enough is known to go by.
    struct Known: Sendable, Equatable, Codable {
        static let plays = 20, days = 3
        var plays = 0, days = 0
        var enough: Bool { plays >= Self.plays && days >= Self.days }
        var part: Double { min(1, Double(plays) / Double(Self.plays), Double(days) / Double(Self.days)) }
    }
    struct Plan: Sendable {
        var songs: [Int] = []                          // the most wanted first
        var size: Int64 = 0
        var manner = Manner()
        var known = Known()
        var whole: Set<Int> = []                       // albums of which the rest is fetched too
        var worth: [Double] = []                       // of every song
    }

    /// The numbers it goes by, tried out on the listeners in Checks/streaming/listeners.swift. None of them is critical: anything near does about as well.
    /// Going through a listener's own last weeks to find numbers that suit them better was tried as well, and gained nothing.
    struct Tuning: Sendable {
        var fade = 0.5                                 // how fast a play loses its weight
        var album = 0.55, artist = 0.02                // what an unheard song has of the warmth of its album, of its artist
        var least = 0.2, most = 0.5                    // which part of an album has to be heard, for who plays only albums and who plays none
        var stay = 1.6                                 // how much better something new has to be than what is here
        var span = 90.0                                // days that count for how much of an album was heard
    }

    static func manner(_ songs: [Song], _ plays: [Play], now: Double) -> Manner {
        // Plays no more than half an hour apart belong together. What came after what tells how they were chosen.
        var a = 2.0, b = 2.0, c = 2.0                  // before anything is known
        var last: Play?
        for p in plays where p.weight > 0 && p.from == .list {
            defer { last = p }
            guard let l = last, p.at - l.at < 1800 + 600, p.song != l.song else { continue }
            let w = pow(0.5, (now - p.at) / 86_400 / 30), x = songs[p.song], y = songs[l.song]
            if x.album == y.album { a += w } else if x.artist == y.artist { b += w } else { c += w }
        }
        // Shuffled plays are of single songs.
        for p in plays where p.weight > 0 && p.from == .shuffled { c += 0.5 * pow(0.5, (now - p.at) / 86_400 / 30) }
        let all = a + b + c
        return Manner(albums: a / all, artists: b / all, songs: c / all)
    }

    static func known(_ plays: [Play]) -> Known {
        let real = plays.filter { $0.weight > 0 }
        return Known(plays: real.count, days: Set(real.map { Int($0.at / 86_400) }).count)
    }

    /// `plays` from the oldest to the newest. `room` in bytes.
    static func plan(_ songs: [Song], _ plays: [Play], room: Int64, now: Double, _ t: Tuning = Tuning()) -> Plan {
        var out = Plan(manner: manner(songs, plays, now: now), known: known(plays))
        let m = out.manner
        var warm = [Double](repeating: 0, count: songs.count), lately = [Bool](repeating: false, count: songs.count), heard = lately
        for p in plays {
            let days = max(0, now - p.at) / 86_400
            warm[p.song] += p.weight * pow(days + 0.5, -t.fade)
            if p.weight > 0 { heard[p.song] = true; if days < t.span { lately[p.song] = true } }
        }
        for (i, s) in songs.enumerated() {
            warm[i] = max(0, warm[i])
            if s.loved { warm[i] += 0.25 }             // as if it had been played a week ago
        }

        // Albums and artists: how much of each was heard, and how warm that is.
        struct Group { var all = 0, lately = 0, warm = 0.0, albums = Set<Int>(), new = 0.0 }
        var albums: [Int: Group] = [:], artists: [Int: Group] = [:]
        for (i, s) in songs.enumerated() {
            albums[s.album, default: Group()].all += 1
            if lately[i] { albums[s.album]!.lately += 1 }
            albums[s.album]!.warm += warm[i]; albums[s.album]!.new = max(albums[s.album]!.new, s.added)
            if warm[i] > 0 { artists[s.artist, default: Group()].warm += warm[i]; if lately[i] { artists[s.artist]!.albums.insert(s.album); artists[s.artist]!.lately += 1 } }
        }
        let total = max(1e-9, warm.reduce(0, +)), part = t.most + (t.least - t.most) * min(1, m.albums * 1.25)
        var worth = warm
        for (i, s) in songs.enumerated() where !heard[i] {
            let a = albums[s.album]!, r = artists[s.artist]
            var w = 0.0
            if a.lately >= min(2, a.all), Double(a.lately) >= part * Double(a.all) {
                // The more of it was heard, the surer.
                w = a.warm / Double(max(1, a.lately)) * t.album * (0.4 + 0.6 * Double(a.lately) / Double(a.all)) * (0.5 + m.albums)
                out.whole.insert(s.album)
            }
            if let r, r.albums.count >= 2 || r.warm / total > 0.12 {
                var x = r.warm / Double(max(1, r.lately)) * t.artist * (0.5 + 1.5 * m.artists) * min(3, 1 + Double(r.albums.count) / 2)
                if a.new > 0, now - a.new < 45 * 86_400 { x *= 3 }          // new music by someone who is played
                w = max(w, x)
            }
            worth[i] = max(worth[i], w)
        }
        out.worth = worth

        // What is fetched together: a song that was heard by itself, the unheard rest of an album as one.
        struct Lot { var songs: [Int], worth: Double, size: Int64 }
        var lots: [Lot] = [], rests: [Int: Int] = [:]
        for (i, s) in songs.enumerated() where !s.own && worth[i] > 0 {
            let w = worth[i] * (s.here ? t.stay : 1), size = max(1, s.size)
            if heard[i] || s.loved { lots.append(Lot(songs: [i], worth: w, size: size)) }
            else if let k = rests[s.album] { lots[k].songs.append(i); lots[k].worth += w; lots[k].size += size }
            else { rests[s.album] = lots.count; lots.append(Lot(songs: [i], worth: w, size: size)) }
        }
        lots.sort { $0.worth / Double($0.size) > $1.worth / Double($1.size) }
        for l in lots where out.size + l.size <= room { out.songs += l.songs; out.size += l.size }
        return out
    }
}
