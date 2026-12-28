import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DeviceGestureSettings;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../ai_endpoint.dart';
import '../../ios.dart';
import 'glass.dart';

/// 列表里显示的模型名：去掉「deepseek-ai/」这类服务商前缀。
String shortModel(String model) {
  final name = model.split('/').last.trim();
  return name.isEmpty ? model : name;
}

const _effortNotes = {
  'low': '日常提问，优先响应速度',
  'medium': '兼顾速度和回答质量',
  'high': '适合复杂分析和多步推导',
  'xhigh': '适合难题，耗时和用量较多',
  'max': '最高推理强度，耗时和用量最多',
};

Color effortColor(BuildContext context, String effort) => effort == 'max'
    ? (IosColors.of(context).dark
          ? const Color(0xffbb9aff)
          : const Color(0xff8148ed))
    : Theme.of(context).colorScheme.primary;

/// AI 设置与接口编辑页共用同一套档位和说明。
Future<String?> showEffortPicker(
  BuildContext context,
  AiEndpoint endpoint,
) async {
  final options = effortOptions(endpoint);
  final picked = await showIosActions(
    context,
    title: '思考强度',
    actions: [for (final level in options) effortLabels[level]!],
    subtitles: {
      for (final level in options) effortLabels[level]!: _effortNotes[level]!,
    },
    selected: effortLabels[selectedEffort(endpoint)],
  );
  return options.where((level) => effortLabels[level] == picked).firstOrNull;
}

Future<String?> showModelPicker(
  BuildContext context,
  String current,
  List<String> models,
) async {
  final groups = groupModels([current, ...models], current: current);
  final all = [...groups.latest, ...groups.rest];
  // 去掉前缀后重名的模型显示全名，免得选错。
  String label(String model) =>
      all.where((m) => shortModel(m) == shortModel(model)).length > 1
      ? model
      : shortModel(model);
  Future<String?> pick(String title, List<String> list, [String? more]) =>
      showIosActions(
        context,
        title: title,
        actions: [for (final model in list) label(model), ?more],
        selected: label(current),
      );
  final more = groups.rest.isEmpty ? null : '更多模型（${groups.rest.length}）';
  var picked = await pick('模型', groups.latest, more);
  if (more != null && picked == more) {
    if (!context.mounted) return null;
    picked = await pick('更多模型', groups.rest);
  }
  return all.where((model) => label(model) == picked).firstOrNull;
}

/// 与输入框共享焦点区域，拖动时保留键盘。
class EffortCard extends StatefulWidget {
  const EffortCard(
    this.endpoint, {
    super.key,
    required this.onChanged,
    required this.onConfig,
  });
  final AiEndpoint endpoint;
  final ValueChanged<String> onChanged;
  final VoidCallback onConfig;
  @override
  State<EffortCard> createState() => _EffortCardState();
}

const _trackRadius = 14.0;
const _thumbRadius = 15.0;

