// SongFile: reads the sound of a song whose bytes may still be on their way.
//
// It is used like AVAudioFile, but it opens no path. Every byte it needs it asks of a `ByteSource`, which waits until the byte is
// there. (AVAudioFile takes the holes of a half-filled file for silence.) The same file is used in both apps, and it needs
// nothing of either: AudioToolbox and AVFoundation only.
//
// Reading blocks. Never do it on the main thread, nor on a queue that has to go on while the network is slow.

import AudioToolbox
import AVFoundation

/// The bytes of one song, for one reader. Two readers of the same song have one each: `cancel` ends only its own waiting.
protocol ByteSource: AnyObject, Sendable {
    /// Exact, and known before anything is read.
    var size: Int64 { get }
    /// The extension its file would have: "flac", "mp3", "m4a".
    var kind: String { get }
    /// Waits until the bytes are there, and has them fetched before all others. Returns how many it gave; 0 only at the end.
    func read(_ to: UnsafeMutableRawPointer, at: Int64, count: Int) throws -> Int
    /// Whether they are there already. Never waits.
    func has(_ r: Range<Int64>) -> Bool
    /// Whoever waits in `read` gets an error now, and so does every later `read`.
    func cancel()
    /// The finished file, once all of it is there.
    var whole: URL? { get }
}

/// What the deck, the waveform and the loudness read from, whichever it is.
protocol Sounding: AnyObject {
    var length: AVAudioFramePosition { get }
    var processingFormat: AVAudioFormat { get }
    var framePosition: AVAudioFramePosition { get set }
    func read(into b: AVAudioPCMBuffer, frameCount: AVAudioFrameCount) throws
}
extension AVAudioFile: Sounding {}
extension Sounding { func read(into b: AVAudioPCMBuffer) throws { try read(into: b, frameCount: b.frameCapacity) } }

/// Thrown by a source: the server cannot be reached now, but may be again later. Anything else means that this song cannot be had.
struct Away: Error {
    static func isIt(_ e: Error) -> Bool {
        if e is Away { return true }
        guard let u = e as? URLError else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .timedOut, .internationalRoamingOff, .dataNotAllowed, .callIsActive].contains(u.code)
    }
}

final class SongFile: Sounding {
    struct Trouble: Error, CustomStringConvertible { let what: String, code: OSStatus; var description: String { "\(what) (\(code))" } }

    let processingFormat: AVAudioFormat
    let length: AVAudioFramePosition
    private let source: ByteSource, plan: Plan?
    private var main: Opened, jumped: Opened?          // jumped: opened in the middle, because what is before it has not come yet
    private var at: AVAudioFramePosition = 0, placed = true

    /// `seconds`: how long the song is said to be. Only used for an MP3 that does not say it itself: to count, all of it would have to be read. Where such a one ends is known when it ends.
    init(_ source: ByteSource, seconds: Double? = nil) throws {
        self.source = source
        plan = try Plan(source)
        main = try Opened(plan?.bare() ?? Whole(source), source.kind, nil)
        processingFormat = main.format
        length = try plan?.counted ?? (plan?.uncounted == true && seconds ?? 0 > 0 ? Int64(seconds! * main.format.sampleRate) : main.frames())
    }

    /// Only a wish until something is read: nothing is fetched for it.
    var framePosition: AVAudioFramePosition {
        get { at }
        set { at = max(0, newValue); placed = false }
    }
    /// To where it is wished. FLAC and MP3 are found from the start on, frame by frame. If that part has not come yet, the frame is looked for here instead.
    private func place() throws {
        guard !placed else { return }
        if let plan, at > Int64(processingFormat.sampleRate), !source.has(0..<plan.about(at, length)) {
            if let j = jumped, at >= j.base, source.has(plan.about(j.base, length)..<plan.about(at, length)) { try j.seek(at, lead: plan.lead) }
            else if let (bytes, base) = try plan.jump(at, length) { let o = try Opened(bytes, source.kind, processingFormat); o.base = base; o.about = plan.about; try o.seek(at, lead: plan.lead); jumped = o }
            else { jumped = nil; try main.seek(at, lead: plan.lead) }
        } else { jumped = nil; try main.seek(at, lead: plan?.lead ?? 0) }
        placed = true
    }

