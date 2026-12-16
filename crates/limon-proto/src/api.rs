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
    /// 网页聊天登录（请求头 `X-Limon-Web: 1`）：令牌放进 HttpOnly Cookie，不出现在 `token` 里；之后的写请求带 `X-Limon-CSRF: <csrf>`
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub csrf: Option<String>,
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
    /// 单个附件上限（MB）
    #[serde(default)]
    pub max_upload_mb: i64,
    /// 服务器配了可用的联网搜索服务（没配时客户端不显示联网搜索开关）
    #[serde(default)]
    pub web_search_available: bool,
    /// 这台设备（当前令牌）开着内置浏览器（docs/browser.md）
    #[serde(default)]
    pub browser: bool,
    /// 这台设备（当前令牌）开着「允许 AI 获取位置」（docs/location.md）
    #[serde(default)]
    pub location: bool,
    /// 用网页 Cookie 登录时给出 CSRF 值（刷新页面后用它恢复）
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub csrf: Option<String>,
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
    /// 可调的思考等级（模型自己的档位名，由低到高，如 low / high / max）；空 = 不能调
    #[serde(default)]
    pub efforts: Vec<String>,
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
    /// worker 开着内置浏览器（docs/worker-browser.md）
    #[serde(default)]
    pub browser: bool,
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
    /// 属于哪个智能体（None = 默认智能体）
    #[serde(default)]
    pub agent_id: Option<String>,
    #[serde(default = "yes")]
    pub use_memory: bool,
    #[serde(default = "yes")]
    pub contribute_memory: bool,
    /// 联网搜索（会话设置里的开关，默认打开；网页抓取不受它控制）
    #[serde(default = "yes")]
    pub web_search: bool,
    pub title: String,
    pub model: ModelRef,
    /// 思考等级（会话设置，取模型 `efforts` 里的一个）；空 = 模型默认
    #[serde(default)]
    pub reasoning_effort: String,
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
    #[serde(default)]
    pub agent_id: Option<String>,
    #[serde(default)]
    pub use_memory: Option<bool>,
    #[serde(default)]
    pub contribute_memory: Option<bool>,
    #[serde(default)]
    pub web_search: Option<bool>,
    pub model: ModelRef,
    /// 空 = 模型默认
    #[serde(default)]
    pub reasoning_effort: Option<String>,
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
    /// 思考等级；空字符串 = 回到模型默认
    #[serde(default)]
    pub reasoning_effort: Option<String>,
    #[serde(default)]
    pub permission: Option<Permission>,
    #[serde(default)]
    pub pinned: Option<bool>,
    #[serde(default)]
    pub workers: Option<Vec<String>>,
    #[serde(default)]
    pub disabled_mcp: Option<Vec<String>>,
    #[serde(default)]
    pub use_memory: Option<bool>,
    #[serde(default)]
    pub contribute_memory: Option<bool>,
    #[serde(default)]
    pub web_search: Option<bool>,
}

/// 交互组件（docs/ui-components.md 2）。
#[derive(Debug, Clone, Serialize, Deserialize, Default, PartialEq)]
pub struct UiBlock {
    pub id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub key: Option<String>,
    pub component: serde_json::Value,
    #[serde(default)]
    pub interactive: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub answer: Option<serde_json::Value>,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub answer_text: String,
    #[serde(default, skip_serializing_if = "is_zero")]
    pub answered_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default, PartialEq)]
pub struct UiAnswer {
    pub ui_id: String,
    pub value: serde_json::Value,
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
    /// 插话：AI 这一轮还在跑时发的，下一步就读到（queued 时还没进对话；落库后保留，给模型标成插话）。否则是排队，这一轮结束后才发
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub steer: bool,
    /// 用户消息引用的 worker 上的文件 / 文件夹
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub refs: Vec<FileRef>,
    /// 用户要求把附件原样存到这台 worker
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub deliver_worker: Option<String>,
    /// 附件存到 worker 的结果
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub delivered: Vec<Delivered>,
    /// show_ui 工具结果消息上的交互组件（docs/ui-components.md）
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ui: Option<UiBlock>,
    /// 用户对某个组件的作答（作答生成的用户消息上）
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ui_answer: Option<UiAnswer>,
    /// compaction 消息：总结覆盖到哪条 seq（之后的历史原样保留）
    #[serde(default, skip_serializing_if = "is_zero")]
    pub compacted_until: i64,
    /// 定时任务执行结果（role = notice，docs/spec.md 8.3）
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub task_report: Option<TaskReport>,
}

