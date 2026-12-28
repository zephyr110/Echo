# Echo

端到端加密的 macOS 桌面即时通讯应用：原生 SwiftUI 客户端 + Rust 服务端 + Olm (vodozemac) E2EE。

## 结构

```
crates/echo-protocol   线协议帧与载荷 DTO（双端共享）
crates/echo-crypto     E2EE（vodozemac Olm）+ C ABI，供 Swift 调用
crates/echo-server     axum + SQLite 服务端
protocol/fixtures      双端共用协议样本
apps/macos             原生 SwiftUI 客户端（EchoKit + EchoApp）
docs/superpowers/      设计文档与实施计划
```

## 快速开始

```bash
cargo test --workspace                 # Rust 测试
cargo run -p echo-server --release     # 启动服务端（默认 127.0.0.1:4000）
./scripts/build-crypto-xcframework.sh  # 生成 Swift 用的 CEchoCrypto.xcframework
cd apps/macos && swift test            # 客户端测试
```