    func read(into b: AVAudioPCMBuffer, frameCount: AVAudioFrameCount) throws {
        b.frameLength = 0; try place()
        let most = min(frameCount, b.frameCapacity, jumped.map(\.about) ?? (plan?.isLoose == true) ? .max : AVAudioFrameCount(clamping: max(0, length - at)))          // where it is not known to the sample where we are or how long it is, the song itself says when it ends
        let n = try (jumped ?? main).read(b, most)
        b.frameLength = n; at += Int64(n)
    }

    /// Bytes for Core Audio. What went wrong in the source is kept, since Core Audio only passes on a number.
    private class Whole {
        let source: ByteSource; var trouble: Error?
        init(_ s: ByteSource) { source = s }
        var size: Int64 { source.size }
        func give(_ to: UnsafeMutableRawPointer, _ at: Int64, _ count: Int) throws -> Int { try source.read(to, at: at, count: count) }
    }
    /// A file made of a head and of the source from one place on.
    private final class Part: Whole {
        let head: Data, from: Int64
        init(_ s: ByteSource, head: Data, from: Int64) { self.head = head; self.from = from; super.init(s) }
        override var size: Int64 { Int64(head.count) + source.size - from }
        override func give(_ to: UnsafeMutableRawPointer, _ at: Int64, _ count: Int) throws -> Int {
            guard at < Int64(head.count) else { return try source.read(to, at: at - Int64(head.count) + from, count: count) }
            let n = min(count, head.count - Int(at)); head.copyBytes(to: to.assumingMemoryBound(to: UInt8.self), from: Int(at)..<Int(at) + n); return n
        }
    }

    private final class Opened {
        let bytes: Whole, format: AVAudioFormat
        var base: Int64 = 0                              // where in the song it begins
        var about = false                                // and that is only known roughly
        private let file: AudioFileID, sound: ExtAudioFileRef

        init(_ bytes: Whole, _ kind: String, _ want: AVAudioFormat?) throws {
            self.bytes = bytes
            var f: AudioFileID?, s: ExtAudioFileRef?
            func must(_ code: OSStatus, _ what: String) throws { guard code != noErr else { return }; throw bytes.trouble ?? Trouble(what: what, code: code) }
            do {
                try must(AudioFileOpenWithCallbacks(Unmanaged.passUnretained(bytes).toOpaque(), { me, at, count, to, got in
                    let b = Unmanaged<Whole>.fromOpaque(me).takeUnretainedValue()
                    var n = 0
                    do {
                        while n < Int(count), at + Int64(n) < b.size {
                            let k = try b.give(to + n, at + Int64(n), min(Int(count) - n, Int(b.size - at) - n))
                            if k <= 0 { break }; n += k
                        }
                    } catch { b.trouble = error; got.pointee = UInt32(n); return kAudioFileUnspecifiedError }
                    got.pointee = UInt32(n); return n == 0 && count > 0 ? kAudioFileEndOfFileError : noErr
                }, nil, { me in Unmanaged<Whole>.fromOpaque(me).takeUnretainedValue().size }, nil, SongFile.type(kind), &f), "not readable")
                try must(ExtAudioFileWrapAudioFileID(f!, false, &s), "not readable")
                var own = AudioStreamBasicDescription(), n = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
                try must(ExtAudioFileGetProperty(s!, kExtAudioFileProperty_FileDataFormat, &n, &own), "no format")
                format = try want ?? SongFile.format(s!, own)
                var client = format.streamDescription.pointee
                try must(ExtAudioFileSetProperty(s!, kExtAudioFileProperty_ClientDataFormat, n, &client), "not decodable")
            } catch { if let s { ExtAudioFileDispose(s) }; if let f { AudioFileClose(f) }; throw error }
            file = f!; sound = s!
        }
        deinit { ExtAudioFileDispose(sound); AudioFileClose(file) }

