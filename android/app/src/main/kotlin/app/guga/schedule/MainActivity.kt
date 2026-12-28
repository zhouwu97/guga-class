package app.guga.schedule

import android.Manifest
import android.app.NotificationManager
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.content.pm.PackageManager
import androidx.webkit.ProfileStore
import androidx.webkit.WebViewFeature
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var permission: MethodChannel.Result? = null
    private var archive: MethodChannel.Result? = null
    private var calendarPermission: MethodChannel.Result? = null
    private var watchPermission: MethodChannel.Result? = null
    private var installRequest: Pair<MethodChannel.Result, java.io.File>? = null
    private var images: ImageImport? = null
    private val pendingProfilePrefs by lazy {
        getSharedPreferences("guga_pending_profiles", Context.MODE_PRIVATE)
    }

    private fun destination(intent: Intent) = when (intent.action) {
        ScheduleSystem.OPEN_TIMETABLE -> "timetable"
        ScheduleSystem.OPEN_EXAMS -> "exams"
        else -> null
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        try { purgePendingProfiles() } catch (_: Exception) {}
        val messenger = engine.dartExecutor.binaryMessenger
        var initial = destination(intent)
        MethodChannel(messenger, "guga/navigation").setMethodCallHandler { call, result ->
            if (call.method == "initialDestination") {
                result.success(initial)
                initial = null
            } else result.notImplemented()
        }
        engine.platformViewsController.registry.registerViewFactory("guga/school", SchoolViewFactory(messenger))
        engine.platformViewsController.registry.registerViewFactory("guga/html_preview", HtmlPreviewFactory())
        // 冷启动带进来的分享先存着，Dart 挂好后自己来取。
        images = ImageImport(this, messenger).also { it.accept(intent) }
        MethodChannel(messenger, "guga/platform").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "calendarSync" -> {
                        val action = call.argument<String>("action")
                        if (action == "permission") {
                            if (CalendarSync.allowed(this)) result.success(true)
                            else if (calendarPermission != null) result.error("busy", "日历权限对话框已打开", null)
                            else {
                                calendarPermission = result
                                requestPermissions(CalendarSync.permissions, 727)
                            }
                        } else if (!CalendarSync.allowed(this)) {
                            result.error("calendar_permission", "日历权限已关闭", null)
                        } else {
                            val args = call.arguments as Map<*, *>
                            try {
                                result.success(CalendarSync(this).handle(action, args))
                            } catch (_: SecurityException) {
                                result.error("calendar_permission", "日历权限已关闭", null)
                            } catch (_: Exception) {
                                result.error("calendar", "系统日历同步失败", null)
                            }
                        }
                    }
                    "project" -> {
                        ScheduleSystem.update(this, call.arguments as String)
                        result.success(null)
                    }
                    "nearbySupported" -> result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.S)
                    "watchState" -> result.success(WatchSync.state(this))
                    "watchPermission" -> when {
                        WatchSync.allowed(this) -> result.success(true)
                        watchPermission != null -> result.error("busy", "权限对话框已打开", null)
                        else -> {
                            watchPermission = result
                            requestPermissions(WatchSync.permissions, 729)
                        }
                    }
                    "watchFind" -> WatchSync.find(this) { name, code, error ->
                        if (error == null) result.success(name) else result.error(code!!, error, null)
                    }
                    "watchPair" -> WatchSync.pair(this, call.arguments as String) { _, code, error ->
                        if (error == null) result.success(null) else result.error(code!!, error, null)
                    }
                    "watchCancel" -> {
                        WatchSync.cancel()
                        result.success(null)
                    }
                    "watchForget" -> {
                        WatchSync.forget(this)
                        result.success(null)
                    }
                    "watchSync" -> WatchSync.push(this, force = true) { error ->
                        if (error == null) result.success(null) else result.error("watch", error, null)
                    }
                    "permission" -> result.success(notificationsEnabled())
                    "requestPermission" -> {
                        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                            if (permission != null) result.error("busy", "通知权限对话框已打开", null)
                            else {
                                permission = result
                                requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 724)
                            }
                        } else result.success(notificationsEnabled())
                    }
                    "notificationSettings" -> {
                        // 权限整个关了就去 App 详情；否则直接进「课前提醒」渠道，那里有横幅 / 悬浮通知开关。
                        startActivity(if (notificationsEnabled()) ScheduleSystem.channelSettings(this)
                            else Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
                        result.success(null)
                    }
                    "testReminder" -> result.success(ScheduleSystem.test(this))
                    "velaKey" -> kotlin.concurrent.thread(name = "GugaVela") {
                        try {
                            result.success(VelaKey.request(call.arguments as? ByteArray))
                        } catch (_: Exception) {
                            result.error("vela", "系统密钥不可用", null)
                        }
                    }
                    "sendToWrist" -> result.success(ScheduleSystem.sendToWrist(this,
                        call.argument<String>("title").orEmpty(), call.argument<String>("body").orEmpty(),
                        call.argument<Long>("end") ?: 0L))
                    "previewNotification" -> {
                        NotifyPreview.show(this, call.arguments as String)
                        result.success(null)
                    }
                    // 提醒是否可靠：精确闹钟和电池优化白名单。
                    "reminderHealth" -> result.success(mapOf(
                        "exact" to ScheduleSystem.exactAllowed(this),
                        "battery" to (Build.VERSION.SDK_INT < 23 ||
                            getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(packageName))))
                    "allowBackground" -> {
                        // 有的定制系统去掉了这个弹窗，退回电池优化列表让用户自己找。
                        try { startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName"))) }
                        catch (e: android.content.ActivityNotFoundException) { startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)) }
                        result.success(null)
                    }
                    "autostartSettings" -> result.success(openAutostart())
                    // 关于页的 GitHub 链接：交给系统浏览器打开，没有浏览器时返回 false。
                    "installApk" -> {
                        val apk = AppUpdate.resolve(this, call.arguments as String)
                        val problem = if (apk == null) "找不到下载好的安装包" else AppUpdate.check(this, apk)
                        when {
                            problem != null -> result.error("install_check", problem, null)
                            installRequest != null -> result.error("busy", "正在等待安装授权", null)
                            AppUpdate.canInstall(this) -> {
                                AppUpdate.launch(this, apk!!)
                                result.success("started")
                            }
                            else -> {
                                installRequest = result to apk!!
                                startActivityForResult(AppUpdate.permissionIntent(this), 728)
                            }
                        }
                    }
                    "openUrl" -> result.success(try {
                        startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(call.arguments as String)))
                        true
                    } catch (_: android.content.ActivityNotFoundException) { false })
                    "exactAlarmSettings" -> {
                        if (Build.VERSION.SDK_INT >= 31) startActivity(
                            Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, Uri.parse("package:$packageName")))
                        result.success(null)
                    }
                    "pinWidget" -> {
                        val manager = getSystemService(AppWidgetManager::class.java)
                        val provider = when (call.arguments) {
                            "examLarge" -> ExamWidget::class.java
                            "examSmall" -> ExamWidgetSmall::class.java
                            "small" -> CourseWidgetSmall::class.java
                            else -> CourseWidget::class.java
                        }
                        result.success(Build.VERSION.SDK_INT >= 26 && manager.isRequestPinAppWidgetSupported &&
                            manager.requestPinAppWidget(ComponentName(this, provider), null, null))
                    }
                    "forgetProfile" -> {
                        forgetProfile(call.arguments as String)
                        result.success(null)
                    }
                    "archiveList" -> result.success(mapOf(
                        "legacy" to Archives.legacy,
                        "granted" to Archives.granted(this),
                        "files" to Archives.list(this)))
                    "archiveWrite" -> result.success(Archives.write(this,
                        call.argument<String>("name")!!, call.argument<String>("text")!!))
                    "archiveRead" -> result.success(Archives.read(this, call.arguments as String))
                    "archiveDelete" -> {
                        Archives.delete(this, call.arguments as String)
                        result.success(null)
                    }
                    "archiveGrant" -> when {
                        archive != null -> result.error("busy", "授权窗口已打开", null)
                        Archives.legacy -> {
                            archive = result
                            requestPermissions(arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), 725)
                        }
                        else -> {
                            archive = result
                            startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                                .putExtra(android.provider.DocumentsContract.EXTRA_INITIAL_URI, Archives.initialFolder), 726)
                        }
                    }
                    "chargeHaptic" -> {
                        val args = call.arguments as Map<*, *>
                        result.success(Haptics.charge(this, args["phase"] as String, args["tune"] as? Map<*, *>))
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("platform", "系统操作未完成", null)
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        images?.let { if (it.accept(intent)) it.notifyShared() }
        val target = destination(intent) ?: return
        flutterEngine?.dartExecutor?.binaryMessenger?.let {
            MethodChannel(it, "guga/navigation").invokeMethod(target, null)
        }
    }

    /** 国产系统的「自启动 / 后台管理」页，入口照沈理校园；各家改版后类名会变，逐个试，都打不开就去 App 详情。 */
    private fun openAutostart(): Boolean {
        val m = Build.MANUFACTURER.lowercase()
        val pages = when {
            listOf("xiaomi", "redmi", "poco").any(m::contains) -> listOf(
                "com.miui.securitycenter" to "com.miui.permcenter.autostart.AutoStartManagementActivity",
                "com.miui.securitycenter" to "com.miui.powercenter.PowerSettings")
            listOf("huawei", "honor").any(m::contains) -> listOf(
                "com.huawei.systemmanager" to "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity",
                "com.huawei.systemmanager" to "com.huawei.systemmanager.optimize.process.ProtectActivity")
            listOf("oppo", "realme", "oneplus").any(m::contains) -> listOf(
                "com.coloros.safecenter" to "com.coloros.safecenter.startupapp.StartupAppListActivity",
                "com.oplus.battery" to "com.oplus.powermanager.fuelgaue.PowerUsageModelActivity")
            listOf("vivo", "iqoo").any(m::contains) -> listOf(
                "com.iqoo.secure" to "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity",
                "com.vivo.permissionmanager" to "com.vivo.permissionmanager.activity.BgStartUpManagerActivity")
            m.contains("samsung") -> listOf(
                "com.samsung.android.lool" to "com.samsung.android.sm.ui.battery.BatteryActivity")
            else -> emptyList()
        }
        val intents = pages.map { (pkg, cls) -> Intent().setComponent(ComponentName(pkg, cls)) } +
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
        val opened = intents.indexOfFirst { intent ->
            try { startActivity(intent); true } catch (_: Exception) { false }
        }
        // 打开的是厂商页才算找到；退回 App 详情时由 Dart 提示去哪儿找。
        return opened in pages.indices
    }

    private fun notificationsEnabled(): Boolean =
        getSystemService(NotificationManager::class.java).areNotificationsEnabled()

    private fun purgePendingProfiles() {
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) return
        val pending = pendingProfilePrefs.getStringSet("names", emptySet()).orEmpty()
        if (pending.isEmpty()) return
        val store = ProfileStore.getInstance()
        val existing = store.allProfileNames.toSet()
        val remaining = mutableSetOf<String>()
        for (name in pending) {
            if (name !in existing) continue
            try {
                store.deleteProfile(name)
            } catch (_: IllegalStateException) {
                remaining.add(name)
            }
        }
        pendingProfilePrefs.edit().putStringSet("names", remaining).apply()
    }

    private fun forgetProfile(name: String) {
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) {
            SchoolView.clearDefaultCookies()
            return
        }
        val store = ProfileStore.getInstance()
        if (name !in store.allProfileNames) return
        try {
            store.deleteProfile(name)
        } catch (_: IllegalStateException) {
            // 当前进程加载过的 WebView Profile 无法立即删除：先清空该会话的数据和 Cookie，
            // 留到下次冷启动尚未加载该 Profile 时彻底删除。
            store.getProfile(name)?.let { profile ->
                profile.webStorage.deleteAllData()
                profile.cookieManager.removeAllCookies { profile.cookieManager.flush() }
            }
            val next = pendingProfilePrefs.getStringSet("names", emptySet()).orEmpty().toMutableSet()
            next.add(name)
            pendingProfilePrefs.edit().putStringSet("names", next).apply()
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 724) {
            permission?.success(notificationsEnabled())
            permission = null
        }
        if (requestCode == 725) {
            archive?.success(Archives.granted(this))
            archive = null
        }
        if (requestCode == 727) {
            calendarPermission?.success(CalendarSync.allowed(this))
            calendarPermission = null
        }
        if (requestCode == 729) {
            watchPermission?.success(WatchSync.allowed(this))
            watchPermission = null
        }
    }

    @Deprecated("Flutter 的 Activity 仍走这条回调")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == 728) {
            val (result, apk) = installRequest ?: return
            installRequest = null
            if (!AppUpdate.canInstall(this)) result.success("permission")
            else try {
                AppUpdate.launch(this, apk)
                result.success("started")
            } catch (_: Exception) {
                result.error("install_check", "无法打开系统安装界面", null)
            }
            return
        }
        if (requestCode != 726) return
        val tree = data?.data
        try {
            if (resultCode == RESULT_OK && tree != null) Archives.keep(this, tree)
            archive?.success(Archives.granted(this))
        } catch (e: Exception) {
            archive?.error("platform", "文件夹授权未完成", null)
        }
        archive = null
    }
}
