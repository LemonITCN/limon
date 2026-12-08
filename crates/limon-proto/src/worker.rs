//! 服务器与 worker 之间的 WebSocket 协议（docs/api.md 9）。

use crate::api::{McpServerInput, McpToolInfo, Permission};
use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EnrollReq {
    pub token: String,
    pub name: String,
    pub hostname: String,
    pub os: String,
    pub arch: String,
    /// Ed25519 公钥 base64
    pub sign_pub: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EnrollResp {
    pub worker_id: String,
    pub name: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct McpServerFull {
    pub id: String,
    #[serde(flatten)]
    pub config: McpServerInput,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct InlineFile {
    #[serde(default)]
    pub name: String,
    pub mime: String,
    /// base64
    pub data: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WelcomeWorker {
    pub id: String,
    pub name: String,
    pub max_permission: Permission,
}

/// 服务器请 worker 执行的一次工具调用。
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ToolCallReq {
    pub call_id: String,
    /// 内置工具名（run_command 等），或 "mcp"
    pub tool: String,
    #[serde(default)]
    pub args: Value,
    /// tool 为 "mcp" 时：哪个 MCP 服务器、哪个工具
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mcp_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mcp_tool: Option<String>,
    /// 这次调用生效的档位（服务器已按会话与上限取过更严的），worker 再与本机上限取更严
    pub permission: Permission,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct ToolResult {
    pub call_id: String,
    pub ok: bool,
    #[serde(default)]
    pub text: String,
    #[serde(default)]
    pub images: Vec<InlineFile>,
    /// 额外信息（如截图缩放比例）
    #[serde(default)]
    pub meta: Value,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum ServerToWorker {
    Challenge { nonce: String },
    Welcome { worker: WelcomeWorker, server_version: String },
    McpConfig { servers: Vec<McpServerFull> },
    ToolCall(Box<ToolCallReq>),
    Cancel { call_id: String },
    SetMaxPermission { permission: Permission },
    Upgrade {},
    Revoked {},
    Ping,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WorkerHello {
    pub worker_id: String,
    pub signature: String,
    pub version: String,
    pub os: String,
    pub arch: String,
    pub hostname: String,
    pub has_gui: bool,
    pub local_max_permission: Permission,
    #[serde(default)]
    pub browser: BrowserStatus,
}

/// worker 内置浏览器的状态（docs/worker-browser.md 3.1）。
#[derive(Debug, Clone, Serialize, Deserialize, Default, PartialEq)]
#[serde(default)]
pub struct BrowserStatus {
    pub enabled: bool,
    /// 内核：已装的浏览器路径或「待下载」
    pub engine: String,
    /// 显示窗口
    pub headed: bool,
    /// 能显示窗口（有图形界面）
    pub can_show: bool,
    /// 浏览器正在运行
    pub running: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct McpStatusItem {
    pub id: String,
    pub state: String,
    #[serde(default)]
    pub error: String,
    #[serde(default)]
    pub tools: Vec<McpToolInfo>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum WorkerToServer {
    Auth(WorkerHello),
    ToolResult(Box<ToolResult>),
    McpStatus { servers: Vec<McpStatusItem> },
    McpUpsert { #[serde(default)] id: Option<String>, server: McpServerInput },
    McpDelete { id: String },
    SetLocalPermission { permission: Permission },
    BrowserStatus { browser: BrowserStatus },
    Pong,
}

/// 登录挑战的签名内容。
pub fn auth_message(worker_id: &str, nonce_b64: &str) -> Vec<u8> {
    format!("limon-worker-auth-v1|{worker_id}|{nonce_b64}").into_bytes()
}

/// worker 访问 HTTP 接口（下载升级包）的签名内容。
pub fn http_auth_message(worker_id: &str, ts_ms: i64) -> Vec<u8> {
    format!("limon-worker-http-v1|{worker_id}|{ts_ms}").into_bytes()
}

/// worker 内置工具的定义（名字、说明、参数 schema），服务器拼进给模型的工具列表时会加上 `worker` 参数。
pub fn builtin_tools() -> Vec<(&'static str, &'static str, Value)> {
    use serde_json::json;
    vec![
        ("run_command", "在 worker 上执行一条命令并返回输出（macOS/Linux 用登录 shell，Windows 默认 PowerShell）。不要用它跑需要交互输入的程序。", json!({"type":"object","properties":{"command":{"type":"string"},"cwd":{"type":"string","description":"工作目录，默认用户主目录"},"timeout_s":{"type":"integer","description":"超时秒数，默认 120，最长 1800"},"shell":{"type":"string","enum":["default","powershell","cmd","bash","sh"]}},"required":["command"]})),
        ("read_file", "读取 worker 上的文本文件（带行号），图片文件会作为图片返回。", json!({"type":"object","properties":{"path":{"type":"string"},"offset":{"type":"integer","description":"从第几行开始（1 起）"},"limit":{"type":"integer","description":"最多读几行，默认 2000"}},"required":["path"]})),
        ("write_file", "写入（覆盖）worker 上的文件，自动创建目录。旧文件会先备份。", json!({"type":"object","properties":{"path":{"type":"string"},"content":{"type":"string"}},"required":["path","content"]})),
        ("edit_file", "把 worker 上文件里的一段原文替换成新内容（原文必须唯一，除非 replace_all）。", json!({"type":"object","properties":{"path":{"type":"string"},"old_text":{"type":"string"},"new_text":{"type":"string"},"replace_all":{"type":"boolean"}},"required":["path","old_text","new_text"]})),
        ("list_dir", "列出 worker 上某目录的内容。", json!({"type":"object","properties":{"path":{"type":"string"}},"required":["path"]})),
        ("search_files", "在 worker 上按文件名 glob 或内容正则搜索。", json!({"type":"object","properties":{"path":{"type":"string","description":"从哪个目录开始"},"glob":{"type":"string","description":"如 **/*.pdf"},"content_regex":{"type":"string"},"max_results":{"type":"integer"}},"required":["path"]})),
        ("move_path", "移动或改名 worker 上的文件/目录。", json!({"type":"object","properties":{"from":{"type":"string"},"to":{"type":"string"}},"required":["from","to"]})),
        ("delete_path", "删除 worker 上的文件或目录（优先移到回收站）。", json!({"type":"object","properties":{"path":{"type":"string"}},"required":["path"]})),
        ("list_displays", "列出 worker 的显示器。", json!({"type":"object","properties":{}})),
        ("screenshot", "截取 worker 的屏幕，返回图片。之后 mouse 的坐标以这张截图的像素为准。", json!({"type":"object","properties":{"display":{"type":"integer","description":"显示器序号，默认主显示器"}}})),
        ("mouse", "在 worker 上操作鼠标。坐标是最近一张截图上的像素。", json!({"type":"object","properties":{"action":{"type":"string","enum":["move","click","double_click","right_click","drag","scroll"]},"x":{"type":"number"},"y":{"type":"number"},"to_x":{"type":"number"},"to_y":{"type":"number"},"scroll_y":{"type":"integer","description":"滚动格数，正数向下"},"scroll_x":{"type":"integer"}},"required":["action"]})),
        ("keyboard", "在 worker 上输入文字或按组合键。", json!({"type":"object","properties":{"text":{"type":"string","description":"要输入的文字"},"keys":{"type":"string","description":"组合键，如 cmd+c、ctrl+shift+esc、enter"}}})),
        ("open", "在 worker 上用系统默认方式打开网址、文件或应用。", json!({"type":"object","properties":{"target":{"type":"string"}},"required":["target"]})),
        ("clipboard_read", "读取 worker 剪贴板里的文字。", json!({"type":"object","properties":{}})),
        ("clipboard_write", "把文字写进 worker 的剪贴板。", json!({"type":"object","properties":{"text":{"type":"string"}},"required":["text"]})),
        ("system_info", "查看 worker 的系统信息：系统、CPU、内存、磁盘、网络地址、当前用户、有无图形会话。", json!({"type":"object","properties":{}})),
        ("list_processes", "列出 worker 上的进程（按 CPU 或内存排序）。", json!({"type":"object","properties":{"sort":{"type":"string","enum":["cpu","memory"]},"filter":{"type":"string"},"limit":{"type":"integer"}}})),
        ("kill_process", "结束 worker 上的进程。", json!({"type":"object","properties":{"pid":{"type":"integer"}},"required":["pid"]})),
        ("wait", "等待若干秒（最长 60），比如等界面加载。", json!({"type":"object","properties":{"seconds":{"type":"number"}},"required":["seconds"]})),
    ]
}
