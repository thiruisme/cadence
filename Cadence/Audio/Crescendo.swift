// Crescendo — Cadence's own sound engine: what it does to the sound, and nothing about the app around it. The Mac app has the same file.
//
//   song ─► headphones cancelled ─► the wanted sound ─► level ─► limiter ─► out
//
// Both curves are chains of second-order filters, worked in 64 bits. Their coefficients are fitted to the analogue curve, so a band
// near the top of hearing is as wide as it is drawn, at any sample rate. A change is faded in over 20 ms: a band can be dragged while
// the song plays. What a boost pushes over the top is caught by a limiter that sees it coming 4 ms ahead and lets go again at once; the
// song around it stays as loud as it was made. With no boost, the limiter does nothing at all.
//
// Read for this: Bristow-Johnson's Audio EQ Cookbook; M. Vicanek, Matched Second Order Digital Filters; G. Luff, Designing a
// straightforward limiter; ITU-R BS.1770; and for the curves of headphones, J. Pasanen's AutoEq and the papers of S. Olive and T. Welti.

import Foundation
import os
import simd
import Synchronization

// ---------- Bands and curves ----------

/// One place where a curve is bent.
struct Band: Codable, Sendable, Hashable {
    enum Kind: String, Codable, Sendable, CaseIterable { case bell, low, high, lowCut, highCut }
    var kind = Kind.bell
    var pitch: Double                    // Hz
    var gain = 0.0                       // dB; the cuts have none
    var q = 1.0                          // how narrow

    static let pitches = 20.0...20_000, gains = -15.0...15.0, widths = 0.2...10.0
    var cuts: Bool { kind == .lowCut || kind == .highCut }
    var idle: Bool { !cuts && abs(gain) < 0.05 }
    /// The band that takes away what this one does.
    var undone: Band { var b = self; b.gain = -gain; return b }

    /// What the analogue filter does at `f`: |H|².
    func power(_ f: Double) -> Double {
        let w = f / pitch, w2 = w * w, a = pow(10, gain / 40)
        func over(_ re: Double, _ im: Double, _ re2: Double, _ im2: Double) -> Double { (re * re + im * im) / max(1e-30, re2 * re2 + im2 * im2) }
        switch kind {
        case .bell: return over(1 - w2, w * a / q, 1 - w2, w / (a * q))
        case .low: let r = a.squareRoot() / q; return a * a * over(a - w2, w * r, 1 - a * w2, w * r)
        case .high: let r = a.squareRoot() / q; return a * a * over(1 - a * w2, w * r, a - w2, w * r)
        case .lowCut: return over(-w2, 0, 1 - w2, w / q)
        case .highCut: return over(1, 0, 1 - w2, w / q)
        }
    }

