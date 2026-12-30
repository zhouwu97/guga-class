part of 'guga_lang.dart';

class _Binding {
  final Object? value;
  final Set<String> reads;
  final bool state;
  const _Binding(this.value, [this.reads = const {}, this.state = false]);
}

class _Scope {
  final _Scope? parent;
  final values = <String, _Binding>{};
  final bool repeated;
  _Scope([this.parent, bool loop = false])
    : repeated = loop || (parent?.repeated ?? false);

  _Scope withArgs(List<String> params, List<Object?> args) {
    final child = _Scope(this);
    for (var i = 0; i < params.length; i++) {
      child.values[params[i]] = _Binding(args.elementAtOrNull(i));
    }
    return child;
  }
}

class _Closure {
  final _Arrow arrow;
  final _Scope scope;
  const _Closure(this.arrow, this.scope);
}

class _Builtin {
  final Object? receiver;
  final String name;
  const _Builtin(this.receiver, this.name);
}

enum _Namespace { math, array, object, date }

/// 混排文本按相邻片段合并；纯文本直接存到父元素，不额外占用组件数。
class _Output {
  final nodes = <GugaNode>[];
  final text = StringBuffer();
  String? textPath;
  final reads = <String>{};

  void flush(_Runtime run, int at) {
    if (text.isEmpty && reads.isEmpty) return;
    run.node(at);
    nodes.add(
      GugaNode._(
        '#text',
        at,
        textPath!,
        const {},
        const [],
        text.toString(),
        const {},
        null,
        const {},
        const {},
        Set.unmodifiable(reads),
        const {},
      ),
    );
    textPath = null;
    text.clear();
    reads.clear();
  }
}

class _Runtime {
  final GugaTemplate template;
  GugaResult? previous;
  final _random = math.Random(0);
  final _state = <String, Object?>{};
  final _cache = <_Declaration, _Binding>{};
  late final Set<String> _changed;
  late final GugaResult _result;
  int _steps = 0;
  int _nodes = 0;
  int _calls = 0;
  int _level = 0;
  Set<String> _reads = {};
  final _omissions = <(_Element, _Issue)>[];
  final _plain = Map<Object, bool>.identity();

  // 抽样只在独立解释器内启用。正常求值保留 JS 的除零语义。
  bool probing = false;
  bool _samplingCurve = false;
  bool _inSvg = false;
  final Map<String, _Initial>? initial;
  int _draws = 0;

  // 交付检查额外核对旧组件参数。回放兼容历史默认值。
  final bool delivery;
  _Runtime(this.template, {this.previous, this.initial, this.delivery = false});

  double _draw() {
    _draws++;
    return _random.nextDouble();
  }

  Object? _initialize(_Declaration decl, _Scope scope) {
    final saved = initial?[decl.name];
    if (saved != null) {
      // 复用初值仍按原成本计步，并保持后续 Math.random 的序列。
      tick(decl.at, saved.cost);
      for (var i = 0; i < saved.draws; i++) {
        _draw();
      }
      return saved.value;
    }
    final before = _steps, draws = _draws;
    final value = data(eval(decl.value, scope), decl.at);
    initial?[decl.name] = (
      value: value,
      cost: _steps - before,
      draws: _draws - draws,
    );
    return value;
  }

  Never fail(int at, String reason) => template._source.fail(at, reason);

  void tick(int at, [int cost = 1]) {
    _steps += cost;
    if (_steps > _maxSteps) fail(at, '求值步数超过 $_maxSteps');
  }

  void node(int at) {
    if (++_nodes > _maxNodes) fail(at, '展开节点数超过 $_maxNodes');
  }

  GugaResult render(Map<String, Object?> changes) {
    if (previous != null) _state.addAll(previous!.state);
    _changed = {};
    for (final entry in changes.entries) {
      if (!template.stateNames.contains(entry.key)) {
        fail(0, '未声明的 state：${entry.key}');
      }
      _changed.add(entry.key);
      _state[entry.key] = data(entry.value, 0);
    }
    final output = _Output();
    _expand(template._body, _Scope(), const {}, output);
    output.flush(this, 0);
    previous = null;
    _plain.clear();
    final result = GugaResult._(
      template,
      _cache,
      Map.unmodifiable(_state),
      List.unmodifiable(output.nodes),
    );
    if (_omissions.isNotEmpty) _checkRemaining(result);
    return _result = result;
  }

