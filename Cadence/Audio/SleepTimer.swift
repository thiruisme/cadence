// SleepTimer — the music ends by itself: after so many minutes, going down softly over the last few seconds, or with
// the song that is playing. It is not remembered: an app that is opened again next evening does not fall silent.

import Foundation
import Observation

@MainActor @Observable
final class SleepTimer {
    static let shared = SleepTimer()
    private(set) var ends: Date?                             // when it will be quiet
    private(set) var afterSong = false                       // or: with the end of this song
    private(set) var length = 0.0                            // what was chosen, in seconds
    @ObservationIgnored private var task: Task<Void, Never>?
    private static let soft = 10.0                           // seconds to go down in

    var isOn: Bool { ends != nil || afterSong }
    var left: Double { max(0, ends?.timeIntervalSinceNow ?? 0) }

    func start(_ seconds: Double) {
        off()
        ends = Date(timeIntervalSinceNow: seconds); length = seconds
        task = Task {
            try? await Task.sleep(for: .seconds(max(0, seconds - Self.soft)), tolerance: .seconds(0.5), clock: .continuous)
            guard !Task.isCancelled else { return }
            let player = Player.shared, steps = 50
            for i in 1...steps where player.isPlaying && !Task.isCancelled {
                player.level = Float(pow(1 - Double(i) / Double(steps), 2))
                try? await Task.sleep(for: .seconds(Self.soft / Double(steps)))
            }
            guard !Task.isCancelled else { return }          // put off, or set anew: `off` has brought the sound back
            ends = nil; task = nil
            player.pause()
            try? await Task.sleep(for: .milliseconds(400))
            player.level = 1
        }
    }
    func withSong() { off(); afterSong = true; Player.shared.stopsAfterSong() }
    func off() {
        task?.cancel(); task = nil
        ends = nil
        if afterSong { afterSong = false; Player.shared.stopsAfterSong() }          // the next song may follow again
        Player.shared.level = 1
    }

    /// A song has come to its end by itself. True: that was the last one.
    func songEnded() -> Bool { defer { afterSong = false }; return afterSong }
}
