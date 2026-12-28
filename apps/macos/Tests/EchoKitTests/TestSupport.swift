import XCTest
import Darwin
@testable import EchoKit

extension XCTestCase {
    func makeTempDir(_ label: String = "echo-test") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}

func repoRootURL() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // EchoKitTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // macos
        .deletingLastPathComponent() // apps
        .deletingLastPathComponent() // repo root
}

extension Data {
    func containsBytes(_ needle: Data) -> Bool {
        range(of: needle) != nil
    }
}

func readAllBytes(in dir: URL) -> Data {
    var result = Data()
    let fm = FileManager.default
    if let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: nil) {
        for case let url as URL in enumerator {
            if let data = try? Data(contentsOf: url) {
                result.append(data)
            }
        }
    }
    return result
}

/// 启动真实 echo-server 子进程的集成测试基类
class ServerTestCase: XCTestCase {
    struct TestServer {
        let url: URL
        let dataDir: URL
        let process: Process
    }

    func startServer() async throws -> TestServer {
        let binary = repoRootURL().appendingPathComponent("target/debug/echo-server")
        guard FileManager.default.isExecutableFile(atPath: binary.path) else {
            throw XCTSkip("echo-server 未构建（先运行 cargo build -p echo-server）: \(binary.path)")
        }
        let port = try freeTCPPort()
        let dataDir = try makeTempDir("server")
        let process = Process()
        process.executableURL = binary
        var env = ProcessInfo.processInfo.environment
        env["ECHO_BIND"] = "127.0.0.1:\(port)"
        env["ECHO_DATA_DIR"] = dataDir.path
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        addTeardownBlock {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)"))
        let api = APIClient(baseURL: url)
        var healthy = false
        for _ in 0..<60 {
            if await api.health() {
                healthy = true
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        if !healthy {
            XCTFail("echo-server 未就绪")
            throw POSIXError(.ETIMEDOUT)
        }
        return TestServer(url: url, dataDir: dataDir, process: process)
    }

    @MainActor
    func makeEngine(server: TestServer, label: String, dataDir: URL? = nil) throws -> ChatEngine {
        let dir = try dataDir ?? makeTempDir(label)
        return try ChatEngine(config: .init(
            serverURL: server.url,
            dataDir: dir,
            keychainService: "echo-test-\(label)-\(UUID().uuidString)",
            keychainUseSecurity: false,
            autoReconnect: false
        ))
    }

    @MainActor
    func waitUntil(timeout: TimeInterval = 8, _ condition: @escaping @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("waitUntil 超时")
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

func freeTCPPort() throws -> Int {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.ENFILE) }
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = 0
    addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let bound = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard bound == 0 else { throw POSIXError(.EADDRINUSE) }
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    let got = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            getsockname(fd, $0, &len)
        }
    }
    guard got == 0 else { throw POSIXError(.EINVAL) }
    return Int(UInt16(bigEndian: addr.sin_port))
}
