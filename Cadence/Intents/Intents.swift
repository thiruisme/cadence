// What the rest of the iPhone can ask Cadence to do: play, pause, skip, shuffle everything.
// These are App Intents, so they appear by themselves in Shortcuts, in Spotlight, to Siri, and can
// be put on the Action button — without the app coming to the front.

import AppIntents

enum Intents {
    /// Called once at launch, so the phrases below are registered with the system.
    static func connect() { CadenceShortcuts.updateAppShortcutParameters() }
}

/// `what` with the player and its queue as it was left. It ends only when the sound runs: the phone may have started the app just for this.
@MainActor private func ask(_ what: (Player) -> Void) async {
    let player = await Player.shared.ready()
    if player.hasQueue { what(player) }
    else if let all = Library.shared.root.child(key: "songs"), all.firstTrack != nil { player.playNode(all, shuffle: true) }          // nothing has ever been played: anything, then
    await player.untilHeard()
}

struct PlayIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play"
    static let description = IntentDescription("Goes on with the music in Cadence.")
    static let openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult { await ask { $0.resume() }; return .result() }
}

struct PlayPauseIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let description = IntentDescription("Starts or pauses the music in Cadence.")
    static let openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult { await ask { if $0.isOn { $0.pause() } else { $0.resume() } }; return .result() }
}

struct NextSongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Next Song"
    static let description = IntentDescription("Skips to the next song in Cadence.")
    static let openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult { await ask { $0.step(1); $0.resume() }; return .result() }
}

struct PreviousSongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Previous Song"
    static let description = IntentDescription("Goes back to the start of the song, or to the song before it.")
    static let openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult { await ask { $0.previousOrRestart(); $0.resume() }; return .result() }
}

struct NextAlbumIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Next Album"
    static let description = IntentDescription("Moves on to the next album or folder in Cadence.")
    static let openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult { await ask { $0.stepGroup(1); $0.resume() }; return .result() }
}

struct ShuffleAllIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Shuffle All Songs"
    static let description = IntentDescription("Plays every song in Cadence in a random order.")
    static let openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult {
        await Library.shared.waitUntilLoaded()
        if let all = Library.shared.root.child(key: "songs"), all.firstTrack != nil { Player.shared.playNode(all, shuffle: true) }
        await Player.shared.untilHeard()
        return .result()
    }
}

struct CadenceShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayPauseIntent(), phrases: ["Play or pause \(.applicationName)"], shortTitle: "Play or Pause", systemImageName: "playpause.fill")
        AppShortcut(intent: PlayIntent(), phrases: ["Play \(.applicationName)", "Resume \(.applicationName)"], shortTitle: "Play", systemImageName: "play.fill")
        AppShortcut(intent: NextSongIntent(), phrases: ["Next song in \(.applicationName)"], shortTitle: "Next Song", systemImageName: "forward.end.fill")
        AppShortcut(intent: PreviousSongIntent(), phrases: ["Previous song in \(.applicationName)"], shortTitle: "Previous Song", systemImageName: "backward.end.fill")
        AppShortcut(intent: NextAlbumIntent(), phrases: ["Next album in \(.applicationName)"], shortTitle: "Next Album", systemImageName: "opticaldisc")
        AppShortcut(intent: ShuffleAllIntent(), phrases: ["Shuffle \(.applicationName)", "Shuffle all songs in \(.applicationName)"], shortTitle: "Shuffle All", systemImageName: "shuffle")
    }
}
