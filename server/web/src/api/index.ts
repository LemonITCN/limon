// 后台接口（权威定义见 server/src/admin.rs）。
import { del, get, post, put, request } from './http'

export * from './http'

// ---------------- 类型 ----------------

export type Role = 'admin' | 'user'
export type Permission = 'readonly' | 'confirm' | 'full'

export interface PublicUser {
  id: string
  username: string
  display_name: string
  email: string
  role: Role
  disabled: boolean
}

export interface ModelRef {
  provider_id: string
  model_id: string
}

export interface AdminUser extends PublicUser {
  totp_enabled: boolean
  twofa_mode: 'off' | 'login' | 'launch'
  must_change_password: boolean
  workers: string[]
  models: { all: boolean; list: ModelRef[] }
  last_login_at: number
  created_at: number
}

export interface UserInput {
  username?: string
  password?: string
  display_name: string
  email: string
  role: Role
  disabled: boolean
  workers: string[]
  models: { all: boolean; list: ModelRef[] }
}

export interface Worker {
  id: string
  name: string
  online: boolean
  hostname: string
  os: string
  arch: string
  version: string
  has_gui: boolean
  max_permission: Permission
  last_seen: number
  mcp_count: number
  update_version: string | null
  admin_max_permission: Permission
  local_max_permission: Permission
  last_ip: string
  created_at: number
  users: string[]
}

export interface Enrollment {
  id: string
  name: string
  users: string[]
  created_by: string
  created_at: number
  expires_at: number
  used_by: string | null
}

export interface KeyValue {
  key: string
  value: string
}

export interface McpInput {
  name: string
  enabled: boolean
  trusted: boolean
  transport: 'stdio' | 'http'
  command: string
  args: string[]
  env: KeyValue[]
  cwd: string
  url: string
  headers: KeyValue[]
  all_users?: boolean
  users?: string[]
}

export interface McpServer extends McpInput {
  id: string
  scope: 'global' | 'user' | 'worker'
  worker_id: string | null
  owner_id?: string | null
  status: { state: string; error: string; tools: { name: string; description: string }[] }
}

export interface ProviderModel {
  model_id: string
  name: string
  vision: boolean
  context: number
  reasoning: boolean
  supported: boolean
  enabled: boolean
  kind: 'chat' | 'image'
  manual: boolean
}

export interface Provider {
  id: string
  name: string
  kind: 'opencode_go' | 'volcengine'
  kind_label: string
  base_url: string
  key_hint: string
  created_at: number
  refreshed_at: number
  refresh_error: string
  models: ProviderModel[]
}

export interface Session {
  id: string
  title: string
  model: ModelRef
  permission: Permission
  workers: string[]
  status: 'idle' | 'running' | 'waiting_confirm' | 'error'
  source: 'chat' | 'task'
  task_id: string | null
  pinned: boolean
  created_at: number
  updated_at: number
  last_message_preview: string
  user_id: string
  username: string | null
  message_count: number
}

export interface ToolCall {
  id: string
  name: string
  arguments: string
  summary: string
  worker_id: string | null
}

export interface Message {
  id: string
  session_id: string
  seq: number
  role: 'user' | 'assistant' | 'tool' | 'compaction' | 'notice'
  text: string
  reasoning: string
  tool_calls: ToolCall[]
  tool_call_id: string
  tool_name: string
  worker_id: string | null
  ok: boolean
  attachments: { id: string; name: string; mime: string; size: number }[]
  model: ModelRef | null
  usage: { prompt: number; completion: number } | null
  created_at: number
  refs?: { worker_id: string; path: string; is_dir: boolean }[]
  delivered?: { attachment_id: string; worker_id: string; path: string; ok: boolean; error: string }[]
}

export type Schedule = { kind: 'cron'; expr: string; tz: string } | { kind: 'interval'; minutes: number } | { kind: 'once'; at: number }

export interface Task {
  id: string
  name: string
  workers: string[]
  model: ModelRef
  prompt: string
  permission: Permission
  schedule: Schedule
  missed: string
  reuse_session: boolean
  notify: { on_success: boolean; on_failure: boolean }
  enabled: boolean
  next_run_at: number | null
  last_run: { id: string; status: string; started_at: number; finished_at: number | null; summary: string; error: string; session_id: string | null } | null
  created_at: number
  user_id: string
  /** 任务笔记（markdown） */
  notes?: string
  origin_session_id?: string | null
  tables?: TaskTable[]
}

export interface TaskTable {
  name: string
  rows: number
}

