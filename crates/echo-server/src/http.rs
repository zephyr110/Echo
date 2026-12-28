use std::net::SocketAddr;
use std::sync::Arc;
use std::time::{Duration, Instant};

use axum::body::Bytes;
use axum::extract::{ConnectInfo, Path, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::Json;
use echo_protocol::{is_valid_password, is_valid_username, ApiError, UserPublic};
use serde::Serialize;
use serde_json::json;
use uuid::Uuid;

use crate::state::AppState;
use crate::{auth, db};

const MAX_FILE_BYTES: usize = 25 * 1024 * 1024;
const LOGIN_WINDOW: Duration = Duration::from_secs(60);
const LOGIN_MAX_FAILURES: u32 = 5;
const AUTH_WINDOW: Duration = Duration::from_secs(60);
const AUTH_MAX_PER_WINDOW: usize = 10;

pub struct ApiErr {
    pub status: StatusCode,
    pub code: &'static str,
    pub message: String,
}

impl ApiErr {
    pub fn new(status: StatusCode, code: &'static str, message: impl Into<String>) -> Self {
        Self {
            status,
            code,
            message: message.into(),
        }
    }
    pub fn bad_request(message: impl Into<String>) -> Self {
        Self::new(StatusCode::BAD_REQUEST, "BAD_REQUEST", message)
    }
    pub fn unauthorized() -> Self {
        Self::new(
            StatusCode::UNAUTHORIZED,
            "AUTH_INVALID",
            "missing or invalid token",
        )
    }
}

impl IntoResponse for ApiErr {
    fn into_response(self) -> Response {
        (
            self.status,
            Json(ApiError {
                code: self.code.into(),
                message: self.message,
            }),
        )
            .into_response()
    }
}

fn internal(e: impl std::fmt::Display) -> ApiErr {
    ApiErr::new(StatusCode::INTERNAL_SERVER_ERROR, "INTERNAL", e.to_string())
}

fn parse_body<T: serde::de::DeserializeOwned>(body: &Bytes) -> Result<T, ApiErr> {
    serde_json::from_slice(body).map_err(|e| ApiErr::bad_request(format!("invalid JSON body: {e}")))
}

fn bearer_token(headers: &HeaderMap) -> Option<String> {
    headers
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.strip_prefix("Bearer "))
        .map(|t| t.trim().to_string())
        .filter(|t| !t.is_empty())
}

fn bearer_user(state: &AppState, headers: &HeaderMap) -> Result<String, ApiErr> {
    let token = bearer_token(headers).ok_or_else(ApiErr::unauthorized)?;
    let conn = state.db.lock().unwrap();
    db::user_id_for_token(&conn, &auth::token_hash(&token), auth::now_ms())
        .map_err(internal)?
        .ok_or_else(ApiErr::unauthorized)
}

/// 登录/注册按 IP 与账号分别做 60 秒滑窗限流。
fn check_auth_rate(state: &AppState, peer: SocketAddr, username: &str) -> Result<(), ApiErr> {
    let ip_ok = state.rate_window.allow(
        &format!("ip:{}", peer.ip()),
        AUTH_MAX_PER_WINDOW,
        AUTH_WINDOW,
    );
    let account_ok = state.rate_window.allow(
        &format!("account:{}", username.to_lowercase()),
        AUTH_MAX_PER_WINDOW,
        AUTH_WINDOW,
    );
    if ip_ok && account_ok {
        Ok(())
    } else {
        Err(ApiErr::new(
            StatusCode::TOO_MANY_REQUESTS,
            "RATE_LIMITED",
            "too many auth requests, try again later",
        ))
    }
}

#[derive(Serialize)]
struct AuthResp {
    token: String,
    user: UserPublic,
}

#[derive(serde::Deserialize)]
struct RegisterReq {
    username: String,
    password: String,
    #[serde(default)]
    display_name: Option<String>,
}

#[derive(serde::Deserialize)]
struct LoginReq {
    username: String,
    password: String,
}

