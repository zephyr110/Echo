# Echo（回音）macOS 桌面即时通讯 — 架构与技术选型设计

- 日期：2026-12-28
- 状态：待评审（Draft PR）
- 基线：origin/master `32a833d`（Echo monorepo：`packages/client` React 18 + Tailwind 3 + shadcn/ui；`packages/server` Express 5 + Socket.IO + SQLite）
- 本机环境：macOS 27.2.1 / arm64；Xcode 27.3（Swift 6.4.4）已装；Rust 工具链未装（M0 安装）

## 0. 需求约束（用户已拍板）

1. **产品定位**：即时通讯桌面端，按「只开发 macOS 客户端」设计。
2. **UI 风格**：Apple design（放弃 shadcn/ui）。
3. **通讯消息**：端到端加密（高度加密）。
4. **性能**：启动快、内存占用小。
5. **依赖**：允许升级或替换为更优三方库。

## 1. 现状基线与问题

origin/master 已从纯 Web 的 React-IM 演进为 Echo monorepo：账号+密码认证、深浅主题、shadcn 登录/注册页、Echo logo；服务端仍为 Express + Socket.IO + SQLite（JSON 文件/SQLite 存明文）。

- 问题：消息明文存储、无客户端加密、无桌面壳、每会话 200 条截断、child effect 早于 SocketProvider 建连导致订阅丢失、笔记/视频通话/语音消息等假模块、硬编码假数据、Storybook/hygen/gh-pages 债务。
- 结论：**客户端层推倒重构为原生 macOS 应用**；**服务端按新协议与 E2EE 重写为 Rust 单二进制**。旧 `packages/` 在 M6 验收后删除（保留 git 历史）。

## 2. 架构决策（ADR 摘要）

| # | 决策 | 选定 | 主要备选 | 核心理由 |
|---|------|------|----------|----------|
| 1 | 客户端框架 | **原生 Swift（SwiftUI + AppKit 桥接）** | Tauri 2 + React；Electron | Apple design 原生达成、最低内存、最快启动、最小包体；系统材质/控件/SF Symbols/菜单/无障碍开箱即用 |
| 2 | 服务端 | **Rust：axum + tokio + rusqlite（SQLite WAL）+ Argon2id** | Node/Express（现） | 单二进制部署、RSS ~15–20 MB、协议与校验可控、可测 |
| 3 | 线协议 | **JSON-over-WebSocket**，DTO 定义在共享 crate `echo-protocol`；Swift 侧 Codable 镜像 + 双端共享 golden fixtures | Socket.IO | 去掉双端 socket.io 依赖；协议单一来源；重连/ack 自行实现（规模可控） |
| 4 | E2EE | **Rust `echo-crypto`（vodozemac Olm：3DH + Double Ratchet）经 UniFFI 生成 Swift 绑定（xcframework）** | libsignal、自研 CryptoKit、OpenMLS | Apache-2.0；专为 1:1 设计、实战检验；FFI 面仅加解密与会话状态，最小化 |
| 5 | 附件加密 | 每文件随机 AES-256-GCM（CryptoKit），密钥放 E2EE 消息体内 | 服务端加密 | 服务端只见密文 |
| 6 | 本地存储 | **GRDB.swift（SQLite）+ 敏感字段 CryptoKit AES-GCM 字段级加密 + Keychain 主密钥** | SQLCipher、SwiftData | 无第三方加密扩展依赖；GRDB 成熟；SwiftData 不可控 |
| 7 | 本地演示模式 | 随 app 打包 `echo-server` 二进制（Resources）；首实例拉起 `127.0.0.1:4000`，后例探活复用 | 仅远程服务器 | 开箱即用；双账号本机即可加密对话 |
| 8 | UI 语言 | Apple HIG 原生：系统材质（侧栏 vibrancy）、SF Symbols、统一工具栏、`Settings` scene、⌘ 快捷键 | 自绘风格 | 「Apple design」原生达成，无 Web 样式层 |

### 2.1 客户端选型对比（为什么不是 Tauri / Electron）

| 指标（M 系列 macOS，Release 构建） | **SwiftUI 原生（选定）** | Tauri 2 + React | Electron |
|---|---|---|---|
| 冷启动到可交互 | ~0.2–0.5 s | ~0.6–1.5 s | ~1–2 s+ |
| 空闲常驻内存（phys_footprint） | ~40–80 MB | ~110–180 MB（WKWebView 进程） | ~200–400 MB |
| 安装包 | ~10–15 MB（含内嵌服务端） | ~15–25 MB | ~100–150 MB |
| Apple 原生感（材质/控件/菜单/无障碍） | 原生 | 需手工模拟 | 需手工模拟 |
| 跨平台 | 仅 macOS | macOS/Win/Linux | 全平台 |
| E2EE 落地 | 同一 Rust 加密 crate + UniFFI | 同一 Rust 加密 crate 直接内置 | 需 Node/WASM 方案 |

