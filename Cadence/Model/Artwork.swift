// Artwork — covers as small pictures for lists, as a large picture for the disc, and the colours taken from them.
//
// Nothing here runs on the main thread except looking into the memory cache. A cover is decoded
// straight to the size asked for (ImageIO), so a list of albums never holds full-size pictures.

import AVFoundation
import ImageIO
import MediaPlayer
import os
import SwiftUI
import UIKit

final class ArtStore: Sendable {
    static let shared = ArtStore()
    private let thumbs = PictureCache()
    private let palettes = PaletteBook()
    private let loader = ArtLoader()
    private let warming = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    private let blank = OSAllocatedUnfairLock(initialState: Set<String>())         // covers that turned out not to be readable: not tried again in this run

    private func key(_ t: Track, _ px: Int) -> String { "\(t.artKey)#\(px)" }

    /// The sizes covers are kept at: a request is rounded up to one of these.
    static func bucket(_ px: CGFloat) -> Int { px <= 170 ? 160 : px <= 410 ? 384 : px <= 640 ? 600 : px <= 800 ? 800 : 1200 }

    func cached(_ t: Track?, px: Int) -> UIImage? {
        guard let t, t.hasArt else { return nil }
        return thumbs[key(t, px)]
    }

    func image(_ t: Track?, px: Int) async -> UIImage? {
        guard let t, t.hasArt else { return nil }
        let k = key(t, px)
        if let hit = thumbs[k] { return hit }
        guard let cg = await cgImage(t, px: px) else { return nil }
        let img = UIImage(cgImage: cg)
        thumbs[k] = img
        return img
    }

    /// Covers made from a name are kept with the others.
    func keptSleeve(_ id: String) -> UIImage? { thumbs["sleeve " + id] }
    func sleeve(_ name: String, id: String, px: Int) async -> UIImage? {
        if let hit = keptSleeve(id) { return hit }
        guard let img = await Task.detached(priority: .userInitiated, operation: { Sleeve.full(name, px: px).map { UIImage(cgImage: $0) } }).value else { return nil }
        thumbs["sleeve " + id] = img
        return img
    }

    func cgImage(_ t: Track?, px: Int, _ priority: TaskPriority = .userInitiated) async -> CGImage? {
        guard let t, t.hasArt, !isBlank(t) else { return nil }
        let cg = await loader.load(t, px: px, priority)
        if cg == nil, !t.isServed, !Task.isCancelled { blank.withLock { _ = $0.insert(t.artKey) } }          // a server's may only be out of reach
        return cg
    }
    private func isBlank(_ t: Track) -> Bool { blank.withLock { $0.contains(t.artKey) } }

    func cachedPalette(_ t: Track?) -> Palette? {
        guard let t else { return nil }
        return !t.hasArt || isBlank(t) ? named(t.albumName) : palettes[t.artKey]
    }
    /// Music without a cover: colours from the album's name, in the style that is set.
    func named(_ name: String) -> Palette { palettes.worn(name) }

    func palette(_ t: Track?, _ priority: TaskPriority = .userInitiated) async -> Palette {
        guard let t else { return Palette() }
        guard t.hasArt else { return named(t.albumName) }
        if let hit = palettes[t.artKey] { return hit }
        guard let cg = await cgImage(t, px: 160, priority) else { return named(t.albumName) }
        let p = Self.colours(of: cg)
        palettes[t.artKey] = p
        // The other ways take ten times as long: nobody waits for them who does not use them.
        if palettes.isPlain { Task.detached(priority: .utility) { [palettes] in palettes.keep(t.artKey, Picker.all(cg)) }; return p }
        palettes.keep(t.artKey, await Task.detached(priority: priority) { Picker.all(cg) }.value)
        return palettes[t.artKey] ?? p
    }

