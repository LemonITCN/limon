package cn.lemonit.limon.backend

/**
 * 与服务器打交道的薄接口：真实现是内核 limon-client（uniffi 绑定，见 src/core），
 * 单元测试与截图用假实现。所有方法的 JSON 结构见 docs/api.md。
 */
interface Backend {
    /** 规范化后的服务器地址（`host:port#sha256-…`） */
    val serverAddress: String

    fun setToken(token: String?)

    /** 通用请求：`body` 与返回值都是 JSON 文本。出错抛 [ApiException] / [NetworkException]。 */
    suspend fun request(method: String, path: String, body: String? = null): String

    /** 上传附件，返回 `{id, name, mime, size}`。 */
    suspend fun upload(fileName: String, mime: String, data: ByteArray): String

    suspend fun download(path: String): ByteArray

    /** 按字节发请求（Skill 附件、导入 zip），返回响应原文字节。 */
    suspend fun requestBytes(method: String, path: String, body: ByteArray, contentType: String): ByteArray

    /** 带进度的上传，[progress] 回调（已发送, 总数），可能在内核线程触发。返回 `{id, name, mime, size}`。 */
    suspend fun uploadWithProgress(fileName: String, mime: String, data: ByteArray, progress: (Long, Long) -> Unit): String

    /** 打开事件流（内核自动重连）；重复调用会先关掉旧的。 */
    fun connectEvents(sink: EventSink)

    fun disconnectEvents()

    fun subscribe(sessionId: String)

    fun unsubscribe(sessionId: String)
}

interface EventSink {
    fun onEvent(json: String)

    /** connecting / connected / disconnected / locked / unauthorized */
    fun onState(state: String)
}

/** 服务器返回的错误；[message] 直接给用户看。 */
class ApiException(val status: Int, val code: String, message: String) : Exception(message)

/** 网络或本地错误；[message] 直接给用户看。 */
class NetworkException(message: String) : Exception(message)

/** 内核里不依赖服务器的函数。 */
interface CoreFunctions {
    /** 解析并规范化服务器地址；格式不对抛 [NetworkException]（message 是原因）。 */
    fun normalizeServerAddress(address: String): String

    fun unlockMessage(tokenId: String, nonce: String): ByteArray

    fun coreVersion(): String

    fun create(server: String, clientName: String): Backend

    /**
     * 校验发布签名清单（`SHA256SUMS.txt` 原文与 `.control.sig`，用编进内核的 control 公钥），
     * 通过后返回 文件名 → SHA-256（小写十六进制）；签名不对抛 [NetworkException]。
     */
    fun verifyRelease(component: String, sums: String, signature: String): Map<String, String>

    fun sha256Hex(data: ByteArray): String
}

/** 把任意异常转成给用户看的一句话。 */
fun Throwable.userMessage(): String = when (this) {
    is ApiException -> message ?: "服务器返回错误"
    is NetworkException -> message ?: "网络错误"
    else -> message?.takeIf { it.isNotBlank() } ?: "出错了"
}
