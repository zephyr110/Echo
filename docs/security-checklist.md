# Echo 安全评审清单（M6 签核）

- 签核日期：2026-12-28
- 对照规格：`docs/superpowers/specs/2026-12-28-echo-macos-desktop-im-design.md` §4（端到端加密安全设计）、§4.7（自动化断言）
- 验证基线：提交 `7687083`（`cargo test --workspace` 33 项通过，`swift test` 38 项通过，`cargo fmt --check` 与 `cargo clippy --workspace --all-targets -- -D warnings` 干净）
- 结论：**P0 安全承诺均有自动化断言支撑并通过**；仍有分发签名、元数据可见、主密钥回退与单设备身份 4 项已写明的限制/回退，以及 1 项反向代理下的 IP 限流部署注意（见文末「遗留缺口与已知限制」）。

## 1. 服务端零明文（§4.1、§4.7）

- [x] 文本消息经 `echo-server` 中转后，服务端 SQLite、WAL、`files/` 目录不含明文标记
  - `crates/echo-server/tests/e2e_encrypted.rs::encrypted_conversation_keeps_server_blind`：真实起服、两 `echo-crypto` 客户端握手收发，递归扫描数据目录断言无明文。
  - `apps/macos/Tests/EchoKitTests/IntegrationTests.swift::testEncryptedConversationThroughLocalServer`：Swift 客户端整链路收发后可读服务器数据目录断言无明文标记。
- [x] 附件密文上传：服务端数据目录、本地附件缓存均不含附件明文
  - `apps/macos/Tests/EchoKitTests/M5IntegrationTests.swift::testEncryptedAttachmentRoundTrip`：读取服务器数据目录与 `dataDir/attachments/<fileId>` 断言均不含 `ATTACHMENT-PLAINTEXT-MARKER-88dd`，且二次解密结果与原文一致。
- [x] 附件本地缓存落盘为密文（本地主密钥 AES-256-GCM 封装），文件权限 0600、目录 0700
  - 实现：`apps/macos/Sources/EchoKit/ChatEngine.swift` `cacheAttachment` / `cachedAttachment`；`isCacheableFileId` 仅接受 32 位十六进制 id，阻止路径穿越；`attachmentData(for:)` 在下载前校验 file_id 格式与 32 字节文件密钥。
- [x] 元数据范围明确：服务端可见通信双方、时间、密文长度；不隐藏（spec §4.1 明示，不做 sealed sender）。

## 2. 密钥体系与会话（§4.2）

- [x] 身份与一次性密钥由 vodozemac 生成并持久化：`crates/echo-crypto/tests/crypto_test.rs::generate_account_roundtrips_through_pickle`、`generate_one_time_keys_marks_published_and_is_idempotent`。
- [x] 服务端 OTK 单次消费：`crates/echo-server/tests/server_test.rs::keys_publish_and_fetch_consumes_otks`、`keys_fetch_requires_contact_and_requires_keys`（非联系人不可取包）。
- [x] 客户端 OTK 自动补充：登录/连接后服务端计数 `< 10` 即补 50 个（`ChatEngine.swift` `replenishOneTimeKeys`）。
- [x] PreKey 握手 + 双向 Double Ratchet：`full_handshake_and_bidirectional_ratchet`（Rust）、`CryptoServiceTests.swift::testHandshakeAndBidirectionalRatchet`（Swift）。
- [x] 乱序投递可解且不破坏后续会话：`out_of_order_messages_still_decrypt`。
- [x] 重复提交幂等（`client_msg_id` 唯一键）：`message_send_events_idempotency_read_and_sync`。
- [x] 安全码（双方身份密钥指纹：排序拼接后逐组 SHA-512，取摘要前 5 字节模 100000）对称且格式固定（12 组 5 位数字）：`safety_number_is_symmetric_and_well_formed`、`CryptoServiceTests.swift::testSafetyNumberSymmetricAndFormatted`、`M5IntegrationTests.swift::testSafetyNumberSymmetryAndBlocking`、`P1Tests.swift::testSafetyNumberNeedsPeerIdentityKey`。
- [x] TOFU 身份变更告警：`ChatEngine.swift` `fetchBundle` 比对已存身份密钥，变更时写入 `identityWarnings` 并由 `ChatView.swift` 横幅展示，同时丢弃旧会话。

