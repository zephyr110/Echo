import Foundation

public enum WSClientError: Error, LocalizedError, Equatable {
    case notConnected
    case closed(String)
    case badFrame(String)
    case server(code: String, message: String)

    public var errorDescription: String? {
        switch self {
        case .notConnected: return "连接已断开"
        case .closed(let reason): return "连接已断开：\(reason)"
        case .badFrame(let reason): return "无法解析的帧：\(reason)"
        case .server(let code, let message): return "\(message)（\(code)）"
        }
    }
}

/// WebSocket 客户端：request/reply（按 id 配对）+ 服务端推送事件。
public actor WSClient {
    private let url: URL
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pending: [String: CheckedContinuation<ReplyFrame, Error>] = [:]
    private var nextId = 0
    private var onEvent: (@Sendable (EventFrame) -> Void)?
    private var onDisconnect: (@Sendable (String?) -> Void)?

    public init(url: URL) {
        self.url = url
    }

    public func setHandlers(
        onEvent: @escaping @Sendable (EventFrame) -> Void,
        onDisconnect: @escaping @Sendable (String?) -> Void
    ) {
        self.onEvent = onEvent
        self.onDisconnect = onDisconnect
    }

    public var isConnected: Bool { task != nil }

    public func connect() {
        disconnect()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: configuration)
        let wsTask = session.webSocketTask(with: url)
        self.session = session
        self.task = wsTask
        wsTask.resume()
        receiveTask = Task { [weak self] in
            await self?.receiveLoop(wsTask)
        }
    }

    public func disconnect() {
        receiveTask?.cancel()
        receiveTask = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
        failAllPending(WSClientError.notConnected)
    }

    public func request(_ type: String, _ data: [String: JSONValue] = [:]) async throws -> JSONValue {
        guard let task else { throw WSClientError.notConnected }
        nextId += 1
        let id = String(nextId)
        let frame = ClientFrame(id: id, type: type, data: .object(data))
        let payload = try JSONEncoder().encode(frame)
        guard let text = String(data: payload, encoding: .utf8) else {
            throw WSClientError.badFrame("encode")
        }
        let reply: ReplyFrame = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ReplyFrame, Error>) in
            pending[id] = continuation
            Task {
                do {
                    try await task.send(.string(text))
                } catch {
                    self.failPending(id: id, error: WSClientError.closed(error.localizedDescription))
                }
            }
        }
        if reply.ok {
            return reply.data ?? .object([:])
        }
        let error = reply.error ?? APIError(code: "UNKNOWN", message: "服务端错误")
        throw WSClientError.server(code: error.code, message: error.message)
    }

    /// 不需要回执的帧（如 typing）
    public func post(_ type: String, _ data: [String: JSONValue] = [:]) async {
        guard let task else { return }
        nextId += 1
        let frame = ClientFrame(id: String(nextId), type: type, data: .object(data))
        guard let payload = try? JSONEncoder().encode(frame),
              let text = String(data: payload, encoding: .utf8) else { return }
        try? await task.send(.string(text))
    }

    private func receiveLoop(_ wsTask: URLSessionWebSocketTask) async {
        do {
            while !Task.isCancelled {
                let message = try await wsTask.receive()
                switch message {
                case .string(let text):
                    handle(text)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) { handle(text) }
                @unknown default:
                    break
                }
            }
        } catch {
            guard task === wsTask else { return }
            let reason = error.localizedDescription
            task = nil
            receiveTask = nil
            session?.invalidateAndCancel()
            session = nil
            failAllPending(WSClientError.closed(reason))
            onDisconnect?(reason)
        }
    }

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data),
              let type = value["type"]?.stringValue else { return }
        switch type {
        case "reply":
            guard let frame = try? JSONDecoder().decode(ReplyFrame.self, from: data) else { return }
            if let continuation = pending.removeValue(forKey: frame.id) {
                continuation.resume(returning: frame)
            }
        case "event":
            guard let frame = try? JSONDecoder().decode(EventFrame.self, from: data) else { return }
            onEvent?(frame)
        default:
            break
        }
    }

    private func failPending(id: String, error: Error) {
        if let continuation = pending.removeValue(forKey: id) {
            continuation.resume(throwing: error)
        }
    }

    private func failAllPending(_ error: Error) {
        let waiting = pending
        pending.removeAll()
        for (_, continuation) in waiting {
            continuation.resume(throwing: error)
        }
    }
}
