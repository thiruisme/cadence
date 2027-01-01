// Wire — the line to one server: which of its addresses is used, who we are, and the bytes that come over it.

import CryptoKit
import Foundation
import Network
import os

final class Wire: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// Takes the bytes of a song as they come. All of it is called on one queue, in order.
    protocol Taker: AnyObject, Sendable {
        func answer(_ r: HTTPURLResponse) -> Bool             // false: that is not wanted
        func bytes(_ d: Data)
        func over(_ e: StreamError?)
    }
    private struct State { var base: URL, trusted: Data? = nil, takers: [Int: Taker] = [:], strange: [Int: StreamError] = [:], odd: StreamError? = nil, pages: [Int: Data] = [:], closed = false, far = true
        var door = Door.open, heard: ContinuousClock.Instant?, shut = ContinuousClock.now, held: [@Sendable (Bool) -> Void] = [], knock: (@Sendable () -> Void)? }
    private let state: OSAllocatedUnfairLock<State>
    private let header: [String: String]
    private var session: URLSession!

    init(_ base: URL, header: [String: String] = [:], trusted: Data? = nil, patience: Double = 20) {
        state = .init(initialState: State(base: base, trusted: trusted))
        self.header = header
        super.init()
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = patience; c.waitsForConnectivity = false
        c.httpMaximumConnectionsPerHost = 6
        c.urlCache = nil; c.httpCookieStorage = nil; c.requestCachePolicy = .reloadIgnoringLocalCacheData; c.urlCredentialStorage = nil
        let q = OperationQueue(); q.maxConcurrentOperationCount = 1; q.qualityOfService = .userInitiated
        session = URLSession(configuration: c, delegate: self, delegateQueue: q)
    }
    /// No more of it. The session holds on to its delegate until it is told this.
    /// Whoever is just about to ask still finds a session: to make a task in one that is gone ends the app.
    func close() {
        let held = state.withLock { s in s.closed = true; defer { s.held = [] }; return s.held }
        for h in held { h(false) }
        session.getAllTasks { for t in $0 { t.cancel() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) { [session] in session?.invalidateAndCancel() }
    }
    private var closed: Bool { state.withLock { $0.closed } }

    var base: URL { get { state.withLock { $0.base } } set { state.withLock { $0.base = newValue } } }

    // ---------- Whether anything may go out ----------

    /// Over a line that is not encrypted the same numbers belong to somebody else in another network, and what opens the server would go to them.
    /// So nothing goes out there before the server has shown that it is ours (`Streams.choose`): what is asked meanwhile waits, and goes out or never does.
    enum Door: Sendable { case open, checking, shut }
    /// How long a server that says nothing counts as the same one. A device that slept may have woken up somewhere else.
    private static let trust = Duration.seconds(60)
    /// Whoever can find out is asked through this. Without it, as where one is just signing in, there is nothing to wait for.
    func guarded(_ f: @escaping @Sendable () -> Void) { state.withLock { $0.knock = f; $0.heard = nil } }
    var isShut: Bool { state.withLock { $0.door == .shut && $0.base.scheme != "https" } }
    /// It is known to be ours at this moment.
    var isClear: Bool { state.withLock { Self.clear($0) } }
    private static func clear(_ s: State) -> Bool { s.base.scheme == "https" || s.knock == nil || s.door == .open && s.heard.map { ContinuousClock.now - $0 < trust } == true }
    /// It is no longer certain: the next thing that is asked waits until it is.
    func doubt() { state.withLock { $0.heard = nil } }
    /// Have it looked at whether it is ours, without anything to ask it yet.
    func ask() {
        let knock = state.withLock { s -> (@Sendable () -> Void)? in guard !s.closed, !Self.clear(s), s.door == .open else { return nil }; s.door = .checking; return s.knock }
        knock?()
    }
    /// Nothing more goes out until `settle`, and what was under way is called back.
    func hold() async {
        guard state.withLock({ s in guard s.base.scheme != "https", s.knock != nil else { return false }; s.door = .checking; return true }) else { return }
        for t in await session.allTasks where t.state == .running { t.cancel() }
    }
    func settle(_ ours: Bool, at u: URL? = nil) {
        let held = state.withLock { s in if let u { s.base = u }; s.door = ours ? .open : .shut; s.heard = ours ? .now : nil; s.shut = .now; defer { s.held = [] }; return s.held }
        for h in held { h(ours) }
    }
    /// `go`: with true at once or after a while, if this may go out. One that was meant for another address than the one we have now may not.
    private func pass(_ r: URLRequest, _ go: @escaping @Sendable (Bool) -> Void) {
        let (now, knock) = state.withLock { s -> (Bool?, (@Sendable () -> Void)?) in
            if s.closed { return (false, nil) }
            if Self.clear(s) { return (s.knock == nil || r.url.map { Self.same($0, s.base) } == true, nil) }
            if s.door == .shut, ContinuousClock.now - s.shut < .seconds(1) { return (false, nil) }          // after that it may be back: somebody wants something, so it is looked for
            s.held.append { [weak self] ok in go(ok && self.map { w in r.url.map { Self.same($0, w.base) } == true } == true) }
            guard s.door != .checking else { return (nil, nil) }
            s.door = .checking; return (nil, s.knock)
        }
        if let now { go(now) }
        knock?()
    }
    /// The same door of the same house.
    static func same(_ a: URL, _ b: URL) -> Bool { a.scheme == b.scheme && a.host()?.lowercased() == b.host()?.lowercased() && door(a) == door(b) }
    private static func door(_ u: URL) -> Int { u.port ?? (u.scheme == "https" ? 443 : 80) }
    /// Whether what was asked last went over the internet, and not only through this house. A name does not say that, the address it led to does.
    var far: Bool {
        #if CHECKS || TRIALS
        if let p = base.port, Self.pretend.withLock({ $0.contains(p) }) { return true }
        #endif
        return state.withLock { $0.far }
    }
    #if CHECKS || TRIALS
    static let pretend = OSAllocatedUnfairLock(initialState: Set<Int>())
    #endif
    func urlSession(_ s: URLSession, task t: URLSessionTask, didFinishCollecting m: URLSessionTaskMetrics) {
        guard let x = m.transactionMetrics.last(where: { $0.remoteAddress != nil }), let to = x.remoteAddress else { return }
        // A public name that leads into the house says nothing: in another network anybody can have it lead there.
        let name = x.request.url?.host() ?? "", mine = Self.near(to, x.localAddress) && (!Self.isPublic(name) || ["127.0.0.1", "::1"].contains(to))
        state.withLock { [far = x.isProxyConnection || !mine] in $0.far = far }
    }
    /// An address of this device, of the house, or of a private network such as Tailscale's.
    static func near(_ to: String, _ from: String? = nil) -> Bool {
        func bare(_ s: String) -> String { String(s.prefix { $0 != "%" }) }
        let own = from.flatMap { IPv4Address(bare($0)) }.map { [UInt8]($0.rawValue) }
        if let a = IPv4Address(bare(to)) { return near4([UInt8](a.rawValue), own) }
        guard let a = IPv6Address(bare(to)) else { return false }
        let b = [UInt8](a.rawValue)
        if let v4 = a.asIPv4 { return near4([UInt8](v4.rawValue), own) }
        if a.isLoopback || a.isLinkLocal || b[0] & 0xfe == 0xfc { return true }
        return from.flatMap { IPv6Address(bare($0)) }.map { [UInt8]($0.rawValue).prefix(8) == b.prefix(8) } == true          // next to us in the same network
    }
    /// A name the whole internet knows, and none that only a house gives.
    static func isPublic(_ host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        guard h.contains("."), IPv4Address(h) == nil, IPv6Address(h) == nil else { return false }
        return !["local", "lan", "home", "internal", "localdomain", "localhost", "test", "home.arpa", "fritz.box", "ts.net"].contains { h == $0 || h.hasSuffix("." + $0) }
    }
    /// Tailscale's numbers are those some providers give to half a town: they only count between two that both have one.
    private static func near4(_ b: [UInt8], _ own: [UInt8]?) -> Bool { b[0] == 10 || b[0] == 127 || b[0] == 192 && b[1] == 168 || b[0] == 172 && (16...31).contains(b[1]) || b[0] == 169 && b[1] == 254 || shared(b) && own.map(shared) == true }
    private static func shared(_ b: [UInt8]) -> Bool { b[0] == 100 && (64...127).contains(b[1]) }
    private func spoke() { state.withLock { if $0.heard != nil { $0.heard = .now } } }

    // ---------- Asking ----------

    func request(_ path: String, _ query: [(String, String)] = [], method: String = "GET") -> URLRequest {
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        c.percentEncodedPath = (c.percentEncodedPath.hasSuffix("/") ? String(c.percentEncodedPath.dropLast()) : c.percentEncodedPath) + path
        if !query.isEmpty { c.percentEncodedQuery = Self.form(query) }
        var r = URLRequest(url: c.url!)
        r.httpMethod = method
        for (k, v) in header { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }
    private static let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    static func form(_ q: [(String, String)]) -> String {
        q.map { "\($0.addingPercentEncoding(withAllowedCharacters: plain) ?? "")=\($1.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }.joined(separator: "&")
    }

    @discardableResult func data(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard await withCheckedContinuation({ c in pass(r) { c.resume(returning: $0) } }) else { throw StreamError.unreachable }
        do {
            let (d, a) = try await session.data(for: r)
            guard let a = a as? HTTPURLResponse else { throw StreamError.odd }
            spoke()
            if let e = Self.wrong(a.statusCode) { throw e }
            return (d, a)
        } catch let e as StreamError { throw e } catch {
            if Task.isCancelled { throw CancellationError() }
            throw fault(error)
        }
    }
    static func wrong(_ code: Int) -> StreamError? {
        switch code { case 200..<300: nil; case 401: .refused; case 404, 410: .gone; default: .answer(code) }
    }
    private func fault(_ e: Error) -> StreamError {
        let e = e as NSError
        if e.domain == NSURLErrorDomain, [NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateNotYetValid, NSURLErrorSecureConnectionFailed, NSURLErrorCancelled].contains(e.code),
           let odd = state.withLock({ $0.odd }) { return odd }
        return .unreachable
    }

    /// The server may have sent us elsewhere, from http to https for one: that is its address then.
    func place(_ a: HTTPURLResponse, _ path: String) -> URL {
        guard let u = a.url, var c = URLComponents(url: u, resolvingAgainstBaseURL: false), c.path.hasSuffix(path) else { return base }
        c.query = nil; c.path = String(c.path.dropLast(path.count))
        return c.url ?? base
    }

    // ---------- Bytes ----------

    /// Begins at once. The task is given back to be cancelled; its taker hears of that too. Nil: this line is closed for good.
    func take(_ r: URLRequest, _ taker: Taker, priority: Float = URLSessionTask.defaultPriority) -> URLSessionDataTask? {
        guard !closed else { DispatchQueue.global().async { taker.over(.gone) }; return nil }
        let t = session.dataTask(with: r)
        t.priority = priority
        state.withLock { $0.takers[t.taskIdentifier] = taker }
        pass(r) { [weak self] ok in
            if ok { t.resume(); return }
            let k = self?.state.withLock { $0.takers.removeValue(forKey: t.taskIdentifier) }
            t.cancel()
            if let k { DispatchQueue.global().async { k.over(.unreachable) } }          // never at once: whoever asks holds on to things until this returns
        }
        return t
    }
    private func taker(_ t: URLSessionTask) -> Taker? { state.withLock { $0.takers[t.taskIdentifier] } }

    func urlSession(_ s: URLSession, dataTask t: URLSessionDataTask, didReceive r: URLResponse, completionHandler done: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let k = taker(t) else { done(.allow); return }
        guard let a = r as? HTTPURLResponse else { state.withLock { $0.strange[t.taskIdentifier] = .odd }; done(.cancel); return }
        if a.statusCode != 416, let e = Self.wrong(a.statusCode) { state.withLock { $0.strange[t.taskIdentifier] = e }; done(.cancel); return }
        // Some say "all is well" and send a page that says what is not.
        if a.statusCode != 416, let m = a.mimeType?.lowercased(), m.hasPrefix("text/") || m.contains("json") || m.contains("xml") { state.withLock { $0.pages[t.taskIdentifier] = Data() }; done(.allow); return }
        done(k.answer(a) ? .allow : .cancel)
    }
    func urlSession(_ s: URLSession, dataTask t: URLSessionDataTask, didReceive d: Data) {
        let page = state.withLock { s in if s.heard != nil { s.heard = .now }; guard s.pages[t.taskIdentifier] != nil else { return false }; if s.pages[t.taskIdentifier]!.count < 65_536 { s.pages[t.taskIdentifier]!.append(d) }; return true }
        if !page { taker(t)?.bytes(d) }
    }
    /// What such a page means. One that is none of the server's own comes from something in between, a hotel's sign-in for one: then there is no way to it now.
    private static func meaning(_ page: Data) -> StreamError {
        guard let m = String(decoding: page, as: UTF8.self).firstMatch(of: /"?code"?\s*[:=]\s*"?(\d+)/), let c = Int(m.1) else { return .unreachable }
        return switch c { case 40...44: .refused; case 70: .gone; case 50: .answer(403); default: .answer(400 + c) }
    }
    func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError e: Error?) {
        let (k, strange) = state.withLock { ($0.takers.removeValue(forKey: t.taskIdentifier), $0.strange.removeValue(forKey: t.taskIdentifier)) }
        let page = state.withLock { $0.pages.removeValue(forKey: t.taskIdentifier) }
        k?.over(strange ?? e.map(fault) ?? page.map(Self.meaning))
    }

    // ---------- Who it is ----------

    /// A certificate nobody vouches for is taken only if the listener has said yes to this very one.
    func urlSession(_ s: URLSession, didReceive c: URLAuthenticationChallenge, completionHandler done: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        Self.vouch(c, trusted: state.withLock { $0.trusted }, odd: { e in self.state.withLock { $0.odd = e } }, done)
    }
    static func vouch(_ c: URLAuthenticationChallenge, trusted: Data?, odd: (StreamError?) -> Void, _ done: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard c.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = c.protectionSpace.serverTrust else { done(.performDefaultHandling, nil); return }
        if SecTrustEvaluateWithError(trust, nil) { odd(nil); done(.performDefaultHandling, nil); return }
        guard let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else { done(.cancelAuthenticationChallenge, nil); return }
        let print = Data(SHA256.hash(data: SecCertificateCopyData(leaf) as Data))
        if print == trusted { odd(nil); done(.useCredential, URLCredential(trust: trust)) }
        else { odd(.unknown(certificate: print, host: c.protectionSpace.host)); done(.cancelAuthenticationChallenge, nil) }
    }
    /// A server that sends us elsewhere: not from a locked line to an open one, and what opens the server goes to nobody else.
    func urlSession(_ s: URLSession, task t: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest n: URLRequest, completionHandler done: @escaping (URLRequest?) -> Void) {
        done(Self.onward(t.originalRequest, n, header))
    }
    /// Nil: it is not followed. What opens the server, and what is in the body, goes to the same door only, or to the locked one of the same host.
    static func onward(_ was: URLRequest?, _ n: URLRequest, _ header: [String: String]) -> URLRequest? {
        guard let from = was?.url, let to = n.url, !(from.scheme == "https" && to.scheme != "https") else { return nil }
        let same = from.host()?.lowercased() == to.host()?.lowercased() && (from.scheme == to.scheme ? door(from) == door(to) : to.scheme == "https")
        guard same || n.httpBody == nil && n.httpBodyStream == nil else { return nil }
        var n = n
        for (k, v) in header { n.setValue(same ? v : nil, forHTTPHeaderField: k) }
        if !same { n.setValue(nil, forHTTPHeaderField: "Authorization") }
        return n
    }
    /// An id as one part of an address, whatever is in it.
    static func part(_ id: String) -> String { let p = id.addingPercentEncoding(withAllowedCharacters: plain) ?? ""; return p.allSatisfy { $0 == "." } ? "_" : p }
}