export interface TaskDataRow {
  key: string
  data: Record<string, unknown>
  updated_at: number
}

export interface UsageRow {
  key: string
  prompt: number
  completion: number
  calls: number
}

export interface AuditEntry {
  id: number
  at: number
  actor: string
  action: string
  target: string
  detail: string
  ip: string
}

export interface Retention {
  mode: 'forever' | 'days' | 'count' | 'size'
  days: number
  count: number
  size_gb: number
}

export interface Settings {
  public_host: string
  smtp: { host: string; port: number; security: 'starttls' | 'tls' | 'none'; username: string; has_password: boolean; from: string }
  retention: Retention
  default_image_model: ModelRef | null
  update_check_hours: number
  update_github_repo: string
  audit_retention_days: number
  global_instructions: string
  memory: { enabled: boolean; background: boolean; idle_minutes: number; model: ModelRef | null }
  max_upload_mb: number
}

export interface Capabilities {
  computer: boolean
  web: boolean
  draw: boolean
  memory: boolean
}

export interface AgentInput {
  name: string
  icon: string
  color: string
  description: string
  prompt: string
  model: ModelRef | null
  permission: Permission | null
  capabilities: Capabilities
  /** null = 用户能用的服务器 MCP 都可以 */
  mcp: string[] | null
  /** null = 用户启用的 Skills 都可以 */
  skills: string[] | null
  workers: string[]
  greeting: string
  examples: string[]
  all_users: boolean
  users: string[]
}

export interface AgentDef extends AgentInput {
  id: string
  scope: string
  created_at: number
  updated_at: number
}

export interface SkillInput {
  name: string
  title: string
  description: string
  body: string
  all_users: boolean
  users: string[]
}

export interface SkillOwner {
  id: string
  username: string
  display_name: string
}

export interface Skill extends SkillInput {
  id: string
  scope: string
  /** 个人 Skill 的主人 */
  owner?: SkillOwner
  files: { path: string; size: number }[]
  created_at: number
  updated_at: number
}

export interface Storage {
  attachments_bytes: number
  database_bytes: number
  users: { username: string; sessions: number; bytes: number }[]
}

export interface ServerInfo {
  version: string
  fingerprint: string
  self_signed: boolean
  client_address: string
  data_dir: string
  port: number
  public_port: number
  behind_proxy: boolean
  latest_version: string | null
  update_error: string | null
}

export interface Overview {
  users: number
  workers: number
  workers_online: number
  sessions: number
  running: number
  clients_online: number
  tokens_24h: { prompt: number; completion: number }
  version: string
  latest_version: string | null
}

export interface TotpBind {
  ticket: string
  secret: string
  otpauth_url: string
}

export interface LoginDone {
  csrf: string
  user: PublicUser
  must_change_password?: boolean
  recovery_codes?: string[]
}

// ---------------- 初始化与登录 ----------------

const quiet = { noAuthRedirect: true, silent: true }

export const setupState = () => get<{ needs_setup: boolean; fingerprint: string; version: string }>('/setup/state', undefined, quiet)
export const setupAdmin = (setup_token: string, username: string, password: string) =>
  post<TotpBind>('/setup/admin', { setup_token, username, password }, quiet)
export const setupTotp = (ticket: string, code: string) => post<LoginDone>('/setup/totp', { ticket, code }, quiet)

export const login = (username: string, password: string) =>
  post<{ ticket: string; bind: boolean; secret?: string; otpauth_url?: string }>('/admin/login', { username, password }, quiet)
export const loginTotp = (ticket: string, code: string) => post<LoginDone>('/admin/login/totp', { ticket, code }, quiet)
export const logout = () => post('/admin/logout', {}, quiet)
export const me = () => get<{ user: PublicUser; csrf: string; must_change_password?: boolean }>('/admin/me', undefined, quiet)
export const changePassword = (old_password: string, new_password: string, silent = false) =>
  post('/admin/me/password', { old_password, new_password }, silent ? { silent: true } : {})
export const newRecoveryCodes = () => post<{ recovery_codes: string[] }>('/admin/me/recovery-codes')

// ---------------- 概览、服务器 ----------------

export const overview = () => get<Overview>('/admin/overview')
export const serverInfo = () => get<ServerInfo>('/admin/server')
export const serverUpdate = () => post<{ updated: boolean; version?: string; message: string }>('/admin/server/update')

// ---------------- 用户 ----------------

