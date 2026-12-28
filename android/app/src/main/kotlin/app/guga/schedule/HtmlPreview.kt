package app.guga.schedule

import android.content.Context
import android.webkit.*
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

class HtmlPreviewFactory(private val messenger: BinaryMessenger) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?) = object : PlatformView {
        private val channel = MethodChannel(messenger, "guga/html_preview/$viewId")
        private var closed = false
        private val web = WebView(context).apply {
            settings.apply {
                allowFileAccess = false
                allowContentAccess = false
                blockNetworkLoads = true
                domStorageEnabled = false
                setGeolocationEnabled(false)
                javaScriptEnabled = true
            }
            webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = true
                override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest) =
                    WebResourceResponse("text/plain", "utf-8", java.io.ByteArrayInputStream(byteArrayOf()))
            }
            // 外层页面用标题传出内容高度，网页本身接触不到任何原生接口。
            webChromeClient = object : WebChromeClient() {
                override fun onReceivedTitle(view: WebView, title: String?) {
                    if (closed || title == null || !title.startsWith("guga-height:")) return
                    val height = title.removePrefix("guga-height:").toIntOrNull() ?: return
                    if (height !in 160..520) return
                    channel.invokeMethod("height", height)
                }
                // WebChromeClient 只用来读标题，沿用未安装时的静默行为。
                override fun onJsAlert(view: WebView, url: String?, message: String?, result: JsResult): Boolean {
                    result.cancel()
                    return true
                }
                override fun onJsConfirm(view: WebView, url: String?, message: String?, result: JsResult): Boolean {
                    result.cancel()
                    return true
                }
                override fun onJsPrompt(view: WebView, url: String?, message: String?, defaultValue: String?, result: JsPromptResult): Boolean {
                    result.cancel()
                    return true
                }
                override fun onJsBeforeUnload(view: WebView, url: String?, message: String?, result: JsResult): Boolean {
                    result.confirm()
                    return true
                }
            }
            setDownloadListener { _, _, _, _, _ -> }
            loadDataWithBaseURL(null, args as String, "text/html", "UTF-8", null)
        }
        override fun getView() = web
        override fun dispose() {
            if (closed) return
            closed = true
            web.webChromeClient = null
            web.stopLoading()
            web.destroy()
        }
    }
}
