// Made-up listeners, to see whether Habits has the song on the device before it is asked for. Each has a taste that drifts, plays every day for some
// months, and is compared at the same room with two plain ways: keeping what was played last, and keeping what was played most.
// They are made up: that Habits does better here shows that it does what it is meant to, not how well it knows a real person.

import Foundation

private struct Dice { var g: UInt64; mutating func next() -> Double { g ^= g << 13; g ^= g >> 7; g ^= g << 17; return Double(g >> 11) / Double(1 << 53) }; mutating func pick(_ w: [Double]) -> Int { var x = next() * w.reduce(0, +); for (i, y) in w.enumerated() { x -= y; if x < 0 { return i } }; return w.count - 1 }; mutating func below(_ n: Int) -> Int { min(n - 1, Int(next() * Double(n))) } }

struct Listener {
    enum Kind: String, CaseIterable { case albums, songs, artists, mixed }
    var songs: [Habits.Song] = [], byAlbum: [[Int]] = [], byArtist: [[Int]] = [], plays: [Habits.Play] = []
    static let day = 86_400.0
    init(_ kind: Kind, seed: UInt64, days: Int = 120) {
        var d = Dice(g: seed &* 0x9E37_79B9_7F4A_7C15 | 1)
        for ar in 0..<80 {
            byArtist.append([])
            for _ in 0..<(1 + d.below(6)) { let al = byAlbum.count; byAlbum.append([]); let n = 5 + d.below(11); for _ in 0..<n { let i = songs.count; songs.append(.init("a/\(i)", album: al, artist: ar, size: Int64(20 + d.next() * 25) << 20)); byAlbum[al].append(i); byArtist[ar].append(i) } }
        }
        // A taste: some artists far more than others. Old loves come back, now and then something new catches on.
        var artist = (0..<80).map { _ in pow(d.next(), 6) }, album = byAlbum.map { _ in 0.0 }, song = songs.map { _ in 0.0 }
        for today in 0..<days {
            if d.next() < 0.12 { artist[d.below(80)] += 0.8 }
            for i in artist.indices { artist[i] *= 0.985 }; for i in album.indices { album[i] *= 0.93 }; for i in song.indices { song[i] *= 0.955 }
            if d.next() < 0.18 { continue }                      // a day without music
            for _ in 0..<(1 + d.below(3)) {
                var at = Double(today) * Self.day + (7 + d.next() * 15) * 3600
                func pickAlbum() -> Int { d.next() < 0.7 && album.contains { $0 > 0.05 } ? d.pick(album.map { $0 * $0 }) : { let ar = d.pick(artist); return songs[byArtist[ar][d.below(byArtist[ar].count)]].album }() }
                let how = kind == .mixed ? [Kind.albums, .songs, .artists][d.below(3)] : kind
                var list: [Int] = [], loose = false
                switch how {
                case .albums: let a = pickAlbum(); album[a] += 1; for i in byAlbum[a] { if d.next() < 0.13 { break }; list.append(i) }
                case .artists: let r = d.pick(artist); artist[r] += 0.25; list = (0..<(5 + d.below(9))).map { _ in byArtist[r][d.below(byArtist[r].count)] }
                default:
                    loose = d.next() < 0.5
                    for _ in 0..<(6 + d.below(12)) { let i = d.next() < 0.8 && song.contains { $0 > 0.05 } ? d.pick(song) : { let r = d.pick(artist); return byArtist[r][d.below(byArtist[r].count)] }(); song[i] += 0.6; list.append(i) }
                }
                for i in list { let skip = d.next() < 0.08; plays.append(.init(i, at: at, weight: skip ? -0.4 : 1, loose ? .shuffled : .list)); at += skip ? 15 : 220 }
            }
        }
        plays.sort { $0.at < $1.at }
    }

