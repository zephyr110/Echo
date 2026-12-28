use std::collections::{HashMap, VecDeque};
use std::path::PathBuf;
use std::sync::atomic::AtomicU64;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use rusqlite::Connection;
use tokio::sync::{mpsc, watch};

#[derive(Clone, Debug)]
pub struct Config {
    pub bind: String,
    pub data_dir: PathBuf,
    pub token_ttl_days: i64,
}

impl Config {
    pub fn from_env() -> Self {
        Self {
            bind: std::env::var("ECHO_BIND").unwrap_or_else(|_| "127.0.0.1:4000".into()),
            data_dir: std::env::var("ECHO_DATA_DIR")
                .map(PathBuf::from)
                .unwrap_or_else(|_| PathBuf::from("./data")),
            token_ttl_days: std::env::var("ECHO_TOKEN_TTL_DAYS")
                .ok()
                .and_then(|v| v.parse().ok())
                .unwrap_or(30),
        }
    }
}

pub struct Conn {
    pub conn_id: u64,
    pub tx: mpsc::Sender<String>,
    pub token_hash: String,
    pub expires_at: i64,
    pub close: watch::Sender<bool>,
}

/// 按键计数的滑动窗口限流。
#[derive(Default)]
pub struct SlidingWindow {
    hits: Mutex<HashMap<String, VecDeque<Instant>>>,
}

impl SlidingWindow {
    pub fn allow(&self, key: &str, limit: usize, window: Duration) -> bool {
        let mut hits = self.hits.lock().unwrap();
        let now = Instant::now();
        if hits.len() > 1024 {
            hits.retain(|_, q| q.back().is_some_and(|t| now.duration_since(*t) < window));
        }
        let q = hits.entry(key.to_string()).or_default();
        while q.front().is_some_and(|t| now.duration_since(*t) >= window) {
            q.pop_front();
        }
        if q.len() >= limit {
            return false;
        }
        q.push_back(now);
        true
    }
}

pub struct AppState {
    pub config: Config,
    pub db: Mutex<Connection>,
    pub online: Mutex<HashMap<String, Conn>>,
    pub next_conn_id: AtomicU64,
    /// username -> (failure count, window start) for login rate limiting
    pub login_failures: Mutex<HashMap<String, (u32, Instant)>>,
    pub rate_window: SlidingWindow,
}

impl AppState {
    pub fn new(config: Config) -> Result<Arc<Self>, String> {
        std::fs::create_dir_all(&config.data_dir)
            .map_err(|e| format!("create data dir {}: {e}", config.data_dir.display()))?;
        std::fs::create_dir_all(config.data_dir.join("files"))
            .map_err(|e| format!("create files dir: {e}"))?;
        let conn = Connection::open(config.db_path()).map_err(|e| format!("open db: {e}"))?;
        conn.execute_batch(
            "PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON; PRAGMA busy_timeout = 5000;",
        )
        .map_err(|e| format!("pragmas: {e}"))?;
        crate::db::init_schema(&conn).map_err(|e| format!("init schema: {e}"))?;
        Ok(Arc::new(Self {
            config,
            db: Mutex::new(conn),
            online: Mutex::new(HashMap::new()),
            next_conn_id: AtomicU64::new(1),
            login_failures: Mutex::new(HashMap::new()),
            rate_window: SlidingWindow::default(),
        }))
    }

    pub fn files_dir(&self) -> PathBuf {
        self.config.data_dir.join("files")
    }

    /// 推一条文本帧给某用户当前在线的连接；不在线或出站队列已满返回 false。
    pub fn send_to_user(&self, user_id: &str, text: String) -> bool {
        let online = self.online.lock().unwrap();
        match online.get(user_id) {
            Some(conn) => conn.tx.try_send(text).is_ok(),
            None => false,
        }
    }

    pub fn is_online(&self, user_id: &str) -> bool {
        self.online.lock().unwrap().contains_key(user_id)
    }

    /// 登记新连接并顶掉旧连接（旧连接收到关闭信号），返回此前是否已有连接。
    pub fn register_conn(&self, user_id: String, conn: Conn) -> bool {
        let mut online = self.online.lock().unwrap();
        let was = online.contains_key(&user_id);
        if let Some(old) = online.insert(user_id, conn) {
            let _ = old.close.send(true);
        }
        was
    }

    /// 撤销 token 时关闭用它建立的 WebSocket 连接。
    pub fn disconnect_token(&self, token_hash: &str) {
        let online = self.online.lock().unwrap();
        for conn in online.values() {
            if conn.token_hash == token_hash {
                let _ = conn.close.send(true);
            }
        }
    }
}

impl Config {
    pub fn db_path(&self) -> PathBuf {
        self.data_dir.join("echo.db")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sliding_window_limits_per_key_and_recovers_after_window() {
        let limiter = SlidingWindow::default();
        let window = Duration::from_millis(50);
        assert!(limiter.allow("ip:a", 2, window));
        assert!(limiter.allow("ip:a", 2, window));
        assert!(!limiter.allow("ip:a", 2, window));
        assert!(limiter.allow("ip:b", 2, window));
        std::thread::sleep(Duration::from_millis(60));
        assert!(limiter.allow("ip:a", 2, window));
    }
}
