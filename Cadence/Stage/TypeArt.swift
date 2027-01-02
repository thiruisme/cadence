// TypeArt — lettering as pictures for the graphics chip: every letter of a name drawn once, as tall
// as it will ever be, with its place in its line. The shader squeezes each to the height its line
// has at that moment. And the credits around it, each a plain picture.

import Metal
import UIKit

/// Who sings it, on what, and which song of it this is.
struct Credits: @unchecked Sendable {
    struct Room: Equatable, Sendable { var width: CGFloat = 0, label: CGFloat = 0, foot: CGFloat = 0, who: CGFloat? = nil, signs: CGFloat = Credits.heart }      // across the page; how high the label is; how high the line under the title is
    static let side: CGFloat = 40                      // kept free on either side of the artist's name, for shuffle and repeat
    static let heart: CGFloat = 40                     // and beside the album's, for the favourite sign, and as much for the download
    var who: TypeArt?, album: TypeArt?, number: TypeArt?
    var whoWidth: Float = 0, albumWidth: Float = 0
}

final class TypeArt: @unchecked Sendable {
    let texture: MTLTexture
    let letters: [LetterDraw], placed: MTLBuffer          // the same, where the graphics chip reads them: any number of them
    let lines: Int
    private init?(_ t: MTLTexture, _ l: [LetterDraw], _ n: Int) {
        guard !l.isEmpty, let b = t.device.makeBuffer(bytes: l, length: l.count * MemoryLayout<LetterDraw>.stride) else { return nil }
        texture = t; letters = l; placed = b; lines = n
    }

    static func title(_ title: String, box: CGSize, scale: CGFloat, device: MTLDevice) -> TypeArt? {
        let lines = PosterType.lines(title, box: box, repeats: true)
        guard !lines.isEmpty else { return nil }
        let pad: CGFloat = 6, tall = ceil(box.height * scale * (lines.count == 1 ? 1 : 0.62))
        // Rows of letters, a letter to a cell. The same line printed twice is drawn once.
        struct Cell { var x: CGFloat; var y: CGFloat; var w: CGFloat }
        var cells: [[Cell]] = [], W: CGFloat = 0, y = pad
        var drawn: [[CGPath]: Int] = [:]
        for (n, l) in lines.enumerated() {
            let shapes = l.letters.map(\.path)
            if let same = drawn[shapes] { cells.append(cells[same]); continue }
            drawn[shapes] = n
            var row: [Cell] = [], x = pad
            for k in l.letters { let w = max(2, ceil((k.x1 - k.x0) * box.width * scale)); row.append(Cell(x: x, y: y, w: w)); x += w + pad * 2 }
            cells.append(row); W = max(W, x); y += tall + pad * 2
        }
        let w = Int(W + pad), h = Int(y)
        guard w < 8192, h < 8192, let c = context(w, h) else { return nil }
        var letters: [LetterDraw] = []
        for (n, l) in lines.enumerated() {
            for (i, k) in l.letters.enumerated() {
                let cell = cells[n][i]
                if n == 0 || !cells[..<n].contains(where: { $0.first?.y == cell.y }) {
                    var m = CGAffineTransform(a: cell.w, b: 0, c: 0, d: -tall, tx: cell.x, ty: CGFloat(h) - cell.y)       // the context has its origin at the bottom
                    if let p = k.path.copy(using: &m) { c.addPath(p); c.fillPath() }
                }
                letters.append(LetterDraw(uv: SIMD4(Float(cell.x / CGFloat(w)), Float(cell.y / CGFloat(h)), Float((cell.x + cell.w) / CGFloat(w)), Float((cell.y + tall) / CGFloat(h))),
                                          place: SIMD4(Float(k.x0), Float(k.x1), Float(n), n < lines.count - 1 ? 1 : 0)))
            }
        }
        return texture(c, w, h, mipmapped: true, device).flatMap { TypeArt($0, letters, lines.count) }
    }

