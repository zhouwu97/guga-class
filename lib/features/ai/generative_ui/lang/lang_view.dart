import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show PointMode;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_math_fork/flutter_math.dart' as tex;

import '../../../../glass_dock.dart' show showDockToast;
import '../../../../ios.dart';
import '../../security/capabilities.dart';
import '../../../workspaces/workspace.dart';
import '../actions.dart';
import '../expression.dart' show formatGugaNumber;
import '../formula.dart';
import '../line_style.dart';
import '../parser.dart' show GugaUiStreamParser;
import '../protocol.dart';
import '../registry.dart';
import '../renderer.dart';
import '../schema.dart';
import '../svg_diagram.dart';
import '../svg_view.dart';
import '../state.dart';
import '../teaching.dart';
import 'delivery_text.dart' show failedFigureHint;
import 'guga_lang.dart';
import 'render_boundary.dart';

part 'lang_svg.dart';
part 'figure_view.dart';
part 'figure_plot.dart';
part 'scatter_view.dart';
part 'figure_plane.dart';
part 'figure_structure.dart';
part 'lang_motion.dart';
part 'lang_layout.dart';
part 'lang_native.dart';
part 'grouped_bars.dart';
part 'sequence.dart';

class GugaLangDiagnostics {
  GugaLangDiagnostics({this.checkBounds = false, this.onPlotWarning});
  final bool checkBounds;
  final ValueChanged<String>? onPlotWarning;
  final Set<String> warnings = {};
  void plotWarning(String message) {
    if (warnings.add(message)) onPlotWarning?.call(message);
  }

  final List<String> renderErrors = [];
  final Set<String> failedRoots = {};
  int evaluations = 0;
  int prefixEvaluations = 0;
  Duration maxPrefixTime = Duration.zero;
  Duration throttle = const Duration(milliseconds: 100);
  GugaResult? current;
}

/// 每个围栏独立持有状态。解析或执行错误只影响本围栏。
class GugaLangView extends StatefulWidget {
  const GugaLangView(
    this.source, {
    super.key,
    this.term,
    this.capabilities = AiCapabilityPolicy.allowAll,
    this.diagnostics,
    this.onRenderError,
    this.initialControls = const {},
    this.onDraftPrompt,
    this.figureNumber,
    this.onControlsChanged,
    this.onControlFrame,
    this.incomplete = false,
    this.unfenced = false,
    this.streaming = false,
  });
  final String source;
  final LocalTerm? term;
  final AiCapabilityPolicy capabilities;
  final GugaLangDiagnostics? diagnostics;
  final Map<String, Object?> initialControls;
  final bool Function(String)? onDraftPrompt;
  final int? Function(String)? figureNumber;
  final ValueChanged<Map<String, num>>? onControlsChanged;
  final ValueChanged<GugaResult>? onControlFrame;
  final void Function(String source, String message)? onRenderError;
  final bool incomplete, streaming, unfenced;

  @override
  State<GugaLangView> createState() => _GugaLangViewState();
}

