import 'dart:convert';

import 'expression.dart';
import 'formula.dart';
import 'protocol.dart';
import 'lookup.dart';
import 'tree_layout.dart';

import 'schema.dart';
export 'schema.dart';

/// 严格的 YYYY-MM-DD，返回 UTC 日期；不存在的日期（如 2 月 30 日）返回 null。
DateTime? _gugaDate(Object? raw) {
  if (raw is! String) return null;
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(raw);
  if (m == null) return null;
  final y = int.parse(m[1]!), mo = int.parse(m[2]!), d = int.parse(m[3]!);
  final dt = DateTime.utc(y, mo, d);
  return dt.year == y && dt.month == mo && dt.day == d ? dt : null;
}

/// 完整解析一段 JSONL 文本（严格校验单行重复键、Schema、表达式、引用、树环与资源上限）。
GugaUiDocument parseGugaUiJsonl(
  String text, {
  bool partial = false,
  bool lenientNodes = false,
}) {
  final parser = GugaUiStreamParser(lenientNodes: lenientNodes);
  parser.addChunk(text);
  return parser.build(partial: partial);
}

/// 流式 JSONL 渐进解析器：
/// - 支持任意 SSE 随机分块与增量 UTF-8 字节解码；
/// - 缓冲至换行符逐行解析，流结束时单独检查尾部；
/// - 检测单行重复 JSON 键、重复节点 ID、循环引用、未知变量与资源上限；
/// - 在 [lenientNodes] 模式下对单个非法/未知节点做局部安全降级，绝不崩溃整条回复。
class GugaUiStreamParser {
  GugaUiStreamParser({this.lenientNodes = false});

  final bool lenientNodes;
  final StringBuffer _lineBuffer = StringBuffer();
  final List<String> _warnings = [];

  int _totalBytes = 0;
  int _recordCount = 0;
  GugaUiStartRecord? _header;
  final Map<String, GugaUiNodeRecord> _nodes = {};
  bool _ended = false;
  String? _fatalError;

  bool get hasHeader => _header != null;
  bool get ended => _ended;
  String? get fatalError => _fatalError;
  List<String> get warnings => List.unmodifiable(_warnings);

  /// 增量解码 UTF-8 字节流（安全处理跨分块的多字节 UTF-8 字符）。
  final List<int> _pendingUtf8 = [];
  void addBytes(List<int> bytes) {
    if (bytes.isEmpty) return;
    _pendingUtf8.addAll(bytes);
    // 尝试解码最大合法前缀，末尾被截断的多字节 UTF-8 留待下一分块
    var end = _pendingUtf8.length;
    while (end > 0 && end > _pendingUtf8.length - 4) {
      try {
        final decoded = utf8.decode(_pendingUtf8.sublist(0, end));
        _pendingUtf8.removeRange(0, end);
        addChunk(decoded);
        return;
      } on FormatException {
        end--;
      }
    }
    if (_pendingUtf8.length >= 4) {
      throw const GugaUiProtocolException('非法的 UTF-8 字节序列');
    }
  }

  void finishBytes() {
    if (_pendingUtf8.isNotEmpty) {
      final decoded = utf8.decode(_pendingUtf8);
      _pendingUtf8.clear();
      addChunk(decoded);
    }
  }

  void addChunk(String chunk) {
    if (chunk.isEmpty) return;
    _totalBytes += utf8.encode(chunk).length;
    if (_totalBytes > GugaUiLimits.maxPayloadBytes) {
      _fatalError = '生成式 UI 内容超过 256 KiB 上限';
      throw GugaUiProtocolException(_fatalError!);
    }
    _lineBuffer.write(chunk);
    final raw = _lineBuffer.toString();
    var start = 0;
    while (true) {
      final nl = raw.indexOf('\n', start);
      if (nl < 0) break;
      final line = raw.substring(start, nl).replaceFirst(RegExp(r'\r$'), '');
      start = nl + 1;
      if (line.trim().isNotEmpty) {
        _ingestLine(line);
      }
    }
    _lineBuffer
      ..clear()
      ..write(raw.substring(start));
  }

  /// 尝试冲刷末尾没有换行符的完整行。
  void flushTail({required bool partial}) {
    final tail = _lineBuffer.toString().trim();
    if (tail.isEmpty) return;
    if (partial) {
      // 流式中间态若尾部是一条尚未收完的不完整 JSON，保留缓冲等待下一块
      try {
        jsonDecode(tail);
      } on FormatException {
        return;
      }
    }
    _lineBuffer.clear();
    _ingestLine(tail);
  }

  void _ingestLine(String rawLine) {
    if (++_recordCount > GugaUiLimits.maxRecords) {
      throw const GugaUiProtocolException('记录行数超过上限（130）');
    }
    assertNoDuplicateJsonKeys(rawLine);
    final Object? decoded;
    try {
      decoded = jsonDecode(rawLine);
    } on FormatException {
      throw GugaUiProtocolException(
        '第 $_recordCount 行 JSON 解析失败',
        code: 'json',
      );
    }
    if (decoded is! Map) {
      throw const GugaUiProtocolException('JSONL 每行必须是 JSON 对象');
    }
    final record = Map<String, dynamic>.from(decoded);
    if (_ended) {
      throw const GugaUiProtocolException('end 标记之后不允许出现额外记录');
    }

    final kind = record['kind'];
    if (_header == null) {
      if (kind != 'start') {
        throw const GugaUiProtocolException('第一条记录必须为 start');
      }
      _header = _parseStart(record);
      return;
    }

    if (kind == 'end') {
      if (record.length != 1) {
        throw const GugaUiProtocolException('end 记录不允许包含额外字段');
      }
      _ended = true;
      return;
    }

    if (kind == 'node') {
      if (_nodes.length >= GugaUiLimits.maxNodes) {
        throw const GugaUiProtocolException('节点总数超过上限（128）');
      }
      late GugaUiNodeRecord node;
      try {
        node = _parseNode(record, _header!);
      } on GugaUiProtocolException catch (e) {
        throw GugaUiProtocolException(
          e.message,
          code: e.code == 'protocol' ? 'node' : e.code,
          nodeId: record['id'] is String ? record['id'] : null,
        );
      }
      if (_nodes.containsKey(node.id)) {
        throw GugaUiProtocolException('节点 ID 重复：${node.id}');
      }
      _nodes[node.id] = node;
      return;
    }

    throw GugaUiProtocolException('不支持的记录类型：$kind');
  }

