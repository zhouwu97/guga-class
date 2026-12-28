import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'expression.dart';
import 'lang/guga_lang.dart';
import 'protocol.dart';

class _UndoSnapshot {
  const _UndoSnapshot({required this.document, required this.values});

  final GugaUiDocument document;
  final Map<String, Object> values;
}

/// 单张生成式 UI 卡片的独立状态控制器：
/// - 细粒度 [ValueNotifier] 通知，滑块拖动仅重绘依赖对应变量的局部组件，绝不重建整个聊天页；
/// - 事务回滚：任意派生表达式求值失败（如除零）时回滚旧值；
/// - 流式合并：后续节点到达时保留用户已调整的控件状态，绝不重置；
/// - 增量补丁编辑 + 撤销支持（阶段四 5.9）。
class GugaUiController extends ChangeNotifier {
  GugaUiController(GugaUiDocument initialDocument)
    : _document = initialDocument {
    for (final entry in initialDocument.header.state.entries) {
      _values[entry.key] = entry.value.validateValue(entry.value.initial);
    }
    _recomputeAndValidate();
  }

  final structure = ValueNotifier<int>(0);
  GugaUiDocument _document;
  final Map<String, Object> _values = {};
  Map<String, Object> _snapshot = {};
  final Map<String, ValueNotifier<Object?>> _notifiers = {};
  final List<_UndoSnapshot> _undoStack = [];
  String? _lastError;

  GugaUiDocument get document => _document;
  bool get ended => _document.ended;
  bool get isComplete => _document.isComplete;
  String? get lastError => _lastError;
  bool get canUndoPatch => _undoStack.isNotEmpty;

  Map<String, Object> get snapshot => Map.unmodifiable(_snapshot);

  Object get(String key) {
    if (_snapshot.containsKey(key)) return _snapshot[key]!;
    return evaluate({'ref': key});
  }

  Object evaluate(Object? expr) {
    final evaluator = GugaExprEvaluator(
      stateValues: _values,
      computedDefs: _document.header.computed,
    );
    return evaluator.evaluate(expr);
  }

  ValueListenable<Object?> listenableFor(String key) {
    return _notifiers.putIfAbsent(
      key,
      () => ValueNotifier<Object?>(_snapshot[key]),
    );
  }

  void _recomputeAndValidate() {
    final evaluator = GugaExprEvaluator(
      stateValues: _values,
      computedDefs: _document.header.computed,
    );
    validateBarRanges(_document, evaluator);
    evaluateDisplayValues(_document, evaluator);
    _snapshot = evaluator.evaluateAll();
    _syncNotifiers();
  }

  void _syncNotifiers() {
    for (final entry in _notifiers.entries) {
      final next = _snapshot[entry.key];
      if (entry.value.value != next) {
        entry.value.value = next;
      }
    }
  }

  /// 更新受控状态变量；若任意计算变量求值失败（例如触发除零），自动回滚原值并抛出异常。
  Object set(String key, Object value) {
    final def = _document.header.state[key];
    if (def == null) {
      throw GugaUiProtocolException('未知可变状态：$key');
    }
    final validated = def.validateValue(value);
    final old = _values[key]!;
    if (old == validated) return validated;
    _values[key] = validated;
    try {
      _recomputeAndValidate();
      if (_lastError != null) {
        _lastError = null;
        structure.value++;
      }
      notifyListeners();
      return validated;
    } catch (e) {
      _values[key] = old;
      _recomputeAndValidate();
      _lastError = '$e';
      structure.value++;
      notifyListeners();
      rethrow;
    }
  }

  /// 重置所有可变状态回初始值。
  void resetState() {
    for (final entry in _document.header.state.entries) {
      _values[entry.key] = entry.value.validateValue(entry.value.initial);
    }
    _recomputeAndValidate();
    if (_lastError != null) {
      _lastError = null;
      structure.value++;
    }
    notifyListeners();
  }