class _GugaLangViewState extends State<GugaLangView>
    with SingleTickerProviderStateMixin {
  late final _motion = _StreamMotion(this);
  GugaPrefixSession? _session;
  Timer? _cooldown;
  Duration? _lastAttempt;
  bool _due = false;
  bool _arriving = false;
  bool _grew = false;
  final _contentKey = GlobalKey();
  Widget? _tree;
  bool get _open => widget.incomplete && widget.streaming;
  GugaResult? result;
  // 交互只保留上一次可用的快照，不重跑初始化或预演布局。
  GugaResult? _beforeInteraction;
  GugaResult? _pendingRender;
  bool get _canRestore => _beforeInteraction != null && _pendingRender == null;
  String? error;
  bool _literal = false;
  int? frame;
  GugaResult Function()? pending;
  final cache = <String, (GugaNode, Widget)>{};
  final active = <String>{};
  final diagnostics = GugaLangDiagnostics();
  GugaLangDiagnostics get log => widget.diagnostics ?? diagnostics;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(GugaLangView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.diagnostics != widget.diagnostics) log.current = result;
    if ((oldWidget.onDraftPrompt == null) != (widget.onDraftPrompt == null) ||
        oldWidget.streaming != widget.streaming ||
        oldWidget.term != widget.term ||
        oldWidget.capabilities != widget.capabilities ||
        oldWidget.diagnostics != widget.diagnostics) {
      cache.clear();
      _tree = null;
    }
    if (_open &&
        oldWidget.streaming &&
        oldWidget.incomplete &&
        widget.source.startsWith(oldWidget.source)) {
      if (GugaPrefixSession.shouldParse(oldWidget.source, widget.source)) {
        _schedulePrefix();
      }
      return;
    }
    final extending =
        widget.unfenced &&
        oldWidget.unfenced &&
        oldWidget.streaming &&
        !oldWidget.incomplete &&
        widget.source.length > oldWidget.source.length &&
        widget.source.startsWith(oldWidget.source) &&
        result != null &&
        error == null &&
        _session != null;
    if (extending) {
      _session!.retain(result!);
      _motion.update(result!.nodes, animate: false);
      _load(extending: true);
      return;
    }
    if (!oldWidget.incomplete &&
        (!widget.streaming || oldWidget.source != widget.source)) {
      _session = null;
    }
    if (oldWidget.source != widget.source ||
        oldWidget.incomplete != widget.incomplete ||
        widget.incomplete && oldWidget.streaming != widget.streaming) {
      _load();
    }
  }

  void _schedulePrefix() {
    if (_cooldown != null || _due) return;
    final now = SchedulerBinding.instance.currentFrameTimeStamp;
    if (_lastAttempt != null) {
      final remaining = log.throttle - (now - _lastAttempt!);
      if (remaining > Duration.zero) {
        _cooldown = Timer(remaining, () {
          _cooldown = null;
          if (mounted && _open) setState(() => _due = true);
        });
        return;
      }
    }
    _preview();
  }

  void _preview() {
    _due = false;
    _lastAttempt = SchedulerBinding.instance.currentFrameTimeStamp;
    final watch = Stopwatch()..start();
    final next = _session!.preview(widget.source);
    watch.stop();
    log.prefixEvaluations++;
    if (watch.elapsed > log.maxPrefixTime) log.maxPrefixTime = watch.elapsed;
    if (watch.elapsedMicroseconds > 16000) {
      log.throttle = const Duration(milliseconds: 250);
    }
    if (next != null && next.nodes.isNotEmpty && !identical(next, result)) {
      error = null;
      result = log.current = next;
      _arriving = true;
      _tree = null;
    }
  }

  void _load({bool extending = false}) {
    _cancelFrame();
    _beforeInteraction = _pendingRender = null;
    _cooldown?.cancel();
    _cooldown = null;
    _lastAttempt = null;
    _due = false;
    _tree = null;
    log.warnings.clear();
    log.renderErrors.clear();
    log.failedRoots.clear();
    _rootErrors.clear();
    error = null;
    _literal = false;
    if (_open) {
      if (!extending) {
        _session = GugaPrefixSession();
        _grew = false;
        _motion.seen.clear();
        _motion.arrivals.clear();
        cache.clear();
        result = log.current = null;
      }
      if (GugaPrefixSession.shouldParse('', widget.source)) _schedulePrefix();
      return;
    }
    final hadPrefix = _session != null;
    final session =
        _session ??
        (widget.unfenced && widget.streaming ? GugaPrefixSession() : null);
    _session = widget.unfenced && widget.streaming ? session : null;
    if (!hadPrefix) {
      _grew = false;
      cache.clear();
      _motion.arrivals.clear();
      result = log.current = null;
    }
    if (widget.incomplete) {
      error = '第 1 行第 1 列：围栏未闭合';
      return;
    }
    _evaluate(
      () =>
          session?.finish(widget.source) ??
          GugaParser().parse(widget.source).evaluate(widget.initialControls),
    );
    if (widget.unfenced && error != null) {
      try {
        GugaParser().parse(widget.source);
      } on GugaLangException {
        _literal = true;
      }
    }
    _arriving = hadPrefix && error == null;
  }

  void _evaluate(GugaResult Function() action) {
    try {
      log.evaluations++;
      result = log.current = action();
      _tree = null;
      for (final node in result!.allNodes) {
        if (node.type == '#text') continue;
        if (node.type == '#omitted') {
          log.warnings.add('${node.text}（${node.props['reason']}）');
          continue;
        }
        final allowed = gugaComponentProperties[node.type]!;
        for (final name in {
          ...node.props.keys,
          ...node.events.keys,
          if (node.boundState != null) 'bind:value',
        }) {
          if (!allowed.contains(name)) {
            log.warnings.add('<${node.type}> 忽略未知属性 $name');
          }
        }
      }
    } on GugaLangException catch (e) {
      error = e.toString();
    }
  }

  void _cancelFrame() {
    if (frame != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(frame!);
    }
    frame = null;
    pending = null;
  }

  void _interact(GugaResult Function() action) {
    // 无围栏图解的其他根节点仍可操作，值变化后让失败的分支重新布局。
    if (_canRestore) _rootErrors.clear();
    _beforeInteraction ??= result;
    _pendingRender = null;
    setState(() => _evaluate(action));
    final current = result;
    if (current == null || error != null) return;
    // 求值成功后仍可能在本帧布局、绘制时失败。只有实际显示成功的读数才用于
    // 重新打开图解和后续对话；同一帧内的连续操作只提交最后一次。
    _pendingRender = current;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _pendingRender != current) return;
      _beforeInteraction = _pendingRender = null;
      _reportControls(current);
    });
  }

  void _reportControls(GugaResult current) {
    widget.onControlFrame?.call(current);
    final report = widget.onControlsChanged;
    if (report == null) return;
    final values = <String, num>{};
    for (final control in current.allNodes) {
      if (control.type != 'slider' && control.type != 'stepper') continue;
      final id = control.boundState;
      if (id == null || id.length > 48) continue;
      final value = current.state[id];
      if (value is num && value.isFinite) values[id] = value;
      if (values.length == 12) break;
    }
    report(values);
  }

  void _restoreInteraction() {
    final previous = _beforeInteraction;
    if (previous == null || !mounted) return;
    _cancelFrame();
    setState(() {
      result = log.current = previous;
      _beforeInteraction = _pendingRender = null;
      error = null;
      _rootErrors.clear();
      _tree = null;
      cache.clear();
    });
  }

  void _dispatch(GugaNode node, String name, [Object? value]) {
    final action = node.events[name];
    if (action == null || !mounted || widget.incomplete || error != null) {
      return;
    }
    _motion.finish();
    _grew = false;
    if (node.type == 'slider') {
      pending = () => action(value);
      frame ??= SchedulerBinding.instance.scheduleFrameCallback((_) {
        frame = null;
        final task = pending;
        pending = null;
        if (mounted && task != null) _interact(task);
      });
    } else {
      _cancelFrame();
      _interact(() => action(value));
    }
  }

  @override
  void dispose() {
    _cooldown?.cancel();
    _motion.dispose();
    _cancelFrame();
    super.dispose();
  }

  bool get _canDraft =>
      widget.onDraftPrompt != null &&
      !widget.streaming &&
      !widget.incomplete &&
      error == null;

  void _draft(GugaNode n, String question) {
    if (!mounted || !_canDraft || !(result?.allNodes.contains(n) ?? false)) {
      return;
    }
    final dispatcher = GugaActionDispatcher(
      callbacks: GugaActionCallbacks(onDraftPrompt: widget.onDraftPrompt),
    );
    final status = dispatcher.draft(context, question, userTriggered: true);
    if (!status.ok) showDockToast(context, status.message);
  }

  Widget _omitted(BuildContext context, GugaNode n) {
    const hint = '这里有一处内容没能显示';
    final canComplete =
        _canDraft &&
        (widget.figureNumber == null ||
            widget.figureNumber!(widget.source) != null);
    return Semantics(
      button: canComplete,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: canComplete
            ? () {
                final number = widget.figureNumber?.call(widget.source);
                if (widget.figureNumber != null && number == null) {
                  showDockToast(context, '当前话题无法定位这张图');
                  return;
                }
                final target = number == null ? '这张图' : '第$number张图';
                final gaps = result!.allNodes
                    .where((v) => v.type == '#omitted')
                    .toList();
                final which = gaps.length > 1
                    ? '第${gaps.indexOf(n) + 1}处'
                    : '那处';
                _draft(n, '请修改$target，把没显示出来的$which补上，其他不变。');
              }
            : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Text(
            canComplete ? '$hint · 点此补全' : hint,
            style: TextStyle(
              fontSize: 12,
              color: IosColors.of(context).secondary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _node(GugaNode n) {
    final path = n.path;
    final locked = _open || error != null;
    // 前缀中的事件不执行，闭合时换成严格求值产生的事件闭包。
    final reusable =
        locked ||
        n.type == 'svg' ||
        n.children.isEmpty &&
            n.events.isEmpty &&
            !const {
              '#omitted',
              'timeline',
              'week_grid',
              'button',
              'tabs',
            }.contains(n.type) &&
            gugaSchemas[n.type]?.binding == null;
    if (reusable) {
      active.add(path);
      final old = cache[path];
      if (old != null && _sameNode(old.$1, n)) {
        if (n.type != 'svg') _keepChildren(n);
        return old.$2;
      }
    }
    final children = <Widget>[
      if (n.type != 'svg')
        for (final child in n.children) _node(child),
    ];
    final entry = _motion.arrivals[path];
    Widget child = Builder(
      key: entry == null ? ValueKey(path) : null,
      builder: (context) {
        if (n.type == '#omitted') return _omitted(context, n);
        if (n.type == 'svg') return _svg(context, n, log, _motion.arrivals);
        if (gugaFigureNames.contains(n.type)) return _figure(n, log);
        if (n.draftQuestion case final question?) {
          return _button(
            context,
            n,
            children,
            _canDraft ? () => _draft(n, question) : null,
          );
        }
        final view =
            _layout(
              context,
              n,
              children,
              locked ? null : () => _dispatch(n, 'onClick'),
            ) ??
            _Registered(
              node: n,
              term: const {'timeline', 'week_grid'}.contains(n.type)
                  ? widget.term
                  : null,
              capabilities: widget.capabilities,
              log: log,
              locked: locked,
              change: (v) => _dispatch(n, 'onChange', v),
              children: children,
            );
        if (!locked ||
            !(n.type == 'button' ||
                n.type == 'tabs' ||
                gugaSchemas[n.type]?.binding != null)) {
          return view;
        }
        return Semantics(
          enabled: false,
          child: ExcludeFocus(
            child: IgnorePointer(child: Opacity(opacity: .55, child: view)),
          ),
        );
      },
    );
    if (entry != null) child = _reveal(path, entry, child);
    if (reusable) cache[path] = (n, child);
    return child;
  }

  void _keepChildren(GugaNode n) {
    for (final child in n.children) {
      active.add(child.path);
      if (child.type != 'svg') _keepChildren(child);
    }
  }

  Widget _failure(String message) {
    final details = ExpansionTile(
      subtitle: const Text(failedFigureHint),
      title: const Text(
        '图解暂时无法显示',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
      children: [
        Text(
          message,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
        TextButton.icon(
          onPressed: () =>
              Clipboard.setData(ClipboardData(text: widget.source)),
          icon: const Icon(Icons.copy, size: 16),
          label: const Text('复制源码'),
        ),
        SelectableText(
          widget.source,
          style: const TextStyle(fontSize: 13, fontFamily: 'monospace'),
        ),
      ],
    );
    return Card(
      clipBehavior: Clip.antiAlias,
      child: !_canRestore
          ? details
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                details,
                TextButton.icon(
                  onPressed: _restoreInteraction,
                  icon: const Icon(Icons.undo, size: 18),
                  label: const Text('恢复上一步'),
                ),
              ],
            ),
    );
  }

  // 无围栏的相邻图可共用状态，布局失败仍按根节点隔离。
  final _rootErrors = <String, String>{};
  Widget _root(GugaNode node) {
    if (!widget.unfenced) return _node(node);
    final path = node.path;
    final failure = _rootErrors[path];
    if (failure != null) {
      return KeyedSubtree(
        key: ValueKey(path),
        child: widget.streaming && !_canRestore
            ? const SizedBox.shrink()
            : _failure(failure),
      );
    }
    return _guard(_node(node), path: path);
  }

  @override
  Widget build(BuildContext context) {
    if (_due) _preview();
    // 围栏可先于整条回复结束。P4 仍有机会修复时继续展示上一帧。
    if (_literal && (!widget.streaming || result == null)) {
      return Text(widget.source);
    }
    if (error != null && (!widget.streaming || _canRestore)) {
      return _failure(error!);
    }
    if (result != null && result!.nodes.isEmpty && !widget.streaming) {
      return const SizedBox.shrink();
    }
    if (result == null || result!.nodes.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 12,
            children: [
              const Text('正在绘制图解'),
              for (final width in [1.0, .65])
                FractionallySizedBox(
                  widthFactor: width,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: IosColors.of(context).fill,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const SizedBox(height: 12),
                  ),
                ),
            ],
          ),
        ),
      );
    }
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (_arriving) {
      _motion.update(result!.nodes, animate: !reduced);
      _arriving = false;
      _grew = !reduced;
    }
    if (_tree == null || _rootErrors.isNotEmpty) {
      active.clear();
      _tree = Column(
        key: _contentKey,
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [for (final node in result!.nodes) _root(node)],
      );
      cache.removeWhere((key, _) => !active.contains(key));
    }
    return _guard(
      !_grew || reduced
          ? _tree!
          : AnimatedSize(
              duration: _entryTime,
              alignment: Alignment.topCenter,
              curve: Curves.easeOut,
              child: _tree!,
            ),
    );
  }

  Widget _guard(Widget child, {String? path}) {
    final snapshot = result;
    final source = widget.source;
    return GugaRenderBoundary(
      key: path == null ? null : ValueKey('root:$path'),
      onError: (message) {
        if (!mounted || result != snapshot || widget.source != source) return;
        log.renderErrors.add(message);
        if (path != null) log.failedRoots.add(path);
        if (_beforeInteraction != null) {
          // 交互后的错误仅留在本张图，不能作为首帧错误触发修复。
          _pendingRender = null;
        } else if (!widget.incomplete) {
          widget.onRenderError?.call(source, message);
        }
        SchedulerBinding.instance.addPostFrameCallback((_) {
          if (!mounted || result != snapshot || widget.source != source) return;
          setState(() {
            final failure = '布局或绘制失败：$message';
            if (path == null) {
              error = failure;
              result = null;
            } else {
              _rootErrors[path] = failure;
            }
            _tree = null;
            cache.clear();
          });
        });
      },
      child: child,
    );
  }
}

