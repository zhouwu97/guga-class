import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:ui' show PointMode;

import 'package:flutter/cupertino.dart' show CupertinoPageRoute;
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_math_fork/flutter_math.dart' as tex;
import 'package:share_plus/share_plus.dart';

import '../../../../glass_dock.dart' show showDockToast;
import '../../../../ios.dart';
import '../../figure_data.dart';
import '../../security/capabilities.dart';
import '../../../workspaces/workspace.dart';
import '../actions.dart';
import '../expression.dart' show formatGugaNumber;
import '../../answer_math.dart';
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
part 'layout_content.dart';
part 'layout_containers.dart';
part 'layout_lists.dart';
part 'lang_native.dart';
part 'grouped_bars.dart';
part 'sequence.dart';
part 'chart_view.dart';
part 'chart_painter.dart';
part 'life_view.dart';
part 'figure_tools.dart';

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
    this.formScope,
    this.onDraftPrompt,
    this.reserveSuggestions,
    this.figureNumber,
    this.onControlsChanged,
    this.onControlFrame,
    this.incomplete = false,
    this.unfenced = false,
    this.streaming = false,
    this.stopped = false,
    this.tools = false,
    this.images = const {},
    this.loadImage,
  });

  /// 显示全屏与存图按钮。只在完成的聊天回答里打开。
  final bool tools;

  /// 可加载的图片地址。由应用在取得网页时登记，不采信图解源码。
  final Set<String> images;
  final Future<Uint8List> Function(String url)? loadImage;
  final String source;
  final LocalTerm? term;
  final AiCapabilityPolicy capabilities;
  final GugaLangDiagnostics? diagnostics;
  final Map<String, Object?> initialControls;
  final ({GugaUiStateRegistry registry, String scope})? formScope;
  final bool Function(String)? onDraftPrompt;
  final int Function(int count)? reserveSuggestions;
  final int? Function(String)? figureNumber;
  final ValueChanged<Map<String, num>>? onControlsChanged;
  final ValueChanged<GugaResult>? onControlFrame;
  final void Function(String source, String message)? onRenderError;
  final bool incomplete, streaming, unfenced, stopped;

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
  bool _editedForm = false;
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
  Set<String> _suggestions = const {};
  bool _visible(GugaNode node) =>
      node.draftQuestion == null || _suggestions.contains(node.path);
  late Set<String> _images = Set.of(widget.images);
  final diagnostics = GugaLangDiagnostics();
  GugaLangDiagnostics get log => widget.diagnostics ?? diagnostics;

  @override
  void initState() {
    super.initState();
    _load();
    // 终态组件在同一帧接手时，仍从上一次成功显示的值开始，保留原来的失败回退。
    final form = widget.formScope;
    final saved = result;
    if (!widget.streaming &&
        form != null &&
        saved != null &&
        saved.hasPrivateInput) {
      final input = form.registry.pendingInput(form.scope, widget.source);
      if (input != null) _interact(() => saved.update(input));
    }
  }

  // 新工具名可能在第二张图才出现，应用会把常量补到同一围栏开头。
  // 正文仍在追加时沿用同一批动画和初值，解析失败也保留可见前缀。
  static bool _continues(String before, String next) =>
      next.startsWith(before) ||
      next.length > before.length &&
          FigureData.hasBindings(next) &&
          FigureData.withoutBindings(
            next,
          ).startsWith(FigureData.withoutBindings(before));

  @override
  void didUpdateWidget(GugaLangView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.diagnostics != widget.diagnostics) log.current = result;
    if ((oldWidget.onDraftPrompt == null) != (widget.onDraftPrompt == null) ||
        oldWidget.streaming != widget.streaming ||
        oldWidget.incomplete != widget.incomplete ||
        oldWidget.stopped != widget.stopped ||
        oldWidget.term != widget.term ||
        oldWidget.capabilities != widget.capabilities ||
        !setEquals(_images, widget.images) ||
        (oldWidget.loadImage == null) != (widget.loadImage == null) ||
        oldWidget.diagnostics != widget.diagnostics) {
      _images = Set.of(widget.images);
      cache.clear();
      _tree = null;
    }
    if (_open &&
        oldWidget.streaming &&
        oldWidget.incomplete &&
        _continues(oldWidget.source, widget.source)) {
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
        _continues(oldWidget.source, widget.source) &&
        result != null &&
        error == null &&
        _session != null;
    if (extending) {
      _session!.retain(result!);
      _motion.update(result!.nodes, animate: false);
      _load(extending: true);
      // 无围栏表单可在后续内容抵达前填写。聊天收尾会按最终图源恢复，
      // 因此把已填写的本机快照同步到追加后的图源。
      final current = result;
      if (_editedForm &&
          current != null &&
          current.hasPrivateInput &&
          error == null) {
        SchedulerBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              result == current &&
              error == null &&
              _rootErrors.isEmpty) {
            widget.onControlFrame?.call(current);
          }
        });
      }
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
    if (!extending) _editedForm = false;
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
        _session = GugaPrefixSession(continues: _continues);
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
        (widget.unfenced && widget.streaming
            ? GugaPrefixSession(continues: _continues)
            : null);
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

  void _interact(GugaResult Function() action, {bool input = false}) {
    // 无围栏图解的其他根节点仍可操作，值变化后让失败的分支重新布局。
    if (_canRestore) _rootErrors.clear();
    _beforeInteraction ??= result;
    _pendingRender = null;
    _evaluate(action);
    final current = result;
    final form = widget.formScope;
    if (input && widget.streaming && form != null) {
      form.registry.stageInput(
        form.scope,
        widget.source,
        error == null ? current : null,
      );
    }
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
    _editedForm = current.hasPrivateInput;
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
        if (mounted && task != null) setState(() => _interact(task));
      });
    } else {
      _cancelFrame();
      setState(
        () => _interact(() => action(value), input: node.type == 'input'),
      );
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
      !widget.stopped &&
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
    final locked =
        _open || error != null || n.type == 'timer' && widget.stopped;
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
              'carousel',
              ..._lifeControls,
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
        for (final child in n.children)
          // 布局组件按原下标查宽度和弹性，隐藏追问时保留同一位置。
          _visible(child) ? _node(child) : const SizedBox.shrink(),
    ];
    final entry = _motion.arrivals[path];
    Widget child = Builder(
      key: entry == null ? ValueKey(path) : null,
      builder: (context) {
        if (n.type == '#omitted') return _omitted(context, n);
        if (n.type == 'svg') return _svg(context, n, log, _motion.arrivals);
        if (gugaFigureNames.contains(n.type)) return _figure(n, log);
        if (n.type == 'chart') {
          return _Chart(
            GugaChartData.read(n.props),
            locked: locked,
            path: path,
          );
        }
        if (n.draftQuestion case final question?) {
          return _button(
            context,
            n,
            children,
            _canDraft ? () => _draft(n, question) : null,
          );
        }
        final view =
            _life(
              n,
              children,
              (v) => _dispatch(n, 'onChange', v),
              images: _images,
              loadImage: widget.loadImage,
            ) ??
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
                _lifeControls.contains(n.type) ||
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
    final source = FigureData.withoutBindings(widget.source);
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
          onPressed: () => Clipboard.setData(ClipboardData(text: source)),
          icon: const Icon(Icons.copy, size: 16),
          label: const Text('复制源码'),
        ),
        SelectableText(
          source,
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
    // 只筛选当前帧的追问按钮，不改模板、可操作状态或普通按钮。
    final prompts =
        result?.allNodes
            .where((n) => n.draftQuestion != null)
            .take(3)
            .map((n) => n.path)
            .toList() ??
        const <String>[];
    final count =
        widget.reserveSuggestions?.call(prompts.length) ?? prompts.length;
    final shown = prompts.take(count).toSet();
    if (!setEquals(shown, _suggestions)) {
      _suggestions = shown;
      cache.clear();
      _tree = null;
    }
    // 围栏可先于整条回复结束。P4 仍有机会修复时继续展示上一帧。
    if (_literal && (!widget.streaming || result == null)) {
      return Text(FigureData.withoutBindings(widget.source));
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
        children: [
          for (final node in result!.nodes)
            if (_visible(node)) _root(node),
        ],
      );
      cache.removeWhere((key, _) => !active.contains(key));
    }
    final figure = _guard(
      !_grew || reduced
          ? _tree!
          : AnimatedSize(
              duration: _entryTime,
              alignment: Alignment.topCenter,
              curve: Curves.easeOut,
              child: _tree!,
            ),
    );
    // 工具随时可能出现或撤下，图解始终留在同一层级，读数和动画不重置。
    if (!widget.tools) return figure;
    final offer =
        !widget.streaming &&
        result!.allNodes.any((n) => _drawn.contains(n.type));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: 2,
      children: [
        RepaintBoundary(key: _shot, child: figure),
        if (offer)
          _toolbar(
            context,
            onExpand: _expand,
            onShare: () => _shareFigure(context, _shot),
          ),
      ],
    );
  }

  final _shot = GlobalKey();

  /// 从当前读数打开。全屏里的操作互不影响，关闭后原图保持原样。
  void _expand() {
    final now = result;
    if (now == null) return;
    final source = widget.source;
    final navigator = Navigator.of(context, rootNavigator: true);
    final expanded = GugaLangView(
      source,
      initialControls: now.state,
      term: widget.term,
      capabilities: widget.capabilities,
      images: _images,
      loadImage: widget.loadImage,
      stopped: widget.stopped,
      figureNumber: widget.figureNumber,
      reserveSuggestions: (_) => _suggestions.length,
      onDraftPrompt: !_canDraft
          ? null
          : (question) {
              if (!mounted || widget.source != source || !_canDraft) {
                return false;
              }
              navigator.pop();
              return widget.onDraftPrompt!(question);
            },
    );
    final charts = <String, _ChartReading>{};
    final timers = <String, _TimerReading>{};
    _visitFigure(context, (state) {
      if (state is _ChartState) charts[state.path] = state.readingState;
      if (state is _FigureTimerState) timers[state.path] = state.readingState;
    });
    navigator.push(
      CupertinoPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => _FigurePage(expanded, charts: charts, timers: timers),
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