    /// Plain lines of one font, one under the other, set in the middle of a box of `size`; `across` lets them stand in the middle sideways too.
    private static func plain(_ lines: [String], _ font: UIFont, _ size: CGSize, across: Bool, scale: CGFloat, _ device: MTLDevice) -> TypeArt? {
        let w = Int(size.width * scale), h = Int(size.height * scale)
        guard w > 4, h > 4, let c = context(w, h) else { return nil }
        c.scaleBy(x: scale, y: scale)
        // Set on its foot, whatever hangs under or stands over it, in whatever script.
        let step = lines.contains { $0.contains(where: PosterType.broad) } ? font.pointSize * 1.12 : font.capHeight * 1.42
        let high = font.capHeight + step * CGFloat(lines.count - 1), look: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
        for (i, l) in lines.enumerated() {
            let whole = CTLineCreateWithAttributedString(NSAttributedString(string: l, attributes: look))
            let line = CTLineCreateTruncatedLine(whole, size.width, .end, CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: look))) ?? whole
            c.textPosition = CGPoint(x: across ? (size.width - CTLineGetTypographicBounds(line, nil, nil, nil)) / 2 : 0, y: (size.height + high) / 2 - font.capHeight - step * CGFloat(i))
            CTLineDraw(line, c)
        }
        return texture(c, w, h, mipmapped: false, device).flatMap { TypeArt($0, [LetterDraw(uv: SIMD4(0, 0, 1, 1), place: SIMD4(0, 1, 0, 0))], 1) }
    }

    /// Who, in Futura's capitals; the album, as wide as letters come; and the song's number, for the badge beside it.
    static func credits(_ number: String, _ who: String, _ album: String, _ room: Credits.Room, scale: CGFloat, device: MTLDevice) -> Credits {
        var out = Credits()
        func wide(_ s: String, _ f: UIFont) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: f]).width) }
        if !who.isEmpty {
            let text = who.uppercased(), most = room.who ?? room.width - Credits.side * 2, size: CGFloat = room.who == nil ? 19 : 22
            var font = PosterType.byline(text, size)
            let w = wide(text, font); if w > most { font = font.withSize(size * max(0.6, most / w)) }
            let width = min(most, wide(text, font) + 2)
            out.who = plain([text], font, CGSize(width: width, height: room.label), across: false, scale: scale, device)
            out.whoWidth = Float(width)
        }
        if !album.isEmpty {
            let text = album.uppercased(), most = room.width - room.signs - (number.isEmpty ? 0 : room.foot + 8)
            func font(_ z: CGFloat) -> UIFont { PosterType.face(text, z) ?? .systemFont(ofSize: z, weight: .black, width: .expanded) }
            let one = min(31, 30 * most / max(1, wide(text, font(30))))
            var lines = [text], size = one
            if one < 21 {                                               // two lines, broken where they come out most alike
                let words = PosterType.pieces(text)
                for k in 1..<max(1, words.count) {
                    let pair = [PosterType.join(words[..<k]), PosterType.join(words[k...])]
                    let z = min(21, 30 * most / max(1, pair.map { wide($0, font(30)) }.max()!))
                    if z > size { size = z; lines = pair }
                }
            }
            out.album = plain(lines, font(max(13, size)), CGSize(width: most, height: room.foot), across: false, scale: scale, device)
            out.albumWidth = Float(most)
        }
        if !number.isEmpty {
            out.number = plain([number], .systemFont(ofSize: number.count > 2 ? 24 : 31, weight: .black, width: .compressed), CGSize(width: room.foot, height: room.foot), across: true, scale: scale, device)
        }
        return out
    }

    private static func texture(_ c: CGContext, _ w: Int, _ h: Int, mipmapped: Bool, _ device: MTLDevice) -> MTLTexture? {
        guard let data = c.data else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: mipmapped)
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: c.bytesPerRow)
        return !mipmapped || Wardrobe.mipmaps(t) ? t : nil
    }

    private static func context(_ w: Int, _ h: Int) -> CGContext? {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        c?.setFillColor(gray: 1, alpha: 1)
        return c
    }
}
