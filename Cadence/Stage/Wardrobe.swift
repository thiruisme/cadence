// Wardrobe — what the songs that can be on stage need: their cover, their name in poster letters,
// their credits, and their score. All of it is made off the main thread ahead of time, kept
// only for the songs a swipe can reach, and announced when it arrives.

import Metal
import UIKit

private struct Carried<T>: @unchecked Sendable { let value: T }

@MainActor
final class Wardrobe {
    private let device: MTLDevice
    private var covers: [String: MTLTexture] = [:]
    private var titles: [String: TypeArt] = [:]
    private var prints: [String: Credits] = [:]
    private var scores: [String: Score] = [:]
    private var maps: [String: SongMap] = [:]
    private struct Work { let serial: Int, stop: () -> Void }
    private var serial = 0, plain: Set<String> = []                     // `plain`: covers that stand in for one which could not be had
    private var loading: [String: Work] = [:]
    private var dressed: [String: Track] = [:]                          // the songs as they were when this was made for them
    struct Room: Equatable, Sendable {
        var title = CGSize.zero, print = Credits.Room()
        var plain: Room { var r = self; r.print.signs = Credits.heart; return r }          // only a server's song has a sign for its download
    }
    private var fits: [String: Room] = [:]                              // the size each of these was made for
    private var rooms: [Room] = [], scale: CGFloat = 3                // one for each way the page can be laid out
    var changed: (() -> Void)?

    init(device: MTLDevice) { self.device = device }

    /// The room a song's name has to fill, and its credits. What was set for another size is set again.
    func room(_ r: [Room], scale: CGFloat) {
        guard r != rooms || scale != self.scale else { return }
        rooms = r; self.scale = scale          // what there is stays on the page until the new is made
    }

    /// Songs with a cover share it by `artKey`; music without one gets a picture made from its album's name.
    private func key(_ t: Track) -> String { t.hasArt ? t.artKey : "P|\(t.albumName)" }

    func cover(_ t: Track?) -> MTLTexture? { t.flatMap { covers[key($0)] } }
    func title(_ t: Track?, _ room: Int = 0) -> TypeArt? { t.flatMap { titles["\(room)|\($0.id)"] } }
    func print(_ t: Track?, _ room: Int = 0) -> Credits? { t.flatMap { prints["\(room)|\($0.id)"] } }
    func score(_ t: Track?) -> Score? { t.flatMap { scores[$0.id] } }
    func map(_ t: Track?) -> SongMap? { t.flatMap { maps[$0.id] } }

    /// The songs a swipe can reach from here: what was made for any other goes, and what is being worked out for one is given up.
    func keep(_ tracks: [Track]) {
        let art = Set(tracks.map(key)), ids = Set(tracks.map(\.id))
        covers = covers.filter { art.contains($0.key) }
        titles = titles.filter { ids.contains(String($0.key.dropFirst(2))) }
        prints = prints.filter { ids.contains(String($0.key.dropFirst(2))) }
        fits = fits.filter { ids.contains(String($0.key.dropFirst(3))) }
        scores = scores.filter { ids.contains($0.key) }
        maps = maps.filter { ids.contains($0.key) }
        dressed = dressed.filter { ids.contains($0.key) }
        plain = plain.filter { art.contains($0) }
        for (k, w) in loading where k.hasPrefix("map ") && !ids.contains(String(k.dropFirst(4))) { w.stop(); loading[k] = nil }          // one may be waiting for a whole song
        Task { await SongMapStore.shared.only(tracks) }
    }