    /// Which of the ways of finding colours is used, and how they are printed. What was found on the covers stays; only the inks are made anew.
    func print(_ pick: Pick, _ style: Style) { palettes.print(pick, style) }
    /// A cover as another choice would print it, for the page where that is chosen; nil as long as it has not been looked at in all of the ways.
    func palette(_ t: Track, _ pick: Pick, _ style: Style) -> Palette? { !t.hasArt || isBlank(t) ? Palette.worn(t.albumName, style) : palettes.mixed(t.artKey, pick, style) }
    /// Looks at a cover in all of the ways, if that has not been done.
    func look(_ t: Track, _ priority: TaskPriority = .userInitiated) async {
        guard t.hasArt, !palettes.isWhole(t.artKey), let cg = await cgImage(t, px: 160, priority) else { return }
        if palettes.plain(t.artKey) == nil { palettes[t.artKey] = Self.colours(of: cg) }
        palettes.keep(t.artKey, await Task.detached(priority: priority) { Picker.all(cg) }.value)
    }

    /// Finds the colours of every cover that has none yet, one after the other, so that pages open in their own. `tracks`: all there are.
    func warm(_ tracks: [Track]) {
        let task = Task.detached(priority: .utility) { [self] in
            let all = Set(tracks.map(\.artKey))
            var seen = Set<String>(), new = 0
            for t in tracks where t.hasArt && seen.insert(t.artKey).inserted && !palettes.isWhole(t.artKey) {
                guard !Task.isCancelled else { return }
                if t.isServed, StreamDesk.shared.way != .free { continue }          // a cover from a server is only fetched ahead where that costs nothing
                await look(t, .utility)
                new += 1
                if new % 60 == 0 { palettes.save(only: all) }          // a large library takes a while, and may be left before the end
            }
            palettes.save(only: all)
        }
        warming.withLock { w in w?.cancel(); w = task }          // one library after another: only the last counts
    }

    /// Out of sight the app keeps hardly any pictures: what is small in memory is left to play on.
    func rest(_ on: Bool) { thumbs.hold(on ? 6 : PictureCache.full); PosterText.rest(on) }

    /// The colours a cover gives the app: an accent for the lists (its strongest hue, lifted until it reads on a dark screen), and
    /// five inks, led by the same hue. What counts is how much colour there is, not how much room it takes: a small strong
    /// green goes before a wall of beige. Faint or dark covers have a hue too, and it is printed as strong as any other;
    /// only one that is grey through and through keeps the plain inks.
    static func colours(of image: CGImage) -> Palette {
        let n = 64, bins = 36
        guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return Palette() }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let bytes = ctx.data else { return Palette() }
        let px = [UInt8](UnsafeRawBufferPointer(start: bytes, count: n * n * 4))
        var sum = 0.0                                                     // how much colour there is, all in all
        for i in stride(from: 0, to: px.count, by: 4) { sum += Double(max(px[i], px[i + 1], px[i + 2]) - min(px[i], px[i + 1], px[i + 2])) / 255 / Double(n * n) }
        typealias Bin = (w: Double, k: Double, r: Double, g: Double, b: Double)
        var hues = [Bin](repeating: (0, 0, 0, 0, 0), count: bins)          // w: how much of the hue there is; r, g, b by k, which goes by its strongest places
        for i in stride(from: 0, to: px.count, by: 4) {
            let r = Double(px[i]) / 255, g = Double(px[i + 1]) / 255, b = Double(px[i + 2]) / 255
            let hi = max(r, g, b), d = hi - min(r, g, b)
            guard hi > 0.12, d > 0.03 else { continue }                    // darker or greyer than that it is what the JPEG left there
            var hue = hi == r ? (g - b) / d : hi == g ? 2 + (b - r) / d : 4 + (r - g) / d
            if hue < 0 { hue += 6 }
            // On a cover with little colour a dull blue is the light of dusk and rain, on the road and in every shadow, and not the
            // colour of anything there: the eye leaves it out.
            let light = sum < 0.06 && hue > 2.9 && hue < 4.2 && d / hi < 0.7 ? 0.05 : 1
            let bin = min(bins - 1, Int(hue / 6 * Double(bins))), w = light * d * (d / hi).squareRoot() * (0.2126 * r + 0.7152 * g + 0.0722 * b + 0.02), k = w * d
            hues[bin].w += w; hues[bin].k += k; hues[bin].r += r * k; hues[bin].g += g * k; hues[bin].b += b * k
        }
        /// A hue with its neighbours: the borders between the bins are nobody's.
        func around(_ i: Int) -> Bin {
            [-2, -1, 0, 1, 2].reduce(into: (0, 0, 0, 0, 0) as Bin) { s, o in
                let x = hues[(i + o + bins) % bins], m = [1, 0.7, 0.35][abs(o)]
                s.w += x.w * m; s.k += x.k * m; s.r += x.r * m; s.g += x.g * m; s.b += x.b * m
            }
        }
        func hsb(_ c: Bin) -> (h: Double, s: Double, v: Double) {
            let r = c.r / c.k, g = c.g / c.k, b = c.b / c.k
            let hi = max(r, g, b), d = hi - min(r, g, b)
            var h = 0.0
            if d > 0.0001 { h = hi == r ? (g - b) / d : (hi == g ? 2 + (b - r) / d : 4 + (r - g) / d) }
            if h < 0 { h += 6 }
            return (h / 6, hi <= 0 ? 0 : d / hi, hi)
        }
        let all = (0..<bins).map(around), order = all.indices.sorted { all[$0].w > all[$1].w }
        guard let first = order.first, sum > 0.012, all[first].k > 0 else { return Palette() }          // a little colour everywhere, and nowhere enough to be one
        let c = hsb(all[first])
        var second: Double?
        for other in order where all[other].w > all[first].w * 0.07 {
            let gap = min(abs(other - first), bins - abs(other - first))
            if gap >= 8 { second = hsb(all[other]).h; break }
        }
        return Palette.print(hue: c.h, sat: c.s, val: c.v, second: second)
    }
}

