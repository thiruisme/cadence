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

/// A colour as three numbers, so a palette can be kept between runs.
struct RGB: Sendable, Equatable, Codable {
    var r: Double, g: Double, b: Double
    init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    init(hue: Double, sat: Double, val: Double) {
        var cr: CGFloat = 0, cg: CGFloat = 0, cb: CGFloat = 0
        UIColor(hue: hue, saturation: sat, brightness: val, alpha: 1).getRed(&cr, green: &cg, blue: &cb, alpha: nil)
        self.init(Double(cr), Double(cg), Double(cb))
    }
    var color: Color { Color(.displayP3, red: r, green: g, blue: b) }          // the numbers are taken as this display's own, wider colours
    var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
    static let white = RGB(1, 1, 1), black = RGB(0.06, 0.06, 0.06)
}

struct Palette: Sendable, Equatable, Codable {
    var accentRGB = RGB(1, 0.48, 0.27)              // the orange Cadence wears when a cover has no colour of its own
    // The player is a poster in five flat inks: the colour of the cover, a deep one to go with it,
    // a loud one against both, a pale one for the letters and a near-black one for everything's edges.
    var poster = [RGB(0.90, 0.88, 0.84), RGB(0.50, 0.49, 0.47), RGB(1, 0.27, 0.10), RGB(1, 0.985, 0.95), RGB(0.075, 0.07, 0.075)]

    var accent: Color { accentRGB.color }
    var base: Color { poster[0].color }
    var shade: Color { poster[1].color }
    var hot: Color { poster[2].color }
    var pale: Color { poster[3].color }
    var ink: Color { poster[4].color }

    /// Five inks from one hue, and a second if the cover has one well away from it.
    static func inks(hue h: Double, sat: Double, val: Double, second: Double?) -> [RGB] {
        func turn(_ x: Double) -> Double { x - floor(x) }
        // A full cyan is a screen's colour and not an ink's: the nearer to it, the more is held back.
        let most = 0.92 - 0.36 * max(0, 1 - abs(h - 0.52) / 0.10)
        let s = min(most, max(0.74, sat)), green = h > 0.19 && h < 0.42, v = min(green ? 0.80 : 0.97, max(green ? 0.68 : 0.84, val))          // green is the one hue that turns to neon when it is light
        var loud = turn(second ?? h + 0.42)
        if loud > 0.23, loud < 0.45 { loud = 0.18 }                  // a pure green is a warning light: a yellow with some lime in it instead
        if loud >= 0.45, loud < 0.59 { loud = 0.60 }                 // and a pure cyan is a screen's colour, not an ink's: cornflower blue
        let base = RGB(hue: h, sat: s, val: v)
        // The deep one leans towards blue or purple, as a shadow does; the loud one is lifted until it stands off the first.
        // Not a turquoise: its shadow would be a full blue that is nowhere on the cover, so it stays a deep teal.
        let teal = h > 0.42 && h < 0.57
        let deep = RGB(hue: teal ? h - 0.01 : turn(h + (h > 0.12 && h < 0.66 ? 0.07 : -0.06)), sat: 0.92, val: green ? 0.34 : teal ? 0.40 : base.luminance > 0.45 ? 0.62 : 0.44)
        var hot = RGB(hue: loud, sat: loud == 0.60 ? 0.48 : 0.80, val: 0.98)
        if abs(hot.luminance - base.luminance) < 0.12 {
            // As light as the first: a darker one on a light ground; on a dark one the next hue that is lighter, a red going to orange, before one is made pale.
            if base.luminance > 0.45 { hot = RGB(hue: loud, sat: 0.86, val: 0.74) } else {
                let other = [0.03, 0.05, 0.07, 0.09].lazy.map { RGB(hue: turn(loud + (loud < 0.17 || loud > 0.75 ? $0 : -$0)), sat: 0.80, val: 0.98) }.first { $0.luminance - base.luminance >= 0.12 }
                hot = other ?? RGB(hue: loud, sat: 0.50, val: 1)
            }
        }
        return [base, deep, hot, RGB(hue: loud, sat: 0.09, val: 1), RGB(hue: h, sat: 0.62, val: 0.12)]
    }

    /// Music without a cover: colours from the album's name (the same hue its made-up cover is printed in).
    static func named(_ name: String) -> Palette {
        let h = nameHue(name)
        var p = Palette()
        p.accentRGB = RGB(hue: h, sat: 0.55, val: 0.95)
        p.poster = inks(hue: h, sat: 0.9, val: 0.95, second: nil)
        return p
    }
    static func nameHue(_ name: String) -> Double {
        var h: UInt32 = 2166136261
        for b in name.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return Double(h % 360) / 360
    }
}

