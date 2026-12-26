// The ListenBrainz panel: who is signed in, or what it takes to be.

import SwiftUI

struct ListenBrainzChoice: View {
    let foot: CGFloat                                       // the keyboard is in it
    let high: CGFloat                                       // what it leaves
    private let there = ListenBrainz.shared
    private let scrobbler = Scrobbler.shared
    @State private var token = ""
    @FocusState private var typing: Bool
    @Environment(\.openURL) private var open

    private var name: String { there.account?.user ?? there.trouble ?? (there.busy ? "Signing in" : "Listen Brainz") }

    var body: some View {
        let p = AppModel.shared.chrome, top = p.poster[0]
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                PosterText(text: name, most: 2, lean: 0.45).fill(p.over(top).color)
                if there.isIn { Tally(count: scrobbler.pending, inks: p, on: top, seed: 1, side: 72) }
            }
            .padding(16).frame(maxWidth: .infinity).frame(height: there.isIn ? 176 : min(176, max(90, high - 270)))
            .background(top.color)
            .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityAddTraits(.isHeader)
            .accessibilityValue(there.isIn && scrobbler.pending > 0 ? "\(plural(scrobbler.pending, "song")) waiting" : "")
            if there.isIn {
                pair(p, foot,
                     ("Profile", "arrow.up.right", 3, { if let u = there.profile { open(u) } }),
                     ("Sign out", "xmark", 4, { there.signOut(); Haptics.shared.play(.tick) }))
            } else {
                field(p)
                sent(p)
                pair(p, 0, ("Get token", "arrow.up.right", 1, { open(ListenBrainz.settings) }), ("Paste", "doc.on.clipboard.fill", 0, paste))
                let ground = p.poster[3], type = p.over(ground)
                Slab(title: "Sign in", symbol: "person.fill", ground: ground, type: ListenBrainz.isToken(token) ? type : faint(type, ground), foot: foot, act: enter)
                    .disabled(!ListenBrainz.isToken(token))
            }
        }
        .allowsHitTesting(!there.busy)
        .animation(.snappy(duration: 0.18), value: there.isIn)
        .onAppear { there.trouble = nil }
        .onChange(of: there.isIn) { token = "" }
        .onChange(of: token) { if !ListenBrainz.isToken(token), let t = ListenBrainz.token(in: token) { token = t } }
    }

    private func faint(_ t: RGB, _ g: RGB) -> RGB { RGB(g.r + (t.r - g.r) * 0.4, g.g + (t.g - g.g) * 0.4, g.b + (t.b - g.b) * 0.4) }
    private typealias Act = (title: String, symbol: String, ink: Int, act: () -> Void)
    private func pair(_ p: Palette, _ foot: CGFloat, _ a: Act, _ b: Act) -> some View {
        HStack(spacing: 0) {
            Slab(title: a.title, symbol: a.symbol, ground: p.poster[a.ink], type: p.over(p.poster[a.ink]), foot: foot, act: a.act)
            Slab(title: b.title, symbol: b.symbol, ground: p.poster[b.ink], type: p.over(p.poster[b.ink]), foot: foot, act: b.act)
        }
    }

    /// What signing in means, before it is done.
    private func sent(_ p: Palette) -> some View {
        let ground = p.poster[4]
        return Text("Each song you hear is then sent to listenbrainz.org: artist, album, title, track number, length and time.")
            .font(.note(14.5, .medium)).foregroundStyle(p.over(ground).color).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.bottom, 14).frame(maxWidth: .infinity, alignment: .leading).background(ground.color)
    }

    /// Ticked off when it could be a token.
    private func field(_ p: Palette) -> some View {
        let ground = p.poster[4], type = p.over(ground).color
        return HStack(spacing: 10) {
            SecureField("", text: $token, prompt: Text("TOKEN").font(.tall(30)).foregroundStyle(type.opacity(0.4)))
                .font(.tall(token.isEmpty ? 30 : 23)).foregroundStyle(type).tint(type)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.asciiCapable).textContentType(.none)
                .submitLabel(.go).focused($typing).onSubmit(enter)
                .environment(\.colorScheme, .dark)
                .accessibilityLabel("Token")
            if ListenBrainz.isToken(token) { Image(systemName: "checkmark").font(.system(size: 18, weight: .black)).foregroundStyle(type) }
        }
        .padding(.horizontal, 16).frame(height: 66).background(ground.color)
        .contentShape(.rect).onTapGesture { typing = true }
    }

    /// A pasted token is a whole one, so it goes straight on to signing in.
    private func paste() {
        guard let t = ListenBrainz.token(in: UIPasteboard.general.string ?? "") else { Haptics.shared.play(.edge); return }
        token = t
        enter()
    }
    private func enter() {
        guard ListenBrainz.isToken(token) else { Haptics.shared.play(.edge); return }
        typing = false
        let t = token
        Task { await there.signIn(t) }
    }
}
