// 网页聊天用的普通用户接口（docs/api.md 2–7、11–12）。登录令牌在 HttpOnly Cookie limon_web 里，
// 写请求带 X-Limon-CSRF（http.ts 按路径自动区分管理后台与网页聊天）。
import { ApiError, csrfOf, del, get, post, put, request } from '@/api/http'
import type { ModelRef, Permission } from '@/api'

export type { ModelRef, Permission }

const WEB = { 'X-Limon-Web': '1' }
const quiet = { noAuthRedirect: true, silent: true }

// ---------------- 类型 ----------------

export interface User {
  id: string
  username: string
  display_name: string
  email: string
  role: 'admin' | 'user'
  disabled: boolean
}

export type TwofaMode = 'off' | 'login' | 'launch'

export interface Me {
  user: User
  security: { totp_enabled: boolean; twofa_mode: TwofaMode; launch_method: 'totp' | 'biometric'; lock_after_s: number; biometric_keys: { id: string; label: string; created_at: number }[] }
  locked: boolean
  must_change_password: boolean
  token_id: string
  max_upload_mb: number
  /** 服务器配了联网搜索服务 */
  web_search_available?: boolean
  csrf?: string
}

export interface LoginResult {
  user?: User
  must_change_password?: boolean
  need_totp?: boolean
  ticket?: string
  csrf?: string
}

export interface TokenInfo {
  id: string
  device_name: string
  platform: string
  last_ip: string
  last_seen: number
  created_at: number
  current: boolean
}

export interface ModelInfo {
  provider_id: string
  provider_name: string
  model_id: string
  name: string
  vision: boolean
  context: number
  reasoning: boolean
  kind: 'chat' | 'image'
  /** 可调的思考等级（模型自己的档位名，由低到高）；空 / 没有 = 不能调 */
  efforts?: string[]
}

export interface WorkerInfo {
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
  update_version?: string | null
}

export interface McpStatus {
  state: string
  error: string
  tools: { name: string; description: string }[]
}

export interface McpServer {
  id: string
  scope: 'global' | 'user' | 'worker'
  worker_id: string | null
  name: string
  enabled: boolean
  trusted: boolean
  transport: 'stdio' | 'http'
  command: string
  args: string[]
  env: { key: string; value: string }[]
  cwd: string
  url: string
  headers: { key: string; value: string }[]
  status: McpStatus
}

export interface SessionMcp {
  id: string
  scope: string
  worker_id: string | null
  name: string
  enabled: boolean
  status: McpStatus
  enabled_in_session?: boolean
}

export interface ConfirmInfo {
  id: string
  kind: 'danger' | 'use_worker' | string
  tool: string
  worker_id?: string | null
  summary: string
  reason: string
  expires_at: number
}

export interface Session {
  id: string
  agent_id: string | null
  use_memory: boolean
  contribute_memory: boolean
  web_search: boolean
  /** 思考等级（空 = 模型默认） */
  reasoning_effort?: string
  title: string
  model: ModelRef
  permission: Permission
  workers: string[]
  disabled_mcp: string[]
  status: 'idle' | 'running' | 'waiting_confirm' | 'error'
  source: 'chat' | 'task'
  task_id: string | null
  pinned: boolean
  created_at: number
  updated_at: number
  last_message_preview: string
  pending_confirm: ConfirmInfo | null
}

export interface FileRef {
  worker_id: string
  path: string
  is_dir: boolean
}

export interface Attachment {
  id: string
  name: string
  mime: string
  size: number
}

/** 交互组件（docs/ui-components.md 2），只出现在 show_ui 的工具结果消息上 */
export interface UiBlock {
  id: string
  key?: string
  component: Record<string, unknown>
  interactive: boolean
  answer: unknown
  answer_text: string
  answered_at: number
}

