//! SQLite 单文件数据库（WAL）。所有访问经由阻塞线程池，避免卡住异步运行时。

use r2d2_sqlite::rusqlite::{self, Connection};
use r2d2_sqlite::SqliteConnectionManager;
use std::path::Path;

pub type Pool = r2d2::Pool<SqliteConnectionManager>;
pub use rusqlite::{params, OptionalExtension};

#[derive(Clone)]
pub struct Db {
    pool: Pool,
}

const SCHEMA: &str = r#"
CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);

CREATE TABLE IF NOT EXISTS users (
  id TEXT PRIMARY KEY,
  username TEXT NOT NULL UNIQUE COLLATE NOCASE,
  display_name TEXT NOT NULL DEFAULT '',
  email TEXT NOT NULL DEFAULT '',
  role TEXT NOT NULL DEFAULT 'user',
  password_hash TEXT NOT NULL,
  must_change_password INTEGER NOT NULL DEFAULT 0,
  disabled INTEGER NOT NULL DEFAULT 0,
  -- 两步验证：密钥用主密钥加密
  totp_secret TEXT,
  totp_pending TEXT,
  totp_last_step INTEGER NOT NULL DEFAULT 0,
  recovery_codes TEXT NOT NULL DEFAULT '[]',
  twofa_mode TEXT NOT NULL DEFAULT 'off',
  launch_method TEXT NOT NULL DEFAULT 'totp',
  lock_after_s INTEGER NOT NULL DEFAULT 300,
  models_all INTEGER NOT NULL DEFAULT 1,
  -- 个人指令（docs/platform.md 3）与记忆设置
  instructions TEXT NOT NULL DEFAULT '',
  memory_auto INTEGER NOT NULL DEFAULT 1,
  memory_background INTEGER NOT NULL DEFAULT 1,
  notify_prefs TEXT NOT NULL DEFAULT '',
  failed_logins INTEGER NOT NULL DEFAULT 0,
  locked_until INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  last_login_at INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS user_models (
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  provider_id TEXT NOT NULL,
  model_id TEXT NOT NULL,
  PRIMARY KEY (user_id, provider_id, model_id)
);

-- 客户端令牌（只存 SHA-256）
CREATE TABLE IF NOT EXISTS tokens (
  id TEXT PRIMARY KEY,
  token_hash TEXT NOT NULL UNIQUE,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  device_name TEXT NOT NULL DEFAULT '',
  platform TEXT NOT NULL DEFAULT '',
  last_ip TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL,
  last_seen INTEGER NOT NULL,
  locked INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS tokens_user ON tokens(user_id);

CREATE TABLE IF NOT EXISTS biometric_keys (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  token_id TEXT NOT NULL REFERENCES tokens(id) ON DELETE CASCADE,
  public_key BLOB NOT NULL,
  label TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL
);

-- Web 后台会话（Cookie）
CREATE TABLE IF NOT EXISTS admin_sessions (
  token_hash TEXT PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  csrf TEXT NOT NULL,
  ip TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL,
  last_seen INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS providers (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  kind TEXT NOT NULL,
  base_url TEXT NOT NULL DEFAULT '',
  api_key_enc TEXT NOT NULL,
  key_hint TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL,
  refreshed_at INTEGER NOT NULL DEFAULT 0,
  refresh_error TEXT NOT NULL DEFAULT ''
);

CREATE TABLE IF NOT EXISTS provider_models (
  provider_id TEXT NOT NULL REFERENCES providers(id) ON DELETE CASCADE,
  model_id TEXT NOT NULL,
  name TEXT NOT NULL,
  base_url TEXT NOT NULL DEFAULT '',
  vision INTEGER NOT NULL DEFAULT 0,
  context INTEGER NOT NULL DEFAULT 0,
  reasoning INTEGER NOT NULL DEFAULT 0,
  -- 可调的思考等级（JSON 数组，模型自己的档位名，由低到高）
  efforts TEXT NOT NULL DEFAULT '[]',
  supported INTEGER NOT NULL DEFAULT 1,
  enabled INTEGER NOT NULL DEFAULT 0,
  -- chat / image
  mtype TEXT NOT NULL DEFAULT 'chat',
  -- 管理员手动添加的（刷新时不删）
  manual INTEGER NOT NULL DEFAULT 0,
  -- 管理员改过看图 / 类型 / 上下文
  manual_edit INTEGER NOT NULL DEFAULT 0,
  sort INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (provider_id, model_id)
);

CREATE TABLE IF NOT EXISTS workers (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  hostname TEXT NOT NULL DEFAULT '',
  os TEXT NOT NULL DEFAULT '',
  arch TEXT NOT NULL DEFAULT '',
  version TEXT NOT NULL DEFAULT '',
  has_gui INTEGER NOT NULL DEFAULT 0,
  sign_pub BLOB NOT NULL,
  max_permission TEXT NOT NULL DEFAULT 'full',
  local_max_permission TEXT NOT NULL DEFAULT 'full',
  created_at INTEGER NOT NULL,
  last_seen INTEGER NOT NULL DEFAULT 0,
  last_ip TEXT NOT NULL DEFAULT ''
);

CREATE TABLE IF NOT EXISTS worker_users (
  worker_id TEXT NOT NULL REFERENCES workers(id) ON DELETE CASCADE,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  PRIMARY KEY (worker_id, user_id)
);

CREATE TABLE IF NOT EXISTS enrollments (
  id TEXT PRIMARY KEY,
  token_hash TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL DEFAULT '',
  users TEXT NOT NULL DEFAULT '[]',
  created_by TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  used_by TEXT
);

-- MCP：scope = global（管理员配的服务器 MCP）/ user（用户私有）/ worker（某台 worker 上的）
-- 配置整体用主密钥加密（含 env / headers 里的密钥）
CREATE TABLE IF NOT EXISTS mcp_servers (
  id TEXT PRIMARY KEY,
  scope TEXT NOT NULL,
  worker_id TEXT REFERENCES workers(id) ON DELETE CASCADE,
  owner_id TEXT REFERENCES users(id) ON DELETE CASCADE,
  all_users INTEGER NOT NULL DEFAULT 1,
  name TEXT NOT NULL,
  config_enc TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS mcp_worker ON mcp_servers(worker_id);

-- 全局 MCP 指定了哪些用户能用（all_users = 0 时）
CREATE TABLE IF NOT EXISTS mcp_users (
  mcp_id TEXT NOT NULL REFERENCES mcp_servers(id) ON DELETE CASCADE,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  PRIMARY KEY (mcp_id, user_id)
);

CREATE TABLE IF NOT EXISTS sessions (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  title TEXT NOT NULL DEFAULT '',
  provider_id TEXT NOT NULL,
  model_id TEXT NOT NULL,
  permission TEXT NOT NULL DEFAULT 'full',
  workers TEXT NOT NULL DEFAULT '[]',
  disabled_mcp TEXT NOT NULL DEFAULT '[]',
  agent_id TEXT,
  use_memory INTEGER NOT NULL DEFAULT 1,
  contribute_memory INTEGER NOT NULL DEFAULT 1,
  web_search INTEGER NOT NULL DEFAULT 1,
  -- 思考等级（空 = 模型默认）
  reasoning_effort TEXT NOT NULL DEFAULT '',
  -- 后台整理处理到哪条消息
  memory_seq INTEGER NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'idle',
  source TEXT NOT NULL DEFAULT 'chat',
  task_id TEXT,
  pinned INTEGER NOT NULL DEFAULT 0,
  preview TEXT NOT NULL DEFAULT '',
  next_seq INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS sessions_user ON sessions(user_id, updated_at);

CREATE TABLE IF NOT EXISTS messages (
  id TEXT PRIMARY KEY,
  session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
  seq INTEGER NOT NULL,
  role TEXT NOT NULL,
  body TEXT NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS messages_seq ON messages(session_id, seq);

CREATE TABLE IF NOT EXISTS attachments (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  session_id TEXT,
  name TEXT NOT NULL,
  mime TEXT NOT NULL,
  size INTEGER NOT NULL,
  sha256 TEXT NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS attachments_session ON attachments(session_id);

CREATE TABLE IF NOT EXISTS tasks (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  body TEXT NOT NULL,
  enabled INTEGER NOT NULL DEFAULT 1,
  next_run_at INTEGER,
  pending_catch_up INTEGER NOT NULL DEFAULT 0,
  session_id TEXT,
  created_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS task_runs (
  id TEXT PRIMARY KEY,
  task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
  session_id TEXT,
  started_at INTEGER NOT NULL,
  finished_at INTEGER,
  status TEXT NOT NULL,
  summary TEXT NOT NULL DEFAULT '',
  error TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS task_runs_task ON task_runs(task_id, started_at);

CREATE TABLE IF NOT EXISTS notifications (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  kind TEXT NOT NULL,
  title TEXT NOT NULL,
  body TEXT NOT NULL,
  session_id TEXT,
  task_id TEXT,
  read INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS notifications_user ON notifications(user_id, created_at);

-- 智能体定义（docs/platform.md 1）：scope = global / user
CREATE TABLE IF NOT EXISTS agent_defs (
  id TEXT PRIMARY KEY,
  scope TEXT NOT NULL,
  owner_id TEXT REFERENCES users(id) ON DELETE CASCADE,
  all_users INTEGER NOT NULL DEFAULT 1,
  name TEXT NOT NULL,
  body TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS agent_def_users (
  agent_id TEXT NOT NULL REFERENCES agent_defs(id) ON DELETE CASCADE,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  PRIMARY KEY (agent_id, user_id)
);

-- Skills（docs/platform.md 2）
CREATE TABLE IF NOT EXISTS skills (
  id TEXT PRIMARY KEY,
  scope TEXT NOT NULL,
  owner_id TEXT REFERENCES users(id) ON DELETE CASCADE,
  all_users INTEGER NOT NULL DEFAULT 1,
  name TEXT NOT NULL,
  title TEXT NOT NULL DEFAULT '',
  description TEXT NOT NULL DEFAULT '',
  body TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS skill_users (
  skill_id TEXT NOT NULL REFERENCES skills(id) ON DELETE CASCADE,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  PRIMARY KEY (skill_id, user_id)
);
CREATE TABLE IF NOT EXISTS skill_files (
  skill_id TEXT NOT NULL REFERENCES skills(id) ON DELETE CASCADE,
  path TEXT NOT NULL,
  data BLOB NOT NULL,
  PRIMARY KEY (skill_id, path)
);
-- 用户停用的系统 Skill
CREATE TABLE IF NOT EXISTS skill_disabled (
  skill_id TEXT NOT NULL REFERENCES skills(id) ON DELETE CASCADE,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  PRIMARY KEY (skill_id, user_id)
);

-- 记忆（docs/platform.md 4）
CREATE TABLE IF NOT EXISTS memories (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  agent_id TEXT,
  kind TEXT NOT NULL,
  title TEXT NOT NULL,
  content TEXT NOT NULL DEFAULT '',
  source TEXT NOT NULL,
  pinned INTEGER NOT NULL DEFAULT 0,
  session_id TEXT,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  last_used_at INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS memories_user ON memories(user_id, updated_at);

CREATE TABLE IF NOT EXISTS usage (
  id INTEGER PRIMARY KEY,
  user_id TEXT NOT NULL,
  session_id TEXT NOT NULL DEFAULT '',
  provider_id TEXT NOT NULL,
  model_id TEXT NOT NULL,
  prompt INTEGER NOT NULL,
  completion INTEGER NOT NULL,
  at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS usage_at ON usage(at);

-- 联网搜索服务商（docs/spec.md 联网搜索）：按 sort 主备，出错自动换下一个
CREATE TABLE IF NOT EXISTS search_providers (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  kind TEXT NOT NULL,
  api_key_enc TEXT NOT NULL,
  key_hint TEXT NOT NULL DEFAULT '',
  enabled INTEGER NOT NULL DEFAULT 1,
  sort INTEGER NOT NULL DEFAULT 0,
  last_ok_at INTEGER NOT NULL DEFAULT 0,
  last_error TEXT NOT NULL DEFAULT '',
  last_error_at INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  base_url TEXT NOT NULL DEFAULT ''
);

CREATE TABLE IF NOT EXISTS audit (
  id INTEGER PRIMARY KEY,
  at INTEGER NOT NULL,
  actor TEXT NOT NULL,
  action TEXT NOT NULL,
  target TEXT NOT NULL DEFAULT '',
  detail TEXT NOT NULL DEFAULT '',
  ip TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS audit_at ON audit(at);
"#;

/// 老库补列（CREATE TABLE IF NOT EXISTS 不会给已有的表加列）。
fn migrate(c: &Connection) -> rusqlite::Result<()> {
    let has = |table: &str, col: &str| -> rusqlite::Result<bool> {
        let mut q = c.prepare(&format!("PRAGMA table_info({table})"))?;
        let cols: Vec<String> = q.query_map([], |r| r.get::<_, String>(1))?.collect::<Result<_, _>>()?;
        Ok(cols.iter().any(|x| x == col))
    };
    if !has("sessions", "web_search")? {
        c.execute_batch("ALTER TABLE sessions ADD COLUMN web_search INTEGER NOT NULL DEFAULT 1;")?;
    }
    // 思考等级
    if !has("provider_models", "efforts")? {
        c.execute_batch("ALTER TABLE provider_models ADD COLUMN efforts TEXT NOT NULL DEFAULT '[]';")?;
    }
    if !has("sessions", "reasoning_effort")? {
        c.execute_batch("ALTER TABLE sessions ADD COLUMN reasoning_effort TEXT NOT NULL DEFAULT '';")?;
    }
    if !has("search_providers", "base_url")? {
        c.execute_batch("ALTER TABLE search_providers ADD COLUMN base_url TEXT NOT NULL DEFAULT '';")?;
    }
    c.execute_batch(
        "CREATE TABLE IF NOT EXISTS browser_credentials (
          id TEXT PRIMARY KEY,
          user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
          origin TEXT NOT NULL,
          username TEXT NOT NULL,
          password_enc TEXT NOT NULL,
          created_at INTEGER NOT NULL,
          last_used_at INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX IF NOT EXISTS browser_credentials_user ON browser_credentials(user_id, origin);",
    )?;
    // 内置浏览器（docs/browser.md）：设备开关记在令牌上，会话记最后发消息的令牌
    if !has("tokens", "browser")? {
        c.execute_batch("ALTER TABLE tokens ADD COLUMN browser INTEGER NOT NULL DEFAULT 0;")?;
    }
    if !has("sessions", "browser_token")? {
        c.execute_batch("ALTER TABLE sessions ADD COLUMN browser_token TEXT;")?;
    }
    // 会话标题待定（起名时还看不出主题，后面几轮再起）：1；手动改过或已定：0
    if !has("sessions", "title_auto")? {
        c.execute_batch("ALTER TABLE sessions ADD COLUMN title_auto INTEGER NOT NULL DEFAULT 0;")?;
    }
    // 定位（docs/location.md）：0 = 没上报过（旧版本或不支持的客户端）、1 = 允许、2 = 用户关掉了
    if !has("tokens", "location")? {
        c.execute_batch("ALTER TABLE tokens ADD COLUMN location INTEGER NOT NULL DEFAULT 0;")?;
    }
    // 定时任务的笔记、管理会话与数据表（docs/spec.md 8.1、8.2）
    if !has("tasks", "notes")? {
        c.execute_batch("ALTER TABLE tasks ADD COLUMN notes TEXT NOT NULL DEFAULT '';")?;
    }
    if !has("tasks", "origin_session_id")? {
        c.execute_batch("ALTER TABLE tasks ADD COLUMN origin_session_id TEXT;")?;
    }
    c.execute_batch(
        "CREATE TABLE IF NOT EXISTS task_data (
          task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
          tbl TEXT NOT NULL,
          key TEXT NOT NULL,
          data TEXT NOT NULL,
          created_at INTEGER NOT NULL,
          updated_at INTEGER NOT NULL,
          PRIMARY KEY (task_id, tbl, key)
        );",
    )?;
    Ok(())
}

impl Db {
    pub fn open(path: &Path) -> anyhow::Result<Self> {
        // 先用单个连接切成 WAL 并建表，连接池里的连接只设会话级参数（并发切 WAL 会报 database is locked）
        {
            let c = Connection::open(path)?;
            c.execute_batch("PRAGMA busy_timeout=5000; PRAGMA journal_mode=WAL;")?;
            c.execute_batch(SCHEMA)?;
            migrate(&c)?;
        }
        let mgr = SqliteConnectionManager::file(path).with_init(|c| c.execute_batch("PRAGMA busy_timeout=5000; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON;"));
        // 连接按需创建：一开始就并发建 8 个连接，Windows 上会在启动时报几条 database is locked
        let pool = r2d2::Pool::builder().max_size(8).min_idle(Some(1)).build(mgr)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600));
        }
        Ok(Db { pool })
    }

    /// 在阻塞线程池里执行。
    pub async fn call<T, F>(&self, f: F) -> anyhow::Result<T>
    where
        T: Send + 'static,
        F: FnOnce(&mut Connection) -> rusqlite::Result<T> + Send + 'static,
    {
        let pool = self.pool.clone();
        tokio::task::spawn_blocking(move || {
            let mut c = pool.get()?;
            Ok(f(&mut c)?)
        })
        .await?
    }

    pub fn call_sync<T>(&self, f: impl FnOnce(&mut Connection) -> rusqlite::Result<T>) -> anyhow::Result<T> {
        let mut c = self.pool.get()?;
        Ok(f(&mut c)?)
    }
}
