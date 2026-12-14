import Foundation
import Security

/// App 私有目录：~/Library/Application Support/UnLan
enum Paths {
    static let supportDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("UnLan", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static var secretFile: URL { supportDir.appendingPathComponent("secret.bin") }
    static var macIdFile: URL { supportDir.appendingPathComponent("mac-id.txt") }
}

/// 配对码：两位数字（00–99）。两位数字的 ASCII 字节直接当 HMAC 密钥。
/// 只抄一次到手机上，之后两边都用这两个字节。
enum PairCode {
    static let length = 2

    static func generateSecret() -> Data {
        var bytes = [UInt8](repeating: 0, count: 2)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        let value = (Int(bytes[0]) << 8 | Int(bytes[1])) % 100
        return Data(String(format: "%02d", value).utf8)
    }

    static func encode(_ secret: Data) -> String {
        String(decoding: secret, as: UTF8.self)
    }

    /// 只认数字；顺手把全角数字（４２）也归一成半角。
    static func decode(_ text: String) -> Data? {
        var digits = ""
        for ch in text {
            guard let value = ch.wholeNumberValue, value >= 0, value <= 9 else { continue }
            digits.append(Character(String(value)))
        }
        guard digits.count == length else { return nil }
        return Data(digits.utf8)
    }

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
        guard let data = try? Data(contentsOf: Paths.secretFile),
              data.count == PairCode.length,
              PairCode.decode(String(decoding: data, as: UTF8.self)) != nil else { return nil }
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
    private static let service = "com.unlan.agent"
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
                throw NSError(domain: "UnLan", code: Int(addStatus),
                              userInfo: [NSLocalizedDescriptionKey: "Keychain add failed (\(addStatus))"])
            }
        } else if updateStatus != errSecSuccess {
            throw NSError(domain: "UnLan", code: Int(updateStatus),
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