> 数字为工程经验量级，最终以 M6 实测（`footprint`、`xctrace`）为准。
> **分叉条件**：若日后必须 Windows/Linux，只替换客户端壳为 Tauri 2 + 同一 Rust core；**协议、服务端、E2EE crate 原样复用**。

### 2.2 E2EE 选型说明

- **libsignal**（Signal 官方）：能力最全（含 PQXDH），但许可证 **AGPL-3.0**（闭源分发受限）、Swift 绑定面大（完整 store 抽象 + Kyber）→ 不选。
- **自研（CryptoKit：X25519 + HKDF + AES-GCM）**：无棘轮则无前向保密/后向恢复；自研协议不可审计 → 不选。
- **OpenMLS（RFC 9420）**：为群组设计，1:1 场景复杂度过高 → 暂不选（未来群聊可引入 Megolm/MLS）。
- **vodozemac**（Matrix 组织维护，Apache-2.0）：Olm = 3DH 握手 + Double Ratchet，1:1 E2EE 的标准解；Rust 实现直接进 workspace，经 UniFFI 供 Swift 调用。

### 2.3 服务端语言：Rust vs Go（与其他备选）

| 维度 | **Rust（选定：axum + tokio）** | Go（net/http + websocket） |
|---|---|---|
| 空闲 RSS（本规模） | ~5–15 MB | ~10–25 MB |
| 100 并发 WS 内存 | ≤ 40 MB 目标轻松达成 | 同样轻松（goroutine 栈 2 KB 起） |
| 吞吐/延迟 | 更高上限、无 GC | 远够用（文本中转瓶颈在 I/O 与 SQLite） |
| 单二进制部署 | 是（CI 用 Linux runner 构建，无需本地交叉编译） | 是（`GOOS=linux go build` 零配置交叉编译） |
| 开发速度 | 中（编译较慢、借用检查摩擦） | 快（编译秒级、并发模型直白） |
| 与现有栈整合 | 与 `echo-crypto`（vodozemac）、`echo-protocol` 同一 cargo workspace；端到端安全测试（起 server + 两个 Rust 客户端互发密文）全部在 Rust 内完成 | 新增 Go module；DTO 需 Go 结构体镜像 + golden fixtures 约束；工具链从 2 个（Swift+Rust）变 3 个 |
| 并发模型适配 IM | tokio task + broadcast/mpsc，axum 生态成熟 | goroutine + channel，极其自然（大量 IM 后端用 Go） |
| 内存安全 | 编译期保证、无 GC | 运行时保证、有 GC |
| 维护门槛 | 高（所有权/async） | 低 |

**性能与并发专项**（本项目主要考量）：

| 维度 | Rust（tokio） | Go（goroutine） |
|---|---|---|
| 并发模型 | async/await 任务（M:N work-stealing），任务约几百字节起 | goroutine（M:N，初始栈 2 KB，按需增长） |
| 每连接内存（含读写缓冲） | ~4–10 KB | ~8–20 KB（10k 连接：Rust ~40–80 MB / Go ~100–200 MB） |
| GC | 无 GC，无暂停，内存确定 | 并发标记清除；暂停亚毫秒，分配密集路径约 10–30% CPU 开销 |
| 尾延迟（p99） | 更稳（无 GC 协助标记抖动） | 良好；突发分配时抖动略大 |
| 合成吞吐 | 同机 JSON echo 大致高 1.5–3×（benchmark 浮动大） | 远够用 |
| SQLite 驱动 | rusqlite（bundled 原生 C SQLite，快） | mattn cgo = 原生 C SQLite（快）；modernc 纯 Go 约慢 1.5–2× |
| 数据竞争 | 编译期 `Send`/`Sync` 排除数据竞争 | 运行时 `-race` 检测；可能带病上线 |
| 阻塞调用 | 须 `spawn_blocking`/专用线程，误用会堵 executor | 天然阻塞友好，代码直白 |

Echo 服务端的并发结构在两种语言里一一对应：每连接一个读取任务/goroutine + 一个写任务（有界 mpsc/chan 缓冲，慢连接背压/断开）；在线表 `HashMap<UserId, Sender>` 加锁或 `dashmap`/`sync.Map`；SQLite 单写者（mutex 或专用 writer task + WAL）。**本规模（≤ 1k 并发连接、百级 msg/s）两者都不会成为瓶颈**（瓶颈是 SQLite 单写者与网络 I/O，CPU 占用都 < 10%）；差异在单机大连接量时显现：1 万连接 Rust 约省一半内存且尾延迟更稳，10 万+ 则两者都需要网关分层/总线/分片，语言退居其次。