    /// The digital filter: its poles are the analogue ones, and it lets through the same at nought, at its own pitch and at the very top.
    func filter(_ rate: Double) -> Biquad? {
        guard !idle, pitch < rate * 0.49 else { return nil }
        let a = pow(10, gain / 40), w = 2 * Double.pi * pitch / rate
        // The poles: s² + 2ζω s + ω².
        let (own, damp): (Double, Double) = switch kind {
        case .bell: (w, 1 / (2 * a * q))
        case .low: (w / a.squareRoot(), 1 / (2 * q))
        case .high: (w * a.squareRoot(), 1 / (2 * q))
        default: (w, 1 / (2 * q))
        }
        let e = exp(-damp * own), a1 = damp <= 1 ? -2 * e * cos((1 - damp * damp).squareRoot() * own) : -2 * e * cosh((damp * damp - 1).squareRoot() * own), a2 = e * e
        let p0 = (1 + a1 + a2) * (1 + a1 + a2), p1 = (1 - a1 + a2) * (1 - a1 + a2), p2 = -4 * a2
        // Where to be right, besides the two ends: at its own pitch.
        let at = min(w, 2.6), s = sin(at / 2) * sin(at / 2), c = 1 - s, m = 4 * s * c
        let z0 = p0 * power(1e-3), z1 = p1 * power(rate / 2)
        let z2 = ((p0 * c + p1 * s + p2 * m) * power(at * rate / (2 * .pi)) - z0 * c - z1 * s) / m
        let r0 = max(0, z0).squareRoot(), r1 = max(0, z1).squareRoot(), h = (r0 + r1) / 2, under = h * h + z2
        guard under >= 0 else { return cookbook(rate) }
        let b0 = (h + under.squareRoot()) / 2
        guard b0.isFinite, abs(b0) > 1e-12 else { return cookbook(rate) }
        return Biquad(b0: b0, b1: (r0 - r1) / 2, b2: -z2 / (4 * b0), a1: a1, a2: a2)
    }
    /// As it is in the cookbook: where the fit has no answer.
    private func cookbook(_ rate: Double) -> Biquad {
        let a = pow(10, gain / 40), w = 2 * Double.pi * pitch / rate, c = cos(w), al = sin(w) / (2 * q), r = 2 * a.squareRoot() * al
        func made(_ b0: Double, _ b1: Double, _ b2: Double, _ a0: Double, _ a1: Double, _ a2: Double) -> Biquad { Biquad(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0) }
        switch kind {
        case .bell: return made(1 + al * a, -2 * c, 1 - al * a, 1 + al / a, -2 * c, 1 - al / a)
        case .low: return made(a * ((a + 1) - (a - 1) * c + r), 2 * a * ((a - 1) - (a + 1) * c), a * ((a + 1) - (a - 1) * c - r), (a + 1) + (a - 1) * c + r, -2 * ((a - 1) + (a + 1) * c), (a + 1) + (a - 1) * c - r)
        case .high: return made(a * ((a + 1) + (a - 1) * c + r), -2 * a * ((a - 1) + (a + 1) * c), a * ((a + 1) + (a - 1) * c - r), (a + 1) - (a - 1) * c + r, 2 * ((a - 1) - (a + 1) * c), (a + 1) - (a - 1) * c - r)
        case .lowCut: return made((1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + al, -2 * c, 1 - al)
        case .highCut: return made((1 - c) / 2, 1 - c, (1 - c) / 2, 1 + al, -2 * c, 1 - al)
        }
    }
}

struct Biquad: Sendable, Equatable {
    var b0, b1, b2, a1, a2: Double
    /// What it really lets through at `f`, in decibels.
    func gain(_ f: Double, _ rate: Double) -> Double {
        let s = pow(sin(.pi * f / rate), 2), c = 1 - s, m = 4 * s * c
        let n = pow(b0 + b1 + b2, 2) * c + pow(b0 - b1 + b2, 2) * s - 4 * b0 * b2 * m, d = pow(1 + a1 + a2, 2) * c + pow(1 - a1 + a2, 2) * s - 4 * a2 * m
        return 10 * log10(max(1e-30, n) / max(1e-30, d))
    }
}

extension [Band] {
    /// The whole curve at `f`, in decibels.
    func gain(at f: Double) -> Double { reduce(0) { $0 + 10 * log10(Swift.max(1e-12, $1.power(f))) } }
    var undone: [Band] { map(\.undone) }

    /// By how many decibels this curve makes music louder, as an ear hears it: every third of an octave counts as much as music usually has there, weighed as in BS.1770.
    var louder: Double {
        var with = 0.0, without = 0.0
        for i in 0..<30 {
            let f = 25 * pow(2, Double(i) / 3)
            let music = f < 100 ? -3 * log2(100 / f) : f > 1000 ? -3.5 * log2(f / 1000) : -1.5 * log2(f / 100)
            let base = music - (f > 1000 ? 5 : 0), ear = (f < 100 ? -4 * pow(log2(100 / f), 1.5) : 0) + 4 / (1 + pow(1600 / f, 3))
            let e = pow(10, (base + ear) / 10)
            without += e; with += e * pow(10, gain(at: f) / 10)
        }
        return 10 * log10(with / without)
    }
    /// The highest it goes, in decibels.
    var top: Double { (0..<120).reduce(-99) { Swift.max($0, gain(at: 20 * pow(1000, Double($1) / 119))) } }
}

// ---------- What is asked of it ----------

/// Everything the engine is to do, worked out for one sample rate. Made off the sound's thread, and never changed after.
final class SoundPlan: Sendable {
    let filters: [Biquad], gain: Double, boosts: Bool
    static let most = 96

