package cn.lemonit.limon.data

import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject

// 接口数据结构（权威定义在 crates/limon-proto/src/api.rs，见 docs/api.md）。字段都给默认值，服务器加字段不影响解析。

val LimonJson = Json {
    ignoreUnknownKeys = true
    explicitNulls = false
    encodeDefaults = true
    coerceInputValues = true
}

@Serializable
data class User(
    val id: String = "",
    val username: String = "",
    @SerialName("display_name") val displayName: String = "",
    val email: String = "",
    val role: String = "user",
    val disabled: Boolean = false,
) {
    val shownName: String get() = displayName.ifBlank { username }
}

@Serializable
data class LoginResult(
    val token: String? = null,
    val user: User? = null,
    @SerialName("must_change_password") val mustChangePassword: Boolean = false,
    @SerialName("need_totp") val needTotp: Boolean = false,
    val ticket: String? = null,
)

@Serializable
data class BiometricKey(
    val id: String = "",
    val label: String = "",
    @SerialName("created_at") val createdAt: Long = 0,
    @SerialName("current_device") val currentDevice: Boolean = false,
)

@Serializable
data class SecurityInfo(
    @SerialName("totp_enabled") val totpEnabled: Boolean = false,
    /** off / login / launch */
    @SerialName("twofa_mode") val twofaMode: String = "off",
    /** totp / biometric */
    @SerialName("launch_method") val launchMethod: String = "totp",
    @SerialName("lock_after_s") val lockAfterS: Long = 300,
    @SerialName("biometric_keys") val biometricKeys: List<BiometricKey> = emptyList(),
)

@Serializable
data class Me(
    val user: User = User(),
    val security: SecurityInfo = SecurityInfo(),
    val locked: Boolean = false,
    @SerialName("must_change_password") val mustChangePassword: Boolean = false,
)

@Serializable
data class TokenInfo(
    val id: String = "",
    @SerialName("device_name") val deviceName: String = "",
    val platform: String = "",
    @SerialName("last_ip") val lastIp: String = "",
    @SerialName("last_seen") val lastSeen: Long = 0,
    @SerialName("created_at") val createdAt: Long = 0,
    val current: Boolean = false,
)

@Serializable
data class EmailPrefs(
    @SerialName("task_done") val taskDone: Boolean = false,
    @SerialName("task_failed") val taskFailed: Boolean = true,
    val confirm: Boolean = true,
    @SerialName("session_error") val sessionError: Boolean = false,
)

@Serializable
data class NotifyPrefs(val email: EmailPrefs = EmailPrefs())

@Serializable
data class ModelRef(
    @SerialName("provider_id") val providerId: String = "",
    @SerialName("model_id") val modelId: String = "",
) {
    val isEmpty: Boolean get() = providerId.isEmpty() || modelId.isEmpty()
}

@Serializable
data class ModelInfo(
    @SerialName("provider_id") val providerId: String = "",
    @SerialName("provider_name") val providerName: String = "",
    @SerialName("model_id") val modelId: String = "",
    val name: String = "",
    val vision: Boolean = false,
    val context: Long = 0,
    val reasoning: Boolean = false,
    /** chat / image（画图模型） */
    val kind: String = "chat",
) {
    val ref: ModelRef get() = ModelRef(providerId, modelId)
    val shownName: String get() = name.ifBlank { modelId }
}

@Serializable
data class WorkerInfo(
    val id: String = "",
    val name: String = "",
    val online: Boolean = false,
    val hostname: String = "",
    val os: String = "",
    val arch: String = "",
    val version: String = "",
    @SerialName("has_gui") val hasGui: Boolean = false,
    @SerialName("max_permission") val maxPermission: String = "full",
    @SerialName("last_seen") val lastSeen: Long = 0,
    @SerialName("mcp_count") val mcpCount: Long = 0,
    @SerialName("update_version") val updateVersion: String? = null,
)

@Serializable
data class KeyValue(val key: String = "", val value: String = "")

@Serializable
data class McpToolInfo(val name: String = "", val description: String = "")

@Serializable
data class McpStatus(
    /** connected / connecting / error / disabled / offline */
    val state: String = "",
    val error: String = "",
    val tools: List<McpToolInfo> = emptyList(),
)

@Serializable
data class McpServer(
    val id: String = "",
    /** global / user / worker */
    val scope: String = "",
    @SerialName("worker_id") val workerId: String? = null,
    val name: String = "",
    val enabled: Boolean = true,
    val trusted: Boolean = false,
    /** stdio / http */
    val transport: String = "stdio",
    val command: String = "",
    val args: List<String> = emptyList(),
    val env: List<KeyValue> = emptyList(),
    val cwd: String = "",
    val url: String = "",
    val headers: List<KeyValue> = emptyList(),
    val status: McpStatus = McpStatus(),
)

@OptIn(ExperimentalSerializationApi::class)
@Serializable
data class McpServerInput(
    val name: String,
    @EncodeDefault val enabled: Boolean = true,
    @EncodeDefault val trusted: Boolean = false,
    @EncodeDefault val transport: String = "stdio",
    @EncodeDefault val command: String = "",
    @EncodeDefault val args: List<String> = emptyList(),
    @EncodeDefault val env: List<KeyValue> = emptyList(),
    @EncodeDefault val cwd: String = "",
    @EncodeDefault val url: String = "",
    @EncodeDefault val headers: List<KeyValue> = emptyList(),
)