class _EffortCardState extends State<EffortCard> with TickerProviderStateMixin {
  late final position = AnimationController.unbounded(vsync: this);
  late final particles = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 18),
  );
  late List<String> options;
  int index = 0;
  bool dragging = false;
  double grabOffset = 0;
  bool reduceMotion = false;

  @override
  void initState() {
    super.initState();
    _readSelection();
  }

  void _readSelection() {
    options = effortOptions(widget.endpoint);
    index = math.max(0, options.indexOf(selectedEffort(widget.endpoint) ?? ''));
    position.value = index.toDouble();
    dragging = false;
  }

  @override
  void didUpdateWidget(EffortCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final e = widget.endpoint;
    if (e.model != oldWidget.endpoint.model ||
        e.url != oldWidget.endpoint.url ||
        (e.effort != oldWidget.endpoint.effort &&
            selectedEffort(e) != options.elementAtOrNull(index))) {
      _readSelection();
      _syncParticles();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (reduceMotion && position.isAnimating) position.value = index.toDouble();
    _syncParticles();
  }

  void _syncParticles() {
    if (reduceMotion || options.elementAtOrNull(index) != 'max') {
      particles.stop();
    } else if (!particles.isAnimating) {
      particles.repeat();
    }
  }

  @override
  void dispose() {
    position.dispose();
    particles.dispose();
    super.dispose();
  }

  void _preview(int next, {bool feedback = true}) {
    if (index == next) return;
    if (feedback) HapticFeedback.selectionClick();
    setState(() => index = next);
    _syncParticles();
  }

  void _settle(int next, {bool save = true}) {
    dragging = false;
    _preview(next, feedback: save);
    final target = next.toDouble();
    if (reduceMotion || position.value == target) {
      position.value = target;
    } else {
      position.animateTo(
        target,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    }
    if (save && options[next] != selectedEffort(widget.endpoint)) {
      widget.onChanged(options[next]);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (options.isEmpty) return const SizedBox.shrink();
    final e = widget.endpoint;
    final effort = options[index];
    final colors = IosColors.of(context);
    final accent = effortColor(context, effort);

    return AiGlass(
      raised: true,
      radius: 20,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AiPressable(
              key: const ValueKey('guga-ai-config'),
              tooltip: '切换模型',
              scale: .97,
              onTap: widget.onConfig,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      effortLabels[effort]!,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: accent,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                          child: Text(
                            shortModel(e.model),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              color: colors.secondary,
                            ),
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 15,
                          color: colors.secondary,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            Semantics(
              label: '思考强度',
              child: SizedBox(
                height: 44,
                child: LayoutBuilder(builder: _slider),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _slider(BuildContext context, BoxConstraints box) {
    final colors = IosColors.of(context);
    final steps = options.length - 1;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final travel = math.max(1.0, box.maxWidth - 2 * _trackRadius);
    double distance(Offset point) =>
        (rtl ? box.maxWidth - point.dx : point.dx) - _trackRadius;
    double valueAt(Offset point, [double offset = 0]) =>
        ((distance(point) - offset) / travel).clamp(0.0, 1.0) * steps;
    void move(Offset point) {
      if (!dragging) return;
      position.value = valueAt(point, grabOffset);
      _preview(position.value.round());
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: CustomPaint(
            painter: _EffortTrackPainter(
              position: position,
              particles: particles,
              steps: steps,
              hasUltra: options.last == 'max',
              rtl: rtl,
              active: Theme.of(context).colorScheme.primary,
              inactive: colors.fill,
              dot: colors.secondary.withValues(alpha: .42),
            ),
          ),
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 0,
            thumbColor: Colors.white,
            thumbShape: const RoundSliderThumbShape(
              enabledThumbRadius: _thumbRadius,
              elevation: 2,
            ),
            overlayShape: SliderComponentShape.noOverlay,
          ),
          child: AnimatedBuilder(
            animation: position,
            builder: (context, _) {
              // 原生连续滑块的键盘和读屏操作按百分比增减，转为每次一档。
              final value = position.value;
              int level(double v) {
                if ((v - value).abs() < 1e-6) return index;
                return (index + (v > value ? 1 : -1)).clamp(0, steps);
              }

              return Slider(
                padding: const EdgeInsets.symmetric(horizontal: _trackRadius),
                max: steps.toDouble(),
                value: value,
                semanticFormatterCallback: (v) =>
                    effortLabels[options[level(v)]]!,
                onChanged: (v) => _settle(level(v)),
              );
            },
          ),
        ),
        // 已被识别的拖动被系统取消时也会触发 onHorizontalDragEnd，先撤销预览。
        Listener(
          onPointerCancel: (_) {
            if (!dragging) return;
            final saved = selectedEffort(widget.endpoint) ?? options.first;
            _settle(options.indexOf(saved), save: false);
          },
          child: MediaQuery(
            // 缩短横拖的起步距离，同时保留小屏弹窗的纵向滚动。
            data: MediaQuery.of(context).copyWith(
              gestureSettings: const DeviceGestureSettings(touchSlop: 2),
            ),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTapUp: (d) => _settle(valueAt(d.localPosition).round()),
              onHorizontalDragDown: (d) {
                final offset =
                    distance(d.localPosition) - position.value * travel / steps;
                grabOffset = offset.abs() <= _thumbRadius ? offset : 0;
              },
              onHorizontalDragStart: (d) {
                dragging = true;
                move(d.localPosition);
              },
              onHorizontalDragUpdate: (d) => move(d.localPosition),
              onHorizontalDragEnd: (_) {
                if (dragging) _settle(position.value.round());
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// 滑块、填充和刻度共用同一段行程。粒子只重绘轨道，跟随填充边界。
class _EffortTrackPainter extends CustomPainter {
  _EffortTrackPainter({
    required this.position,
    required this.particles,
    required this.steps,
    required this.hasUltra,
    required this.rtl,
    required this.active,
    required this.inactive,
    required this.dot,
  }) : super(repaint: Listenable.merge([position, particles]));

  final Animation<double> position, particles;
  final int steps;
  final bool hasUltra, rtl;
  final Color active, inactive, dot;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(
      0,
      size.height / 2 - _trackRadius,
      size.width,
      2 * _trackRadius,
    );
    final track = RRect.fromRectAndRadius(
      rect,
      const Radius.circular(_trackRadius),
    );
    final spacing = (size.width - 2 * _trackRadius) / steps;
    final x = _trackRadius + position.value * spacing;
    final mix = hasUltra ? (position.value - steps + 1).clamp(0.0, 1.0) : 0.0;
    canvas.save();
    if (rtl) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }
    canvas.clipRRect(track);
    canvas.drawRect(rect, Paint()..color = inactive);
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(0, rect.top, x, rect.bottom));
    canvas.drawRect(rect, Paint()..color = active);
    if (mix > 0) _paintUltra(canvas, rect, mix);
    canvas.restore();
    if (mix < 1) {
      final tick = Paint();
      for (var i = 0; i <= steps; i++) {
        final color = i <= position.value ? const Color(0x90FFFFFF) : dot;
        tick.color = color.withValues(alpha: color.a * (1 - mix));
        canvas.drawCircle(
          Offset(_trackRadius + i * spacing, rect.center.dy),
          2.3,
          tick,
        );
      }
    }
    canvas.restore();
  }

  void _paintUltra(Canvas canvas, Rect rect, double mix) {
    const gradient = LinearGradient(
      colors: [
        Color(0xff2247dd),
        Color(0xff7661fc),
        Color(0xffad80ff),
        Color(0xff7158f9),
      ],
    );
    canvas.drawRect(
      rect,
      Paint()
        ..color = Colors.white.withValues(alpha: mix)
        ..shader = gradient.createShader(rect),
    );
    final t = particles.value;
    final angle = t * 2 * math.pi;
    final star = Paint();
    // 每层在一个周期内走整数圈，位置和亮度在循环边界连续。
    for (var i = 0; i < 32; i++) {
      final phase = i * 2.4;
      final x = (i * .618034 + t * (1 + i % 2)) % 1;
      final y =
          .18 + (i * .414214 % 1) * .64 + .11 * math.sin(angle * 3 + phase);
      final glow = .5 + .5 * math.sin(angle * (5 + i % 4) + phase);
      final center = Offset(
        rect.left + rect.width * x,
        rect.top + rect.height * y,
      );
      final radius = .55 + .16 * (i % 4) + .26 * glow;
      if (i % 4 == 3) {
        star.color = Colors.white.withValues(alpha: .12 * glow * mix);
        canvas.drawCircle(center, radius * 2.3, star);
      }
      star.color = Colors.white.withValues(alpha: (.18 + .74 * glow) * mix);
      canvas.drawCircle(center, radius, star);
    }
  }

  @override
  bool shouldRepaint(_EffortTrackPainter old) =>
      old.steps != steps ||
      old.hasUltra != hasUltra ||
      old.rtl != rtl ||
      old.active != active ||
      old.inactive != inactive ||
      old.dot != dot;
}

/// 服务商的模型列表里混着向量、重排、语音、画图模型，聊天用不了，选模型时先去掉。
bool isChatModel(String model) {
  final m = model.toLowerCase();
  const skip = [
    'embed',
    'bge',
    'rerank',
    'voice',
    'tts',
    'asr',
    'whisper',
    'speech',
    'audio',
    'kolors',
    'flux',
    'stable-diffusion',
    'sdxl',
    'image-',
    'video',
    'wan2',
    'cosy',
    'moderation',
    'dall-e',
    'lora/',
    '-image',
    'ocr',
    'caption',
  ];
  return !skip.any(m.contains);
}

/// 同一系列只留最新的一个：「DeepSeek-V3.2」「DeepSeek-V3.1-Terminus」「DeepSeek-V3」
/// 归成一组，留 V3.2。系列名是去掉版本号、参数量和 Instruct 之类后缀后剩下的部分。
({List<String> latest, List<String> rest}) groupModels(
  Iterable<String> models, {
  String? current,
}) {
  final chat = {
    for (final m in models)
      if (isChatModel(m)) m,
  }.toList();
  String family(String m) => shortModel(m)
      .toLowerCase()
      .replaceAll(RegExp(r'-?\b(a?\d+(\.\d+)?b)\b'), '')
      .replaceAll(
        RegExp(r'-(instruct|chat|preview|terminus|exp|latest|\d{4,})'),
        '',
      )
      .replaceAll(RegExp(r'[\d.]+'), '')
      .replaceAll(RegExp(r'-+$'), '');
  List<num> version(String m) => [
    for (final x in RegExp(r'\d+(\.\d+)?').allMatches(
      shortModel(
        m,
      ).replaceAll(RegExp(r'\b\d+(\.\d+)?b\b', caseSensitive: false), ''),
    ))
      num.parse(x.group(0)!),
  ];
  int newer(String a, String b) {
    final va = version(a), vb = version(b);
    for (var i = 0; i < math.min(va.length, vb.length); i++) {
      if (va[i] != vb[i]) return va[i].compareTo(vb[i]);
    }
    // 版本相同：名字短的是主型号（V3.2 胜过 V3.2-Exp）。
    return shortModel(b).length.compareTo(shortModel(a).length);
  }

  final best = <String, String>{};
  for (final m in chat) {
    final f = family(m);
    final old = best[f];
    if (old == null || newer(m, old) > 0) best[f] = m;
  }
  // 主列表不要太长：每个厂商只列一个最新的通用模型（VL、Coder、Omni 这类专用型号往后放），
  // 当前模型排第一，最多 6 个；其余都收进「更多模型」。
  String org(String m) => m.contains('/')
      ? m.split('/').first.toLowerCase()
      : shortModel(m).split(RegExp(r'[-_.\d]')).first.toLowerCase();
  bool special(String m) => RegExp(
    r'vl|coder|omni|math|guard|thinking',
    caseSensitive: false,
  ).hasMatch(shortModel(m));
  final pick = <String, String>{};
  for (final m in best.values) {
    final o = org(m), old = pick[o];
    if (old == null ||
        (special(old) && !special(m)) ||
        (special(old) == special(m) && newer(m, old) > 0)) {
      pick[o] = m;
    }
  }
  final latest = [
    ?current,
    for (final m in pick.values)
      if (m != current && (current == null || org(m) != org(current))) m,
  ].take(6).toList();
  return (
    latest: latest,
    rest: [
      for (final m in chat)
        if (!latest.contains(m)) m,
    ],
  );
}