    /// The part of the plays, from day `from` on, whose song was there. Looked at once a day.
    func tried(_ room: Int64, from: Int, _ choose: (_ until: ArraySlice<Habits.Play>, _ now: Double, _ here: Set<Int>) -> [Int]) -> (hit: Double, new: Double, moved: Double) {
        var here = Set<Int>(), hits = 0, all = 0, fresh = 0, freshHits = 0, moved: Int64 = 0, known = Set<Int>(), i = 0
        let last = Int((plays.last?.at ?? 0) / Self.day)
        for day in 0...last {
            let now = Double(day) * Self.day
            var k = i; while k < plays.count, plays[k].at < now { k += 1 }
            if day >= from { let next = Set(choose(plays[..<k], now, here)); if day > from { moved += next.subtracting(here).reduce(0) { $0 + songs[$1].size } }; here = next }
            i = k
            var j = k
            while j < plays.count, plays[j].at < now + Self.day {
                let s = plays[j].song
                if day >= from { all += 1; if here.contains(s) { hits += 1 }; if !known.contains(s) { fresh += 1; if here.contains(s) { freshHits += 1 } } }
                known.insert(s); j += 1
            }
        }
        return (Double(hits) / Double(max(1, all)), Double(freshHits) / Double(max(1, fresh)), Double(moved) / Double(max(1, last - from)) / Double(room))
    }
}

private func fill(_ order: [Int], _ songs: [Habits.Song], _ room: Int64) -> [Int] { var left = room, out: [Int] = []; for i in order where songs[i].size <= left { left -= songs[i].size; out.append(i) }; return out }

/// Small libraries in which it is plain what should happen.
private func plain() {
    print("what is fetched for whom")
    let day = 86_400.0, now = 100 * day, mb = Int64(1) << 20
    var songs: [Habits.Song] = []
    func album(_ n: Int, by artist: Int) -> [Int] { let a = (songs.last?.album ?? -1) + 1, from = songs.count; for i in 0..<n { songs.append(.init("a/\(from + i)", album: a, artist: artist, size: 10 * mb)) }; return Array(from..<from + n) }
    let six = album(6, by: 0), twelve = album(12, by: 1), other = album(10, by: 2), more = album(8, by: 0), old = album(9, by: 3)
    func heard(_ l: ArraySlice<Int>, _ ago: Double, gap: Double = 200) -> [Habits.Play] { l.enumerated().map { .init($1, at: now - ago * day + Double($0) * gap) } }
    func set(_ p: [Habits.Play], room: Int64 = 1000) -> (Set<Int>, Habits.Plan) { let r = Habits.plan(songs, p.sorted { $0.at < $1.at }, room: room * mb, now: now); return (Set(r.songs), r) }
    let few = set(heard(six[0..<3], 2) + heard(six[0..<3], 5)), one = set(heard(twelve[0..<1], 2) + heard(twelve[0..<1], 3) + heard(other[0..<2], 4))
    check(few.0.isSuperset(of: six), "three of six songs heard: the album is there"); check(one.1.whole.isEmpty && one.1.songs.prefix(3).allSatisfy { [twelve[0], other[0], other[1]].contains($0) }, "one song of twelve, two of ten: those first, and neither album for its own sake")
    let through = set(heard(twelve[0..<4], 1) + heard(other[0..<4], 3) + heard(old[0..<4], 6))
    check(through.1.manner.albums > 0.6 && through.0.isSuperset(of: twelve), "who plays albums through gets one from a third of it on (\(through.1.manner))")
    let loose = set((0..<30).map { (i: Int) -> Habits.Play in let s: [Int] = [twelve[i % 3], other[i % 2], old[i % 2]]; return Habits.Play(s[i % 3], at: now - Double(30 - i) * 0.2 * day, .shuffled) })
    check(loose.1.manner.songs > 0.6 && !loose.1.whole.contains(1), "who shuffles gets songs (\(loose.1.manner))")
    let fan = set(heard(six[...], 2) + heard(more[0..<2], 1)); check(fan.0.isSuperset(of: more), "an artist of whom two albums are played: the rest of them too")
    let tight = set(heard(six[...], 1) + heard(old[...], 60), room: 60); check(tight.0 == Set(six) && tight.1.size <= 60 * mb, "little room: what was heard lately, and never more than there is room for")
    songs[six[0]].own = true; check(!set(heard(six[...], 1)).0.contains(six[0]), "what is on the device anyway is not fetched")
    songs[old[3]].loved = true; check(set(heard(six[...], 1)).0.contains(old[3]), "a favourite is there though it was not played lately")
    let no = heard(other[0..<5], 2) + other[0..<5].map { Habits.Play($0, at: now - day, weight: -2) }; check(set(no).0.isDisjoint(with: other[0..<5]), "what is always passed over is not")
    check(!Habits.known(heard(six[...], 1)).enough && Habits.known((0..<25).map { .init(0, at: Double($0) * day / 5) }).enough, "too little is known at first, and enough later")
    check(Habits.plan([], [], room: 5, now: now).songs.isEmpty && Habits.plan(songs, [], room: 0, now: now).songs.isEmpty, "nothing at all")
    // The next day nothing is fetched back and forth.
    let p = Listener(.mixed, seed: 9), t = 100 * day, until = p.plays.filter { $0.at < t }, room = 900 * mb, first = Set(Habits.plan(p.songs, until, room: room, now: t).songs)
    var again = p.songs; for i in first { again[i].here = true }; let second = Set(Habits.plan(again, until, room: room, now: t + 3600).songs); check(second.subtracting(first).isEmpty, "asked again an hour later: the same")
    // A large library.
    var d = Dice(g: 77); var big: [Habits.Song] = []; for i in 0..<60_000 { big.append(.init("a/\(i)", album: i / 11, artist: i / 60, size: 30 * mb)) }
    let plays = (0..<20_000).map { Habits.Play(Int(pow(d.next(), 3) * 59_999), at: Double($0) * 400) }, t0 = Date.now
    let b = Habits.plan(big, plays, room: 20_000 * mb, now: 20_000 * 400); let ms = Int(-t0.timeIntervalSinceNow * 1000); check(!b.songs.isEmpty && ms < 400, "60 000 songs and 20 000 plays: \(ms) ms")
}

