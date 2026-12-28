// The settings: a page of the library like any other. Three groups, each with its name up its side, as the discs of an album have.

import MediaPlayer
import SwiftUI

struct SettingsPage: View {
    static let key = "\u{1f}settings"
    private let library = Library.shared
    private let scrobbler = Scrobbler.shared
    private let sleep = SleepTimer.shared
    private let discs = DiscStyle.shared
    private let app = AppModel.shared
    private let player = Player.shared
    private let panels = Panels.shared
    private let arriving = Import.shared
    @State private var music = Library.shared.useMediaLibrary
    @Environment(\.dismiss) private var dismiss
    fileprivate static let row: CGFloat = 66

    var body: some View {
        let p = app.chrome, head = p.poster[0]
        GeometryReader { geo in
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Button { dismiss() } label: { Key(symbol: "chevron.left", inks: p, side: 38, ground: head).frame(width: 56, height: 104).contentShape(.rect) }
                        .buttonStyle(Pressed(shrink: true)).accessibilityLabel("Back")
                    PosterText(text: "Settings", most: 1, lean: 0.45).fill(p.over(head).color).padding(EdgeInsets(top: 8, leading: 0, bottom: 16, trailing: 16))
                        .accessibilityElement().accessibilityLabel("Settings").accessibilityAddTraits(.isHeader)
                }
                .frame(height: 104).padding(.top, geo.safeAreaInsets.top).padding(.trailing, app.wide ? WideRoom.side : 0).background(head.color)
                ScrollView {
                    if app.wide {
                        // Two columns of the same height, and that is all there is under the title.
                        let high = max(6 * Self.row, geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom - geo.safeAreaInsets.top - 104 - WideRoom.foot), left = high / 6, right = high / 5.394
                        HStack(alignment: .top, spacing: 0) {
                            VStack(spacing: 0) { group("Music", p, 1, left * 3) { songs(p) }; group("More", p, 0, left * 3) { rest(p) } }.environment(\.settingRow, left)
                            group("Look", p, 3, high) { looks(p, right) }.environment(\.settingRow, right)
                        }
                    } else {
                        VStack(spacing: 0) {
                            group("Music", p, 1, Self.row * 3) { songs(p) }
                            group("Look", p, 3, Self.row * 5.394) { looks(p, Self.row) }
                            group("More", p, 0, Self.row * 3) { rest(p) }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .contentMargins(.bottom, app.wide ? WideRoom.foot : player.hasCurrent ? MiniPlayer.clear : geo.safeAreaInsets.bottom, for: .automatic)
                .padding(.trailing, app.wide ? WideRoom.side : 0)
                .overlay(alignment: .trailing) { if app.wide, WideRoom.side > 0 { PatternStrip(look: Look(p, name: "settings")).frame(width: WideRoom.side).allowsHitTesting(false).accessibilityHidden(true) } }
            }
            .ignoresSafeArea(.container, edges: app.wide ? .all : .top)
        }
        .background(p.ink)
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden()
        .background { SwipeBack() }
        .onAppear { if app.path.last?.keys == [Self.key] { app.paleTop = p.over(head) == p.poster[4]; app.pastHead = false } }
        .onChange(of: p) { if app.path.last?.keys == [Self.key] { app.paleTop = p.over(p.poster[0]) == p.poster[4] } }
    }

    private func group(_ name: String, _ p: Palette, _ ink: Int, _ high: CGFloat, @ViewBuilder _ rows: () -> some View) -> some View {
        HStack(spacing: 0) {
            Spine(word: name, ground: p.poster[ink], inks: p, high: high).accessibilityElement().accessibilityLabel(name).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) { rows() }
        }
    }

    // ---------- The three groups ----------