**结论：维持 Rust。** 决定性理由不是性能（本规模两者都远超需求），而是：

1. Rust 已是必选项——客户端 E2EE 库 `echo-crypto` 必须用 Rust（vodozemac），选 Rust 服务端不增加工具链；选 Go 则多一个 Go 工具链。
2. 同一 workspace 让 `echo-protocol` DTO、服务端、以及「两客户端经真 server 互发密文」的端到端安全测试共享同一套类型与一次 `cargo test`，口径不分叉。
3. 内存/启动指标（≤ 20 MB 空闲）Rust 更稳。

**改选 Go 的触发条件**：维护者明显更熟 Go，或 M1 实测 Rust 交付效率拖慢计划。改 Go 的影响面仅限 `crates/echo-server`（换 Go module + DTO 镜像 + 沿用 golden fixtures）；协议语义、`echo-crypto`、Swift 客户端不受影响；RSS 目标放宽到 ≤ 30 MB。

**其他备选均不优**：

- Node/TypeScript（Fastify + ws）：开发最快、可沿用 Express 经验，但 RSS 50–80 MB、需 Node/Bun 运行时，且客户端已弃 Node 栈 → 多一个工具链且内存指标变差。
- Elixir/Phoenix Channels：IM 领域并发之王（BEAM），但基线内存 ~80–150 MB、运维与人才成本高，本规模属过杀。
- Swift/Vapor：与客户端同语言，但 Linux 部署生态薄、二进制大，且仍离不开 Rust 加密 crate → 不优。
- Java/Netty、C++、Zig：JVM 内存高 / 生态与安全不匹配 → 不选。

## 3. 总体架构

```
┌─────────────────────── Echo.app (macOS, Swift 6 / SwiftUI) ───────────────────────┐
│  UI 层 (SwiftUI)          Stores (@Observable)         Services                     │
│  Sidebar / Chat / ───►   AppState / MessageStore ←──►  WSClient (URLSessionWebSocket)
│  Contacts / Settings      ConversationStore            APIClient (REST)
│  DesignSystem (HIG)       ContactStore / Settings      CryptoService ──► echo-crypto.xcframework (UniFFI)
│                                                        Storage (GRDB + CryptoKit + Keychain)
│                                                        SidecarManager (拉起内嵌 echo-server)
└───────────────────────────────────────────┬───────────────────────────────────────┘
               JSON-over-WS (/ws) + REST (/api/auth, /api/files) │ wss(远程) / ws(本机回环)
┌───────────────────────────────────────────▼───────────────────────────────────────┐
│  echo-server (Rust, axum + tokio + rusqlite)                                       │
│  routes: /api/health /api/auth/* /api/files*   ws: /ws（首帧 auth）                │
│  SQLite WAL：users/tokens/one_time_keys/contacts/blocks/messages/files              │
│  只存密文 envelope；看不到消息内容、附件明文、文件名                                │
└────────────────────────────────────────────────────────────────────────────────────┘
共享 crate：echo-protocol（帧 DTO/校验）· echo-crypto（vodozemac + UniFFI）· echo-server
双端共享测试夹具：protocol/fixtures/*.json
```

**仓库布局（目标）**

```
Cargo.toml               # Rust workspace
crates/echo-protocol/    # WS/REST 协议 DTO + 校验（serde）
crates/echo-crypto/      # vodozemac 封装 + UniFFI 绑定（uniffi-bindgen）
crates/echo-server/      # axum 服务端二进制
apps/macos/              # Echo.xcodeproj（SwiftUI，SwiftPM 依赖 GRDB）
protocol/fixtures/       # 双端 golden JSON 测试夹具
scripts/                 # build-crypto-xcframework.sh、dev-server.sh、release.sh
docs/superpowers/        # 本 spec、实施计划、性能/安全验收记录
```

## 4. 端到端加密（E2EE）安全设计

### 4.1 威胁模型与承诺

- 服务端按「诚实但好奇」对待：**内容（文本、附件、文件名、MIME）全程密文**；服务端只见路由元数据（谁→谁、时间、密文长度）。
- 不隐藏：通信关系与时间/大小元数据（不实现 sealed sender；P2 可选分桶填充降低长度泄露）。
- 单设备身份：一个账号绑定一台设备的 Olm 身份；重装/换机后旧会话不可解（已知限制，写入 README 与产品内提示；密钥备份为 P2）。
- 本地：磁盘无明文消息（SQLite 字段级 AES-GCM + Keychain 主密钥）。

### 4.2 密钥体系（Olm / vodozemac）

