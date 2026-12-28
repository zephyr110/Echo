# Echo

端到端加密的 macOS 桌面即时通讯应用：原生 SwiftUI 客户端 + Rust 服务端 + Olm (vodozemac) E2EE。

## 特性

- **端到端加密**：消息走 Olm 双棘轮会话，图片与文件逐文件随机密钥 AES-256-GCM 加密后再上传；服务器只保存公钥、密文信封与密文附件。
- **原生体验**：SwiftUI 编写的 macOS 15+ 应用，遵循 Apple Design；浅色/深色、未读角标、本地通知、正在输入、已读回执、发送失败重试。
- **加密附件**：图片预览与文件卡片，支持点按打开、右键另存为与拖拽发送（单文件密文上限 25 MB）。
- **隐私控制**：安全码核对（12 组 5 位数字）、对方身份密钥变化时顶部警示、屏蔽/解除屏蔽联系人。
- **日常效率**：草稿自动保存、按消息文本与文件名本地搜索、离线消息同步、幂等发送（`client_msg_id` 去重）。
- **两种部署**：本地模式由应用自动拉起内嵌 `echo-server`（`127.0.0.1:4000`，数据全在本机）；也可在设置中切换到远程服务器。

## 结构

```
crates/echo-protocol   线协议帧与载荷 DTO（双端共享）
crates/echo-crypto     E2EE（vodozemac Olm）+ C ABI，供 Swift 调用
crates/echo-server     axum + SQLite 服务端（含附件存储）
protocol/fixtures      双端共用协议样本
apps/macos             原生 SwiftUI 客户端（EchoKit 服务层 + EchoApp 界面）
scripts/               打包脚本（XCFramework、Echo.app / Echo.dmg）
docs/superpowers/      设计文档与实施计划
```

## 快速开始

需要 macOS 15+、Xcode 16+（Swift 6 工具链）与 Rust stable。

```bash
cargo test --workspace                       # Rust 测试
cargo clippy --workspace --all-targets       # Rust 静态检查
./scripts/build-crypto-xcframework.sh        # 生成 Swift 用的 CEchoCrypto.xcframework
(cd apps/macos && swift test)                # 客户端测试（含与服务端的集成测试）
cargo run -p echo-server --release           # 单独启动服务端（默认 127.0.0.1:4000）
./scripts/build-app.sh                       # 打包 dist/Echo.app 与 dist/Echo.dmg（内嵌 echo-server）
open dist/Echo.app                           # 或打开 dist/Echo.dmg 拖入 Applications
```

`build-app.sh` 会在 `apps/macos/Vendor/CEchoCrypto.xcframework` 缺失或 `crates/echo-crypto` 有更新时自动重建。

## 安全模型

- 身份密钥与会话状态只在本机（本地 SQLite，`Application Support/Echo` 下 0700 目录；主密钥存 Keychain，ad-hoc 签名下回退为 0600 文件）。服务器数据库只存用户名、公钥、密文信封与密文附件。
- 首次注册时生成并上传一次性密钥；连接后若剩余不足 10 个会自动补充。
- 附件缓存以本地主密钥加密后落盘（0600），退出登录时清空；退出登录也会清除本机消息、联系人与草稿，但保留加密身份（重登后安全码不变），在同一数据目录切换账号登录则清空上一账号的全部本地数据。
- 核对安全码一致即可确认没有中间人；对方身份密钥变化时会给出警示并要求重新核对。

## 已知限制

- **单设备身份**：一个账号绑定一台设备，不支持多设备同步、密钥备份与恢复；重装或换机后旧会话不可解（登录页与设置中亦有提示）。
- 仅支持 1:1 会话，无群聊。
- 服务端为单机 SQLite，面向个人或小团队自托管；不终止 TLS，远程部署需置于 HTTPS/WSS 反向代理之后；登录/注册限流按连接对端 IP 计数，反向代理后需在代理层限流。

## 文档

- 设计规格：`docs/superpowers/specs/2026-12-28-echo-macos-desktop-im-design.md`
- 实施计划：`docs/superpowers/plans/2026-12-28-echo-macos-implementation.md`
