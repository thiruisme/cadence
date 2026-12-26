// The privacy panel: what stays on the phone, and the one thing that can leave it. PRIVACY.md says the same.

import SwiftUI

struct PrivacyNote: View {
    let foot: CGFloat
    @Environment(\.openURL) private var open

    private static let parts = [
        ("No tracking", "No account, no ads, no analytics. Whoever makes Cadence learns nothing about you."),
        ("Your music stays", "Songs, playlists and settings are kept on this iPhone and in your own backups. The Music library is only read, never changed."),
        ("ListenBrainz", "Only if you sign in. Then each song you hear goes to listenbrainz.org, under your name: artist, album, title, track number, length and time. Your token stays in this iPhone’s keychain. Sign out, and it is deleted and nothing more is sent. What was sent before, you can delete on ListenBrainz."),
    ]

    var body: some View {
        let p = AppModel.shared.chrome, top = p.poster[0]
        VStack(spacing: 0) {
            PosterText(text: "Privacy", most: 1, lean: 0.45).fill(p.over(top).color)
                .padding(16).frame(maxWidth: .infinity).frame(height: 124).background(top.color)
                .accessibilityElement().accessibilityLabel("Privacy").accessibilityAddTraits(.isHeader)
            ForEach(Array(Self.parts.enumerated()), id: \.offset) { i, part in
                let ground = p.poster[[3, 4, 1][i]], type = p.over(ground).color
                VStack(alignment: .leading, spacing: 6) {
                    Text(part.0.uppercased()).font(.tall(30))
                    Text(part.1).font(.note(14.5, .medium)).fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(type)
                .padding(EdgeInsets(top: 12, leading: 16, bottom: 14, trailing: 16))
                .frame(maxWidth: .infinity, alignment: .leading).background(ground.color)
                .accessibilityElement(children: .combine)
            }
            let ground = p.poster[4]
            Slab(title: "ListenBrainz policy", symbol: "arrow.up.right", ground: ground, type: p.over(ground), foot: foot) { open(ListenBrainz.policy) }
        }
    }
}