- **Account（每设备）**：Ed25519 身份签名密钥 + Curve25519 身份 DH 密钥 + 一批一次性密钥（OTK，默认 50 个，用至 <10 自动补充）。
- **发布**：登录后 `keys.publish {identity_key, signing_key, one_time_keys[]}`；服务端按用户存储，OTK 单次消费。
- **会话建立（首条消息）**：A 调 `keys.fetch B`（取 B 的 identity_key + 一个 OTK）→ `create_outbound_session` → 首条为 PreKey 消息；B 收到后 `create_inbound_session` 建立同一会话，之后走普通 Olm 消息（Double Ratchet）。
- **会话状态**：`olm_sessions(peer_id → 序列化 session)`；每次收发后更新并原子落盘。对方身份密钥 TOFU 绑定；密钥变更 → 标红告警并提示重建会话。
- **安全码**：联系资料页展示双方身份密钥指纹（排序拼接 → SHA-256 → 分组成数字），供带外核对（防 MITM）。

### 4.3 消息载荷格式（加密体内 JSON）

```json
{"v":1,"kind":"text","text":"…","sent_at":"2026-12-28T10:00:00Z"}
{"v":1,"kind":"image","file":{"id":"…","key":"base64(32B)","nonce":"base64(12B)","name":"a.png","mime":"image/png","size":12345,"w":800,"h":600}}
{"v":1,"kind":"file","file":{"id":"…","key":"…","nonce":"…","name":"合同.pdf","mime":"application/pdf","size":…}}
```

服务端只看到 `envelope`（base64 Olm 密文）与 `envelope_kind`（`prekey`|`olm`）。

### 4.4 附件

- 发送端：随机 32B 文件密钥 + 12B nonce → AES-256-GCM 加密（CryptoKit `AES.GCM`）→ `POST /api/files` 上传密文 → 得 `file_id` → `{file_id,key,nonce,name,mime,size}` 放入 E2EE 消息体。
- 接收端：下载密文 → 解密 → 本地缓存（落盘为密文，或受 Keychain 密钥保护）。
- 下载鉴权：Bearer + 知道 `file_id`（不可猜测 UUID，能力型授权）；无密钥则下载到的只是密文。单文件上限 25 MB，`Content-Type: application/octet-stream`。

### 4.5 本地存储（Swift）

- GRDB SQLite：`messages.body_enc`、`olm_account.pickle_enc`、`olm_sessions.pickle_enc`、附件密钥字段一律 AES-256-GCM 加密（随机 12B nonce 前缀）。
- 主密钥：首次启动生成 32B 随机 `local_db_key`，存 **macOS Keychain**（`kSecClassGenericPassword`），不落 UserDefaults。若 Keychain 在 ad-hoc 签名下不可用，回退为加密文件（0600）保存主密钥。
- 数据库位于 `~/Library/Application Support/Echo/echo.sqlite`；目录 700、文件 600。
- 本地搜索（P1）：解密后内存检索最近 N 条，不建明文全文索引。

### 4.6 账号认证与传输

- 注册/登录：`username + password`（Argon2id 哈希）；成功返回随机 256-bit `token`，服务端只存 `SHA-256(token)`。
- WS：连接 `/ws` 后首帧 `auth {token}`（token 不进 URL/日志）；未认证连接只能发 `auth`。
- 远程模式必须 `wss://`（TLS 终止于反向代理或 axum-rustls）；本地回环 `ws://127.0.0.1`。
- 限流：登录/注册按 IP+账号滑窗（如 10 次/分钟）；WS 单连接消息速率上限。
- 分发：不启用 App Sandbox（需拉起内嵌服务端子进程）；Developer ID 签名 + 公证（需 Apple Developer 账号，$99/年）；开发期 ad-hoc 签名自用。

### 4.7 安全验收（自动化断言）

- 端到端集成测试：两客户端经 `echo-server` 交换消息；断言服务端 SQLite 文件、WAL、`files/` 目录中**不出现**明文标记串。
- 篡改测试：翻转密文 1 bit → 解密必须失败。
- 乱序/重复投递：Double Ratchet 可解（skipped keys 上限内）；重复消息按 `client_msg_id` 幂等。
- 密钥不出端：Swift 侧不写日志、不进崩溃报告（日志过滤）。

## 5. 线协议（`echo-protocol`）

### 5.1 帧格式

- C→S：`{"id":"<req>","type":"<command>","data":{...}}`
- S→C 应答：`{"type":"reply","id":"<req>","ok":true,"data":{...}}` / `{"type":"reply","id":…,"ok":false,"error":{"code":"…","message":"…"}}`
- S→C 事件：`{"type":"event","event":"<name>","data":{...}}`
- 二进制一律 base64；单帧上限 1 MiB（附件走 REST）。

