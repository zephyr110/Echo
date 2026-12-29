// swift-tools-version:6.0
import PackageDescription

// iOS 客户端：复用 apps/macos 的 EchoKit（加密/收发/本地库），本包只放 SwiftUI 界面
let package = Package(
    name: "EchoMobile",
    platforms: [.iOS(.v18)],
    products: [
        .executable(name: "EchoMobile", targets: ["EchoMobile"]),
    ],
    dependencies: [
        .package(name: "Echo", path: "../macos"),
    ],
    targets: [
        .executableTarget(
            name: "EchoMobile",
            dependencies: [
                .product(name: "EchoKit", package: "Echo"),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
