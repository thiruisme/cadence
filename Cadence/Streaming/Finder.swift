// Finder — which server is at an address, and which ones are in the house.

import Foundation
import Network

enum Finder {
    /// What a person types: "music.example.com", "192.168.1.5", "nas:4533", "https://example.com/jellyfin". Where it says little, all that is likely is tried.
    static func places(_ typed: String) -> [URL] {
        var s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let i = s.firstIndex(of: "#") { s = String(s[..<i]) }          // copied out of a browser
        while s.hasSuffix("/") { s.removeLast() }
        if let r = s.range(of: "/web/index.html", options: .caseInsensitive) ?? s.range(of: "/web", options: [.caseInsensitive, .backwards, .anchored]) ?? s.range(of: "/app", options: [.backwards, .anchored]) { s = String(s[..<r.lowerBound]) }
        guard !s.isEmpty, !s.contains(" ") else { return [] }
        let l = s.lowercased()
        if l.hasPrefix("http://") || l.hasPrefix("https://") {
            guard let u = URL(string: s), u.host()?.isEmpty == false else { return [] }
            return u.port != nil ? [u] : [u] + ports(u)
        }
        guard !l.contains("://"), let u = URL(string: "http://" + s), let host = u.host(), !host.isEmpty else { return [] }
        let safe = URL(string: "https://" + s)!
        if u.port != nil { return [safe, u] }
        return [safe, u] + ports(u) + (host.contains(".") ? [] : ports(URL(string: "http://\(host).local\(u.path())") ?? u))
    }
    private static func ports(_ u: URL) -> [URL] {
        Services.ports.compactMap { p in var c = URLComponents(url: u, resolvingAgainstBaseURL: false); c?.port = p; return c?.url }
    }

    /// The first of the likely places where a server answers; the safer ones come first. Throws why not, as far as anyone can tell.
    static func look(_ typed: String, trusted: Data? = nil) async throws -> Found {
        let all = places(typed)
        guard !all.isEmpty else { throw StreamError.odd }
        return try await withThrowingTaskGroup(of: (Int, Result<Found, StreamError>).self) { group in
            for (i, u) in all.enumerated() { group.addTask { do { return (i, .success(try await ask(u, trusted: trusted))) } catch { return (i, .failure(error as? StreamError ?? .unreachable)) } } }
            var answers: [Int: Result<Found, StreamError>] = [:]
            for try await (i, a) in group {
                answers[i] = a
                // As soon as all before it have said no.
                for k in all.indices { guard let r = answers[k] else { break }; if case .success(let f) = r { group.cancelAll(); return f }; if case .failure(let e) = r, e.asks { group.cancelAll(); throw e } }
            }
            let faults = all.indices.compactMap { k -> StreamError? in if case .failure(let e)? = answers[k] { e } else { nil } }
            throw faults.first { $0 != .unreachable } ?? .unreachable
        }
    }

    /// Who is there. Every kind we know is asked for at once.
    /// One that the address only leads to, on another host, is not simply taken: whoever can answer in the server's place could send a password anywhere that way.
    static func ask(_ u: URL, trusted: Data? = nil, patience: Double = 7) async throws -> Found {
        let w = Wire(u, trusted: trusted, patience: patience)
        defer { w.close() }
        let said = await withTaskGroup(of: (Int, Result<Found?, StreamError>).self) { g in
            for (i, s) in Services.all.enumerated() { g.addTask { do { return (i, .success(try await s.meet(w))) } catch { return (i, .failure(error as? StreamError ?? .unreachable)) } } }
            return await g.reduce(into: [(Int, Result<Found?, StreamError>)]()) { $0.append($1) }
        }.sorted { $0.0 < $1.0 }.map(\.1)
        for case .success(let f?) in said {
            var f = f; f.trusted = trusted
            guard f.url.host()?.lowercased() == u.host()?.lowercased() else { throw StreamError.elsewhere(f) }
            return f
        }
        for case .failure(let e) in said { if case .unknown = e { throw e } }
        throw said.allSatisfy { $0 == .failure(.unreachable) } ? StreamError.unreachable : .odd
    }

    // ---------- In the house ----------

    /// Knocks at the usual doors of every device in the network this one is in. A few seconds, and only while someone looks at the page that shows it.
    static func scan() -> AsyncStream<Found> {
        AsyncStream { out in
            let t = Task.detached(priority: .userInitiated) {
                let hosts = neighbours() + ["127.0.0.1"], doors = hosts.flatMap { h in Services.ports.map { (h, $0) } }
                await withTaskGroup(of: Found?.self) { group in
                    var i = 0
                    func add() { guard i < doors.count, !Task.isCancelled else { return }; let (h, p) = doors[i]; i += 1; group.addTask { await open(h, p) ? try? await ask(URL(string: "http://\(h):\(p)")!, patience: 4) : nil } }
                    for _ in 0..<160 { add() }
                    for await f in group { if let f { out.yield(f) }; add() }
                }
                out.finish()
            }
            out.onTermination = { _ in t.cancel() }
        }
    }
    private static func open(_ host: String, _ port: Int) async -> Bool {
        let p = NWParameters.tcp; p.prohibitedInterfaceTypes = [.cellular]
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(port))!, using: p)
        return await withCheckedContinuation { done in
            let q = DispatchQueue(label: "cadence.knock"); nonisolated(unsafe) var said = false
            @Sendable func say(_ b: Bool) { if !said { said = true; c.cancel(); done.resume(returning: b) } }
            c.stateUpdateHandler = { s in switch s { case .ready: say(true); case .failed, .cancelled: say(false); default: break } }
            q.asyncAfter(deadline: .now() + 1.2) { say(false) }
            c.start(queue: q)
        }
    }
    /// The other addresses of the networks at home this device is in; never more than 254 of each.
    private static func neighbours() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?, out: [String] = []
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var i = first
        while let a = i {
            defer { i = a.pointee.ifa_next }
            let f = Int32(a.pointee.ifa_flags)
            guard f & IFF_UP != 0, f & IFF_LOOPBACK == 0, f & IFF_POINTOPOINT == 0, let s = a.pointee.ifa_addr, s.pointee.sa_family == sa_family_t(AF_INET), String(cString: a.pointee.ifa_name).hasPrefix("en") else { continue }
            let n = UInt32(bigEndian: s.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr })
            guard n >> 24 == 10 || n >> 20 == 0xac1 || n >> 16 == 0xc0a8 else { continue }          // 10…, 172.16…, 192.168…
            for k in UInt32(1)...254 where n & 0xff != k { let x = n & 0xffffff00 | k; out.append("\(x >> 24).\(x >> 16 & 255).\(x >> 8 & 255).\(k)") }
        }
        return Array(Set(out)).sorted()
    }
}
