//! control 客户端与服务器之间的数据结构。

use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ApiErrorBody {
    pub error: ApiError,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ApiError {
    pub code: String,
    pub message: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum Role {
    Admin,
    #[default]
    User,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct User {
    pub id: String,
    pub username: String,
    pub display_name: String,
    #[serde(default)]
    pub email: String,
    pub role: Role,
    #[serde(default)]
    pub disabled: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum TwofaMode {
    #[default]
    Off,
    Login,
    Launch,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum LaunchMethod {
    #[default]
    Totp,
    Biometric,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct LoginReq {
    pub username: String,
    pub password: String,
    #[serde(default)]
    pub device_name: String,
    #[serde(default)]
    pub platform: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct LoginResult {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub token: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub user: Option<User>,
    #[serde(default)]
    pub must_change_password: bool,
    #[serde(default)]
    pub need_totp: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ticket: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BiometricKey {
    pub id: String,
    pub label: String,
    pub created_at: i64,
    #[serde(default)]
    pub current_device: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SecurityInfo {
    pub totp_enabled: bool,
    pub twofa_mode: TwofaMode,
    pub launch_method: LaunchMethod,
    pub lock_after_s: i64,
    pub biometric_keys: Vec<BiometricKey>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Me {
    pub user: User,
    pub security: SecurityInfo,
    pub locked: bool,
    #[serde(default)]
    pub must_change_password: bool,
    /// 当前令牌的 ID（生物识别解锁要签它）
    #[serde(default)]
    pub token_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TokenInfo {
    pub id: String,
    pub device_name: String,
    pub platform: String,
    pub last_ip: String,
    pub last_seen: i64,
    pub created_at: i64,
    pub current: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct EmailPrefs {
    pub task_done: bool,
    pub task_failed: bool,
    pub confirm: bool,
    pub session_error: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct NotifyPrefs {
    pub email: EmailPrefs,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq, Hash, Default)]
pub struct ModelRef {
    pub provider_id: String,
    pub model_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ModelInfo {
    pub provider_id: String,
    pub provider_name: String,
    pub model_id: String,
    pub name: String,
    pub vision: bool,
    pub context: i64,
    #[serde(default)]
    pub reasoning: bool,
    /// chat / image（画图模型）
    #[serde(default = "chat_kind")]
    pub kind: String,
}

fn chat_kind() -> String {
    "chat".into()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum Permission {
    /// 只读
    Readonly,
    /// 危险操作需确认
    Confirm,
    /// 完全信任
    #[default]
    Full,
}

impl Permission {
    pub fn as_str(self) -> &'static str {
        match self {
            Permission::Readonly => "readonly",
            Permission::Confirm => "confirm",
            Permission::Full => "full",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "readonly" => Some(Permission::Readonly),
            "confirm" => Some(Permission::Confirm),
            "full" => Some(Permission::Full),
            _ => None,
        }
    }
    pub fn label(self) -> &'static str {
        match self {
            Permission::Readonly => "只读",
            Permission::Confirm => "危险操作需确认",
            Permission::Full => "完全信任",
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WorkerInfo {
    pub id: String,
    pub name: String,
    pub online: bool,
    pub hostname: String,
    pub os: String,
    pub arch: String,
    pub version: String,
    pub has_gui: bool,
    pub max_permission: Permission,
    pub last_seen: i64,
    pub mcp_count: i64,
    #[serde(default)]
    pub update_version: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default, PartialEq)]
pub struct KeyValue {
    pub key: String,
    pub value: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum McpTransport {
    #[default]
    Stdio,
    Http,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct McpServerInput {
    pub name: String,
    #[serde(default = "yes")]
    pub enabled: bool,
    #[serde(default)]
    pub trusted: bool,
    #[serde(default)]
    pub transport: McpTransport,
    #[serde(default)]
    pub command: String,
    #[serde(default)]
    pub args: Vec<String>,
    #[serde(default)]
    pub env: Vec<KeyValue>,
    #[serde(default)]
    pub cwd: String,
    #[serde(default)]
    pub url: String,
    #[serde(default)]
    pub headers: Vec<KeyValue>,
}

fn yes() -> bool {
    true
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct McpToolInfo {
    pub name: String,
    #[serde(default)]
    pub description: String,
    /// JSON Schema（只在 server↔worker 之间传，给客户端时省略）
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub input_schema: Option<Value>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct McpStatus {
    /// connected / connecting / error / disabled / offline
    pub state: String,
    #[serde(default)]
    pub error: String,
    #[serde(default)]
    pub tools: Vec<McpToolInfo>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct McpServer {
    pub id: String,
    /// global / user / worker
    #[serde(default)]
    pub scope: String,
    #[serde(default)]
    pub worker_id: Option<String>,
    #[serde(flatten)]
    pub config: McpServerInput,
    pub status: McpStatus,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum SessionStatus {
    #[default]
    Idle,
    Running,
    WaitingConfirm,
    Error,
}

impl SessionStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            SessionStatus::Idle => "idle",
            SessionStatus::Running => "running",
            SessionStatus::WaitingConfirm => "waiting_confirm",
            SessionStatus::Error => "error",
        }
    }
    pub fn parse(s: &str) -> Self {
        match s {
            "running" => SessionStatus::Running,
            "waiting_confirm" => SessionStatus::WaitingConfirm,
            "error" => SessionStatus::Error,
            _ => SessionStatus::Idle,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Session {
    pub id: String,
    pub title: String,
    pub model: ModelRef,
    pub permission: Permission,
    #[serde(default)]
    pub workers: Vec<String>,
    #[serde(default)]
    pub disabled_mcp: Vec<String>,
    pub status: SessionStatus,
    /// chat / task
    pub source: String,
    #[serde(default)]
    pub task_id: Option<String>,
    pub pinned: bool,
    pub created_at: i64,
    pub updated_at: i64,
    #[serde(default)]
    pub last_message_preview: String,
    #[serde(default)]
    pub pending_confirm: Option<ConfirmInfo>,
    #[serde(default)]
    pub user_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct NewSession {
    #[serde(default)]
    pub title: Option<String>,
    pub model: ModelRef,
    #[serde(default)]
    pub permission: Option<Permission>,
    #[serde(default)]
    pub workers: Vec<String>,
    #[serde(default)]
    pub disabled_mcp: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct PatchSession {
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub model: Option<ModelRef>,
    #[serde(default)]
    pub permission: Option<Permission>,
    #[serde(default)]
    pub pinned: Option<bool>,
    #[serde(default)]
    pub workers: Option<Vec<String>>,
    #[serde(default)]
    pub disabled_mcp: Option<Vec<String>>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct ToolCall {
    pub id: String,
    pub name: String,
    /// JSON 字符串
    pub arguments: String,
    #[serde(default)]
    pub summary: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub worker_id: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct AttachmentInfo {
    pub id: String,
    pub name: String,
    pub mime: String,
    pub size: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default, PartialEq, Eq)]
pub struct Usage {
    pub prompt: i64,
    pub completion: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum MsgRole {
    #[default]
    User,
    Assistant,
    Tool,
    Compaction,
    Notice,
}

impl MsgRole {
    pub fn as_str(self) -> &'static str {
        match self {
            MsgRole::User => "user",
            MsgRole::Assistant => "assistant",
            MsgRole::Tool => "tool",
            MsgRole::Compaction => "compaction",
            MsgRole::Notice => "notice",
        }
    }
    pub fn parse(s: &str) -> Self {
        match s {
            "assistant" => MsgRole::Assistant,
            "tool" => MsgRole::Tool,
            "compaction" => MsgRole::Compaction,
            "notice" => MsgRole::Notice,
            _ => MsgRole::User,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct Message {
    #[serde(default)]
    pub id: String,
    #[serde(default)]
    pub session_id: String,
    #[serde(default)]
    pub seq: i64,
    pub role: MsgRole,
    #[serde(default)]
    pub text: String,
    #[serde(default)]
    pub reasoning: String,
    #[serde(default)]
    pub tool_calls: Vec<ToolCall>,
    #[serde(default)]
    pub tool_call_id: String,
    #[serde(default)]
    pub tool_name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub worker_id: Option<String>,
    #[serde(default)]
    pub ok: bool,
    #[serde(default)]
    pub attachments: Vec<AttachmentInfo>,
    #[serde(default)]
    pub model: Option<ModelRef>,
    #[serde(default)]
    pub usage: Option<Usage>,
    #[serde(default)]
    pub created_at: i64,
    #[serde(default)]
    pub queued: bool,
    /// compaction 消息：总结覆盖到哪条 seq（之后的历史原样保留）
    #[serde(default, skip_serializing_if = "is_zero")]
    pub compacted_until: i64,
}

fn is_zero(v: &i64) -> bool {
    *v == 0
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct SendMessage {
    pub text: String,
    #[serde(default)]
    pub attachments: Vec<String>,
    #[serde(default)]
    pub model: Option<ModelRef>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct ConfirmInfo {
    pub id: String,
    /// danger / use_worker
    #[serde(default)]
    pub kind: String,
    pub tool: String,
    #[serde(default)]
    pub worker_id: Option<String>,
    pub summary: String,
    pub reason: String,
    pub expires_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ConfirmReq {
    pub confirm_id: String,
    pub approve: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum SessionEvent {
    RunStarted { run_id: String },
    TextDelta { run_id: String, text: String },
    ReasoningDelta { run_id: String, text: String },
    ToolCall { run_id: String, call: ToolCall },
    ToolResult { run_id: String, call_id: String, ok: bool, summary: String },
    Message { message: Message },
    Confirm { run_id: String, confirm: ConfirmInfo },
    ConfirmResolved { confirm_id: String, approved: bool, by: String },
    RunFinished { run_id: String, status: String, #[serde(default)] error: String },
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Notification {
    pub id: String,
    /// task_done / task_failed / confirm / session_error
    pub kind: String,
    pub title: String,
    pub body: String,
    #[serde(default)]
    pub session_id: Option<String>,
    #[serde(default)]
    pub task_id: Option<String>,
    pub read: bool,
    pub created_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct NotificationList {
    pub items: Vec<Notification>,
    pub unread: i64,
}

/// 事件流里服务器发给客户端的消息。
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum ServerWs {
    Hello { unread: i64 },
    Event { session_id: String, event: SessionEvent },
    Session { session: Session },
    SessionDeleted { session_id: String },
    Worker { worker: WorkerInfo },
    Notification { notification: Notification },
    Locked,
    Pong,
}

/// 事件流里客户端发给服务器的消息。
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum ClientWs {
    Subscribe { session_id: String },
    Unsubscribe { session_id: String },
    Ping,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Schedule {
    Cron { expr: String, #[serde(default)] tz: String },
    Interval { minutes: i64 },
    Once { at: i64 },
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct TaskNotify {
    pub on_success: bool,
    pub on_failure: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TaskInput {
    pub name: String,
    #[serde(default)]
    pub workers: Vec<String>,
    pub model: ModelRef,
    pub prompt: String,
    #[serde(default)]
    pub permission: Permission,
    #[serde(default)]
    pub disabled_mcp: Vec<String>,
    pub schedule: Schedule,
    /// catch_up / skip
    #[serde(default = "catch_up")]
    pub missed: String,
    #[serde(default)]
    pub reuse_session: bool,
    #[serde(default)]
    pub notify: TaskNotify,
    #[serde(default = "yes")]
    pub enabled: bool,
}

fn catch_up() -> String {
    "catch_up".into()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TaskRun {
    pub id: String,
    pub task_id: String,
    #[serde(default)]
    pub session_id: Option<String>,
    pub started_at: i64,
    #[serde(default)]
    pub finished_at: Option<i64>,
    /// running / success / failed / skipped / cancelled
    pub status: String,
    #[serde(default)]
    pub summary: String,
    #[serde(default)]
    pub error: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Task {
    pub id: String,
    #[serde(flatten)]
    pub input: TaskInput,
    #[serde(default)]
    pub next_run_at: Option<i64>,
    #[serde(default)]
    pub last_run: Option<TaskRun>,
    pub created_at: i64,
    #[serde(default)]
    pub user_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ServerInfo {
    pub product: String,
    pub version: String,
    pub time: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct UpdateFile {
    pub name: String,
    pub size: i64,
    pub sha256: String,
    pub url: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct UpdateLatest {
    pub version: Option<String>,
    #[serde(default)]
    pub notes: String,
    #[serde(default)]
    pub files: Vec<UpdateFile>,
    #[serde(default)]
    pub sums_url: String,
    #[serde(default)]
    pub sig_url: String,
}

/// 便于在 JSON 里放任意值。
pub type Json = Value;
