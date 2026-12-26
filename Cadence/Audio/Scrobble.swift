// Scrobbler — the listening log for ListenBrainz.
//
// Every song that counts as listened to is appended as one line to scrobbles.tsv, and goes to ListenBrainz from there, up to a
// hundred at a time, as soon as there is a way to it. What it has taken is removed; without a network, or without a token, the
// lines wait. The few it will not have are kept in refused.tsv, so nothing heard is ever thrown away. On from the first
// sign-in until the sign-out.
// A line: start time (seconds since 1970) TAB length in seconds TAB track number TAB artist TAB
// album TAB title TAB album artist.

import Foundation
import Observation

@MainActor @Observable
final class Scrobbler {
    static let shared = Scrobbler()
    private(set) var pending = 0
    var isOn: Bool = UserDefaults.standard.bool(forKey: "scrobble") {
        didSet { UserDefaults.standard.set(isOn, forKey: "scrobble"); if isOn { nextTry = 0; atOnce = Self.most; sync() } }
    }
    @ObservationIgnored private var sending = false
    @ObservationIgnored private var nextTry = 0.0
    @ObservationIgnored private var atOnce = Scrobbler.most
    nonisolated private static let most = 100
    private static let logURL = Library.dataDir.appending(path: "scrobbles.tsv")
    private static let refusedURL = Library.dataDir.appending(path: "refused.tsv")
    private static let files = DispatchQueue(label: "cadence.scrobble", qos: .utility)

    func start() {
        let url = Self.logURL
        Self.files.async {
            let n = Self.lines((try? Data(contentsOf: url)) ?? Data())
            Task { @MainActor in
                Scrobbler.shared.pending = n
                try? await Task.sleep(for: .seconds(6))
                Scrobbler.shared.sync()
            }
        }
    }

    nonisolated private static func lines(_ d: Data) -> Int { d.reduce(0) { $0 + ($1 == 10 ? 1 : 0) } }
    nonisolated private static func clean(_ s: String) -> String { s.replacing("\t", with: " ").replacing("\n", with: " ").replacing("\r", with: " ") }

    func record(_ t: Track, startedAt: Double) {
        guard isOn, !t.title.isEmpty, !Trial.on else { return }
        let line = "\(Int(startedAt))\t\(Int(t.duration + 0.5))\t\(t.trackNo)\t\(Self.clean(t.artist))\t\(Self.clean(t.album))\t\(Self.clean(t.title))\t\(Self.clean(t.albumArtist))\n"
        let url = Self.logURL
        Self.files.async {
            if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
            guard let h = try? FileHandle(forWritingTo: url) else { return }
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            guard (try? h.write(contentsOf: Data(line.utf8))) != nil else { return }
            Task { @MainActor in
                Scrobbler.shared.pending += 1
                try? await Task.sleep(for: .seconds(8))
                Scrobbler.shared.sync()
            }
        }
    }

    // ---------- Sending ----------

    func sync() {
        guard isOn, !sending, pending > 0, ListenBrainz.shared.isIn, !Trial.on, CFAbsoluteTimeGetCurrent() >= nextTry else { return }
        sending = true
        Task {
            defer { sending = false }
            while isOn, let account = ListenBrainz.shared.account {
                let logURL = Self.logURL, refusedURL = Self.refusedURL, most = atOnce
                let (rows, length) = await Task.detached {
                    let d = (try? Data(contentsOf: logURL)) ?? Data()
                    var end = 0, n = 0
                    for (i, b) in d.enumerated() where b == 10 { n += 1; end = i + 1; if n == most { break } }
                    return (String(decoding: d.prefix(end), as: UTF8.self).split(separator: "\n").map(String.init), end)
                }.value
                guard length > 0 else { pending = 0; return }
                let refused: [String]
                switch await send(rows, account) {
                case .taken(let but): refused = but
                case .fewer:
                    atOnce = max(1, rows.count / 2)
                    try? await Task.sleep(for: .seconds(1.1))                // it asks for no more than one call a second
                    continue
                case .wait: return
                }
                pending = await withCheckedContinuation { done in            // lines logged meanwhile stay where they are
                    Self.files.async {
                        if !refused.isEmpty {
                            let old = (try? Data(contentsOf: refusedURL)) ?? Data()
                            try? (old + Data(refused.map { $0 + "\n" }.joined().utf8)).write(to: refusedURL, options: .atomic)
                        }
                        let rest = Data(((try? Data(contentsOf: logURL)) ?? Data()).dropFirst(length))
                        try? rest.write(to: logURL, options: .atomic)
                        done.resume(returning: Self.lines(rest))
                    }
                }
                if pending == 0 { atOnce = Self.most; return }
                try? await Task.sleep(for: .seconds(1.1))
            }
        }
    }

    private enum Round { case taken(but: [String]), fewer, wait }

    /// One round: taken, but for the lines it will not have; or to be tried with fewer; or everything waits.
    private func send(_ rows: [String], _ account: ListenBrainz.Account) async -> Round {
        var refused: [String] = [], listens: [[String: Any]] = []
        for row in rows {
            let f = row.split(separator: "\t", omittingEmptySubsequences: false).map { String($0).precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespaces) }
            // No artist, no title, or a clock that was wrong: it takes nothing from before October 2002.
            guard f.count >= 7, let at = Int(f[0]), at >= 1_033_430_400, !f[5].isEmpty, !(f[3].isEmpty && f[6].isEmpty) else { refused.append(row); continue }
            var more: [String: Any] = ["media_player": "Cadence", "submission_client": "Cadence", "submission_client_version": ListenBrainz.version]
            if let n = Int(f[1]), n > 0 { more["duration_ms"] = n * 1000 }
            if let n = Int(f[2]), n > 0 { more["tracknumber"] = f[2] }
            var song: [String: Any] = ["artist_name": f[3].isEmpty ? f[6] : f[3], "track_name": f[5], "additional_info": more]
            if !f[4].isEmpty { song["release_name"] = f[4] }
            listens.append(["listened_at": at, "track_metadata": song])
        }
        if listens.isEmpty { return .taken(but: refused) }
        guard let body = try? JSONSerialization.data(withJSONObject: ["listen_type": listens.count == 1 ? "single" : "import", "payload": listens]) else { return .wait }
        let a = await ListenBrainz.call("submit-listens", account.token, body: body)
        if a.code == 200, a.json != nil { return .taken(but: refused) }
        log.info("listenbrainz: \(a.code), \(rows.count) waiting")
        switch a.code {
        case 401: if ListenBrainz.shared.account == account { ListenBrainz.shared.lost() }
        case 400 where a.json != nil:                        // something in it is not to its taste: half as many each time, until it is found
            if listens.count > 1 { return .fewer }
            atOnce = Self.most
            return .taken(but: rows)
        case 429: nextTry = CFAbsoluteTimeGetCurrent() + min(3600, max(1, a.wait ?? 60))
        default: nextTry = CFAbsoluteTimeGetCurrent() + 600                 // not in reach, or busy: leave the radio alone for ten minutes
        }
        return .wait
    }
}
