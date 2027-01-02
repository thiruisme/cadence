// SongStart — which bytes of a song have to be here so that it can begin at once: the index, and the first seconds of its sound.
//
// Nearly every kind of file has its cover in front of the sound, often several megabytes of it. What is needed is found in the
// file's own index, and the picture is left out:
//
//   m4a    ftyp moov( index … cover … ) mdat( sound            or with the index at the very end; of Apple Lossless the last samples too
//   flac   its words, the cover among them, then the sound
//   mp3    ID3( words … cover … ) sound … and the last 128 bytes, which are always looked at
//
// Apple's reader goes through the whole of an Ogg, Opus or plain AAC file before it gives the first sample. There the start is all of it.

import Foundation

struct SongStart: Equatable, Sendable {
    /// What has to be here.
    var need: [Range<Int64>]
    /// Where the sound begins, as far as that is known.
    var sound: Int64 = 0
    /// False: that is as far as can be told from what is here. Once it has come, it is asked again.
    var known = false

    static let seconds = 10.0
    /// So much is asked for where nothing is known yet; what is smaller than a picture's worth is not left out.
    static let probe: Int64 = 64 << 10, large: Int64 = 96 << 10
    static let unknown = SongStart(need: [0..<probe])
    /// It can only be opened when all of it is there.
    static func takesAll(_ kind: String) -> Bool { ["ogg", "opus", "aac"].contains(kind) }

    /// `peek`: so many bytes from a place on (fewer at the end of the file), or nil if they are not all here.
    static func of(_ kind: String, size: Int64, duration: Double, peek: @escaping (Int64, Int) -> [UInt8]?) -> SongStart {
        // Nothing in a file, and nothing a server says of it, is taken at its word: every length and place is held against the size before it is used.
        guard size > 0 else { return SongStart(need: [], known: true) }
        if takesAll(kind) { return SongStart(need: [0..<size], known: true) }
        let r = Reading(min(size, 1 << 40), duration.isFinite ? duration : 0, peek)
        do {
            switch kind {
            case "m4a": try r.mp4()
            case "flac": try r.flac()
            case "mp3": try r.mp3()
            case "wav", "aiff": try r.chunks(kind == "wav")
            default: r.plain()
            }
            return SongStart(need: r.need, sound: r.sound, known: true)
        } catch let m as Missing {
            r.close(m.till)
            return SongStart(need: r.need, sound: r.sound, known: false)
        } catch {
            r.plain()
            return SongStart(need: r.need, sound: 0, known: true)
        }
    }

    private struct Missing: Error { let till: Int64 }
    private struct Odd: Error {}

    private final class Reading {
        let size: Int64, duration: Double, peek: (Int64, Int) -> [UInt8]?
        var need: [Range<Int64>] = [], from: Int64 = 0, sound: Int64 = 0, till: Int64 = 0, end: Int64 = 0, tail: Int64 = 0, steps = 0
        init(_ s: Int64, _ d: Double, _ p: @escaping (Int64, Int) -> [UInt8]?) { size = s; duration = d; peek = p }

        /// Bytes that are here. If they are not, `more` says how much after them is likely to be wanted as well.
        private func get(_ at: Int64, _ n: Int, more: Int64 = SongStart.probe) throws -> [UInt8] {
            steps += 1; guard steps < 5000, at >= 0 else { throw Odd() }          // no song has so many pieces
            let k = Int(min(Int64(n), size - at)); guard k > 0 else { throw Odd() }
            guard let b = peek(at, k) else { throw Missing(till: max(at + Int64(k) + more, till)) }
            return b
        }
        /// These are of no use.
        private func skip(_ a: Int64, _ b: Int64) { if b - a > SongStart.large, a >= from { need.append(from..<a); from = b } }
        func close(_ to: Int64) { let to = min(size, to); if to > from { need.append(from..<to); from = to } }
        func plain() { need = []; from = 0; close(SongStart.probe + first(0)) }
        /// About how many bytes the first seconds take.
        private func first(_ at: Int64) -> Int64 { Int64(Double(max(0, size - at)) * min(1, SongStart.seconds * 1.3 / max(1, duration))) }
        private static func number(_ b: ArraySlice<UInt8>) -> Int64 { b.reduce(0) { $0 << 8 | Int64($1) } }
        private static func name(_ b: ArraySlice<UInt8>) -> String { String(decoding: b, as: UTF8.self) }

        // ---------- M4A ----------

