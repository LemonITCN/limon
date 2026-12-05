package cn.lemonit.limon.backend

import cn.lemonit.limon.core.EventListener
import cn.lemonit.limon.core.LimonClient
import cn.lemonit.limon.core.LimonException

/** 真内核（crates/limon-client 的 uniffi 绑定）。 */
object Core : CoreFunctions {
    override fun normalizeServerAddress(address: String): String = wrap { cn.lemonit.limon.core.normalizeServerAddress(address) }

    override fun unlockMessage(tokenId: String, nonce: String): ByteArray = cn.lemonit.limon.core.unlockMessage(tokenId, nonce)

    override fun coreVersion(): String = cn.lemonit.limon.core.coreVersion()

    override fun create(server: String, clientName: String): Backend = wrap { CoreBackend(LimonClient(server, clientName)) }
}

private class CoreBackend(private val client: LimonClient) : Backend {
    override val serverAddress: String = client.serverAddress()

    override fun setToken(token: String?) = client.setToken(token)

    override suspend fun request(method: String, path: String, body: String?): String = wrapS { client.request(method, path, body) }

    override suspend fun upload(fileName: String, mime: String, data: ByteArray): String = wrapS { client.upload(fileName, mime, data) }

    override suspend fun download(path: String): ByteArray = wrapS { client.download(path) }

    override fun connectEvents(sink: EventSink) {
        client.connectEvents(object : EventListener {
            override fun onEvent(json: String) = sink.onEvent(json)
            override fun onState(state: String) = sink.onState(state)
        })
    }

    override fun disconnectEvents() = client.disconnectEvents()

    override fun subscribe(sessionId: String) = client.subscribe(sessionId)

    override fun unsubscribe(sessionId: String) = client.unsubscribe(sessionId)
}

/**
 * 内核错误 → App 的异常。生成的绑定里错误原文字段被构建脚本改名为 `reason`（见 app/build.gradle.kts 的 generateUniffiKotlin），
 * `message` 属性是 uniffi 拼的调试格式，不给用户看。
 */
internal fun LimonException.toAppException(): Exception = when (this) {
    is LimonException.Api -> ApiException(status.toInt(), code, reason)
    is LimonException.Network -> NetworkException(reason)
    is LimonException.Invalid -> NetworkException(reason)
}

private inline fun <T> wrap(f: () -> T): T = try {
    f()
} catch (e: LimonException) {
    throw e.toAppException()
}

private suspend inline fun <T> wrapS(crossinline f: suspend () -> T): T = try {
    f()
} catch (e: LimonException) {
    throw e.toAppException()
}
