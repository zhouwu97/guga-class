package app.guga.schedule

import android.app.*
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.*
import android.graphics.Color
import android.os.Build
import android.view.View
import android.widget.RemoteViews
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.*

object ScheduleSystem {
    private const val PREF = "guga_projection_v1"
    private const val DATA = "snapshot"
    private const val CHANNEL = "course_reminders"
    private fun prefs(c: Context) = c.getSharedPreferences(PREF, Context.MODE_PRIVATE)
    fun snapshot(c: Context) = JSONObject(prefs(c).getString(DATA, "{}") ?: "{}")
    const val OPEN_TIMETABLE = "app.guga.schedule.OPEN_TIMETABLE"
    const val OPEN_EXAMS = "app.guga.schedule.OPEN_EXAMS"
    fun open(c: Context, action: String = OPEN_TIMETABLE): PendingIntent = PendingIntent.getActivity(c, 0,
        Intent(c, MainActivity::class.java).setAction(action).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    private fun alarm(c: Context, index: Int) = PendingIntent.getBroadcast(c, index,
        Intent(c, ReminderReceiver::class.java).setAction("app.guga.schedule.REMIND").putExtra("index", index),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    // 仅缓存进程内已安排的时间。通知内容由接收器在触发时读最新快照。
    // 冷启动、重启广播、时钟或精确闹钟权限变化后仍完整重排。
    private var scheduled: LongArray? = null
    private var scheduledExact = false

    @Synchronized fun update(c: Context, json: String) {
        val store = prefs(c)
        val previous = store.getString(DATA, null)
        val oldCount = scheduled?.size ?: previous?.let {
            JSONObject(it).optJSONArray("reminders")?.length()
        } ?: 0
        val items = JSONObject(json).optJSONArray("reminders") ?: JSONArray()
        if (json != previous && !store.edit().putString(DATA, json).commit()) {
            throw java.io.IOException("无法保存提醒")
        }
        if (items.length() > 0) channel(c)
        applySchedule(c, items, oldCount)
        WatchSync.push(c)
    }

    @Synchronized fun restore(c: Context) {
        val items = snapshot(c).optJSONArray("reminders") ?: JSONArray()
        val oldCount = scheduled?.size ?: items.length()
        scheduled = null
        applySchedule(c, items, oldCount)
    }

    private fun applySchedule(c: Context, items: JSONArray, oldCount: Int) {
        val now = System.currentTimeMillis()
        val exact = exactAllowed(c)
        val previous = scheduled
        val times = LongArray(items.length()) { items.getJSONObject(it).getLong("time") }
        val manager = c.getSystemService(AlarmManager::class.java)
        for (i in 0 until maxOf(oldCount, times.size)) {
            val time = times.getOrNull(i) ?: 0L
            if (time <= now) {
                if (i < oldCount && previous?.getOrNull(i) != 0L) manager.cancel(alarm(c, i))
                if (i < times.size) times[i] = 0L
            } else if (previous?.getOrNull(i) != time || scheduledExact != exact) {
                // 相同序号的 PendingIntent 会替换旧闹钟，无需先取消。
                schedule(c, time, alarm(c, i), exact)
            }
        }
        scheduled = times
        scheduledExact = exact
        refreshWidgets(c)
        NextClass.ensure(c)
    }

    /** 没有精确闹钟权限时退回非精确提醒。 */
    fun schedule(c: Context, time: Long, operation: PendingIntent, exact: Boolean = exactAllowed(c)) {
        val manager = c.getSystemService(AlarmManager::class.java)
        if (exact) manager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, time, operation)
        else manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, time, operation)
    }
    fun exactAllowed(c: Context) =
        Build.VERSION.SDK_INT < 31 || c.getSystemService(AlarmManager::class.java).canScheduleExactAlarms()