export interface Message {
  id: string
  session_id: string
  seq: number
  role: 'user' | 'assistant' | 'tool' | 'compaction' | 'notice'
  text: string
  attachments: Attachment[]
  queued?: boolean
  /** 插话（queued 时）：这一轮下一步就读到；否则排队到这一轮结束 */
  steer?: boolean
  refs?: FileRef[]
  /** 交互组件（工具结果消息） */
  ui?: UiBlock | null
  /** 用户在交互组件上的作答（用户消息） */
  ui_answer?: { ui_id: string; value: unknown } | null
  created_at: number
  [k: string]: unknown
}

export type SessionEvent = { kind: string; [k: string]: unknown }

export interface Notification {
  id: string
  kind: 'task_done' | 'task_failed' | 'confirm' | 'session_error' | string
  title: string
  body: string
  session_id: string | null
  task_id: string | null
  read: boolean
  created_at: number
}

export type Schedule = { kind: 'cron'; expr: string; tz: string } | { kind: 'interval'; minutes: number } | { kind: 'once'; at: number }

export interface TaskInput {
  name: string
  workers: string[]
  model: ModelRef
  prompt: string
  permission: Permission
  disabled_mcp: string[]
  schedule: Schedule
  missed: 'catch_up' | 'skip'
  reuse_session: boolean
  notify: { on_success: boolean; on_failure: boolean }
  enabled: boolean
}

export interface TaskRun {
  id: string
  task_id: string
  session_id: string | null
  started_at: number
  finished_at: number | null
  status: 'running' | 'success' | 'failed' | 'skipped' | 'cancelled'
  summary: string
  error: string
}

export interface Task extends TaskInput {
  id: string
  next_run_at: number | null
  last_run: TaskRun | null
  created_at: number
  /** 任务笔记（AI 每次执行可读写，用户也可以手动改） */
  notes?: string
  /** 数据存储的表概况 */
  tables?: TaskTable[]
}

export interface TaskTable {
  name: string
  rows: number
}

export interface TaskDataRow {
  key: string
  data: unknown
  updated_at: number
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
  mcp: string[] | null
  skills: string[] | null
  workers: string[]
  greeting: string
  examples: string[]
}

export interface AgentDef extends AgentInput {
  id: string
  scope: 'global' | 'user' | string
  editable: boolean
  created_at: number
  updated_at: number
}

export interface SkillInput {
  name: string
  title: string
  description: string
  body: string
}

export interface Skill extends SkillInput {
  id: string
  scope: 'global' | 'user' | string
  files: { path: string; size: number }[]
  enabled: boolean
  editable: boolean
  created_at: number
  updated_at: number
}

export type MemoryType = 'user' | 'feedback' | 'project' | 'reference'

export interface MemoryInput {
  type: MemoryType
  title: string
  content: string
  agent_id: string | null
  pinned: boolean
}

export interface Memory extends MemoryInput {
  id: string
  source: 'user' | 'model' | 'background' | 'manual' | string
  session_id: string | null
  created_at: number
  updated_at: number
  last_used_at: number
}

export interface FsEntry {
  name: string
  path: string
  is_dir: boolean
  size: number
  modified: number
  is_drive: boolean
}

export interface FsListing {
  path: string
  parent: string | null
  entries: FsEntry[]
  truncated: boolean
  home: string
}

// ---------------- 登录与账号 ----------------

export const serverInfo = () => get<{ product: string; version: string; time: number }>('/info', undefined, quiet)
export const setupState = () => get<{ needs_setup: boolean; fingerprint: string; version: string }>('/setup/state', undefined, quiet)

export const login = (username: string, password: string, device_name: string) =>
  request<LoginResult>('POST', '/auth/login', { body: { username, password, device_name, platform: 'web' }, headers: WEB, ...quiet })