        private func atom(_ at: Int64, _ end: Int64) throws -> (name: String, head: Int64, long: Int64) {
            let b = try get(at, 16); guard b.count >= 8 else { throw Odd() }
            var n = Self.number(b[0..<4]), head: Int64 = 8
            if n == 1 { guard b.count == 16 else { throw Odd() }; n = Self.number(b[8..<16]); head = 16 } else if n == 0 { n = end - at }
            guard n >= head, n <= end - at else { throw Odd() }
            return (Self.name(b[4..<8]), head, n)
        }
        func mp4() throws {
            var at: Int64 = 0, late = false
            while at + 8 <= size {
                let a = try atom(at, size)
                if a.name == "moov" {
                    try moov(at + a.head, at + a.long)
                    guard till > sound else { throw Odd() }
                    at += a.long
                    if late { if end > 0 { need.append(max(0, end - tail)..<end) }; close(size); need.append(sound..<min(size, till)); return }
                    // The heads of what lies between the index and the sound are looked at as well.
                    if sound - at > SongStart.large { close(at + 64); from = max(from, sound - 64) }
                    close(till); if end > from { need.append(max(from, end - tail)..<end) }
                    return
                }
                // Here the index comes last.
                if a.name == "mdat" { late = true; need.append(from..<at + a.head); from = at + a.long }
                at += a.long
            }
            throw Odd()
        }
        private func moov(_ a: Int64, _ end: Int64) throws {
            var at = a
            while at + 8 <= end {
                let x = try atom(at, end)
                if x.name == "trak", till == 0 {
                    guard x.long < 8 << 20 else { throw Odd() }
                    track(try get(at, Int(x.long), more: 8 << 10), Int(x.head))
                } else if x.name == "udta" || x.name == "meta" { try words(at + x.head, at + x.long, meta: x.name == "meta", deep: 0) }
                at += x.long
            }
        }
        /// Among the words is the picture.
        private func words(_ a: Int64, _ end: Int64, meta: Bool, deep: Int) throws {
            guard deep < 4 else { throw Odd() }                 // udta, meta, ilst: there is no more to it
            var at = a
            if meta, end - at >= 12, Self.name(try get(at, 12)[4..<8]) != "hdlr" { at += 4 }
            while at + 8 <= end {
                // An old list ends with four empty bytes.
                let x = try atom(at, end)
                switch x.name {
                case "meta": try words(at + x.head, at + x.long, meta: true, deep: deep + 1)
                case "ilst": try words(at + x.head, at + x.long, meta: false, deep: deep + 1)
                case "covr": skip(at + 64, at + x.long)
                default: break
                }
                at += x.long
            }
        }
        /// Where the first samples of the first track with sound lie.
        private func track(_ b: [UInt8], _ head: Int) {
            func find(_ r: Range<Int>, _ path: [String]) -> Range<Int>? {
                var at = r.lowerBound
                while at + 8 <= r.upperBound {
                    let n = Int(Self.number(b[at..<at + 4])); guard n >= 8, n <= r.upperBound - at else { return nil }
                    if Self.name(b[at + 4..<at + 8]) == path[0] { return path.count == 1 ? at + 8..<at + n : find(at + 8..<at + n, Array(path.dropFirst())) }
                    at += n
                }
                return nil
            }
            func u32(_ i: Int) -> Int { i + 4 <= b.count ? Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3]) : 0 }
            let all = head..<b.count
            guard let kind = find(all, ["mdia", "hdlr"]), kind.count >= 12, Self.name(b[kind.lowerBound + 8..<kind.lowerBound + 12]) == "soun",
                  let md = find(all, ["mdia", "mdhd"]), md.count >= 24, let table = find(all, ["mdia", "minf", "stbl"]),
                  let times = find(table, ["stts"]), times.count >= 8, let sizes = find(table, ["stsz"]), sizes.count >= 12, let runs = find(table, ["stsc"]), runs.count >= 20 else { return }
            let wide = find(table, ["co64"]), places = find(table, ["stco"]) ?? wide
            guard let places, places.count >= 12 else { return }
            let scale = u32(md.lowerBound + (b[md.lowerBound] == 1 ? 20 : 12)), want = Double(scale) * SongStart.seconds; guard scale > 0 else { return }
            // How many samples that is.
            var samples = 0, time = 0.0
            for i in 0..<min(u32(times.lowerBound + 4), (times.count - 8) / 8) {
                let n = u32(times.lowerBound + 8 + i * 8), long = Double(max(1, u32(times.lowerBound + 12 + i * 8)))
                if time + Double(n) * long >= want { samples += Int((want - time) / long) + 1; time = want; break }
                samples += n; time += Double(n) * long
            }
            // And where the last of them ends: samples lie in pieces, and the index says where each piece begins.
            let same = u32(sizes.lowerBound + 4), count = same > 0 ? min(u32(sizes.lowerBound + 8), Int(size) / same + 1) : min(u32(sizes.lowerBound + 8), (sizes.count - 12) / 4)
            let pieces = min(u32(places.lowerBound + 4), (places.count - 8) / (wide == places ? 8 : 4)), kinds = min(u32(runs.lowerBound + 4), (runs.count - 8) / 12)
            samples = min(samples, count)
            func long(_ r: Range<Int>) -> Int64 { same > 0 ? Int64(r.count) * Int64(same) : r.reduce(0) { $0 + Int64(u32(sizes.lowerBound + 12 + $1 * 4)) } }
            func place(_ k: Int) -> Int64? {
                let p = wide == places ? Int64(u32(places.lowerBound + 8 + k * 8)) << 32 | Int64(u32(places.lowerBound + 12 + k * 8)) : Int64(u32(places.lowerBound + 8 + k * 4))
                return p >= 0 && p < size ? p : nil
            }
            var sample = 0, run = 0, first = Int64.max, last: Int64 = 0
            for k in 0..<pieces where sample < samples {
                while run + 1 < kinds, u32(runs.lowerBound + 8 + (run + 1) * 12) <= k + 1 { run += 1 }
                let n = min(u32(runs.lowerBound + 12 + run * 12), count - sample)
                guard n > 0 else { break }; guard let p = place(k) else { return }
                first = min(first, p); last = max(last, p + long(sample..<sample + min(n, samples - sample))); sample += n
            }
            guard last > first, last <= size else { return }
            if let what = find(table, ["stsd"]), what.count >= 16, Self.name(b[what.lowerBound + 12..<what.lowerBound + 16]) == "alac", pieces > 0 {
                // The last piece, and how long it is.
                let n = min(u32(runs.lowerBound + 12 + (kinds - 1) * 12), count), k = pieces - 1
                end = place(k).map { $0 + long(count - n..<count) } ?? 0
                tail = Int64(same > 0 ? same : u32(sizes.lowerBound + 8 + count * 4)) + 64
                if end > size { end = 0 }
            }
            sound = first; till = last + 24 << 10
        }

        // ---------- The others ----------

        /// How long the tags in front are. 0: there are none.
        private func tag(_ b: [UInt8]) -> Int64 { b.count >= 10 && Self.name(b[0..<3]) == "ID3" ? 10 + b[6...9].reduce(0) { $0 << 7 | Int64($1 & 0x7f) } + (b[5] & 0x10 != 0 ? 10 : 0) : 0 }

        func flac() throws {
            var at = tag(try get(0, 10))
            guard Self.name(try get(at, 4)[...]) == "fLaC" else { throw Odd() }
            at += 4
            while true {
                let h = try get(at, 4, more: from > 0 ? first(at) : SongStart.probe); guard h.count == 4 else { throw Odd() }
                let long = Self.number(h[1...3])
                if h[0] & 0x7f == 6 { skip(at + 256, at + 4 + long) }
                at += 4 + long
                if h[0] & 0x80 != 0 { break }
            }
            guard at < size else { throw Odd() }
            sound = at; close(at + first(at) + SongStart.probe)
        }
        func mp3() throws {
            let b = try get(0, 10), end = tag(b)
            if end > SongStart.large, end < size {
                let old = b[3] == 2, head: Int64 = old ? 6 : 10; var at: Int64 = 10
                while b[5] & 0x40 == 0, at + head < end {
                    let h = try get(at, Int(head), more: from > 0 ? end - at + first(end) : SongStart.probe)
                    if h[0] == 0 { break }
                    let n = old ? Self.number(h[3..<6]) : b[3] == 4 ? h[4..<8].reduce(0) { $0 << 7 | Int64($1 & 0x7f) } : Self.number(h[4..<8])
                    guard at + head + n <= end else { break }
                    if Self.name(h[0..<(old ? 3 : 4)]) == (old ? "PIC" : "APIC") { skip(at + 1024, at + head + n) }
                    at += head + n
                }
                // What follows is empty, or nothing we understand.
                skip(at + 2048, end)
            }
            sound = min(end, size - 1); close(sound + first(sound) + SongStart.probe)
            if from < size - 128 { need.append(size - 128..<size) }
        }
        /// WAV and AIFF: pieces with a name and a length, one of them the sound.
        func chunks(_ little: Bool) throws {
            var at: Int64 = 12
            while at + 8 < size {
                let h = try get(at, 8), n = Self.number(little ? ArraySlice(h[4..<8].reversed()) : h[4..<8]), name = Self.name(h[0..<4])
                if name == "data" || name == "SSND" {
                    sound = at; close(at + first(at) + SongStart.probe)
                    let end = at + 8 + n + n % 2
                    if end > from, end + 8 < size { need.append(end..<min(size, end + 2048)) }
                    return
                }
                skip(at + 64, at + 8 + n); at += 8 + n + n % 2
            }
            throw Odd()
        }
    }
}
