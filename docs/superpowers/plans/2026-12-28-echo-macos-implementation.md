# Echo macOS 桌面 IM 实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 按 `docs/superpowers/specs/2026-12-28-echo-macos-desktop-im-design.md` 落地 Echo macOS 原生客户端 + Rust 服务端 + vodozemac E2EE。

**Architecture:** `echo-protocol`（共享 DTO）→ `echo-server`（axum + rusqlite，只存密文）→ `echo-crypto`（vodozemac Olm，C ABI JSON，打包成 `CEchoCrypto.xcframework`）→ `apps/macos`（SwiftPM：`EchoKit` 服务层 + `EchoApp` SwiftUI 界面）。

**Tech Stack:** Swift 6.4 / SwiftUI（macOS 15+）、系统 SQLite3 + CryptoKit + URLSessionWebSocketTask；Rust stable：axum 0.8 / tokio / rusqlite(bundled) / argon2 / vodozemac。

## Global Constraints

- 服务端只持久化密文 envelope 与路由元数据；明文标记串不得出现在服务端数据目录（自动化断言）。
- 线协议：JSON-over-WebSocket（`/ws`，首帧 `auth`）+ REST（`/api/auth/*`、`/api/files`、`/api/health`）；双端共享 `protocol/fixtures/*.json`。
- 客户端不使用 shadcn / React / Tailwind；Swift 侧零第三方依赖（`import SQLite3` + CryptoKit + Security）。
- 与 spec 的两处落地偏差（实现更稳、零额外网络依赖）：① FFI 用 **C ABI（JSON 入/出）** 替代 UniFFI（spec §11 已列备选）；② 本地库用**系统 SQLite3** 替代 GRDB（去掉 SPM 网络依赖）。
- 提交信息英文；注释/文档/回复中文；PR 不带 Claude Code 署名。
- 每个任务结束：跑对应测试 → `git commit`（英文 `feat:/fix:/docs:`）。

---

### Task 1: M0 脚手架

**Files:** `Cargo.toml`、`rust-toolchain.toml`、`crates/{echo-protocol,echo-crypto,echo-server}/{Cargo.toml,src/...}`、`apps/macos/Package.swift`、`apps/macos/Sources/EchoApp/EchoApp.swift`、`.github/workflows/ci.yml`
**Steps:** 安装 rustup（后台）→ 写 workspace 三 crate 空壳 → `cargo build` → `swift build`（apps/macos）→ commit。

### Task 2: echo-protocol

**Files:** `crates/echo-protocol/src/lib.rs`、`protocol/fixtures/*.json`
**Produces:** `ClientFrame { id, kind, data }`、`ReplyFrame`、`EventFrame`、载荷结构（`AuthData`、`UserPublic`、`ContactInfo`、`KeyPublishData`、`KeyBundle`、`MessageDto`、`SendData`…）、`parse_client_frame`/`is_valid_username` 等。
**Steps:** 写失败测试（解码每份 fixture、拒绝畸形帧）→ 实现 → `cargo test -p echo-protocol` → commit。

### Task 3: echo-server

**Files:** `crates/echo-server/src/{lib.rs,main.rs,state.rs,db.rs,auth.rs,http.rs,ws.rs}`、`tests/{server_test.rs,e2e_encrypted.rs}`
**Produces:** `run_server(Config)`/`build_router(state)`；REST：register/login/logout/files/health；WS 命令：`auth/keys.publish/keys.fetch/contacts.add/contacts.remove/contacts.list/users.search/message.send/sync/message.read/typing/block.add/block.remove/blocks.list/profile.update`；事件：`message.new/message.read/typing/presence/contact.added/contact.removed`。
**Steps:** 写集成测试（ureq 注册→WS 收发→sync/read/presence）→ 实现 → `cargo test -p echo-server` → commit。

### Task 4: echo-crypto

**Files:** `crates/echo-crypto/{Cargo.toml,include/echo_crypto.h,include/module.modulemap,src/lib.rs}`、`scripts/build-crypto-xcframework.sh`
**Produces:** C ABI：`echo_crypto_call(*const c_char) -> *mut c_char`、`echo_crypto_free(*mut c_char)`；JSON ops：`generate_account / generate_one_time_keys / create_outbound / create_inbound / encrypt / decrypt / safety_number`。
**Steps:** 测试（握手、A↔B 多轮、篡改失败、乱序、安全码确定性）→ 实现 → `cargo test -p echo-crypto` → xcframework 脚本 → commit。

### Task 5: EchoKit（Swift 服务层）

**Files:** `apps/macos/Sources/EchoKit/{Models,JSONValue,CryptoService,Keychain,Cipher,Database,APIClient,WSClient,Sidecar,ChatEngine}.swift`、`apps/macos/Tests/EchoKitTests/*.swift`
**Produces:** `EchoCryptoService`（C FFI 封装）、`Keychain`、`AESGCMBox`、`EchoDB`（SQLite3，敏感列加密）、`APIClient`、`WSClient`（request/response + events）、`Sidecar`、`ChatEngine: ObservableObject`（登录/连接状态机/会话/消息/未读/草稿/屏蔽/搜索）。
**Steps:** 测试（crypto 回环、fixtures 解码、存储加密列、engine 对本地 server 集成）→ 实现 → `swift test` → commit。

### Task 6: EchoApp（Apple design 界面）

**Files:** `apps/macos/Sources/EchoApp/{EchoApp,Theme,Components,LoginView,RootView,SidebarView,ChatView,ComposerView,ContactsView,ProfileView,FilesView,SettingsView}.swift`
**Produces:** 隐藏标题栏+统一工具栏窗口（1120×760）、vibrancy 侧栏（搜索/会话-联系人-文件分段/列表/用户行）、Messages 风格气泡、NSTextView 输入框（IME 安全、Enter 发送、Shift+Enter 换行）、分组 Form 设置、菜单/快捷键、深浅色、本地通知。
**Steps:** `swift build` → 打 `.app` 启动冒烟 → commit。

### Task 7: M5 P1

加密附件（图片/文件 AES-GCM 上传下载/预览/另存）、安全码与身份变更告警、草稿、屏蔽、本地搜索、Dock 角标、拖拽发送（按时间取舍）。测试 + commit。

### Task 8: M6 验收

`swift test` + `cargo test` + `cargo clippy` 全绿；`scripts/build-app.sh` 产出 `Echo.app`（内嵌 `echo-server`）；启动内存/包体冒烟记录；重写 README；删旧 `packages/`、Storybook/hygen/gh-pages；push 分支并更新 PR #9。