  GugaUiStartRecord _parseStart(Map<String, dynamic> record) {
    if (record.keys.any(
      (k) =>
          !const {'kind', 'version', 'root', 'state', 'computed'}.contains(k),
    )) {
      throw const GugaUiProtocolException('start 记录包含未知字段');
    }
    if (record['version'] != 1) {
      throw GugaUiProtocolException('不支持的 Guga UI 协议版本：${record['version']}');
    }
    if (!isSafeGugaId(record['root'])) {
      throw const GugaUiProtocolException('非法的 root 节点 ID');
    }
    if (record['state'] is! Map || record['computed'] is! Map) {
      throw const GugaUiProtocolException('start 缺少合法的 state 或 computed 对象');
    }
    final rawState = Map<String, dynamic>.from(record['state'] as Map);
    final rawComputed = Map<String, dynamic>.from(record['computed'] as Map);
    if (rawState.length + rawComputed.length >
        GugaUiLimits.maxStateAndComputed) {
      throw const GugaUiProtocolException('状态与计算变量总数超过上限（64）');
    }

    final stateDefs = <String, GugaStateDef>{};
    for (final entry in rawState.entries) {
      stateDefs[entry.key] = GugaStateDef.parse(entry.key, entry.value);
    }

    final computedDefs = <String, Object?>{};
    for (final entry in rawComputed.entries) {
      if (!isSafeGugaId(entry.key) || stateDefs.containsKey(entry.key)) {
        throw GugaUiProtocolException('计算变量名非法或与状态冲突：${entry.key}');
      }
      computedDefs[entry.key] = entry.value;
    }

    final knownIds = {...stateDefs.keys, ...computedDefs.keys};
    for (final entry in computedDefs.entries) {
      validateGugaExpr(entry.value, knownIdentifiers: knownIds);
    }

    // 预检初始值下全部计算变量是否可安全求值（拦截循环依赖、除零、类型错配）
    final initialValues = <String, Object>{
      for (final e in stateDefs.entries) e.key: e.value.initial,
    };
    GugaExprEvaluator(
      stateValues: initialValues,
      computedDefs: computedDefs,
    ).evaluateAll();

    return GugaUiStartRecord(
      version: 1,
      root: record['root'] as String,
      state: stateDefs,
      computed: computedDefs,
    );
  }

  GugaUiNodeRecord _parseNode(
    Map<String, dynamic> record,
    GugaUiStartRecord header,
  ) {
    if (record.keys.any(
      (k) => !const {'kind', 'id', 'type', 'props', 'children'}.contains(k),
    )) {
      throw const GugaUiProtocolException('node 记录包含未知字段');
    }
    if (!isSafeGugaId(record['id'])) {
      throw const GugaUiProtocolException('非法的节点 ID');
    }
    final id = record['id'] as String;
    final type = record['type'];
    if (type is! String || record['props'] is! Map) {
      throw GugaUiProtocolException('节点 $id 缺少合法的 type 或 props');
    }
    final props = Map<String, dynamic>.from(record['props'] as Map);

    if (!gugaUiKnownTypes.contains(type)) {
      if (lenientNodes) {
        _warnings.add('节点 $id 使用了未注册组件 $type，已安全降级');
        return GugaUiNodeRecord(
          id: id,
          type: type,
          props: props,
          degradedReason: '未支持组件：$type',
        );
      }
      throw GugaUiProtocolException('未知组件类型：$type');
    }

    final isContainer = gugaUiContainerTypes.contains(type);
    List<String>? children;
    if (isContainer) {
      final rawChildren = record['children'];
      if (rawChildren is! List ||
          rawChildren.length > GugaUiLimits.maxChildrenPerNode) {
        throw GugaUiProtocolException('容器节点 $id 的 children 非法');
      }
      final seen = <String>{};
      children = [];
      for (final c in rawChildren) {
        if (!isSafeGugaId(c) || !seen.add(c as String)) {
          throw GugaUiProtocolException('容器节点 $id 包含非法或重复子节点引用');
        }
        children.add(c);
      }
    } else if (record.containsKey('children')) {
      throw GugaUiProtocolException('叶子节点 $id 不允许包含 children');
    }

    try {
      final schema = gugaSchemas[type]!;
      schema.check(props);
      validateNodeProps(id, type, props, header);
    } on GugaUiProtocolException catch (e) {
      if (lenientNodes) {
        _warnings.add('节点 $id 参数校验未通过：${e.message}');
        return GugaUiNodeRecord(
          id: id,
          type: type,
          props: props,
          children: children,
          degradedReason: e.message,
        );
      }
      throw GugaUiProtocolException(e.message, code: e.code, nodeId: id);
    }

    return GugaUiNodeRecord(
      id: id,
      type: type,
      props: props,
      children: children,
    );
  }

