// ListenBrainz — the account songs are reported to, and the way to talk to it.
//
// ListenBrainz (open, free, by the makers of MusicBrainz) knows its owner's programs by one token, shown on its settings page.
// It is pasted once, checked, kept in the keychain of this phone, and goes nowhere but to ListenBrainz.

import Foundation
import Observation

@MainActor @Observable
final class ListenBrainz {
    static let shared = ListenBrainz()

    struct Account: Codable, Equatable { var token: String, user: String }
    private(set) var account = Vault.read()
    private(set) var busy = false
    var trouble: String?                                    // what went wrong with signing in, in a word or two

    var isIn: Bool { account != nil }

    #if DEBUG
    private static let root = UserDefaults.standard.string(forKey: "listenbrainz") ?? "https://api.listenbrainz.org"          // or another server in its place, for testing
    #else
    private static let root = "https://api.listenbrainz.org"
    #endif
    static let settings = URL(string: "https://listenbrainz.org/settings/")!
    static let policy = URL(string: "https://metabrainz.org/privacy")!
    var profile: URL? { account?.user.addingPercentEncoding(withAllowedCharacters: .alphanumerics).flatMap { URL(string: "https://listenbrainz.org/user/\($0)/") } }

    /// It says of its tokens only that they are letters and digits; so far they have all been UUIDs.
    static func isToken(_ s: String) -> Bool { (16...128).contains(s.count) && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }
    /// The token in whatever was copied: a UUID anywhere in it, or the whole text if it could be one.
    static func token(in s: String) -> String? {
        let words = s.split { !($0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-")) }.map(String.init)
        return words.first { UUID(uuidString: $0) != nil } ?? (words.count == 1 && isToken(words[0]) ? words[0] : nil)
    }

    // ---------- In and out ----------

    func signIn(_ token: String) async {
        guard !busy else { return }
        busy = true; trouble = nil
        defer { busy = false }
        let a = await Self.call("validate-token", token)
        guard a.code == 200, let valid = a.json?["valid"] as? Bool else { trouble = a.code == 0 ? "Offline" : a.code == 401 ? "Wrong token" : "Try later"; Haptics.shared.play(.edge); return }
        guard valid, let user = a.json?["user_name"] as? String else { trouble = "Wrong token"; Haptics.shared.play(.edge); return }
        account = Account(token: token, user: user)
        Vault.write(account)
        Scrobbler.shared.isOn = true
        Haptics.shared.play(.land)
    }

    func signOut() { lost(); Scrobbler.shared.isOn = false }

    /// Before the phone has been unlocked for the first time the keychain gives nothing away.
    func wake() { if account == nil, let a = Vault.read() { account = a; Scrobbler.shared.sync() } }

    /// The token is no longer good: a new one was made on the site. What is waiting goes on waiting.
    func lost() { account = nil; Vault.write(nil) }

    // ---------- Talking to it ----------

    /// Code 0: no answer at all. No json: the answer was not from ListenBrainz (a hotel's sign-in page, say).
    struct Answer: @unchecked Sendable { let code: Int, json: [String: Any]?, wait: Double? }

    static func call(_ what: String, _ token: String, body: Data? = nil) async -> Answer {
        guard let url = URL(string: root + "/1/" + what) else { return Answer(code: 0, json: nil, wait: nil) }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        req.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("Cadence/\(version)", forHTTPHeaderField: "User-Agent")
        if let body { req.httpMethod = "POST"; req.httpBody = body; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        guard let (data, r) = try? await line.data(for: req), let r = r as? HTTPURLResponse else { return Answer(code: 0, json: nil, wait: nil) }
        return Answer(code: r.statusCode, json: (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], wait: r.value(forHTTPHeaderField: "X-RateLimit-Reset-In").flatMap(Double.init))
    }
    nonisolated static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    nonisolated private static let line: URLSession = { let c = URLSessionConfiguration.ephemeral; c.httpShouldSetCookies = false; return URLSession(configuration: c) }()
}

/// One entry in the keychain, for this phone only; readable while the phone is locked, for songs end then too.
private enum Vault {
    private static var entry: [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.pocket.cadence.phone.listenbrainz", kSecAttrAccount: "account"] }
    static func read() -> ListenBrainz.Account? {
        var q = entry; q[kSecReturnData] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? JSONDecoder().decode(ListenBrainz.Account.self, from: d)
    }
    static func write(_ a: ListenBrainz.Account?) {
        guard let a, let d = try? JSONEncoder().encode(a) else { SecItemDelete(entry as CFDictionary); return }
        let new: [CFString: Any] = [kSecValueData: d, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var e = SecItemUpdate(entry as CFDictionary, new as CFDictionary)
        if e == errSecItemNotFound { e = SecItemAdd(entry.merging(new) { $1 } as CFDictionary, nil) }
        if e != errSecSuccess { log.error("listenbrainz: the keychain said \(e)") }
    }
}
