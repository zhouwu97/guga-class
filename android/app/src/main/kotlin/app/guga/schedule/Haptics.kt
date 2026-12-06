package app.guga.schedule

import android.content.Context
import android.media.AudioAttributes
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.Settings
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * 设置页右下圆钮长按蓄力的震动：按下轻点，按住从弱到强，走满时一记重击带一下余震，中途松手立刻停。
 * 参数（haptic_curve.dart）随 start 从 Flutter 传过来；何时完成也由 Flutter 的动画决定，这里只负责播。
 * 只在主线程调用。
 */
object Haptics {
    private const val STEP_MS = 20L
    private const val PRESS_MS = 20L
    private const val HIT_MS = 35L
    private const val AFTER_MS = 30L

    private val main = Handler(Looper.getMainLooper())

    /** 这一次蓄力还在不在：stop、finish 之后再来的 stop、finish 什么都不做。 */
    private var charging = false

    /** 每次 start、stop、finish 加一；延后执行的震动对不上号就作废，防止松手后又震起来。 */
    private var generation = 0

    /** 本次蓄力的重击参数，start 时从 tune 里取。 */
    private var hit = doubleArrayOf(1.0, 0.9)
    private var after = doubleArrayOf(60.0, 0.35, 0.45)

    @Suppress("DEPRECATION")
    private fun vibrator(context: Context): Vibrator? =
        if (Build.VERSION.SDK_INT >= 31)
            context.getSystemService(VibratorManager::class.java)?.defaultVibrator
        else context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator

    /**
     * 系统设置里的「触摸反馈」：关掉时一下都不震，也不让 Flutter 退回去补。
     * Android 13 起这个开关由系统按 USAGE_TOUCH 自己处理（见 [play]），不用再读。
     */
    @Suppress("DEPRECATION")
    private fun touchFeedbackOff(context: Context): Boolean =
        Build.VERSION.SDK_INT < 33 &&
            Settings.System.getInt(context.contentResolver, Settings.System.HAPTIC_FEEDBACK_ENABLED, 1) == 0

    /**
     * phase 是 warm、start、finish、stop。
     * 返回 false 只表示这台设备做不了（Android 8 以下或没有马达），调用方自己退回单点触感；
     * 用户关了触感、或这次调用本来就不用震，都返回 true。
     */
    fun charge(context: Context, phase: String, tune: Map<*, *>?): Boolean {
        if (Build.VERSION.SDK_INT < 26) return false
        val v = vibrator(context)?.takeIf { it.hasVibrator() } ?: return false
        when (phase) {
            "start" -> start(context, v, tune)
            "finish" -> finish(context, v)
            "stop" -> stop(v)
        }
        return true
    }

    @androidx.annotation.RequiresApi(26)
    private fun start(context: Context, v: Vibrator, tune: Map<*, *>?) {
        stop(v)
        val curve = tune?.let { Curve.of(it) } ?: return
        hit = curve.hit
        after = curve.after
        charging = true
        if (touchFeedbackOff(context)) return
        val amplitude = v.hasAmplitudeControl()
        if (Build.VERSION.SDK_INT >= 30 && amplitude &&
            v.areAllPrimitivesSupported(VibrationEffect.Composition.PRIMITIVE_CLICK)) {
            // 支持系统原语的马达：按下用系统点击，比自己拼的短脉冲干脆；蓄力从 60 毫秒起接上。
            play(v, VibrationEffect.startComposition()
                .addPrimitive(VibrationEffect.Composition.PRIMITIVE_CLICK, curve.press[0].toFloat())
                .compose())
            val current = generation
            main.postDelayed({
                if (charging && generation == current) play(v, ramp(curve, press = false))
            }, curve.rampStart)
        } else {
            play(v, if (amplitude) ramp(curve, press = true) else pulses(curve))
        }
    }

    @androidx.annotation.RequiresApi(26)
    private fun finish(context: Context, v: Vibrator) {
        if (!charging) return
        charging = false
        generation++
        v.cancel()
        if (touchFeedbackOff(context)) return
        val gap = max(0L, after[0].toLong() - HIT_MS)
        play(v, if (v.hasAmplitudeControl())
            VibrationEffect.createWaveform(
                longArrayOf(0, HIT_MS, gap, AFTER_MS),
                intArrayOf(0, level(hit[0]), 0, level(after[1])), -1)
        // 没有振幅控制时只能开关，余震只能靠更短来显得轻。
        else VibrationEffect.createWaveform(longArrayOf(0, HIT_MS, gap, AFTER_MS * 2 / 3), -1))
    }