  /// 原生绘制组件对嵌套数据的形状和数量有约束，供两种前端共同使用。
  static void validateNodeProps(
    String id,
    String type,
    Map<String, dynamic> props,
    GugaUiStartRecord header, {
    bool Function(Object?)? acceptsColor,
  }) {
    final validColor = acceptsColor ?? gugaUiAllowedColors.contains;
    final knownIds = {...header.state.keys, ...header.computed.keys};

    void checkStr(String field, {bool required = false}) {
      if (!props.containsKey(field)) {
        if (required) {
          throw GugaUiProtocolException('节点 $id 缺少必填字符串属性 $field');
        }
        return;
      }
      final v = props[field];
      if (v is! String || v.length > GugaUiLimits.maxStringLength) {
        throw GugaUiProtocolException('节点 $id 属性 $field 必须为合法短字符串');
      }
    }

    void checkDigits() {
      if (!props.containsKey('digits')) return;
      final d = props['digits'];
      if (d is! int || d < 0 || d > 6) {
        throw GugaUiProtocolException('节点 $id 的 digits 必须为 0–6 整数');
      }
    }

    void checkBind(GugaStateKind expected) {
      final b = props['bind'];
      if (!isSafeGugaId(b)) {
        throw GugaUiProtocolException('节点 $id 缺少合法 bind 标识');
      }
      final def = header.state[b];
      if (def == null || def.kind != expected) {
        throw GugaUiProtocolException('节点 $id 绑定的状态 $b 不存在或类型不匹配');
      }
    }

    void checkSeries(Object? raw) {
      if (raw is! List || raw.isEmpty || raw.length > GugaUiLimits.maxSeries) {
        throw GugaUiProtocolException('节点 $id 的 series 数量非法');
      }
      for (final item in raw) {
        if (item is! Map) {
          throw GugaUiProtocolException('节点 $id 的 series 元素非法');
        }
        final label = item['label'];
        final color = item['color'];
        if (label is! String ||
            label.length > GugaUiLimits.maxStringLength ||
            color is! String ||
            !validColor(color)) {
          throw GugaUiProtocolException('节点 $id 的 series 标签或颜色非法');
        }
        validateGugaExpr(item['value'], knownIdentifiers: knownIds);
      }
    }

    switch (type) {
      case 'card':
      case 'column':
      case 'row':
      case 'divider':
        if (props.isNotEmpty) {
          throw GugaUiProtocolException('节点 $id 不接受额外属性');
        }
      case 'grid':
        final cols = props['columns'];
        if (cols is! int || cols < 1 || cols > 4) {
          throw GugaUiProtocolException('grid 节点 $id 的 columns 必须为 1–4 整数');
        }
      case 'tabs':
        if (props['labels'] is! List || (props['labels'] as List).isEmpty) {
          throw GugaUiProtocolException('tabs 节点 $id 需要非空 labels 列表');
        }
        for (final l in props['labels'] as List) {
          if (l is! String || l.length > GugaUiLimits.maxStringLength) {
            throw GugaUiProtocolException('tabs 节点 $id 的标签非法');
          }
        }
      case 'text':
        if (!props.containsKey('value')) {
          throw GugaUiProtocolException('text 节点 $id 缺少 value');
        }
        validateGugaExpr(props['value'], knownIdentifiers: knownIds);
        if (props.containsKey('style') &&
            !const {
              'heading',
              'section',
              'caption',
              'body',
            }.contains(props['style'])) {
          throw GugaUiProtocolException('text 节点 $id 的 style 非法');
        }
        checkStr('subtitle');
        checkStr('tag');
      case 'cells':
        List<Object?> exprList(String field, {bool required = false}) {
          if (!props.containsKey(field)) {
            if (required) {
              throw GugaUiProtocolException('cells 节点 $id 缺少 $field');
            }
            return const [];
          }
          final raw = props[field];
          if (raw is! List || raw.isEmpty || raw.length > 16) {
            throw GugaUiProtocolException('cells 节点 $id 的 $field 需为 1–16 项列表');
          }
          for (final e in raw) {
            validateGugaExpr(e, knownIdentifiers: knownIds);
          }
          return raw;
        }

        final items = exprList('items', required: true);
        for (final field in const ['states', 'captions']) {
          final list = exprList(field);
          if (list.isNotEmpty && list.length != items.length) {
            throw GugaUiProtocolException(
              'cells 节点 $id 的 $field 数量必须与 items 一致',
            );
          }
        }
        if(props.containsKey('parents')){
          if(['range','marks','indexFrom','arcs'].any(props.containsKey)){
            throw GugaUiProtocolException('树形节点 $id 不能同时使用数组标记');
          }
          TreeLayout.fromCells(props);
        }
        final cellArcs = props['arcs'];
        if (props.containsKey('arcs')) {
          if (cellArcs is! List || cellArcs.length > 8) {
            throw GugaUiProtocolException('cells 节点 $id 的 arcs 最多 8 条');
          }
          for (final a in cellArcs) {
            if (a is! Map ||
                a.keys.any((k) => !const {'from', 'to', 'color'}.contains(k)) ||
                !a.containsKey('from') ||
                !a.containsKey('to') ||
                (a.containsKey('color') &&
                    !validColor(a['color']))) {
              throw GugaUiProtocolException('cells 节点 $id 的 arcs 元素非法');
            }
            validateGugaExpr(a['from'], knownIdentifiers: knownIds);
            validateGugaExpr(a['to'], knownIdentifiers: knownIds);
          }
        }
        if (props.containsKey('marks')) {
          final marks = props['marks'];
          if (marks is! List || marks.length > 6) {
            throw GugaUiProtocolException('cells 节点 $id 的 marks 最多 6 个');
          }
          for (final m in marks) {
            if (m is! Map ||
                m.keys.any(
                  (k) => !const {'at', 'label', 'color', 'top'}.contains(k),
                ) ||
                !m.containsKey('at') ||
                m['label'] is! String ||
                (m['label'] as String).isEmpty ||
                (m['label'] as String).length > 8 ||
                (m.containsKey('top') && m['top'] is! bool) ||
                (m.containsKey('color') &&
                    !validColor(m['color']))) {
              throw GugaUiProtocolException(
                'cells 节点 $id 的 marks 元素需为 {at,label(≤8字),color?,top?}',
              );
            }
            validateGugaExpr(m['at'], knownIdentifiers: knownIds);
          }
        }
        if (props.containsKey('range')) {
          final r = props['range'];
          if (r is! Map ||
              r.keys.any((k) => !const {'from', 'to', 'color'}.contains(k)) ||
              !r.containsKey('from') ||
              !r.containsKey('to') ||
              (r.containsKey('color') &&
                  !validColor(r['color']))) {
            throw GugaUiProtocolException(
              'cells 节点 $id 的 range 需为 {from,to,color?}',
            );
          }
          validateGugaExpr(r['from'], knownIdentifiers: knownIds);
          validateGugaExpr(r['to'], knownIdentifiers: knownIds);
        }
        if (props.containsKey('indexFrom')) {
          final v = props['indexFrom'];
          if (v is! int || v < 0 || v > 99) {
            throw GugaUiProtocolException(
              'cells 节点 $id 的 indexFrom 必须为 0–99 整数',
            );
          }
        }
      case 'lookup':
        final values = lookupValues(props['items'], props['method']);
        lookupIndexFrom(props);
        checkBind(GugaStateKind.number);
        final step = header.state[props['bind']]!;
        final target = props['target'];
        if (target is! Map || target.length != 1 || !isSafeGugaId(target['ref']) ||
            target['ref'] == props['bind'] || step.min != 1 || step.max != values.length + 1 ||
            step.step != 1 || step.initial != 1) {
          throw const GugaUiProtocolException('查找需要独立的目标值和从 1 开始的步骤');
        }
        final value = header.state[target['ref']];
        if (value == null || value.kind != GugaStateKind.number ||
            value.min != -lookupLimit || value.max != lookupLimit || value.step != 1) {
          throw const GugaUiProtocolException('查找目标需要有效整数范围');
        }
      case 'stepper':
        checkStr('label', required: true);
        checkBind(gugaSchemas[type]!.binding!);
        checkStr('unit');
        final def = header.state[props['bind']]!;
        if ([
          def.min!,
          def.max!,
          def.step!,
          def.initial as num,
        ].any((n) => n != n.truncate())) {
          throw GugaUiProtocolException('stepper 节点 $id 必须绑定整数范围与步长');
        }
        final count = ((def.max! - def.min!) / def.step!).round() + 1;
        if (count < 2 || count > 64) {
          throw GugaUiProtocolException('stepper 节点 $id 的步数需为 2–64');
        }
      case 'math':
        final tex = props['tex'];
        if (tex is! String || tex.isEmpty || tex.length > 400) {
          throw GugaUiProtocolException('math 节点 $id 的 tex 需为 1–400 字符');
        }
        if (prepareGugaTex(tex, v2: false) == null) {
          throw GugaUiProtocolException('math 节点 $id 含有不允许的 TeX 命令');
        }
        final vars = props['vars'];
        final names = <String>{};
        if (props.containsKey('vars')) {
          if (vars is! Map || vars.length > 12) {
            throw GugaUiProtocolException('math 节点 $id 的 vars 最多 12 项');
          }
          for (final e in vars.entries) {
            if (!isSafeGugaId(e.key)) {
              throw GugaUiProtocolException('math 节点 $id 的变量名非法：${e.key}');
            }
            validateGugaExpr(e.value, knownIdentifiers: knownIds);
            names.add(e.key as String);
          }
        }
        for (final m in RegExp(
          r'<<([A-Za-z][A-Za-z0-9_]*)(?::([a-z]+))?>>',
        ).allMatches(tex)) {
          if (!names.contains(m[1])) {
            throw GugaUiProtocolException(
              'math 节点 $id 的占位符 ${m[1]} 未在 vars 声明',
            );
          }
          if (m[2] != null && !validColor(m[2])) {
            throw GugaUiProtocolException('math 节点 $id 的占位符颜色非法：${m[2]}');
          }
        }
      case 'code':
        final lang = props['lang'];
        final source = props['source'];
        if (lang is! String || !RegExp(r'^[A-Za-z+#]{1,16}$').hasMatch(lang)) {
          throw GugaUiProtocolException('code 节点 $id 的 lang 非法');
        }
        if (source is! String ||
            source.trim().isEmpty ||
            source.length > 3000 ||
            '\n'.allMatches(source.trimRight()).length >= 60) {
          throw GugaUiProtocolException(
            'code 节点 $id 的 source 需为 1–3000 字符、最多 60 行',
          );
        }
        if (props.containsKey('highlight')) {
          final h = props['highlight'];
          if (h is! List || h.length > 8) {
            throw GugaUiProtocolException('code 节点 $id 的 highlight 最多 8 项');
          }
          final count = source.trimRight().split('\n').length;
          for (final expr in h) {
            if (expr is! Map &&
                (expr is! num ||
                    expr < 1 ||
                    expr > count ||
                    expr != expr.truncate())) {
              throw GugaUiProtocolException('code 节点 $id 的高亮行号应为 1–$count 的整数');
            }
            validateGugaExpr(expr, knownIdentifiers: knownIds);
          }
        }
      case 'diagram':
        if (props['kind'] != 'stairs') {
          throw GugaUiProtocolException('diagram 节点 $id 的 kind 目前只支持 stairs');
        }
        validateGugaExpr(props['count'], knownIdentifiers: knownIds);
        if (props.containsKey('cur')) {
          validateGugaExpr(props['cur'], knownIdentifiers: knownIds);
        }
        if (props.containsKey('values')) {
          final v = props['values'];
          if (v is! List || v.isEmpty || v.length > 13) {
            throw GugaUiProtocolException('diagram 节点 $id 的 values 最多 13 项');
          }
          for (final e in v) {
            validateGugaExpr(e, knownIdentifiers: knownIds);
          }
        }
        if (props.containsKey('arrows')) {
          final a = props['arrows'];
          if (a is! List || a.length > 4) {
            throw GugaUiProtocolException('diagram 节点 $id 的 arrows 最多 4 条');
          }
          for (final item in a) {
            if (item is! Map ||
                item.keys.any(
                  (k) => !const {'from', 'to', 'label', 'color'}.contains(k),
                ) ||
                !item.containsKey('from') ||
                !item.containsKey('to') ||
                (item.containsKey('label') &&
                    (item['label'] is! String ||
                        (item['label'] as String).length > 24)) ||
                (item.containsKey('color') &&
                    !validColor(item['color']))) {
              throw GugaUiProtocolException('diagram 节点 $id 的 arrows 元素非法');
            }
            validateGugaExpr(item['from'], knownIdentifiers: knownIds);
            validateGugaExpr(item['to'], knownIdentifiers: knownIds);
          }
        }
      case 'function_plot':
        void fail(String why) =>
            throw GugaUiProtocolException('function_plot 节点 $id $why');
        bool plainKeys(Object? m, Set<String> allowed) =>
            m is Map && m.keys.every(allowed.contains);
        List<double>? range(Object? v, {required double maxSpan}) {
          if (v is! List || v.length != 2 || v.any((e) => e is! num)) {
            return null;
          }
          final lo = (v[0] as num).toDouble(), hi = (v[1] as num).toDouble();
          if (!lo.isFinite || !hi.isFinite || lo >= hi || hi - lo > maxSpan) {
            return null;
          }
          return [lo, hi];
        }

        if (range(props['x'], maxSpan: 200) == null) {
          fail('的 x 需为 [最小,最大] 且跨度不超过 200');
        }
        if (props.containsKey('y') && range(props['y'], maxSpan: 1e6) == null) {
          fail('的 y 需为 [最小,最大]');
        }
        final withX = {...knownIds, 'x'};
        final fns = props['fns'];
        if (fns is! List || fns.isEmpty || fns.length > 3) {
          fail('的 fns 需为 1–3 条曲线');
        }
        for (final f in fns as List) {
          if (!plainKeys(f, const {'y', 'label', 'color', 'width', 'dashed'}) ||
              !(f as Map).containsKey('y') ||
              (f.containsKey('label') &&
                  (f['label'] is! String ||
                      (f['label'] as String).length > 16)) ||
              (f.containsKey('color') && !validColor(f['color']))) {
            fail('的 fns 元素需为 {y,label?(≤16字),color?,width?,dashed?}');
          }
          if (GugaLineStyle.error(f) case final reason?) fail(reason);
          validateGugaExpr(f['y'], knownIdentifiers: withX);
        }
        final pts = props['points'];
        if (props.containsKey('points')) {
          if (pts is! List || pts.length > 6) fail('的 points 最多 6 个');
          for (final pt in pts as List) {
            if (!plainKeys(pt, const {
                  'x',
                  'y',
                  'label',
                  'color',
                  'hollow',
                  'coords',
                  'pin',
                }) ||
                !(pt as Map).containsKey('x') ||
                (pt.containsKey('label') &&
                    (pt['label'] is! String ||
                        (pt['label'] as String).length > 12)) ||
                (pt.containsKey('color') &&
                    !validColor(pt['color'])) ||
                [
                  'hollow',
                  'coords',
                  'pin',
                ].any((k) => pt.containsKey(k) && pt[k] is! bool)) {
              fail('的 points 元素非法');
            }
            validateGugaExpr(pt['x'], knownIdentifiers: knownIds);
            if (pt.containsKey('y')) {
              validateGugaExpr(pt['y'], knownIdentifiers: knownIds);
            }
          }
        }
        if (props.containsKey('guides')) {
          final g = props['guides'];
          if (g is! List || g.length > 4) fail('的 guides 最多 4 条');
          for (final item in g as List) {
            if (!plainKeys(item, const {'x', 'y', 'color'}) ||
                ((item as Map).containsKey('x') == item.containsKey('y')) ||
                (item.containsKey('color') &&
                    !validColor(item['color']))) {
              fail('的 guides 元素需为 {x} 或 {y}');
            }
            validateGugaExpr(
              item['x'] ?? item['y'],
              knownIdentifiers: knownIds,
            );
          }
        }
      case 'vector':
        validateGugaVector(props, knownIds, acceptsColor: validColor);
      case 'geometry':
        void fail(String why) =>
            throw GugaUiProtocolException('geometry 节点 $id $why');
        final placeholder = RegExp(r'<<([A-Za-z][A-Za-z0-9_]*)(?::[a-z]+)?>>');
        void checkText(Object? t, int max) {
          if (t is! String || t.isEmpty || t.length > max) {
            fail('的文字需为 1–$max 字');
          }
          for (final m in placeholder.allMatches(t as String)) {
            if (!knownIds.contains(m[1])) fail('的文字引用了未知变量 ${m[1]}');
          }
        }

        final pts = props['points'];
        if (pts is! Map || pts.isEmpty || pts.length > 12) {
          fail('的 points 需为 1–12 个具名点');
        }
        for (final e in (pts as Map).entries) {
          if (!isSafeGugaId(e.key) || (e.key as String).length > 6) {
            fail('的点名非法：${e.key}');
          }
          if (e.value is! List || (e.value as List).length != 2) {
            fail('的点 ${e.key} 需为 [x,y]');
          }
          for (final c in e.value as List) {
            validateGugaExpr(c, knownIdentifiers: knownIds);
          }
        }
        final shapes = props['shapes'];
        if (shapes is! List || shapes.isEmpty || shapes.length > 16) {
          fail('的 shapes 需为 1–16 个图形');
        }
        for (final sh in shapes as List) {
          if (sh is! Map ||
              sh.keys.any(
                (k) => !const {
                  'kind',
                  'of',
                  'color',
                  'fill',
                  'dashed',
                  'label',
                }.contains(k),
              )) {
            fail('的 shapes 元素字段非法');
          }
          final count = gugaGeometryKinds[sh['kind']];
          final of = sh['of'];
          if (count == null) {
            fail('的图形种类只支持 ${gugaGeometryKinds.keys.join("/")}');
          }
          if (of is! List ||
              of.length < count!.$1 ||
              of.length > count.$2 ||
              !of.every(pts.containsKey)) {
            fail('的 ${sh['kind']} 需要 ${count!.$1} 个已定义的点');
          }
          if ((sh.containsKey('color') &&
                  !validColor(sh['color'])) ||
              (sh.containsKey('fill') && sh['fill'] is! bool) ||
              (sh.containsKey('dashed') && sh['dashed'] is! bool)) {
            fail('的 shapes 样式非法');
          }
          if (sh.containsKey('label')) checkText(sh['label'], 24);
        }
        if (props.containsKey('labels')) {
          final labels = props['labels'];
          if (labels is! List || labels.length > 12) fail('的 labels 最多 12 个');
          for (final l in labels as List) {
            if (l is! Map ||
                l.keys.any((k) => !const {'at', 'text', 'color'}.contains(k)) ||
                (l.containsKey('color') &&
                    !validColor(l['color']))) {
              fail('的 labels 元素非法');
            }
            final at = l['at'];
            final ok =
                at is String &&
                (pts.containsKey(at) ||
                    (at.length == 2 &&
                        pts.containsKey(at[0]) &&
                        pts.containsKey(at[1])));
            final okList =
                at is List && at.length == 2 && at.every(pts.containsKey);
            if (!ok && !okList) fail('的 labels.at 需为点名、两点连写或 [点,点]');
            checkText(l['text'], 24);
          }
        }
        if (props.containsKey('view')) {
          final v = props['view'];
          if (v is! List ||
              v.length != 4 ||
              v.any((e) => e is! num || !e.isFinite) ||
              (v[0] as num) >= (v[2] as num) ||
              (v[1] as num) >= (v[3] as num)) {
            fail('的 view 需为 [xmin,ymin,xmax,ymax]');
          }
        }
      case 'matrix':
        final values = props['values'];
        if (values is! List ||
            values.isEmpty ||
            values.length > 12 ||
            values.any(
              (row) => row is! List || row.isEmpty || row.length > 12,
            )) {
          throw GugaUiProtocolException('matrix 节点 $id 需要 1–12 行、每行 1–12 列');
        }
        final columns = (values.first as List).length;
        for (final row in values) {
          final cells = row as List;
          if (cells.length != columns) {
            throw GugaUiProtocolException('matrix 节点 $id 的每行列数必须相同');
          }
          for (final expr in cells) {
            validateGugaExpr(expr, knownIdentifiers: knownIds);
          }
        }
        for (final field in const ['rowLabels', 'columnLabels']) {
          if (!props.containsKey(field)) continue;
          final labels = props[field];
          final expected = field == 'rowLabels' ? values.length : columns;
          if (labels is! List ||
              labels.length != expected ||
              labels.any(
                (label) =>
                    label is! String || label.isEmpty || label.length > 12,
              )) {
            throw GugaUiProtocolException('matrix 节点 $id 的 $field 数量或文字非法');
          }
        }
        final marks = props['marks'];
        if (props.containsKey('marks')) {
          if (marks is! List || marks.length > 16) {
            throw GugaUiProtocolException('matrix 节点 $id 的 marks 最多 16 项');
          }
          for (final mark in marks) {
            if (mark is! Map ||
                mark.keys.any(
                  (key) => !const {'row', 'column', 'state'}.contains(key),
                ) ||
                !mark.containsKey('row') ||
                !mark.containsKey('column') ||
                (mark.containsKey('state') &&
                    !const {
                      'current',
                      'result',
                      'error',
                    }.contains(mark['state']))) {
              throw GugaUiProtocolException('matrix 节点 $id 的标记非法');
            }
            for (final field in const ['row', 'column']) {
              validateGugaExpr(mark[field], knownIdentifiers: knownIds);
            }
          }
        }
      case 'graph':
        final nodes = props['nodes'];
        if (nodes is! List || nodes.isEmpty || nodes.length > 32) {
          throw GugaUiProtocolException('graph 节点 $id 需要 1–32 个节点');
        }
        final graphIds = <String>{};
        for (final vertex in nodes) {
          if (vertex is! Map ||
              vertex.keys.any(
                (key) => !const {
                  'id',
                  'label',
                  'x',
                  'y',
                  'color',
                  'state',
                }.contains(key),
              ) ||
              !isSafeGugaId(vertex['id']) ||
              !graphIds.add(vertex['id'] as String) ||
              vertex['label'] is! String ||
              (vertex['label'] as String).isEmpty ||
              (vertex['label'] as String).length > 16 ||
              vertex['x'] is! num ||
              vertex['y'] is! num ||
              !(vertex['x'] as num).isFinite ||
              !(vertex['y'] as num).isFinite ||
              (vertex['x'] as num) < 0 ||
              (vertex['x'] as num) > 1 ||
              (vertex['y'] as num) < 0 ||
              (vertex['y'] as num) > 1 ||
              (vertex.containsKey('color') &&
                  !validColor(vertex['color']))) {
            throw GugaUiProtocolException('graph 节点 $id 的顶点非法');
          }
          if (vertex.containsKey('state')) {
            validateGugaExpr(vertex['state'], knownIdentifiers: knownIds);
          }
        }
        final edges = props['edges'] ?? const [];
        if (edges is! List || edges.length > 64) {
          throw GugaUiProtocolException('graph 节点 $id 最多 64 条边');
        }
        for (final edge in edges) {
          if (edge is! Map ||
              edge.keys.any(
                (key) => !const {
                  'from',
                  'to',
                  'label',
                  'color',
                  'directed',
                }.contains(key),
              ) ||
              !graphIds.contains(edge['from']) ||
              !graphIds.contains(edge['to']) ||
              (edge.containsKey('label') &&
                  (edge['label'] is! String ||
                      (edge['label'] as String).length > 12)) ||
              (edge.containsKey('color') &&
                  !validColor(edge['color'])) ||
              (edge.containsKey('directed') && edge['directed'] is! bool)) {
            throw GugaUiProtocolException('graph 节点 $id 的边必须连接已定义的顶点');
          }
        }
      case 'timeline':
        final from = props['from'] == null ? null : _gugaDate(props['from']);
        final to = props['to'] == null ? null : _gugaDate(props['to']);
        if ((props.containsKey('from') && from == null) ||
            (props.containsKey('to') && to == null)) {
          throw GugaUiProtocolException('timeline 节点 $id 的日期需为 YYYY-MM-DD');
        }
        if (from != null && to != null) {
          final span = to.difference(from).inDays;
          if (span < 0 || span > 62) {
            throw GugaUiProtocolException('timeline 节点 $id 的日期范围需为 0–62 天');
          }
        }
        if (props.containsKey('examIds')) {
          final ids = props['examIds'];
          if (ids is! List ||
              ids.length > 20 ||
              !ids.every(
                (e) =>
                    e is String && RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(e),
              )) {
            throw GugaUiProtocolException('timeline 节点 $id 的 examIds 非法');
          }
        }
      case 'week_grid':
        if (props.containsKey('date') && _gugaDate(props['date']) == null) {
          throw GugaUiProtocolException(
            'week_grid 节点 $id 的 date 需为 YYYY-MM-DD',
          );
        }
        if (props.containsKey('changes')) {
          final c = props['changes'];
          if (c is! List ||
              c.length > 6 ||
              !c.every((e) => e is Map && e.length <= 14)) {
            throw GugaUiProtocolException('week_grid 节点 $id 的 changes 最多 6 项');
          }
        }
      case 'metric':
        checkStr('label', required: true);
        if (!props.containsKey('value')) {
          throw GugaUiProtocolException('metric 节点 $id 缺少 value');
        }
        validateGugaExpr(props['value'], knownIdentifiers: knownIds);
        checkDigits();
        checkStr('unit');
        if (props.containsKey('accent') && props['accent'] is! bool) {
          throw GugaUiProtocolException('metric 节点 $id 的 accent 必须为布尔值');
        }
      case 'progress':
        checkStr('label', required: true);
        if (!props.containsKey('value')) {
          throw GugaUiProtocolException('progress 节点 $id 缺少 value');
        }
        validateGugaExpr(props['value'], knownIdentifiers: knownIds);
        if (props.containsKey('max')) {
          validateGugaExpr(props['max'], knownIdentifiers: knownIds);
        }
        checkStr('unit');
        checkDigits();
      case 'callout':
        checkStr('title');
        if (!props.containsKey('value')) {
          throw GugaUiProtocolException('callout 节点 $id 缺少 value');
        }
        validateGugaExpr(props['value'], knownIdentifiers: knownIds);
        if (props.containsKey('tone') &&
            !const {
              'info',
              'warning',
              'success',
              'danger',
            }.contains(props['tone'])) {
          throw GugaUiProtocolException('callout 节点 $id 的 tone 非法');
        }
      case 'table':
        final cols = props['columns'];
        final rows = props['rows'];
        if (cols is! List ||
            cols.isEmpty ||
            cols.length > GugaUiLimits.maxTableColumns ||
            !cols.every(
              (c) => c is String && c.length <= GugaUiLimits.maxStringLength,
            )) {
          throw GugaUiProtocolException('table 节点 $id 的 columns 非法');
        }
        if (rows is! List || rows.length > GugaUiLimits.maxTableRows) {
          throw GugaUiProtocolException('table 节点 $id 的 rows 非法');
        }
        for (final row in rows) {
          if (row is! List || row.length != cols.length) {
            throw GugaUiProtocolException('table 节点 $id 行列数不匹配');
          }
          for (final cell in row) {
            validateGugaExpr(cell, knownIdentifiers: knownIds);
          }
        }
        checkStr('caption');
      case 'slider':
        checkStr('label', required: true);
        checkBind(gugaSchemas[type]!.binding!);
        checkStr('unit');
      case 'segmented':
      case 'select':
        checkStr('label', required: true);
        checkBind(gugaSchemas[type]!.binding!);
        final stateDef = header.state[props['bind']]!;
        final rawOpts = props['options'];
        if (rawOpts is! List ||
            rawOpts.isEmpty ||
            rawOpts.length > GugaUiLimits.maxOptions) {
          throw GugaUiProtocolException('节点 $id 的 options 非法');
        }
        for (final o in rawOpts) {
          if (o is! Map ||
              o['label'] is! String ||
              o['value'] is! String ||
              (o['label'] as String).length > GugaUiLimits.maxStringLength ||
              !stateDef.options.contains(o['value'])) {
            throw GugaUiProtocolException('节点 $id 选项值不在状态枚举范围内');
          }
        }
      case 'checkbox':
        checkStr('label', required: true);
        checkBind(gugaSchemas[type]!.binding!);
      case 'donut_chart':
        if (!props.containsKey('center')) {
          throw GugaUiProtocolException('donut_chart 节点 $id 缺少 center');
        }
        validateGugaExpr(props['center'], knownIdentifiers: knownIds);
        checkStr('centerLabel');
        checkDigits();
        checkStr('unit');
        checkSeries(props['series']);
      case 'bar_chart':
        if (props.containsKey('max')) {
          validateGugaExpr(props['max'], knownIdentifiers: knownIds);
        }
        if (props['scale'] == 'fixed' && !props.containsKey('max') ||
            props['scale'] == 'relative' && props.containsKey('max')) {
          throw const GugaUiProtocolException('固定量程必须提供 max，相对量程不可带 max');
        }
        checkStr('title');
        checkDigits();
        checkStr('unit');
        checkSeries(props['series']);
      case 'line_chart':
        if (GugaLineStyle.error(props) case final reason?) {
          throw GugaUiProtocolException('line_chart 节点 $id $reason');
        }
        checkStr('title');
        checkDigits();
        checkStr('unit');
        final points = props['points'];
        if (points is! List ||
            points.isEmpty ||
            points.length > GugaUiLimits.maxSeries) {
          throw GugaUiProtocolException('line_chart 节点 $id 的 points 非法');
        }
        for (final p in points) {
          if (p is! Map ||
              p['label'] is! String ||
              (p['label'] as String).length > GugaUiLimits.maxStringLength) {
            throw GugaUiProtocolException('line_chart 节点 $id 点位非法');
          }
          validateGugaExpr(p['value'], knownIdentifiers: knownIds);
        }
      case 'button':
        checkStr('label', required: true);
        final action = props['action'];
        if (action is! Map ||
            action['type'] is! String ||
            !gugaUiAllowedActions.contains(action['type'])) {
          throw GugaUiProtocolException('button 节点 $id 包含未授权动作');
        }
        final actionType = action['type'] as String;
        if (actionType == 'copy') {
          final fields = action['fields'];
          if (fields is! List ||
              fields.isEmpty ||
              fields.length > GugaUiLimits.maxStateAndComputed) {
            throw const GugaUiProtocolException('copy 动作 fields 非法');
          }
          for (final f in fields) {
            if (!isSafeGugaId(f) || !knownIds.contains(f)) {
              throw GugaUiProtocolException('copy 动作引用了未声明字段：$f');
            }
          }
        } else if (actionType == 'set_state') {
          final target = action['bind'];
          if (!isSafeGugaId(target) || !header.state.containsKey(target)) {
            throw GugaUiProtocolException('set_state 引用了未知状态：$target');
          }
          header.state[target]!.validateValue(action['value']);
        } else if (actionType == 'draft_prompt') {
          if (action.length != 2 ||
              !isDraftQuestion(action['text']) ||
              props['label'] != action['text']) {
            throw const GugaUiProtocolException('追问必须与输入框回填内容完全一致');
          }
        } else if (actionType == 'send_prompt') {
          if (action['template'] is! String ||
              (action['template'] as String).length >
                  GugaUiLimits.maxStringLength) {
            throw const GugaUiProtocolException('send_prompt 缺少合法模板');
          }
          if (action['fields'] is List) {
            for (final f in action['fields'] as List) {
              if (!isSafeGugaId(f) || !knownIds.contains(f)) {
                throw GugaUiProtocolException('send_prompt 引用了未声明字段：$f');
              }
            }
          }
        }
    }
  }

