import Foundation

#if os(macOS)
/// 本地 companion 进程：serverURL 指向本机且未运行时拉起内置 echo-server。
public struct Sidecar: Sendable {
    public let binaryURL: URL
    public let dataDir: URL
    public let bind: String

    public init(binaryURL: URL, dataDir: URL, bind: String = "127.0.0.1:4000") {
        self.binaryURL = binaryURL
        self.dataDir = dataDir
        self.bind = bind
    }

    /// 已在运行返回 nil；否则拉起进程并等待 /api/health 就绪。
    public func ensureRunning(api: APIClient) async -> Process? {
        if await api.health() { return nil }
        guard FileManager.default.isExecutableFile(atPath: binaryURL.path) else { return nil }
        try? FileManager.default.createDirectory(
            at: dataDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let process = Process()
        process.executableURL = binaryURL
        var environment = ProcessInfo.processInfo.environment
        environment["ECHO_BIND"] = bind
        environment["ECHO_DATA_DIR"] = dataDir.path
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        for _ in 0..<60 {
            if await api.health() { return process }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        // 超时不可用：回收自己拉起的进程，由调用方按连接失败处理
        if process.isRunning { process.terminate() }
        return nil
    }
}
#endif
