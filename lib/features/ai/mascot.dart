import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'glass.dart';

/// 小咕嘎的状态：空闲打瞌睡、认真听你输入、查询中翻课表、回复完成、等你确认变动。
enum PetMood { sleep, listen, work, done, wait }

/// 用户与小咕嘎的互动类型。
enum PetInteraction { tap, combo, dragEnd }

/// 外部触发小咕嘎互动反应的控制器（例如长按菜单里的「摸摸头」）。
class PetController {
  VoidCallback? _pet;
  VoidCallback? _hop;

  void pet() => _pet?.call();
  void hop() => _hop?.call();

  void _attach({VoidCallback? pet, VoidCallback? hop}) {
    _pet = pet;
    _hop = hop;
  }

  void _detach() {
    _pet = null;
    _hop = null;
  }
}

enum _PetReact { none, poke, love }

/// 小咕嘎的对话气泡数据；带 [onTap] 时点击气泡可直接填入提示或执行动作。
class PetSpeech {
  const PetSpeech(this.text, {this.onTap, this.actionHint});
  final String text;
  final VoidCallback? onTap;
  final String? actionHint;
}

/// 小咕嘎：按 App 图标画的 22×22 像素猫耳女仆，坐在 AI 页输入框上沿，跟着回复换动作。
/// 系统打开「减弱动态效果」时只画静止的第一帧。点一下蹦一下并反应，连点可摸头，长按交给 [onLongPress] / [onHide]。
class GugaPet extends StatefulWidget {
  const GugaPet({
    super.key,
    required this.mood,
    this.size = 56,
    this.onHide,
    this.onLongPress,
    this.onInteract,
    this.controller,
    this.bottomAnchored = false,
    this.interactive = true,
    this.dragging = false,
    this.tilt = 0,
  });

  final PetMood mood;
  final double size;

  /// 兼容旧回调：未传 [onLongPress] 时长按触发 [onHide]。
  final VoidCallback? onHide;
  final VoidCallback? onLongPress;
  final ValueChanged<PetInteraction>? onInteract;
  final PetController? controller;

  /// 为真时像素角色脚底紧贴组件底边，方便严丝合缝坐在输入框上沿，不受屏幕 DPR 影响。
  final bool bottomAnchored;

  /// 小尺寸预览图标（如设置项左侧）设为 false，不抢占父级点击。
  final bool interactive;

  /// 正在沿输入框上沿拖动。
  final bool dragging;

  /// 拖动时的轻微倾角（弧度）。
  final double tilt;

  @override
  State<GugaPet> createState() => _GugaPetState();
}

class _GugaPetState extends State<GugaPet> with TickerProviderStateMixin {
  /// 像素小人每秒换 3～4 帧就够，用定时器而不是每帧都跑的动画，省电。
  Timer? clock;
  Timer? reactTimer;
  int frame = 0;
  int _tapStreak = 0;
  DateTime? _lastTap;
  _PetReact _react = _PetReact.none;

