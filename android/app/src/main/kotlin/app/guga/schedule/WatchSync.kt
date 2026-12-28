package app.guga.schedule

import android.Manifest
import android.bluetooth.BluetoothManager
import android.content.Context
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Base64
import app.guga.link.WatchLink
import org.json.JSONObject
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.MessageDigest
import java.util.concurrent.Executors

/**
 * 把课表送到手表上的咕嘎（仓库 watch/ 目录），走低功耗蓝牙，不需要系统配对，约定见 [WatchLink]。
 * 第一次要在手表上点同意、在手机上输四位数字；之后课表每次投影到系统都会顺带送一次，内容没变就不连。
 * 没送到的，下次打开 App 再试。
 */
object WatchSync {
    val permissions = arrayOf("android.permission.BLUETOOTH_SCAN", "android.permission.BLUETOOTH_CONNECT")

    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    /** 正在配对的连接：手表显示着数字，等用户输入。 */
    @Volatile private var pairing: WatchGatt? = null

    private class Failure(message: String, val code: String = "watch") : IOException(message)

    private fun prefs(c: Context) = c.getSharedPreferences("guga_watch", Context.MODE_PRIVATE)
    private fun SharedPreferences.bytes(key: String) = getString(key, null)?.let { Base64.decode(it, Base64.NO_WRAP) }
    private fun ByteArray.text() = Base64.encodeToString(this, Base64.NO_WRAP)