extension Palette {
    /// The poster's inks and the accent for a colour as it is on the cover, and a second hue if there is one.
    static func print(hue: Double, sat: Double, val: Double, second: Double?) -> Palette {
        var c = (h: hue, s: sat, v: val), p = Palette()
        // A dark yellow is seen as an olive green; printed as light as an ink it would be gold. So it goes towards the green it is seen as.
        if c.h > 0.11, c.h < 0.24, c.v < 0.6 { c.h += 0.09 * min(1, (0.6 - c.v) / 0.2) }
        var a = RGB(hue: c.h, sat: min(0.9, max(0.45, c.s)), val: 0.95)
        if a.luminance < 0.42 { let m = (0.42 - a.luminance) / (1 - a.luminance); a = RGB(a.r + (1 - a.r) * m, a.g + (1 - a.g) * m, a.b + (1 - a.b) * m) }
        p.accentRGB = a
        p.poster = Palette.inks(hue: c.h, sat: c.s * 1.2, val: c.v * 1.2, second: second)
        return p
    }
}

/// The colours found so far, kept between runs: as Cadence prints them by itself, and beside that what each of the ways has found. The inks
/// of another choice are made from that when they are asked for. The number in a file's name goes up when the way of finding them changes.
private final class PaletteBook: Sendable {
    private static let file = URL.cachesDirectory.appending(path: "inks-3.json")
    private static let wrong: RGB = { let a = RGB(hue: 0, sat: 0.45, val: 0.95), l = a.luminance; guard l < 0.42 else { return a }; let m = (0.42 - l) / (1 - l); return RGB(a.r + (1 - a.r) * m, a.g + (1 - a.g) * m, a.b + (1 - a.b) * m) }()
    private static let second = URL.cachesDirectory.appending(path: "found-1.json")
    private struct Book { var all: [String: Palette], found: [String: String], unsaved = false, inks: [String: Palette] = [:], pick = Pick.strongest, style = Style.poster }
    private let book: OSAllocatedUnfairLock<Book>
    init() {
        for old in 1...2 { try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: "inks-\(old).json")) }
        let kept = (try? Data(contentsOf: Self.file)).flatMap { try? JSONDecoder().decode([String: Palette].self, from: $0) }
        // Covers almost without colour were printed red once: those are looked at again.
        let found = (try? Data(contentsOf: Self.second)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
        let d = UserDefaults.standard
        book = .init(initialState: Book(all: (kept ?? [:]).filter { $0.value.accentRGB != Self.wrong }, found: found ?? [:], pick: Pick(rawValue: d.integer(forKey: "colourPick")) ?? .strongest, style: Style(rawValue: d.integer(forKey: "colourStyle")) ?? .poster))
    }
    /// In the colours that are chosen. Set: as Cadence prints it by itself.
    subscript(key: String) -> Palette? {
        get { book.withLock { b in
            if b.pick == .strongest, b.style == .poster { return b.all[key] }
            if let hit = b.inks[key] { return hit }
            let p = Self.mixed(b, key, b.pick, b.style); b.inks[key] = p; return p
        } }
        set { book.withLock { $0.all[key] = newValue; $0.unsaved = true } }
    }
    private static func mixed(_ b: Book, _ key: String, _ pick: Pick, _ style: Style) -> Palette? {
        if pick == .strongest, style == .poster { return b.all[key] }
        guard let f = b.found[key].flatMap(read), !f.isEmpty else { return nil }
        return Palette(f.indices.contains(pick.rawValue) ? f[pick.rawValue] : f[0], style)
    }
    func mixed(_ key: String, _ pick: Pick, _ style: Style) -> Palette? { Self.mixed(book.withLock { $0 }, key, pick, style) }
    func plain(_ key: String) -> Palette? { book.withLock { $0.all[key] } }
    var isPlain: Bool { book.withLock { $0.pick == .strongest && $0.style == .poster } }
    func isWhole(_ key: String) -> Bool { book.withLock { $0.all[key] != nil && $0.found[key] != nil } }
    func worn(_ name: String) -> Palette {
        book.withLock { b in
            if b.style == .poster { return Palette.named(name) }
            if let hit = b.inks["name " + name] { return hit }
            let p = Palette.worn(name, b.style); b.inks["name " + name] = p; return p
        }
    }
    func print(_ p: Pick, _ s: Style) { book.withLock { b in guard b.pick != p || b.style != s else { return }; b.pick = p; b.style = s; b.inks = [:] } }
    func keep(_ key: String, _ f: [[RGB]]) { let t = Self.text(f); book.withLock { $0.found[key] = t; $0.inks[key] = nil; $0.unsaved = true } }

    /// Six digits a colour, one way after the other: a library of a thousand albums comes to 200 KB.
    private static func text(_ f: [[RGB]]) -> String { f.map { $0.map { c in [c.r, c.g, c.b].map { let v = String(Int((min(1, max(0, $0)) * 255).rounded()), radix: 16); return v.count < 2 ? "0" + v : v }.joined() }.joined() }.joined(separator: "/") }
    /// nil if anything else is in it: then they are looked for again.
    private static func read(_ s: String) -> [[RGB]]? {
        guard s.utf8.allSatisfy({ (47...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return s.split(separator: "/", omittingEmptySubsequences: false).map { w in
            let v = Array(w.utf8).map { Double($0 > 57 ? $0 - 87 : $0 - 48) }
            return stride(from: 0, to: v.count - 5, by: 6).map { RGB((v[$0] * 16 + v[$0 + 1]) / 255, (v[$0 + 2] * 16 + v[$0 + 3]) / 255, (v[$0 + 4] * 16 + v[$0 + 5]) / 255) }
        }
    }
    /// Written down when there is anything new, and without the covers that are no longer there.
    func save(only keys: Set<String>) {
        let kept: ([String: Palette], [String: String])? = book.withLock { b in
            guard b.unsaved else { return nil }
            b.unsaved = false
            b.all = b.all.filter { keys.contains($0.key) }; b.found = b.found.filter { keys.contains($0.key) }
            return (b.all, b.found)
        }
        guard let kept else { return }
        try? JSONEncoder().encode(kept.0).write(to: Self.file, options: .atomic)
        try? JSONEncoder().encode(kept.1).write(to: Self.second, options: .atomic)
    }
}

/// The covers in memory, as many as go into so many megabytes (NSCache does the locking, and empties itself when the phone runs short).
private final class PictureCache: @unchecked Sendable {
    static let full = 72
    private let cache = NSCache<NSString, UIImage>()
    init() { hold(Self.full) }
    func hold(_ megabytes: Int) { cache.totalCostLimit = megabytes << 20 }
    subscript(key: String) -> UIImage? {
        get { cache.object(forKey: key as NSString) }
        set { if let v = newValue { cache.setObject(v, forKey: key as NSString, cost: v.cgImage.map { $0.bytesPerRow * $0.height } ?? 1) } }
    }
}

/// Reads and decodes covers, one request per cover and size however many rows ask for it.
private actor ArtLoader {
    private struct Work { let task: Task<CGImage?, Never>, serial: Int; var wait = 1 }
    private var running: [String: Work] = [:], serial = 0

    func load(_ t: Track, px: Int, _ priority: TaskPriority) async -> CGImage? {
        let k = "\(t.artKey)#\(px)"
        let w: Work
        if let r = running[k] { running[k]!.wait += 1; w = r } else {
            serial += 1
            w = Work(task: Task.detached(priority: priority) { await Self.decode(t, px: px) }, serial: serial)
            running[k] = w
        }
        let result = await withTaskCancellationHandler { await w.task.value } onCancel: { Task { await self.leave(k, w.serial) } }
        if running[k]?.serial == w.serial { running[k] = nil }
        return result
    }
    /// A row that is gone wants nothing any more. What nobody waits for is not worked out: a list that is pulled through would leave hundreds behind.
    private func leave(_ k: String, _ n: Int) {
        guard let r = running[k], r.serial == n else { return }
        if r.wait > 1 { running[k]!.wait -= 1 } else { running[k] = nil; r.task.cancel() }
    }

    /// The cover, `px` pixels wide and as high. One that is not square is cut to its middle here, for everybody: lists, player, lock screen and colours.
    private static func decode(_ t: Track, px: Int) async -> CGImage? {
        var data: Data?
        if Task.isCancelled { return nil }
        switch t.art {
        case .none: return nil
        case .file(let rel): data = try? Data(contentsOf: Library.musicRoot.appending(path: rel), options: .mappedIfSafe)
        case .embedded:
            guard let url = t.url else { return nil }
            data = await Embedded.cover((try? await AVURLAsset(url: url).load(.metadata)) ?? [], url)
        case .served(let account, let cover): data = await StreamCovers.shared.data(account, cover, px: px)
        case .media(let id):
            let q = MPMediaQuery.songs()
            q.addFilterPredicate(MPMediaPropertyPredicate(value: NSNumber(value: id), forProperty: MPMediaItemPropertyPersistentID))
            // Unpacked here and at this size: left to the list, that would be done while it scrolls.
            guard let img = q.items?.first?.artwork?.image(at: CGSize(width: px, height: px)) else { return nil }
            let short = max(1, min(img.size.width, img.size.height) * img.scale), k = min(1, CGFloat(px) / short) * img.scale
            return (img.preparingThumbnail(of: CGSize(width: max(1, (img.size.width * k).rounded()), height: max(1, (img.size.height * k).rounded()))) ?? img).cgImage.flatMap(square)
        }
        guard !Task.isCancelled, let data, let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        // The size is asked for by the longer side, and it is the shorter one that has to be large enough.
        let about = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let w = about?[kCGImagePropertyPixelWidth] as? Double ?? 1, h = about?[kCGImagePropertyPixelHeight] as? Double ?? 1
        let long = Int((Double(px) * min(3, max(w, h) / max(1, min(w, h)))).rounded(.up))
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: long]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary).flatMap(square)
    }

    private static func square(_ cg: CGImage) -> CGImage? {
        let s = min(cg.width, cg.height)
        return cg.width == cg.height ? cg : cg.cropping(to: CGRect(x: (cg.width - s) / 2, y: (cg.height - s) / 2, width: s, height: s))
    }
}