    /** 设置页「测试提醒」：走和真实提醒同一条闹钟 → 广播 → 通知的路，几秒后弹出，App 退到后台也照样来。 */
    fun test(c: Context): Boolean {
        if (!canPost(c)) return false
        val at = System.currentTimeMillis() + 5_000
        prefs(c).edit().putLong(TEST, at).apply()
        schedule(c, at, PendingIntent.getBroadcast(c, 0,
            Intent(c, ReminderReceiver::class.java).setAction(TEST),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
        return true
    }
    const val TEST = "app.guga.schedule.TEST_REMINDER"

    /** 手动分享只更新同一张通知，不改闹钟或当前课表。 */
    fun sendToWrist(c: Context, title: String, body: String, end: Long): Boolean {
        val now = System.currentTimeMillis()
        if (end <= now || !canPost(c)) return false
        post(c, 0x47554741, title, body, minOf(end, now + 3_600_000L))
        return true
    }

    private fun canPost(c: Context): Boolean {
        val manager = c.getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) return false
        channel(c)
        return Build.VERSION.SDK_INT < 26 ||
            manager.getNotificationChannel(CHANNEL)?.importance != NotificationManager.IMPORTANCE_NONE
    }

    /** 高优先级渠道：原生 Android 直接弹横幅；国产系统还要在渠道里打开「悬浮通知 / 横幅」。 */
    fun channel(c: Context) {
        if (Build.VERSION.SDK_INT < 26) return
        c.getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, "课前提醒", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "上课前按「提醒时间」弹出的横幅通知"
                enableVibration(true)
                lockscreenVisibility = Notification.VISIBILITY_PRIVATE
            })
    }
    fun channelSettings(c: Context): Intent =
        if (Build.VERSION.SDK_INT >= 26) {
            channel(c)
            Intent(android.provider.Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                .putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, c.packageName)
                .putExtra(android.provider.Settings.EXTRA_CHANNEL_ID, CHANNEL)
        } else Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            android.net.Uri.parse("package:${c.packageName}"))
    fun refreshWidgets(c: Context) {
        val wm = AppWidgetManager.getInstance(c)
        for (provider in listOf(CourseWidget(), CourseWidgetSmall(), ExamWidget(), ExamWidgetSmall()))
            provider.onUpdate(c, wm, wm.getAppWidgetIds(ComponentName(c, provider.javaClass)))
    }

    /** 两类组件共用一个刷新闹钟，取今天最近的下课、交卷或午夜。 */
    fun scheduleWidgetRefresh(c: Context) {
        val now = Calendar.getInstance(ZONE)
        val minute = now.get(Calendar.HOUR_OF_DAY) * 60 + now.get(Calendar.MINUTE)
        val data = snapshot(c)
        val today = todayCourses(data, now) + upcomingExams(data, now, withinDays = 0).map { it.first }
        val nextEnd = today.map { endMinute(it) }.filter { it > minute }.minOrNull()
        val at = (now.clone() as Calendar).apply {
            set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
            if (nextEnd != null && nextEnd < 24 * 60) {
                set(Calendar.HOUR_OF_DAY, nextEnd / 60); set(Calendar.MINUTE, nextEnd % 60)
            } else {
                set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0); add(Calendar.DAY_OF_MONTH, 1)
            }
        }
        val refresh = PendingIntent.getBroadcast(c, 0,
            Intent(c, ReminderReceiver::class.java).setAction(REFRESH),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        c.getSystemService(AlarmManager::class.java).setAndAllowWhileIdle(AlarmManager.RTC, at.timeInMillis, refresh)
    }

    val ZONE: TimeZone = TimeZone.getTimeZone("Asia/Shanghai")
    const val REFRESH = "app.guga.schedule.REFRESH_WIDGETS"
    fun dateKey(day: Calendar): String =
        SimpleDateFormat("yyyy-MM-dd", Locale.ROOT).apply { timeZone = ZONE }.format(day.time)
    fun todayCourses(c: Context, now: Calendar) = todayCourses(snapshot(c), now)
    fun todayCourses(data: JSONObject, now: Calendar): List<JSONObject> {
        val list = data.optJSONObject("days")?.optJSONArray(dateKey(now)) ?: return emptyList()
        // 旧版快照里每天是一行行文字，取不到对象就跳过，等 App 下次打开重写。
        return (0 until list.length()).mapNotNull { list.optJSONObject(it) }
    }
    /** 未结束且距今 [withinDays] 天内的考试，返回 (考试对象, 剩余自然日数)。 */
    fun upcomingExams(data: JSONObject, now: Calendar, withinDays: Int = 45): List<Pair<JSONObject, Int>> {
        val list = data.optJSONArray("exams") ?: return emptyList()
        val todayKey = dateKey(now)
        val minute = now.get(Calendar.HOUR_OF_DAY) * 60 + now.get(Calendar.MINUTE)
        val utc = SimpleDateFormat("yyyy-MM-dd", Locale.ROOT).apply { timeZone = TimeZone.getTimeZone("UTC") }
        val todayUtc = runCatching { utc.parse(todayKey)!!.time }.getOrNull() ?: return emptyList()
        val result = mutableListOf<Pair<JSONObject, Int>>()
        for (i in 0 until list.length()) {
            val exam = list.optJSONObject(i) ?: continue
            val date = exam.optString("date")
            val examUtc = runCatching { utc.parse(date)?.time }.getOrNull() ?: continue
            val days = ((examUtc - todayUtc) / 86_400_000).toInt()
            if (days < 0 || days > withinDays) continue
            if (days == 0 && endMinute(exam) <= minute) continue
            result.add(exam to days)
        }
        return result.sortedWith(compareBy<Pair<JSONObject, Int>>({ it.second }, { minuteOf(it.first.optString("start")) ?: 0 }))
    }
    fun minuteOf(clock: String): Int? {
        val parts = clock.split(":")
        if (parts.size != 2) return null
        val h = parts[0].trim().toIntOrNull() ?: return null
        val m = parts[1].trim().toIntOrNull() ?: return null
        return h * 60 + m
    }
    /** 下课时间；没有就按上课时间，再没有就当作全天有效。 */
    fun endMinute(course: JSONObject): Int =
        minuteOf(course.optString("end")) ?: minuteOf(course.optString("start")) ?: 24 * 60
    /** 只发一条普通通知：和手机绑定的手表由系统转过去，不要设成只留本机（setLocalOnly）。 */
    fun notify(c: Context, index: Int) {
        val row = snapshot(c).optJSONArray("reminders")?.optJSONObject(index) ?: return
        if (kotlin.math.abs(row.getLong("time") - System.currentTimeMillis()) > 2*60*60*1000) return
        val color = runCatching { tint(Color.parseColor(row.optString("color"))) }.getOrNull()
        post(c, index, row.getString("title"), row.getString("body"), row.optLong("start", 0L), color)
    }
    fun notifyTest(c: Context) {
        // 只认最近一次点的测试，过期的旧闹钟（比如改了系统时间）不弹。
        if (kotlin.math.abs(prefs(c).getLong(TEST, 0) - System.currentTimeMillis()) > 10 * 60 * 1000) return
        post(c, TEST_ID, "测试提醒", "能看到这条横幅，上课前的提醒就能正常弹出")
    }
    private const val TEST_ID = 0x7E57

    /** 通知里的课程色：App 色板是 Material 的高饱和色，在通知和超级岛上发刺；换成最接近的 iOS 系统色（深色版），
     *  各色明度一致。色板以外的自定义颜色原样用。 */
    private val appleTints = mapOf(
        0x448AFF to 0x0A84FF, 0xFF9800 to 0xFF9F0A, 0x9C27B0 to 0xBF5AF2, 0x00C853 to 0x30D158,
        0xFF5252 to 0xFF453A, 0x26A69A to 0x40C8E0, 0x5C6BC0 to 0x5E5CE6, 0xE6A100 to 0xFFD60A,
        0xEC407A to 0xFF375F, 0x29B6F6 to 0x64D2FF, 0x8D6E63 to 0xAC8E68, 0x7CB342 to 0x66D4CF,
    )
    fun tint(color: Int): Int = appleTints[color and 0xFFFFFF]?.let { it or 0xFF000000.toInt() } ?: color
    /** 开发者模式「通知预览」：和真实提醒同一个构造，课程与时间由 [NotifyPreview] 编出来。 */
    fun preview(c: Context, id: Int, title: String, body: String, start: Long, color: Int) =
        post(c, id, title, body, start, color)
    const val DISMISS = "app.guga.schedule.DISMISS_REMINDER"
    private fun builder(c: Context) = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(c, CHANNEL)
        else @Suppress("DEPRECATION") Notification.Builder(c)
            .setPriority(Notification.PRIORITY_HIGH).setDefaults(Notification.DEFAULT_ALL)

    /** [start] 是上课时刻：通知头倒数到上课，到点自动消失，免得一天下来堆满过期提醒。 */
    private fun post(c: Context, id: Int, title: String, body: String, start: Long = 0L, color: Int? = null) {
        val manager = c.getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) return
        channel(c)
        val now = System.currentTimeMillis()
        val counting = start > now
        // 不用系统倒计时：HyperOS 横幅上只显示光秃秃的「09:25」，像个钟点。标题已经写了几点上课，
        // 这里和 iOS 一样只显示发出时间。
        fun Notification.Builder.timing() = apply {
            setWhen(now).setShowWhen(true)
            color?.let { setColor(it) }
        }
        val dismiss = PendingIntent.getBroadcast(c, id,
            Intent(c, ReminderReceiver::class.java).setAction(DISMISS).putExtra("id", id),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        @Suppress("DEPRECATION")
        val notification = builder(c).setSmallIcon(R.drawable.ic_stat_guga_paw)
            .setContentTitle(title).setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setCategory(Notification.CATEGORY_REMINDER)
            .timing()
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            // 锁屏只显示「咕嘎课程表」时，给一份不含课名的公开版本，倒计时照常走。
            .setPublicVersion(builder(c).setSmallIcon(R.drawable.ic_stat_guga_paw)
                .setContentTitle("快上课了").timing().build())
            .addAction(Notification.Action.Builder(0, "打开课表", open(c)).build())
            .addAction(Notification.Action.Builder(0, "知道了", dismiss).build())
            .setContentIntent(open(c)).setAutoCancel(true)
            .apply { if (counting && Build.VERSION.SDK_INT >= 26) setTimeoutAfter(start - now) }
            .build()
        manager.notify(id, notification)
    }
}