  /// 生成当前文档快照，并按 [partial] 执行树完整性校验（环、深度、多父节点、缺失节点、不可达节点）。
  GugaUiDocument build({bool partial = false}) {
    flushTail(partial: partial);
    final header = _header;
    if (header == null) {
      throw const GugaUiProtocolException('缺少 start 协议头');
    }
    if (!partial && (!_ended || !_nodes.containsKey(header.root))) {
      throw const GugaUiProtocolException('生成式 UI 流未完整结束或缺少根节点');
    }

    final visited = <String>{};
    final stack = <String>{};

    void walk(String id, int depth) {
      if (depth > GugaUiLimits.maxDepth) {
        throw const GugaUiProtocolException('组件树深度超过上限（24）');
      }
      if (!stack.add(id)) {
        throw GugaUiProtocolException('组件树存在循环引用：$id');
      }
      final node = _nodes[id];
      if (node == null) {
        if (partial) {
          stack.remove(id);
          return;
        }
        throw GugaUiProtocolException('缺少被引用的子节点：$id');
      }
      if (!visited.add(id)) {
        throw GugaUiProtocolException('节点 $id 被多个父容器重复引用');
      }
      for (final childId in node.children ?? const <String>[]) {
        walk(childId, depth + 1);
      }
      stack.remove(id);
    }

    if (_nodes.containsKey(header.root)) {
      walk(header.root, 0);
    }
    if (!partial && visited.length != _nodes.length) {
      throw const GugaUiProtocolException('存在未挂载到根树的孤立节点');
    }

    final document = GugaUiDocument(
      header: header,
      nodes: Map.unmodifiable(_nodes),
      ended: _ended,
      warnings: List.unmodifiable(_warnings),
    );
    if (!partial && !lenientNodes) {
      final evaluator = GugaExprEvaluator(
        stateValues: {
          for (final e in header.state.entries) e.key: e.value.initial,
        },
        computedDefs: header.computed,
      );
      evaluator.evaluateAll();
      validateBarRanges(document, evaluator);
    }
    return document;
  }
}