// 扫码登录：电脑端申请二维码，手机扫码确认后轮询拿到与 login 相同的结果
export interface QrLogin {
  id: string
  code: string
  poll_key: string
  expires_at: number
}
export type QrPoll = LoginResult & { status: 'pending' | 'scanned' | 'denied' | 'expired' | 'approved'; user?: User | { username: string; display_name: string } }
export const qrLogin = (device_name: string) => request<QrLogin>('POST', '/auth/qr', { body: { device_name, platform: 'web' }, headers: WEB, ...quiet })
export const qrPoll = (id: string, key: string) => request<QrPoll>('GET', `/auth/qr/${encodeURIComponent(id)}`, { query: { key }, headers: WEB, ...quiet })
export const loginTotp = (ticket: string, code: string) => request<LoginResult>('POST', '/auth/login/totp', { body: { ticket, code }, headers: WEB, ...quiet })
export const logout = () => post('/auth/logout', {}, quiet)
export const lock = () => post('/auth/lock', {}, quiet)
export const unlock = (code: string) => post('/auth/unlock', { code }, quiet)
export const me = () => get<Me>('/me', undefined, quiet)
export const patchMe = (b: { display_name?: string; email?: string }) => request<Me>('PATCH', '/me', { body: b })
export const changePassword = (old_password: string, new_password: string) => post('/me/password', { old_password, new_password }, { silent: true })
export const totpSetup = () => post<{ secret: string; otpauth_url: string }>('/me/totp/setup')
export const totpEnable = (code: string) => post<{ recovery_codes: string[] }>('/me/totp/enable', { code }, { silent: true })
export const totpDisable = (password: string, code: string) => post('/me/totp/disable', { password, code }, { silent: true })
export const putSecurity = (b: { twofa_mode: TwofaMode; launch_method: 'totp' | 'biometric'; lock_after_s: number }) => put('/me/security', b)
export const tokens = () => get<TokenInfo[]>('/me/tokens')
export const deleteToken = (id: string) => del('/me/tokens/' + id)

/** 保存的网站账号（worker 内置浏览器，docs/worker-browser.md 3.5）；不含密码 */
export interface SavedCredential {
  id: string
  origin: string
  username: string
  created_at: number
  last_used_at: number | null
}
export const credentials = () => get<SavedCredential[]>('/me/credentials')
export const deleteCredential = (id: string) => del('/me/credentials/' + encodeURIComponent(id))
export interface NotifyPrefs {
  email: { task_done: boolean; task_failed: boolean; confirm: boolean; session_error: boolean }
}
export const notifyPrefs = () => get<NotifyPrefs>('/me/notify-prefs')
export const putNotifyPrefs = (p: NotifyPrefs) => put('/me/notify-prefs', p)

// ---------------- 模型、worker、MCP ----------------

export const models = () => get<ModelInfo[]>('/models')
export const workers = () => get<WorkerInfo[]>('/workers')
export const workerFs = (id: string, path: string) => get<FsListing>(`/workers/${id}/fs`, { path }, { silent: true })
export const workerMcp = (id: string) => get<McpServer[]>(`/workers/${id}/mcp`)
export const myMcp = () => get<McpServer[]>('/mcp')
export type McpInput = Pick<McpServer, 'name' | 'enabled' | 'trusted' | 'transport' | 'command' | 'args' | 'env' | 'cwd' | 'url' | 'headers'>
export const addMyMcp = (m: McpInput) => post<McpServer>('/mcp', m)
export const putMyMcp = (id: string, m: McpInput) => put('/mcp/' + id, m)
export const delMyMcp = (id: string) => del('/mcp/' + id)
export const addWorkerMcp = (wid: string, m: McpInput) => post<McpServer>(`/workers/${wid}/mcp`, m)
export const putWorkerMcp = (wid: string, id: string, m: McpInput) => put(`/workers/${wid}/mcp/${id}`, m)
export const delWorkerMcp = (wid: string, id: string) => del(`/workers/${wid}/mcp/${id}`)

// ---------------- 会话 ----------------

export interface NewSession {
  model: ModelRef
  permission?: Permission
  workers?: string[]
  disabled_mcp?: string[]
  agent_id?: string
  use_memory?: boolean
  contribute_memory?: boolean
  web_search?: boolean
  reasoning_effort?: string
}