  _Binding _trace(_Expr expr, _Scope scope) {
    _reads = {};
    final value = eval(expr, scope);
    return _Binding(value, Set.unmodifiable(_reads));
  }

  // 只有不含闭包的方法结果能复用，容器内部也要检查。按对象身份记忆，
  // 同一子数组被重复引用时不重复遍历。
  bool _cacheable(Object? value, int at, [int depth = 0]) {
    if (value is _Closure || value is _Builtin) return false;
    if (value is! List && value is! Map) return true;
    if (depth >= _maxDepth) return false;
    final object = value as Object;
    final cached = _plain[object];
    if (cached != null) return cached;
    final items = object is List ? object : (object as Map).values;
    tick(at, items.length);
    return _plain[object] = items.every((v) => _cacheable(v, at, depth + 1));
  }

  void _declaration(_Declaration decl, _Scope scope) {
    final name = decl.name;
    if (decl.state) {
      _state.putIfAbsent(name, () => _initialize(decl, scope));
      scope.values[name] = _Binding(_state[name], {name}, true);
      return;
    }
    // 循环局部声明每次有不同的词法环境，不能按声明位置共享。
    final old = previous?._cache[decl];
    if (old != null && !old.reads.any(_changed.contains)) {
      scope.values[name] = _cache[decl] = old;
      return;
    }
    final binding = _trace(decl.value, scope);
    scope.values[name] = binding;
    if (!scope.repeated && _cacheable(binding.value, decl.at)) {
      _cache[decl] = binding;
    }
  }

  void _expand(
    List<_Block> body,
    _Scope scope,
    Set<String> structure,
    _Output out, [
    String path = '',
  ]) {
    var ordinal = 0, index = -1;
    for (final block in body) {
      // 不可见声明不占视图位置。流式前置工具常量时 each/if 的路径保持不变。
      if (block is! _Declaration) index++;
      final at = block.at;
      tick(at);
      switch (block) {
        case _Declaration():
          _declaration(block, scope);
        case _Text():
          final part = _trace(block.value, scope);
          tick(at, structure.length);
          out.textPath ??= '$path/t$index';
          append(out.text, _decode(string(part.value, at), at), at);
          out.reads
            ..addAll(structure)
            ..addAll(part.reads);
        case _Each():
          final list = _trace(block.list, scope);
          final values = list.value;
          if (values is! List) fail(at, 'each 需要数组');
          tick(at, structure.length);
          final deps = {...structure, ...list.reads};
          for (var i = 0; i < values.length; i++) {
            tick(at);
            final inner = _Scope(scope, true);
            inner.values[block.item] = _Binding(values[i], list.reads);
            if (block.index != null) {
              inner.values[block.index!] = _Binding(i, list.reads);
            }
            _expand(block.body, inner, deps, out, '$path/e$index:$i');
          }
        case _If():
          tick(at, structure.length);
          final deps = {...structure};
          for (final (branchIndex, (expr, branch)) in block.branches.indexed) {
            if (expr != null) {
              final test = _trace(expr, scope);
              deps.addAll(test.reads);
              if (!truth(test.value)) continue;
            }
            _expand(
              branch,
              _Scope(scope),
              deps,
              out,
              '$path/i$index:$branchIndex',
            );
            break;
          }
        case _Element():
          out.flush(this, at);
          node(at);
          final part = _renderPart(
            block,
            scope,
            structure,
            '$path/${ordinal++}',
          );
          if (part != null) out.nodes.add(part);
      }
    }
  }

