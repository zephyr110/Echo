import Foundation
import Security

public struct KeychainError: Error, LocalizedError, Equatable {
    public let message: String

    public var errorDescription: String? { message }
}

/// 主密钥与会话 token 的持久化：优先 Keychain，失败回退 0600 文件（ad-hoc 签名等无 Keychain 访问的场景）。
public struct KeychainStore: Sendable {
    public let service: String
    public let fallbackURL: URL
    public let useSecurityFramework: Bool
    private let effectiveSecurity: Bool

    public init(service: String, fallbackURL: URL, useSecurityFramework: Bool = true) {
        self.service = service
        self.fallbackURL = fallbackURL
        self.useSecurityFramework = useSecurityFramework
        self.effectiveSecurity = useSecurityFramework && !Self.isAdHocSigned()
    }

    /// ad-hoc 签名的构建每次重编签名都会变，旧 Keychain 条目的 ACL 对不上会弹授权框把启动卡死，所以直接走文件回退。
    public static func isAdHocSigned() -> Bool {
        #if os(macOS)
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any],
              let flags = dict[kSecCodeInfoFlags as String] as? UInt32 else { return false }
        return flags & 0x2 != 0 // CS_ADHOC
        #else
        // SecCode* 仅 macOS；iOS 手工构建同样是 ad-hoc 签名，Keychain 会因每次重签 ACL 失配，统一走文件回退
        return true
        #endif
    }

    public func loadOrCreateMasterKey() throws -> Data {
        if let existing = try loadMasterKey() { return existing }
        let key = try AESGCMBox.randomBytes(32)
        try storeMasterKey(key)
        return key
    }

    /// 只有确认「哪里都没有」才返回 nil；Keychain 读取出错时上抛，避免新建主密钥覆盖旧加密库
    public func loadMasterKey() throws -> Data? {
        if effectiveSecurity, let data = try readKeychain(account: "master_key") { return data }
        guard FileManager.default.fileExists(atPath: fallbackURL.path) else { return nil }
        return try Data(contentsOf: fallbackURL)
    }

    public func storeMasterKey(_ key: Data) throws {
        if effectiveSecurity, writeKeychain(account: "master_key", data: key) { return }
        try writeFile(key, to: fallbackURL)
    }

    public func loadToken() -> String? {
        if effectiveSecurity, let data = try? readKeychain(account: "session_token") {
            return String(data: data, encoding: .utf8)
        }
        guard let data = try? Data(contentsOf: tokenURL) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func storeToken(_ token: String) throws {
        let data = Data(token.utf8)
        if effectiveSecurity, writeKeychain(account: "session_token", data: data) { return }
        try writeFile(data, to: tokenURL)
    }

    public func deleteToken() {
        if effectiveSecurity { deleteKeychain(account: "session_token") }
        try? FileManager.default.removeItem(at: tokenURL)
    }

    private var tokenURL: URL {
        fallbackURL.deletingLastPathComponent()
            .appendingPathComponent(fallbackURL.lastPathComponent + ".token")
    }

    private func keychainQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private func readKeychain(account: String) throws -> Data? {
        var query = keychainQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw KeychainError(message: "keychain read failed (\(status))")
        }
        return data
    }

    private func writeKeychain(account: String, data: Data) -> Bool {
        SecItemDelete(keychainQuery(account: account) as CFDictionary)
        var add = keychainQuery(account: account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    private func deleteKeychain(account: String) {
        SecItemDelete(keychainQuery(account: account) as CFDictionary)
    }

    private func writeFile(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        guard FileManager.default.createFile(
            atPath: url.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw KeychainError(message: "failed to write \(url.lastPathComponent)")
        }
    }
}
