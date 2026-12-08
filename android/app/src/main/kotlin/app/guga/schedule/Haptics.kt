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
 *
 * 线性马达连续震动时人几乎分不出振幅高低，系统还会再按触感强度缩放，连续渐强听起来就是一直嗡嗡响。
 * 所以默认（节奏）按手机能力选：
 * 1. 支持系统触感原语（Android 11 起的大多数线性马达）：一串越来越密、越来越重的系统轻点，锐度越高换越脆的原语；
 * 2. 不支持原语：同样节奏的短脉冲。
 * 开发者分组可切到「连续」作对照：Android 16 且马达支持包络时按强度+锐度曲线播，否则退回逐档振幅。
 * 只在主线程调用。
 */
object Haptics {
    private const val STEP_MS = 20L
    private const val PRESS_MS = 20L
    private const val HIT_MS = 35L
    private const val AFTER_MS = 30L
    private const val PULSE_MS = 12L

    private const val CLICK = VibrationEffect.Composition.PRIMITIVE_CLICK
    private const val TICK = VibrationEffect.Composition.PRIMITIVE_TICK
    private const val LOW_TICK = VibrationEffect.Composition.PRIMITIVE_LOW_TICK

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
        if (curve.rhythm) {
            play(v, (if (composes(v)) train(v, curve) else null) ?: pulses(v, curve))
        } else if (composes(v)) {
            // 连续：按下用系统点击，比自己拼的短脉冲干脆；蓄力从 60 毫秒起接上。
            play(v, VibrationEffect.startComposition()
                .addPrimitive(CLICK, curve.press[0].toFloat())
                .compose())
            val current = generation
            main.postDelayed({
                if (charging && generation == current) {
                    play(v, (if (Build.VERSION.SDK_INT >= 36) envelope(v, curve) else null)
                        ?: ramp(curve, press = false))
                }
            }, curve.rampStart)
        } else {
            play(v, if (v.hasAmplitudeControl()) ramp(curve, press = true) else pulses(v, curve))
        }
    }

    @androidx.annotation.RequiresApi(26)
    private fun finish(context: Context, v: Vibrator) {
        if (!charging) return
        charging = false
        generation++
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
     * 连续蓄力的 Android 16 写法：强度和锐度一起按关键帧渐变，最接近 iOS。
     * 马达不支持包络、或曲线超出它的限制时返回 null，退回逐档振幅。
     */
    @androidx.annotation.RequiresApi(36)
    private fun envelope(v: Vibrator, curve: Curve): VibrationEffect? {
        if (!v.areEnvelopeEffectsSupported()) return null
        val info = v.envelopeEffectInfo
        val min = info.minControlPointDurationMillis
        val maxStep = info.maxControlPointDurationMillis
        if (min < 0 || maxStep <= 0 || min > maxStep) return null
        // (强度, 锐度, 从上一点渐变过来的毫秒)：先很快抬到第一帧，按关键帧走，峰值保持到保护时间结束，最后归零。
        val points = ArrayList<Triple<Float, Float, Long>>()
        fun add(intensity: Double, sharpness: Double, ms: Long) {
            var left = max(min, ms)
            while (left > 0) {
                val step = if (left > maxStep) maxStep else left
                points += Triple(intensity.toFloat().coerceIn(0f, 1f), sharpness.toFloat().coerceIn(0f, 1f), max(min, step))
                left -= step
            }
        }
        val keys = curve.keys
        add(keys[0][1], keys[0][2], min)
        for (k in 1 until keys.size) add(keys[k][1], keys[k][2], keys[k][0].toLong() - keys[k - 1][0].toLong())
        val last = keys.last()
        add(last[1], last[2], curve.end - last[0].toLong())
        add(0.0, last[2], min)
        if (points.size > info.maxSize || points.sumOf { it.third } > info.maxDurationMillis) return null
        return try {
            val b = VibrationEffect.BasicEnvelopeBuilder().setInitialSharpness(keys[0][2].toFloat())
            for ((intensity, sharpness, ms) in points) b.addControlPoint(intensity, sharpness, ms)
            b.build()
        } catch (e: RuntimeException) {
            null
        }
    }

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
        val keys: List<DoubleArray>,
        /** 节奏轻点 (毫秒, 力度, 锐度)，Flutter 那边按曲线算好。 */
        val beats: List<DoubleArray>,
        val rhythm: Boolean,
        val hit: DoubleArray,
        val after: DoubleArray,
        val end: Long,
        val floor: Int,
    ) {
        val rampStart get() = keys.first()[0].toLong()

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
                val beats = nums(map["beats"])?.takeIf { it.size % 3 == 0 } ?: DoubleArray(0)
                return Curve(
                    press = nums(map["press"]) ?: return null,
                    keys = ramp.toList().chunked(3) { it.toDoubleArray() },
                    beats = beats.toList().chunked(3) { it.toDoubleArray() },
                    rhythm = map["style"] != "smooth",
                    hit = nums(map["hit"]) ?: return null,
                    after = nums(map["after"]) ?: return null,
                    end = (map["end"] as? Number)?.toLong() ?: return null,
                    floor = (map["floor"] as? Number)?.toInt() ?: 45,
                )
            }
        }
    }
}
