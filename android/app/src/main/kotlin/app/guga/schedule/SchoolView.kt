package app.guga.schedule

import android.content.Context
import android.net.Uri
import android.net.http.SslError
import android.view.View
import android.webkit.*
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.json.JSONTokener

class SchoolViewFactory(private val messenger: BinaryMessenger):
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?) =
        SchoolView(context, viewId, args as Map<*, *>, messenger)
}

class SchoolView(context: Context, id: Int, args: Map<*, *>, messenger: BinaryMessenger): PlatformView {
    private val channel = MethodChannel(messenger, "guga/school/$id")
    @Volatile private var origins = (args["origins"] as List<*>).toSet()
    private val capture = (args["captureOrigins"] as List<*>).toSet()
    private val askOrigins = args["askOrigins"] == true
    private var pendingOrigin: Uri? = null
    private val redirect = args["redirectUrl"] as? String
    private val target = args["targetUrl"] as? String
    private val prepare = args["prepareUrl"] as? String
    private val start = args["url"] as String
    private val web = WebView(context)
    private val separate = WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)
    private var closed = false

    private fun origin(uri: Uri): String? {
        val host = uri.host?.lowercase()?.takeIf { it.isNotEmpty() } ?: return null
        val scheme = uri.scheme?.lowercase()
        if (scheme !in setOf("http", "https") || uri.userInfo != null) return null
        val port = uri.port
        val suffix = if (port == -1 || port == (if (scheme == "https") 443 else 80)) "" else ":$port"
        return "$scheme://$host$suffix"
    }
    private fun allowed(uri: Uri) = origin(uri) in origins

    private fun requestOrigin(uri: Uri, method: String) {
        val targetOrigin = origin(uri)
        if (!askOrigins) {
            channel.invokeMethod("error", "当前链接超出此学校登记的认证域名")
        } else if (targetOrigin == null || !targetOrigin.startsWith("https://")) {
            channel.invokeMethod("error", "教务认证跳转只支持 HTTPS 链接")
        } else if (method != "GET") {
            channel.invokeMethod("error", "无法打开跨域教务认证请求，请返回学校登录页重试")
        } else if (pendingOrigin == null) {
            pendingOrigin = uri
            channel.invokeMethod("askOrigin", mapOf("origin" to targetOrigin, "url" to uri.toString()),
                object : MethodChannel.Result {
                    private fun clear() { if (pendingOrigin === uri) pendingOrigin = null }
                    override fun success(result: Any?) = clear()
                    override fun error(code: String, message: String?, details: Any?) = clear()
                    override fun notImplemented() = clear()
                })
        }
    }
    init {
        if (separate) WebViewCompat.setProfile(web, args["profile"] as String)
        web.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            setSupportMultipleWindows(false)
        }
        web.webViewClient = object: WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                if (!request.isForMainFrame && request.url.toString() in setOf("about:blank", "about:srcdoc")) return false
                val denied = !allowed(request.url)
                if (denied && request.isForMainFrame) requestOrigin(request.url, request.method)
                return denied
            }
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                // WebView 不对 POST 调用 shouldOverrideUrlLoading。
                if (askOrigins && request.isForMainFrame && !allowed(request.url)) {
                    return WebResourceResponse("text/plain", "UTF-8", 403, "Forbidden", emptyMap(), null)
                }
                return null
            }
            override fun onPageStarted(view: WebView, url: String?, icon: android.graphics.Bitmap?) {
                pendingOrigin = null
                if (askOrigins && url != null && !allowed(Uri.parse(url))) {
                    view.stopLoading()
                    channel.invokeMethod("error", "当前链接超出此学校登记的认证域名")
                    return
                }
                channel.invokeMethod("loading", null)
            }
            override fun onPageFinished(view: WebView, url: String?) {
                val next = when {
                    url != null && redirect != null && target != null && url.startsWith(redirect) && url != target -> target
                    url != null && prepare != null && target != null && url.startsWith(target) -> prepare
                    else -> null
                }
                if (next != null && allowed(Uri.parse(next))) web.loadUrl(next)
                else channel.invokeMethod("page", origin(Uri.parse(url ?: "")))
            }
            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                if (!request.isForMainFrame) return
                when (error.errorCode) {
                    ERROR_TIMEOUT, ERROR_CONNECT, ERROR_HOST_LOOKUP -> failed("offline")
                    ERROR_FAILED_SSL_HANDSHAKE -> failed("certificate", "handshake")
                    else -> failed("failed")
                }
            }
            override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, response: WebResourceResponse) {
                // 412 是瑞数等反爬的挑战页：页面里的 JS 算好 cookie 会自己重新加载，不算失败。
                if (request.isForMainFrame && response.statusCode != 412) failed("http", response.statusCode.toString())
            }
            // 证书有问题一律不放行；只报学校登记域名的错误，第三方资源的证书问题不打断登录页。
            override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: SslError) {
                handler.cancel()
                if (!allowed(Uri.parse(error.url))) return
                failed("certificate", when (error.primaryError) {
                    SslError.SSL_EXPIRED -> "expired"
                    SslError.SSL_IDMISMATCH -> "mismatch"
                    SslError.SSL_UNTRUSTED -> "untrusted"
                    SslError.SSL_NOTYETVALID, SslError.SSL_DATE_INVALID -> "date"
                    else -> "invalid"
                })
            }
        }
        // 只为拿加载进度。设了 WebChromeClient 后 WebView 会给网页 alert 弹系统对话框，
        // 平台视图的上下文不一定能弹窗，这里照旧静默取消，和没设时一致。
        web.webChromeClient = object: WebChromeClient() {
            override fun onProgressChanged(view: WebView, newProgress: Int) {
                channel.invokeMethod("progress", newProgress)
            }
            override fun onJsAlert(view: WebView, url: String?, message: String?, result: JsResult): Boolean {
                result.cancel(); return true
            }
            override fun onJsConfirm(view: WebView, url: String?, message: String?, result: JsResult): Boolean {
                result.cancel(); return true
            }
            override fun onJsPrompt(view: WebView, url: String?, message: String?, defaultValue: String?, result: JsPromptResult): Boolean {
                result.cancel(); return true
            }
            override fun onJsBeforeUnload(view: WebView, url: String?, message: String?, result: JsResult): Boolean {
                result.confirm(); return true
            }
        }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "origin" -> result.success(origin(Uri.parse(web.url ?: "")))
                "start" -> { if (askOrigins) open(); result.success(null) }
                "allowOrigin" -> {
                    val uri = pendingOrigin
                    val targetOrigin = uri?.let(::origin)
                    if (askOrigins && uri != null && targetOrigin != null && targetOrigin == call.arguments) {
                        pendingOrigin = null
                        origins = origins + targetOrigin
                        web.loadUrl(uri.toString())
                        result.success(true)
                    } else result.success(false)
                }
                "reload" -> { if (allowed(Uri.parse(start))) web.loadUrl(start); result.success(null) }
                "stop" -> { web.stopLoading(); result.success(null) }
                "back" -> { val can = web.canGoBack(); if (can) web.goBack(); result.success(can) }
                "evaluate" -> {
                    val url = Uri.parse(web.url ?: "")
                    if (origin(url) !in capture) result.error("origin", "请先进入学校课表页面", null)
                    else web.evaluateJavascript(call.arguments as String) { raw ->
                        try { result.success(if (raw == null || raw == "null") null else JSONTokener(raw).nextValue().toString()) }
                        catch (_: Exception) { result.error("result","学校页面返回格式错误",null) }
                    }
                }
                else -> result.notImplemented()
            }
        }
        if (!askOrigins) open()
    }
    private fun failed(kind: String, detail: String? = null) =
        channel.invokeMethod("pageLoadError", mapOf("kind" to kind, "detail" to detail))
    private fun open() {
        if (allowed(Uri.parse(start))) {
            if (separate) web.loadUrl(start) else {
                web.clearCache(true)
                clearDefaultCookies { if (!closed) web.loadUrl(start) }
            }
        }
    }
    override fun getView(): View = web
    override fun dispose() {
        closed = true
        channel.setMethodCallHandler(null)
        web.stopLoading()
        web.destroy()
        if (!separate) clearDefaultCookies()
    }
    companion object {
        fun clearDefaultCookies(done: () -> Unit = {}) {
            WebStorage.getInstance().deleteAllData()
            CookieManager.getInstance().removeAllCookies { CookieManager.getInstance().flush(); done() }
        }
    }
}
