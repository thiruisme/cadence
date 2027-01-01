// Library — finds the music, reads its tags and builds the tree.
//
// Two sources: audio files in the app's own Documents folder (put there with Finder or the Files
// app), and, if allowed, the songs in the iPhone's Music library that can be played by another app.
//
// Launch is immediate: the index saved by the last run is published first; the disk is checked
// afterwards and only files whose size or date changed are read again. All of it runs off the main thread.

import AVFoundation
import CryptoKit
import MediaPlayer
import Observation
import os

let log = Logger(subsystem: "com.pocket.cadence.phone", category: "cadence")

@MainActor @Observable
final class Library {
    static let shared = Library()

    private(set) var root = Node(.root, "Library", key: "", viewKey: "root")
    private(set) var trackCount = 0
    private(set) var scanning = false
    private(set) var generation = 0            // goes up each time a new tree is published
    private(set) var lists = 0                 // goes up each time a playlist has changed
    @ObservationIgnored private var tracks: [Track]?                             // as the last scan of this run left them
    @ObservationIgnored private var songs: [String: Track] = [:]                 // every one by its id
    @ObservationIgnored private var about: [String: [Track]]?                    // and by what it says of itself; made when it is first needed
    private(set) var loaded = false            // a whole tree (even an empty one) has been published
    private(set) var slow = false              // it is taking longer than one waits without a word
    @ObservationIgnored private var again = false                                // something was asked for that the scan now running may have missed

    nonisolated static let musicRoot: URL = URL.documentsDirectory
    nonisolated static let dataDir: URL = {
        let d = URL.applicationSupportDirectory.appending(path: "Cadence")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    var useMediaLibrary: Bool {
        get { UserDefaults.standard.object(forKey: "mediaLibrary") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "mediaLibrary"); rescan() }
    }
    var mediaLibraryStatus: MPMediaLibraryAuthorizationStatus { MPMediaLibrary.authorizationStatus() }

