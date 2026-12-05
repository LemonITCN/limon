package cn.lemonit.limon.util

import cn.lemonit.limon.data.UpdateFile

/** 更新包挑选与核对（验签用内核导出的 verify_release，见 backend.CoreFunctions）。 */
object Release {
    /** 版本号比较：按点分段的数字比较（`0.1.10` > `0.1.9`）。 */
    fun newer(a: String, b: String): Boolean {
        fun p(s: String) = s.trim().removePrefix("v").substringBefore('-').split('.').map { it.toLongOrNull() ?: 0 }
        val x = p(a)
        val y = p(b)
        for (i in 0 until maxOf(x.size, y.size)) {
            val c = (x.getOrElse(i) { 0 }).compareTo(y.getOrElse(i) { 0 })
            if (c != 0) return c > 0
        }
        return false
    }

    /** 从 `limon-control-<v>-android.apk` 这类文件里挑出这个版本的安卓安装包。 */
    fun pickApk(files: List<UpdateFile>, version: String): UpdateFile? =
        files.firstOrNull { it.name == "limon-control-$version-android.apk" }
            ?: files.firstOrNull { it.name.startsWith("limon-control-$version-android") && it.name.endsWith(".apk") }

    /**
     * 核对下载的安装包：[verified] 是验签通过的清单（文件名 → SHA-256），[sha256] 是下载内容的 SHA-256。
     * 返回 null 表示通过，否则是给用户看的原因。
     */
    fun check(verified: Map<String, String>, file: UpdateFile, version: String, sha256: String): String? {
        if (!file.name.contains(version)) return "安装包文件名与版本号不符"
        val want = verified[file.name] ?: return "签名清单里没有这个安装包"
        if (!sha256.equals(want, ignoreCase = true)) return "安装包校验失败（SHA-256 不一致）"
        return null
    }
}
