package app.guga.schedule

import android.content.Context
import android.media.AudioAttributes
import android.os.Build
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
 *
 * 线性马达连续震动时人几乎分不出振幅高低，系统还会再按触感强度缩放，连续渐强听起来就是一直嗡嗡响。
 * 所以改成一下一下点，节奏加速本身就是曲线：
 * 1. 支持系统触感原语（Android 11 起的大多数线性马达）：一串越来越密、越来越重的系统轻点，锐度越高换越脆的原语；
 * 2. 不支持原语：同样节奏的短脉冲。
 * 只在主线程调用。
 */
object Haptics {
    private const val PRESS_MS = 20L
    private const val HIT_MS = 35L
    private const val AFTER_MS = 30L
    private const val PULSE_MS = 12L

    private const val CLICK = VibrationEffect.Composition.PRIMITIVE_CLICK
    private const val TICK = VibrationEffect.Composition.PRIMITIVE_TICK
    private const val LOW_TICK = VibrationEffect.Composition.PRIMITIVE_LOW_TICK

    /** 这一次蓄力还在不在：stop、finish 之后再来的 stop、finish 什么都不做。 */
    private var charging = false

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
        play(v, (if (composes(v)) train(v, curve) else null) ?: pulses(v, curve))
    }

    @androidx.annotation.RequiresApi(26)
    private fun finish(context: Context, v: Vibrator) {
        if (!charging) return
        charging = false
        v.cancel()
        if (touchFeedbackOff(context)) return
        // 重击用 35 毫秒满振幅，比系统点击重，和前面的轻点拉开落差。
        val gap = max(0L, after[0].toLong() - HIT_MS)
        play(v, if (v.hasAmplitudeControl())
            VibrationEffect.createWaveform(
                longArrayOf(0, HIT_MS, gap, AFTER_MS),
                intArrayOf(0, level(hit[0]), 0, level(after[1])), -1)
        // 没有振幅控制时只能开关，余震只能靠更短来显得轻。
        else VibrationEffect.createWaveform(longArrayOf(0, HIT_MS, gap, AFTER_MS * 2 / 3), -1))
    }

    private fun stop(v: Vibrator) {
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

    /** 能不能用系统触感原语拼：要有振幅控制，且 TICK、CLICK 都支持。 */
    private fun composes(v: Vibrator) =
        Build.VERSION.SDK_INT >= 30 && v.hasAmplitudeControl() &&
            v.areAllPrimitivesSupported(TICK, CLICK)

    /** 原语时长，用来把「上一下开始到这一下开始」换成原语之间的停顿；Android 11 拿不到，按 12 毫秒算。 */
    private fun duration(v: Vibrator, primitive: Int): Long =
        if (Build.VERSION.SDK_INT >= 31) v.getPrimitiveDurations(primitive)[0].toLong() else 12L

    /**
     * 节奏蓄力：按下一记系统点击，再按 [Curve.beats] 一下一下点，越往后越密越重。
     * 锐度低用 LOW_TICK（发闷），中间 TICK，高了换 CLICK（清脆），对应 iOS 曲线里锐度往上走。
     */
    @androidx.annotation.RequiresApi(30)
    private fun train(v: Vibrator, curve: Curve): VibrationEffect? {
        if (curve.beats.isEmpty()) return null
        val low = Build.VERSION.SDK_INT >= 31 && v.areAllPrimitivesSupported(LOW_TICK)
        val lengths = HashMap<Int, Long>()
        val c = VibrationEffect.startComposition().addPrimitive(CLICK, curve.press[0].toFloat())
        var prevAt = 0L
        var prevLen = lengths.getOrPut(CLICK) { duration(v, CLICK) }
        for (b in curve.beats) {
            val at = b[0].toLong()
            val primitive = when {
                b[2] < 0.25 && low -> LOW_TICK
                b[2] < 0.45 -> TICK
                else -> CLICK
            }
            c.addPrimitive(primitive, b[1].toFloat().coerceIn(0f, 1f),
                max(0L, at - prevAt - prevLen).toInt())
            prevAt = at
            prevLen = lengths.getOrPut(primitive) { duration(v, primitive) }
        }
        return c.compose()
    }

    /**
     * 不支持原语时的节奏蓄力：同一串 [Curve.beats]，每下一个很短的脉冲。
     * 有振幅控制就按力度定振幅；没有的马达任何非零振幅都按满强度转，只能靠越来越长一点显得越来越重。
     */
    @androidx.annotation.RequiresApi(26)
    private fun pulses(v: Vibrator, curve: Curve): VibrationEffect {
        val amplitude = v.hasAmplitudeControl()
        val timings = arrayListOf(0L, PRESS_MS)
        val levels = arrayListOf(0, level(curve.press[0]))
        var t = PRESS_MS
        for (b in curve.beats) {
            val at = b[0].toLong()
            val on = if (amplitude) PULSE_MS else (6 + 12 * b[1]).toLong()
            if (at < t || at + on > curve.end) continue
            timings += at - t; levels += 0
            timings += on; levels += max(curve.floor, level(b[1]))
            t = at + on
        }
        return if (amplitude)
            VibrationEffect.createWaveform(timings.toLongArray(), levels.toIntArray(), -1)
        else VibrationEffect.createWaveform(timings.toLongArray(), -1)
    }

    /** haptic_curve.dart 的 toMap()。 */
    private class Curve(
        val press: DoubleArray,
        /** 节奏轻点 (毫秒, 力度, 锐度)，Flutter 那边按曲线算好。 */
        val beats: List<DoubleArray>,
        val hit: DoubleArray,
        val after: DoubleArray,
        val end: Long,
        val floor: Int,
    ) {
        companion object {
            private fun nums(value: Any?) =
                (value as? List<*>)?.map { (it as Number).toDouble() }?.toDoubleArray()

            fun of(map: Map<*, *>): Curve? {
                val beats = nums(map["beats"]) ?: return null
                if (beats.isEmpty() || beats.size % 3 != 0) return null
                return Curve(
                    press = nums(map["press"]) ?: return null,
                    beats = beats.toList().chunked(3) { it.toDoubleArray() },
                    hit = nums(map["hit"]) ?: return null,
                    after = nums(map["after"]) ?: return null,
                    end = (map["end"] as? Number)?.toLong() ?: return null,
                    floor = (map["floor"] as? Number)?.toInt() ?: 45,
                )
            }
        }
    }
}