export const users = () => get<AdminUser[]>('/admin/users')
export const createUser = (u: UserInput) => post<{ id: string }>('/admin/users', u)
export const updateUser = (id: string, u: UserInput) => put('/admin/users/' + id, u)
export const deleteUser = (id: string) => del('/admin/users/' + id)
export const resetPassword = (id: string, password: string) => post(`/admin/users/${id}/reset-password`, { password })
export const reset2fa = (id: string) => post(`/admin/users/${id}/reset-2fa`)
export const revokeTokens = (id: string) => post(`/admin/users/${id}/revoke-tokens`)

// ---------------- worker ----------------

export const workers = () => get<Worker[]>('/admin/workers')
export const updateWorker = (id: string, w: { name: string; max_permission: Permission; users: string[] }) => put('/admin/workers/' + id, w)
export const deleteWorker = (id: string) => del('/admin/workers/' + id)
export const upgradeWorker = (id: string) => post(`/admin/workers/${id}/upgrade`)
export const workerMcp = (id: string) => get<McpServer[]>(`/admin/workers/${id}/mcp`)
export const addWorkerMcp = (id: string, m: McpInput) => post<{ id: string }>(`/admin/workers/${id}/mcp`, m)
export const putWorkerMcp = (id: string, mid: string, m: McpInput) => put(`/admin/workers/${id}/mcp/${mid}`, m)
export const delWorkerMcp = (id: string, mid: string) => del(`/admin/workers/${id}/mcp/${mid}`)

export const enrollments = () => get<Enrollment[]>('/admin/enrollments')
export const createEnrollment = (e: { name: string; users: string[]; ttl_hours: number }) =>
  post<{ id: string; code: string; expires_at: number; command: string }>('/admin/enrollments', e)
export const deleteEnrollment = (id: string) => del('/admin/enrollments/' + id)

// ---------------- 服务器 MCP ----------------

export const serverMcp = (scope?: 'user') => get<McpServer[]>('/admin/mcp', scope ? { scope } : undefined)
export const addServerMcp = (m: McpInput) => post<{ id: string }>('/admin/mcp', m)
export const putServerMcp = (id: string, m: McpInput) => put('/admin/mcp/' + id, m)
export const delServerMcp = (id: string) => del('/admin/mcp/' + id)

// ---------------- 联网搜索 ----------------

export interface SearchProvider {
  id: string
  name: string
  kind: string
  kind_label: string
  key_hint: string
  /** SearXNG 的地址，其余服务商为空 */
  base_url: string
  enabled: boolean
  sort: number
  last_ok_at: number
  last_error: string
  last_error_at: number
  created_at: number
}
export interface SearchTest {
  ok: boolean
  ms?: number
  error?: string
  results: { title: string; url: string; site: string; published: string; content: string }[]
}
export const searchProviders = () => get<{ providers: SearchProvider[]; kinds: { kind: string; label: string }[] }>('/admin/search')
export const addSearchProvider = (p: { kind: string; name: string; api_key: string; base_url?: string }) => post<{ id: string }>('/admin/search', p)
export const updateSearchProvider = (id: string, p: { name?: string; api_key?: string; enabled?: boolean; base_url?: string }) => put('/admin/search/' + id, p)
export const deleteSearchProvider = (id: string) => del('/admin/search/' + id)
export const orderSearchProviders = (ids: string[]) => put('/admin/search/order', { ids })
export const testSearchProvider = (id: string, query: string) => post<SearchTest>(`/admin/search/${id}/test`, { query }, { silent: true })

// ---------------- 供应商 ----------------

export const providers = () => get<Provider[]>('/admin/providers')
export const addProvider = (p: { name: string; kind: string; api_key: string; base_url: string }) =>
  post<{ id: string; refresh_error: string | null }>('/admin/providers', p)
export const updateProvider = (id: string, p: { name: string; api_key: string; base_url: string }) => put('/admin/providers/' + id, p)
export const deleteProvider = (id: string) => del('/admin/providers/' + id)
export const refreshProvider = (id: string) => post<{ count: number }>(`/admin/providers/${id}/refresh`, {}, { silent: true })
export const addModel = (id: string, m: { model_id: string; name?: string; vision: boolean; context?: number; kind: string }) =>
  post(`/admin/providers/${id}/models`, m)
/** 只传要改的字段：enabled / kind / vision / context / name 各自独立 */
export const updateModel = (id: string, modelId: string, patch: Partial<Pick<ProviderModel, 'enabled' | 'kind' | 'vision' | 'context' | 'name'>>) =>
  put(`/admin/providers/${id}/models/${encodeURIComponent(modelId)}`, patch)
