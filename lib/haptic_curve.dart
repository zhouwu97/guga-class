import 'package:flutter/foundation.dart';

/// 设置页右下圆钮长按蓄力的时长：外圈走满一圈、触发长按动作的时刻。
/// 完成时机只由这里和 Flutter 的蓄力动画决定，原生只负责播震动。
const chargeMs = 1300;

/// 原生蓄力震动比动画多播的保护时间：等 finish 传过去时保持峰值，不留空档；
/// 这段时间里一直没等到 finish 或 stop 就自己停，绝不自己补重击。
const chargeGuardMs = 300;

/// 一组蓄力触感参数。强度、锐度都是 0～1 的实际值，毫秒从按下算起。
/// 所有数都是初始调校值，要在真机上对照着改。
class ChargeTune {
  const ChargeTune({
    required this.label,
    required this.press,
    required this.ramp,
    required this.hit,
    required this.afterMs,
    required this.after,
    this.androidFloor = 45,
  });

  /// 开发者分组里显示的名字。
  final String label;

  /// 按下那一下轻点 (强度, 锐度)，单独播，不受蓄力曲线影响。
  final (double, double) press;

  /// 蓄力曲线关键帧 (毫秒, 强度, 锐度)；最后一帧之后保持峰值到保护时间结束。
  /// iOS 一条曲线最多 16 个点。
  final List<(int, double, double)> ramp;

  /// 走满时的重击 (强度, 锐度)，蓄力峰值要明显低于它。
  final (double, double) hit;

  /// 余震在重击之后多少毫秒，以及它的 (强度, 锐度)。
  final int afterMs;
  final (double, double) after;

  /// Android 振幅下限（0～255）：太弱的振幅很多马达根本转不起来。
  final int androidFloor;

  /// 发给原生的格式：全是数字列表，两端解析都简单。
  Map<String, Object> toMap() => {
    'press': [press.$1, press.$2],
    'ramp': [
      for (final (ms, i, s) in ramp) ...[ms.toDouble(), i, s],
    ],
    'hit': [hit.$1, hit.$2],
    'after': [afterMs.toDouble(), after.$1, after.$2],
    'end': (chargeMs + chargeGuardMs).toDouble(),
    'floor': androidFloor.toDouble(),
  };
}

/// A：仿一键三连的强蓄力，前段柔、后段迅速抬起，峰值 0.85 给重击留出落差。
const chargeTuneStrong = ChargeTune(
  label: '强',
  press: (.40, .55),
  ramp: [
    (60, .10, .15),
    (300, .18, .20),
    (600, .30, .28),
    (900, .50, .40),
    (1150, .72, .55),
    (1270, .85, .65),
  ],
  hit: (1, .90),
  afterMs: 60,
  after: (.35, .45),
);

/// B：柔和蓄力，峰值 0.60，作真机对照。
const chargeTuneSoft = ChargeTune(
  label: '柔',
  press: (.35, .50),
  ramp: [
    (60, .05, .12),
    (300, .09, .15),
    (600, .15, .20),
    (900, .26, .28),
    (1150, .45, .40),
    (1270, .60, .50),
  ],
  hit: (1, .90),
  afterMs: 60,
  after: (.30, .40),
);

/// 当前用哪组：开发者分组里切换，只在内存里，重启回到 A。调完手感后连同开关一起删掉。
final chargeTune = ValueNotifier<ChargeTune>(chargeTuneStrong);
