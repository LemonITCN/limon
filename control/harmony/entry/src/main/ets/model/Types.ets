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
}

export interface ConfirmReq {
  confirm_id: string;
  approve: boolean;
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