### 5.2 命令与事件（初版）

| 方向 | 名称 | 说明 |
|---|---|---|
| C→S | `auth {token}` | WS 首帧认证；应答 `{user, contacts}` |
| C→S | `keys.publish {identity_key, signing_key, one_time_keys[]}` | 发布/补充 OTK |
| C→S | `keys.fetch {user_id}` | 取对方 bundle（identity + signing + 一个 OTK，原子消费）；仅限联系人 |
| C→S | `contacts.add {user_id}` / `contacts.remove {user_id}` | 双向联系人（初版无需对方确认） |
| C→S | `contacts.list` / `users.search {query}` | 联系人列表 / 用户名精确搜索 |
| C→S | `message.send {client_msg_id, to, envelope_kind, envelope}` | 发密文；应答 `{message_id, created_at}` |
| C→S | `sync {after_id?, limit?}` | 返回 receiver=本人且 `id > after_id` 的全部消息（按 id 升序分页，默认 500）；断线/漏推自动补全 |
| C→S | `message.read {conversation_id, up_to_id}` | 已读回执：更新 receiver=本人且 id ≤ up_to_id 的 `read_at`，并转发 `message.read` 给对方（服务端不解密） |
| C→S | `typing {to, active}` | 输入状态（不落库、不转发离线） |
| C→S | `block.add/remove {user_id}`、`blocks.list` | 屏蔽 |
| C→S | `profile.update {display_name?, avatar?, signature?}` | 公开资料 |
| S→C | `message.new {message_id, from, envelope_kind, envelope, created_at}` | 新密文投递 |
| S→C | `message.read {conversation_id, up_to_id, by}` | 对方已读 |
| S→C | `typing {from, active}` | 对方输入中 |
| S→C | `presence {user_id, online}` | 在线状态 |
| S→C | `contact.added/removed` | 联系人变更 |

### 5.3 REST

| 方法 | 路径 | 说明 |
|---|---|---|
| POST | `/api/auth/register` `{username, password, display_name, avatar}` | 注册并登录 |
| POST | `/api/auth/login` `{username, password}` | 登录 |
| POST | `/api/auth/logout` | 吊销 token |
| POST | `/api/files`（Bearer，body=密文字节） | 上传密文 → `{id, size}` |
| GET | `/api/files/{id}`（Bearer）→ 密文字节 | 下载密文 |
| GET | `/api/health` | 存活探针 |

### 5.4 错误码

`AUTH_INVALID`、`AUTH_REQUIRED`、`USER_NOT_FOUND`、`USER_EXISTS`、`NOT_CONTACT`、`BLOCKED`、`KEY_NOT_FOUND`、`OTK_EXHAUSTED`、`RATE_LIMITED`、`PAYLOAD_TOO_LARGE`、`BAD_REQUEST`、`INTERNAL`。

### 5.5 双端一致性

`protocol/fixtures/*.json`（每类帧一份）由 Rust `cargo test` 与 Swift XCTest 同时解码断言；改协议必须同时改夹具。

## 6. 服务端设计（`crates/echo-server`）

- 模块：`main.rs`（配置/启动）、`state.rs`（`AppState { db, online: HashMap<UserId, ConnId> }`）、`http.rs`（REST + health）、`ws.rs`（升级、鉴权、命令分发、事件推送）、`db.rs`（schema + 查询）、`auth.rs`（Argon2id、token）。
- SQLite（WAL、`busy_timeout`）schema：

```sql
users(id TEXT PK, username TEXT UNIQUE NOT NULL, password_hash TEXT NOT NULL,
      display_name TEXT, avatar TEXT, signature TEXT,
      identity_key TEXT, signing_key TEXT, created_at INTEGER NOT NULL);
tokens(token_hash TEXT PK, user_id TEXT NOT NULL, expires_at INTEGER NOT NULL);
one_time_keys(user_id TEXT NOT NULL, key TEXT NOT NULL, used INTEGER DEFAULT 0, PK(user_id, key));
contacts(user_id TEXT, contact_id TEXT, created_at INTEGER, PK(user_id, contact_id));
blocks(user_id TEXT, blocked_id TEXT, PK(user_id, blocked_id));
messages(id INTEGER PK AUTOINCREMENT, client_msg_id TEXT NOT NULL, conversation_id TEXT NOT NULL,
         sender_id TEXT NOT NULL, receiver_id TEXT NOT NULL, envelope_kind TEXT NOT NULL,
         envelope TEXT NOT NULL, created_at INTEGER NOT NULL, read_at INTEGER,
         UNIQUE(sender_id, client_msg_id));
files(id TEXT PK, owner_id TEXT NOT NULL, size INTEGER NOT NULL, created_at INTEGER NOT NULL);
```