  late final hop = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 440),
  );

  @override
  void initState() {
    super.initState();
    widget.controller?._attach(pet: _triggerLove, hop: _triggerHop);
    // 从输入框后面弹出来，快落稳时再蹦一下。
    Future.delayed(const Duration(milliseconds: 200), () {
      if (mounted && !MediaQuery.disableAnimationsOf(context)) {
        hop.forward(from: 0);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      clock?.cancel();
      clock = null;
      frame = 0;
    } else {
      clock ??= Timer.periodic(const Duration(milliseconds: 280), (_) {
        if (mounted) setState(() => frame = (frame + 1) % 16);
      });
    }
  }

  @override
  void didUpdateWidget(GugaPet old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller?._detach();
      widget.controller?._attach(pet: _triggerLove, hop: _triggerHop);
    }
    if (old.mood != widget.mood &&
        widget.mood == PetMood.done &&
        !MediaQuery.disableAnimationsOf(context)) {
      hop.forward(from: 0);
    }
    if (old.dragging && !widget.dragging) {
      _triggerHop();
    }
  }

  @override
  void dispose() {
    widget.controller?._detach();
    clock?.cancel();
    reactTimer?.cancel();
    hop.dispose();
    super.dispose();
  }

  void _triggerHop() {
    if (mounted && !MediaQuery.disableAnimationsOf(context)) {
      hop.forward(from: 0);
    }
  }

  void _triggerLove() {
    if (!mounted) return;
    HapticFeedback.selectionClick();
    _triggerHop();
    _setReaction(_PetReact.love, const Duration(milliseconds: 2200));
  }

  void _setReaction(_PetReact react, Duration duration) {
    reactTimer?.cancel();
    setState(() => _react = react);
    reactTimer = Timer(duration, () {
      if (mounted) setState(() => _react = _PetReact.none);
    });
  }

  void _handleTap() {
    final now = DateTime.now();
    if (_lastTap != null &&
        now.difference(_lastTap!) < const Duration(milliseconds: 1600)) {
      _tapStreak++;
    } else {
      _tapStreak = 1;
    }
    _lastTap = now;

    final combo = _tapStreak >= 3;
    if (combo) {
      HapticFeedback.selectionClick();
      _setReaction(_PetReact.love, const Duration(milliseconds: 2200));
    } else {
      HapticFeedback.lightImpact();
      _setReaction(_PetReact.poke, const Duration(milliseconds: 1500));
    }
    _triggerHop();
    widget.onInteract?.call(combo ? PetInteraction.combo : PetInteraction.tap);
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    final sprite = SizedBox(
      width: widget.size,
      height: widget.size * 26 / 28,
      child: AnimatedBuilder(
        animation: hop,
        builder: (_, _) {
          final t = hop.value;
          // 蹦一下：更轻快的抛物线弹跳，最高 3.2 个像素，落地轻微压扁回弹。
          final up = hop.isAnimating ? math.sin(t * math.pi) * 3.2 : 0.0;
          final squash = !reduce && hop.isAnimating && t > .78
              ? math.sin((t - .78) / .22 * math.pi) * .08
              : 0.0;
          final lift = widget.dragging ? 2.2 : 0.0;
          Widget child = CustomPaint(
            painter: _PetPainter(
              widget.mood,
              frame,
              up + lift,
              MediaQuery.devicePixelRatioOf(context),
              react: _react,
              dragging: widget.dragging,
              bottomAnchored: widget.bottomAnchored,
            ),
          );
          if (squash > 0) {
            child = Transform(
              alignment: Alignment.bottomCenter,
              transform: Matrix4.diagonal3Values(1 + squash, 1 - squash, 1),
              child: child,
            );
          }
          if (!reduce && widget.tilt != 0) {
            child = Transform.rotate(
              angle: widget.tilt,
              alignment: Alignment.bottomCenter,
              child: child,
            );
          }
          return child;
        },
      ),
    );
    if (!widget.interactive) {
      return Semantics(
        label: '小咕嘎，${_moodLabels[widget.mood]}',
        image: true,
        child: sprite,
      );
    }
    final longPress = widget.onLongPress ?? widget.onHide;
    return Semantics(
      label: '小咕嘎，${_moodLabels[widget.mood]}，点按互动，左右拖动散步',
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _handleTap,
        onLongPress: longPress == null
            ? null
            : () {
                HapticFeedback.mediumImpact();
                longPress();
              },
        child: sprite,
      ),
    );
  }
}

/// 贴在对话框上沿的互动轨道：小咕嘎严丝合缝坐在输入框上，支持点按气泡、连点摸头、
/// 左右沿对话框上沿拖动散步，以及长按菜单。
class GugaPetRail extends StatefulWidget {
  const GugaPetRail({
    super.key,
    required this.visible,
    required this.mood,
    required this.position,
    required this.onPositionChanged,
    this.size = 54,
    this.speech,
    this.onInteract,
    this.onLongPress,
    this.onDismissSpeech,
    this.controller,
  });

  final bool visible;
  final PetMood mood;

  /// 小咕嘎沿对话框上沿的归一化位置（0.0 最左 ～ 1.0 最右）。
  final double position;
  final ValueChanged<double> onPositionChanged;
  final double size;
  final PetSpeech? speech;
  final ValueChanged<PetInteraction>? onInteract;
  final VoidCallback? onLongPress;
  final VoidCallback? onDismissSpeech;
  final PetController? controller;

  @override
  State<GugaPetRail> createState() => _GugaPetRailState();
}

class _GugaPetRailState extends State<GugaPetRail> {
  bool _dragging = false;
  double _tilt = 0;

