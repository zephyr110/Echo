# Echo M6 性能与验收记录

- 日期：2026-12-28
- 代码基线：`7687083`（代码审查修复后；性能数据在 `a6e3479` 上采集，其后仅新增 CI runner 调整、登录/注册限流、dmg 打包与代码审查修复，不影响已测项口径）
- 结论：9 项指标中 6 项达标；热启动达标而首启超硬线（见口径备注）；1 万条消息会话内存与列表滚动卡顿**未测**，不作达标声明（spec §10 M6 的「性能表全绿」未完全满足）
- 测量机器：Apple M5 / 24 GB / macOS 27.2.1 (26B131) / Xcode 27.3 / rustc 1.101.0 / Swift 6.4.4
- 对照：`docs/superpowers/specs/2026-12-28-echo-macos-desktop-im-design.md` §8（性能目标）、§9（质量门禁）、§10（M6）

## 1. 性能目标对照（§8）

| 指标 | 目标 | 实测 | 结论 |
|---|---|---|---|
| 冷启动 → 可交互 | ≤ 0.6 s 目标 / ≤ 1.0 s 硬线 | `open dist/Echo.app` 到内嵌 echo-server `/api/health` 首次 200：**1.373 s / 0.217 s / 0.194 s**（3 次；第 1 次为重打包后首次启动，系统文件缓存冷） | 热启动 0.19–0.22 s 达标；首启 1.37 s 超硬线（口径见下） |
| 空闲内存（仅侧栏） | ≤ 80 MB phys_footprint | EchoApp **31.0 MB**（run2/3；首启 39.0 MB）；sidecar 1.9–2.0 MB | ✅ |
| 1 万条消息会话内存 | ≤ 180 MB | 未测 | ⚠️ 未测 |
| 列表滚动 | 无 > 16 ms 卡顿（hitch ratio < 1%） | 未测 | ⚠️ 未测 |
| 发送 → 回显往返（本机） | ≤ 50 ms p95 | **p50 2.60 ms / p95 6.51 ms / max 10.49 ms**（n=48，mean 3.13 ms） | ✅ |
| 加解密单条 | ≤ 5 ms | encrypt **p95 0.061 ms**（mean 0.040，max 0.074）；decrypt **p95 0.023 ms**（mean 0.021，max 0.024），n=2000 | ✅ |
| echo-server RSS 空闲 | ≤ 20 MB | **4.9 MB** | ✅ |
| echo-server RSS 100 并发连接 | ≤ 40 MB | **37.8 MB**（100 个独立账号各 1 条已认证 WS 连接） | ✅ |
| 安装包 | ≤ 25 MB（dmg） | **3.6 MB** `dist/Echo.dmg`（内含 8.9 MB `dist/Echo.app`） | ✅ |

### 测量口径与备注

- **冷启动**：`open dist/Echo.app` 后每 10 ms 轮询 `http://127.0.0.1:4000/api/health`，首次返回 200 即计时结束。该口径是「应用进程已启动并拉起内嵌 sidecar 就绪」，不是 Instruments App Launch 对首帧可点击的精确测量；未引入 Instruments signpost。退出统一用 AppleScript quit，3 次均优雅退出、sidecar 随之结束。
- **空闲内存**：`/usr/bin/footprint -p <pid>` 的 `phys_footprint`，启动 3 s 后采样。EchoApp 首次 39.0 MB，后两次均为 31.0 MB。
- **发送 → 回显往返**：临时 XCTest（测完即删，未入库）在 release 构建的 EchoKit 客户端 + release `echo-server` 上跑：`alice.sendText` 发出后 0.5 ms 轮询，直到 `bob` 侧解密落库并把消息更新到 `@Observable` 状态（含一次 Olm 加密、服务端落库转发、一次解密与本地加密入库）。受单连接 30 条/10 秒限流约束，分两批各 24 条，批间等待 11 s 不计入计时；测量含 0.5 ms 轮询粒度。
- **加解密单条**：临时 `cargo run --release -p echo-crypto --example bench_crypto`（测完即删，未入库），走 `echo_crypto::dispatch` 的完整 JSON 调用路径，含会话 pickle 序列化/反序列化；2000 条连续加密再顺序解密。
- **echo-server RSS**：`ps -o rss=`（KB → MB）。空闲指 release `echo-server` 无连接、无数据；并发指同一进程上 100 个独立账号通过标准库手写的 WS 客户端完成 `auth` 后各持一条连接，1 s 后采样。达线但余量仅 2.2 MB，真实负载（群发事件、附件等）需另行压测。
- **安装包**：`du -sh dist/Echo.dmg` 3.6 MB（UDZO），`hdiutil verify` CRC 校验通过；挂载后含 `Echo.app`（8.9 MB，含 AppIcon.icns 211 KB 与内嵌 echo-server）与 `Applications -> /Applications` 软链，拖入即可安装；使用 ad-hoc 签名。