- 投递语义：先落库后投递；在线直接推 `message.new`；离线留库由 `sync` 游标补拉；重复 `client_msg_id` 幂等返回原 `message_id`。
- 配置：`ECHO_BIND`（默认 `127.0.0.1:4000`）、`ECHO_DATA_DIR`（默认 `./data`）、`ECHO_TOKEN_TTL_DAYS`（默认 30）。
- 并发：单 SQLite 连接置于互斥锁后（目标规模 < 100 并发连接足够）；M6 若压测不达标再换 r2d2 池。
- 部署：单静态二进制 + 数据目录；反代 Caddy/Nginx 提供 TLS；RSS 目标 ≤ 20 MB 空闲。

## 7. 客户端设计（`apps/macos`，SwiftUI）

### 7.1 工程结构

```
apps/macos/
├─ Echo.xcodeproj（Swift 6，部署目标 macOS 15+；本机 27 自适应系统最新外观）
├─ Echo/
│  ├─ App/           EchoApp.swift（WindowGroup + Settings scene + Commands）
│  ├─ DesignSystem/  Tokens.swift（语义色/字号/间距/圆角）、Materials.swift、通用组件（Button/Switch/Segmented/SearchField/ListRow/Menu/Badge/Tooltip…）
│  ├─ Features/      Login、Sidebar、Chat、Contacts、Profile、Settings、Files
│  ├─ Stores/        AppState、SessionStore、ConversationStore、MessageStore、ContactStore、SettingsStore（@Observable @MainActor）
│  ├─ Services/      WSClient、APIClient、CryptoService、StorageService(GRDB)、KeychainService、Notifier、SidecarManager
│  └─ Resources/     Assets（AppIcon、内嵌 echo-server 二进制）
├─ EchoTests/        Swift Testing 单测 + 集成测试
└─ EchoUITests/      冒烟 UI 测试
```

### 7.2 Apple design 规范

- **窗口**：默认 1120×760、最小 900×600；隐藏标题栏 + 统一工具栏（`.windowStyle(.hiddenTitleBar)` + `.toolbar`）；侧栏用系统 vibrancy 材质（`NavigationSplitView` 侧栏默认材质，必要处 `NSVisualEffectView` 桥接）；红绿灯遵守系统位置；窗口状态恢复。
- **侧栏（约 260–280 pt）**：顶部 traffic lights 安全区 → 搜索框（`.searchable`）→ 分段控制「会话 / 联系人 / 文件」→ 列表（行高 60–64 pt、系统 accent 选中态、未读 badge、最近消息单行 + 相对时间；「文件」页聚合本地会话附件，P1 起有内容）→ 底部用户行（头像、昵称、状态、更多菜单：设置/切换账号/退出）。
- **会话视图**：工具栏（联系人名 + 在线状态 + 操作：查看资料/搜索/更多）；Messages 风格气泡（自己 accent 蓝渐变白字、对方 gray 填充；圆角 18、组内 2 pt 间距；时间 11 pt secondary）；系统消息居中 11 pt tertiary；图片/文件卡片；底部输入区（多行自适应 `NSTextView` 桥接：Enter 发送、Shift+Enter 换行、输入法合成期间不发送；附件按钮、表情按钮（系统字符查看器 + 常用表情面板）、发送按钮）；拖拽文件到窗口即发送。
- **字体**：系统字体（SF Pro / PingFang SC 自动回退），基准 13 pt；标题 15/17/22 pt；caption 11 pt；时间与未读数字 `.monospacedDigit()`。
- **颜色**：全部语义 token（label / secondaryLabel / tertiaryLabel / separator / windowBackground / controlBackground / accentColor），自动深浅色；`设置 → 外观` 可覆写（跟随系统/浅色/深色 → `NSApp.appearance`）。
- **控件**：系统原生（Toggle、Picker 分段、`.borderedProminent`/`.bordered`/`.plain` 按钮）；对话框用 `.sheet` / `.alert`；右键 `.contextMenu`；提示 `.help()`。
- **设置**：独立 `Settings` scene（⌘,），`Form(.grouped)` 分组卡风格；页面：账户与资料 / 外观 / 通知 / 隐私与屏蔽 / 服务器连接（本地或远程 URL）/ 关于。
- **菜单栏**：Echo（关于、设置、退出）；会话（新建会话 ⌘N、新建联系人 ⇧⌘N）；显示（搜索 ⌘F、切换外观）；窗口/帮助。快捷键：⌘1/2/3 切换 会话/联系人/文件。
- **通知**：`UserNotifications` 本地通知（窗口非激活时）；默认不显示正文预览（设置可开）。
- **无障碍**：系统语义标签、`.accessibilityLabel`、键盘可达（Tab 焦点环）。
- **动效**：系统默认过渡；尊重「减弱动态效果」。

