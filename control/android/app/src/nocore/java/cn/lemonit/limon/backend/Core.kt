package cn.lemonit.limon.backend

/** -Plimon.skipRust=true 时的占位：界面能编译运行，但连不上服务器。 */
object Core : CoreFunctions {
    private const val MSG = "这个安装包没有编入内核（构建时用了 -Plimon.skipRust=true）"

    override fun normalizeServerAddress(address: String): String {
        val a = address.trim()
        if (a.isEmpty()) throw NetworkException("请填写服务器地址")
        return a
    }

    override fun unlockMessage(tokenId: String, nonce: String): ByteArray = "limon-unlock-v1|$tokenId|$nonce".toByteArray()

    override fun coreVersion(): String = "0"

    override fun create(server: String, clientName: String): Backend = throw NetworkException(MSG)

    override fun verifyRelease(component: String, sums: String, signature: String): Map<String, String> = throw NetworkException(MSG)

    override fun sha256Hex(data: ByteArray): String =
        java.security.MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }
}