  @override
  Widget build(BuildContext context) {
    final petHeight = widget.size * 26 / 28;
    return PetPresence(
      visible: widget.visible,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxWidth = constraints.maxWidth;
          final travel = math.max(0.0, maxWidth - widget.size);
          final pos = widget.position.clamp(0.0, 1.0);
          final left = travel * pos;
          final speech = widget.speech;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 互动气泡浮在小咕嘎上方，按当前 X 位置对齐并防止裁出左右边界。
              PetSpeechBubble(
                speech: speech,
                align: (pos * 2 - 1).clamp(-1.0, 1.0),
                gap: 4,
                onDismiss: widget.onDismissSpeech,
              ),
              SizedBox(
                height: petHeight,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      left: left,
                      bottom: 0,
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onHorizontalDragStart: travel <= 0
                            ? null
                            : (_) {
                                HapticFeedback.selectionClick();
                                setState(() {
                                  _dragging = true;
                                  _tilt = 0;
                                });
                              },
                        onHorizontalDragUpdate: travel <= 0
                            ? null
                            : (d) {
                                final next = ((left + d.delta.dx) / travel)
                                    .clamp(0.0, 1.0);
                                final tilt = (d.delta.dx * .018).clamp(
                                  -.16,
                                  .16,
                                );
                                setState(() => _tilt = tilt);
                                widget.onPositionChanged(next);
                              },
                        onHorizontalDragEnd: travel <= 0
                            ? null
                            : (_) {
                                HapticFeedback.lightImpact();
                                setState(() {
                                  _dragging = false;
                                  _tilt = 0;
                                });
                                widget.onInteract?.call(PetInteraction.dragEnd);
                              },
                        onHorizontalDragCancel: () {
                          if (_dragging) {
                            setState(() {
                              _dragging = false;
                              _tilt = 0;
                            });
                          }
                        },
                        child: GugaPet(
                          mood: widget.mood,
                          size: widget.size,
                          bottomAnchored: true,
                          dragging: _dragging,
                          tilt: _tilt,
                          controller: widget.controller,
                          onInteract: widget.onInteract,
                          onLongPress: widget.onLongPress,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 气泡的出现、换词和消失，从 [align] 那一侧的底边弹出。
class PetSpeechBubble extends StatelessWidget {
  const PetSpeechBubble({
    super.key,
    required this.speech,
    this.align = 0,
    this.gap = 0,
    this.onDismiss,
  });
  final PetSpeech? speech;
  final double align, gap;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final speech = this.speech;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 220),
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: CurvedAnimation(
          parent: anim,
          curve: Curves.easeOut,
          reverseCurve: Curves.easeIn,
        ),
        child: ScaleTransition(
          scale: Tween<double>(begin: .86, end: 1).animate(
            CurvedAnimation(
              parent: anim,
              curve: Curves.easeOutBack,
              reverseCurve: Curves.easeInCubic,
            ),
          ),
          alignment: Alignment(align, 1),
          child: child,
        ),
      ),
      child: speech == null
          ? const SizedBox.shrink(key: ValueKey('empty'))
          : Padding(
              key: ValueKey(speech.text),
              padding: EdgeInsets.only(bottom: gap),
              child: Align(
                alignment: Alignment(align, 1),
                heightFactor: 1,
                child: _PetBubble(speech: speech, onDismiss: onDismiss),
              ),
            ),
    );
  }
}

class _PetBubble extends StatelessWidget {
  const _PetBubble({required this.speech, this.onDismiss});
  final PetSpeech speech;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final hasAction = speech.onTap != null;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 250),
      child: AiPressable(
        scale: .97,
        onTap: () {
          if (hasAction) {
            HapticFeedback.lightImpact();
            speech.onTap!.call();
          } else {
            onDismiss?.call();
          }
        },
        child: AiGlass(
          radius: 16,
          raised: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    speech.text,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.3,
                      fontWeight: FontWeight.w500,
                      color: dark ? Colors.white : const Color(0xff1c1c1e),
                    ),
                  ),
                ),
                if (hasAction) ...[
                  const SizedBox(width: 4),
                  Icon(
                    Icons.arrow_forward_ios_rounded,
                    size: 11,
                    color: scheme.primary,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 小咕嘎的进出场：收起时往右下缩小、下沉并淡出，钻回输入框后面；
/// 出现时从同一处带回弹弹出。占的高度跟着一起收放，旁边的东西不会跳。
/// 「减弱动态效果」时只淡入淡出。完全收起后移除子组件，计时器随之停掉。
class PetPresence extends StatefulWidget {
  const PetPresence({super.key, required this.visible, required this.child});
  final bool visible;
  final Widget child;

  @override
  State<PetPresence> createState() => _PetPresenceState();
}

class _PetPresenceState extends State<PetPresence>
    with SingleTickerProviderStateMixin {
  late final controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
    reverseDuration: const Duration(milliseconds: 220),
    value: widget.visible ? 1 : 0,
  );
  late final shape = CurvedAnimation(
    parent: controller,
    curve: Curves.easeOutBack,
    reverseCurve: Curves.easeInCubic,
  );

  @override
  void didUpdateWidget(PetPresence old) {
    super.didUpdateWidget(old);
    if (old.visible == widget.visible) return;
    if (widget.visible) {
      controller.forward();
    } else {
      controller.reverse();
    }
  }

  @override
  void dispose() {
    shape.dispose();
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    return AnimatedBuilder(
      animation: controller,
      child: widget.child,
      builder: (context, child) {
        final t = controller.value;
        if (t == 0 && !widget.visible) return const SizedBox.shrink();
        final s = reduce ? 1.0 : shape.value;
        final height = (reduce ? t : Curves.easeOutCubic.transform(t)).clamp(
          0.0,
          1.0,
        );
        return IgnorePointer(
          ignoring: !widget.visible,
          child: Align(
            alignment: Alignment.bottomCenter,
            widthFactor: 1,
            heightFactor: height,
            child: Opacity(
              opacity: Curves.easeOut.transform(t.clamp(0.0, 1.0)),
              child: Transform.translate(
                offset: Offset(0, (1 - s) * 10),
                child: Transform.scale(
                  scale: .6 + .4 * s,
                  // 缩放中心在小咕嘎脚底，像钻回输入框后面。
                  alignment: Alignment.bottomCenter,
                  child: child,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

const _moodLabels = {
  PetMood.sleep: '在打瞌睡',
  PetMood.listen: '在听你输入',
  PetMood.work: '在翻课表',
  PetMood.done: '回答完了',
  PetMood.wait: '等你确认',
};

const _palette = {
  'K': Color(0xff4a3b45),
  'H': Color(0xfff3dedf),
  'h': Color(0xffd6b2bb),
  'E': Color(0xfff29bb2),
  'W': Color(0xffffffff),
  'B': Color(0xff2a2229),
  'S': Color(0xffffeee6),
  'P': Color(0xffc24d86),
  'w': Color(0xffffffff),
  'p': Color(0xfff8a9b9),
  'M': Color(0xffc0506a),
  'D': Color(0xff2d2830),
  'G': Color(0xfff2c14e),
  'Y': Color(0xffffcc33),
  'O': Color(0xffe08a00),
  'C': Color(0xff34c759),
  'U': Color(0xff5b8def),
  'u': Color(0xffcfe0ff),
  'k': Color(0xff8a8a8e),
  'R': Color(0xffff5c8a),
};

/// 左半边，右半边镜像。
const _half = [
  '....KK.....',
  '...KEEK.KKK',
  '...KEEKKWWW',
  '..KHEHBBKWK',
  '..KHHHBBHHH',
  '.KHHHHHHHHH',
  '.KHHhHHHHHH',
  'KHHhHHHhHHH',
  'KHhHHSSHSSS',
  'KHhHSSSSSSS',
  'KHhSKKKSSSS',
  'KHhSPwPSSSS',
  'KHhSPPPSSSS',
  'KHhSppSSSSM',
  '.KHhSSSSSSS',
  '.KHHhKKSSSS',
  '..KHHKWWWWG',
  '..KHhKDDWWW',
  '..KHhKDDWWW',
  '...KHKDDWWW',
  '....KKDDDWW',
  '.....KKKKKK',
];

const _happyFace = {
  10: 'KHhSSKSSSSS',
  11: 'KHhSKSKSSSS',
  12: 'KHhSSSSSSSS',
  13: 'KHhSppSSSMM',
};

const _blushFace = {
  10: 'KHhSSKSSSSS',
  11: 'KHhSKSKSSSS',
  12: 'KHhSSSSSSSS',
  13: 'KHhSpppSSMM',
};

const _blinkFace = {
  10: 'KHhSSSSSSSS',
  11: 'KHhSKKKSSSS',
  12: 'KHhSSSSSSSS',
  13: 'KHhSppSSSSM',
};

const _faces = {
  PetMood.sleep: {
    10: 'KHhSSSSSSSS',
    11: 'KHhSKKKSSSS',
    12: 'KHhSSSSSSSS',
    13: 'KHhSppSSSSS',
  },
  PetMood.listen: <int, String>{},
  PetMood.work: {10: 'KHhSSSSSSSS', 11: 'KHhSKKKSSSS', 12: 'KHhSPPPSSSS'},
  PetMood.done: _happyFace,
  PetMood.wait: <int, String>{},
};

typedef _Px = (int, int, String);

/// 主体左上角在逻辑画布里的位置；逻辑画布 28×26，四周留给道具。
const _ox = 3, _oy = 3;

List<_Px> _card() => [
  for (var x = 6; x < 16; x++)
    for (var y = 17; y < 21; y++) (x, y, 'w'),
  for (var x = 6; x < 16; x++) ...[(x, 16, 'K'), (x, 21, 'K')],
  for (var y = 17; y < 21; y++) ...[(5, y, 'K'), (16, y, 'K')],
  (7, 18, 'U'),
  (8, 18, 'U'),
  (11, 19, 'u'),
  (12, 19, 'u'),
  (7, 20, 'u'),
  (14, 18, 'U'),
  (14, 20, 'u'),
];

const _paw = <_Px>[
  (20, 11, 'K'),
  (21, 11, 'K'),
  (19, 12, 'K'),
  (20, 12, 'H'),
  (21, 12, 'H'),
  (22, 12, 'K'),
  (19, 13, 'K'),
  (20, 13, 'H'),
  (21, 13, 'H'),
  (22, 13, 'K'),
  (20, 14, 'K'),
  (21, 14, 'K'),
  (19, 15, 'K'),
  (20, 15, 'D'),
  (19, 16, 'D'),
];

const _heart = <(int, int)>[(0, 0), (2, 0), (0, 1), (1, 1), (2, 1), (1, 2)];

/// 手环和手机预览共用静态帧。完成对勾在小尺寸下会连到右耳，只保留笑脸和星星。
void paintPetFrame(Canvas canvas, Size size, PetMood mood) {
  _PetPainter(
    mood,
    0,
    0,
    1,
    bottomAnchored: true,
    showCheckmark: false,
  ).paint(canvas, size);
}

class _PetPainter extends CustomPainter {
  const _PetPainter(
    this.mood,
    this.frame,
    this.up,
    this.dpr, {
    this.react = _PetReact.none,
    this.dragging = false,
    this.bottomAnchored = false,
    this.showCheckmark = true,
  });

  final PetMood mood;
  final int frame;
  final double up;
  final _PetReact react;
  final bool dragging;
  final bool bottomAnchored;
  final bool showCheckmark;

  /// 设备像素比：每个像素块按整数个物理像素画，边缘才锐利不发糊。
  final double dpr;

  @override
  void paint(Canvas canvas, Size size) {
    final u = math.max(1, (size.width * dpr / 28).floor()) / dpr;
    final paint = Paint()
      ..isAntiAlias = false
      ..filterQuality = FilterQuality.none;
    double snap(double v) => (v * dpr).roundToDouble() / dpr;

    final canvasW = 28 * u;
    final canvasH = 26 * u;
    final originX = snap((size.width - canvasW) / 2);
    // 贴底锚定：让角色最后一行像素（_oy + 22）严丝合缝贴在 size.height 上，彻底消除浮空缝隙。
    final originY = bottomAnchored
        ? snap(size.height - (_oy + _half.length) * u)
        : snap((size.height - canvasH) / 2);

    void px(num x, num y, String c) {
      paint.color = _palette[c]!;
      final l = snap(originX + x * u);
      final t = snap(originY + y * u);
      canvas.drawRect(
        Rect.fromLTRB(
          l,
          t,
          snap(originX + (x + 1) * u),
          snap(originY + (y + 1) * u),
        ),
        paint,
      );
    }

    final phase = frame % 4;
    // 翻课表时身体上下点一下；听输入时呼吸轻点；完成/点按时蹦。
    final bob = mood == PetMood.work && phase.isOdd ? -.5 : 0.0;
    final dy = _oy - up + bob;

    final Map<int, String> face;
    if (dragging) {
      face = const <int, String>{};
    } else if (react == _PetReact.love) {
      face = _blushFace;
    } else if (react == _PetReact.poke) {
      face = _happyFace;
    } else if (mood == PetMood.listen && frame == 14) {
      face = _blinkFace;
    } else {
      face = _faces[mood]!;
    }

    for (var y = 0; y < _half.length; y++) {
      final left = face[y] ?? _half[y];
      final row = left + left.split('').reversed.join();
      for (var x = 0; x < row.length; x++) {
        if (row[x] != '.') px(x + _ox, y + dy, row[x]);
      }
    }

    if (react == _PetReact.love) {
      // 摸头彩蛋：两颗小爱心一左一右漂起来。
      final float = phase.isOdd ? -1 : 0;
      for (final (x, y) in _heart) {
        px(24 + x, 2 + y + float - up * .5, 'R');
      }
      if (phase.isEven) {
        for (final (x, y) in [(1, 2), (0, 3), (1, 3), (2, 3), (1, 4)]) {
          px(x, y, 'Y');
        }
      }
      return;
    }

    if (react == _PetReact.poke) {
      // 轻点唤醒：右侧一颗粉色小爱心，左侧亮晶晶。
      for (final (x, y) in _heart) {
        px(24 + x, 3 + y - up * .5, 'R');
      }
      for (final (x, y) in [(1, 2), (0, 3), (1, 3), (2, 3), (1, 4)]) {
        px(x, y, 'Y');
      }
      return;
    }

    if (dragging) {
      // 拖动中：小爪子轻摆。
      for (final (x, y, c) in _paw) {
        px(x + _ox, y + dy - 1, c);
      }
      return;
    }

    switch (mood) {
      case PetMood.sleep:
        // 两个 z 轮流出现。
        if (phase < 2) {
          for (final (x, y) in [(23, 5), (24, 5), (24, 6), (23, 7), (24, 7)]) {
            px(x, y, 'k');
          }
        } else {
          for (final (x, y) in [
            (25, 1),
            (26, 1),
            (27, 1),
            (26, 2),
            (25, 3),
            (26, 3),
            (27, 3),
          ]) {
            px(x, y, 'k');
          }
        }
      case PetMood.listen:
        // 认真听你打字：偶尔闪一点小亮光。
        if (phase == 0 || phase == 1) {
          for (final (x, y) in [(25, 2), (24, 3), (25, 3), (26, 3), (25, 4)]) {
            px(x, y, 'Y');
          }
        }
      case PetMood.work:
        for (final (x, y, c) in _card()) {
          px(x + _ox, y + dy, c);
        }
        for (var i = 0; i <= phase && i < 3; i++) {
          px(22 + i * 2, 3, 'k');
        }
      case PetMood.done:
        if (showCheckmark) {
          for (final (x, y) in [
            (22, 6),
            (23, 7),
            (24, 6),
            (25, 5),
            (26, 4),
            (27, 3),
          ]) {
            px(x, y - up, 'C');
          }
        }
        if (phase.isEven) {
          for (final (x, y) in [(1, 2), (0, 3), (1, 3), (2, 3), (1, 4)]) {
            px(x, y, 'Y');
          }
        }
      case PetMood.wait:
        // 举起的手左右摆，感叹号闪。
        final lift = phase.isOdd ? -1 : 0;
        for (final (x, y, c) in _paw) {
          px(x + _ox + (phase.isOdd ? 1 : 0), y + dy + lift, c);
        }
        if (phase != 3) {
          for (final (x, y) in [
            (25, 0),
            (26, 0),
            (25, 1),
            (26, 1),
            (25, 2),
            (26, 2),
            (25, 4),
            (26, 4),
          ]) {
            px(x, y, 'O');
          }
        }
    }
  }

  @override
  bool shouldRepaint(_PetPainter old) =>
      old.mood != mood ||
      old.frame != frame ||
      old.up != up ||
      old.react != react ||
      old.dragging != dragging ||
      old.bottomAnchored != bottomAnchored ||
      old.showCheckmark != showCheckmark;
}