final class ArtStore: Sendable {
    static let shared = ArtStore()
    private let thumbs = PictureCache()
    private let palettes = PaletteBook()
    private let loader = ArtLoader()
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
        if cg == nil { blank.withLock { _ = $0.insert(t.artKey) } }
        return cg
    }
    private func isBlank(_ t: Track) -> Bool { blank.withLock { $0.contains(t.artKey) } }

    func cachedPalette(_ t: Track?) -> Palette? {
        guard let t else { return nil }
        return !t.hasArt || isBlank(t) ? Palette.named(t.albumName) : palettes[t.artKey]
    }

    func palette(_ t: Track?, _ priority: TaskPriority = .userInitiated) async -> Palette {
        guard let t else { return Palette() }
        guard t.hasArt else { return Palette.named(t.albumName) }
        if let hit = palettes[t.artKey] { return hit }
        guard let cg = await cgImage(t, px: 160, priority) else { return Palette.named(t.albumName) }
        let p = Self.colours(of: cg)
        palettes[t.artKey] = p
        return p
    }

    /// Finds the colours of every cover that has none yet, one after the other, so that pages open in their own. `tracks`: all there are.
    func warm(_ tracks: [Track]) {
        Task.detached(priority: .utility) { [self] in
            let all = Set(tracks.map(\.artKey))
            var seen = Set<String>(), new = 0
            for t in tracks where t.hasArt && seen.insert(t.artKey).inserted && palettes[t.artKey] == nil {
                _ = await palette(t, .utility)
                new += 1
                if new % 60 == 0 { palettes.save(only: all) }          // a large library takes a while, and may be left before the end
            }
            palettes.save(only: all)
        }
    }

    /// Out of sight the app keeps hardly any pictures: what is small in memory is left to play on.
    func rest(_ on: Bool) { thumbs.hold(on ? 6 : PictureCache.full) }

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
        var p = Palette()
        let all = (0..<bins).map(around), order = all.indices.sorted { all[$0].w > all[$1].w }
        guard let first = order.first, sum > 0.012 else { return p }
        var c = hsb(all[first])
        // A dark yellow is seen as an olive green; printed as light as an ink it would be gold. So it goes towards the green it is seen as.
        if c.h > 0.11, c.h < 0.24, c.v < 0.6 { c.h += 0.09 * min(1, (0.6 - c.v) / 0.2) }
        var a = RGB(hue: c.h, sat: min(0.9, max(0.45, c.s)), val: 0.95)
        if a.luminance < 0.42 { let m = (0.42 - a.luminance) / (1 - a.luminance); a = RGB(a.r + (1 - a.r) * m, a.g + (1 - a.g) * m, a.b + (1 - a.b) * m) }
        p.accentRGB = a
        var second: Double?
        for other in order where all[other].w > all[first].w * 0.07 {
            let gap = min(abs(other - first), bins - abs(other - first))
            if gap >= 8 { second = hsb(all[other]).h; break }
        }
        p.poster = Palette.inks(hue: c.h, sat: c.s * 1.2, val: c.v * 1.2, second: second)
        return p
    }
}

/// The colours found so far, kept between runs. The number in the file's name goes up when the way of finding them changes.
private final class PaletteBook: Sendable {
    private static let file = URL.cachesDirectory.appending(path: "inks-3.json")
    private let book: OSAllocatedUnfairLock<(all: [String: Palette], unsaved: Bool)>
    init() {
        for old in 1...2 { try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: "inks-\(old).json")) }
        let kept = (try? Data(contentsOf: Self.file)).flatMap { try? JSONDecoder().decode([String: Palette].self, from: $0) }
        book = .init(initialState: (kept ?? [:], false))
    }
    subscript(key: String) -> Palette? {
        get { book.withLock { $0.all[key] } }
        set { book.withLock { $0.all[key] = newValue; $0.unsaved = true } }
    }
    /// Written down when there is anything new, and without the covers that are no longer there.
    func save(only keys: Set<String>) {
        let all: [String: Palette]? = book.withLock { b in
            guard b.unsaved else { return nil }
            b.unsaved = false
            b.all = b.all.filter { keys.contains($0.key) }
            return b.all
        }
        if let all { try? JSONEncoder().encode(all).write(to: Self.file, options: .atomic) }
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
    private var running: [String: Task<CGImage?, Never>] = [:]

    func load(_ t: Track, px: Int, _ priority: TaskPriority) async -> CGImage? {
        let k = "\(t.artKey)#\(px)"
        if let task = running[k] { return await task.value }
        let task = Task.detached(priority: priority) { await Self.decode(t, px: px) }
        running[k] = task
        let result = await task.value
        running[k] = nil
        return result
    }

    /// The cover, `px` pixels wide and as high. One that is not square is cut to its middle here, for everybody: lists, player, lock screen and colours.
    private static func decode(_ t: Track, px: Int) async -> CGImage? {
        var data: Data?
        switch t.art {
        case .none: return nil
        case .file(let rel): data = try? Data(contentsOf: Library.musicRoot.appending(path: rel), options: .mappedIfSafe)
        case .embedded:
            guard let url = t.url else { return nil }
            data = await Embedded.cover((try? await AVURLAsset(url: url).load(.metadata)) ?? [], url)
        case .media(let id):
            let q = MPMediaQuery.songs()
            q.addFilterPredicate(MPMediaPropertyPredicate(value: NSNumber(value: id), forProperty: MPMediaItemPropertyPersistentID))
            // Unpacked here and at this size: left to the list, that would be done while it scrolls.
            guard let img = q.items?.first?.artwork?.image(at: CGSize(width: px, height: px)) else { return nil }
            let short = max(1, min(img.size.width, img.size.height) * img.scale), k = min(1, CGFloat(px) / short) * img.scale
            return (img.preparingThumbnail(of: CGSize(width: max(1, (img.size.width * k).rounded()), height: max(1, (img.size.height * k).rounded()))) ?? img).cgImage.flatMap(square)
        }
        guard let data, let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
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
                (ArtStore.shared.cachedPalette(track) ?? Palette.named(track.albumName)).poster[1].color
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