    /// `playing`: it is the one on stage. A very long file is only gone through for that one, not for a swipe that may never come.
    func want(_ t: Track, playing: Bool = false) {
        if let was = dressed[t.id], !was.looks(like: t) { for n in 0..<2 { titles["\(n)|\(t.id)"] = nil; prints["\(n)|\(t.id)"] = nil }; maps[t.id] = nil; scores[t.id] = nil }           // its tags or its file have changed
        dressed[t.id] = t
        let device = Carried(value: device), scale = scale
        let k = key(t)
        // One made from the name, because the server could not be reached, gives way to the real one as soon as that can be had.
        let again = plain.contains(k) && StreamDesk.shared.way != .none
        make("cover " + k, unless: covers[k] != nil && !again, .userInitiated) { () -> (any MTLTexture, Bool)? in
            let real = await ArtStore.shared.cgImage(t, px: 1024)
            return (real ?? (again ? nil : Sleeve.image(Sleeve.name(t, ""), px: 1024))).flatMap { Self.upload($0, device.value) }.map { ($0, real != nil) }
        } keep: { self.covers[k] = $0.0; if $0.1 || !t.isServed { self.plain.remove(k) } else { self.plain.insert(k) } }
        for (n, now) in rooms.enumerated() {
            let key = "\(n)|\(t.id)", r = t.isServed ? now : now.plain
            if r.title.width > 0 {
                make("title \(key) \(r.title)", unless: titles[key] != nil && fits["t" + key] == r, .userInitiated) {
                    TypeArt.title(t.title, box: r.title, scale: scale, device: device.value)
                } keep: { if self.rooms.indices.contains(n), self.rooms[n] == now { self.titles[key] = $0; self.fits["t" + key] = r } }
            }
            if r.print.width > 0 {
                make("print \(key) \(r.print)", unless: prints[key] != nil && fits["p" + key] == r, .userInitiated) {
                    TypeArt.credits(t.trackNo > 0 ? String(t.trackNo) : "", t.artistName, PosterType.plain(t.albumName), r.print, scale: scale, device: device.value)
                } keep: { if self.rooms.indices.contains(n), self.rooms[n] == now { self.prints[key] = $0; self.fits["p" + key] = r } }
            }
        }
        guard playing || t.duration < 1200 else { return }
        make("map " + t.id, unless: maps[t.id] != nil, .utility) {
            if let m = await SongMapStore.shared.map(for: t) { return (m, Score(m, seed: nameHash(t.id))) }
            guard playing, t.isServed, await FarState.shared.whole(t) else { return nil }          // it has just come from its server, or is still on the way
            return await SongMapStore.shared.map(for: t).map { ($0, Score($0, seed: nameHash(t.id))) }
        } keep: { self.maps[t.id] = $0.0; self.scores[t.id] = $0.1 }
    }

    private func make<T>(_ name: String, unless there: Bool, _ priority: TaskPriority, _ work: @escaping @Sendable () async -> T?, keep: @escaping @MainActor (T) -> Void) {
        guard !there, loading[name] == nil else { return }
        serial += 1
        let n = serial, task = Task.detached(priority: priority) { Carried(value: await work()) }
        loading[name] = Work(serial: n) { task.cancel() }
        Task {
            let made = await task.value
            guard loading[name]?.serial == n else { return }          // given up in the meantime
            loading[name] = nil
            if let v = made.value { keep(v); changed?() }
        }
    }

    // ---------- Pictures ----------

    /// Draw the picture into a square of plain RGBA bytes and hand it over, with smaller copies for when it is seen small.
    nonisolated private static func upload(_ image: CGImage, _ device: MTLDevice) -> MTLTexture? {
        let side = min(1024, max(256, 1 << Int(ceil(log2(Double(max(image.width, image.height)))))))
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let bytes = ctx.data else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: side, height: side, mipmapped: true)
        d.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0, withBytes: bytes, bytesPerRow: side * 4)
        return mipmaps(tex) ? tex : nil
    }

    nonisolated private static let copier = Carried(value: MTLCreateSystemDefaultDevice()?.makeCommandQueue())

    /// Smaller copies of a picture, for when it is seen small. False if they could not be made: in the background the phone does no drawing for an app.
    nonisolated static func mipmaps(_ t: MTLTexture) -> Bool {
        guard let cb = copier.value?.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else { return false }
        blit.generateMipmaps(for: t)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return cb.status == .completed
    }
}