### 7.3 状态与数据流

- Stores 为 `@MainActor @Observable`；Services 用 `actor`/后台队列（DB、加密、文件 IO 不占主线程）。
- 启动：`SidecarManager`（本地模式探测 `127.0.0.1:4000/api/health` → 未运行则拉起内嵌 `echo-server`，数据目录 `~/Library/Application Support/Echo/server-data`）→ 读 Keychain token → 有则连 WS 并 `auth` + `sync`；无则显示登录。
- 连接状态机：`disconnected → connecting → authenticating → synced → reconnecting`；UI 顶部状态条（离线/重连中）；指数退避 1s→2s→4s…最长 30s。
- 发送：乐观写本地库（status=pending）→ CryptoService 加密 → WS `message.send` → reply 后更新 server id/时间/status=sent；失败标 failed 可重试（同 `client_msg_id` 幂等）。
- 接收：WS `message.new` → prekey 走 inbound 会话 → 解密入库 → 更新会话列表/未读 → 当前会话可见则 `message.read`。
- 离线队列：pending 消息重连后按序重发；`sync` 以本地最大 server id 为游标补拉。
- 未读数：本地库计算（status 未读），不依赖服务端。

### 7.4 CryptoService（echo-crypto FFI）

- `scripts/build-crypto-xcframework.sh`：`cargo build -p echo-crypto --release --target aarch64-apple-darwin` + `uniffi-bindgen generate --language swift` → 生成 Swift 绑定 + 静态库 xcframework 并加入工程（初版仅 arm64；通用二进制后续追加 x86_64）。
- Swift 与 Rust 之间只传序列化状态字符串（Account / Session pickle）与密文/明文；Swift 不实现密码学原语。
- 会话状态与 Account pickle 由 Swift 加密后落 GRDB。

### 7.5 本地存储（GRDB）

- 表：`conversations`、`messages`、`contacts`、`olm_sessions`、`settings`。
- `DatabaseQueue` 单写；敏感列 AES-GCM（CryptoKit，随机 nonce 前缀）加密；附件缓存文件为密文或受 Keychain 密钥保护。

## 8. 性能目标与测量

| 指标 | 目标 | 测量方法 |
|---|---|---|
| 冷启动 → 可交互 | ≤ 0.6 s（目标）/ ≤ 1.0 s（硬线） | Instruments App Launch / signpost |
| 空闲内存（仅侧栏） | ≤ 80 MB phys_footprint | `/usr/bin/footprint Echo.app` |
| 1 万条消息会话内存 | ≤ 180 MB | footprint + Instruments |
| 列表滚动 | 无 > 16 ms 卡顿（hitch ratio < 1%） | Instruments Animation Hitches |
| 发送→回显往返（本机） | ≤ 50 ms p95 | 自动化计时日志 |
| 加解密单条 | ≤ 5 ms | XCTest measure |
| echo-server RSS（空闲 / 100 并发连接） | ≤ 20 MB / ≤ 40 MB | `ps -o rss` |
| 安装包（dmg） | ≤ 25 MB | 打包脚本输出 |

## 9. 测试与质量门禁

- **Rust**：`cargo test`、`cargo clippy --all-targets -- -D warnings`、`cargo fmt --check`；单测覆盖协议校验、db 查询、auth、ws 命令；集成测试（临时端口起 server，两 `echo-crypto` 客户端完成握手/收发/乱序/篡改/离线 sync/幂等）；安全断言（DB/文件无明文标记）。
- **Swift**：Swift Testing 单测（Stores、Codable 夹具、CryptoService 回环、StorageService 加密列）；XCTest 集成（对本地临时 echo-server：登录→发消息→收消息）；XCUITest 冒烟（启动→登录→发消息）。
- **CI**（GitHub Actions macOS runner）：Rust job（fmt/clippy/test）+ Swift job（xcodebuild build/test）+ 夹具一致性 job；PR 全绿方可合入。
- **安全评审清单**：`docs/security-checklist.md`，M6 逐项签核。

## 10. 交付里程碑（1 人 + AI 结对，约 14–16 人日）