fn is_zero(v: &i64) -> bool {
    *v == 0
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct SendMessage {
    pub text: String,
    #[serde(default)]
    pub attachments: Vec<String>,
    /// 引用 worker 上的文件 / 文件夹
    #[serde(default)]
    pub refs: Vec<FileRef>,
    /// 把附件原样存到这台 worker（「下载/Limon」目录）
    #[serde(default)]
    pub deliver_worker: Option<String>,
    #[serde(default)]
    pub model: Option<ModelRef>,
    /// AI 正在工作时怎么发：steer 插话（下一步就读到）；queue 或不填排队（这一轮结束后再发）
    #[serde(default)]
    pub mode: Option<String>,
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
    /// 多个选项（为空就是同意 / 拒绝），如网站授权的「仅这次 / 本会话 / 一直允许 / 拒绝」（docs/worker-browser.md 3.3）
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub choices: Vec<ConfirmChoice>,
    /// kind = browser_secret：请用户填写登录信息（docs/worker-browser.md 3.4）
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub secret: Option<SecretRequest>,
    /// kind = task、skill 或 mcp：逐项列出要写入的定时任务 / Skill / worker MCP（docs/spec.md 8.1、5.5，docs/platform.md 2）
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub details: Vec<ConfirmDetail>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct ConfirmDetail {
    pub label: String,
    pub value: String,
    /// 修改时的原值（没变的项为空）
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub old: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct ConfirmChoice {
    pub value: String,
    pub label: String,
    #[serde(default)]
    pub primary: bool,
    #[serde(default)]
    pub danger: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct SecretRequest {
    /// 网站（主机名:端口）
    pub origin: String,
    pub fields: Vec<SecretField>,
    /// 这个网站保存过的账号
    #[serde(default)]
    pub saved: Vec<SavedCredential>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct SecretField {
    /// username / password / code / text
    pub kind: String,
    #[serde(default)]
    pub label: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct SavedCredential {
    pub id: String,
    #[serde(default)]
    pub origin: String,
    pub username: String,
    #[serde(default)]
    pub created_at: i64,
    #[serde(default)]
    pub last_used_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ConfirmReq {
    pub confirm_id: String,
    pub approve: bool,
    /// 有 choices 时选了哪个
    #[serde(default)]
    pub choice: Option<String>,
}

/// 填写登录信息卡片的提交（`POST /api/sessions/{id}/secret`）。
#[derive(Debug, Clone, Serialize, Deserialize, Default)]
#[serde(default)]
pub struct SecretAnswer {
    pub confirm_id: String,
    /// 用保存过的账号
    pub credential_id: Option<String>,
    pub username: Option<String>,
    pub password: Option<String>,
    /// 新填的账号要不要保存
    pub save: bool,
    /// 其他字段（验证码等）：字段序号 → 值
    pub values: std::collections::HashMap<String, String>,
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
    /// 让这台设备的内置浏览器执行一步（docs/browser.md 3.2）
    BrowserCall { call_id: String, session_id: String, tool: String, args: serde_json::Value, timeout_ms: u64 },
    /// 取消正在执行的一步（用户停止了这一轮）
    BrowserCancel { call_id: String },
    /// 让这台设备定位一次（docs/location.md）。precision：city 城市级 / precise 精确
    LocationCall { call_id: String, session_id: String, precision: String, timeout_ms: u64 },
    /// 取消正在等的定位（用户停止了这一轮或超时）
    LocationCancel { call_id: String },
}

/// 设备执行完浏览器一步后回报的结果（`POST /api/browser/calls/{call_id}/result`）。
#[derive(Debug, Clone, Serialize, Deserialize, Default)]
#[serde(default)]
pub struct BrowserResult {
    pub ok: bool,
    pub text: String,
    /// 截图（base64）
    pub image: Option<String>,
    pub image_mime: String,
    pub url: String,
    pub title: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BrowserSetting {
    pub enabled: bool,
}

/// 设备定位一次后回报的结果（`POST /api/location/calls/{call_id}/result`，docs/location.md）。
#[derive(Debug, Clone, Serialize, Deserialize, Default)]
#[serde(default)]
pub struct LocationResult {
    pub ok: bool,
    /// 失败原因代码：denied 用户拒绝授权 / restricted 系统限制（家长控制等）/ disabled 系统定位服务关闭 /
    /// timeout 超时 / unavailable 定位不到 / unsupported 这个客户端不支持 / background App 在后台 / off 用户关掉了开关
    pub code: String,
    /// 失败时给用户和模型看的中文原因
    pub error: String,
    pub latitude: Option<f64>,
    pub longitude: Option<f64>,
    /// 水平精度半径（米）
    pub accuracy_m: Option<f64>,
    /// 坐标系，默认 WGS-84
    pub coord_system: String,
    /// 定位时间（毫秒时间戳）；拿的是系统缓存位置时可能早于调用时间
    pub timestamp: Option<i64>,
    /// 反查结果（拿不到就空着）
    pub country: String,
    pub province: String,
    pub city: String,
    pub district: String,
    /// 详细地址（街道、门牌、地点名）；城市级时服务器不交给模型
    pub address: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LocationSetting {
    pub enabled: bool,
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
    /// 沿用同一个会话（默认）：上次的会话还在就接着用，被删了就新建一个；false = 每次新建
    #[serde(default = "yes")]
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
    /// 任务笔记（docs/spec.md 8.2）
    #[serde(default)]
    pub notes: String,
    /// 管理会话：执行结果发回这里（docs/spec.md 8.3）
    #[serde(default)]
    pub origin_session_id: Option<String>,
    /// 数据表概况
    #[serde(default)]
    pub tables: Vec<TaskTable>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct TaskTable {
    pub name: String,
    pub rows: i64,
}

/// 任务数据表的一行（docs/spec.md 8.2）
#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct TaskDataRow {
    pub key: String,
    pub data: serde_json::Value,
    #[serde(default)]
    pub updated_at: i64,
}

/// 定时任务执行结果卡片（插在管理会话里的 notice 消息上，docs/spec.md 8.3）
#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct TaskReport {
    pub task_id: String,
    pub task_name: String,
    pub run_id: String,
    /// success / failed / cancelled
    pub status: String,
    #[serde(default)]
    pub session_id: Option<String>,
    #[serde(default)]
    pub summary: String,
    #[serde(default)]
    pub error: String,
    pub started_at: i64,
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


// ---------------- 智能体、Skills、记忆（docs/platform.md） ----------------

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct Capabilities {
    /// 操作电脑（worker 工具与 worker 上的 MCP）
    pub computer: bool,
    /// 联网抓网页
    pub web: bool,
    /// 画图
    pub draw: bool,
    /// 读写记忆
    pub memory: bool,
}

impl Default for Capabilities {
    fn default() -> Self {
        Capabilities { computer: true, web: true, draw: true, memory: true }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct AgentInput {
    pub name: String,
    #[serde(default)]
    pub icon: String,
    #[serde(default)]
    pub color: String,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub prompt: String,
    #[serde(default)]
    pub model: Option<ModelRef>,
    #[serde(default)]
    pub permission: Option<Permission>,
    #[serde(default)]
    pub capabilities: Capabilities,
    /// None = 我能用的服务器 MCP 都可以
    #[serde(default)]
    pub mcp: Option<Vec<String>>,
    /// None = 我启用的 Skills 都可以
    #[serde(default)]
    pub skills: Option<Vec<String>>,
    /// 只有个人智能体能设
    #[serde(default)]
    pub workers: Vec<String>,
    #[serde(default)]
    pub greeting: String,
    #[serde(default)]
    pub examples: Vec<String>,
    /// 系统智能体：所有用户可用
    #[serde(default = "yes")]
    pub all_users: bool,
    /// 系统智能体：指定用户
    #[serde(default)]
    pub users: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AgentDef {
    pub id: String,
    /// global / user
    pub scope: String,
    #[serde(flatten)]
    pub input: AgentInput,
    pub created_at: i64,
    pub updated_at: i64,
    /// 当前用户能不能改
    #[serde(default)]
    pub editable: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct SkillInput {
    pub name: String,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub body: String,
    #[serde(default = "yes")]
    pub all_users: bool,
    #[serde(default)]
    pub users: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct SkillFileInfo {
    pub path: String,
    pub size: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Skill {
    pub id: String,
    pub scope: String,
    #[serde(flatten)]
    pub input: SkillInput,
    pub files: Vec<SkillFileInfo>,
    /// 当前用户是否启用（系统 Skill 可以被用户停用）
    pub enabled: bool,
    pub editable: bool,
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct MemoryInput {
    /// user / feedback / project / reference
    #[serde(rename = "type")]
    pub kind: String,
    pub title: String,
    #[serde(default)]
    pub content: String,
    #[serde(default)]
    pub agent_id: Option<String>,
    #[serde(default)]
    pub pinned: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Memory {
    pub id: String,
    #[serde(flatten)]
    pub input: MemoryInput,
    /// user / model / background / manual
    pub source: String,
    #[serde(default)]
    pub session_id: Option<String>,
    pub created_at: i64,
    pub updated_at: i64,
    #[serde(default)]
    pub last_used_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct MemorySettings {
    /// 对话中自动记忆（模型主动写）
    pub auto: bool,
    /// 后台整理
    pub background: bool,
}

impl Default for MemorySettings {
    fn default() -> Self {
        MemorySettings { auto: true, background: true }
    }
}

/// 引用的 worker 上的文件或文件夹。
#[derive(Debug, Clone, Serialize, Deserialize, Default, PartialEq)]
pub struct FileRef {
    pub worker_id: String,
    pub path: String,
    #[serde(default)]
    pub is_dir: bool,
}

/// 附件存到 worker 的结果。
#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct Delivered {
    pub attachment_id: String,
    pub worker_id: String,
    #[serde(default)]
    pub path: String,
    pub ok: bool,
    #[serde(default)]
    pub error: String,
}

/// 浏览 worker 文件系统的一项（docs/api.md 3）。
#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct FsEntry {
    pub name: String,
    pub path: String,
    pub is_dir: bool,
    #[serde(default)]
    pub size: i64,
    #[serde(default)]
    pub modified: i64,
    /// 驱动器 / 挂载点（列根时）
    #[serde(default)]
    pub is_drive: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct FsListing {
    /// 空表示列出的是驱动器
    pub path: String,
    #[serde(default)]
    pub parent: Option<String>,
    pub entries: Vec<FsEntry>,
    #[serde(default)]
    pub truncated: bool,
    /// 这台电脑的主目录
    #[serde(default)]
    pub home: String,
}
