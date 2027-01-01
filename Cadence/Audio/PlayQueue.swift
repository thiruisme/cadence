// PlayQueue — what plays, in which order, and what a hand has put in between.
//
// `songs` holds the songs of the list that playing was started from, and behind them whatever has been added by
// hand, in the order it came. Nothing ever changes its place there while the queue lives, so that place also serves
// as the song's name in the queue's list (the same song may be in it twice). `order` is the play order: places in
// `songs`. What a hand has added stays where it was put through everything: shuffle on and off, the app ended
// and opened again. It is gone once it has played, has been taken out, or another list is started.
//
// Plain values and no player in it, so the rules can be tried out by themselves.

import Foundation

struct PlayQueue: Sendable {
    enum Place: Int, Codable, Sendable { case top, bottom }

    private(set) var songs: [Track] = []
    private(set) var order: [Int] = []
    private(set) var pos = 0
    private(set) var own = 0                            // how many of `songs` are the list's: the first ones
    private(set) var hand: [Int: Place] = [:]           // what was put where by hand
    private(set) var out: Set<Int> = []                 // the list's songs that were taken out
    private(set) var shuffled = false

    var isEmpty: Bool { order.isEmpty }
    var current: Track? { order.indices.contains(pos) ? songs[order[pos]] : nil }
    /// What comes after the song that is playing, as places in `songs`.
    var coming: ArraySlice<Int> { order.isEmpty ? [] : order[(pos + 1)...] }
    /// And what comes round again after that, if the whole queue repeats.
    var again: ArraySlice<Int> { order.isEmpty ? [] : order[...pos] }

    /// The song that is playing, and the one after it, were put in by hand and are none of the list's.
    var isHand: Bool { order.indices.contains(pos) && order[pos] >= own }
    var nextIsHand: Bool { order.indices.contains(pos + 1) && order[pos + 1] >= own }

    private func waiting(_ p: Place) -> [Int] { hand.isEmpty ? [] : coming.filter { hand[$0] == p } }

    // ---------- Starting ----------

    /// Another list, and nothing but that list: what was added by hand to the one before goes with it.
    /// `first`: which of its songs to begin with; nil: the first, or any if shuffled.
    mutating func start(_ tracks: [Track], at first: Int?, shuffle: Bool) {
        songs = tracks
        own = tracks.count
        hand = [:]; out = []
        shuffled = shuffle
        order = []; pos = -1                                // nothing plays yet
        lay(around: tracks.isEmpty ? nil : first ?? (shuffle ? Int.random(in: 0..<tracks.count) : 0))
    }

