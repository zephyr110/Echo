use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::AtomicU64;
use std::sync::{Arc, Mutex};
use std::time::Instant;

use rusqlite::Connection;
use tokio::sync::mpsc::UnboundedSender;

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
    pub tx: UnboundedSender<String>,
}

pub struct AppState {
    pub config: Config,
    pub db: Mutex<Connection>,
    pub online: Mutex<HashMap<String, Conn>>,
    pub next_conn_id: AtomicU64,
    /// username -> (failure count, window start) for login rate limiting
    pub login_failures: Mutex<HashMap<String, (u32, Instant)>>,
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
        }))
    }

    pub fn files_dir(&self) -> PathBuf {
        self.config.data_dir.join("files")
    }

    /// 推一条文本帧给某用户当前在线的连接；不在线返回 false。
    pub fn send_to_user(&self, user_id: &str, text: String) -> bool {
        let online = self.online.lock().unwrap();
        match online.get(user_id) {
            Some(conn) => conn.tx.send(text).is_ok(),
            None => false,
        }
    }

    pub fn is_online(&self, user_id: &str) -> bool {
        self.online.lock().unwrap().contains_key(user_id)
    }
}

impl Config {
    pub fn db_path(&self) -> PathBuf {
        self.data_dir.join("echo.db")
    }
}
