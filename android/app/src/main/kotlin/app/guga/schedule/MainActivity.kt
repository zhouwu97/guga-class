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
    private var installRequest: Pair<MethodChannel.Result, java.io.File>? = null

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        val messenger = engine.dartExecutor.binaryMessenger
        engine.platformViewsController.registry.registerViewFactory("guga/school", SchoolViewFactory(messenger))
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
                    "testReminder" -> {
                        ScheduleSystem.test(this)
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
                        result.success(Build.VERSION.SDK_INT >= 26 && manager.isRequestPinAppWidgetSupported &&
                            manager.requestPinAppWidget(ComponentName(this,
                                if (call.arguments == "small") CourseWidgetSmall::class.java else CourseWidget::class.java),null,null))
                    }
                    "forgetProfile" -> {
                        if (WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) {
                            val store = ProfileStore.getInstance()
                            val name = call.arguments as String
                            if (name in store.allProfileNames) store.deleteProfile(name)
                        } else SchoolView.clearDefaultCookies()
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
        if (intent.action == "app.guga.schedule.OPEN_TIMETABLE") {
            flutterEngine?.dartExecutor?.binaryMessenger?.let {
                MethodChannel(it, "guga/navigation").invokeMethod("timetable", null)
            }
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