  GugaNode _element(
    _Element tag,
    _Scope scope,
    Set<String> structure,
    String path,
  ) {
    tick(tag.at, structure.length);
    final props = <String, Object?>{};
    final deps = <String, Set<String>>{};
    Object? curves;
    for (final entry in tag.props.entries) {
      final prop = _trace(entry.value, scope);
      if (tag.type == 'plot' && entry.key == 'curves') {
        curves = prop.value;
        deps[entry.key] = prop.reads;
        continue;
      }
      final value = data(prop.value, entry.value.at);
      props[entry.key] = value is String
          ? _decode(value, entry.value.at)
          : value;
      deps[entry.key] = prop.reads;
    }
    if (gugaFigureNames.contains(tag.type)) {
      if (_inSvg) fail(tag.at, '<${tag.type}> 应与 svg 并列，不能作为 SVG 图元');
      tick(tag.at, 1000);
      if (tag.body.isNotEmpty) fail(tag.at, '<${tag.type}> 仅接受属性');
      if (tag.type == 'plot') {
        _reads = {...?deps['curves']};
        _plot(props, curves, tag.at);
        deps['curves'] = Set.unmodifiable(_reads);
      } else {
        _validateFigure(tag.type, props, tag.at);
      }
    }
    final binding = tag.binding;
    if (binding != null) {
      props['value'] = _state[binding];
      deps['value'] = Set.unmodifiable({binding});
    }
    if (!_inSvg) {
      if (tag.type == 'sequence' && tag.body.isNotEmpty) {
        fail(tag.at, '<sequence> 仅接受属性');
      }
      _validateVisual(tag.type, props, tag.at);
    }
    final events = <String, GugaEvent>{};
    for (final key in {...tag.events.keys, if (binding != null) 'onChange'}) {
      events[key] = ([value]) {
        final changes = <String, Object?>{};
        if (key == 'onChange' && binding != null) changes[binding] = value;
        final handler = tag.events[key];
        if (handler != null) {
          // 事件读取渲染时的快照，回调参数为新值。绑定及赋值一次性提交。
          final run = _Runtime(template)..probing = probing;
          final arg = run.data(value, tag.at);
          final local = scope.withArgs(handler.parameters, [arg]);
          // 后续赋值（包括调用闭包）读取之前的写入，全部成功后才更新树。
          for (final (target, expr) in handler.writes) {
            changes[target] = run._state[target] = run.data(
              run.eval(expr, local),
              expr.at,
            );
          }
        }
        if (!probing) return _result.update(changes);
        final next = _Runtime(template, previous: _result, delivery: delivery)
          ..probing = true;
        return next.render(changes);
      };
    }
    final out = _Output();
    final children = _Scope(scope);
    final inSvg = _inSvg;
    _inSvg = inSvg || tag.type == 'svg';
    final before = _omissions.length;
    _expand(tag.body, children, structure, out, path);
    _inSvg = inSvg;
    // 只有布局容器能保证在子节点原位显示提示，数据组件可能忽略子树。
    if (_omissions.length > before && !_containers.contains(tag.type)) {
      final issue = _omissions[before].$2;
      fail(issue.at, issue.reason);
    }
    for (final entry in children.values.entries) {
      tick(tag.at);
      scope.values.putIfAbsent(entry.key, () => entry.value);
    }
    if (out.nodes.isNotEmpty) out.flush(this, tag.at);
    // 原生提示卡以 value 画正文。把纯文本和它的依赖一起投影，避免空缺
    // 被数值属性的默认 0 取代。显式值仍优先，不拼入未显示的子节点。
    if (!_inSvg &&
        tag.type == 'callout' &&
        props['inline'] != true &&
        !props.containsKey('value')) {
      props['value'] = out.text.toString();
      deps['value'] = Set.unmodifiable(out.reads);
    }
    if (tag.type == 'button' && props.containsKey('ask')) {
      final hasLabel = props.containsKey('label');
      if (props['ask'] != true ||
          events.isNotEmpty ||
          out.nodes.isNotEmpty ||
          hasLabel && out.text.isNotEmpty ||
          !isDraftQuestion(hasLabel ? props['label'] : out.text.toString())) {
        fail(tag.at, '追问按钮只用 1 至 80 字的单行纯文字，不能同时绑定其他动作');
      }
    }
    return GugaNode._(
      tag.type,
      tag.at,
      path,
      Map.unmodifiable(props),
      List.unmodifiable(out.nodes),
      out.text.toString(),
      Map.unmodifiable(events),
      binding,
      Set.unmodifiable({
        if (binding != null) binding,
        for (final event in tag.events.values)
          for (final write in event.writes) write.$1,
      }),
      Map.unmodifiable(deps),
      Set.unmodifiable(out.reads),
      Set.unmodifiable(structure),
    );
  }