/** `GET /api/sessions/{sid}/mcp` 的一项（会话里可选的 MCP，带会话内开关）。 */
@Serializable
data class SessionMcp(
    val id: String = "",
    val scope: String = "",
    @SerialName("worker_id") val workerId: String? = null,
    val name: String = "",
    val enabled: Boolean = true,
    val status: McpStatus = McpStatus(),
    @SerialName("enabled_in_session") val enabledInSession: Boolean = true,
)

@Serializable
data class ConfirmInfo(
    val id: String = "",
    val kind: String = "",
    val tool: String = "",
    @SerialName("worker_id") val workerId: String? = null,
    val summary: String = "",
    val reason: String = "",
    @SerialName("expires_at") val expiresAt: Long = 0,
)

@Serializable
data class Session(
    val id: String = "",
    val title: String = "",
    val model: ModelRef = ModelRef(),
    val permission: String = "full",
    val workers: List<String> = emptyList(),
    @SerialName("disabled_mcp") val disabledMcp: List<String> = emptyList(),
    /** idle / running / waiting_confirm / error */
    val status: String = "idle",
    /** chat / task */
    val source: String = "chat",
    @SerialName("task_id") val taskId: String? = null,
    val pinned: Boolean = false,
    @SerialName("created_at") val createdAt: Long = 0,
    @SerialName("updated_at") val updatedAt: Long = 0,
    @SerialName("last_message_preview") val lastMessagePreview: String = "",
    @SerialName("pending_confirm") val pendingConfirm: ConfirmInfo? = null,
)

@Serializable
data class AttachmentInfo(
    val id: String = "",
    val name: String = "",
    val mime: String = "",
    val size: Long = 0,
)

@Serializable
data class ToolCall(
    val id: String = "",
    val name: String = "",
    val arguments: String = "",
    val summary: String = "",
    @SerialName("worker_id") val workerId: String? = null,
)

/** 消息：解析出宿主要用的字段，[raw] 原样交给渲染器。 */
data class Message(
    val id: String,
    val seq: Long,
    val role: String,
    val text: String,
    val attachments: List<AttachmentInfo>,
    val queued: Boolean,
    val raw: JsonObject,
)

@Serializable
data class Notification(
    val id: String = "",
    /** task_done / task_failed / confirm / session_error */
    val kind: String = "",
    val title: String = "",
    val body: String = "",
    @SerialName("session_id") val sessionId: String? = null,
    @SerialName("task_id") val taskId: String? = null,
    val read: Boolean = false,
    @SerialName("created_at") val createdAt: Long = 0,
)

@Serializable
data class NotificationList(val items: List<Notification> = emptyList(), val unread: Long = 0)

@Serializable
data class Schedule(
    /** cron / interval / once */
    val kind: String = "cron",
    val expr: String? = null,
    val tz: String? = null,
    val minutes: Long? = null,
    val at: Long? = null,
)

@Serializable
data class TaskNotify(
    @SerialName("on_success") val onSuccess: Boolean = false,
    @SerialName("on_failure") val onFailure: Boolean = true,
)

@Serializable
data class TaskRun(
    val id: String = "",
    @SerialName("task_id") val taskId: String = "",
    @SerialName("session_id") val sessionId: String? = null,
    @SerialName("started_at") val startedAt: Long = 0,
    @SerialName("finished_at") val finishedAt: Long? = null,
    /** running / success / failed / skipped / cancelled */
    val status: String = "",
    val summary: String = "",
    val error: String = "",
)

@Serializable
data class Task(
    val id: String = "",
    val name: String = "",
    val workers: List<String> = emptyList(),
    val model: ModelRef = ModelRef(),
    val prompt: String = "",
    val permission: String = "full",
    @SerialName("disabled_mcp") val disabledMcp: List<String> = emptyList(),
    val schedule: Schedule = Schedule(),
    /** catch_up / skip */
    val missed: String = "catch_up",
    @SerialName("reuse_session") val reuseSession: Boolean = false,
    val notify: TaskNotify = TaskNotify(),
    val enabled: Boolean = true,
    @SerialName("next_run_at") val nextRunAt: Long? = null,
    @SerialName("last_run") val lastRun: TaskRun? = null,
    @SerialName("created_at") val createdAt: Long = 0,
)

@Serializable
data class TaskInput(
    val name: String,
    val workers: List<String>,
    val model: ModelRef,
    val prompt: String,
    val permission: String,
    @SerialName("disabled_mcp") val disabledMcp: List<String>,
    val schedule: Schedule,
    val missed: String,
    @SerialName("reuse_session") val reuseSession: Boolean,
    val notify: TaskNotify,
    val enabled: Boolean,
)

@Serializable
data class ServerInfo(val product: String = "", val version: String = "", val time: Long = 0)

@Serializable
data class UpdateFile(val name: String = "", val size: Long = 0, val sha256: String = "", val url: String = "")

@Serializable
data class UpdateLatest(
    val version: String? = null,
    val notes: String = "",
    val files: List<UpdateFile> = emptyList(),
    @SerialName("sums_url") val sumsUrl: String = "",
    @SerialName("sig_url") val sigUrl: String = "",
)

@Serializable
data class TotpSetup(val secret: String = "", @SerialName("otpauth_url") val otpauthUrl: String = "")

@Serializable
data class RecoveryCodes(@SerialName("recovery_codes") val recoveryCodes: List<String> = emptyList())

/** 权限档位。 */
enum class Permission(val wire: String, val label: String, val short: String) {
    Full("full", "完全信任", "完全信任"),
    Confirm("confirm", "危险操作需确认", "需确认"),
    Readonly("readonly", "只读", "只读");

    companion object {
        fun of(s: String?): Permission = entries.firstOrNull { it.wire == s } ?: Full
    }
}