    /// Lay the order out anew around a song that goes on playing. Shuffled, everything else of the list comes after it, in
    /// any order; straight, the list goes on from it.
    private mutating func lay(around now: Int?) {
        defer { pass() }
        let top = waiting(.top).filter { $0 != now }, bottom = waiting(.bottom).filter { $0 != now }
        let held = Set(top + bottom)
        var rest = (0..<own).filter { !out.contains($0) && !held.contains($0) }
        guard let now else { order = top + rest + bottom; pos = 0; return }
        if shuffled {
            rest.removeAll { $0 == now }
            rest.shuffle()
            order = [now] + top + rest + bottom
            pos = 0
        } else if now < own {
            let i = rest.firstIndex(of: now) ?? 0
            order = Array(rest[...i]) + top + rest[(i + 1)...] + bottom
            pos = i
        } else {
            // A song added by hand is playing: the list goes on after the last of its own songs that was heard.
            let before = pos > 0 ? order[..<pos].last { $0 < own } : nil
            let i = before.flatMap { rest.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            order = Array(rest[..<i]) + [now] + top + rest[i...] + bottom
            pos = i
        }
    }

    mutating func shuffle(_ on: Bool) {
        guard on != shuffled else { return }
        shuffled = on
        if !order.isEmpty { lay(around: order[pos]) }
    }

    /// What has played or was passed over is one song like any other again.
    private mutating func pass() {
        guard !hand.isEmpty, !order.isEmpty else { return }
        for i in order[...pos] { hand[i] = nil }
    }

    // ---------- Going through it ----------

    /// Songs that `can` says cannot be played now are passed over.
    private func place(_ d: Int, round: Bool, _ can: (Track) -> Bool) -> Int? {
        let n = order.count, way = d < 0 ? -1 : 1
        var p = pos, left = abs(d)
        for _ in 0..<n {
            p += way
            if p < 0 { guard round else { return nil }; p = n - 1 }
            if p >= n { guard round else { return nil }; p = 0 }
            if can(songs[order[p]]) { left -= 1; if left == 0 { return p } }
        }
        return nil
    }
    /// The song `d` places on. `round`: the queue begins again at its end.
    func peek(_ d: Int, round: Bool, can: (Track) -> Bool = { _ in true }) -> Track? { place(d, round: round, can).map { songs[order[$0]] } }
    mutating func step(_ d: Int, round: Bool, can: (Track) -> Bool = { _ in true }) -> Bool {
        guard let p = place(d, round: round, can) else { return false }
        pos = p
        pass()
        return true
    }
    /// Go to a song of the queue. What is passed over counts as played.
    mutating func jump(to i: Int) -> Bool {
        guard let p = order.firstIndex(of: i) else { return false }
        pos = p
        pass()
        return true
    }

    // ---------- By hand ----------

    mutating func add(_ tracks: [Track], _ p: Place) {
        guard !order.isEmpty else { return }
        let new = songs.count..<(songs.count + tracks.count)
        songs += tracks
        for i in new { hand[i] = p }
        order.insert(contentsOf: new, at: p == .top ? pos + 1 : order.count)
    }
    /// A song that is still to come, to the top or to the bottom.
    mutating func move(_ i: Int, _ p: Place) {
        guard let at = order.lastIndex(of: i), at != pos else { return }
        order.remove(at: at)
        if at < pos { pos -= 1 }
        hand[i] = p
        order.insert(i, at: p == .top ? pos + 1 : order.count)
    }
    mutating func take(out i: Int) {
        guard let at = order.lastIndex(of: i), at != pos else { return }
        order.remove(at: at)
        if at < pos { pos -= 1 }
        if i < own { out.insert(i) }
        hand[i] = nil
    }
    /// Nothing more after the song that is playing.
    mutating func clear() {
        for i in coming { if i < own { out.insert(i) }; hand[i] = nil }
        if !order.isEmpty { order.removeSubrange((pos + 1)...) }
    }

    // ---------- When the library has changed ----------

    /// The songs as they are now (their names or covers may have changed). Those that are gone are left out, but for the one that is playing.
    /// Returns whether anything is different.
    mutating func refresh(_ find: (String) -> Track?) -> Bool {
        var changed = false, gone = Set<Int>()
        for i in songs.indices {
            if let t = find(songs[i].id) { if !t.looks(like: songs[i]) { songs[i] = t; changed = true } } else { gone.insert(i) }
        }
        guard order.indices.contains(pos) else { return changed }
        let now = order[pos]; gone.remove(now)
        guard !gone.isDisjoint(with: order) else { return changed }
        let past = order[..<pos].filter { !gone.contains($0) }
        order = past + [now] + coming.filter { !gone.contains($0) }; pos = past.count
        for i in gone { hand[i] = nil; if i < own { out.insert(i) } }
        return true
    }

    // ---------- Kept between runs ----------

    struct Kept: Codable, Sendable {
        var ids: [String], order: [Int], own: Int, hand: [Int: Place], out: [Int], shuffled: Bool
    }
    var kept: Kept { Kept(ids: songs.map(\.id), order: order, own: own, hand: hand, out: Array(out), shuffled: shuffled) }

    /// The queue as it was, on the song `id`. Songs that are no longer there are left out; nil if that one is.
    init?(_ k: Kept, on id: String, near pos: Int, _ find: (String) -> Track?) {
        var now: [Int: Int] = [:]                           // from the places then to the places now
        for (i, x) in k.ids.enumerated() {
            if let t = find(x) { now[i] = songs.count; songs.append(t) }
            if i == k.own - 1 { own = songs.count }
        }
        let at = k.order.enumerated().filter { k.ids.indices.contains($0.element) && k.ids[$0.element] == id }.map(\.offset)
        guard let was = at.min(by: { abs($0 - pos) < abs($1 - pos) }), let song = now[k.order[was]] else { return nil }
        self.pos = 0
        for (i, x) in k.order.enumerated() { if let y = now[x] { if i == was { self.pos = order.count }; order.append(y) } }
        guard order.indices.contains(self.pos), order[self.pos] == song else { return nil }
        for (i, p) in k.hand { if let y = now[i] { hand[y] = p } }
        out = Set(k.out.compactMap { now[$0] })
        shuffled = k.shuffled
        pass()
    }
    init() {}
}
