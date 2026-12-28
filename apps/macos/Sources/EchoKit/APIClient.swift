import Foundation

public struct ServerError: Error, LocalizedError, Equatable {
    public let status: Int
    public let code: String
    public let message: String

    public var errorDescription: String? { message }

    public init(status: Int, code: String, message: String) {
        self.status = status
        self.code = code
        self.message = message
    }
}

public struct AuthResult: Equatable, Sendable {
    public let token: String
    public let user: UserPublic
}

/// echo-server 的 HTTP 接口：健康检查、注册/登录、加密附件上传下载。
public struct APIClient: Sendable {
    public let baseURL: URL
    private let session: URLSession

    public init(baseURL: URL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    public var wsURL: URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        components.scheme = baseURL.scheme?.lowercased() == "https" ? "wss" : "ws"
        var path = components.path
        if path.hasSuffix("/") { path.removeLast() }
        components.path = path + "/ws"
        return components.url ?? baseURL
    }

    public func health() async -> Bool {
        guard let (data, response) = try? await session.data(from: baseURL.appendingPathComponent("api/health")),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return false }
        return value["ok"]?.boolValue == true
    }

    public func register(username: String, password: String, displayName: String? = nil) async throws -> AuthResult {
        var body: [String: JSONValue] = [
            "username": .string(username),
            "password": .string(password),
        ]
        if let displayName, !displayName.isEmpty {
            body["display_name"] = .string(displayName)
        }
        return try await auth(path: "api/auth/register", body: body)
    }

    public func login(username: String, password: String) async throws -> AuthResult {
        try await auth(path: "api/auth/login", body: [
            "username": .string(username),
            "password": .string(password),
        ])
    }

    public func logout(token: String) async {
        _ = try? await send(method: "POST", path: "api/auth/logout", token: token, body: Data("{}".utf8))
    }

    public func uploadFile(data: Data, token: String) async throws -> (id: String, size: Int) {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/files"))
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (body, response) = try await session.data(for: request)
        try validate(response: response, data: body)
        let value = try JSONDecoder().decode(JSONValue.self, from: body)
        guard let id = value["id"]?.stringValue else {
            throw ServerError(status: 500, code: "BAD_RESPONSE", message: "missing file id")
        }
        return (id, value["size"]?.intValue ?? data.count)
    }

    public func downloadFile(id: String, token: String) async throws -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/files/\(id)"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        try validate(response: response, data: data)
        return data
    }

    private struct AuthResponse: Decodable {
        let token: String
        let user: UserPublic
    }

    private func auth(path: String, body: [String: JSONValue]) async throws -> AuthResult {
        let payload = try JSONEncoder().encode(JSONValue.object(body))
        let data = try await send(method: "POST", path: path, token: nil, body: payload)
        let response = try EchoJSON.decoder.decode(AuthResponse.self, from: data)
        return AuthResult(token: response.token, user: response.user)
    }

    private func validate(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw ServerError(status: 0, code: "NO_RESPONSE", message: "no http response")
        }
        guard (200..<300).contains(http.statusCode) else {
            let value = try? JSONDecoder().decode(JSONValue.self, from: data)
            throw ServerError(
                status: http.statusCode,
                code: value?["code"]?.stringValue ?? "HTTP_\(http.statusCode)",
                message: value?["message"]?.stringValue ?? "请求失败（\(http.statusCode)）"
            )
        }
    }

    private func send(method: String, path: String, token: String?, body: Data?) async throws -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        try validate(response: response, data: data)
        return data
    }
}
