import Foundation
import CEchoCrypto

public struct CryptoServiceError: Error, LocalizedError, Equatable {
    public let message: String

    public var errorDescription: String? { message }
}

/// echo-crypto（vodozemac）C ABI 的 Swift 封装；JSON-over-FFI。
public struct CryptoService: Sendable {
    public struct AccountInfo: Equatable, Sendable {
        public let identityKey: String
        public let signingKey: String
    }

    public struct GeneratedAccount: Equatable, Sendable {
        public let identityKey: String
        public let signingKey: String
        public let pickle: JSONValue
    }

    public init() {}

    public func call(_ request: [String: JSONValue]) throws -> JSONValue {
        let data = try JSONEncoder().encode(JSONValue.object(request))
        let text = String(decoding: data, as: UTF8.self)
        let output: String = text.withCString { input in
            guard let raw = echo_crypto_call(input) else { return "" }
            defer { echo_crypto_free(raw) }
            return String(cString: raw)
        }
        guard let response = try? JSONDecoder().decode(JSONValue.self, from: Data(output.utf8)) else {
            throw CryptoServiceError(message: "crypto bridge returned invalid JSON")
        }
        guard response["ok"]?.boolValue == true else {
            throw CryptoServiceError(message: response["error"]?.stringValue ?? "crypto call failed")
        }
        return response
    }

    public func generateAccount() throws -> GeneratedAccount {
        let response = try call(["op": "generate_account"])
        return GeneratedAccount(
            identityKey: try requireString(response, "identity_key"),
            signingKey: try requireString(response, "signing_key"),
            pickle: try requireValue(response, "pickle")
        )
    }

    public func accountInfo(pickle: JSONValue) throws -> AccountInfo {
        let response = try call(["op": "account_info", "pickle": pickle])
        return AccountInfo(
            identityKey: try requireString(response, "identity_key"),
            signingKey: try requireString(response, "signing_key")
        )
    }

    public func generateOneTimeKeys(pickle: JSONValue, count: Int = 50) throws -> (pickle: JSONValue, oneTimeKeys: [String]) {
        let response = try call([
            "op": "generate_one_time_keys",
            "pickle": pickle,
            "count": .number(Double(count)),
        ])
        let keys = response["one_time_keys"]?.arrayValue?.compactMap(\.stringValue) ?? []
        return (try requireValue(response, "pickle"), keys)
    }

    public func createOutbound(accountPickle: JSONValue, identityKey: String, oneTimeKey: String) throws -> JSONValue {
        let response = try call([
            "op": "create_outbound",
            "pickle": accountPickle,
            "identity_key": .string(identityKey),
            "one_time_key": .string(oneTimeKey),
        ])
        return try requireValue(response, "session_pickle")
    }

    public func createInbound(
        accountPickle: JSONValue,
        identityKey: String,
        envelope: String
    ) throws -> (pickle: JSONValue, sessionPickle: JSONValue, plaintext: String) {
        let response = try call([
            "op": "create_inbound",
            "pickle": accountPickle,
            "identity_key": .string(identityKey),
            "envelope": .string(envelope),
        ])
        return (
            try requireValue(response, "pickle"),
            try requireValue(response, "session_pickle"),
            try requireString(response, "plaintext")
        )
    }

    public func encrypt(sessionPickle: JSONValue, plaintext: String) throws -> (sessionPickle: JSONValue, envelope: String) {
        let response = try call([
            "op": "encrypt",
            "session_pickle": sessionPickle,
            "plaintext": .string(plaintext),
        ])
        return (try requireValue(response, "session_pickle"), try requireString(response, "envelope"))
    }

    public func decrypt(sessionPickle: JSONValue, envelope: String) throws -> (sessionPickle: JSONValue, plaintext: String) {
        let response = try call([
            "op": "decrypt",
            "session_pickle": sessionPickle,
            "envelope": .string(envelope),
        ])
        return (try requireValue(response, "session_pickle"), try requireString(response, "plaintext"))
    }

    public func safetyNumber(identityKey: String, otherIdentityKey: String) throws -> String {
        let response = try call([
            "op": "safety_number",
            "identity_key": .string(identityKey),
            "other_identity_key": .string(otherIdentityKey),
        ])
        return try requireString(response, "safety_number")
    }

    /// Olm 信封的 type：0 = prekey，1 = normal
    public static func envelopeType(_ envelope: String) -> Int? {
        ObjectDecoder.envelopeObject(envelope)?["type"]?.intValue
    }

    public static func envelopeBody(_ envelope: String) -> String? {
        ObjectDecoder.envelopeObject(envelope)?["body"]?.stringValue
    }

    public static func envelopeKind(_ envelope: String) -> String {
        envelopeType(envelope) == 0 ? "prekey" : "olm"
    }

    private func requireValue(_ response: JSONValue, _ key: String) throws -> JSONValue {
        guard let value = response[key] else {
            throw CryptoServiceError(message: "crypto bridge response missing \(key)")
        }
        return value
    }

    private func requireString(_ response: JSONValue, _ key: String) throws -> String {
        guard let value = response[key]?.stringValue else {
            throw CryptoServiceError(message: "crypto bridge response missing \(key)")
        }
        return value
    }
}

private enum ObjectDecoder {
    static func envelopeObject(_ envelope: String) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: Data(envelope.utf8))
    }
}