/// The picture inside an audio file.
enum Embedded {
    /// `items`: all of the file's tags. There may be several pictures: the one called the front cover, else the first that is more than an icon.
    /// One that cannot be opened does not count.
    static func cover(_ items: [AVMetadataItem], _ url: URL) async -> Data? {
        var best: (data: Data, rank: Int)?
        for item in items where item.commonKey == .commonKeyArtwork || item.identifier == .id3MetadataAttachedPicture || item.identifier == .iTunesMetadataCoverArt {
            guard let d = (try? await item.load(.dataValue)) ?? nil, let side = side(d) else { continue }
            let kind = ((try? await item.load(.extraAttributes)) ?? [:])[AVMetadataExtraAttributeKey(rawValue: "pictureType")] as? String
            let rank = kind?.localizedCaseInsensitiveContains("front") == true ? 2 : side >= 100 ? 1 : 0
            if rank > best?.rank ?? -1 { best = (d, rank) }
            if rank == 2 { break }
        }
        if best == nil, url.pathExtension.lowercased() == "flac", let d = flac(url), side(d) != nil { return d }
        return best?.data
    }

    /// The shorter side of a picture; nil if it is none.
    private static func side(_ d: Data) -> Int? {
        guard let s = CGImageSourceCreateWithData(d as CFData, [kCGImageSourceShouldCache: false] as CFDictionary), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return min(w, h)
    }