| 阶段 | 内容 | 验收 |
|---|---|---|
| M0 脚手架（1d） | 安装 rustup（`rust-toolchain.toml` 锁 stable）；cargo workspace 三 crate 空壳 + `apps/macos` Xcode 工程；CI 骨架；Swift↔Rust FFI hello | 双端 CI 跑通；app 起窗 |
| M1 协议+服务端（2.5d） | `echo-protocol` 全量 DTO + fixtures；echo-server：auth/keys/contacts/messages/files/ws/presence/sync；单测+集成 | `cargo test` 全绿；手工 WS 走通全流程 |
| M2 加密核心（1.5d） | `echo-crypto`（vodozemac 封装 + UniFFI）；xcframework 构建脚本；回环/篡改/乱序测试 | `cargo test`；Swift CryptoService 回环测试通过 |
| M3 Swift 服务层（2.5d） | WSClient/APIClient/CryptoService/StorageService/Keychain/SidecarManager/状态机/离线队列 | XCTest 集成：两账号加密对话通过（无 UI） |
| M4 Apple UI（4d） | 设计系统 + 登录/侧栏/会话/气泡/输入/联系人/资料/设置/深浅色/菜单/快捷键/通知 | 手工验收清单 + XCUITest 冒烟 + 截图评审 |
| M5 P1 功能（2.5d） | 加密图片/文件（上传/下载/预览）、安全码、本地搜索、草稿、屏蔽、Dock 角标、拖拽发送 | 对应单测/集成测试 |
| M6 性能+发布（1.5d） | 基准实测 vs 第 8 节；打包 dmg/图标/版本信息；README 重写（架构/安全/构建）；删旧 `packages/`；安全清单签核 | 性能表全绿；CI 绿；PR 合入 |

> 若时间紧：M5 的本地搜索、拖拽发送、Dock 角标可降级到 P2。

## 11. 风险与缓解

| 风险 | 概率/影响 | 缓解 |
|---|---|---|
| rustup 未安装且受网络影响 | 低/中 | M0 第一时间安装；`rust-toolchain.toml` 固定 stable |
| UniFFI + xcframework 构建链摩擦 | 中/中 | M0 先做 FFI hello 打通；备选：手写 C ABI 导出少量函数 |
| SwiftUI 万级消息列表性能 | 中/中 | 分页加载（50/页）+ LazyVStack + 稳定 id；不达标退 `NSTableView`（NSViewRepresentable） |
| 公证/签名无 Apple Developer 账号 | 高/低 | 开发期 ad-hoc 签名自用；文档写明分发需 Developer ID + 公证步骤 |
| Keychain 在 ad-hoc 签名下偶发不可用 | 低/中 | KeychainService 失败回退加密文件（0600）保存主密钥，仍不落明文 |
| 本地 sidecar 端口冲突/僵尸进程 | 中/低 | 启动先探活复用；退出优雅终止子进程；端口可配置 |
| 协议两端漂移 | 中/中 | 共享 fixtures 双端测试 + CI 门禁 |
| 范围膨胀（群聊/多设备/通话） | 中/中 | P2 明确不做，评审拦截新需求 |

## 12. 范围边界

- **P0（必做）**：账号注册/登录（Argon2id + token）；联系人搜索/添加/列表；1:1 E2EE 文本消息（会话建立、发送 ack、乐观 UI、失败重试、已读/未读、输入状态、在线状态、离线同步、断线重连）；本地加密存储；Apple 原生 UI 全量主界面 + 深浅色 + 设置 + 菜单/快捷键；系统通知；本地内嵌服务端 + 远程服务器两种连接模式。
- **P1**：加密图片/文件附件；安全码与身份变更告警；本地搜索；草稿；屏蔽/解除；Dock 角标；拖拽发送；OTK 自动补充。
- **P2（明确不做）**：群聊（需 MLS/Megolm）、多设备同步、消息撤回/编辑、语音/视频通话、密钥备份恢复、sealed sender、远程推送、Windows/Linux（届时走 Tauri 分支）、密码找回。
- **清理**：删除旧 `packages/`（React/Express/shadcn）、Storybook、hygen、gh-pages 部署；README 重写。

## 13. 本 spec 采用的假设（评审时确认）

1. 客户端选定**原生 Swift（仅 macOS）**——依据「只开发 macOS 客户端」的取向与 Apple design / 低内存 / 快启动的硬约束；若需跨平台请评审时提出，改走 Tauri 分支（服务端/协议/E2EE 不变）。
2. 账号体系为 username + password（沿用 origin/master 的 Echo 账号密码登录）；不做邮箱验证/找回密码。
3. 单设备身份（无多设备/密钥备份），作为已知限制写入 README 与产品内提示。
4. 产品名沿用 Echo（回音）；Bundle ID 暂定 `com.echo.app`（发布前如需以公司域名为准，统一替换，不影响架构）。
5. 本地内嵌服务端用于本机演示/开发；生产为独立部署的 echo-server + wss。
6. 服务端语言维持 Rust（与 Go 的对比及改选条件见 2.3）。