    /// The first picture the app draws waits a moment for what the last run wrote down, which is read in a few milliseconds:
    /// then it opens complete, where it was left, and not on an empty page.
    func start() {
        let first = Left(), there = [Scanner.indexURL, Accounts.file].contains { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
        scan(first)
        if there, first.come.wait(timeout: .now() + .milliseconds(150)) == .success { take(first) }
        watch()
        Task { try? await Task.sleep(for: .milliseconds(400)); if !loaded { slow = true } }
    }

    /// What the last run left, on its way to the main thread: whoever is first there takes it.
    private final class Left: Sendable {
        struct Things: Sendable { let shelf: Shelf, lists: [Playlist]? }
        let come = DispatchSemaphore(value: 0)
        private let box = OSAllocatedUnfairLock<(things: Things?, put: Bool)>(initialState: (nil, false))
        /// Only the first tree goes this way. False for any after it.
        func put(_ t: Things) -> Bool {
            let new = box.withLock { b in if b.put { return false }; b = (t, true); return true }
            if new { come.signal() }
            return new
        }
        func take() -> Things? { box.withLock { b in defer { b.things = nil }; return b.things } }
    }
    private func take(_ first: Left) {
        guard let t = first.take() else { return }
        Playlists.shared.take(t.lists)
        publish(t.shelf, true)
    }

    /// For callers that arrive before the first tree does (an intent run while the app was not open).
    func waitUntilLoaded() async {
        for _ in 0..<100 where !loaded { try? await Task.sleep(for: .milliseconds(50)) }
    }
    func rescan() { scan() }

    private func scan(_ first: Left? = nil) {
        guard !scanning else { again = true; return }
        scanning = true
        let media = useMediaLibrary, known = tracks, late = !serversKnown
        Task.detached(priority: known == nil ? .userInitiated : .utility) {
            let kept = Playlists.read(), served = late && Served.shared.read()
            let found = await Scanner.run(known: known, media: media, served: served) { shelf, whole in
                if whole, let first, first.put(Left.Things(shelf: shelf, lists: kept)) { await MainActor.run { Library.shared.take(first) } }
                else { await MainActor.run { Playlists.shared.take(kept); Library.shared.publish(shelf, whole) } }
            }
            await MainActor.run {
                Playlists.shared.take(kept)
                Served.shared.begin()
                let lib = Library.shared
                if served { lib.serversKnown = true }
                if let found { lib.tracks = found }
                lib.scanning = false
                if !lib.loaded { lib.loaded = true; lib.generation += 1 }
                lib.next()
            }
        }
    }
    /// What was asked for while there was something else to do.
    private func next() {
        if again { again = false; rescan() } else if behind { behind = false; served() }
    }

    @ObservationIgnored private var serversKnown = false                          // what the last run left of them has been read
    @ObservationIgnored private var behind = false                               // the servers have had news while something else was going on
    @ObservationIgnored private var twins: [String: String] = [:]                // the servers' songs that are on the phone as well, and as what

    /// The servers have other songs than they had: the library is put together again. Nothing is read for that.
    func served() {
        guard !scanning, let local = tracks else { behind = true; return }
        scanning = true
        let all = Streams.shared.servers.map { ($0.id, $0.catalogue.songs) }
        Task.detached(priority: .utility) {
            Served.shared.set(all)
            let shelf = Scanner.shelf(local)
            await MainActor.run { let lib = Library.shared; lib.publish(shelf, true); lib.scanning = false; lib.next() }
        }
    }

    private func publish(_ shelf: Shelf, _ whole: Bool) {
        Served.shared.begin()
        let found = shelf.songs, tree = shelf.tree
        songs = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }); about = nil; twins = shelf.twins; likes = nil
        Playlists.shared.served()
        tree.put(Playlists.shared.page(), before: "folders")
        root = tree
        trackCount = found.count
        generation += 1
        if whole { loaded = true; History.shared.settle() }
        #if DEBUG || TRIALS
        if whole, generation == 1 { log.info("library: \(found.count) songs, \(Load.age) ms after the start") }
        #endif
        guard whole else { return }                  // the rest of an import is still to come: what is remembered of the last run waits for it
        ArtStore.shared.warm(tree.child(key: "albums")?.children.flatMap(\.directTracks) ?? [])
        Player.shared.libraryChanged()
        AppModel.shared.restoreOnce()                // here and not when the page hears of it: the first picture is then already the right one
        if generation > 1 { EvenVolume.shared.keep(found) }
        if generation > 1, !found.isEmpty {          // not the index as it was, but another library: what was worked out for songs that are gone can go too
            Task.detached(priority: .background) {
                await SongMapStore.shared.keep(Set(found.map(SongMapStore.fileName)))
                await WaveformStore.shared.keep(Set(found.map(WaveformStore.fileName)))
            }
        }
    }

    // ----- Music that is copied in while the app is open -----

    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var arriving: Task<Void, Never>?

    /// The folder says when something is put into it. Costs nothing while it is quiet.
    private func watch() {
        let fd = open(Self.musicRoot.path(percentEncoded: false), O_EVTONLY)
        guard fd >= 0 else { return }
        let w = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        w.setEventHandler { MainActor.assumeIsolated { Library.shared.arrivals() } }
        w.setCancelHandler { close(fd) }
        w.resume()
        watcher = w
    }
    /// A new album's folder is announced, its songs are not: so look again until a look finds nothing new.
    private func arrivals() {
        arriving?.cancel()
        arriving = Task {
            var seen = -1
            repeat {
                try? await Task.sleep(for: .seconds(seen < 0 ? 1.5 : 3))
                guard !Task.isCancelled, UIApplication.shared.applicationState != .background else { return }          // coming back looks anyway
                seen = generation
                rescan()
                while scanning { try? await Task.sleep(for: .milliseconds(200)); if Task.isCancelled { return } }
            } while generation != seen
        }
    }

    var version: [Int] { [generation, lists] }

    func playlistsChanged() {
        root.put(Playlists.shared.page(), before: "folders")
        lists += 1
    }

    func song(_ id: String) -> Track? { songs[id] ?? twins[id].flatMap { songs[$0] } }
    var allSongs: [Track] { songs.values.sorted { $0.id < $1.id } }
    /// The same song as this server knows it; nil: it is not there.
    func song(_ id: String, on account: String) -> String? {
        if let s = Track.served(id), s.account == account { return s.song }
        if likes == nil { likes = Dictionary(grouping: twins.keys) { twins[$0]! } }
        return likes?[id]?.lazy.compactMap(Track.served).first { $0.account == account }?.song
    }
    @ObservationIgnored private var likes: [String: [String]]?                    // the twins the other way round, made when first needed
    /// A playlist's song: by its id, or, if its file is not there any more, one that says the same of itself and is as long.
    func song(_ s: Playlist.Song) -> Track? {
        if let t = song(s.id) { return t }
        if about == nil { about = Dictionary(grouping: songs.values) { Playlist.Song.about($0.title, $0.artist, $0.album) } }
        return about?[s.about]?.filter { abs($0.duration - s.duration) < 2 }.min { $0.id < $1.id }
    }

    func node(keyPath: [String]) -> Node? {
        var n = root
        for k in keyPath { guard let next = n.child(key: k) else { return nil }; n = next }
        return n
    }

    /// Where a song lives in one of the categories ("albums", "artists", "folders"): the key path of its album or folder.
    func keyPath(for t: Track, in category: String) -> [String]? {
        switch category {
        case "folders":
            guard t.isFile else { return nil }
            return ["folders"] + (t.relPath as NSString).deletingLastPathComponent.split(separator: "/").map(String.init)
        case "artists":
            return ["artists", Scanner.artistKey(t), t.albumName.lowercased()]
        default:
            return ["albums", Scanner.artistKey(t) + "\u{1f}" + t.albumName.lowercased()]
        }
    }
}