export interface ModelTest { ok: boolean; skipped?: boolean; latency_ms?: number; reply?: string; error?: string; message?: string }
export const testModel = (id: string, modelId: string) => post<ModelTest>(`/admin/providers/${id}/models/${encodeURIComponent(modelId)}/test`, {})
export const deleteModel = (id: string, modelId: string) => del(`/admin/providers/${id}/models/${encodeURIComponent(modelId)}`)

// ---------------- 审计与统计 ----------------

export const sessions = (q: { user_id?: string; before?: number; limit?: number }) => get<Session[]>('/admin/sessions', q)
export const sessionMessages = (id: string) => get<Message[]>(`/admin/sessions/${id}/messages`)
export const tasks = () => get<Task[]>('/admin/tasks')
export const getTask = (id: string) => get<Task>(`/admin/tasks/${id}`)
export const putTaskNotes = (id: string, notes: string) => put(`/admin/tasks/${id}/notes`, { notes })
export const taskTables = (id: string) => get<{ tables: TaskTable[] }>(`/admin/tasks/${id}/data`)
export const taskRows = (id: string, q: { table: string; q?: string; limit?: number; offset?: number }) => get<{ rows: TaskDataRow[]; total: number }>(`/admin/tasks/${id}/data`, q)
export const putTaskRows = (id: string, table: string, rows: { key: string; data: Record<string, unknown> }[]) => put<{ written: number }>(`/admin/tasks/${id}/data`, { table, rows })
export const deleteTaskRows = (id: string, table: string, keys: string[]) => post<{ deleted: number }>(`/admin/tasks/${id}/data/delete`, { table, keys })
export const dropTaskTable = (id: string, table: string) => post<{ deleted: number }>(`/admin/tasks/${id}/data/delete`, { table, all: true })
export const renameTaskTable = (id: string, table: string, to: string) => post(`/admin/tasks/${id}/data/rename`, { table, to })
export const usage = (q: { group: string; from?: number; to?: number }) => get<UsageRow[]>('/admin/usage', q)
export const audit = (q: { before?: number; limit?: number }) => get<AuditEntry[]>('/admin/audit', q)

// ---------------- 设置 ----------------

export const getSettings = () => get<Settings>('/admin/settings')
export const putSettings = (s: Record<string, unknown>) => put<Settings>('/admin/settings', s)
export const smtpTest = (to: string) => post('/admin/settings/smtp-test', { to })
export const storage = () => get<Storage>('/admin/storage')

// ---------------- 智能体、Skills ----------------

export const agents = () => get<AgentDef[]>('/admin/agents')
export const createAgent = (a: AgentInput) => post<{ id: string }>('/admin/agents', a)
export const updateAgent = (id: string, a: AgentInput) => put('/admin/agents/' + id, a)
export const deleteAgent = (id: string) => del('/admin/agents/' + id)

/** scope：global 全局 Skill（默认）；user 所有用户的个人 Skill（带 owner） */
export const skills = (scope: 'global' | 'user' = 'global') => get<Skill[]>('/admin/skills', { scope })
export const getSkill = (id: string) => get<Skill>('/admin/skills/' + id)
/** 带 ownerId 时建为该用户的个人 Skill */
export const createSkill = (s: SkillInput, ownerId?: string) => post<{ id: string }>('/admin/skills', ownerId ? { ...s, scope: 'user', owner_id: ownerId } : s)
export const updateSkill = (id: string, s: SkillInput) => put('/admin/skills/' + id, s)
export const deleteSkill = (id: string) => del('/admin/skills/' + id)
/** 带 ownerId 时导入为该用户的个人 Skill */
export const importSkill = (zip: Blob, ownerId?: string) => request<{ id: string }>('POST', '/admin/skills/import', { raw: zip, query: ownerId ? { owner_id: ownerId } : undefined })
const filePath = (p: string) => p.split('/').map(encodeURIComponent).join('/')
export const putSkillFile = (id: string, path: string, data: Blob) => request('PUT', `/admin/skills/${id}/files/${filePath(path)}`, { raw: data })
export const deleteSkillFile = (id: string, path: string) => del(`/admin/skills/${id}/files/${filePath(path)}`)
export const skillExportUrl = (id: string) => `/api/admin/skills/${id}/export`
export const skillFileUrl = (id: string, path: string) => `/api/admin/skills/${id}/files/${filePath(path)}`
