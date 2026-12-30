// The two intents that are buttons on the widget as well. Both the app and the widget have to know them; only in the app do they do anything:
// iOS runs an intent that plays something there, and starts the app for it if it has to.

import AppIntents

struct PlayPauseIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let description = IntentDescription("Starts or pauses the music in Cadence.")
    static let openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGET
        await ask { if $0.isOn { $0.pause() } else { $0.resume() } }
        await Glancer.shared.now()
        #endif
        return .result()
    }
}

struct NextSongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Next Song"
    static let description = IntentDescription("Skips to the next song in Cadence.")
    static let openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGET
        await ask { $0.step(1); $0.resume() }
        await Glancer.shared.now()
        #endif
        return .result()
    }
}