    /// `level` in decibels.
    init(_ bands: [Band], level: Double, rate: Double) {
        filters = Array(bands.compactMap { $0.filter(rate) }.prefix(Self.most))
        gain = pow(10, level / 20)
        boosts = bands.contains { !$0.idle } && bands.top + level > 0.01 || level > 0.01
    }
}

// ---------- The engine ----------

/// The sound of one song goes through one of these. `set` may be called from anywhere; `work` only from the thread the sound is on, where nothing waits and nothing is allocated.
final class Crescendo: @unchecked Sendable {
    private struct Wish { var plan: SoundPlan?, serial = 0 }
    private let wish = OSAllocatedUnfairLock(initialState: Wish())
    private let inHand = Atomic<Int>(0), leaving = Atomic<Int>(0)             // the plan it has in hand, and the one it is leaving
    private var kept: [(serial: Int, plan: SoundPlan)] = []                                   // so that the last of a plan is never let go on the sound's thread

    let rate: Double, channels: Int
    /// By how many samples what comes out is behind what went in.
    let late: Int
    private static let block = 128, tail = 4
    static let ceiling = 0.966                                           // -0.3 dB, so that nothing between two samples goes over either

    typealias Two = SIMD2<Double>
    private let pairs: Int
    // Two sets of filters: the one that sounds and, for 20 ms after a change, the one before it.
    private var now: SoundPlan?, before: SoundPlan?, serial = 0
    private let state: UnsafeMutablePointer<Two>, old: UnsafeMutablePointer<Two>, wet: UnsafeMutablePointer<Two>, dry: UnsafeMutablePointer<Two>
    private var fade = 0, fading: Int
    private var gain = 1.0
    /// How loud this song is made (even volume). Only for the sound's thread.
    var trim = 1.0

    // The limiter.
    private let look: Int, hold: Int, line: UnsafeMutablePointer<Two>, size: Int
    private var head = 0, count = 0
    private let least: UnsafeMutablePointer<(at: Int, gain: Double)>     // the lowest gains to come, lowest first
    private var first = 0, last = 0
    private let box1: UnsafeMutablePointer<Double>, box2: UnsafeMutablePointer<Double>, len1: Int, len2: Int
    private var sum1: Double, sum2: Double, i1 = 0, i2 = 0
    private var free = 1.0, usual = 1.0, quiet = 0, fast: Double, slow: Double, habit: Double
    private var guarding = false
    /// How far it turned the sound down, at the most, since it was last asked. For the tests and for the picture.
    private(set) var held = 1.0

    init(rate: Double, channels: Int) {
        _ = Self.between                                                 // worked out here, and not on the sound's thread
        self.rate = rate; self.channels = max(1, channels)
        pairs = (self.channels + 1) / 2
        look = max(8, Int(rate * 0.004)); hold = look + Self.tail * 2 + Int(rate * 0.008); late = look + Self.tail
        fading = max(1, Int(rate * 0.02))
        let n = pairs * SoundPlan.most * 2
        state = .allocate(capacity: n); state.initialize(repeating: .zero, count: n)
        old = .allocate(capacity: n); old.initialize(repeating: .zero, count: n)
        wet = .allocate(capacity: Self.block * pairs); wet.initialize(repeating: .zero, count: Self.block * pairs)
        dry = .allocate(capacity: Self.block * pairs); dry.initialize(repeating: .zero, count: Self.block * pairs)
        size = look + Self.tail * 4 + Self.block
        line = .allocate(capacity: size * pairs); line.initialize(repeating: .zero, count: size * pairs)
        least = .allocate(capacity: hold + 2); least.initialize(repeating: (0, 1), count: hold + 2)
        len1 = look / 2; len2 = look - look / 2 + 1
        box1 = .allocate(capacity: len1); box1.initialize(repeating: 1, count: len1)
        box2 = .allocate(capacity: len2); box2.initialize(repeating: 1, count: len2)
        sum1 = Double(len1); sum2 = Double(len2)
        fast = 1 - exp(-1 / (rate * 0.06)); slow = 1 - exp(-1 / (rate * 0.7)); habit = 1 - exp(-1 / (rate * 0.35))
    }
    deinit { state.deallocate(); old.deallocate(); wet.deallocate(); dry.deallocate(); line.deallocate(); least.deallocate(); box1.deallocate(); box2.deallocate() }

