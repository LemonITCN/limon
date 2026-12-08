// 服务器接口的数据结构（docs/api.md；权威定义在 crates/limon-proto/src/api.rs）。字段名与 JSON 一致（snake_case）。

export interface User {
  id: string;
  username: string;
  display_name: string;
  email: string;
  role: string;
}

export interface LoginResult {
  token?: string | null;
  user?: User | null;
  must_change_password?: boolean;
  need_totp?: boolean;
  ticket?: string | null;
}

export interface BiometricKey {
  id: string;
  label: string;
  created_at: number;
  current_device?: boolean;
}

export interface SecurityInfo {
  totp_enabled: boolean;
  /** off / login / launch */
  twofa_mode: string;
  /** totp / biometric */
  launch_method: string;
  lock_after_s: number;
  biometric_keys: BiometricKey[];
}

export interface Me {
  user: User;
  security: SecurityInfo;
  locked: boolean;
  must_change_password?: boolean;
  /** 当前令牌 ID（生物识别解锁要签它） */
  token_id: string;
  /** 服务器配了搜索服务才为 true */
  web_search_available?: boolean;
}

export interface TokenInfo {
  id: string;
  device_name: string;
  platform: string;
  last_ip: string;
  last_seen: number;
  created_at: number;
  current: boolean;
}

export interface EmailPrefs {
  task_done: boolean;
  task_failed: boolean;
  confirm: boolean;
  session_error: boolean;
}

export interface NotifyPrefs {
  email: EmailPrefs;
}

export interface ModelRef {
  provider_id: string;
  model_id: string;
}

export interface ModelInfo {
  provider_id: string;
  provider_name: string;
  model_id: string;
  name: string;
  vision: boolean;
  context: number;
  reasoning: boolean;
  /** 可调的思考等级（模型自己的档位名，由低到高；缺省或空 = 不能调） */
  efforts?: string[];
}

export interface WorkerInfo {
  id: string;
  name: string;
  online: boolean;
  hostname: string;
  os: string;
  arch: string;
  version: string;
  has_gui: boolean;
  max_permission: string;
  last_seen: number;
  mcp_count: number;
  update_version?: string | null;
}

export interface KeyValue {
  key: string;
  value: string;
}

export interface McpTool {
  name: string;
  description: string;
}

export interface McpStatus {
  /** connected / connecting / error / disabled / offline */
  state: string;
  error: string;
  tools: McpTool[];
}

export interface McpServer {
  id: string;
  /** global / user / worker */
  scope: string;
  worker_id?: string | null;
  name: string;
  enabled: boolean;
  trusted: boolean;
  /** stdio / http */
  transport: string;
  command: string;
  args: string[];
  env: KeyValue[];
  cwd: string;
  url: string;
  headers: KeyValue[];
  status: McpStatus;
  /** GET /api/sessions/{sid}/mcp 才有 */
  enabled_in_session?: boolean;
}

export interface McpServerInput {
  name: string;
  enabled: boolean;
  trusted: boolean;
  transport: string;
  command: string;
  args: string[];
  env: KeyValue[];
  cwd: string;
  url: string;
  headers: KeyValue[];
}

export interface ConfirmInfo {
  id: string;
  kind: string;
  tool: string;
  worker_id?: string | null;
  summary: string;
  reason: string;
  expires_at: number;
}

export interface Session {
  id: string;
  /** 所属智能体（空 = 默认智能体 Limon） */
  agent_id?: string | null;
  use_memory?: boolean;
  contribute_memory?: boolean;
  /** 联网搜索（缺省视为开） */
  web_search?: boolean;
  /** 思考等级（空 = 模型默认） */
  reasoning_effort?: string;
  title: string;
  model: ModelRef;
  /** full / confirm / readonly */
  permission: string;
  workers: string[];
  disabled_mcp: string[];
  /** idle / running / waiting_confirm / error */
  status: string;
  /** chat / task */
  source: string;
  task_id?: string | null;
  pinned: boolean;
  created_at: number;
  updated_at: number;
  last_message_preview: string;
  pending_confirm?: ConfirmInfo | null;
}

export interface AttachmentInfo {
  id: string;
  name: string;
  mime: string;
  size: number;
}

export interface ToolCall {
  id: string;
  name: string;
  arguments: string;
  summary: string;
  worker_id?: string | null;
}