    @ViewBuilder private func songs(_ p: Palette) -> some View {
        Line(title: library.scanning ? "Looking for music" : "Look for new music", inks: p, act: { library.rescan() }) { Tally(count: library.trackCount, inks: p, on: p.poster[4], seed: 2, side: 50) }
            .accessibilityValue(library.scanning ? "Looking" : plural(library.trackCount, "song"))
        Line(title: arriving.copying ? "Adding files" : "Add files", inks: p, act: { arriving.picking = true }) { sign("plus", p) }
        Toggle(title: "Music library", on: music && MPMediaLibrary.authorizationStatus() != .denied, inks: p) {
            if !music || MPMediaLibrary.authorizationStatus() != .denied { music.toggle(); library.useMediaLibrary = music }
            guard music else { return }
            if MPMediaLibrary.authorizationStatus() == .denied, let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }          // only iOS can let it in again
            else { Task { await app.askForMusicLibraryOnce() } }
        }
    }

    @ViewBuilder private func looks(_ p: Palette, _ row: CGFloat) -> some View {
        let tall = row * 1.394
        let _ = panels.open?.id                             // the icon may have been changed in its panel
        Line(title: "App icon", inks: p, act: { panels.show(.icon) }) {
            Image("Icons/\(UIApplication.shared.alternateIconName ?? "dipped-red")").resizable().frame(width: row, height: row).padding(.trailing, -16)
        }
        HStack(spacing: 0) {
            Text("DISCS").font(.tall(30)).foregroundStyle(p.pale)
            Spacer(minLength: 8)
            ForEach([false, true], id: \.self) { band in
                let on = discs.band == band, ground = p.poster[on ? 3 : 4]
                Button { withAnimation(.snappy(duration: 0.16)) { discs.band = band }; Haptics.shared.play(.tick) } label: {
                    Shown(band: band).fill(p.over(ground).color.opacity(on ? 1 : 0.5)).frame(width: 52, height: 52).frame(width: 84, height: tall).background(ground.color).contentShape(.rect)
                }
                .buttonStyle(Pressed()).accessibilityLabel(band ? "Band" : "Spine").accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.leading, 16).frame(height: tall).background(p.ink).overlay(alignment: .bottom) { rule(p) }
        Toggle(title: discs.band ? "Band on every album" : "Spine on every album", on: discs.always, inks: p) { discs.always.toggle() }
        Toggle(title: "Reduce motion", on: Motion.shared.still, inks: p) { Motion.shared.toggle() }
        Toggle(title: "Marked controls", on: app.marked, inks: p) { app.marked.toggle() }
    }

    @ViewBuilder private func rest(_ p: Palette) -> some View {
        Line(title: "Sleep timer", inks: p, act: { panels.show(.sleep) }) {
            TimelineView(.periodic(from: .now, by: sleep.ends == nil ? 3600 : 15)) { _ in
                value(sleep.afterSong ? "1 SONG" : sleep.isOn ? "\(max(1, Int((sleep.left / 60).rounded(.up)))) MIN" : "OFF", p, lit: sleep.isOn)
            }
        }
        .accessibilityValue(sleep.afterSong ? "After this song" : sleep.isOn ? "In \(max(1, Int((sleep.left / 60).rounded(.up)))) minutes" : "Off")
        Line(title: "ListenBrainz", inks: p, act: { panels.show(.listens) }) {
            HStack(spacing: 10) {
                if scrobbler.isOn, scrobbler.pending > 0 { Tally(count: scrobbler.pending, inks: p, on: p.poster[4], seed: 1, side: 44) }
                value(ListenBrainz.shared.isIn ? "ON" : "SIGN IN", p, lit: ListenBrainz.shared.isIn)
            }
        }
        .accessibilityValue((ListenBrainz.shared.isIn ? "Signed in" : "Not signed in") + (scrobbler.isOn && scrobbler.pending > 0 ? ", \(plural(scrobbler.pending, "song")) waiting" : ""))
        Line(title: "Privacy", inks: p, act: { panels.show(.privacy) }) { sign("arrow.right", p) }
    }

    // ---------- What is in them ----------

    private func sign(_ s: String, _ p: Palette) -> some View { Image(systemName: s).font(.system(size: 18, weight: .black)).foregroundStyle(p.pale).frame(width: 30, alignment: .trailing) }
    private func value(_ s: String, _ p: Palette, lit: Bool) -> some View { Text(s).font(.tall(30)).monospacedDigit().foregroundStyle(p.pale.opacity(lit || s != "OFF" ? 1 : 0.5)).fixedSize() }
    private func rule(_ p: Palette) -> some View { Rectangle().fill(p.pale.opacity(0.22)).frame(height: 1) }

    private struct Line<End: View>: View {
        @Environment(\.settingRow) private var high
        let title: String, inks: Palette
        let act: () -> Void
        @ViewBuilder let end: () -> End
        var body: some View {
            Button { act(); Haptics.shared.play(.tick) } label: {
                HStack(spacing: 10) {
                    Text(title.uppercased()).font(.tall(30)).lineLimit(1).minimumScaleFactor(0.6).contentTransition(.interpolate)
                    Spacer(minLength: 0)
                    end()
                }
                .padding(.horizontal, 16).frame(height: high)
                .foregroundStyle(inks.pale).background(inks.ink)
                .overlay(alignment: .bottom) { Rectangle().fill(inks.pale.opacity(0.22)).frame(height: 1) }
                .contentShape(.rect)
            }
            .buttonStyle(Pressed())
            .accessibilityElement(children: .combine).accessibilityLabel(title)
        }
    }

    /// On is a lit block with the word in it, off is only the word.
    private struct Toggle: View {
        @Environment(\.settingRow) private var high
        let title: String, on: Bool, inks: Palette
        let act: () -> Void
        var body: some View {
            Line(title: title, inks: inks, act: act) {
                Text(on ? "ON" : "OFF").font(.tall(30)).fixedSize().padding(.trailing, on ? 0 : 16).frame(width: 84, height: high, alignment: on ? .center : .trailing)
                    .foregroundStyle(on ? inks.ink : inks.pale.opacity(0.5)).background(on ? inks.pale : .clear).padding(.trailing, -16)
            }
            .accessibilityValue(on ? "On" : "Off").accessibilityAddTraits(.isToggle)
        }
    }

    /// A picture of either way to mark a disc: songs with a spine beside them, or with a band above.
    private struct Shown: Shape {
        let band: Bool
        func path(in r: CGRect) -> Path {
            Path { p in
                func add(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) { p.addRect(CGRect(x: r.minX + x * r.width, y: r.minY + y * r.height, width: w * r.width, height: h * r.height)) }
                if band { for q in [0, 0.54] { add(0, q, 1, 0.22); add(0, q + 0.3, 1, 0.08) } }
                else { add(0, 0, 0.22, 0.46); add(0, 0.54, 0.22, 0.46); for y in [0.04, 0.19, 0.34, 0.58, 0.73, 0.88] { add(0.32, y, 0.68, 0.08) } }
            }
        }
    }
}

extension EnvironmentValues { @Entry fileprivate var settingRow: CGFloat = 66 }
