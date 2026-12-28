// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Echo",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "EchoKit", targets: ["EchoKit"]),
        .executable(name: "EchoApp", targets: ["EchoApp"]),
    ],
    targets: [
        .binaryTarget(name: "CEchoCrypto", path: "Vendor/CEchoCrypto.xcframework"),
        .target(name: "EchoKit", dependencies: ["CEchoCrypto"]),
        .executableTarget(name: "EchoApp", dependencies: ["EchoKit"]),
        .testTarget(name: "EchoKitTests", dependencies: ["EchoKit"]),
    ],
    // Swift 6 严格并发暂不启用，客户端沿用 Swift 5 语言模式
    swiftLanguageModes: [.v5]
)
