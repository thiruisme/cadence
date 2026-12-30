// Glance — what the widget shows: the song, its colours and its cover, in a folder the app and the widget share.

import Foundation

struct Glance: Codable, Equatable, Sendable {
    var id = "", title = "", artist = "", album = ""
    var playing = false
    var inks = Palette()

    static let kind = "playing"
    /// Nil where the app was signed without the shared folder: then there is a widget with nothing on it, and nothing else is amiss.
    static let folder = (Bundle.main.object(forInfoDictionaryKey: "CadenceGroup") as? String).flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
    static var file: URL? { folder?.appending(path: "glance.json") }
    static var cover: URL? { folder?.appending(path: "cover.jpg") }

    static func read() -> Glance? { file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Glance.self, from: $0) } }
}
