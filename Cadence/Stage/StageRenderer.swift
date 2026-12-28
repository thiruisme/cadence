// The Metal renderer for the poster. A page (pattern, block, letters) is drawn whole, or, while it is
// being changed for another, in strips that have each got a different way: the same page drawn
// again inside a window for every strip. Covers are cards on top. No depth, no meshes.
//
// It draws in the display's own wide colours and in its extended range: what is printed on a beat
// is, for a moment, brighter than white.

import Metal
import QuartzCore
import simd
import UIKit

struct LetterDraw { var uv: SIMD4<Float>, place: SIMD4<Float> }
struct TypeDraw { var art: TypeArt; var box: SIMD4<Float>; var cuts: (left: [Float], right: [Float]); var gap: Float; var colour: SIMD4<Float> }

/// The badge: a turning flower of so many round petals.
struct ShapeDraw { var box: SIMD4<Float>; var petals: Float = 0, depth: Float = 0, turn: Float = 0; var colour: SIMD4<Float> }

/// Everything one song's page is made of.
struct PageDraw {
    var pattern = 0
    var at: Float = 0, flash: Float = 0
    var steps = [UInt8](repeating: 0, count: 64 * 16)
    var ground = SIMD4<Float>.zero, first = SIMD4<Float>.zero, second = SIMD4<Float>.zero, block = SIMD4<Float>.zero, third = SIMD4<Float>.zero
    var shapes: [ShapeDraw] = []
    var type: [TypeDraw] = []
}
/// A window on the screen, and the pages that show in it, each where it has got to.
struct StripDraw { var window: SIMD4<Float>; var pages: [(page: Int, offset: SIMD2<Float>)] }
struct CardDraw {
    var at: SIMD2<Float>, side: Float
    var cover: MTLTexture?
    var there: Float = 1                        // 0: not there at all
    var colour: Float = 1                       // how much of it, from the top, is in colour; the rest is newsprint
    var ink = SIMD4<Float>.zero, paper = SIMD4<Float>.zero
    var window: SIMD4<Float>?
}

struct StageDraw {
    var size = SIMD2<Float>(1, 1)
    var split: Float = 0                        // where the pattern ends and the block begins
    var right: Float = 1, strip: Float = 1e5    // where it ends to the right; and where the third part begins, along the foot
    var page: Float = 1                         // how wide a page is
    var middle = SIMD2<Float>(0, 0)
    var awake: Float = 1
    var bands = [Float](repeating: 0, count: 16)
    var pages: [PageDraw] = []
    var strips: [StripDraw] = []
    var cards: [CardDraw] = []
    var hidden = SIMD4<Float>.zero              // left, top, right, bottom of what the front cover lies on: no pattern is worked out there
}

@MainActor
final class StageRenderer {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let page: MTLRenderPipelineState, card: MTLRenderPipelineState, type: MTLRenderPipelineState, shape: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private let blank: MTLTexture
    static let pixelFormat = MTLPixelFormat.rgba16Float
    let stats = Stats()