bool _sameNode(GugaNode a, GugaNode b) {
  if (a.path != b.path ||
      a.type != b.type ||
      a.text != b.text ||
      !_sameValue(a.props, b.props) ||
      a.children.length != b.children.length) {
    return false;
  }
  for (var i = 0; i < a.children.length; i++) {
    if (!_sameNode(a.children[i], b.children[i])) return false;
  }
  return true;
}

bool _sameValue(Object? a, Object? b) {
  if (a == b) return true;
  if (a is List && b is List && a.length == b.length) {
    for (var i = 0; i < a.length; i++) {
      if (!_sameValue(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map && b is Map && a.length == b.length) {
    return a.keys.every((k) => b.containsKey(k) && _sameValue(a[k], b[k]));
  }
  return false;
}

double? _number(Object? value) => gugaNumber(value);

extension _Props on GugaNode {
  String str(String key, [String fallback = '']) =>
      props[key] is String ? props[key] as String : fallback;
  double? dim(String key, [double? parent]) {
    final raw = props[key];
    if (raw is String && raw.endsWith('%')) {
      final percent = _number(raw.substring(0, raw.length - 1));
      if (parent == null || !parent.isFinite || percent == null) return null;
      return parent * percent.clamp(0, 100) / 100;
    }
    return _number(
      raw is String && raw.endsWith('px')
          ? raw.substring(0, raw.length - 2)
          : raw,
    )?.clamp(0, 2000);
  }

  String get content =>
      text.isNotEmpty ? text : gugaDisplay(props['value'] ?? '', digits: 4);
}

Color? _color(BuildContext context, Object? raw, {bool foreground = false}) {
  if (raw is! String || raw.length > 100) return null;
  final theme = Theme.of(context);
  final dark = theme.brightness == Brightness.dark;
  final token = switch (raw) {
    'success' => 'green',
    'danger' => 'red',
    'warning' => 'orange',
    _ => raw,
  };
  if (gugaUiAllowedColors.contains(token)) {
    return foreground
        ? gugaTextColor(token, dark: dark)
        : gugaSeriesColor(token, dark: dark);
  }
  switch (token) {
    case 'currentColor':
    case 'default':
      return theme.colorScheme.onSurface;
    case 'secondary':
      return IosColors.of(context).secondary;
    case 'surface-secondary':
      return dark ? const Color(0xff2b3038) : const Color(0xfff3f4f6);
    case 'surface-tertiary':
      return dark ? const Color(0xff3b414b) : const Color(0xffe5e7eb);
    case 'transparent':
      return Colors.transparent;
  }
  final color = parseSvgColor(token);
  if (color == null) return null;
  final hsl = HSLColor.fromColor(color);
  if (foreground && dark && hsl.lightness < .50) {
    return hsl.withLightness(.73).toColor();
  }
  if (!foreground && dark && hsl.lightness > .88) {
    return hsl.withLightness(.23).toColor();
  }
  return color;
}