func habits() {
    plain()
    print("listeners that are made up")
    let t0 = Date.now
    var better = true
    for kind in Listener.Kind.allCases {
        for part in [0.03, 0.1, 0.25] {
            var h = (0.0, 0.0, 0.0), l = h, f = h
            let n = 6
            for seed in 1...n { let seed = seed + (Int(env["SEED"] ?? "") ?? 0)
                let p = Listener(kind, seed: UInt64(seed)), all = p.songs.reduce(Int64(0)) { $0 + $1.size }, room = Int64(Double(all) * part)
                let a = p.tried(room, from: 30) { until, now, here in var s = p.songs; for i in here { s[i].here = true }; return Habits.plan(s, Array(until), room: room, now: now).songs }
                let b = p.tried(room, from: 30) { until, _, _ in var seen = Set<Int>(); return fill(until.reversed().map(\.song).filter { seen.insert($0).inserted }, p.songs, room) }
                let c = p.tried(room, from: 30) { until, _, _ in fill(until.reduce(into: [Int: Double]()) { $0[$1.song, default: 0] += $1.weight }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key), p.songs, room) }
                h.0 += a.hit / Double(n); h.1 += a.new / Double(n); h.2 += a.moved / Double(n); l.0 += b.hit / Double(n); l.1 += b.new / Double(n); l.2 += b.moved / Double(n); f.0 += c.hit / Double(n); f.2 += c.moved / Double(n)
            }
            func pc(_ x: Double) -> String { String(format: "%4.1f", x * 100) }
            print("    \(kind.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0)) room \(pc(part)) %  there: habits \(pc(h.0))  last played \(pc(l.0))  most played \(pc(f.0))   first plays there: \(pc(h.1))  a day fetched, of the room: \(pc(h.2)) against \(pc(l.2))")
            if h.0 < max(l.0, f.0) - 0.01 { better = false }
        }
    }
    check(better, "at the same room about as much is there as with the better of two plain ways, or more (\(Int(-t0.timeIntervalSinceNow * 1000)) ms)")
}