pub async fn health() -> Response {
    Json(json!({"ok": true, "service": "echo-server", "version": env!("CARGO_PKG_VERSION")}))
        .into_response()
}

pub async fn register(
    State(state): State<Arc<AppState>>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    body: Bytes,
) -> Result<Response, ApiErr> {
    let req: RegisterReq = parse_body(&body)?;
    let username = req.username.trim().to_string();
    check_auth_rate(&state, peer, &username)?;
    if !is_valid_username(&username) {
        return Err(ApiErr::bad_request(
            "username must be 3-20 chars of letters, digits, _ or -",
        ));
    }
    if !is_valid_password(&req.password) {
        return Err(ApiErr::bad_request("password must be 6-72 bytes"));
    }
    let display_name = req.display_name.unwrap_or_default().trim().to_string();
    let display_name = if display_name.is_empty() {
        username.clone()
    } else {
        display_name
    };
    if display_name.chars().count() > 64 {
        return Err(ApiErr::bad_request("display_name too long"));
    }

    {
        let conn = state.db.lock().unwrap();
        if db::find_user_by_username(&conn, &username)
            .map_err(internal)?
            .is_some()
        {
            return Err(ApiErr::new(
                StatusCode::CONFLICT,
                "USER_EXISTS",
                "username already taken",
            ));
        }
    }

    let password = req.password.clone();
    let password_hash = tokio::task::spawn_blocking(move || auth::hash_password(&password))
        .await
        .map_err(internal)?
        .map_err(internal)?;
    let id = format!("u_{}", Uuid::new_v4().simple());
    let token = auth::new_token();
    let now = auth::now_ms();
    let expires_at = now + state.config.token_ttl_days * 86_400_000;

    let user = {
        let conn = state.db.lock().unwrap();
        let tx = conn.unchecked_transaction().map_err(internal)?;
        db::insert_user(&tx, &id, &username, &password_hash, &display_name, now).map_err(|e| {
            if e.sqlite_error_code() == Some(rusqlite::ErrorCode::ConstraintViolation) {
                ApiErr::new(
                    StatusCode::CONFLICT,
                    "USER_EXISTS",
                    "username already taken",
                )
            } else {
                internal(e)
            }
        })?;
        db::store_token(&tx, &auth::token_hash(&token), &id, expires_at).map_err(internal)?;
        tx.commit().map_err(internal)?;
        db::find_user_by_id(&conn, &id)
            .map_err(internal)?
            .ok_or_else(|| internal("user vanished after insert"))?
            .to_public()
    };

    Ok((StatusCode::OK, Json(AuthResp { token, user })).into_response())
}

pub async fn login(
    State(state): State<Arc<AppState>>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    body: Bytes,
) -> Result<Response, ApiErr> {
    let req: LoginReq = parse_body(&body)?;
    let username = req.username.trim().to_string();
    check_auth_rate(&state, peer, &username)?;
    let key = username.to_lowercase();

    {
        let failures = state.login_failures.lock().unwrap();
        if let Some((count, since)) = failures.get(&key) {
            if since.elapsed() < LOGIN_WINDOW && *count >= LOGIN_MAX_FAILURES {
                return Err(ApiErr::new(
                    StatusCode::TOO_MANY_REQUESTS,
                    "RATE_LIMITED",
                    "too many login attempts, try again later",
                ));
            }
        }
    }

    let row = {
        let conn = state.db.lock().unwrap();
        db::find_user_by_username(&conn, &username).map_err(internal)?
    };
    let password = req.password.clone();
    let ok = match &row {
        Some(r) => {
            let hash = r.password_hash.clone();
            tokio::task::spawn_blocking(move || auth::verify_password(&password, &hash))
                .await
                .map_err(internal)?
        }
        None => {
            tokio::task::spawn_blocking(move || auth::burn_password_check(&password))
                .await
                .map_err(internal)?;
            false
        }
    };
    if !ok {
        let mut failures = state.login_failures.lock().unwrap();
        if failures.len() > 1024 {
            failures.retain(|_, (_, since)| since.elapsed() < LOGIN_WINDOW);
        }
        let entry = failures.entry(key).or_insert((0, Instant::now()));
        if entry.1.elapsed() >= LOGIN_WINDOW {
            *entry = (1, Instant::now());
        } else {
            entry.0 += 1;
        }
        return Err(ApiErr::new(
            StatusCode::UNAUTHORIZED,
            "AUTH_INVALID",
            "invalid username or password",
        ));
    }
    state.login_failures.lock().unwrap().remove(&key);
    let row = row.expect("checked above");

    let token = auth::new_token();
    let expires_at = auth::now_ms() + state.config.token_ttl_days * 86_400_000;
    {
        let conn = state.db.lock().unwrap();
        db::store_token(&conn, &auth::token_hash(&token), &row.id, expires_at).map_err(internal)?;
    }
    let mut user = row.to_public();
    user.online = state.is_online(&user.id);
    Ok((StatusCode::OK, Json(AuthResp { token, user })).into_response())
}