    func set(_ plan: SoundPlan) {
        wish.withLock { $0.plan = plan; $0.serial += 1; kept.append(($0.serial, plan)); let a = inHand.load(ordering: .acquiring), b = leaving.load(ordering: .acquiring), old = kept.count - 6; if old > 0 { kept = kept.enumerated().filter { $0.offset >= old || $0.element.serial == a || $0.element.serial == b }.map(\.element) } }
    }
    /// Another place in the song: nothing is left over from the last one.
    func clear() {
        let n = pairs * SoundPlan.most * 2
        for i in 0..<n { state[i] = .zero; old[i] = .zero }
        for i in 0..<size * pairs { line[i] = .zero }
        for i in 0..<len1 { box1[i] = 1 }; for i in 0..<len2 { box2[i] = 1 }
        sum1 = Double(len1); sum2 = Double(len2); first = 0; last = 0; free = 1; usual = 1; quiet = 0; fade = 0; before = nil
        if let g = now?.gain { gain = g * trim }
    }

    /// `at(c)` is where channel `c` begins; the next sample of it is `across` further.
    func work(_ frames: Int, across: Int, _ at: (Int) -> UnsafeMutablePointer<Float>?) {
        var done = 0
        while done < frames {
            let n = min(Self.block, frames - done)
            if fade == 0, let w = wish.withLockIfAvailable({ $0 }), w.serial != serial, let p = w.plan {
                serial = w.serial
                if let was = now {
                    let m = pairs * SoundPlan.most * 2
                    for i in 0..<m { old[i] = state[i] }
                    if was.filters.count != p.filters.count { for i in 0..<m { state[i] = .zero } }
                    before = was; fade = fading
                } else { gain = p.gain * trim }
                now = p
                leaving.store(inHand.load(ordering: .relaxed), ordering: .releasing); inHand.store(w.serial, ordering: .releasing)
            }
            for p in 0..<pairs {
                guard let l = at(p * 2) else { continue }
                let r = p * 2 + 1 < channels ? at(p * 2 + 1) : nil, w = wet + p * Self.block
                if let r { for i in 0..<n { w[i] = Two(Double(l[(done + i) * across]), Double(r[(done + i) * across])) } } else { for i in 0..<n { w[i] = Two(Double(l[(done + i) * across]), 0) } }
            }
            shape(n)
            limit(n)
            for p in 0..<pairs {
                guard let l = at(p * 2) else { continue }
                let r = p * 2 + 1 < channels ? at(p * 2 + 1) : nil, w = wet + p * Self.block
                for i in 0..<n { l[(done + i) * across] = Float(w[i].x) }
                if let r { for i in 0..<n { r[(done + i) * across] = Float(w[i].y) } }
            }
            done += n
        }
    }

    private func shape(_ n: Int) {
        guard let now else { return }
        if fade > 0, let was = before {
            let steps = min(n, fade)
            for p in 0..<pairs {
                let w = wet + p * Self.block, d = dry + p * Self.block
                for i in 0..<n { d[i] = w[i] }
                Self.run(was.filters, old + p * SoundPlan.most * 2, d, n); Self.run(now.filters, state + p * SoundPlan.most * 2, w, n)
                for i in 0..<steps { let k = Double(fade - i) / Double(fading); w[i] = w[i] + (d[i] - w[i]) * k }
            }
            fade -= steps
            if fade == 0 { before = nil }
        } else {
            for p in 0..<pairs { Self.run(now.filters, state + p * SoundPlan.most * 2, wet + p * Self.block, n) }
        }
        let to = now.gain * trim
        if gain != 1 || to != 1 {
            // A new level comes in over about 30 ms.
            let g = abs(to - gain) < 1e-5 ? to : gain + (to - gain) * min(1, Double(n) / (rate * 0.012)), step = (g - gain) / Double(n)
            for p in 0..<pairs { let w = wet + p * Self.block; for i in 0..<n { w[i] *= gain + step * Double(i + 1) } }
            gain = g
        }
    }
    private static func run(_ filters: [Biquad], _ s: UnsafeMutablePointer<Two>, _ x: UnsafeMutablePointer<Two>, _ n: Int) {
        for (k, f) in filters.enumerated() {
            var z1 = s[k * 2], z2 = s[k * 2 + 1]
            for i in 0..<n {
                let v = x[i], y = v * f.b0 + z1
                z1 = v * f.b1 - y * f.a1 + z2; z2 = v * f.b2 - y * f.a2
                x[i] = y
            }
            // Silence is silence: numbers too small to be heard cost time.
            if !(abs(z1.x) + abs(z1.y) + abs(z2.x) + abs(z2.y) > 1e-18) { z1 = .zero; z2 = .zero }
            if !(z1.x.isFinite && z1.y.isFinite && z2.x.isFinite && z2.y.isFinite) { z1 = .zero; z2 = .zero; for i in 0..<n { x[i] = .zero } }
            s[k * 2] = z1; s[k * 2 + 1] = z2
        }
    }

