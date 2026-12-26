part of 'guga_lang.dart';

/// 比较严格解析后的结构。位置、属性顺序及组件忽略的属性不参与，
/// 数组、对象展开、节点和事件写入顺序保留。表达式只比较结构，不推断等价。
Object? _expressionShape(_Expr? e) => switch (e) {
  null => null,
  _Literal() => [e.runtimeType, e.value],
  _Name() => [e.runtimeType, e.name],
  _Unary() => [e.runtimeType, e.op, _expressionShape(e.value)],
  _Binary() => [
    e.runtimeType,
    e.op,
    _expressionShape(e.left),
    _expressionShape(e.right),
  ],
  _Conditional() => [
    e.runtimeType,
    _expressionShape(e.test),
    _expressionShape(e.yes),
    _expressionShape(e.no),
  ],
  _Arrow() => [e.runtimeType, e.parameters, _expressionShape(e.body)],
  _Array() => [e.runtimeType, e.items.map(_expressionShape).toList()],
  _Object() => [
    e.runtimeType,
    for (final (k, v) in e.entries) [_expressionShape(k), _expressionShape(v)],
  ],
  _TemplateString() => [e.runtimeType, e.parts.map(_expressionShape).toList()],
  _Chain() => [
    e.runtimeType,
    _expressionShape(e.base),
    for (final a in e.accesses)
      [
        a.optional,
        _expressionShape(a.key),
        a.arguments?.map(_expressionShape).toList(),
      ],
  ],
  _Statements() => [e.runtimeType, _statementShapes(e.body)],
};

List<Object> _statementShapes(List<_Statement> body) => [
  for (final s in body)
    switch (s) {
      _Local() => [s.runtimeType, s.name, s.assign, _expressionShape(s.value)],
      _RunExpression() => [s.runtimeType, s.returns, _expressionShape(s.value)],
      _Branch() => [
        s.runtimeType,
        _expressionShape(s.test),
        _statementShapes(s.yes),
        _statementShapes(s.no),
      ],
    },
];

bool _sameShape(Object? a, Object? b) {
  if (a is! List || b is! List) return a == b;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!_sameShape(a[i], b[i])) return false;
  }
  return true;
}

// 同类控件、绑定和各事件的写入目标分别计数，允许新增写入和移动节点。
typedef _Connection = (
  String type,
  String? binding,
  String? event,
  String? target,
);

class _EditShape {
  _EditShape(GugaTemplate template) {
    tree = _blockShapes(template._body);
  }

  late final List<Object> tree;
  // 控件总数，以及能被控件改动的状态。换一种控件或给状态改名都不会减少。
  int controls = 0, questions = 0;
  final operable = <String>{};
  final connections = <_Connection, int>{};
  final fields = <String, List<Object?>>{};

  // 仅用固定的字段名做诊断，不记录表达式、用户数据或状态变量名。
  Object? _field(String key, _Expr? value) {
    final shape = _expressionShape(value);
    (fields[key] ??= []).add(shape);
    return shape;
  }

  void _count(_Connection key) =>
      connections[key] = (connections[key] ?? 0) + 1;

  List<Object> _blockShapes(List<_Block> body) => [
    for (final b in body)
      switch (b) {
        _Declaration() => [
          b.runtimeType,
          b.state,
          b.name,
          _field(b.state ? '@state' : '@const', b.value),
        ],
        _Text() => [b.runtimeType, _field('文本', b.value)],
        _Each() => [
          b.runtimeType,
          b.item,
          b.index,
          _expressionShape(b.list),
          _blockShapes(b.body),
        ],
        _If() => [
          b.runtimeType,
          for (final (test, branch) in b.branches)
            [_expressionShape(test), _blockShapes(branch)],
        ],
        _Element() => _elementShape(b),
      },
  ];

