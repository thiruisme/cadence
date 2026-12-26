// Import — music picked in the Files app's own window is copied into Cadence's folder, files and whole folders alike.
// The library notices what arrives there by itself.

import Foundation
import Observation

@MainActor @Observable
final class Import {
    static let shared = Import()
    var picking = false                                     // the window is open
    private(set) var copying = false

    func take(_ picked: [URL]) {
        copying = true
        Task {
            let whole = await Task.detached(priority: .userInitiated) {
                var whole = true
                for url in picked { if !Self.copy(url) { whole = false } }
                return whole
            }.value
            Library.shared.rescan()
            copying = false
            Haptics.shared.play(whole ? .land : .edge)
        }
    }

    /// False if it could not be copied.
    nonisolated private static func copy(_ url: URL) -> Bool {
        // Cadence's own folder, or what is in it, is here already; and a folder around it would be copied into itself.
        let from = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents, home = Library.musicRoot.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        if from.starts(with: home) { return true }
        if home.starts(with: from) { return false }
        let ours = url.startAccessingSecurityScopedResource()
        defer { if ours { url.stopAccessingSecurityScopedResource() } }
        var trouble: NSError?, done = false
        // Reading by way of the coordinator fetches what is still in iCloud.
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &trouble) { there in
            done = (try? FileManager.default.copyItem(at: there, to: place(for: url.lastPathComponent))) != nil
        }
        return done && trouble == nil
    }

    /// Where it goes: under its own name, or that name and a number if there is one already.
    nonisolated private static func place(for name: String) -> URL {
        let root = Library.musicRoot, plain = root.appending(path: name)
        let there = { (u: URL) in FileManager.default.fileExists(atPath: u.path(percentEncoded: false)) }
        guard there(plain) else { return plain }
        let stem = plain.deletingPathExtension().lastPathComponent, kind = plain.pathExtension
        for n in 2... {
            let u = root.appending(path: "\(stem) \(n)" + (kind.isEmpty ? "" : ".\(kind)"))
            if !there(u) { return u }
        }
        return plain
    }
}
