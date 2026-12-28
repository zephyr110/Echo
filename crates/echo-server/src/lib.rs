pub mod auth;
pub mod db;
pub mod http;
pub mod state;
pub mod ws;

use std::sync::Arc;

use axum::extract::DefaultBodyLimit;
use axum::routing::{get, post};
use axum::Router;

use state::AppState;

/// HTTP 请求体上限：25MB 文件 + JSON 余量。
const BODY_LIMIT: usize = 26 * 1024 * 1024;

pub fn build_router(state: Arc<AppState>) -> Router {
    Router::new()
        .route("/api/health", get(http::health))
        .route("/api/auth/register", post(http::register))
        .route("/api/auth/login", post(http::login))
        .route("/api/auth/logout", post(http::logout))
        .route("/api/files", post(http::upload_file))
        .route("/api/files/{id}", get(http::download_file))
        .route("/ws", get(ws::ws_handler))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
        .with_state(state)
}