class ReminderReceiver: BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            "app.guga.schedule.REMIND" -> {
                ScheduleSystem.notify(context, intent.getIntExtra("index",-1))
                // 精确闹钟到点时系统允许拉起前台服务：常驻卡片若被杀，借这次提醒恢复。
                NextClass.ensure(context)
            }
            ScheduleSystem.TEST -> ScheduleSystem.notifyTest(context)
            ScheduleSystem.DISMISS -> context.getSystemService(NotificationManager::class.java)
                .cancel(intent.getIntExtra("id", -1))
            NextClass.WATCHDOG -> NextClass.ensure(context)
            ScheduleSystem.REFRESH -> {
                ScheduleSystem.refreshWidgets(context)
                NextClass.ensure(context)
            }
            else -> ScheduleSystem.restore(context)
        }
    }
}

/** 沿用旧课表组件的类名，升级后已放在桌面上的实例仍然只显示课程。 */
class CourseWidget : ScheduleWidget(small = false, exams = false)
class CourseWidgetSmall : ScheduleWidget(small = true, exams = false)
class ExamWidget : ScheduleWidget(small = false, exams = true)
class ExamWidgetSmall : ScheduleWidget(small = true, exams = true)

abstract class ScheduleWidget(private val small: Boolean, private val exams: Boolean) : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        if (ids.isEmpty()) return
        val data = ScheduleSystem.snapshot(context)
        val now = Calendar.getInstance(ScheduleSystem.ZONE)
        for (id in ids) {
            val height = manager.getAppWidgetOptions(id).getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT)
            manager.updateAppWidget(id, render(context, data, now, height))
        }
        ScheduleSystem.scheduleWidgetRefresh(context)
    }

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: android.os.Bundle) {
        onUpdate(context, manager, intArrayOf(id))
    }

    internal fun render(c: Context, data: JSONObject, now: Calendar, height: Int): RemoteViews {
        val views = RemoteViews(c.packageName, if (small) R.layout.course_widget_small else R.layout.course_widget)
        views.setTextViewText(R.id.date, dateLabel(data, now))
        views.setTextViewText(R.id.heading, if (exams) "近期考试" else "今日课表")
        views.setOnClickPendingIntent(R.id.widget, ScheduleSystem.open(c,
            if (exams) ScheduleSystem.OPEN_EXAMS else ScheduleSystem.OPEN_TIMETABLE))

        // RemoteViews 不会按高度裁掉放不下的行，按桌面给的高度算能完整放几节。
        val maxRows = (if (height <= 0) 2 else if (small) (height - 42) / 42 else (height - 51) / 48).coerceIn(1, 6)
        views.removeAllViews(R.id.list)

        fun addRow(item: JSONObject, time: String, place: String, teacher: String = "") {
            val row = RemoteViews(c.packageName, if (small) R.layout.course_widget_item_small else R.layout.course_widget_item)
            row.setTextViewText(R.id.name, item.optString("name"))
            row.setTextViewText(R.id.time, time)
            row.setTextViewText(R.id.location, place)
            row.setTextViewText(R.id.teacher, teacher)
            row.setViewVisibility(R.id.location, if (small || place.isBlank()) View.GONE else View.VISIBLE)
            row.setViewVisibility(R.id.teacher, if (small || teacher.isBlank()) View.GONE else View.VISIBLE)
            val color = runCatching { Color.parseColor(item.optString("color")) }
                .getOrDefault(if (exams) 0xFF4F46E5.toInt() else 0xFF448AFF.toInt())
            row.setInt(R.id.bar, "setColorFilter", color)
            views.addView(R.id.list, row)
        }

        val empty = if (exams) {
            val upcoming = ScheduleSystem.upcomingExams(data, now)
            for ((exam, days) in upcoming.take(maxRows)) {
                val day = when (days) { 0 -> "今天"; 1 -> "明天"; else -> "${days}天后" }
                val date = exam.optString("date").split("-").drop(1).joinToString(".") { it.removePrefix("0") }
                val start = exam.optString("start")
                val place = listOf(exam.optString("location"), exam.optString("seat")).filter { it.isNotBlank() }.joinToString(" ")
                addRow(exam, if (small) "$day $start" else "$day · $date $start", place)
            }
            if (upcoming.isEmpty()) "近期没有考试" else null
        } else {
            val minute = now.get(Calendar.HOUR_OF_DAY) * 60 + now.get(Calendar.MINUTE)
            val today = ScheduleSystem.todayCourses(data, now)
            val left = today.filter { ScheduleSystem.endMinute(it) > minute }
            for (course in left.take(maxRows)) {
                val end = course.optString("end")
                val time = course.optString("start") + if (end.isEmpty()) "" else "-$end"
                addRow(course, time, course.optString("location"), course.optString("teacher"))
            }
            when {
                today.isEmpty() -> "( ╯' - ')╯\n今天没有课啦"
                left.isEmpty() -> "ヽ(・∀・)ノ\n今天的课都上完啦"
                else -> null
            }
        }
        views.setViewVisibility(R.id.empty, if (empty == null) View.GONE else View.VISIBLE)
        if (empty != null) views.setTextViewText(R.id.empty, empty)
        return views
    }

    /** 「12.3 第15周 周四」；小号放不下周次，只写日期和星期。 */
    private fun dateLabel(data: JSONObject, now: Calendar): String {
        val weekday = "日一二三四五六"[now.get(Calendar.DAY_OF_WEEK) - 1]
        val day = "${now.get(Calendar.MONTH) + 1}.${now.get(Calendar.DAY_OF_MONTH)}"
        if (small) return "$day 周$weekday"
        val week = runCatching {
            // 两个日期都按 UTC 零点解析，相减就是整天数。
            val utc = SimpleDateFormat("yyyy-MM-dd", Locale.ROOT).apply { timeZone = TimeZone.getTimeZone("UTC") }
            val days = (utc.parse(ScheduleSystem.dateKey(now))!!.time - utc.parse(data.getString("monday"))!!.time) / 86_400_000
            if (days < 0) null else (days / 7 + 1).toInt()
        }.getOrNull()?.takeIf { it <= data.optInt("weeks", 0) }
        return if (week == null) "$day 周$weekday" else "$day 第${week}周 周$weekday"
    }
}
