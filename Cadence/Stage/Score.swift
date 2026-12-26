// Score — a song as a row of steps, one for every beat. The pattern moves only on these: between
// two beats it stands still, on a beat it takes one quick step and prints the next row.

import Foundation

final class Score: Sendable {
    let times: [Double]
    private let values: [UInt8]             // sixteen bands for each step
    private let seed: Int
    static let quick = 0.115                // how long a step takes

    init(_ map: SongMap, seed: Int) {
        self.seed = seed
        var t = [0.0]
        for b in map.beats {
            guard b - t.last! >= 0.23 else { continue }
            while b - t.last! > 1.3 { t.append(t.last! + 0.62) }           // a quiet stretch still turns over, slowly
            t.append(b)
        }
        while map.length - t.last! > 1.3 { t.append(t.last! + 0.62) }
        var v = [UInt8](repeating: 0, count: t.count * 16), m = SongMap.Moment()
        for i in t.indices {
            var top = [Float](repeating: 0, count: 16)
            for k in 0..<5 { map.read(t[i] + Double(k) * 0.03, into: &m); for b in 0..<16 { top[b] = max(top[b], m.bands[b]) } }
            let lo = top.min()!, hi = top.max()!
            for b in 0..<16 { v[i * 16 + b] = UInt8(max(0, min(255, (top[b] - lo * 0.8) / (hi - lo * 0.8 + 0.12) * (0.45 + 0.55 * m.level) * 290))) }
        }
        times = t; values = v
    }

    /// Something to go by until the song has been listened to: an even beat.
    init(seed: Int) {
        self.seed = seed
        times = (0..<1200).map { Double($0) * 0.55 }
        values = []
    }

    /// Which step the song is on at `t`.
    func step(_ t: Double) -> Int {
        var lo = 0, hi = times.count
        while hi - lo > 1 { let m = (lo + hi) / 2; if times[m] <= t { lo = m } else { hi = m } }
        return lo
    }

    /// The bands of step `r`. Steps before the first are made up, so a song does not start on an empty page.
    func write(_ r: Int, into out: UnsafeMutablePointer<UInt8>) {
        if r >= 0, r * 16 + 16 <= values.count { for b in 0..<16 { out[b] = values[r * 16 + b] } }
        else { for b in 0..<16 { out[b] = UInt8(40 + mixHash(seed + r * 31, b) % 190) } }
    }
}