// ---------- The work, off the main thread ----------

private struct SavedIndex: Codable {
    static let now = 4                   // goes up when tags are read in another way: then every file is read again, while the old answers are shown
    var version = now
    var tracks: [Track]
}

/// The library as it is shown.
struct Shelf: Sendable { let songs: [Track], tree: Node, twins: [String: String] }

enum Scanner {
    static let audioExtensions: Set<String> = ["mp3", "m4a", "m4b", "aac", "wav", "aif", "aiff", "caf", "flac", "alac"]
    private static let pictureExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "webp"]
    private static let coverNames = ["cover", "folder", "front", "album", "albumart"]
    private static let otherPictures = ["back", "inlay", "inside", "booklet", "disc", "cd", "tray", "small", "thumb"]

    static var indexURL: URL { Library.dataDir.appending(path: "library.plist") }

    static func artistKey(_ t: Track) -> String { t.groupArtist.lowercased() }

    private static func byID(_ t: [Track]) -> [String: Track] { Dictionary(t.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }

    /// `known`: what the last scan of this run found; nil at launch, and then it is what the last run wrote down.
    /// `served`: the servers' songs have just been read, and have not been shown yet.
    /// `publish` gets every tree there is to show; `whole` is false for one with songs still missing, during a first import.
    /// Returns nil if the music folder could not be read: then nothing is known, and nothing changes.
    static func run(known: [Track]?, media: Bool, served: Bool, publish: @Sendable (_ shelf: Shelf, _ whole: Bool) async -> Void) async -> [Track]? {
        let began = ContinuousClock.now
        var saved = known ?? [], stale = false
        if known == nil, let data = try? Data(contentsOf: indexURL), let idx = try? PropertyListDecoder().decode(SavedIndex.self, from: data), idx.version >= 3 {
            saved = idx.tracks; stale = idx.version != SavedIndex.now
        }
        let new = served && !Served.shared.isEmpty
        if known == nil && !saved.isEmpty || new { await publish(shelf(saved), true) }
        let loaded = ContinuousClock.now

        // What is on disk now.
        var files: [File] = []
        var covers: [String: Cover] = [:]            // folder -> its best cover picture (both below the music folder)
        guard walk(&files, &covers) else { return nil }
        let before = byID(saved)
        var tracks: [Track] = []
        tracks.reserveCapacity(files.count)
        var toRead: [Int] = [], unread = Set<Int>()                      // places in `tracks`, and of those the ones there is nothing at all to show for yet
        for (i, f) in files.enumerated() {
            let old = before["f/" + f.rel]
            if stale || old == nil || old!.mtime != f.mtime || old!.size != f.size { toRead.append(i); if old == nil { unread.insert(i) } }
            tracks.append(old ?? Track(id: "f/" + f.rel, relPath: f.rel))
            if tracks[i].added == nil { tracks[i].added = f.added }          // it stays what it was when the song was first seen
        }
        // Tags of new and changed files, a few files at a time. What a long import has found so far is shown and written down every other second.
        if !toRead.isEmpty {
            await withTaskGroup(of: (Int, Track).self) { group in
                var next = 0, shown = ContinuousClock.now
                func add() {
                    guard next < toRead.count else { return }
                    let i = toRead[next], f = files[i]; next += 1
                    group.addTask(priority: .utility) { (i, await readTags(rel: f.rel, mtime: f.mtime, size: f.size)) }
                }
                for _ in 0..<6 { add() }
                for await (i, t) in group {
                    let added = tracks[i].added
                    tracks[i] = t; tracks[i].added = added; unread.remove(i); add()
                    if !unread.isEmpty, ContinuousClock.now - shown > .seconds(2) {
                        let sofar = filed(tracks.indices.filter { !unread.contains($0) }.map { tracks[$0] }, covers)
                        await publish(shelf(sofar), false)
                        if saved.isEmpty { save(sofar) }
                        shown = .now
                    }
                }
            }
        }
        tracks = filed(tracks, covers)
        if media { tracks += mediaTracks() }

        let changed = stale || tracks.count != saved.count || !toRead.isEmpty || zip(tracks, saved).contains { !$0.looks(like: $1) }
        if changed {
            await publish(shelf(tracks), true)
            save(tracks)
        }
        let done = ContinuousClock.now
        log.info("library: \(tracks.count) songs, \(toRead.count) tags read, saved index \((loaded - began).ms) ms, disk check \((done - loaded).ms) ms\(changed ? ", index rewritten" : "")")
        return tracks
    }

    /// The phone's songs and the servers' together.
    static func shelf(_ local: [Track]) -> Shelf {
        let (songs, twins) = Served.shared.joined(local)
        return Shelf(songs: songs, tree: buildTree(songs), twins: twins)
    }

    private static func save(_ tracks: [Track]) {
        if let data = try? PropertyListEncoder.binary.encode(SavedIndex(tracks: tracks)) { try? data.write(to: indexURL, options: .atomic) }
    }

    /// Gives the songs what they can only have together: a cover from their folder, and one name to be filed under.
    private static func filed(_ all: [Track], _ covers: [String: Cover]) -> [Track] {
        var tracks = all
        func folder(_ t: Track) -> String { (t.relPath as NSString).deletingLastPathComponent }
        for i in tracks.indices where tracks[i].discNo == 0 { tracks[i].discNo = tracks[i].folder.disc }
        // A picture inside the file wins (it has its key already, see `readTags`), then one in its folder, or, for "Album/CD1", beside the discs.
        // The date is part of the key: another picture put in its place is another cover.
        for i in tracks.indices where tracks[i].art != .embedded {
            let dir = folder(tracks[i])
            var c = covers[dir]
            if c == nil, tracks[i].folder.disc > 0 { c = covers[(dir as NSString).deletingLastPathComponent] }
            if let c { tracks[i].art = .file(c.path); tracks[i].artKey = "F|\(c.path)|\(Int(c.mtime)).\(c.size)" } else { tracks[i].art = .none; tracks[i].artKey = "" }
        }
        // Songs of one folder that name the same album, different singers and no album artist are one album, as on a film's soundtrack, and not
        // one for each singer. Unless two of them have the same number: then they are two albums that happen to share a name.
        func set(_ t: Track) -> String { folder(t) + "\u{1f}" + t.album.lowercased() }
        var singers: [String: Set<String>] = [:], numbers: [String: [Int]] = [:]
        for t in tracks where t.albumArtist.isEmpty && !t.album.isEmpty {
            singers[set(t), default: []].insert(t.artistName.lowercased())
            if t.trackNo > 0 { numbers[set(t), default: []].append(t.discNo * 1000 + t.trackNo) }
        }
        for i in tracks.indices {
            let k = set(tracks[i]), n = numbers[k] ?? []
            tracks[i].filedUnder = tracks[i].albumArtist.isEmpty && !tracks[i].album.isEmpty && (singers[k]?.count ?? 0) > 1 && Set(n).count == n.count ? "Various Artists" : nil
        }
        return tracks
    }

    private struct Cover { var path: String, mtime: Double, size: Int64 }

    private struct File { var rel: String, mtime: Double, size: Int64, added: Double }

    private static func walk(_ files: inout [File], _ covers: inout [String: Cover]) -> Bool {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .addedToDirectoryDateKey]
        // A folder that is moved in brings its songs with it, and only of the folder itself is it known when that was.
        var came: [String: Double] = ["": 0]
        // The paths come below the music folder at once: resolving every file on its own took four fifths of the time.
        let root = Library.musicRoot.resolvingSymlinksInPath()
        guard access(root.path(percentEncoded: false), R_OK) == 0,
              let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .producesRelativePathURLs]) else { return false }
        var best: [String: Int] = [:]
        for case let url as URL in e {
            let ext = url.pathExtension.lowercased(), audio = audioExtensions.contains(ext)
            guard audio || ext.isEmpty || pictureExtensions.contains(ext) || url.hasDirectoryPath, let v = try? url.resourceValues(forKeys: keys) else { continue }
            let path = url.relativePath, since = max(v.addedToDirectoryDate?.timeIntervalSince1970 ?? 0, came[(path as NSString).deletingLastPathComponent] ?? 0)
            if v.isDirectory == true { came[path] = since; continue }
            guard audio || pictureExtensions.contains(ext) else { continue }
            let mtime = v.contentModificationDate?.timeIntervalSince1970 ?? 0, size = Int64(v.fileSize ?? 0)
            if audio { files.append(File(rel: path, mtime: mtime, size: size, added: since > 0 ? since : mtime)); continue }
            // The one that is called a cover; else one that has it in its name, any other, and last what shows the back or the disc. Of equals the larger.
            let name = url.deletingPathExtension().lastPathComponent.lowercased(), dir = (path as NSString).deletingLastPathComponent
            let rank = coverNames.firstIndex(of: name) ?? (otherPictures.contains { name.contains($0) } ? 99 : name.contains("cover") || name.contains("front") ? 20 : 50)
            if let b = best[dir], b < rank || b == rank && covers[dir]!.size >= size { continue }
            best[dir] = rank; covers[dir] = Cover(path: path, mtime: mtime, size: size)
        }
        files.sort { $0.rel < $1.rel }
        return true
    }

    private static func firstYear(in s: String) -> Int {
        var digits = 0, value = 0
        for ch in s.unicodeScalars {
            if ch.value >= 48 && ch.value <= 57 { value = value * 10 + Int(ch.value - 48); digits += 1; if digits == 4 { return value > 1000 ? value : 0 } }
            else { digits = 0; value = 0 }
        }
        return 0
    }

    private static func leadingInt(_ s: String) -> Int { min(99_999, Int(s.drop { $0 == " " }.prefix { $0.isASCII && $0.isNumber }) ?? 0) }

    /// Old tags do not say how they are written: what is handed over as Latin letters is often UTF-8 or Shift-JIS, and Tamil and Japanese names
    /// come out as gibberish. Real Latin text holds none of the control characters 80…9F.
    static func readable(_ s: String) -> String {
        let s = s.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters.subtracting(CharacterSet(charactersIn: "\u{80}"..."\u{9f}"))))
        guard s.unicodeScalars.contains(where: { $0.value >= 0x80 }), s.unicodeScalars.allSatisfy({ $0.value < 0x100 }) else { return s }
        let bytes = Data(s.unicodeScalars.map { UInt8($0.value) })
        if let u = String(data: bytes, encoding: .utf8) { return u }
        guard s.unicodeScalars.contains(where: { (0x80...0x9f).contains($0.value) }) else { return s }
        let japanese = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)))
        return String(data: bytes, encoding: japanese) ?? String(data: bytes, encoding: .windowsCP1252) ?? s
    }

    static func readTags(rel: String, mtime: Double, size: Int64) async -> Track {
        var t = Track(id: "f/" + rel, relPath: rel)
        t.mtime = mtime; t.size = size
        let asset = AVURLAsset.song(Library.musicRoot.appending(path: rel))
        if let d = try? await asset.load(.duration), d.seconds.isFinite { t.duration = d.seconds }
        var original = 0, compilation = false
        // The whole list and not `.commonMetadata`: that one is empty for FLAC, WAV and CAF, though their items carry the common keys too.
        let items = (try? await asset.load(.metadata)) ?? []
        // The cover's key is the picture's own: songs with the same cover share it, and a different picture in the same file is a different cover.
        if let d = await Embedded.cover(items, asset.url) { t.art = .embedded; t.artKey = "E|" + SHA256.hash(data: d).prefix(8).map { String(format: "%02x", $0) }.joined() }
        for item in items {
            let name = item.identifier, plain = ((item.key as? String) ?? "").lowercased()          // iTunes' oldest tags (ID3v2.2) and FLAC's have no identifier
            func string() async -> String { readable(((try? await item.load(.stringValue)) ?? nil) ?? "") }
            func pair() async -> Int {                    // "3/12" in ID3, eight bytes in MPEG-4
                if let s = (try? await item.load(.stringValue)) ?? nil, !s.isEmpty { return leadingInt(s) }
                if let n = (try? await item.load(.numberValue)) ?? nil { return min(99_999, max(0, n.intValue)) }
                if let d = (try? await item.load(.dataValue)) ?? nil, d.count >= 4 { return Int(d[2]) << 8 | Int(d[3]) }
                return 0
            }
            func called(_ ids: AVMetadataIdentifier..., or keys: String...) -> Bool { name.map(ids.contains) == true || keys.contains(plain) }
            // The first of each kind counts.
            if item.commonKey == .commonKeyTitle { if t.title.isEmpty { t.title = await string() }
            } else if item.commonKey == .commonKeyArtist { if t.artist.isEmpty { t.artist = await string() }
            } else if item.commonKey == .commonKeyAlbumName { if t.album.isEmpty { t.album = await string() }
            } else if called(.id3MetadataTrackNumber, .iTunesMetadataTrackNumber, or: "tracknumber", "track", "trk", "info-track", "info-track number") { if t.trackNo == 0 { t.trackNo = await pair() }
            } else if called(.id3MetadataPartOfASet, .iTunesMetadataDiscNumber, or: "discnumber", "disc", "tpa") { if t.discNo == 0 { t.discNo = await pair() }
            } else if called(.id3MetadataBand, .iTunesMetadataAlbumArtist, or: "albumartist", "album artist", "tp2") { if t.albumArtist.isEmpty { t.albumArtist = await string() }
            } else if called(.id3MetadataYear, .id3MetadataRecordingTime, .iTunesMetadataReleaseDate, or: "date", "year", "tye", "info-year") { if t.year == 0 { t.year = firstYear(in: await string()) }
            } else if called(.id3MetadataOriginalReleaseYear, or: "originaldate", "originalyear", "tory", "tdor", "tor") { if original == 0 { original = firstYear(in: await string()) }
            } else if name?.rawValue == "itsk/cpil" || called(or: "tcmp", "tcp", "compilation") { compilation = await pair() == 1 }
        }
        if t.year == 0 { t.year = original }
        if t.albumArtist.isEmpty, compilation { t.albumArtist = "Various Artists" }
        if t.artist.isEmpty { t.artist = t.albumArtist }
        // File name fallbacks: "07 - Song name.mp3" gives track 7 and the title "Song name", "1-03 Song name" (iTunes) disc 1 and track 3.
        if t.trackNo == 0 || t.title.isEmpty {
            var file = Substring(((rel as NSString).lastPathComponent as NSString).deletingPathExtension)
            if let m = file.prefixMatch(of: /([1-9])-(\d\d)(?=[ ._-])/) { if t.discNo == 0 { t.discNo = Int(m.1) ?? 0 }; file = file.dropFirst(2) }
            let digits = file.prefix(3).prefix { $0.isASCII && $0.isNumber }
            let rest = file.dropFirst(digits.count).drop { " -._".contains($0) }
            let numbered = !digits.isEmpty && !rest.isEmpty && rest.count < file.count - digits.count
            if t.trackNo == 0 && numbered { t.trackNo = Int(digits) ?? 0 }
            if t.title.isEmpty { t.title = String(numbered ? rest : file).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        return t
    }

    /// Songs in the iPhone's Music library that another app may play (not the protected or cloud-only ones). Asked for again only when that library has changed.
    private static func mediaTracks() -> [Track] {
        guard MPMediaLibrary.authorizationStatus() == .authorized else { return [] }
        let changed = MPMediaLibrary.default().lastModifiedDate
        if let m = media.withLock({ $0 }), m.changed == changed { return m.tracks }
        var out: [Track] = []
        let q = MPMediaQuery.songs()
        q.addFilterPredicate(MPMediaPropertyPredicate(value: false, forProperty: MPMediaItemPropertyIsCloudItem))
        q.addFilterPredicate(MPMediaPropertyPredicate(value: false, forProperty: MPMediaItemPropertyHasProtectedAsset))
        for item in q.items ?? [] {
            guard let url = item.assetURL, !item.hasProtectedAsset, !item.isCloudItem else { continue }
            var t = Track(id: "m/\(item.persistentID)", relPath: "")
            t.mediaID = item.persistentID
            t.mediaURL = url
            t.title = item.title ?? "Untitled"
            t.artist = item.artist ?? ""
            t.album = item.albumTitle ?? ""
            t.albumArtist = item.albumArtist ?? (item.isCompilation ? "Various Artists" : "")
            t.trackNo = item.albumTrackNumber
            t.discNo = item.discNumber
            t.duration = item.playbackDuration
            t.added = item.dateAdded.timeIntervalSince1970
            if let d = item.releaseDate { t.year = Calendar.current.component(.year, from: d) }
            else if let y = item.value(forProperty: "year") as? Int { t.year = y }
            if item.artwork != nil { t.art = .media(item.persistentID); t.artKey = t.album.isEmpty ? "M|s\(item.persistentID)" : "M|\(item.albumPersistentID)" }
            out.append(t)
        }
        media.withLock { [out] in $0 = (changed, out) }
        return out
    }
    private static let media = OSAllocatedUnfairLock<(changed: Date, tracks: [Track])?>(initialState: nil)

    // ---------- The tree ----------

    static func buildTree(_ tracks: [Track]) -> Node {
        let root = Node(.root, "Library", key: "", viewKey: "root")
        let folders = Node(.category, "Folders", key: "folders", viewKey: "folders")
        let artists = Node(.category, "Artists", key: "artists", viewKey: "artists")
        let albums = Node(.category, "Albums", key: "albums", viewKey: "albums")
        let songs = Node(.category, "Songs", key: "songs", viewKey: "songs")
        for c in [artists, albums, songs, folders] { root.add(c) }

        // Folders mirror the directories below the music folder.
        var dirs: [String: Node] = ["": folders]
        var folderCount = 0
        for t in tracks where t.isFile {
            let rel = (t.relPath as NSString).deletingLastPathComponent
            var dir = dirs[rel]
            if dir == nil {
                var at = folders, sofar = ""
                for part in rel.split(separator: "/").map(String.init) {
                    sofar = sofar.isEmpty ? part : sofar + "/" + part
                    if let next = dirs[sofar] { at = next } else {
                        let next = Node(.folder, part, key: part, viewKey: "folders")
                        at.add(next); dirs[sofar] = next; folderCount += 1; at = next
                    }
                }
                dir = at
            }
            dir!.add(.song(t, t.artistName))
        }
        @discardableResult func finishFolder(_ f: Node) -> Int {
            f.children.sort { a, b in
                if (a.kind == .track) != (b.kind == .track) { return b.kind == .track }
                if let x = a.track, let y = b.track { return natLess(x.fileName, y.fileName) }
                return natLess(a.title, b.title)
            }
            var sub = 0, count = 0
            for c in f.children { if c.kind == .folder { sub += 1; count += finishFolder(c) } else { count += 1 } }
            f.subtitle = sub > 0 ? "\(plural(sub, "folder")), \(plural(count, "song"))" : plural(count, "song")
            return count
        }
        finishFolder(folders)
        folders.subtitle = folderCount > 0 ? plural(folderCount, "folder") : folders.children.isEmpty ? "Nothing here yet" : plural(folders.children.count, "song")

        // Artists > albums > songs, and the flat Albums list (separate nodes, the same songs).
        var artistMap: [String: Node] = [:]
        var albumMap: [String: (Node, Node)] = [:]
        for t in tracks {
            let an = t.groupArtist
            let ak = an.lowercased(), lk = ak + "\u{1f}" + t.albumName.lowercased()
            var pair = albumMap[lk]
            if pair == nil {
                var artist = artistMap[ak]
                if artist == nil { artist = Node(.artist, an, key: ak, viewKey: "artist"); artists.add(artist!); artistMap[ak] = artist }
                let under = Node(.album, t.albumName, key: t.albumName.lowercased(), viewKey: "album")
                let flat = Node(.album, t.albumName, key: lk, viewKey: "album")
                flat.subtitle = an
                artist!.add(under); albums.add(flat)
                pair = (under, flat); albumMap[lk] = pair
            }
            for album in [pair!.0, pair!.1] {
                album.add(.song(t, t.artistName))
                if t.year > album.year { album.year = t.year }
                album.added = max(album.added, t.added ?? 0)
            }
        }
        func byTrackNo(_ a: Node, _ b: Node) -> Bool {
            let x = a.track!, y = b.track!
            if x.discNo != y.discNo { return x.discNo < y.discNo }
            if x.trackNo != y.trackNo { return x.trackNo < y.trackNo }
            return natLess(x.title, y.title)
        }
        for album in albums.children { album.children.sort(by: byTrackNo) }
        albums.children.sort { natLess($0.title, $1.title) }
        artists.children.sort { natLess($0.title, $1.title) }
        for artist in artists.children {
            var count = 0
            for album in artist.children {
                album.children.sort(by: byTrackNo)
                count += album.children.count
                album.subtitle = album.year > 0 ? "\(album.year), \(plural(album.children.count, "song"))" : plural(album.children.count, "song")
            }
            artist.children.sort { $0.year != $1.year ? $0.year < $1.year : natLess($0.title, $1.title) }
            artist.subtitle = "\(plural(artist.children.count, "album")), \(plural(count, "song"))"
        }
        artists.subtitle = plural(artists.children.count, "artist")
        albums.subtitle = plural(albums.children.count, "album")

        // Songs: everything, by title.
        for t in tracks { songs.add(.song(t, t.byline)) }
        songs.children.sort { natLess($0.title, $1.title) }
        songs.subtitle = plural(tracks.count, "song")
        return root
    }
}

extension PropertyListEncoder {
    static var binary: PropertyListEncoder { let e = PropertyListEncoder(); e.outputFormat = .binary; return e }
}

extension AVURLAsset {
    /// A song's file, opened as it has to be. MP3, bare AAC and FLAC may not say how long they are, or say it wrong: they are measured, not guessed at.
    /// And a file called .alac is the MPEG-4 kind, which iOS does not know by that name.
    static func song(_ url: URL) -> AVURLAsset {
        switch url.pathExtension.lowercased() {
        case "mp3", "aac", "flac": AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        case "alac": AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: "audio/mp4"])
        default: AVURLAsset(url: url)
        }
    }
}

extension Duration {
    var ms: Int { Int(components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000) }
}
