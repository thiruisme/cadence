// The privacy panel: what stays on the device, and the one thing that can leave it. PRIVACY.md says the same.

import SwiftUI

struct PrivacyNote: View {
    let foot: CGFloat
    @Environment(\.openURL) private var open

    private static let parts = [
        ("eye.slash.fill", "No tracking", "No account, no ads, no analytics. Whoever makes Cadence learns nothing about you."),
        ("music.note.house.fill", "Your music stays", "Songs, playlists, settings and a record of what you play are kept on this device and in your own backups. The Music library is only read, never changed."),
        ("server.rack", "Your server", "Only if you sign in to one. Cadence then asks it for its songs and playlists, and tells it what you play and what you mark as a favourite. Your password is not kept, only a key, in this device’s keychain."),
        ("dot.radiowaves.left.and.right", "ListenBrainz", "Only if you sign in. Then each song you hear goes to listenbrainz.org, under your name: artist, album, title, track number, length and time. Your token stays in this device’s keychain. Sign out, and it is deleted and nothing more is sent. What was sent before, you can delete on ListenBrainz."),
    ]

    var body: some View {
        let p = AppModel.shared.chrome, top = p.poster[0]
        VStack(spacing: 0) {
            PosterText(text: "Privacy", most: 1, lean: 0.45).fill(p.over(top).color)
                .padding(16).frame(maxWidth: .infinity).frame(height: 124).background(top.color)
                .accessibilityElement().accessibilityLabel("Privacy").accessibilityAddTraits(.isHeader)
            ForEach(Array(Self.parts.enumerated()), id: \.offset) { i, part in
                let ground = p.poster[[3, 4, 1, 3][i]], type = p.over(ground).color
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: part.0).font(.system(size: 32, weight: .black)).frame(width: 50, height: 38).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(part.1.uppercased()).font(.tall(30))
                        Text(part.2).font(.note(14.5, .medium)).fixedSize(horizontal: false, vertical: true)
                    }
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
