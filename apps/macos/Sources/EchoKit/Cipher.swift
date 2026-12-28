import CryptoKit
import Foundation
import Security

public struct CipherError: Error, LocalizedError, Equatable {
    public let message: String

    public var errorDescription: String? { message }
}

/// AES-256-GCM；密文格式为 nonce(12) || ciphertext || tag(16)。
public enum AESGCMBox {
    public static func randomBytes(_ count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            throw CipherError(message: "random generation failed")
        }
        return Data(bytes)
    }

    public static func seal(_ plaintext: Data, key: Data, nonce: Data? = nil) throws -> Data {
        guard key.count == 32 else { throw CipherError(message: "AES-256 key must be 32 bytes") }
        let symmetricKey = SymmetricKey(data: key)
        let sealed: AES.GCM.SealedBox
        if let nonce {
            guard nonce.count == 12 else { throw CipherError(message: "nonce must be 12 bytes") }
            let gcmNonce = try AES.GCM.Nonce(data: nonce)
            sealed = try AES.GCM.seal(plaintext, using: symmetricKey, nonce: gcmNonce)
        } else {
            sealed = try AES.GCM.seal(plaintext, using: symmetricKey)
        }
        guard let combined = sealed.combined else {
            throw CipherError(message: "seal failed")
        }
        return combined
    }

    public static func open(_ sealed: Data, key: Data) throws -> Data {
        guard key.count == 32 else { throw CipherError(message: "AES-256 key must be 32 bytes") }
        do {
            let box = try AES.GCM.SealedBox(combined: sealed)
            return try AES.GCM.open(box, using: SymmetricKey(data: key))
        } catch {
            throw CipherError(message: "decrypt failed")
        }
    }
}