## 2. 未测项说明

- **1 万条消息会话内存**：需先预置 1 万条消息数据与 Instruments 会话，本轮未做。
- **列表滚动卡顿**：SwiftPM 工程无 XCUITest 目标，Instruments Animation Hitches 需人工在 GUI 会话中采集，本轮未做。

两项都应在后续发布前用 Instruments 补测，本记录不作达标声明。

## 3. 测试与质量门禁（§9）

| 项目 | 结果 |
|---|---|
| `cargo fmt --check` | 干净 |
| `cargo clippy --workspace --all-targets -- -D warnings` | 零告警 |
| `cargo test --workspace` | **33 通过**：echo-crypto 9、echo-protocol 4、echo-server 单元 1（`SlidingWindow`）+ 集成 19（server_test 18 + e2e_encrypted 1） |
| `swift test`（apps/macos） | **38 通过** |
| CI（`.github/workflows/ci.yml`） | rust job（`ubuntu-latest`）：`rustup show`（按 `rust-toolchain.toml` 装 stable + rustfmt/clippy）/ fmt --check / clippy -D warnings / cargo test；swift job（`macos-15`）：`rustup show` / xcframework 构建 / cargo build echo-server / swift build / swift test / `build-app.sh` / `codesign --verify --strict dist/Echo.app` / `hdiutil verify dist/Echo.dmg`；push 仅 `master`，PR 走 `pull_request`（消除同分支双跑）。rust job 从 macOS arm64 runner 移回 Linux：后者容量紧张会排队 15 分钟后取消（steps=0）。PR #9 run [52261780241](https://github.com/zephyr110/Echo/actions/runs/52261780241)（提交 `4294bb7`）：rust ✅（1m1s）、swift ✅（1m32s） |
| 安全评审清单（`docs/security-checklist.md`） | 已签核；4 项回退/限制与 1 项部署注意（反向代理后 IP 限流）已列明 |

## 4. 与规格的偏差

- **加密 FFI**：用手写 C ABI（`echo_crypto_call` / `echo_crypto_free`，JSON 载荷）替代 UniFFI；xcframework 由 `scripts/build-crypto-xcframework.sh` 按宿主架构生成。
- **本地数据库**：用系统 `SQLite3` C API 替代 GRDB；`drafts` 以 `text_enc` 加密列存储，`messages` 增加 `envelope` / `envelope_kind` 列保存出站密文信封。
- **载荷格式**：加密体内为 `{kind, text?, file?}`，无 `v` 与 `sent_at` 字段；附件引用字段为 `id`（32 位十六进制）。
- **安全码**：用 SHA-512 分组（排序拼接 → 逐组加组序号做 SHA-512 → 取前 5 字节模 100000），非 spec 所写 SHA-256。
- **同步与重发**：`sync` 用独立游标 `settings.sync_cursor`（仅入站消息推进），非「本地最大 server id」；出站消息加密后持久化信封，重发原样复用（同 `client_msg_id` 幂等）。
- **会话生命周期**：登出清空本机消息/联系人/会话/草稿/游标但保留加密身份（重登安全码不变）；同数据目录换账号登录整库清空并生成新身份。
- **Sidecar 数据目录**：`~/Library/Application Support/Echo/server`（spec 写 `Echo/server-data`）；客户端数据目录为 `~/Library/Application Support/Echo`。
- **上传配额**：无 per-user 上传配额，仅单文件 25 MB 上限。
- **UI 测试**：SwiftPM 工程无 Xcode 工程与 XCUITest 冒烟，交互验证以 Swift Testing/XCTest 集成测试 + 手工验收为准。
- **打包**：交付 `dist/Echo.app` 与 `dist/Echo.dmg`（`scripts/build-app.sh`）；签名是 ad-hoc，无 Developer ID 与公证（需 Apple 账号）。
- **图标**：由 `scripts/make-icon.swift` 程序化绘制（蓝色渐变圆角方块 + 白色双气泡 SF Symbol），`build-app.sh` 经 `iconutil` 打包 `AppIcon.icns`。