    /** Android 11 及以下搜索蓝牙要定位权限，不为这个功能去要。 */
    private val supported = Build.VERSION.SDK_INT >= 31
    fun allowed(c: Context) = supported && permissions.all { c.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    fun state(c: Context): Map<String, Any?> = prefs(c).run {
        mapOf("supported" to supported,
            "name" to if (contains("secret")) getString("name", "手表") else null,
            "synced" to getLong("synced", 0),
            "error" to getString("error", null),
            "errorAt" to getLong("errorAt", 0))
    }

    /** 在后台线程做 [work]，结果或失败原因回到主线程。 */
    private fun <T> run(done: (T?, code: String?, error: String?) -> Unit, work: () -> T) = worker.execute {
        var value: T? = null
        var failure: Failure? = null
        try {
            value = work()
        } catch (e: Failure) {
            failure = e
        } catch (_: SecurityException) {
            failure = Failure("没有「附近的设备」权限")
        } catch (e: IOException) {
            failure = Failure(e.message ?: "和手表的连接断了")
        } catch (_: Exception) {
            failure = Failure("和手表的通信出错了")
        }
        main.post { done(value, failure?.code, failure?.message) }
    }

    private fun check(c: Context) {
        if (!supported) throw Failure("需要 Android 12 或更高版本")
        if (!allowed(c)) throw Failure("没有「附近的设备」权限")
        if (c.getSystemService(BluetoothManager::class.java)?.adapter?.isEnabled != true) throw Failure("手机蓝牙没有打开")
    }

    // ───────── 第一次连接 ─────────

    /** 搜旁边开着咕嘎的手表并请求同步，成功时返回手表名，手表上会问同不同意。 */
    fun find(context: Context, done: (String?, String?, String?) -> Unit) {
        val c = context.applicationContext
        cancel()
        run(done) {
            check(c)
            val device = WatchGatt.find(c, 12_000, 1_500, WatchLink::isOpen)
                ?: throw Failure("没有找到手表，请在手表上打开咕嘎，放在手机旁边")
            val link = WatchGatt.connect(c, device, 15_000)
            try {
                val phone = prefs(c).bytes("phone") ?: WatchLink.random(WatchLink.ID)
                    .also { prefs(c).edit().putString("phone", it.text()).commit() }
                val name = Settings.Global.getString(c.contentResolver, Settings.Global.DEVICE_NAME) ?: Build.MODEL
                val raw = name.toByteArray()
                val answer = link.ask(byteArrayOf(WatchLink.PAIR.toByte()) + phone + raw.copyOf(minOf(raw.size, 60)))
                if (answer.firstOrNull()?.toInt() != WatchLink.OK) throw Failure("手表正忙，请回到咕嘎首页再试")
                pairing = link
                link.hello.name
            } catch (e: Exception) {
                link.close()
                throw e
            }
        }
    }

    /** 用户输好了数字。数字不对时失败码是 watch_code，手表已换了一组，可以接着输。 */
    fun pair(context: Context, code: String, done: (Unit?, String?, String?) -> Unit) {
        val c = context.applicationContext
        run(done) {
            val link = pairing ?: throw Failure("和手表的连接断了，请重新连接")
            try {
                val phone = prefs(c).bytes("phone")!!
                val speke = WatchLink.Speke(code)
                val answer = link.ask(byteArrayOf(WatchLink.KEY.toByte()) + speke.public)
                if (answer.size == 1 && answer[0].toInt() == WatchLink.BUSY)
                    throw Failure("请先在手表上点「同意」，再输入数字", "watch_code")
                if (answer.size == 1) throw Failure("数字不对，请输入手表上新的数字", "watch_code")
                if (answer.size != WatchLink.Speke.SIZE + 32) throw IOException("手表的回答不对")
                val theirs = answer.copyOf(WatchLink.Speke.SIZE)
                val agreement = speke.agree(theirs, speke.public, theirs, phone, link.hello)
                val good = WatchLink.same(agreement.watchProof, answer.copyOfRange(WatchLink.Speke.SIZE, answer.size))
                // 对不上时不把自己的证明交出去，送一份空的让手表换数字。
                val last = link.ask(byteArrayOf(WatchLink.PROOF.toByte()) + if (good) agreement.phoneProof else ByteArray(32))
                if (!good || last.firstOrNull()?.toInt() != WatchLink.OK)
                    throw Failure("数字不对，请输入手表上新的数字", "watch_code")
                prefs(c).edit().putString("secret", agreement.secret.text()).putString("name", link.hello.name)
                    .remove("synced").remove("hash").remove("error").commit()
                cancel()
            } catch (e: Failure) {
                throw e
            } catch (e: Exception) {
                cancel()
                throw if (e is IOException) Failure("和手表的连接断了，可能是手表上点了拒绝") else e
            }
        }
    }

    fun cancel() {
        pairing?.close()
        pairing = null
    }

    fun forget(c: Context) = prefs(c).edit().remove("secret").remove("name").remove("synced").remove("hash").remove("error").commit()

    // ───────── 之后 ─────────

    /** 找到配过的那块手表，加密送一次请求，返回手表的回答。 */
    private fun send(c: Context, op: Int, plain: ByteArray, search: Long, timeout: Long): Int {
        val secret = prefs(c).bytes("secret") ?: throw Failure("还没有连接手表")
        val phone = prefs(c).bytes("phone") ?: throw Failure("还没有连接手表")
        val device = WatchGatt.find(c, search, 0) { WatchLink.isMine(it, secret) }
            ?: throw Failure("手表不在旁边，或手表上的咕嘎没在运行")
        WatchGatt.connect(c, device, 10_000).use { link ->
            val session = WatchLink.Session(secret, link.hello.nonce)
            val answer = link.ask(byteArrayOf(op.toByte()) + phone + session.seal(op, plain), timeout)
            if (answer.size == 1) throw Failure("手表已断开这台手机，请重新连接")
            return try { session.open(-op, answer)[0].toInt() }
                catch (_: GeneralSecurityException) { throw Failure("手表的回答不对，请重新连接") }
        }
    }

    /** [force] 是用户点「立即同步」，内容没变也送。[done] 的参数是失败原因。 */
    fun push(context: Context, force: Boolean = false, done: ((String?) -> Unit)? = null) {
        val c = context.applicationContext
        if (!prefs(c).contains("secret")) { done?.invoke("还没有连接手表"); return }
        run<Unit>({ _, _, error ->
            prefs(c).edit().apply { if (error == null) remove("error") else putString("error", error).putLong("errorAt", System.currentTimeMillis()) }.apply()
            done?.invoke(error)
        }) {
            check(c)
            val prefs = prefs(c)
            val secret = prefs.getString("secret", null)
            val snapshot = ScheduleSystem.snapshot(c)
            if (!snapshot.has("days")) throw Failure("还没有可以同步的课表")
            val body = payload(snapshot)
            val hash = MessageDigest.getInstance("SHA-256").digest(body).joinToString("") { "%02x".format(it) }
            if (force || hash != prefs.getString("hash", null)) {
                if (send(c, WatchLink.SCHEDULE, WatchLink.gzip(body), 10_000, 60_000) != WatchLink.OK)
                    throw Failure("手表没能保存课表，请更新手表上的咕嘎")
                // 同步途中用户可能换了手表，别把结果记到另一块上。
                if (prefs.getString("secret", null) == secret)
                    prefs.edit().putString("hash", hash).putLong("synced", System.currentTimeMillis()).commit()
            }
        }
    }

    /** 手表只要课程和考试。课前提醒是手机的普通通知，由系统转到绑定的手表。 */
    private fun payload(snapshot: JSONObject): ByteArray = JSONObject().apply {
        for (key in listOf("monday", "weeks", "days", "exams")) put(key, snapshot.opt(key))
    }.toString().toByteArray()
}