  List<Object?> _elementShape(_Element e) {
    final allowed = gugaComponentProperties[e.type] ?? const <String>{};
    if (_controls.contains(e.type)) {
      final binding = allowed.contains('bind:value') ? e.binding : null;
      controls++;
      if (e.type == 'button' && e.props.containsKey('ask')) questions++;
      _count((e.type, null, null, null));
      if (binding != null) {
        operable.add(binding);
        _count((e.type, binding, null, null));
      }
      for (final entry in e.events.entries) {
        if (!allowed.contains(entry.key)) continue;
        for (final target in entry.value.writes.map((w) => w.$1).toSet()) {
          operable.add(target);
          _count((e.type, null, entry.key, target));
        }
      }
    }
    return [
      e.runtimeType,
      e.type,
      if (allowed.contains('bind:value')) e.binding,
      for (final key in e.props.keys.where(allowed.contains).toList()..sort())
        [key, _field('${e.type}.$key', e.props[key])],
      for (final key in e.events.keys.where(allowed.contains).toList()..sort())
        [
          key,
          e.events[key]!.parameters,
          for (final (target, value) in e.events[key]!.writes)
            [target, _expressionShape(value)],
        ],
      _blockShapes(e.body),
    ];
  }
}

/// 可操作的内容变少，而原图其余部分仍有相当一部分原样保留，才算同一张图的
/// 修改稿。另画新图不拿来与旧图比较控件。只看结构，不看用户或模型的措辞。
List<String> _lostControls(_EditShape before, _EditShape after) {
  if (after.controls >= before.controls &&
      after.questions >= before.questions &&
      after.operable.length >= before.operable.length) {
    return const [];
  }
  var kept = 0, total = 0;
  for (final MapEntry(:key, :value) in before.fields.entries) {
    if (key == '@state' || _controls.contains(key.split('.').first)) continue;
    final now = [...?after.fields[key]];
    for (final shape in value) {
      total++;
      final i = now.indexWhere((s) => _sameShape(s, shape));
      if (i < 0) continue;
      now.removeAt(i);
      kept++;
    }
  }
  if (kept * 3 < total) return const [];
  final counts = <String, int>{};
  for (final MapEntry(key: (type, binding, event, _), value: count)
      in before.connections.entries) {
    if (binding != null || event != null) continue;
    final less = count - (after.connections[(type, null, null, null)] ?? 0);
    if (less > 0) counts[_controlName(type)] = less;
  }
  if (after.questions < before.questions && !counts.containsKey('按钮')) {
    counts['追问按钮'] = before.questions - after.questions;
  }
  return counts.isEmpty
      ? const ['可操作的参数']
      : [for (final e in counts.entries) '${e.value} 个${e.key}'];
}

String _controlName(String type) => switch (type) {
  'slider' => '滑块',
  'stepper' => '步进器',
  'lookup' => '查找框',
  'segmented' => '分段选择器',
  'select' => '选择框',
  'checkbox' => '复选框',
  'button' => '按钮',
  _ => '控件',
};

/// 返回是否存在有效改动，结构等价时不登记改动。
bool _recordEditChanges(
  GugaTemplate original,
  GugaTemplate candidate,
  List<String> changes,
  List<String> losses,
) {
  final before = _EditShape(original), after = _EditShape(candidate);
  if (_sameShape(before.tree, after.tree)) return false;

  losses.addAll(_lostControls(before, after));
  // 结构减少记入过程。用固定类别和数量，避免把原图中的私有文本写进记录。
  final removed = <String, int>{};
  for (final entry in before.connections.entries) {
    final count = entry.value - (after.connections[entry.key] ?? 0);
    if (count <= 0) continue;
    final (type, binding, event, _) = entry.key;
    final kind = switch (type) {
      _ when event != null => '事件写入目标',
      _ when binding != null => '绑定',
      _ => _controlName(type),
    };
    removed[kind] = (removed[kind] ?? 0) + count;
  }
  final states = original.stateNames.difference(candidate.stateNames);
  if (states.isNotEmpty) removed['状态'] = states.length;
  if (removed.isNotEmpty) {
    final items = removed.entries.map((e) => '${e.value} 个${e.key}');
    changes.add('移除了 ${items.join("、")}');
  }
  for (final key in {...before.fields.keys, ...after.fields.keys}) {
    if (!_sameShape(before.fields[key], after.fields[key])) changes.add(key);
  }
  if (changes.isEmpty) changes.add('节点或交互结构');
  return true;
}
