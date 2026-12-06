import CoreHaptics
import Foundation

/// 设置页右下圆钮长按蓄力的触感：按下轻点、连续渐强、走满时重击加余震，中途松手立刻停。
/// 参数（haptic_curve.dart）随 start 从 Flutter 传过来；何时完成由 Flutter 的蓄力动画决定，这里只负责播。
/// 只在主线程调用；引擎的回调都切回主线程再处理。
final class ChargeHaptics {
    /// 连续事件的基础值。强度曲线是乘法控制，基础取 1，曲线值就是实际强度；
    /// 锐度曲线是加法控制，曲线值 = 目标锐度 - 这个基础值。
    private static let baseIntensity: Float = 1
    private static let baseSharpness: Float = 0.15
    /// Core Haptics 一条参数曲线最多 16 个控制点。
    private static let maxCurvePoints = 16

    private let supported = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    private var engine: CHHapticEngine?
    /// 引擎是否在跑；系统停掉（空闲、切后台、服务重置）时由回调清掉，播放失败时也清掉。
    private var running = false
    private var ramp: CHHapticPatternPlayer?
    private var hit: CHHapticPattern?
    /// 这一次蓄力还在不在：stop、finish 之后再来的 stop、finish 什么都不做。
    private var charging = false
    /// 每次 start、stop、finish 加一；引擎异步启动完才执行的播放对不上号就作废，防止松手后又震起来。
    private var generation = 0

    /// phase 是 warm、start、finish、stop。
    /// 返回 false 只表示这台设备做不了（没有 Core Haptics 或引擎起不来），Flutter 退回单点触感；
    /// 这次调用本来就不用震时也返回 true，免得 Flutter 多补一下。
    func handle(phase: String, tune: [String: Any]?) -> Bool {
        guard supported else { return false }
        switch phase {
        case "warm": return withEngine { _ in }
        case "start": return start(tune)
        case "finish": return finish()
        case "stop": stop()
        default: break
        }
        return true
    }

    private func start(_ tune: [String: Any]?) -> Bool {
        stop()
        charging = true
        guard let curve = tune.flatMap(ChargeCurve.init),
              let press = try? CHHapticPattern(events: [Self.transient(curve.press, at: 0)], parameters: []),
              let rise = try? Self.rampPattern(curve),
              let done = try? CHHapticPattern(events: [
                  Self.transient(curve.hit, at: 0),
                  Self.transient((curve.after.1, curve.after.2), at: curve.after.0),
              ], parameters: [])
        else {
            // 参数不对：这次不播蓄力，走满时让 Flutter 退回单点重击。
            hit = nil
            return true
        }
        hit = done
        let current = generation
        return withEngine { [weak self] engine in
            guard let self = self, self.charging, self.generation == current else { return }
            try self.play(press, on: engine)
            self.ramp = try self.play(rise, on: engine)
        }
    }

    private func finish() -> Bool {
        guard charging else { return true }
        charging = false
        generation += 1
        stopRamp()
        guard let done = hit else { return false }
        let current = generation
        return withEngine { [weak self] engine in
            guard let self = self, self.generation == current else { return }
            try self.play(done, on: engine)
        }
    }

    private func stop() {
        generation += 1
        guard charging else { return }
        charging = false
        stopRamp()
    }

    private func stopRamp() {
        try? ramp?.stop(atTime: CHHapticTimeImmediate)
        ramp = nil
    }

    /// 引擎在跑就直接播；没在跑（第一次、空闲自动关了、被系统停了）先异步启动再播。
    /// 以为在跑、播的时候才发现已经停了，也走一遍启动重来。
    private func withEngine(_ body: @escaping (CHHapticEngine) throws -> Void) -> Bool {
        guard let engine = makeEngine() else { return false }
        if running, (try? body(engine)) != nil { return true }
        running = false
        engine.start { [weak self] error in
            DispatchQueue.main.async {
                guard let self = self, self.engine === engine, error == nil else { return }
                self.running = true
                try? body(engine)
            }
        }
        return true
    }

    private func makeEngine() -> CHHapticEngine? {
        if let engine = engine { return engine }
        guard let made = try? CHHapticEngine() else { return nil }
        made.playsHapticsOnly = true
        // 空闲一阵自动关，不常驻耗电；下次用到时 withEngine 再启动。
        made.isAutoShutdownEnabled = true
        made.stoppedHandler = { [weak self, weak made] _ in
            DispatchQueue.main.async {
                guard let self = self, self.engine === made else { return }
                self.running = false
                self.ramp = nil
            }
        }
        made.resetHandler = { [weak self, weak made] in
            DispatchQueue.main.async {
                // 触感服务重置后旧 player 全部失效；正在播的这次丢掉，下次用到时重新启动引擎。
                guard let self = self, self.engine === made else { return }
                self.running = false
                self.ramp = nil
            }
        }
        engine = made
        return made
    }

    @discardableResult
    private func play(_ pattern: CHHapticPattern, on engine: CHHapticEngine) throws -> CHHapticPatternPlayer {
        do {
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
            return player
        } catch {
            running = false
            throw error
        }
    }

    private static func transient(_ value: (Float, Float), at time: TimeInterval) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticTransient, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: value.0),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: value.1),
        ], relativeTime: time)
    }

    /// 一个连续事件从第一个关键帧播到保护时间结束，强度、锐度由两条曲线带着走；
    /// 最后一个关键帧之后曲线保持峰值。按下轻点不在这里：曲线会作用到同一 pattern 的所有事件上。
    private static func rampPattern(_ curve: ChargeCurve) throws -> CHHapticPattern {
        let keys = curve.keys.prefix(maxCurvePoints)
        let begin = keys[keys.startIndex].0
        let event = CHHapticEvent(eventType: .hapticContinuous, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: baseIntensity),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: baseSharpness),
        ], relativeTime: begin, duration: max(0.05, curve.end - begin))
        let intensity = CHHapticParameterCurve(
            parameterID: .hapticIntensityControl,
            controlPoints: keys.map { .init(relativeTime: $0.0, value: $0.1) },
            relativeTime: 0)
        let sharpness = CHHapticParameterCurve(
            parameterID: .hapticSharpnessControl,
            controlPoints: keys.map { .init(relativeTime: $0.0, value: $0.2 - baseSharpness) },
            relativeTime: 0)
        return try CHHapticPattern(events: [event], parameterCurves: [intensity, sharpness])
    }
}

/// haptic_curve.dart 的 toMap()，毫秒换成秒。
private struct ChargeCurve {
    let press: (Float, Float)
    let keys: [(TimeInterval, Float, Float)]
    let hit: (Float, Float)
    let after: (TimeInterval, Float, Float)
    let end: TimeInterval

    init?(_ map: [String: Any]) {
        func nums(_ key: String) -> [Double]? {
            (map[key] as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue }
        }
        guard let press = nums("press"), press.count == 2,
              let ramp = nums("ramp"), !ramp.isEmpty, ramp.count % 3 == 0,
              let hit = nums("hit"), hit.count == 2,
              let after = nums("after"), after.count == 3,
              let end = (map["end"] as? NSNumber)?.doubleValue
        else { return nil }
        self.press = (Float(press[0]), Float(press[1]))
        keys = stride(from: 0, to: ramp.count, by: 3).map {
            (ramp[$0] / 1000, Float(ramp[$0 + 1]), Float(ramp[$0 + 2]))
        }
        self.hit = (Float(hit[0]), Float(hit[1]))
        self.after = (after[0] / 1000, Float(after[1]), Float(after[2]))
        self.end = end / 1000
    }
}