## 3. 消息与附件载荷（§4.3、§4.4）

- [x] 加密体内载荷结构 `{kind, text?, file?}`（无版本字段；`protocol/fixtures/payload_*.json`）：`FixturesTests.swift::testDecodePayloadFixtures`、`CipherTests.swift`。
- [x] 附件每文件随机 32B 密钥 + 12B nonce，AES-256-GCM，引用字段 `{id,key,nonce,name,mime,size,w?,h?}`：`ChatEngine.swift` `sendAttachment`；`CipherTests.swift::testSealOpenRoundTrip` / `testTamperedCiphertextFails` / `testWrongKeyFails` / `testInvalidKeyLengthThrows`。
- [x] 单文件 25 MB 上限（服务端 `http.rs` `MAX_FILE_BYTES = 25 MiB`，客户端 `maxAttachmentBytes = 25 MiB - 28` 预留 AEAD 标签）：`P1Tests.swift::testAttachmentOverServerLimitRejected`、`server_test.rs::files_upload_download_requires_auth`（未带 Bearer 拒绝）。
- [x] 下载鉴权为 Bearer + 不可猜测 file_id；服务端仅提供密文。

## 4. 本地存储（§4.5）

- [x] 敏感列 AES-256-GCM 加密（`messages.payload_enc`、`drafts.text_enc`、`olm_account.pickle_enc`、`olm_sessions.pickle_enc`）：`DatabaseTests.swift::testAccountPickleEncryptedAtRest`、`testDraftEncryptedAtRest`（直接读 SQLite 原始字节断言不含可识别明文）；单行解密失败只降级该行为「无法解密」，不拖垮会话（`testUndecodableRowDegradesToUndecryptable`）。
- [x] 出站密文信封持久化（`messages.envelope` / `envelope_kind`，状态更新不覆盖），失败重发原样复用旧信封：`DatabaseTests.swift::testOutgoingEnvelopePersistedAcrossStatusUpdates`、`M5IntegrationTests.swift::testSafetyNumberSymmetryAndBlocking`。
- [x] 主密钥首次启动随机生成并优先存 macOS Keychain（`kSecClassGenericPassword`）；ad-hoc 签名下不启用 Keychain 或写入失败时回退 0600 文件 `dataDir/master.key`，读取出错上抛而非当作不存在（避免新建主密钥覆盖旧库）：`KeychainTests.swift::testMasterKeyIsCreatedOnceAndReused`、`testTokenRoundTripAndDelete`。
- [x] 数据目录 0700、`echo.sqlite` 0600（`ChatEngine.swift` init）。
- [x] 登出清除本机用户数据（消息、联系人、会话、草稿、同步游标）但保留加密身份，重登安全码不变；同数据目录换账号登录整库清空（含身份与设置）：`DatabaseTests.swift::testWipeClearsUserData`、`testClearUserDataKeepsIdentityAndWipesAccountTables`、`M5IntegrationTests.swift::testLogoutClearsUserDataButKeepsIdentity`、`testSwitchingAccountOnSameDataDirWipesPreviousState`。
- [x] 本地搜索在内存中以解密后明文匹配，不建明文索引：`DatabaseTests.swift::testSearchMessagesMatchesTextAndFileNames`。

## 5. 账号认证与传输（§4.6）

