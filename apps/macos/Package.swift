// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Echo",
    // EchoKit 同时被 apps/ios 以 iOS 目标复用；EchoApp 目标本身仍只编 macOS
    platforms: [.macOS(.v15), .iOS(.v18)],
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
