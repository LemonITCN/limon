//! worker 的本地配置与数据目录。

use anyhow::{Context, Result};
use limon_proto::api::{McpServerInput, Permission};
use limon_proto::worker::McpServerFull;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct Config {
    /// 服务器地址（带指纹）
    pub server: String,
    pub worker_id: String,
    pub name: String,
    /// Ed25519 私钥 base64
    pub sign_key: String,
    /// 本机设的上限档位
    #[serde(default)]
    pub local_max_permission: Permission,
    #[serde(default = "yes")]
    pub auto_update: bool,
    /// 内置浏览器设置（docs/worker-browser.md 4）
    #[serde(default)]
    pub browser: BrowserCfg,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct BrowserCfg {
    /// 允许 AI 使用浏览器
    pub enabled: bool,
    /// 显示浏览器窗口
    pub headed: bool,
    /// 「一直允许」的网站
    pub always_sites: Vec<String>,
}

impl Default for BrowserCfg {
    fn default() -> Self {
        BrowserCfg { enabled: true, headed: false, always_sites: vec![] }
    }
}

fn yes() -> bool {
    true
}

/// 本机改 MCP 时服务器连不上，先记下来，连上后再同步。
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum PendingOp {
    Upsert { id: Option<String>, server: McpServerInput },
    Delete { id: String },
}

pub fn user_data_dir() -> PathBuf {
    #[cfg(target_os = "macos")]
    {
        PathBuf::from(limon_tools::home_dir()).join("Library/Application Support/Limon/worker")
    }
    #[cfg(windows)]
    {
        PathBuf::from(std::env::var("LOCALAPPDATA").unwrap_or_else(|_| format!("{}\\AppData\\Local", limon_tools::home_dir()))).join("Limon").join("worker")
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        std::env::var("XDG_DATA_HOME").map(PathBuf::from).unwrap_or_else(|_| PathBuf::from(limon_tools::home_dir()).join(".local/share")).join("limon-worker")
    }
}

pub fn system_data_dir() -> PathBuf {
    #[cfg(target_os = "macos")]
    {
        PathBuf::from("/Library/Application Support/Limon/worker")
    }
    #[cfg(windows)]
    {
        PathBuf::from(std::env::var("ProgramData").unwrap_or_else(|_| "C:\\ProgramData".into())).join("Limon").join("worker")
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        PathBuf::from("/var/lib/limon-worker")
    }
}

/// 以 root / SYSTEM 运行时用系统目录，否则用用户目录。`LIMON_WORKER_DATA` 可覆盖。
pub fn data_dir() -> PathBuf {
    if let Ok(d) = std::env::var("LIMON_WORKER_DATA") {
        return PathBuf::from(d);
    }
    if is_root() && system_data_dir().join("worker.json").exists() {
        return system_data_dir();
    }
    if is_root() && !user_data_dir().join("worker.json").exists() {
        return system_data_dir();
    }
    user_data_dir()
}

pub fn is_root() -> bool {
    #[cfg(unix)]
    {
        unsafe { libc::geteuid() == 0 }
    }
    #[cfg(windows)]
    {
        std::env::var("USERNAME").map(|u| u.ends_with('$') || u.eq_ignore_ascii_case("SYSTEM")).unwrap_or(false)
    }
}

fn write_private(p: &Path, data: &[u8]) -> Result<()> {
    if let Some(d) = p.parent() {
        std::fs::create_dir_all(d)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = std::fs::set_permissions(d, std::fs::Permissions::from_mode(0o700));
        }
    }
    let tmp = p.with_extension("tmp");
    std::fs::write(&tmp, data)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o600))?;
    }
    std::fs::rename(&tmp, p)?;
    Ok(())
}

impl Config {
    pub fn path(dir: &Path) -> PathBuf {
        dir.join("worker.json")
    }
    pub fn load(dir: &Path) -> Option<Config> {
        std::fs::read_to_string(Self::path(dir)).ok().and_then(|s| serde_json::from_str(&s).ok())
    }
    pub fn save(&self, dir: &Path) -> Result<()> {
        write_private(&Self::path(dir), serde_json::to_string_pretty(self)?.as_bytes()).context("保存配置失败")
    }
    pub fn joined(&self) -> bool {
        !self.worker_id.is_empty() && !self.sign_key.is_empty()
    }
}

pub fn load_mcp_cache(dir: &Path) -> Vec<McpServerFull> {
    std::fs::read_to_string(dir.join("mcp.json")).ok().and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default()
}

pub fn save_mcp_cache(dir: &Path, v: &[McpServerFull]) {
    let _ = write_private(&dir.join("mcp.json"), serde_json::to_string(v).unwrap_or_default().as_bytes());
}

pub fn load_pending(dir: &Path) -> Vec<PendingOp> {
    std::fs::read_to_string(dir.join("pending-mcp.json")).ok().and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default()
}

pub fn save_pending(dir: &Path, v: &[PendingOp]) {
    if v.is_empty() {
        let _ = std::fs::remove_file(dir.join("pending-mcp.json"));
    } else {
        let _ = write_private(&dir.join("pending-mcp.json"), serde_json::to_string(v).unwrap_or_default().as_bytes());
    }
}

/// 本机控制接口的地址与令牌。
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ControlInfo {
    pub port: u16,
    pub token: String,
    pub pid: u32,
}

pub fn save_control(dir: &Path, c: &ControlInfo) -> Result<()> {
    write_private(&dir.join("control.json"), serde_json::to_string(c)?.as_bytes())
}

pub fn load_control(dir: &Path) -> Option<ControlInfo> {
    std::fs::read_to_string(dir.join("control.json")).ok().and_then(|s| serde_json::from_str(&s).ok())
}

/// 解析注册码 `limon-join:<base64url(JSON {s, t})>`。
pub fn parse_join_code(code: &str) -> Result<(String, String)> {
    let c = code.trim().trim_matches('\'').trim_matches('"');
    let b = c.strip_prefix("limon-join:").ok_or_else(|| anyhow::anyhow!("注册码格式不对（应以 limon-join: 开头）"))?;
    let raw = limon_crypto::unb64(b).map_err(|_| anyhow::anyhow!("注册码格式不对"))?;
    let v: serde_json::Value = serde_json::from_slice(&raw).map_err(|_| anyhow::anyhow!("注册码格式不对"))?;
    let s = v.get("s").and_then(|x| x.as_str()).ok_or_else(|| anyhow::anyhow!("注册码里没有服务器地址"))?;
    let t = v.get("t").and_then(|x| x.as_str()).ok_or_else(|| anyhow::anyhow!("注册码里没有令牌"))?;
    Ok((s.to_string(), t.to_string()))
}
