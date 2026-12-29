# Echo

[中文](README.zh-CN.md)

An end-to-end encrypted messenger: native SwiftUI clients for macOS and iOS + Rust server + Olm (vodozemac) E2EE.

## Features

- **End-to-end encryption**: text uses Olm double ratchet; images and files are encrypted per-file with a random key via AES-256-GCM. The server only stores public keys, ciphertext envelopes, and encrypted attachments.
- **Native experience**: SwiftUI (macOS 15+, Apple Design) with light/dark mode, unread badges, local notifications, typing indicators, read receipts, retry on failed sends, drafts, and local search.
- **Encrypted attachments**: image previews and file cards; click to open, right-click to save, drag and drop to send (25 MB per file).
- **Privacy controls**: 12-group, 5-digit safety number verification, warning on peer identity key changes, block/unblock contacts.
- **Two deployment modes**: built-in `echo-server` (`127.0.0.1:4000`, all data local) or a remote server configured in Settings.

## Quick start

Requires macOS 15+, Xcode 16+ (Swift 6), and Rust stable.

```bash
cargo test --workspace                  # Rust tests
(cd apps/macos && swift test)           # client tests (including integration tests against a real server)
./scripts/build-app.sh                  # build dist/Echo.app and dist/Echo.dmg
open dist/Echo.app
```

`build-app.sh` rebuilds the xcframework automatically when it is missing or `crates/echo-crypto` has changed; `cargo run -p echo-server --release` runs the server standalone.

### iOS (simulator)

Requires Xcode 16+, Rust stable, and the iOS simulator Rust target:

```bash
rustup target add aarch64-apple-ios-sim   # crypto slice for the simulator
./scripts/build-ios.sh                    # build dist-ios/Echo.app (iOS 18+)
./scripts/run-ios-sim.sh                  # install & launch on the "iPhone 17 Pro" simulator
./scripts/run-ios-sim.sh "iPhone 17"      # or pick another available simulator
```

The iOS app reuses `EchoKit` from `apps/macos` and has no embedded server: it connects to `http://127.0.0.1:4000` by default (the simulator reaches a server running on the host) and the server address can be changed on the login screen.

## Server deployment

```bash
cargo build --release -p echo-server   # binary at target/release/echo-server
ECHO_BIND=127.0.0.1:4000 ECHO_DATA_DIR=/var/lib/echo ./target/release/echo-server
```

- Env vars: `ECHO_BIND` (default `127.0.0.1:4000`), `ECHO_DATA_DIR` (default `./data`; holds `echo.db` and `files/`), `ECHO_TOKEN_TTL_DAYS` (default `30`). Run it under a supervisor such as systemd with a dedicated user.
- TLS: the server does not terminate TLS. Put it behind an HTTPS/WSS reverse proxy (Caddy or nginx) that forwards WebSocket upgrades on `/ws`, allows request bodies over 25 MB, and keeps `echo-server` bound to loopback.
- Rate limiting: login and registration allow 10 requests per minute per IP and per account. Behind a reverse proxy every request appears to come from the proxy address, so all users share one IP bucket — enforce per-IP limits at the proxy layer.
- Back up `ECHO_DATA_DIR` regularly; `GET /api/health` is the health check.
- Clients reach a remote server over `https://` only, set in Settings or on the login screen.

## Architecture

```mermaid
flowchart LR
    subgraph App["Echo.app · SwiftUI · Swift 6"]
        UI["EchoApp UI"]
        Engine["EchoKit · ChatEngine"]
        Crypto["CryptoService"]
        Store[("SQLite<br/>AES-256-GCM columns")]
        Keychain[("Keychain / 0600 master key")]
        Net["WS + REST client"]
        UI --> Engine
        Engine --> Crypto
        Engine --> Store
        Engine --> Keychain
        Engine --> Net
    end

    subgraph Rust["Rust workspace"]
        FFI["echo-crypto<br/>vodozemac Olm · C ABI"]
        Server["echo-server<br/>axum · SQLite · files/"]
        Protocol["echo-protocol<br/>DTOs · shared fixtures"]
        Server --- Protocol
    end

    Crypto -->|"C ABI JSON"| FFI
    Net <-->|"JSON over WSS<br/>embedded sidecar on 127.0.0.1:4000"| Server
```

## Layout

```
crates/echo-protocol  wire protocol DTOs and shared fixtures
crates/echo-crypto    E2EE (vodozemac Olm) + C ABI
crates/echo-server    axum + SQLite server
apps/macos            SwiftUI client (EchoKit service layer + EchoApp UI)
apps/ios              SwiftUI iOS client (reuses EchoKit; EchoMobile UI)
scripts/              XCFramework and Echo.app / Echo.dmg / iOS simulator packaging
```

## Security model

- Messages are encrypted on the client; the server only sees usernames, public keys, ciphertext envelopes, and encrypted attachments.
- Identity keys and sessions stay on-device (SQLite sensitive columns use AES-256-GCM; the master key lives in Keychain, falling back to a 0600 file under ad-hoc signing).
- Matching safety numbers confirm there is no man-in-the-middle; a changed peer identity key triggers a warning and a fresh session.
- Logging out clears local messages but keeps the crypto identity (the safety number is unchanged after login); logging in as another account on the same data directory wipes all local data.

## Known limitations

- Single-device identity: no multi-device sync, key backup, or recovery; old sessions cannot be recovered after a reinstall or device change.
- 1:1 conversations only; ad-hoc signing with no Developer ID or notarization.
- Single-node SQLite server without TLS termination; remote deployments need an HTTPS/WSS reverse proxy and rate limiting at the proxy layer.
- The iOS client is built for the simulator only (no device signing); notifications are local and only shown while the app is running.

## License

[MIT](LICENSE) © 2026 Zephyr
