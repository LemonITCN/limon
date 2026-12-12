//! 运行时共享状态。

use crate::db::{params, Db, OptionalExtension};
use crate::keys::Keys;
use limon_proto::api::{BrowserResult, ConfirmInfo, LocationResult, Message, ModelRef, SecretAnswer, ServerWs};
use limon_proto::worker::{BrowserStatus, McpStatusItem, ServerToWorker, ToolResult};
use parking_lot::{Mutex, RwLock};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet, VecDeque};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::Instant;
use tokio::sync::{mpsc, oneshot};

pub type St = Arc<AppState>;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct Smtp {
    pub host: String,
    pub port: u16,
    /// starttls / tls / none
    pub security: String,
    pub username: String,
    /// 主密钥加密后的密码
    pub password_enc: String,
    pub from: String,
}

impl Default for Smtp {
    fn default() -> Self {
        Smtp { host: String::new(), port: 587, security: "starttls".into(), username: String::new(), password_enc: String::new(), from: String::new() }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    pub public_host: String,
    pub smtp: Smtp,
    pub update_github_repo: String,
    /// 官网镜像地址（current.json 所在目录，以 / 结尾）；空串表示不查官网。环境变量 LIMON_UPDATE_PORTAL 优先
    pub update_portal: String,
    /// 每隔几小时查一次更新（0 = 不查）
    pub update_check_hours: u32,
    pub audit_retention_days: u32,
    pub retention: Retention,
    /// 聊天里 generate_image 工具用的画图模型
    pub default_image_model: Option<ModelRef>,
    /// 全局指令（所有用户每轮都加载，docs/platform.md 3）
    pub global_instructions: String,
    pub memory: MemoryConfig,
    /// 单个附件上限（MB）
    pub max_upload_mb: i64,
}

/// 记忆的全局设置（docs/platform.md 4.3）。
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct MemoryConfig {
    pub enabled: bool,
    pub background: bool,
    /// 会话闲置多少分钟后整理
    pub idle_minutes: i64,
    /// 整理用的模型（空 = 会话当时的模型）
    pub model: Option<ModelRef>,
}

impl Default for MemoryConfig {
    fn default() -> Self {
        MemoryConfig { enabled: true, background: true, idle_minutes: 30, model: None }
    }
}

/// 数据存储时长（docs/spec.md 12），按每个用户计算。
#[derive(Debug, Clone, Serialize, Deserialize, Default, PartialEq)]
#[serde(default)]
pub struct Retention {
    /// forever / days / count / size
    pub mode: String,
    pub days: i64,
    pub count: i64,
    /// GB
    pub size_gb: f64,
}

impl Default for Settings {
    fn default() -> Self {
        Settings { public_host: String::new(), smtp: Smtp::default(), update_github_repo: "LemonITCN/limon".into(), update_portal: limon_update::DEFAULT_PORTAL.into(), update_check_hours: 1, audit_retention_days: 180, retention: Retention { mode: "forever".into(), days: 365, count: 1000, size_gb: 5.0 }, default_image_model: None, global_instructions: String::new(), memory: MemoryConfig::default(), max_upload_mb: 100 }
    }
}

pub fn load_settings(db: &Db) -> Settings {
    db.call_sync(|c| c.query_row("SELECT value FROM settings WHERE key = 'settings'", [], |r| r.get::<_, String>(0)).optional())
        .ok()
        .flatten()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default()
}

pub async fn save_settings(st: &St, s: Settings) -> anyhow::Result<()> {
    let j = serde_json::to_string(&s)?;
    st.db.call(move |c| c.execute("INSERT INTO settings(key, value) VALUES('settings', ?1) ON CONFLICT(key) DO UPDATE SET value = excluded.value", params![j])).await?;
    *st.settings.write() = s;
    Ok(())
}

pub struct WorkerConn {
    pub conn_id: u64,
    pub tx: mpsc::UnboundedSender<ServerToWorker>,
    #[allow(dead_code)]
    pub has_gui: bool,
}

pub struct ClientConn {
    pub user_id: String,
    pub token_id: String,
    #[allow(dead_code)]
    pub is_admin: bool,
    pub tx: mpsc::UnboundedSender<ServerWs>,
    pub subs: HashSet<String>,
}

/// 排队等本轮结束后再发的用户消息。
pub struct QueuedMsg {
    pub message: Message,
    pub model: Option<ModelRef>,
}

/// 正在跑的一轮。
pub struct ActiveRun {
    pub run_id: String,
    pub user_id: String,
    pub queue: VecDeque<QueuedMsg>,
    /// 插话：这一轮下一次调用模型前放进对话
    pub steer: Vec<QueuedMsg>,
    pub task_run_id: Option<String>,
    pub cancel: limon_llm::tokio_util_cancel::Token,
    pub cancelled: bool,
    #[allow(dead_code)]
    pub started: Instant,
}

/// 等用户确认的一项（agent loop 在 rx 上等）。
pub struct PendingConfirm {
    pub session_id: String,
    pub user_id: String,
    pub info: ConfirmInfo,
    pub tx: oneshot::Sender<ConfirmAnswer>,
}

/// 用户对确认卡片的回答。
#[derive(Default)]
pub struct ConfirmAnswer {
    pub approve: bool,
    /// 谁处理的，或「超时」「已停止」
    pub by: String,
    /// 选了哪个选项（有 choices 的卡片）
    pub choice: Option<String>,
    /// 填写登录信息卡片的内容（不落库）
    pub secret: Option<SecretAnswer>,
}

pub struct LoginTicket {
    pub user_id: String,
    pub device_name: String,
    pub platform: String,
    pub admin: bool,
    pub created: Instant,
    pub attempts: u32,
}

pub struct AppState {
    pub db: Db,
    pub data_dir: PathBuf,
    pub keys: Keys,
    /// 客户端实际连接的端口（反向代理模式默认 443）
    pub public_port: u16,
    pub behind_proxy: bool,
    pub settings: RwLock<Settings>,
    pub port: u16,
    pub http: reqwest::Client,
    pub setup_token: Mutex<Option<String>>,
    pub workers: RwLock<HashMap<String, WorkerConn>>,
    pub clients: RwLock<HashMap<u64, ClientConn>>,
    /// 等 worker 回结果的工具调用
    pub tool_calls: Mutex<HashMap<String, (String, oneshot::Sender<ToolResult>)>>,
    /// 各 worker 报上来的 MCP 状态
    pub worker_mcp: RwLock<HashMap<String, HashMap<String, McpStatusItem>>>,
    /// 服务器端（全局 + 私有）MCP 连接
    pub mcp: limon_mcp::Manager,
    pub runs: Mutex<HashMap<String, ActiveRun>>,
    pub confirms: Mutex<HashMap<String, PendingConfirm>>,
    /// 等设备回结果的浏览器调用：call_id → (令牌 ID, 通道)
    pub browser_waits: Mutex<HashMap<String, (String, oneshot::Sender<BrowserResult>)>>,
    /// 等设备回结果的定位请求：call_id → (令牌 ID, 通道)
    pub location_waits: Mutex<HashMap<String, (String, oneshot::Sender<LocationResult>)>>,
    /// 每个会话最近快照里的元素：ref → 那一行描述（判断敏感操作用）
    pub browser_refs: Mutex<HashMap<String, HashMap<String, String>>>,
    /// 各 worker 报上来的内置浏览器状态
    pub worker_browser: RwLock<HashMap<String, BrowserStatus>>,
    /// worker 浏览器「本会话」授权的网站：(会话, worker) → 网站
    pub worker_site_grants: Mutex<HashMap<(String, String), HashSet<String>>>,
    pub tickets: Mutex<HashMap<String, LoginTicket>>,
    pub unlock_nonces: Mutex<HashMap<String, (String, Instant)>>,
    pub rate: crate::rate::Limiter,
    pub updates: crate::update::Mirror,
    pub next_id: AtomicU64,
}

impl AppState {
    pub fn public_host(&self) -> String {
        let h = self.settings.read().public_host.clone();
        if h.is_empty() {
            "localhost".into()
        } else {
            h
        }
    }

