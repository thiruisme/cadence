// Accounts — the servers someone has signed in to, and what opens them.

import Foundation
import Security

enum Accounts {
    static var file: URL { StreamPlaces.data.appending(path: "servers.json") }

    /// Nil: there are some, and they cannot be read now (before the first unlock after a restart).
    static func read() -> [Account]? {
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return [] }
        guard let d = try? Data(contentsOf: file) else { return nil }
        return (try? JSONDecoder().decode(Lenient<Account>.self, from: d).all) ?? []
    }
    /// Whose songs may be on the disk. Nil: the list is there, and not all of it could be read or understood. Then nothing may be taken for left over.
    static func sure() -> Set<String>? {
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return [] }
        guard let d = try? Data(contentsOf: file), let all = try? JSONDecoder().decode([Account].self, from: d) else { return nil }
        return Set(all.map(\.id))
    }
    static func write(_ all: [Account]) {
        let e = JSONEncoder(); e.outputFormatting = [.withoutEscapingSlashes, .prettyPrinted]
        do { try e.encode(all).write(to: file, options: .atomic) } catch { log.error("servers: \(error.localizedDescription)") }
    }

    /// By this a server knows this device again. Made up once; it says nothing about the device.
    static let device: String = {
        if let d = UserDefaults.standard.string(forKey: "streamDevice") { return d }
        let d = UUID().uuidString.lowercased().replacing("-", with: "")
        UserDefaults.standard.set(d, forKey: "streamDevice")
        return d
    }()

    // ---------- The Keychain ----------

    private static func item(_ id: String) -> [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: StreamPlaces.secrets, kSecAttrAccount: id] }

    /// Nil: there is none, or it cannot be read now (before the first unlock after a restart).
    static func secret(_ id: String) -> Secret? {
        var q = item(id), out: CFTypeRef?
        q[kSecReturnData] = true; q[kSecMatchLimit] = kSecMatchLimitOne
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? JSONDecoder().decode(Secret.self, from: d)
    }
    @discardableResult static func keep(_ s: Secret, _ id: String) -> Bool {
        guard let d = try? JSONEncoder().encode(s) else { return false }
        SecItemDelete(item(id) as CFDictionary)
        var q = item(id)
        q[kSecValueData] = d; q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly          // music goes on with the phone locked
        let e = SecItemAdd(q as CFDictionary, nil)
        if e != errSecSuccess { log.error("keychain: \(e)") }
        return e == errSecSuccess
    }
    static func drop(_ id: String) { SecItemDelete(item(id) as CFDictionary) }
}
