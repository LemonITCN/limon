package cn.lemonit.limon.ui.chat

import android.annotation.SuppressLint
import android.content.Context
import android.content.MutableContextWrapper
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.ViewGroup
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.runtime.Composable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.viewinterop.AndroidView
import androidx.webkit.WebViewAssetLoader
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import cn.lemonit.limon.app.RendererBridge

/**
 * 持有唯一的对话渲染器网页视图（各会话页轮流使用，切换会话不必重新加载 4 MB 的页面）。
 * 页面从 assets/renderer.html 加载（WebViewAssetLoader，https://appassets.androidplatform.net），
 * 禁止文件访问、拦截一切导航；网页 → 宿主的消息只收主框架的（HTML 预览的沙箱 iframe 发不进来）。
 */
class RendererHost(private val appContext: Context) {
    val bridge = RendererBridge()
    private var webView: WebView? = null
    private val main = Handler(Looper.getMainLooper())

    @SuppressLint("SetJavaScriptEnabled")
    fun view(context: Context, background: Color): WebView {
        webView?.let { wv ->
            (wv.parent as? ViewGroup)?.removeView(wv)
            (wv.context as? MutableContextWrapper)?.baseContext = context
            wv.setBackgroundColor(background.toArgb())
            return wv
        }
        val loader = WebViewAssetLoader.Builder().addPathHandler("/assets/", WebViewAssetLoader.AssetsPathHandler(appContext)).build()
        val wv = WebView(MutableContextWrapper(context))
        wv.setBackgroundColor(background.toArgb())
        wv.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = false
            allowFileAccess = false
            allowContentAccess = false
            databaseEnabled = false
            setSupportMultipleWindows(false)
            javaScriptCanOpenWindowsAutomatically = false
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            builtInZoomControls = false
            textZoom = 100
        }
        wv.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? =
                loader.shouldInterceptRequest(request.url)

            // 拦截网页里的一切导航（链接一律经 openLink 消息交给系统浏览器）
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean = true

            override fun onPageStarted(view: WebView, url: String?, favicon: android.graphics.Bitmap?) {
                bridge.reset()
            }

            override fun onRenderProcessGone(view: WebView, detail: android.webkit.RenderProcessGoneDetail?): Boolean {
                // 渲染进程挂了：丢掉这个视图，下次用时重建
                (view.parent as? ViewGroup)?.removeView(view)
                view.destroy()
                if (webView === view) webView = null
                bridge.reset()
                return true
            }
        }
        if (WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
            WebViewCompat.addWebMessageListener(wv, "LimonAndroid", setOf(ORIGIN)) { _, message, _, isMainFrame, _ ->
                val data = message.data
                if (isMainFrame && data != null) bridge.receive(data)
            }
        } else {
            // 老 WebView 没有 WebMessageListener：退回 JavascriptInterface
            wv.addJavascriptInterface(object {
                @JavascriptInterface
                fun postMessage(s: String) {
                    main.post { bridge.receive(s) }
                }
            }, "LimonAndroid")
        }
        bridge.evaluate = { js -> webView?.evaluateJavascript(js, null) }
        webView = wv
        wv.loadUrl("$ORIGIN/assets/renderer.html")
        return wv
    }

    companion object {
        const val ORIGIN = "https://appassets.androidplatform.net"

        @Suppress("unused")
        val PAGE: Uri = Uri.parse("$ORIGIN/assets/renderer.html")
    }
}

val LocalRendererHost = staticCompositionLocalOf<RendererHost?> { null }

/** 会话页的消息区。 */
@Composable
fun RendererView(host: RendererHost, background: Color, modifier: Modifier = Modifier) {
    AndroidView(factory = { ctx -> host.view(ctx, background) }, modifier = modifier, update = { it.setBackgroundColor(background.toArgb()) })
}