    pub fn client_address(&self) -> String {
        client_address(&self.public_host(), self.public_port, if self.keys.self_signed { Some(&self.keys.fingerprint) } else { None })
    }

    /// 浏览器访问的网址前缀（443 不写端口）。
    pub fn web_origin(&self) -> String {
        web_origin(&self.public_host(), self.public_port)
    }

    pub fn conn_id(&self) -> u64 {
        self.next_id.fetch_add(1, Ordering::Relaxed)
    }

    pub fn worker_online(&self, worker_id: &str) -> bool {
        self.workers.read().contains_key(worker_id)
    }

    pub fn send_worker(&self, worker_id: &str, msg: ServerToWorker) -> bool {
        match self.workers.read().get(worker_id) {
            Some(a) => a.tx.send(msg).is_ok(),
            None => false,
        }
    }

    /// 推给某用户的所有在线客户端。
    pub fn to_user(&self, user_id: &str, msg: ServerWs) {
        for c in self.clients.read().values() {
            if c.user_id == user_id {
                let _ = c.tx.send(msg.clone());
            }
        }
    }

    /// 推给订阅了这个会话的客户端。
    pub fn to_subscribers(&self, session_id: &str, msg: ServerWs) {
        for c in self.clients.read().values() {
            if c.subs.contains(session_id) {
                let _ = c.tx.send(msg.clone());
            }
        }
    }

    /// 这个令牌有没有在线的事件流连接。
    pub fn token_online(&self, token_id: &str) -> bool {
        self.clients.read().values().any(|c| c.token_id == token_id)
    }

    /// 推给某个令牌（某台设备）的连接。
    pub fn to_token(&self, token_id: &str, msg: ServerWs) -> bool {
        let mut sent = false;
        for c in self.clients.read().values() {
            if c.token_id == token_id && c.tx.send(msg.clone()).is_ok() {
                sent = true;
            }
        }
        sent
    }

    /// 某用户有没有在线客户端正看着这个会话。
    pub fn user_watching(&self, user_id: &str, session_id: &str) -> bool {
        self.clients.read().values().any(|c| c.user_id == user_id && c.subs.contains(session_id))
    }
}

pub fn bracket_host(h: &str) -> String {
    if h.contains(':') && !h.starts_with('[') {
        format!("[{h}]")
    } else {
        h.to_string()
    }
}

pub fn web_origin(host: &str, port: u16) -> String {
    let host = if host.is_empty() { "localhost" } else { host };
    if port == 443 {
        format!("https://{}", bracket_host(host))
    } else {
        format!("https://{}:{port}", bracket_host(host))
    }
}

pub fn client_address(host: &str, port: u16, fingerprint: Option<&str>) -> String {
    let host = if host.is_empty() { "localhost" } else { host };
    match fingerprint {
        Some(fp) => format!("{}:{port}#sha256-{fp}", bracket_host(host)),
        None => format!("{}:{port}", bracket_host(host)),
    }
}

pub fn now_ms() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as i64).unwrap_or(0)
}

pub fn new_id() -> String {
    uuid::Uuid::new_v4().to_string()
}