- [x] 密码 Argon2id 哈希（`crates/echo-server/src/auth.rs` `Argon2::default()`，即 Argon2id v19 默认参数）。
- [x] token 为 32 字节随机数的 hex，服务端仅存 `SHA-256(token)`（`auth.rs::new_token` / `token_hash`，`tokens` 表主键为 `token_hash`）。
- [x] WS 首帧必须为 `auth`，非 auth 首帧与坏 token 均被拒绝：`server_test.rs::ws_requires_auth_first_and_rejects_bad_token`。
- [x] 远程服务器强制 https（并由此推导 wss）：`ChatEngine.swift` `Config.isAllowedServerURL` 仅允许 `https://` 与回环 `http://127.0.0.1|localhost|[::1]`，否则抛出 `EngineError.insecureServerURL`；`APIClient.swift` 对 https 推导 `wss`。测试：`P1Tests.swift::testRemoteServerRequiresHTTPS`；`SettingsView.swift` 保存前校验并显示红字提示。
- [x] 登录失败限流：按用户名 60 秒窗口最多 5 次失败，超限返回 429 `RATE_LIMITED`（`http.rs` `LOGIN_MAX_FAILURES = 5` / `LOGIN_WINDOW = 60s`）。测试：`server_test.rs::login_rate_limited_after_failures`。
- [x] WS 单连接消息速率上限：10 秒窗口最多 30 条 `message.send`，超限回 `RATE_LIMITED`，不影响其他连接（`ws.rs` `MessageRate`）。测试：`server_test.rs::ws_message_rate_limited_per_connection`。
- [x] 登录/注册按 IP 与账号分别做 60 秒滑窗限流（每维最多 10 次，超限返回 429 `RATE_LIMITED`）：`state.rs` `SlidingWindow`、`http.rs` `check_auth_rate`（`AUTH_MAX_PER_WINDOW = 10` / `AUTH_WINDOW = 60s`，IP 取自连接对端地址 `ConnectInfo`）。测试：`server_test.rs::register_rate_limited_per_ip`、`state.rs::tests::sliding_window_limits_per_key_and_recovers_after_window`。

## 6. 篡改与密钥不出端（§4.7）

- [x] 翻转密文字节后解密必须失败：`tampered_envelope_fails_to_decrypt`（Rust）、`CryptoServiceTests.swift::testTamperedEnvelopeFails`（Swift）。
- [x] 客户端无日志输出：`apps/macos/Sources` 中 `print` / `NSLog` / `Logger` 检索为空；`echo-server` 仅在启动/绑定/服务错误时 `eprintln`，不记录请求、token 或密钥（`crates/echo-server/src` 无其他日志调用）。
- [x] 屏蔽后消息与输入状态不投递；被拒消息保留已加密信封，解除屏蔽后重发仍可被对方解密：`server_test.rs::typing_and_blocking`、`M5IntegrationTests.swift::testSafetyNumberSymmetryAndBlocking`。

## 遗留缺口与已知限制

1. **分发签名**：当前为 ad-hoc 签名，无 Developer ID 证书与公证（需 Apple Developer 账号，已在 README 说明）。
2. **元数据可见**：服务端可见通信关系、时间与密文长度；未实现 sealed sender 或分桶填充（spec §4.1 明确不隐藏）。
3. **主密钥回退路径**：ad-hoc 签名下 Keychain 不可用时主密钥落 `dataDir/master.key`（0600），保护强度弱于 Keychain（spec §4.5 允许的回退）。
4. **单设备身份**：不提供多设备/密钥备份，重装或换机后旧会话不可恢复（README 与登录页/设置页已提示）。
5. **反向代理后 IP 限流失效**：登录/注册按 IP 的滑窗限流取 `ConnectInfo` 的 TCP 对端地址；部署在反向代理后所有请求共享代理 IP，需在代理层限流或让服务端信任受控的转发头（当前未实现）。

## 复验命令

```bash
export PATH="$HOME/.cargo/bin:$PATH"
cargo fmt --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
cd apps/macos && swift test
```