export interface Message {
  id: string;
  session_id: string;
  seq: number;
  role: string;
  text: string;
  reasoning: string;
  tool_calls: ToolCall[];
  tool_call_id: string;
  tool_name: string;
  worker_id?: string | null;
  ok: boolean;
  attachments: AttachmentInfo[];
  created_at: number;
  queued?: boolean;
  refs?: FileRef[];
  /**
   * 交互组件（docs/ui-components.md 2）：只在 show_ui 的工具结果消息上。宿主不解读，
   * 消息是 JSON.parse 出来的原始对象，连同这两个字段原样交给渲染器。
   */
  ui?: Object | null;
  /** 用户对交互组件的作答 {ui_id, value}：只在用户消息上，同样原样透传 */
  ui_answer?: Object | null;
}

/** 事件流里的 SessionEvent：原样交给渲染器，宿主只看 kind 与少数字段。 */
export interface SessionEvent {
  kind: string;
  run_id?: string;
  message?: Message;
  status?: string;
  error?: string;
}

export interface Notification {
  id: string;
  /** task_done / task_failed / confirm / session_error */
  kind: string;
  title: string;
  body: string;
  session_id?: string | null;
  task_id?: string | null;
  read: boolean;
  created_at: number;
}

export interface NotificationList {
  items: Notification[];
  unread: number;
}

/** 计划：kind 为 cron / interval / once */
export interface Schedule {
  kind: string;
  expr?: string;
  tz?: string;
  minutes?: number;
  at?: number;
}

export interface TaskNotify {
  on_success: boolean;
  on_failure: boolean;
}

export interface TaskRun {
  id: string;
  task_id: string;
  session_id?: string | null;
  started_at: number;
  finished_at?: number | null;
  /** running / success / failed / skipped / cancelled */
  status: string;
  summary: string;
  error: string;
}

export interface TaskInput {
  name: string;
  workers: string[];
  model: ModelRef;
  prompt: string;
  permission: string;
  disabled_mcp: string[];
  schedule: Schedule;
  missed: string;
  reuse_session: boolean;
  notify: TaskNotify;
  enabled: boolean;
}

export interface Task {
  id: string;
  name: string;
  workers: string[];
  model: ModelRef;
  prompt: string;
  permission: string;
  disabled_mcp: string[];
  schedule: Schedule;
  missed: string;
  reuse_session: boolean;
  notify: TaskNotify;
  enabled: boolean;
  next_run_at?: number | null;
  last_run?: TaskRun | null;
  created_at: number;
}

export interface ServerInfo {
  product: string;
  version: string;
  time: number;
}

/** 事件流 /api/ws 的服务器消息。 */
export interface WsMessage {
  type: string;
  unread?: number;
  session_id?: string;
  event?: SessionEvent;
  session?: Session;
  worker?: WorkerInfo;
  notification?: Notification;
}

// ---------------- 请求体 ----------------

export interface LoginReq {
  username: string;
  password: string;
  device_name: string;
  platform: string;
}

export interface TotpLoginReq {
  ticket: string;
  code: string;
}

export interface CodeReq {
  code: string;
}

export interface PasswordReq {
  old_password: string;
  new_password: string;
}

export interface TotpDisableReq {
  password: string;
  code: string;
}

export interface SecurityReq {
  twofa_mode: string;
  launch_method: string;
  lock_after_s: number;
}

export interface BiometricKeyReq {
  public_key: string;
  label: string;
}

export interface BiometricUnlockReq {
  key_id: string;
  nonce: string;
  signature: string;
}

export interface NonceResp {
  nonce: string;
  token_id: string;
}

export interface KeyIdResp {
  key_id: string;
}

export interface TotpSetupResp {
  secret: string;
  otpauth_url: string;
}

export interface RecoveryCodesResp {
  recovery_codes: string[];
}

export interface ProfileReq {
  display_name: string;
  email: string;
}

export interface NewSessionReq {
  title?: string;
  agent_id?: string;
  use_memory: boolean;
  contribute_memory: boolean;
  web_search: boolean;
  reasoning_effort?: string;
  model: ModelRef;
  permission: string;
  workers: string[];
  disabled_mcp: string[];
}

export interface PatchTitle {
  title: string;
}

export interface PatchPinned {
  pinned: boolean;
}

export interface PatchModel {
  model: ModelRef;
}

export interface PatchPermission {
  permission: string;
}

export interface PatchWorkers {
  workers: string[];
}

export interface PatchDisabledMcp {
  disabled_mcp: string[];
}

export interface SendMessageReq {
  text: string;
  attachments: string[];
  refs: FileRef[];
  deliver_worker?: string;
}

export interface PatchMemoryFlags {
  use_memory: boolean;
  contribute_memory: boolean;
}