export const sessions = (before?: number, limit = 50) => get<Session[]>('/sessions', { before, limit })
export const createSession = (b: NewSession) => post<Session>('/sessions', b)
export const getSession = (id: string) => get<Session>('/sessions/' + id)
export const patchSession = (id: string, b: Partial<Pick<Session, 'title' | 'model' | 'permission' | 'pinned' | 'workers' | 'disabled_mcp' | 'use_memory' | 'contribute_memory' | 'web_search' | 'reasoning_effort'>>) =>
  request<Session>('PATCH', '/sessions/' + id, { body: b })
export const deleteSession = (id: string) => del('/sessions/' + id)
export const sessionMcp = (id: string) => get<SessionMcp[]>(`/sessions/${id}/mcp`)
export const messagesBefore = (id: string, before: number, limit: number) => get<Message[]>(`/sessions/${id}/messages`, { before_seq: before, limit })
export const sendMessage = (id: string, b: { text: string; attachments: string[]; refs?: FileRef[]; deliver_worker?: string; mode?: 'steer' | 'queue' }) => post<Message>(`/sessions/${id}/messages`, b)
/** 作答交互组件：返回生成的用户消息（silent：失败原因交给渲染器显示在组件下方） */
export const answerUi = (sid: string, uiId: string, value: unknown) => post<Message>(`/sessions/${sid}/ui/${encodeURIComponent(uiId)}/answer`, { value }, { silent: true })
export const cancel = (id: string) => post(`/sessions/${id}/cancel`)
/** 回应确认卡片；有选项的卡片带上选中的 choice（docs/api.md） */
export const confirm = (id: string, confirm_id: string, approve: boolean, choice?: string) =>
  post(`/sessions/${id}/confirm`, choice ? { confirm_id, approve, choice } : { confirm_id, approve })
/** 提交「填写登录信息」卡片：answer 由渲染器原样给出（含密码，只经内存发送） */
export const secret = (id: string, answer: Record<string, unknown>) => post(`/sessions/${id}/secret`, answer)
export const attachmentUrl = (id: string, thumb = false) => `/api/attachments/${id}${thumb ? '?thumb=1' : ''}`

/** 上传附件（multipart），带进度回调 */
export function uploadAttachment(file: File, onProgress: (p: number) => void, signal?: AbortSignal): Promise<Attachment> {
  return new Promise((resolve, reject) => {
    const xhr = new XMLHttpRequest()
    xhr.open('POST', '/api/attachments')
    xhr.withCredentials = true
    xhr.setRequestHeader('X-Limon-CSRF', csrfOf('chat'))
    xhr.setRequestHeader('Accept', 'application/json')
    xhr.upload.onprogress = (e) => {
      if (e.lengthComputable) onProgress(e.loaded / e.total)
    }
    xhr.onload = () => {
      let body: any = null
      try {
        body = JSON.parse(xhr.responseText)
      } catch {
        /* 不是 JSON */
      }
      if (xhr.status >= 200 && xhr.status < 300 && body) resolve(body as Attachment)
      else {
        const e = body?.error ?? {}
        reject(new ApiError(xhr.status, e.code ?? 'http_' + xhr.status, e.message || (xhr.status === 413 ? '文件太大' : `上传失败（${xhr.status}）`)))
      }
    }
    xhr.onerror = () => reject(new ApiError(0, 'network', '上传失败，请检查网络'))
    xhr.onabort = () => reject(new ApiError(0, 'aborted', '已取消'))
    signal?.addEventListener('abort', () => xhr.abort())
    const fd = new FormData()
    fd.append('file', file, file.name)
    xhr.send(fd)
  })
}

// ---------------- 定时任务、通知 ----------------