    /// FLAC keeps its pictures in blocks of their own, which AVFoundation says nothing of. Reads the blocks' heads and the picture, not the sound.
    private static func flac(_ url: URL) -> Data? {
        guard let f = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? f.close() }
        guard (try? f.read(upToCount: 4)) == Data("fLaC".utf8) else { return nil }
        var found: Data?
        while let head = try? f.read(upToCount: 4), head.count == 4 {
            let size = Int(head[1]) << 16 | Int(head[2]) << 8 | Int(head[3])
            if head[0] & 0x7f == 6 {
                guard let b = try? f.read(upToCount: size), b.count == size else { break }
                var at = 0
                func number() -> Int { guard at + 4 <= size else { at = size; return 0 }; defer { at += 4 }; return b[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } }
                let kind = number()
                at += number(); at += number()                       // its type and its description, each after its length
                at += 16                                             // width, height, depth, colours
                let n = number()
                if n > 0, at + n <= size, kind != 1, kind != 2, found == nil || kind == 3 { found = b.subdata(in: at..<at + n) }          // 1 and 2 are icons
                if kind == 3, found != nil { break }                 // the front cover
            } else { guard let p = try? f.offset(), (try? f.seek(toOffset: p + UInt64(size))) != nil else { break } }
            if head[0] & 0x80 != 0 { break }                         // the last block before the sound
        }
        return found
    }
}