  /// 流式渐进到达新节点时平滑合并文档，**严格保留用户已修改的兼容状态**。
  void mergeStreamingDocument(GugaUiDocument next) {
    final nextValues = <String, Object>{};
    for (final entry in next.header.state.entries) {
      final prevDef = _document.header.state[entry.key];
      final existingVal = _values[entry.key];
      if (prevDef != null &&
          prevDef.isCompatibleWith(entry.value) &&
          existingVal != null) {
        try {
          nextValues[entry.key] = entry.value.validateValue(existingVal);
          continue;
        } catch (_) {}
      }
      nextValues[entry.key] = entry.value.validateValue(entry.value.initial);
    }

    final evaluator = GugaExprEvaluator(
      stateValues: nextValues,
      computedDefs: next.header.computed,
    );
    final nextSnap = evaluator.evaluateAll();

    validateBarRanges(next, evaluator);
    evaluateDisplayValues(next, evaluator);
    _document = next;
    _values
      ..clear()
      ..addAll(nextValues);
    _snapshot = nextSnap;
    _syncNotifiers();
    structure.value++;
    notifyListeners();
  }

  /// 应用增量 UI 补丁（阶段四 5.9）：校验节点/引用/环、保留兼容状态、清理孤立节点、支持撤销；
  /// 若补丁校验失败则保持原界面不变。
  void applyPatch(GugaUiPatchRecord patch) {
    final prevDoc = _document;
    final prevValues = Map<String, Object>.from(_values);

    final nextStateDefs = Map<String, GugaStateDef>.from(prevDoc.header.state)
      ..addAll(patch.upsertState);
    final nextComputed = Map<String, Object?>.from(prevDoc.header.computed)
      ..addAll(patch.upsertComputed);
    if (nextStateDefs.length + nextComputed.length >
        GugaUiLimits.maxStateAndComputed) {
      throw const GugaUiProtocolException('补丁后状态与计算变量总数超过上限（64）');
    }
    for (final k in nextComputed.keys) {
      if (nextStateDefs.containsKey(k)) {
        throw GugaUiProtocolException('计算变量与状态变量重名：$k');
      }
    }

    final nextNodes = Map<String, GugaUiNodeRecord>.from(prevDoc.nodes);
    for (final id in patch.removeNodeIds) {
      nextNodes.remove(id);
    }
    for (final n in patch.upsertNodes) {
      nextNodes[n.id] = n;
    }
    final nextRoot = patch.root ?? prevDoc.header.root;
    if (!nextNodes.containsKey(nextRoot)) {
      throw GugaUiProtocolException('补丁后缺少根节点：$nextRoot');
    }

    // 遍历树检查环、深度、多父节点，并自动清理无引用孤立节点
    final reachable = <String>{};
    final stack = <String>{};
    void walk(String id, int depth) {
      if (depth > GugaUiLimits.maxDepth) {
        throw const GugaUiProtocolException('补丁后节点树深度超过上限（24）');
      }
      if (!stack.add(id)) {
        throw GugaUiProtocolException('补丁引入了节点循环引用：$id');
      }
      final node = nextNodes[id];
      if (node == null) {
        throw GugaUiProtocolException('补丁后缺少被引用的节点：$id');
      }
      if (!reachable.add(id)) {
        throw GugaUiProtocolException('节点被多个父节点引用：$id');
      }
      for (final c in node.children ?? const <String>[]) {
        walk(c, depth + 1);
      }
      stack.remove(id);
    }

    walk(nextRoot, 0);
    final prunedNodes = <String, GugaUiNodeRecord>{
      for (final id in reachable) id: nextNodes[id]!,
    };
    if (prunedNodes.length > GugaUiLimits.maxNodes) {
      throw const GugaUiProtocolException('补丁后节点总数超过上限（128）');
    }

    // 保留兼容的已有状态，新状态使用初值
    final nextValues = <String, Object>{};
    for (final entry in nextStateDefs.entries) {
      final oldDef = prevDoc.header.state[entry.key];
      final oldVal = prevValues[entry.key];
      if (oldDef != null &&
          oldDef.isCompatibleWith(entry.value) &&
          oldVal != null) {
        nextValues[entry.key] = entry.value.validateValue(oldVal);
      } else {
        nextValues[entry.key] = entry.value.validateValue(entry.value.initial);
      }
    }

    final evaluator = GugaExprEvaluator(
      stateValues: nextValues,
      computedDefs: nextComputed,
    );
    final nextSnap = evaluator.evaluateAll();

    // 补丁直接携带节点，没有经过流式解析器。
    for (final n in patch.upsertNodes.where((n) => n.type == 'vector')) {
      validateGugaVector(n.props, nextSnap.keys.toSet());
    }
    final patched = GugaUiDocument(
      header: GugaUiStartRecord(
        version: prevDoc.header.version,
        root: nextRoot,
        state: nextStateDefs,
        computed: nextComputed,
      ),
      nodes: prunedNodes,
      ended: prevDoc.ended,
      warnings: prevDoc.warnings,
    );
    validateBarRanges(patched, evaluator);
    evaluateDisplayValues(patched, evaluator);
    _undoStack.add(_UndoSnapshot(document: prevDoc, values: prevValues));
    if (_undoStack.length > 10) _undoStack.removeAt(0);

    _document = patched;
    _values
      ..clear()
      ..addAll(nextValues);
    _snapshot = nextSnap;
    _syncNotifiers();
    structure.value++;
    notifyListeners();
  }