    private fun stop(v: Vibrator) {
        generation++
        if (!charging) return
        charging = false
        v.cancel()
    }

    /** 带上「触摸反馈」用途，让系统按用户的触感强度设置缩放（Android 9 起生效）。 */
    @Suppress("DEPRECATION")
    @androidx.annotation.RequiresApi(26)
    private fun play(v: Vibrator, effect: VibrationEffect) {
        when {
            Build.VERSION.SDK_INT >= 33 ->
                v.vibrate(effect, VibrationAttributes.createForUsage(VibrationAttributes.USAGE_TOUCH))
            else -> v.vibrate(effect, AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build())
        }
    }

    private fun level(intensity: Double) = (intensity * 255).roundToInt().coerceIn(1, 255)

    /** 有振幅控制：每 20 毫秒一档，按关键帧线性插值；[press] 时前面先补一下按下轻点。 */
    @androidx.annotation.RequiresApi(26)
    private fun ramp(curve: Curve, press: Boolean): VibrationEffect {
        val timings = ArrayList<Long>()
        val levels = ArrayList<Int>()
        if (press) {
            timings += PRESS_MS; levels += level(curve.press[0])
            timings += max(0L, curve.rampStart - PRESS_MS); levels += 0
        }
        var t = curve.rampStart
        while (t < curve.end) {
            val step = minOf(STEP_MS, curve.end - t)
            timings += step
            levels += max(curve.floor, level(curve.intensityAt(t)))
            t += step
        }
        return VibrationEffect.createWaveform(timings.toLongArray(), levels.toIntArray(), -1)
    }

    /**
     * 没有振幅控制的马达，任何非零振幅都按满强度转，不能拿它连续蓄力。
     * 改成一串很短的点，越到后面越密、稍微越长，靠节奏表现渐强。
     */
    @androidx.annotation.RequiresApi(26)
    private fun pulses(curve: Curve): VibrationEffect {
        val timings = arrayListOf(0L, 15L)
        var t = 15L
        var next = curve.rampStart + 120
        val peak = curve.peak
        while (true) {
            val p = (curve.intensityAt(next) / peak).coerceIn(0.0, 1.0)
            val on = (8 + 10 * p).toLong()
            if (next + on > curve.end) break
            timings += next - t; timings += on
            t = next + on
            next = t + (200 - 150 * p).toLong()
        }
        return VibrationEffect.createWaveform(timings.toLongArray(), -1)
    }

    /** haptic_curve.dart 的 toMap()。 */
    private class Curve(
        val press: DoubleArray,
        val keys: List<DoubleArray>,
        val hit: DoubleArray,
        val after: DoubleArray,
        val end: Long,
        val floor: Int,
    ) {
        val rampStart get() = keys.first()[0].toLong()
        val peak get() = keys.maxOf { it[1] }.takeIf { it > 0 } ?: 1.0

        fun intensityAt(ms: Long): Double {
            val k = keys.indexOfFirst { it[0] > ms }
            if (k == 0) return keys[0][1]
            if (k < 0) return keys.last()[1]
            val (a, b) = keys[k - 1] to keys[k]
            return a[1] + (b[1] - a[1]) * (ms - a[0]) / (b[0] - a[0])
        }

        companion object {
            private fun nums(value: Any?) =
                (value as? List<*>)?.map { (it as Number).toDouble() }?.toDoubleArray()

            fun of(map: Map<*, *>): Curve? {
                val ramp = nums(map["ramp"]) ?: return null
                if (ramp.isEmpty() || ramp.size % 3 != 0) return null
                return Curve(
                    press = nums(map["press"]) ?: return null,
                    keys = ramp.toList().chunked(3) { it.toDoubleArray() },
                    hit = nums(map["hit"]) ?: return null,
                    after = nums(map["after"]) ?: return null,
                    end = (map["end"] as? Number)?.toLong() ?: return null,
                    floor = (map["floor"] as? Number)?.toInt() ?: 45,
                )
            }
        }
    }
}