export const tasks = () => get<Task[]>('/tasks')
export const createTask = (t: TaskInput) => post<Task>('/tasks', t)
export const updateTask = (id: string, t: TaskInput) => put<Task>('/tasks/' + id, t)
export const deleteTask = (id: string) => del('/tasks/' + id)
export const runTask = (id: string) => post<{ session_id: string }>(`/tasks/${id}/run`)
export const taskRuns = (id: string) => get<TaskRun[]>(`/tasks/${id}/runs`, { limit: 50 })
export const putTaskNotes = (id: string, notes: string) => put<{ ok: boolean }>(`/tasks/${id}/notes`, { notes })
/** 数据存储：表的概况 */
export const taskTables = (id: string) => get<{ tables: TaskTable[] }>(`/tasks/${id}/data`)
/** 数据存储：一张表的一页行（按更新时间倒序，q 过滤 key 或内容） */
export const taskRows = (id: string, table: string, q: { q?: string; limit?: number; offset?: number } = {}) =>
  get<{ rows: TaskDataRow[]; total: number }>(`/tasks/${id}/data`, { table, ...q })
/** 按 key 新增或整行替换；data 必须是 JSON 对象 */
export const putTaskRows = (id: string, table: string, rows: { key: string; data: Record<string, unknown> }[]) =>
  put<{ written: number }>(`/tasks/${id}/data`, { table, rows })
/** 删行（keys）或删整张表（all） */
export const deleteTaskRows = (id: string, b: { table: string; keys?: string[]; all?: boolean }) => post<{ deleted: number }>(`/tasks/${id}/data/delete`, b)
export const renameTaskTable = (id: string, table: string, to: string) => post<{ ok: boolean }>(`/tasks/${id}/data/rename`, { table, to })

export const notifications = (before?: number) => get<{ items: Notification[]; unread: number }>('/notifications', { before, limit: 50 })
export const readNotifications = (b: { ids?: string[]; all?: boolean }) => post('/notifications/read', b)

// ---------------- 智能体、Skills、记忆、指令 ----------------

export const agents = () => get<AgentDef[]>('/agents')
export const createAgent = (a: AgentInput) => post<AgentDef>('/agents', a)
export const updateAgent = (id: string, a: AgentInput) => put('/agents/' + id, a)
export const deleteAgent = (id: string) => del('/agents/' + id)

export const skills = () => get<Skill[]>('/skills')
export const getSkill = (id: string) => get<Skill>('/skills/' + id)
export const createSkill = (s: SkillInput) => post<{ id: string }>('/skills', s)
export const updateSkill = (id: string, s: SkillInput) => put('/skills/' + id, s)
export const deleteSkill = (id: string) => del('/skills/' + id)
export const setSkillEnabled = (id: string, enabled: boolean) => put(`/skills/${id}/enabled`, { enabled })
export const importSkill = (zip: Blob) => request<{ id: string }>('POST', '/skills/import', { raw: zip })
const filePath = (p: string) => p.split('/').map(encodeURIComponent).join('/')
export const putSkillFile = (id: string, path: string, data: Blob) => request('PUT', `/skills/${id}/files/${filePath(path)}`, { raw: data })
export const deleteSkillFile = (id: string, path: string) => del(`/skills/${id}/files/${filePath(path)}`)
export const skillExportUrl = (id: string) => `/api/skills/${id}/export`
export const skillFileUrl = (id: string, path: string) => `/api/skills/${id}/files/${filePath(path)}`

export const memories = (q: { q?: string; type?: string; agent_id?: string } = {}) => get<Memory[]>('/memories', q)
export const createMemory = (m: MemoryInput) => post<Memory>('/memories', m)
export const updateMemory = (id: string, m: Partial<Omit<MemoryInput, 'agent_id'>> & { agent_id?: string }) => put<Memory>('/memories/' + id, m)
export const deleteMemory = (id: string) => del('/memories/' + id)
export const clearMemories = () => post('/memories/clear')
export const memorySettings = () => get<{ auto: boolean; background: boolean; server_enabled: boolean; server_background: boolean }>('/me/memory-settings')
export const putMemorySettings = (b: { auto: boolean; background: boolean }) => put('/me/memory-settings', b)
export const instructions = () => get<{ instructions: string }>('/me/instructions')
export const putInstructions = (instructions: string) => put('/me/instructions', { instructions })