  /// 撤销最近一次增量 UI 补丁编辑。
  bool undoLastPatch() {
    if (_undoStack.isEmpty) return false;
    final snap = _undoStack.removeLast();
    _document = snap.document;
    _values
      ..clear()
      ..addAll(snap.values);
    _recomputeAndValidate();
    structure.value++;
    notifyListeners();
    return true;
  }

  @override
  void dispose() {
    for (final n in _notifiers.values) {
      n.dispose();
    }
    structure.dispose();
    _notifiers.clear();
    super.dispose();
  }
}

/// 按 `workspaceId / sessionId / messageId / cardId` 严格隔离每张生成式 UI 卡片的控制器实例。
/// 临时对话使用独立内存实例并在退出后释放。
class GugaUiStateRegistry {
  final Map<String, GugaUiController> _controllers = {};
  final _source = <String, String>{};
  // 仅记录用户操作后实际绘制成功的帧。删除再插入使顺序等同事件顺序。
  final _controls =
      <
        String,
        ({String source, Map<String, Object?> state, GugaFigureSummary? frame})
      >{};

  // 生成结束时替换组件，刚提交的输入还没绘制。只留到本帧末，不进入历史读数。
  final _pendingInputs =
      <String, ({String source, Map<String, Object?> values})>{};

  void stageInput(String scope, String source, GugaResult? frame) {
    if (frame == null || !frame.hasPrivateInput) {
      _pendingInputs.remove(scope);
      return;
    }
    if (_pendingInputs.isEmpty) {
      SchedulerBinding.instance.addPostFrameCallback(
        (_) => _pendingInputs.clear(),
      );
    }
    _pendingInputs[scope] = (source: source, values: _scalars(frame));
  }

  Map<String, Object?>? pendingInput(String scope, String source) {
    final edit = _pendingInputs[scope];
    return edit != null && edit.source == source ? edit.values : null;
  }

  // 本机恢复所需的标量与发送给模型的可见读数分开。事件闭包不进入注册表。
  static Map<String, Object?> _scalars(GugaResult frame) {
    final state = <String, Object?>{};
    for (final node in frame.allNodes) {
      for (final key in node.eventTargets) {
        final v = frame.state[key];
        if (state.length < 32 &&
            (v == null ||
                v is num && v.isFinite ||
                v is bool ||
                v is String && v.length <= 256)) {
          state[key] = v;
        }
      }
    }
    return Map.unmodifiable(state);
  }

  void rememberFrame(String scope, String source, GugaResult frame) {
    // 输入可能被表达式带到图例、标题、按钮或读数。整张表单的交互帧仅供本机恢复。
    final visible = frame.hasPrivateInput
        ? null
        : GugaFigureSummary.from(frame);
    _controls.remove(scope);
    if (_controls.length >= 32) _controls.remove(_controls.keys.first);
    _controls[scope] = (source: source, state: _scalars(frame), frame: visible);
  }

  // 兼容只有数值的调用者，也经同一帧投影。不能把任意传入的键直接写进历史。
  void rememberControls(String scope, String source, Map<String, num> values) {
    _controls.remove(scope);
    if (values.isEmpty) return;
    try {
      rememberFrame(scope, source, GugaParser().parse(source).evaluate(values));
    } on GugaLangException {
      return;
    }
  }

  Map<String, Object?> controlState(String scope, String source) {
    final saved = _controls[scope];
    return saved != null && saved.source == source ? saved.state : const {};
  }