  Object? _lookup(_Name expr, _Scope scope) {
    for (_Scope? s = scope; s != null; s = s.parent) {
      final binding = s.values[expr.name];
      if (binding != null) {
        tick(expr.at, binding.reads.length);
        _reads.addAll(binding.reads);
        return binding.state && _state.containsKey(expr.name)
            ? _state[expr.name]
            : binding.value;
      }
    }
    return switch (expr.name) {
      'Math' ||
      'Array' ||
      'Object' ||
      'Date' ||
      'Number' => _namespaces[expr.name],
      'String' => _Builtin(null, expr.name),
      _ => fail(expr.at, '${expr.name} 在初始化前被读取'),
    };
  }

  Object? eval(_Expr expr, _Scope scope) {
    final at = expr.at;
    tick(at);
    if (++_level > 512) fail(at, '表达式求值嵌套过深');
    try {
      switch (expr) {
        case _Literal():
          return expr.value;
        case _Name():
          return _lookup(expr, scope);
        case _Statements():
          return _execute(expr.body, scope)?.value;
        case _Arrow():
          return _Closure(expr, scope);
        case _Unary():
          final v = eval(expr.value, scope);
          return switch (expr.op) {
            '!' => !truth(v),
            '-' => -number(v, at),
            _ => number(v, at),
          };
        case _Binary():
          final a = eval(expr.left, scope);
          if (expr.op == '&&' && !truth(a) ||
              expr.op == '||' && truth(a) ||
              expr.op == '??' && a != null) {
            return a;
          }
          return binary(expr.op, a, eval(expr.right, scope), at);
        case _Conditional():
          return eval(
            truth(eval(expr.test, scope)) ? expr.yes : expr.no,
            scope,
          );
        case _Array():
          return _items(expr.items, scope);
        case _Object():
          final map = <String, Object?>{};
          for (final (key, expr) in expr.entries) {
            if (key == null) {
              map.addAll(properties(eval(expr, scope), at));
            } else {
              map[safeKey(eval(key, scope), key.at)] = eval(expr, scope);
            }
          }
          return map;
        case _TemplateString():
          final out = StringBuffer();
          for (final e in expr.parts) {
            append(out, string(eval(e, scope), e.at), e.at);
          }
          return out.toString();
        case _Chain():
          Object? current = eval(expr.base, scope);
          for (final access in expr.accesses) {
            tick(access.at);
            if (access.optional && current == null) return null;
            if (access.key != null) {
              final key = safeKey(eval(access.key!, scope), access.at);
              current = member(current, key, access.at);
            } else {
              current = call(
                current,
                _items(access.arguments!, scope),
                access.at,
              );
            }
          }
          return current;
      }
    } finally {
      _level--;
    }
  }

  List<Object?> _items(List<_Expr> items, _Scope scope) {
    final result = <Object?>[];
    for (final expr in items) {
      if (expr is _Unary && expr.op == '...') {
        final v = eval(expr.value, scope);
        if (v is List) {
          tick(expr.at, v.length);
          result.addAll(v);
        } else if (v is String) {
          tick(expr.at, v.length);
          result.addAll(v.runes.map(String.fromCharCode));
        } else {
          fail(expr.at, '展开需要数组或字符串');
        }
      } else {
        result.add(eval(expr, scope));
      }
    }
    return result;
  }

  Object? call(Object? fn, List<Object?> args, int at) {
    tick(at);
    if (++_calls > _maxDepth) fail(at, '调用深度超过 $_maxDepth');
    try {
      if (fn is _Closure) {
        tick(at, fn.arrow.parameters.length);
        return eval(
          fn.arrow.body,
          fn.scope.withArgs(fn.arrow.parameters, args),
        );
      }
      if (fn is _Builtin) return builtin(fn, args, at);
      fail(at, '只能调用白名单方法或箭头函数');
    } finally {
      _calls--;
    }
  }
}