// ---------- The view ----------

/// A cover (or a sleeve made for it, Design/Sleeve) in a list, a grid or the mini player.
struct ArtView: View {
    let track: Track?
    let key: String                                // the song's artKey, see CoverTile
    let name: String
    let side: CGFloat
    @State private var held = Held()               // the picture it shows: its own as long as it is there, whatever the cache lets go
    @State private var came = 0                    // one has been loaded: look again
    @State private var missing: Wanted?            // it was said to have a cover, and has none that can be read
    @Environment(\.displayScale) private var scale
    private final class Held { var image: UIImage?, id: Wanted? }
    private struct Wanted: Hashable { var key: String, px: Int }           // at another size what it holds is shown until that has come

    var body: some View {
        let px = ArtStore.bucket(side * scale), id = Wanted(key: key, px: px), _ = came
        if held.id != id, let kept = ArtStore.shared.cached(track, px: px) { let _ = (held.image = kept, held.id = id) }
        let image = held.id?.key == key ? held.image : nil
        ZStack {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
            } else if let track, track.hasArt, missing?.key != key {
                // On its way: a flat colour of its own. Drawing a made-up cover for these few frames cost more than all the rest of a row.
                (ArtStore.shared.cachedPalette(track) ?? ArtStore.shared.named(track.albumName)).poster[1].color
            } else {
                SleeveView(name: Sleeve.name(track, name), side: side)
            }
        }
        .frame(width: side, height: side)
        .clipped()
        .task(id: id) {
            guard let track, track.hasArt, held.id != id else { return }
            let img = await ArtStore.shared.image(track, px: px)
            guard !Task.isCancelled else { return }
            if let img { held.image = img; held.id = id; came += 1 } else { missing = id }
        }
    }
}

extension Track {
    /// `-noart` on launch shows what music without covers looks like.
    #if DEBUG || TRIALS
    private static let bare = Trial.has("-noart")
    #else
    private static let bare = false
    #endif
    var hasArt: Bool { !artKey.isEmpty && !Self.bare }
}