    #if DEBUG || TRIALS
    private static let measuring = ["-load", "-rest", "-demo"].contains(where: Trial.has)
    #else
    private static let measuring = false
    #endif

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(), let library = device.makeDefaultLibrary() else { return nil }
        self.device = device; self.queue = queue
        func pipeline(_ v: String, _ f: String, blended: Bool) -> MTLRenderPipelineState? {
            let pd = MTLRenderPipelineDescriptor()
            pd.vertexFunction = library.makeFunction(name: v); pd.fragmentFunction = library.makeFunction(name: f)
            let c = pd.colorAttachments[0]!
            c.pixelFormat = Self.pixelFormat
            c.isBlendingEnabled = blended
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            do { return try device.makeRenderPipelineState(descriptor: pd) } catch { log.error("pipeline: \(error.localizedDescription, privacy: .public)"); return nil }
        }
        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear; sd.magFilter = .linear; sd.mipFilter = .linear; sd.maxAnisotropy = 8
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        guard let a = pipeline("pageV", "pageF", blended: false), let b = pipeline("cardV", "cardF", blended: true), let c = pipeline("typeV", "typeF", blended: true), let e = pipeline("shapeV", "shapeF", blended: true),
              let s = device.makeSamplerState(descriptor: sd), let blank = device.makeTexture(descriptor: td) else { return nil }
        page = a; card = b; type = c; shape = e; sampler = s
        var px: [UInt8] = [90, 88, 86, 255]
        blank.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &px, bytesPerRow: 4)
        self.blank = blank
    }

    func draw(_ s: StageDraw, scale: Float, in layer: CAMetalLayer) {
        let began = CACurrentMediaTime()
        guard layer.drawableSize.width > 1, !s.pages.isEmpty, let drawable = layer.nextDrawable(), let cb = queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.006, green: 0.006, blue: 0.007, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setFragmentSamplerState(sampler, index: 0)
        let W = drawable.texture.width, H = drawable.texture.height, px = 1 / scale

        /// Draw only inside `w` (x, y, width, height in points). False: there is nothing of it on the screen.
        func window(_ w: SIMD4<Float>) -> Bool {
            let x0 = max(0, Int((w.x * scale).rounded())), y0 = max(0, Int((w.y * scale).rounded()))
            let x1 = min(W, Int(((w.x + w.z) * scale).rounded())), y1 = min(H, Int(((w.y + w.w) * scale).rounded()))
            guard x1 > x0, y1 > y0 else { return false }
            enc.setScissorRect(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
            return true
        }
        func cut(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
            let x = max(a.x, b.x), y = max(a.y, b.y)
            return SIMD4(x, y, max(0, min(a.x + a.z, b.x + b.z) - x), max(0, min(a.y + a.w, b.y + b.w) - y))
        }

        for strip in s.strips {
            for (n, off) in strip.pages {
                let p = s.pages[n]
                guard window(cut(strip.window, SIMD4(off.x, off.y, s.page, s.size.y))) else { continue }
                var u: [SIMD4<Float>] = [SIMD4(s.size.x, s.size.y, s.split, px), SIMD4(off.x, off.y, s.middle.x, s.middle.y), SIMD4(Float(p.pattern), p.at, p.flash, s.awake)]
                for i in 0..<4 { u.append(SIMD4(s.bands[i * 4], s.bands[i * 4 + 1], s.bands[i * 4 + 2], s.bands[i * 4 + 3])) }
                u += [p.ground, p.first, p.second, p.block, s.hidden, SIMD4(s.right, s.strip, 0, 0), p.third]
                enc.setRenderPipelineState(page)
                enc.setVertexBytes(u, length: u.count * 16, index: 0); enc.setFragmentBytes(u, length: u.count * 16, index: 0)
                enc.setFragmentBytes(p.steps, length: p.steps.count, index: 1)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

                if !p.shapes.isEmpty { enc.setRenderPipelineState(shape) }
                for f in p.shapes {
                    let v: [SIMD4<Float>] = [SIMD4(f.box.x + off.x, f.box.y + off.y, f.box.z, f.box.w), SIMD4(s.size.x, s.size.y, px, 0), SIMD4(f.petals, f.depth, f.turn, 0), f.colour]
                    enc.setVertexBytes(v, length: v.count * 16, index: 0); enc.setFragmentBytes(v, length: v.count * 16, index: 0)
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                }

                enc.setRenderPipelineState(type)
                for t in p.type {
                    var v: [SIMD4<Float>] = [SIMD4(t.box.x + off.x, t.box.y + off.y, t.box.z, t.box.w), SIMD4(s.size.x, s.size.y, px, t.gap), t.colour]
                    for i in 0..<5 { v.append(i < t.cuts.left.count ? SIMD4(t.cuts.left[i], t.cuts.right[i], 0, 0) : .zero) }
                    enc.setVertexBytes(v, length: v.count * 16, index: 0); enc.setFragmentBytes(v, length: v.count * 16, index: 0)
                    enc.setVertexBuffer(t.art.placed, offset: 0, index: 1)
                    enc.setFragmentTexture(t.art.texture, index: 0)
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: t.art.letters.count)
                }
            }
        }

        enc.setRenderPipelineState(card)
        for c in s.cards {
            guard c.there > 0 else { continue }
            let whole = SIMD4(c.at.x, c.at.y, c.side, c.side)
            guard window(c.window.map { cut($0, whole) } ?? whole) else { continue }
            let u: [SIMD4<Float>] = [SIMD4(c.at.x, c.at.y, c.side, c.colour), SIMD4(s.size.x, s.size.y, px, 0), c.ink, SIMD4(c.paper.x, c.paper.y, c.paper.z, c.there)]
            enc.setVertexBytes(u, length: u.count * 16, index: 0); enc.setFragmentBytes(u, length: u.count * 16, index: 0)
            enc.setFragmentTexture(c.cover ?? blank, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        enc.endEncoding()
        cb.present(drawable)
        if Self.measuring {                                   // only the tests want to know: hearing of every frame wakes the main thread once more for each
            let stats = stats
            cb.addCompletedHandler { cb in
                let gpu = cb.gpuEndTime - cb.gpuStartTime
                Task { @MainActor in stats.gpu(gpu) }
            }
        }
        cb.commit()
        stats.cpu(CACurrentMediaTime() - began)
    }
}

/// How the frames are going: time to encode one, time the graphics chip spent on it, and how many arrived late.
@MainActor
final class Stats {
    private(set) var frames = 0, late = 0
    private var cpuSum = 0.0, cpuMax = 0.0, gpuSum = 0.0, gpuMax = 0.0, gpuCount = 0
    private var worstInterval = 0.0
    private var label = ""
    private(set) var allFrames = 0, allGPU = 0.0                  // since the start, for the load test

    func cpu(_ s: Double) { cpuSum += s; cpuMax = max(cpuMax, s); frames += 1; allFrames += 1 }
    func gpu(_ s: Double) { gpuSum += s; gpuMax = max(gpuMax, s); gpuCount += 1; allGPU += s }
    /// `interval`: time since the previous frame's slot; `expected`: the display's frame duration.
    func tick(interval: Double, expected: Double) {
        if interval > expected * 1.6 { late += 1 }
        worstInterval = max(worstInterval, interval)
    }
    func begin(_ name: String) { label = name; frames = 0; late = 0; cpuSum = 0; cpuMax = 0; gpuSum = 0; gpuMax = 0; gpuCount = 0; worstInterval = 0 }
    func report() -> String {
        let n = max(1, frames), g = max(1, gpuCount)
        return String(format: "%@: %d frames, %d late, worst gap %.1f ms, encode avg %.2f ms max %.2f ms, gpu avg %.2f ms max %.2f ms",
                      label, frames, late, worstInterval * 1000, cpuSum / Double(n) * 1000, cpuMax * 1000, gpuSum / Double(g) * 1000, gpuMax * 1000)
    }
}
