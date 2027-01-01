// Glancer — keeps the widget's folder up to date while the music plays, and tells iOS when there is something new on it.

import UIKit
import WidgetKit

@MainActor
final class Glancer {
    static let shared = Glancer()
    private var told = Glance.read(), work: Task<Void, Never>?
    private static let line = DispatchQueue(label: "cadence.glance", qos: .utility)          // one after the other, in the order they were told

    private init() {
        // An app that is put away for good falls silent. The widget has to know.
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if var g = Glancer.shared.told, g.playing { g.playing = false; Glancer.line.sync { Glancer.write(g, nil) }; WidgetCenter.shared.reloadTimelines(ofKind: Glance.kind) } }
        }
    }

    /// Something about the song may have changed. A run of changes is one.
    func tell() {
        guard Glance.folder != nil, !Trial.on else { return }
        let p = Player.shared
        if let told, told.id == p.current?.id ?? "", told.playing == p.isOn, work == nil { return }
        work?.cancel()
        work = Task { try? await Task.sleep(for: .milliseconds(250)); if !Task.isCancelled { await now() } }
    }

    /// The song is the same and its colours are not.
    func restyle() { told = nil; tell() }

    func now() async {
        guard Glance.folder != nil, !Trial.on, let t = Player.shared.current else { return }
        let new = told?.id != t.id || told?.title != t.title
        var g = Glance(id: t.id, title: t.title, artist: t.artistName, album: t.albumName, playing: Player.shared.isOn)
        var picture: Data?
        if new {
            g.inks = await ArtStore.shared.palette(t)
            var img = await ArtStore.shared.image(t, px: 384)
            if img == nil { img = await Task.detached { Sleeve.image(Sleeve.name(t, ""), px: 384).map { UIImage(cgImage: $0) } }.value }
            picture = await Task.detached { [img] in img?.jpegData(compressionQuality: 0.85) }.value
            guard Player.shared.current == t else { return }                 // it has gone on meanwhile, and says so itself
            g.playing = Player.shared.isOn
        } else { g.inks = told?.inks ?? g.inks }
        work = nil
        guard g != told else { return }
        told = g
        await put(g, picture)
    }
    private func put(_ g: Glance, _ picture: Data?) async {
        await withCheckedContinuation { c in Self.line.async { Self.write(g, picture); c.resume() } }
        WidgetCenter.shared.reloadTimelines(ofKind: Glance.kind)
    }
    /// There is no song any more.
    func gone() {
        guard Glance.folder != nil, !Trial.on, told?.id != "" else { return }
        work?.cancel(); work = nil
        let g = Glance(title: "Cadence"); told = g
        Task { await put(g, Data()) }
    }

    nonisolated private static func write(_ g: Glance, _ picture: Data?) {
        // It is looked at on a locked phone as well.
        if let picture, picture.isEmpty, let to = Glance.cover { try? FileManager.default.removeItem(at: to) } else if let picture, let to = Glance.cover { try? picture.write(to: to, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
        if let to = Glance.file, let d = try? JSONEncoder().encode(g) { try? d.write(to: to, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
    }
}
