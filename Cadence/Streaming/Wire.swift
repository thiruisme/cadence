// Wire — the line to one server: which of its addresses is used, who we are, and the bytes that come over it.

import CryptoKit
import Foundation
import os

final class Wire: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// Takes the bytes of a song as they come. All of it is called on one queue, in order.
    protocol Taker: AnyObject, Sendable {
        func answer(_ r: HTTPURLResponse) -> Bool             // false: that is not wanted
        func bytes(_ d: Data)
        func over(_ e: StreamError?)
    }
    private struct State { var base: URL, trusted: Data? = nil, takers: [Int: Taker] = [:], strange: [Int: StreamError] = [:], odd: StreamError? = nil, pages: [Int: Data] = [:], closed = false }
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
        state.withLock { $0.closed = true }
        session.getAllTasks { for t in $0 { t.cancel() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) { [session] in session?.invalidateAndCancel() }
    }
    private var closed: Bool { state.withLock { $0.closed } }

    var base: URL { get { state.withLock { $0.base } } set { state.withLock { $0.base = newValue } } }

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
        guard !closed else { throw StreamError.unreachable }
        do {
            let (d, a) = try await session.data(for: r)
            guard let a = a as? HTTPURLResponse else { throw StreamError.odd }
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

    /// Begins at once. The task is given back to be cancelled; its taker hears of that too.
    func take(_ r: URLRequest, _ taker: Taker, priority: Float = URLSessionTask.defaultPriority) -> URLSessionDataTask {
        let t = session.dataTask(with: r)
        t.priority = priority
        guard !closed else { t.cancel(); DispatchQueue.global().async { taker.over(.unreachable) }; return t }
        state.withLock { $0.takers[t.taskIdentifier] = taker }
        t.resume()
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
        let page = state.withLock { s in guard s.pages[t.taskIdentifier] != nil else { return false }; if s.pages[t.taskIdentifier]!.count < 65_536 { s.pages[t.taskIdentifier]!.append(d) }; return true }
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
        func door(_ u: URL) -> Int { u.port ?? (u.scheme == "https" ? 443 : 80) }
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
