// A cover in a list: square, sharp, flat.

import SwiftUI

struct CoverTile: View {
    let track: Track?
    let name: String
    let side: CGFloat
    private let key: String                 // SwiftUI compares what a view is made of, and a song is equal to itself whatever its cover: a new one has to be told
    init(track: Track?, name: String = "", side: CGFloat) { self.track = track; self.name = name; self.side = side; key = track?.artKey ?? "" }

    var body: some View { ArtView(track: track, key: key, name: name, side: side).accessibilityHidden(true) }
}

/// The cover of anything in the library. A playlist's is cut together from its songs' covers: a strip out of each.
struct NodeCover: View {
    let node: Node
    let side: CGFloat

    var body: some View {
        let n = node.covers.count
        if node.kind == .playlist, n > 1 {
            let wide = side / CGFloat(n)
            HStack(spacing: 0) {
                ForEach(node.covers.indices, id: \.self) { i in
                    CoverTile(track: node.covers[i], name: node.covers[i].albumName, side: side).offset(x: -CGFloat(i) * wide)
                        .frame(width: wide, height: side, alignment: .leading).clipped()
                }
            }
        } else if node.kind == .playlist, n == 0 {
            SleeveView(name: node.title, side: side).frame(width: side, height: side).accessibilityHidden(true)
        } else {
            CoverTile(track: node.cover, name: node.title, side: side)
        }
    }
}