export interface PatchWebSearch {
  web_search: boolean;
}

export interface PatchReasoningEffort {
  reasoning_effort: string;
}

/** 交互组件作答 POST /api/sessions/{sid}/ui/{id}/answer 的请求体：value 是渲染器给的作答内容，原样转发。 */
export class UiAnswerReq {
  value: Object | null;

  constructor(value: Object | null) {
    this.value = value;
  }
}

/** 交互组件作答接口的路径。 */
export function uiAnswerPath(sessionId: string, uiId: string): string {
  return '/api/sessions/' + encodeURIComponent(sessionId) + '/ui/' + encodeURIComponent(uiId) + '/answer';
}

export interface ConfirmReq {
  confirm_id: string;
  approve: boolean;
  /** 选项卡片（confirm.choices）的选择，如 once / session / always / deny；没有选项时不带 */
  choice?: string;
}

/**
 * 「填写登录信息」卡片的作答（POST /api/sessions/{sid}/secret，docs/api.md）。
 * 渲染器组好后原样转发；含密码，不写日志、不存盘。
 */
export interface SecretAnswer {
  confirm_id: string;
  credential_id?: string;
  username?: string;
  password?: string;
  save: boolean;
  /** 其他字段：secret.fields 里的序号（从 0 起）→ 值 */
  values: Record<string, string>;
}

/** 保存的网站账号（GET /api/me/credentials，不含密码）。 */
export interface SavedCredential {
  id: string;
  /** 主机名:端口（默认端口不写） */
  origin: string;
  username: string;
  created_at: number;
  last_used_at: number;
}

export interface ReadNotificationsReq {
  ids?: string[];
  all?: boolean;
}

export interface RunTaskResp {
  session_id: string;
}

export interface UploadResp {
  id: string;
  name: string;
  mime: string;
  size: number;
}

// ---------------- 智能体、Skills、记忆、指令（docs/api.md 11） ----------------

export interface Capabilities {
  computer: boolean;
  web: boolean;
  draw: boolean;
  memory: boolean;
}

export interface AgentInput {
  name: string;
  icon: string;
  color: string;
  description: string;
  prompt: string;
  model?: ModelRef | null;
  permission?: string | null;
  capabilities: Capabilities;
  /** null = 我能用的服务器 MCP 都可以 */
  mcp: string[] | null;
  /** null = 我启用的 Skills 都可以 */
  skills: string[] | null;
  workers: string[];
  greeting: string;
  examples: string[];
  all_users: boolean;
  users: string[];
}

export interface AgentDef extends AgentInput {
  id: string;
  /** global / user */
  scope: string;
  created_at: number;
  updated_at: number;
  editable: boolean;
}

export interface SkillFile {
  path: string;
  size: number;
}

export interface SkillInput {
  name: string;
  title: string;
  description: string;
  body: string;
  all_users: boolean;
  users: string[];
}

export interface Skill extends SkillInput {
  id: string;
  scope: string;
  files: SkillFile[];
  enabled: boolean;
  editable: boolean;
  created_at: number;
  updated_at: number;
}

export interface EnabledReq {
  enabled: boolean;
}

export interface IdResp {
  id: string;
}

export interface MemoryInput {
  /** user / feedback / project / reference */
  type: string;
  title: string;
  content: string;
  /** 空 / null = 共享 */
  agent_id?: string | null;
  pinned: boolean;
}

export interface Memory extends MemoryInput {
  id: string;
  /** user / model / background / manual */
  source: string;
  session_id?: string | null;
  created_at: number;
  updated_at: number;
  last_used_at: number;
}

export interface MemoryPatch {
  type: string;
  title: string;
  content: string;
  pinned: boolean;
  /** "" = 改为共享 */
  agent_id: string;
}

export interface MemorySettings {
  auto: boolean;
  background: boolean;
  server_enabled?: boolean;
  server_background?: boolean;
}

export interface MemorySettingsReq {
  auto: boolean;
  background: boolean;
}

export interface Instructions {
  instructions: string;
}

// ---------------- 引用 worker 上的文件（docs/api.md 12） ----------------

export interface FileRef {
  worker_id: string;
  path: string;
  is_dir: boolean;
}

export interface FsEntry {
  name: string;
  path: string;
  is_dir: boolean;
  size: number;
  modified: number;
  is_drive: boolean;
}

export interface FsListing {
  path: string;
  parent?: string | null;
  entries: FsEntry[];
  truncated: boolean;
  home: string;
}
