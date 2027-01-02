// Keeper — fetches the songs that are to stay on this device. On the phone the system does it, also while the app is closed.

import Foundation
import os

final class Keeper: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = Keeper()
    struct Job: Hashable, Sendable { var account: String, song: String }
    private struct State { var part: [Job: Double] = [:], waiting: [Job] = [], easy: Set<Job> = [], going: Set<Job> = [], tries: [Job: Int] = [:], keyed: Set<String> = [], lost: [Job: ContinuousClock.Instant] = [:], called: Set<Int> = [], mobile = false, asleep = false, quality = Quality.original, known = false, onEnd: (@Sendable () -> Void)?, ended: ContinuousClock.Instant?, news: (@Sendable (Job, Bool) -> Void)? }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private static let most = 12
    private var session: URLSession!

    private override init() {
        super.init()
        #if os(iOS)
        let c = URLSessionConfiguration.background(withIdentifier: "\(Bundle.main.bundleIdentifier ?? "cadence").songs")
        c.sessionSendsLaunchEvents = true; c.isDiscretionary = false
        #else
        let c = URLSessionConfiguration.default
        #endif
        c.httpMaximumConnectionsPerHost = 3; c.urlCache = nil; c.httpCookieStorage = nil; c.timeoutIntervalForRequest = 60
        c.waitsForConnectivity = true
        session = URLSession(configuration: c, delegate: self, delegateQueue: nil)
        // What was under way when the app was closed goes on by itself.
        session.getAllTasks { all in
            let jobs = all.compactMap { $0.taskDescription.flatMap(Self.job)?.0 }
            self.state.withLock { $0.going.formUnion(jobs); $0.known = true }
            self.feed()
        }
    }
    private static func job(_ s: String) -> (Job, Quality)? {
        let p = s.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
        return p.count == 3 ? (Job(account: p[0], song: p[1]), Int(p[2]).flatMap(Quality.init) ?? .original) : nil
    }

    /// One that is that small already is taken as it is, and one no player here knows never is.
    static func quality(_ s: RemoteSong, _ want: Quality, odd: Bool = false) -> Quality {
        if odd || !Kinds.played(s.kind) && !s.kind.isEmpty { return want == .original ? .high : want }
        return want != .original && s.bitRate > 0 && s.bitRate <= want.rawValue * 11 / 10 ? .original : want
    }
    /// About how large it will be.
    static func size(_ s: RemoteSong, _ want: Quality) -> Int64 {
        let q = quality(s, want)
        if q == .original, s.size > 0 { return s.size }
        return Int64(max(s.duration, 1) * Double(q != .original ? q.rawValue : s.bitRate > 0 ? s.bitRate : Kinds.lossless(s.kind) ? 950 : 260) * 125)
    }

    /// `news`: a song has come (true) or cannot be had.
    func set(quality q: Quality, mobile m: Bool, news: (@Sendable (Job, Bool) -> Void)? = nil) { state.withLock { if $0.quality != q { $0.lost = [:] }; $0.quality = q; $0.mobile = m; if let news { $0.news = news } } }
    /// These are wanted, in this order, and nothing else. `easy`: nobody waits for these, so they never come over a phone network.
    func want(_ jobs: [Job], easy: Set<Job> = []) {
        let set = Set(jobs)
        let drop = state.withLock { s in s.easy = easy; s.waiting = jobs.filter { !s.going.contains($0) }; return s.going.subtracting(set) }
        if !drop.isEmpty { session.getAllTasks { for t in $0 { if let j = t.taskDescription.flatMap(Self.job)?.0, drop.contains(j) { t.cancel() } } } }
        feed()
    }
    /// The song that plays has come, or is another one now: one that waited for that may go on.
    func look() { if state.withLock({ !$0.waiting.isEmpty }) { feed() } }
    /// The app is about to stand still: what was to come by being played comes by itself now.
    func sleeps(_ on: Bool) { if state.withLock({ s in defer { s.asleep = on }; return on && !s.asleep }) { look() } }
    /// The server has answered three times, and no song came of it: it is not asked for that one again for a while.
    func isLost(_ j: Job) -> Bool { state.withLock { $0.lost[j].map { $0.duration(to: .now) < .seconds(6 * 3600) } == true } }
    /// Someone wants these after all.
    func find(_ j: [Job]) { state.withLock { s in for x in j { s.lost[x] = nil } } }
    /// The server is at another address now: what is on its way from the old one would wait there for good.
    func moved(_ account: String, to u: URL) {
        session.getAllTasks { all in
            for t in all where t.state == .running || t.state == .suspended {
                guard let (j, _) = t.taskDescription.flatMap(Self.job), j.account == account, t.originalRequest?.url.map({ Wire.same($0, u) }) != true else { continue }
                self.back(t, j)
            }
            self.feed()
        }
    }
    private func back(_ t: URLSessionTask, _ j: Job) {
        state.withLock { s in s.called.insert(t.taskIdentifier); if s.going.remove(j) != nil { s.waiting.insert(j, at: 0) } }
        t.cancel()
    }
    /// The network is another one. What is under way with a key in it, over an open line, is called back until it is known who answers there.
    func callBack() {
        state.withLock { $0.lost = [:] }
        session.getAllTasks { all in
            for t in all where t.state == .running || t.state == .suspended {
                guard let (j, q) = t.taskDescription.flatMap(Self.job), let r = t.originalRequest, r.url?.scheme != "https" else { continue }
                let desk = StreamDesk.shared
                if r.value(forHTTPHeaderField: "Authorization") == nil, let s = desk.service(j.account), let song = desk.song(j.account, j.song), s.sound(song, q).free { continue }
                self.back(t, j)
            }
            self.feed()
        }
    }
    var left: Int { state.withLock { $0.waiting.count + $0.going.count } }
    /// The system has woken the app because of these; it is told when all is put away.
    /// It can have been told already: whoever starts first, the session or the app, is not settled.
    func onEnd(_ f: @escaping @Sendable () -> Void) {
        let now = state.withLock { s in defer { s.ended = nil }; if let e = s.ended, e.duration(to: .now) < .seconds(20) { return true }; s.onEnd = f; return false }
        if now { DispatchQueue.main.async { f() } }
    }

    private func feed() {
        // Only from servers that are known to be ours at this moment; the others are looked at, and then this is called again.
        var clear: [String: Bool] = [:]
        for a in state.withLock({ s in Set(s.waiting.map(\.account)) }) { clear[a] = StreamDesk.shared.service(a)?.wire.isClear ?? true }
        let doubtful = clear.filter { !$0.value }.keys
        // The one that is being listened to comes here anyway, and is kept then.
        let (waiting, asleep, best) = state.withLock { ($0.waiting, $0.asleep, $0.quality) }
        let coming = asleep ? [] : Set(waiting.filter { self.arriving($0, best) != nil })
        while true {
            let next = state.withLock { [clear] s -> (Job, Quality, Bool)? in
                guard s.known, s.going.count < Self.most, let i = s.waiting.firstIndex(where: { clear[$0.account] == true && !coming.contains($0) }) else { return nil }
                let j = s.waiting.remove(at: i); s.going.insert(j)
                return (j, s.quality, s.mobile && !s.easy.contains(j))
            }
            guard let (j, want, mobile) = next else { break }
            let desk = StreamDesk.shared
            if let w = desk.store.whole(j.account, j.song), w.quality == .original || w.quality.rawValue >= want.rawValue && want != .original {          // it was heard lately and is here
                desk.store.keep(j.account, j.song, true); end(j, true); continue
            }
            guard let s = desk.service(j.account), let song = desk.song(j.account, j.song) else { end(j, false); continue }
            let q = Self.quality(song, want, odd: desk.isOdd(j.account, j.song))
            // The system follows a server that sends us elsewhere without asking us, and our key would go along. So it stays here, where the song comes without it.
            let sound = s.sound(song, q); var r = sound.request
            if sound.free, !state.withLock({ $0.keyed.contains(j.account) }) { r.setValue(nil, forHTTPHeaderField: "Authorization") }
            r.allowsCellularAccess = mobile; r.allowsExpensiveNetworkAccess = mobile; r.allowsConstrainedNetworkAccess = mobile
            let t = session.downloadTask(with: r)
            t.taskDescription = [j.account, j.song, "\(q.rawValue)"].joined(separator: "\u{1f}")
            t.priority = 0.2                                                // what is being listened to comes first
            t.resume()
        }
        for a in doubtful { StreamDesk.shared.service(a)?.wire.ask() }
    }
    func urlSession(_ s: URLSession, task t: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest n: URLRequest, completionHandler done: @escaping (URLRequest?) -> Void) {
        done(Wire.onward(t.originalRequest, n, (t.originalRequest?.allHTTPHeaderFields ?? [:]).filter { $0.key.lowercased() == "authorization" }))
    }
    /// How much of a song that is being fetched has come, from 0 to 1.
    func part(_ j: Job) -> Double { let (p, q) = state.withLock { ($0.part[j], $0.quality) }; return p ?? arriving(j, q) ?? 0 }
    private func arriving(_ j: Job, _ want: Quality) -> Double? {
        guard let s = StreamDesk.shared.song(j.account, j.song) else { return nil }
        return StreamDesk.shared.arriving(j.account, j.song, for: Self.quality(s, want, odd: StreamDesk.shared.isOdd(j.account, j.song)))
    }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData n: Int64, totalBytesWritten all: Int64, totalBytesExpectedToWrite most: Int64) {
        guard let (j, q) = t.taskDescription.flatMap(Self.job) else { return }
        // A song that the server makes smaller comes without its size: then it is reckoned.
        let size = most > 0 ? most : StreamDesk.shared.song(j.account, j.song).map { Self.size($0, q) } ?? 0
        if size > 0 { state.withLock { $0.part[j] = min(most > 0 ? 1 : 0.95, Double(all) / Double(size)) } }
    }
    private func end(_ j: Job, _ ok: Bool) { let n = state.withLock { s in s.going.remove(j); s.part[j] = nil; if ok { s.tries[j] = nil }; return s.news }; n?(j, ok) }

    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo f: URL) {
        guard let (j, q) = t.taskDescription.flatMap(Self.job), let r = t.response as? HTTPURLResponse else { return }
        // This one wants the key for its songs as well. Not if it was somebody it had sent us on to.
        if r.statusCode == 401, let to = r.url, let from = t.originalRequest?.url, Wire.same(to, from) { state.withLock { _ = $0.keyed.insert(j.account) } }
        guard r.statusCode == 200 else { return }
        let size = (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0, r.expectedContentLength <= 0 || Int64(size) >= r.expectedContentLength, let h = try? FileHandle(forReadingFrom: f) else { return }
        let kind = Kinds.of([UInt8]((try? h.read(upToCount: 64)) ?? Data()), q == .original ? StreamDesk.shared.song(j.account, j.song)?.kind ?? "" : ""); try? h.close()
        // A page that says no, for one, is no song. Anything else may be one that begins oddly: it is tried when it is played.
        let said = r.mimeType?.lowercased() ?? ""
        guard let kind = kind ?? (said.hasPrefix("text/") || said.contains("json") || said.contains("xml") ? nil : "bin") else { return }
        StreamDesk.shared.store.landed(.init(account: j.account, song: j.song, quality: q), from: f, kind: kind, kept: true)
    }
    func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError e: Error?) {
        guard let (j, _) = t.taskDescription.flatMap(Self.job) else { return }
        if state.withLock({ $0.called.remove(t.taskIdentifier) }) != nil { return feed() }          // it waits again
        let ok = StreamDesk.shared.store.isKept(j.account, j.song)
        if !ok, (e as NSError?)?.code != NSURLErrorCancelled {
            // Three times, and then not before it is asked for again.
            let more = state.withLock { s in s.tries[j, default: 0] += 1; let n = s.tries[j]!; if n < 3 { s.going.remove(j); s.waiting.append(j); return true }; s.tries[j] = nil; if e == nil { s.lost[j] = .now }; return false }
            if more { DispatchQueue.global().asyncAfter(deadline: .now() + 3) { self.feed() }; return }
        }
        end(j, ok)
        feed()
    }
    #if os(iOS)
    func urlSessionDidFinishEvents(forBackgroundURLSession s: URLSession) { let f = state.withLock { s in defer { s.onEnd = nil }; if s.onEnd == nil { s.ended = .now }; return s.onEnd }; if let f { DispatchQueue.main.async { f() } } }
    #endif
    func urlSession(_ s: URLSession, didReceive c: URLAuthenticationChallenge, completionHandler done: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let host = c.protectionSpace.host
        Wire.vouch(c, trusted: Accounts.read()?.first { $0.addresses.contains { $0.host() == host } }?.trusted, odd: { _ in }, done)
    }
}
