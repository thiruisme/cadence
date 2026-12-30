// Output — where the sound comes out: what that is called, and iOS's own list to send it somewhere else.
// An app is told only the one in use. The others are iOS's to show, so a tap opens its list.

import AVFoundation
import AVKit
import SwiftUI

@MainActor @Observable
final class Output {
    static let shared = Output()
    private(set) var name = UIDevice.current.model
    private(set) var symbol = Output.own
    /// Whether the player names it.
    var shown = UserDefaults.standard.object(forKey: "outputShown") as? Bool ?? true { didSet { UserDefaults.standard.set(shown, forKey: "outputShown") } }

    private static let queue = DispatchQueue(label: "cadence.output", qos: .utility)
    private static var own: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }

    private init() {
        for n in [AVAudioSession.routeChangeNotification, UIApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in MainActor.assumeIsolated { Output.shared.look() } }
        }
        look()
    }

    /// The answer comes from another process and may take its time: not asked for on the main thread.
    private func look() {
        Self.queue.async {
            let outs = AVAudioSession.sharedInstance().currentRoute.outputs.map { (name: $0.portName, kind: $0.portType) }
            Task { @MainActor in Output.shared.take(outs) }
        }
    }
    private func take(_ outs: [(name: String, kind: AVAudioSession.Port)]) {
        #if DEBUG || TRIALS
        if let i = Trial.words.firstIndex(of: "-device"), Trial.words.indices.contains(i + 1) { name = Trial.words[i + 1]; symbol = Self.sign(name, .bluetoothA2DP); return }
        #endif
        let here = outs.first.map { $0.kind == .builtInSpeaker || $0.kind == .builtInReceiver } ?? true
        let n = here ? UIDevice.current.model : outs.map(\.name).joined(separator: " + "), s = here ? Self.own : Self.sign(outs[0].name, outs[0].kind)          // two pairs of headphones can listen at once
        if n != name { name = n }
        if s != symbol { symbol = s }
    }

    private static func sign(_ name: String, _ kind: AVAudioSession.Port) -> String {
        for (word, s) in [("airpods pro", "airpods.pro"), ("airpods max", "airpods.max"), ("airpods", "airpods"), ("beats", "beats.headphones"), ("homepod mini", "homepod.mini.fill"), ("homepod", "homepod.fill"), ("apple tv", "appletv.fill"), ("mac", "macbook")]
        where name.localizedCaseInsensitiveContains(word) && UIImage(systemName: s) != nil { return s }
        switch kind {
        case .headphones: return "headphones"
        case .airPlay: return "airplay.audio"
        case .carAudio: return "car.fill"
        case .HDMI, .displayPort: return "tv.fill"
        case .usbAudio, .lineOut, .thunderbolt: return "cable.connector"
        default: return "hifispeaker.fill"
        }
    }
}

/// Whatever is pressed to open iOS's list of devices. The list hangs on a button of iOS's own, which lies unseen behind this one and is pressed by it.
struct OutputButton<Label: View>: View {
    @ViewBuilder let label: () -> Label
    @State private var list = AVRoutePickerView()
    var body: some View {
        Button {
            Haptics.shared.play(.tick)
            list.subviews.lazy.compactMap { $0 as? UIButton }.first?.sendActions(for: .touchUpInside)
        } label: { label() }
        .background { Holder(list: list).allowsHitTesting(false).accessibilityHidden(true) }
        .accessibilityLabel("Playing on \(Output.shared.name)").accessibilityHint("Shows other devices")
    }
    private struct Holder: UIViewRepresentable {
        let list: AVRoutePickerView
        func makeUIView(context: Context) -> AVRoutePickerView { list.tintColor = .clear; list.activeTintColor = .clear; list.accessibilityElementsHidden = true; return list }
        func updateUIView(_ v: AVRoutePickerView, context: Context) {}
    }
}