pub async fn logout(
    State(state): State<Arc<AppState>>,
    headers: HeaderMap,
) -> Result<Response, ApiErr> {
    let token = bearer_token(&headers).ok_or_else(ApiErr::unauthorized)?;
    let _ = bearer_user(&state, &headers)?;
    let token_hash = auth::token_hash(&token);
    {
        let conn = state.db.lock().unwrap();
        db::delete_token(&conn, &token_hash).map_err(internal)?;
    }
    state.disconnect_token(&token_hash);
    Ok(Json(json!({"ok": true})).into_response())
}

pub async fn upload_file(
    State(state): State<Arc<AppState>>,
    headers: HeaderMap,
    request: axum::extract::Request,
) -> Result<Response, ApiErr> {
    let uid = bearer_user(&state, &headers)?;
    // 先鉴权再读 body，未认证的请求不占用 25MB 缓冲
    let body = axum::body::to_bytes(request.into_body(), MAX_FILE_BYTES)
        .await
        .map_err(|_| {
            ApiErr::new(
                StatusCode::PAYLOAD_TOO_LARGE,
                "PAYLOAD_TOO_LARGE",
                "file exceeds 25MB limit",
            )
        })?;
    if body.is_empty() {
        return Err(ApiErr::bad_request("empty body"));
    }
    let id = Uuid::new_v4().simple().to_string();
    let size = body.len() as i64;
    let path = state.files_dir().join(format!("{id}.bin"));
    let write_path = path.clone();
    tokio::task::spawn_blocking(move || std::fs::write(&write_path, &body))
        .await
        .map_err(internal)?
        .map_err(internal)?;
    {
        let conn = state.db.lock().unwrap();
        if let Err(e) = db::insert_file(&conn, &id, &uid, size, auth::now_ms()) {
            drop(conn);
            let _ = std::fs::remove_file(&path);
            return Err(internal(e));
        }
    }
    Ok(Json(json!({"id": id, "size": size})).into_response())
}

pub async fn download_file(
    State(state): State<Arc<AppState>>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<Response, ApiErr> {
    let _uid = bearer_user(&state, &headers)?;
    if id.len() != 32 || !id.chars().all(|c| c.is_ascii_hexdigit()) {
        return Err(ApiErr::bad_request("invalid file id"));
    }
    let exists = {
        let conn = state.db.lock().unwrap();
        db::find_file(&conn, &id).map_err(internal)?.is_some()
    };
    if !exists {
        return Err(ApiErr::new(
            StatusCode::NOT_FOUND,
            "BAD_REQUEST",
            "file not found",
        ));
    }
    let path = state.files_dir().join(format!("{id}.bin"));
    let bytes = tokio::task::spawn_blocking(move || std::fs::read(&path))
        .await
        .map_err(internal)?
        .map_err(internal)?;
    Ok(([(header::CONTENT_TYPE, "application/octet-stream")], bytes).into_response())
}
