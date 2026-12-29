# Echo

[English](README.md)

端到端加密的即时通讯应用：原生 SwiftUI 客户端（macOS 与 iOS）+ Rust 服务端 + Olm (vodozemac) E2EE。

## 特性

- **端到端加密**：文本走 Olm 双棘轮，图片/文件逐文件随机密钥 AES-256-GCM；服务器只存公钥、密文信封与密文附件。
- **原生体验**：SwiftUI（macOS 15+，Apple Design），深浅色、未读角标、本地通知、正在输入、已读回执、发送失败重试、草稿、本地搜索。
- **加密附件**：图片预览与文件卡片，点按打开、右键另存为、拖拽发送（单文件 25 MB）。
- **隐私控制**：12 组 5 位数字安全码核对、对方身份密钥变化警示、屏蔽/解除屏蔽。
- **两种部署**：内置 `echo-server`（`127.0.0.1:4000`，数据全在本机），或在设置中连接远程服务器。

## 快速开始

需要 macOS 15+、Xcode 16+（Swift 6）与 Rust stable。

```bash
cargo test --workspace                  # Rust 测试
(cd apps/macos && swift test)           # 客户端测试（含真实服务端集成测试）
./scripts/build-app.sh                  # 打包 dist/Echo.app 与 dist/Echo.dmg
open dist/Echo.app
```

`build-app.sh` 会在 xcframework 缺失或 `crates/echo-crypto` 有更新时自动重建；`cargo run -p echo-server --release` 可单独启动服务端。

### iOS（模拟器）

需要 Xcode 16+、Rust stable 与 iOS 模拟器的 Rust 目标：

```bash
rustup target add aarch64-apple-ios-sim   # 模拟器用的加密库切片
./scripts/build-ios.sh                    # 打包 dist-ios/Echo.app（iOS 18+）
./scripts/run-ios-sim.sh                  # 安装并启动到 "iPhone 17 Pro" 模拟器
./scripts/run-ios-sim.sh "iPhone 17"      # 也可指定其他可用模拟器
```

iOS 端复用 `apps/macos` 的 `EchoKit`，不内嵌服务端：默认连接 `http://127.0.0.1:4000`（模拟器可直连宿主机上运行的服务端），登录页可修改服务器地址。

## 服务端部署

```bash
cargo build --release -p echo-server   # 产物：target/release/echo-server
ECHO_BIND=127.0.0.1:4000 ECHO_DATA_DIR=/var/lib/echo ./target/release/echo-server
```

- 环境变量：`ECHO_BIND`（默认 `127.0.0.1:4000`）、`ECHO_DATA_DIR`（默认 `./data`，存 `echo.db` 与 `files/`）、`ECHO_TOKEN_TTL_DAYS`（默认 `30`）。用 systemd 等守护进程以专用用户常驻。
- TLS：服务端不终止 TLS，需放在 HTTPS/WSS 反向代理（Caddy 或 nginx）之后：转发 `/ws` 的 WebSocket Upgrade、请求体上限放到 25 MB 以上、`ECHO_BIND` 保持只听回环。
- 限流：登录/注册按 IP 与账号各限 10 次/分钟。走反向代理后服务端看到的来源 IP 都是代理地址，所有用户共用一个 IP 配额——按真实 IP 的限流要在代理层做。
- 定期备份 `ECHO_DATA_DIR`（`echo.db` + `files/`）；`GET /api/health` 可做健康检查。
- 客户端远程连接必须用 `https://`，在设置或登录页「更改服务器…」里填写。

## 架构

```mermaid
flowchart LR
    subgraph App["Echo.app · SwiftUI · Swift 6"]
        UI["EchoApp 界面"]
        Engine["EchoKit · ChatEngine 状态机"]
        Crypto["CryptoService"]
        Store[("本地 SQLite<br/>敏感列 AES-256-GCM")]
        Keychain[("Keychain / 0600 主密钥")]
        Net["WS + REST 客户端"]
        UI --> Engine
        Engine --> Crypto
        Engine --> Store
        Engine --> Keychain
        Engine --> Net
    end

    subgraph Rust["Rust workspace"]
        FFI["echo-crypto<br/>vodozemac Olm · C ABI"]
        Server["echo-server<br/>axum · SQLite · files/"]
        Protocol["echo-protocol<br/>DTOs · 共享 fixtures"]
        Server --- Protocol
    end

    Crypto -->|"C ABI JSON"| FFI
    Net <-->|"JSON over WSS<br/>本机内嵌 sidecar 127.0.0.1:4000"| Server
```

## 结构

```
crates/echo-protocol  线协议 DTO 与共享 fixtures
crates/echo-crypto    E2EE（vodozemac Olm）+ C ABI
crates/echo-server    axum + SQLite 服务端
apps/macos            SwiftUI 客户端（EchoKit 服务层 + EchoApp 界面）
apps/ios              SwiftUI iOS 客户端（复用 EchoKit；EchoMobile 界面）
scripts/              XCFramework 与 Echo.app / Echo.dmg / iOS 模拟器版打包
```

## 安全模型

- 消息在客户端加密，服务器只见用户名、公钥、密文信封与密文附件。
- 身份密钥与会话只在本机（SQLite 敏感列 AES-256-GCM；主密钥存 Keychain，ad-hoc 签名下回退 0600 文件）。
- 核对安全码一致即可确认无中间人；对方身份密钥变化会警示并重建会话。
- 退出登录清除本机消息但保留加密身份（重登安全码不变）；同目录换账号登录清空全部本地数据。

## 已知限制

- 单设备身份：不支持多设备同步、密钥备份与恢复；重装或换机后旧会话不可解。
- 仅 1:1 会话；ad-hoc 签名，无 Developer ID 与公证。
- 服务端单机 SQLite，不终止 TLS；远程部署需在 HTTPS/WSS 反向代理之后，并在代理层限流。
- iOS 端目前只面向模拟器构建（无真机签名）；通知为本地通知，仅在 App 运行时显示。

## 许可协议

[MIT](LICENSE) © 2026 Zephyr