  Map<String, num> controlValues(String scope, String source) =>
      controlFrame(scope, source)?.values ?? const {};

  bool get hasControlFrames =>
      _controls.values.any((entry) => entry.frame != null);

  GugaFigureSummary? controlFrame(String scope, String source) {
    final saved = _controls[scope];
    return saved != null && saved.source == source ? saved.frame : null;
  }

  ({int index, GugaFigureSummary frame})? latestFrame(
    String scope,
    List<String> sources,
  ) {
    final keys = {for (final (i, _) in sources.indexed) '$scope/$i': i};
    for (final key in _controls.keys.toList().reversed) {
      final i = keys[key];
      if (i == null) continue;
      final saved = _controls[key]!;
      if (saved.source == sources[i] && saved.frame != null) {
        return (index: i, frame: saved.frame!);
      }
    }
    return null;
  }

  String _content(GugaUiDocument doc) => jsonEncode([
    doc.ended,
    doc.warnings,
    doc.header.root,
    doc.header.version,
    doc.header.computed,
    for (final e in doc.header.state.entries)
      [
        e.key,
        e.value.kind.name,
        e.value.initial,
        e.value.min,
        e.value.max,
        e.value.step,
        e.value.options,
      ],
    for (final n in doc.nodes.values)
      [n.id, n.type, n.props, n.children, n.degradedReason],
  ]);

  static String scopeKey({
    required String workspaceId,
    required String sessionId,
    required String messageId,
    required String cardId,
  }) => 'w:$workspaceId|s:$sessionId|m:$messageId|c:$cardId';

  GugaUiController obtain({
    required String scopeKey,
    required GugaUiDocument document,
  }) {
    final existing = _controllers[scopeKey];
    final content = _content(document);
    if (existing != null) {
      if (_source[scopeKey] != content) {
        existing.mergeStreamingDocument(document);
        _source[scopeKey] = content;
      }
      return existing;
    }
    final created = GugaUiController(document);
    _source[scopeKey] = content;
    _controllers[scopeKey] = created;
    return created;
  }

  /// 仅面向当前对话的图解追问，禁止导出选项、任意文本或计算中间量。
  Map<String, num> currentNumbers(String scopeKey) {
    final controller = _controllers[scopeKey];
    if (controller == null) return const {};
    final snapshot = controller.snapshot;
    return {
      for (final entry in controller.document.header.state.entries)
        if (entry.value.kind == GugaStateKind.number &&
            snapshot[entry.key] is num)
          entry.key: snapshot[entry.key] as num,
    };
  }

  /// 允许复选框与选项改变可见读数，不导出选项本身、答题状态或内部变量。
  num? displayedMetric(String scopeKey, GugaUiDocument doc, String id) {
    final controller = _controllers[scopeKey];
    if (controller == null || _source[scopeKey] != _content(doc)) return null;
    final node = controller.document.nodes[id];
    if (node == null || node.isDegraded || node.type != 'metric') return null;
    final value = controller.evaluate(node.props['value']);
    return value is num && value.isFinite ? value : null;
  }

  /// 复选框或选项也会控制显隐。在卡片作用域内求值，只返回当前可见标注。
  List<String>? vectorLabels(String scopeKey, GugaUiDocument doc, String id) {
    final controller = _controllers[scopeKey];
    if (controller == null || _source[scopeKey] != _content(doc)) return null;
    final node = controller.document.nodes[id];
    if (node == null || node.type != 'vector' || node.isDegraded) return null;
    return resolveGugaVector(node.props, controller.snapshot).labels;
  }

  void clearSession(String sessionId) {
    _pendingInputs.removeWhere((k, _) => k.contains('|s:$sessionId|'));
    _controls.removeWhere((k, _) => k.contains('|s:$sessionId|'));
    final toRemove = [
      for (final k in _controllers.keys)
        if (k.contains('|s:$sessionId|')) k,
    ];
    for (final k in toRemove) {
      _source.remove(k);
      _controllers.remove(k)?.dispose();
    }
  }

  void disposeAll() {
    _pendingInputs.clear();
    _controls.clear();
    for (final c in _controllers.values) {
      c.dispose();
    }
    _controllers.clear();
    _source.clear();
  }
}
