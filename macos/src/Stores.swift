import Foundation
import Security

/// App 私有目录：~/Library/Application Support/FingoLAN
enum Paths {
    static let supportDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("FingoLAN", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static var secretFile: URL { supportDir.appendingPathComponent("secret.bin") }
    static var macIdFile: URL { supportDir.appendingPathComponent("mac-id.txt") }
}

/// 配对码：10 字节随机密钥，用 Crockford Base32 编成 16 个字符（80 位）。
/// 只显示给用户抄到手机上一次，之后两边都用原始字节做 HMAC 密钥。
enum PairCode {
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func generateSecret() -> Data {
        var bytes = [UInt8](repeating: 0, count: 10)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return Data(bytes)
    }

    static func encode(_ secret: Data) -> String {
        var bits = 0
        var value = 0
        var out = ""
        for byte in secret {
            value = (value << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                out.append(alphabet[(value >> (bits - 5)) & 0x1F])
                bits -= 5
            }
        }
        if bits > 0 {
            out.append(alphabet[(value << (5 - bits)) & 0x1F])
        }
        // 每 4 位加一个横杠，方便手抄：ABCD-EFGH-JKMN-PQRS
        var grouped: [String] = []
        var index = out.startIndex
        while index < out.endIndex {
            let end = out.index(index, offsetBy: 4, limitedBy: out.endIndex) ?? out.endIndex
            grouped.append(String(out[index..<end]))
            index = end
        }
        return grouped.joined(separator: "-")
    }

    static func decode(_ text: String) -> Data? {
        var value = 0
        var bits = 0
        var bytes: [UInt8] = []
        for raw in text.uppercased() {
            var ch = raw
            if ch == "I" || ch == "L" { ch = "1" }
            if ch == "O" { ch = "0" }
            if ch == "U" { ch = "V" }
            guard let idx = alphabet.firstIndex(of: ch) else {
                if ch == "-" || ch == " " { continue }
                return nil
            }
            value = (value << 5) | idx
            bits += 5
            if bits >= 8 {
                bytes.append(UInt8((value >> (bits - 8)) & 0xFF))
                bits -= 8
            }
        }
        return bytes.isEmpty ? nil : Data(bytes)
    }

    /// 宽松比较：忽略大小写、横杠、空格。
    static func matches(_ typed: String, secret: Data) -> Bool {
        guard let decoded = decode(typed) else { return false }
        return constantTimeEquals(decoded, secret)
    }
}

func constantTimeEquals(_ a: Data, _ b: Data) -> Bool {
    guard a.count == b.count else { return false }
    var diff: UInt8 = 0
    for i in 0..<a.count { diff |= a[i] ^ b[i] }
    return diff == 0
}

/// 共享密钥与 Mac 身份标识的落盘存储（仅本机，权限 600）。
enum LocalStore {
    static func loadSecret() -> Data? {
        guard let data = try? Data(contentsOf: Paths.secretFile), data.count == 10 else { return nil }
        return data
    }

    static func loadOrCreateSecret() -> Data {
        if let existing = loadSecret() { return existing }
        let secret = PairCode.generateSecret()
        try? secret.write(to: Paths.secretFile, options: [.atomic])
        chmod(Paths.secretFile.path, 0o600)
        return secret
    }

    static func rotateSecret() -> Data {
        let secret = PairCode.generateSecret()
        try? secret.write(to: Paths.secretFile, options: [.atomic])
        chmod(Paths.secretFile.path, 0o600)
        return secret
    }

    static func macId() -> String {
        if let existing = try? String(contentsOf: Paths.macIdFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !existing.isEmpty {
            return existing
        }
        let id = UUID().uuidString
        try? id.write(to: Paths.macIdFile, atomically: true, encoding: .utf8)
        chmod(Paths.macIdFile.path, 0o600)
        return id
    }
}

/// 登录密码只存 Keychain；必须 AfterFirstUnlock，否则锁屏时读不出来。
enum PasswordStore {
    private static let service = "com.fingolan.agent"
    private static let account = "login-password"

    static func save(_ password: String) throws {
        let data = Data(password.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var add = query
            add.merge(attrs) { _, new in new }
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw NSError(domain: "FingoLAN", code: Int(addStatus),
                              userInfo: [NSLocalizedDescriptionKey: "Keychain add failed (\(addStatus))"])
            }
        } else if updateStatus != errSecSuccess {
            throw NSError(domain: "FingoLAN", code: Int(updateStatus),
                          userInfo: [NSLocalizedDescriptionKey: "Keychain update failed (\(updateStatus))"])
        }
    }

    static func load() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        return text
    }

    static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