    // Between two samples a sound can go higher than either: three points between them are worked out (a sinc, eight samples long).
    private static let between: [[Double]] = (1...3).map { k in
        let t = Double(k) / 4
        let w = (0..<8).map { i -> Double in let x = Double(i) - 3 - t, y = .pi * x; return (abs(x) < 1e-9 ? 1 : sin(y) / y) * (0.5 + 0.5 * cos(y / 4.5)) }
        let s = w.reduce(0, +); return w.map { $0 / s }
    }

    private func limit(_ n: Int) {
        // Into the line, and how high it goes.
        var top = 0.0
        for p in 0..<pairs { let w = wet + p * Self.block; var m = Two.zero; for i in 0..<n { m = simd_max(m, simd_abs(w[i])) }; top = max(top, m.x, m.y) }
        if now?.boosts == true || before?.boosts == true || trim > 1.001 { guarding = true } else if free > 0.9999, sum2 > Double(len2) - 1e-6 { guarding = false }
        let calm = !guarding || (top < Self.ceiling * 0.7 && quiet > hold + look && free > 0.99999)
        let fine = rate < 80_000
        for i in 0..<n {
            let h = (head + i) % size
            for p in 0..<pairs { line[p * size + h] = wet[p * Self.block + i] }
            var g = 1.0
            if !calm {
                // How high it goes around the sample `tail` back.
                var high = 0.0
                for p in 0..<pairs {
                    let l = line + p * size, c = simd_abs(l[(h - Self.tail + size) % size]); high = max(high, c.x, c.y)
                    if fine, max(c.x, c.y) > Self.ceiling * 0.6 {
                        for f in Self.between { var y = Two.zero; for k in 0..<8 { y += l[(h - 7 + k + size) % size] * f[k] }; y = simd_abs(y); high = max(high, y.x, y.y) }
                    }
                }
                let want = high > Self.ceiling ? Self.ceiling / high : 1
                quiet = want < 1 ? 0 : quiet + 1
                // The lowest of what is wanted from here to `hold` back.
                let ring = hold + 2
                while last > first, least[(last - 1) % ring].gain >= want { last -= 1 }
                least[last % ring] = (count, want); last += 1
                while least[first % ring].at <= count - hold { first += 1 }
                let low = least[first % ring].gain
                // It lets go quickly up to where it has mostly been of late, and from there slowly: no pumping when all of a song is loud.
                usual += (low - usual) * habit
                free = low < free ? low : free + (low - free) * (free < usual ? fast : slow)
                // Smoothed over the time it sees ahead, so that it is down exactly when the peak comes.
                sum1 += free - box1[i1]; box1[i1] = free; i1 = i1 + 1 == len1 ? 0 : i1 + 1
                let a = sum1 / Double(len1)
                sum2 += a - box2[i2]; box2[i2] = a; i2 = i2 + 1 == len2 ? 0 : i2 + 1
                g = min(1, sum2 / Double(len2))
            } else { quiet = min(quiet + 1, 1 << 30) }
            count += 1
            held = min(held, g)
            let o = (h - late + size) % size
            for p in 0..<pairs { wet[p * Self.block + i] = line[p * size + o] * g }
            if guarding, g < 1 { for p in 0..<pairs { wet[p * Self.block + i] = simd_clamp(wet[p * Self.block + i], Two(-1, -1), Two(1, 1)) } }
        }
        head = (head + n) % size
        if calm, last > first { first = 0; last = 0; for i in 0..<len1 { box1[i] = 1 }; for i in 0..<len2 { box2[i] = 1 }; sum1 = Double(len1); sum2 = Double(len2); free = 1; usual = 1 }
    }
    func lowest() -> Double { let h = held; held = 1; return h }
}