        func frames() throws -> Int64 {
            var v: Int64 = 0, n: UInt32 = 8; let code = ExtAudioFileGetProperty(sound, kExtAudioFileProperty_FileLengthFrames, &n, &v)
            guard code == noErr else { throw bytes.trouble ?? Trouble(what: "no length", code: code) }; return v
        }
        /// `lead`: so many samples are read before it and thrown away. A frame of an MP3 may use what several before it left over, and the decoder itself goes back too little for that.
        func seek(_ at: Int64, lead: Int64 = 0) throws {
            let to = max(0, at - base), from = max(0, to - lead)
            bytes.trouble = nil
            // Without what it needs to find the place it stays where it was, and would go on from there.
            if ExtAudioFileSeek(sound, from) != noErr, let t = bytes.trouble { throw t }
            guard to > from, let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(to - from)) else { return }
            _ = try read(b, AVAudioFrameCount(to - from))
        }
        func read(_ b: AVAudioPCMBuffer, _ most: UInt32) throws -> UInt32 {
            bytes.trouble = nil
            let wide = Int(format.streamDescription.pointee.mBytesPerFrame), out = UnsafeMutableAudioBufferListPointer(b.mutableAudioBufferList)
            let part = AudioBufferList.allocate(maximumBuffers: out.count); defer { free(part.unsafeMutablePointer) }
            var done: UInt32 = 0
            while done < most {
                // The buffer from where it is filled to: a decoder may give less at a time than it is asked for.
                for i in 0..<out.count { part[i] = AudioBuffer(mNumberChannels: out[i].mNumberChannels, mDataByteSize: (most - done) * UInt32(wide), mData: out[i].mData! + Int(done) * wide) }
                var n = most - done
                let code = ExtAudioFileRead(sound, &n, part.unsafeMutablePointer)
                guard code == noErr else { if done > 0, bytes.trouble == nil { break }; throw bytes.trouble ?? Trouble(what: "not decodable", code: code) }
                if n == 0 { break }
                done += n
            }
            return done
        }
    }

    // ---------- Into the middle of a song that is not all there ----------

    /// What a FLAC or an MP3 says of itself at its beginning: enough to find a place in it by reading a few pieces.
    private final class Plan {
        private enum Kind { case flac(info: Data, block: Int), mp3(per: Int, step: Double, toc: [UInt8]?, bytes: Int64, frames: Int64, head: UInt32, late: Int64) }
        private let source: ByteSource, kind: Kind, start: Int64          // start: where the sound begins
        private var words: [Range<Int64>] = [], large = false            // a FLAC's own few words, and whether there is a picture among them that takes long to come
        private(set) var uncounted = false                               // an MP3 without a word on its length
        private(set) var counted: Int64?                                 // one that names its frames and not its bytes: Apple's reader would count them all the same
        var isLoose: Bool { uncounted || counted != nil }

        private static func bytes(_ s: ByteSource, _ at: Int64, _ n: Int) throws -> [UInt8] {
            let n = max(0, min(n, Int(s.size - at))); var b = [UInt8](repeating: 0, count: n), got = 0
            try b.withUnsafeMutableBytes { p in while got < n { let k = try s.read(p.baseAddress! + got, at: at + Int64(got), count: n - got); if k <= 0 { break }; got += k } }
            return Array(b.prefix(got))
        }
        private static func number(_ b: ArraySlice<UInt8>) -> Int64 { b.reduce(0) { $0 << 8 | Int64($1) } }

        /// Nil: another kind of file, or one that is put together in an unusual way. Those are read from the start on.
        init?(_ s: ByteSource) throws {
            source = s
            var b = try Self.bytes(s, 0, 10), at: Int64 = 0
            if b.count == 10, b[0...2].elementsEqual("ID3".utf8) { at = 10 + b[6...9].reduce(0) { $0 << 7 | Int64($1 & 0x7f) } + (b[5] & 0x10 != 0 ? 10 : 0) }          // tags in front of the sound
            switch s.kind.lowercased() {
            case "flac":
                b = try Self.bytes(s, at, 42); at += 4
                guard b.count == 42, b[0...3].elementsEqual("fLaC".utf8), b[4] & 0x7f == 0 else { return nil }
                let info = Data(b[8...]), least = Int(b[8]) << 8 | Int(b[9]), most = Int(b[10]) << 8 | Int(b[11])
                while true {
                    let h = try Self.bytes(s, at, 4); guard h.count == 4, words.count < 2000 else { return nil }
                    let n = 4 + Self.number(h[1...3]); if h[0] & 0x7f == 6, n > SongStart.large { large = true } else { words.append(at..<at + n) }
                    at += n; if h[0] & 0x80 != 0 { break }
                }
                guard least == most, least > 0 else { return nil }
                kind = .flac(info: info, block: least)
            case "mp3":
                b = try Self.bytes(s, at, 4096)
                guard let i = b.indices.dropLast(200).first(where: { Self.frame(b, $0) != nil }), let f = Self.frame(b, i) else { return nil }
                at += Int64(i)
                let x = i + 4 + (f.two ? (f.mono ? 9 : 17) : (f.mono ? 17 : 32)), tag = String(decoding: b[x..<x + 4], as: UTF8.self)
                var toc: [UInt8]?, frames: Int64 = 0, all = s.size - at, head = at, late: Int64 = 0
                if tag == "Xing" || tag == "Info" {
                    let flags = b[x + 7]; var p = x + 8
                    if flags & 1 != 0 { frames = Self.number(b[p..<p + 4]); p += 4 }
                    if flags & 2 != 0 { all = min(all, Self.number(b[p..<p + 4])); p += 4 }
                    if flags & 4 != 0, tag == "Xing", p + 100 <= b.count { toc = Array(b[p..<p + 100]) }
                    // A server that makes it as it goes writes this at the beginning and cannot know yet how long it will be.
                    if frames == 0 { uncounted = true; toc = nil } else if flags & 2 == 0 { counted = frames * Int64(f.samples) }
                    if tag == "Info" || uncounted { head += Int64(f.bytes) }
                    // The silence its encoder put in front, which is cut off when the song is read from the start.
                    if x + 144 <= b.count, b[(x + 120)..<(x + 124)].elementsEqual("LAME".utf8) || b[(x + 120)..<(x + 123)].elementsEqual("Lav".utf8) { late = Int64(b[x + 141]) << 4 | Int64(b[x + 142] >> 4) }
                } else if b.count >= i + 40, b[(i + 36)..<(i + 40)].elementsEqual("VBRI".utf8) { return nil } else { uncounted = true }
                // Of equal frames the place of each is known; of others only about, from the table of a hundred places that is in front.
                if tag == "Xing", toc == nil, !uncounted { return nil }
                kind = .mp3(per: f.samples, step: Double(f.samples / 8 * f.rate) / Double(f.hertz), toc: toc, bytes: all, frames: frames, head: Self.fixed(b, i), late: late); at = head
            default: return nil
            }
            start = at
        }

        /// The song without its picture: Apple's reader would read all of that before the first sound.
        func bare() throws -> Whole? {
            guard large, words.reduce(0, { $0 + $1.upperBound - $1.lowerBound }) < 4 << 20 else { return nil }
            var head = Data("fLaC".utf8)
            for (i, w) in words.enumerated() { var b = try Self.bytes(source, w.lowerBound, Int(w.upperBound - w.lowerBound)); guard b.count == w.count else { return nil }; b[0] = b[0] & 0x7f | (i == words.count - 1 ? 0x80 : 0); head += b }
            return Part(source, head: head, from: start)
        }
        /// How much is read before a place, so that it sounds as if it had been read from the start on.
        var lead: Int64 { if case .mp3(let per, _, _, _, _, _, _) = kind { Int64(per) * 12 } else { 0 } }
        /// Whether a jump lands only near the moment that was meant: in an MP3 whose frames are not all of one size.
        var about: Bool { if case .mp3(_, _, let toc, _, _, _, _) = kind { toc != nil || uncounted } else { false } }
        /// About which byte of the file that moment is at: enough to know whether it has come.
        func about(_ at: Int64, _ length: Int64) -> Int64 { min(source.size, start + Int64(Double(source.size - start) * min(1, Double(at) / Double(max(1, length)) + 0.01))) }

        /// The song from a little before `at`, and which moment of it that is.
        func jump(_ at: Int64, _ length: Int64) throws -> (Whole, Int64)? {
            switch kind {
            case .flac(let info, let block):
                var low = (byte: start, frame: Int64(0)), high = (byte: source.size, frame: length), found: (byte: Int64, frame: Int64)?
                for _ in 0..<12 {
                    let share = Double(at - low.frame) / Double(max(1, high.frame - low.frame)), guess = low.byte + Int64(Double(high.byte - low.byte) * share) - (found == nil ? 24 << 10 : 8 << 10)
                    guard let f = try flac(max(low.byte, guess), high.byte, info, block) else { high.byte = max(low.byte + 1, guess); continue }
                    if f.frame <= at { if f.byte == found?.byte { break }; found = f; low = f; if at - f.frame < Int64(block) * 24 { break } } else { if f.byte >= high.byte { break }; high = f }
                    if high.byte - low.byte < 64 << 10 { break }
                }
                guard let f = found else { return nil }
                // Its own few words, for the rest of the song: how many samples follow, and no sum of all of them.
                var i = info; let left = length - f.frame
                i[13] = i[13] & 0xf0 | UInt8(left >> 32 & 15); for k in 0..<4 { i[14 + k] = UInt8(left >> (24 - 8 * k) & 255) }; for k in 18..<34 { i[k] = 0 }
                return (Part(source, head: Data("fLaC".utf8) + Data([0x80, 0, 0, 34]) + i, from: f.byte), f.frame)
            case .mp3(let per, var step, let toc, let bytes, let frames, let head, let late):
                // Some frames earlier: a frame may use what the ones before it left over.
                let n = max(0, at / Int64(per) - 14), mean = Double(bytes) / Double(max(1, length / Int64(per))), equal = toc == nil && abs(mean - step) < step * 0.02; var byte: Double
                if toc == nil, !equal { step = mean }
                if let toc {
                    let x = min(99.99, Double(n) * 100 / Double(frames)), k = Int(x), a = Double(toc[k]), b = k < 99 ? Double(toc[k + 1]) : 256
                    byte = Double(start) + (a + (b - a) * (x - Double(k))) / 256 * Double(bytes)
                } else { byte = Double(start) + Double(n) * step }
                let from = max(start, Int64(byte) - (equal ? 2 : 0)), b = try Self.bytes(source, from, 8192)
                for i in b.indices.dropLast(4) where Self.fixed(b, i) == head {
                    guard let f = Self.frame(b, i), i + f.bytes + 4 <= b.count, Self.fixed(b, i + f.bytes) == head else { continue }
                    let place = equal ? Int64(((Double(from + Int64(i) - start)) / step).rounded()) : n
                    return (Part(source, head: Data(), from: from + Int64(i)), place * Int64(per) - late)
                }
                return nil
            }
        }

        // A frame of an MP3: how long it is and what it holds.
        private static func fixed(_ b: [UInt8], _ i: Int) -> UInt32 { UInt32(b[i]) << 16 | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2] & 0x0c) }
        private static func frame(_ b: [UInt8], _ i: Int) -> (bytes: Int, samples: Int, rate: Int, hertz: Int, two: Bool, mono: Bool)? {
            guard i + 4 <= b.count, b[i] == 0xff, b[i + 1] & 0xe6 == 0xe2 else { return nil }          // the third layer only
            let v = b[i + 1] >> 3 & 3, r = Int(b[i + 2] >> 4), h = Int(b[i + 2] >> 2 & 3); guard v != 1, r > 0, r < 15, h < 3 else { return nil }
            let two = v != 3, rate = (two ? [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160] : [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320])[r] * 1000
            let hertz = [44100, 48000, 32000][h] / (v == 3 ? 1 : v == 2 ? 2 : 4), samples = two ? 576 : 1152
            return (samples / 8 * rate / hertz + Int(b[i + 2] >> 1 & 1), samples, rate, hertz, two, b[i + 3] >> 6 == 3)
        }

        /// The first frame of a FLAC from `from` on, and its first sample. Every frame says which it is, and has a checksum on it.
        private func flac(_ from: Int64, _ to: Int64, _ info: Data, _ block: Int) throws -> (byte: Int64, frame: Int64)? {
            var at = from
            while at < to {
                let b = try Self.bytes(source, at, 48 << 10); guard b.count > 32 else { return nil }
                for i in 0..<(b.count - 16) where b[i] == 0xff && b[i + 1] == 0xf8 {
                    let c = b[i + 2], d = b[i + 3]; guard c >> 4 != 0, c & 15 != 15, d >> 4 < 11, d & 1 == 0 else { continue }
                    var p = i + 4; let lead = b[p]; let more = lead < 0x80 ? 0 : (~lead).leadingZeroBitCount - 1; guard more >= 0, more <= 6, lead < 0x80 || lead >= 0xc0 else { continue }
                    var n = Int64(more == 0 ? lead : lead & (0x3f >> UInt8(more))); p += 1; var good = true
                    for _ in 0..<more { if b[p] & 0xc0 != 0x80 { good = false }; n = n << 6 | Int64(b[p] & 0x3f); p += 1 }
                    p += c >> 4 == 6 ? 1 : c >> 4 == 7 ? 2 : 0; p += c & 15 == 12 ? 1 : c & 15 == 13 || c & 15 == 14 ? 2 : 0
                    var sum: UInt8 = 0; for k in i..<p { sum ^= b[k]; for _ in 0..<8 { sum = sum & 0x80 != 0 ? sum << 1 ^ 7 : sum << 1 } }
                    if good, sum == b[p] { return (at + Int64(i), n * Int64(block)) }
                }
                at += Int64(b.count - 32)
            }
            return nil
        }
    }
    fileprivate static func format(_ s: ExtAudioFileRef, _ own: AudioStreamBasicDescription) throws -> AVAudioFormat {
        if own.mChannelsPerFrame <= 2, let f = AVAudioFormat(standardFormatWithSampleRate: own.mSampleRate, channels: own.mChannelsPerFrame) { return f }
        var n: UInt32 = 0, writable = DarwinBoolean(false)
        if ExtAudioFileGetPropertyInfo(s, kExtAudioFileProperty_FileChannelLayout, &n, &writable) == noErr, n >= UInt32(MemoryLayout<AudioChannelLayout>.size) {
            let p = UnsafeMutableRawPointer.allocate(byteCount: Int(n), alignment: 16); defer { p.deallocate() }
            if ExtAudioFileGetProperty(s, kExtAudioFileProperty_FileChannelLayout, &n, p) == noErr {
                let l = AVAudioChannelLayout(layout: p.assumingMemoryBound(to: AudioChannelLayout.self))
                if l.channelCount == own.mChannelsPerFrame { return AVAudioFormat(standardFormatWithSampleRate: own.mSampleRate, channelLayout: l) }
            }
        }
        guard let l = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | own.mChannelsPerFrame) else { throw Trouble(what: "no format", code: 0) }
        return AVAudioFormat(standardFormatWithSampleRate: own.mSampleRate, channelLayout: l)
    }

    fileprivate static func type(_ kind: String) -> AudioFileTypeID {
        switch kind.lowercased() {
        case "mp3": kAudioFileMP3Type
        case "flac": kAudioFileFLACType
        case "m4a", "alac": kAudioFileM4AType
        case "m4b", "mp4": kAudioFileMPEG4Type
        case "aac": kAudioFileAAC_ADTSType
        case "wav": kAudioFileWAVEType
        case "aif", "aiff": kAudioFileAIFFType
        case "caf": kAudioFileCAFType
        default: 0
        }
    }
}
