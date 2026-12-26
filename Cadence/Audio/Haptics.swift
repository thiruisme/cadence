// Haptics — what the hand feels: the point where a pulled cover gives way, one landing, a whole
// album crashing in. Short Core Haptics transients, each with its own weight and sharpness.
//
// The engine is only ever touched on its own queue: starting it, and the first pattern after it
// has gone to sleep, can wait tens of milliseconds on the haptics server, which the main thread
// (and with it a frame of the stage) must never do.

import CoreHaptics
import UIKit

final class Haptics: @unchecked Sendable {
    static let shared = Haptics()
    private let queue = DispatchQueue(label: "haptics", qos: .userInteractive)
    private var engine: CHHapticEngine?                     // only on `queue`
    private let supported = CHHapticEngine.capabilitiesForHardware().supportsHaptics

    enum Feel {
        case give          // a drag has gone far enough: letting go now changes the song
        case land          // a song hits its place
        case splash        // an album does
        case tick          // a light detent (play / pause, a scrub landing)
        case detent        // lighter still: a second of the song going by under a turning cover
        case edge          // nothing further that way
    }

    private func ready() -> CHHapticEngine? {
        guard supported else { return nil }
        if engine == nil {
            let e = try? CHHapticEngine()
            e?.isAutoShutdownEnabled = true
            e?.playsHapticsOnly = true
            e?.resetHandler = { Haptics.shared.queue.async { try? Haptics.shared.engine?.start() } }
            engine = e
        }
        return engine
    }

    func prepare() { queue.async { try? self.ready()?.start() } }

    func play(_ feel: Feel) { queue.async { self.playNow(feel) } }

    private func playNow(_ feel: Feel) {
        guard let engine = ready() else { return }
        func tap(_ intensity: Float, _ sharpness: Float, at time: TimeInterval = 0) -> CHHapticEvent {
            CHHapticEvent(eventType: .hapticTransient, parameters: [.init(parameterID: .hapticIntensity, value: intensity), .init(parameterID: .hapticSharpness, value: sharpness)], relativeTime: time)
        }
        let events: [CHHapticEvent]
        switch feel {
        case .give: events = [tap(0.6, 0.85)]
        case .land: events = [tap(0.85, 0.45), tap(0.35, 0.2, at: 0.07)]
        case .splash: events = [tap(1, 0.25), tap(0.55, 0.15, at: 0.06), tap(0.3, 0.1, at: 0.13)]
        case .tick: events = [tap(0.45, 0.6)]
        case .detent: events = [tap(0.22, 0.85)]
        case .edge: events = [tap(0.5, 0.1)]
        }
        do {
            try engine.start()
            try engine.makePlayer(with: CHHapticPattern(events: events, parameters: [])).start(atTime: CHHapticTimeImmediate)
        } catch { }
    }
}
