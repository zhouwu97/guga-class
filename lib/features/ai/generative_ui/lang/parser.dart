part of 'guga_lang.dart';

const _maxLiteral = 8000;
const _maxString = 32000;
const _maxDepth = 64;
const _maxSteps = 100000;
const _maxNodes = 600;
const _unsafeKeys = {'__proto__', 'prototype', 'constructor'};
const _globals = {'Math', 'Number', 'String', 'Array', 'Object', 'Date'};
const _reserved = {
  'new',
  'function',
  'class',
  'while',
  'for',
  'this',
  'eval',
  'return',
  'import',
  'export',
  'var',
  'let',
  'const',
  'delete',
  'typeof',
  'void',
  'switch',
  'do',
  'throw',
  'try',
  'await',
  'yield',
  'instanceof',
  'in',
  'window',
  'globalThis',
  'document',
  'global',
  'fetch',
  'process',
  'require',
  'Function',
  'RegExp',
  'Promise',
  'WebSocket',
  'XMLHttpRequest',
};

final _id = RegExp(r'[\p{L}_$][\p{L}\p{N}_$]*', unicode: true);
final _number = RegExp(
  r'0[xX][\da-fA-F]+|0[bB][01]+|0[oO][0-7]+|(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?',
);

/// 模板模式保留原文。表达式模式按需取词，字符串和反引号
/// 单独扫描，避免把字符串中的 } 误认为插值结束。
class _Lexer {
  final _Source source;
  String get code => source.code;
  int pos = 0;
  int end;
  _Lexer(String input) : source = _Source(input), end = input.length;

  static final _space = RegExp(r'\s+');
  static final _tag = RegExp(r'[a-zA-Z_][a-zA-Z_0-9:-]*');
  static final _symbol = RegExp(
    r'===|!==|\.\.\.|=>|==|!=|<=|>=|&&|\|\||\?\?|\?\.(?!\d)|\*\*|\+\+|--|.',
  );

  Never fail(String message, [int? at]) => source.fail(at ?? pos, message);
  Never unsupported(String token, [int? at]) =>
      fail(token == 'new' ? '不支持 new，请改用 Array.from' : '不支持 $token', at);

  bool starts(String s) => pos < end && code.startsWith(s, pos);
  bool take(String s) {
    if (!starts(s)) return false;
    pos += s.length;
    return true;
  }

  void spaces() {
    if (pos >= end) return;
    final c = code.codeUnitAt(pos);
    if (c > 32 && c < 127) return;
    pos = _space.matchAsPrefix(code, pos)?.end ?? pos;
  }

  // 同一位置的语法试读共用一次词法匹配。只在本次解析内有效。
  int _tokenAt = -1;
  String _token = '';

  String get token {
    if (_tokenAt == pos) return _token;
    spaces();
    if (pos >= end) return '';
    // 表格常量里大半是单字符分隔符，不必逐个试读标识符、数和运算符。
    if ('",:[]{}'.contains(code[pos])) {
      _tokenAt = pos;
      return _token = code[pos];
    }
    final s =
        (_id.matchAsPrefix(code, pos) ??
        _number.matchAsPrefix(code, pos) ??
        _symbol.matchAsPrefix(code, pos))![0]!;
    if (s.length > _maxLiteral) fail('词元长度超过 $_maxLiteral');
    _tokenAt = pos;
    return _token = s;
  }

  bool eat(String s) {
    if (token != s) return false;
    pos += s.length;
    return true;
  }

  void expect(String s) {
    if (eat(s)) return;
    if (const {'=', '++', '--', '=>', ';', '&', '|', '^'}.contains(token)) {
      unsupported(token);
    }
    fail('需要 $s，实际为 ${token.isEmpty ? "输入结束" : token}');
  }

  String identifier({bool property = false}) {
    final s = token;
    if (_id.matchAsPrefix(s) == null) fail('需要标识符');
    if (_unsafeKeys.contains(s) || (!property && _reserved.contains(s))) {
      unsupported(s);
    }
    pos += s.length;
    return s;
  }

  String tagName() {
    final m = _tag.matchAsPrefix(code, pos);
    if (m == null) fail('需要标签或属性名');
    if (m.end - pos > _maxLiteral) fail('名称过长');
    pos = m.end;
    return m[0]!;
  }

  // 标签属性由下一个同类引号结束。反斜杠只在 JS 表达式里有转义含义。
  String attributeLiteral() {
    final start = pos + 1;
    final close = code.indexOf(code[pos], start);
    if (close < 0 || close >= end) fail('字符串未闭合', end);
    if (close - start > _maxLiteral) fail('字符串长度超过 $_maxLiteral');
    pos = close + 1;
    return code.substring(start, close);
  }

  String quoted() {
    final quote = code[pos++];
    final value = segment(quote);
    if (!take(quote)) fail('字符串未闭合');
    return value;
  }

  String segment(String quote) {
    final out = StringBuffer();
    while (pos < end && !starts(quote) && !(quote == '`' && starts(r'${'))) {
      if (out.length >= _maxLiteral) fail('字符串长度超过 $_maxLiteral');
      final c = code[pos++];
      if (c != '\\') {
        if (quote != '`' && (c == '\n' || c == '\r')) fail('字符串未闭合', pos - 1);
        out.write(c);
        continue;
      }
      if (pos >= end) fail('转义未完成');
      final escaped = code[pos++];
      if (escaped == 'u' || escaped == 'x') {
        final size = escaped == 'u' ? 4 : 2;
        if (pos + size > end) fail('无效的字符转义');
        final hex = code.substring(pos, pos + size);
        if (!RegExp(r'^[\da-fA-F]+$').hasMatch(hex)) fail('无效的字符转义');
        out.writeCharCode(int.parse(hex, radix: 16));
        pos += size;
      } else {
        const escapes = {
          'n': '\n',
          'r': '\r',
          't': '\t',
          'b': '\b',
          'f': '\f',
          'v': '\v',
          '0': '\x00',
        };
        out.write(escapes[escaped] ?? escaped);
      }
    }
    return out.toString();
  }
}

enum _Kind { state, local, fixed }

/// 仅匹配元素正文里后接空白、数字、等号、插值或紧邻结束标签的字面量 <。
/// <x 仍由标签解析器检查，流式末尾单独的 < 仍须等待后续字符。
final gugaTextLessThan = RegExp(r'<(?=[\s0-9=]|\{(?![#@:/])|</)');

class _Parser extends _Lexer {
  // 大表随流式图块反复到达。只复用已经严格解析过的纯字面量，按完整原文和
  // 偏移核对，声明仍须经过本次作用域检查。弱引用不延长任何一张图的寿命。
  static final _largeConstants = <WeakReference<_Declaration>>[];
  static final _lines = Expando<String>();
  static const _constStart = '{@const ';

  static bool _literal(_Expr e) => switch (e) {
    _Literal() => true,
    _Unary(op: '-', value: _Literal(value: num())) => true,
    _Array() => e.items.every(_literal),
    _Object() => e.entries.every((v) => v.$1 is _Literal && _literal(v.$2)),
    _ => false,
  };

  _Declaration? _reuse(int at) {
    for (final ref in _largeConstants.reversed) {
      final d = ref.target;
      if (d == null || d.at != at + _constStart.length) continue;
      final line = _lines[d]!;
      if (at + line.length <= end && code.startsWith(line, at)) {
        _declare(d.name, d.at);
        pos = at + line.length;
        return d;
      }
    }
    return null;
  }

  final Set<String> known;
  final bool prefix;
  final Set<String>? ignoredAttributes;
  final Set<String>? unresolved;
  final Set<String>? declarations;
  _Parser(
    super.input,
    this.known, {
    this.prefix = false,
    this.ignoredAttributes,
    this.unresolved,
    this.declarations,
  });

  final _scopes = <Map<String, _Kind>>[{}];
  int _elementDepth = 0;
  int _functionScope = 0;
  int _statementDepth = 0;
  final _states = <String>{};
  int _exprDepth = 0;

  // 先继续读完语法。只有完整、可独立展示的兄弟节点才能建立恢复边界。
  final _issues = <int, _Issue>{};
  int? _owner;
  void _issue(int at, String reason, [String category = '不支持的成员']) {
    if (_owner == null) fail(reason, at);
    _issues.putIfAbsent(_owner!, () => _Issue(at, reason, category));
  }

  GugaTemplate parse() {
    if (end > 256 * 1024) fail('模板长度超过 262144');
    spaces();
    if (take('```guga')) {
      final close = code.trimRight().length - 3;
      if (close >= pos && code.startsWith('```', close)) {
        end = close;
      } else if (!prefix) {
        fail('围栏未闭合');
      }
    }
    final body = _blocks();
    if (!prefix && pos < end) fail('多余的闭合标签或控制块');
    if (_issues.isNotEmpty && !_hasSibling(body, _issues)) {
      final issue = _issues.values.first;
      fail(issue.reason, issue.at);
    }
    return GugaTemplate._(source, body, Set.unmodifiable(_states), _issues);
  }

  void _declare(
    String name,
    int at, {
    bool state = false,
    bool mutable = false,
  }) {
    declarations?.add(name);
    if (_globals.contains(name) ||
        const {'true', 'false', 'null'}.contains(name)) {
      fail('不能声明 $name', at);
    }
    if (_scopes.last.containsKey(name) || (state && !_states.add(name))) {
      fail('重复声明 $name', at);
    }
    _scopes.last[name] = state
        ? _Kind.state
        : mutable
        ? _Kind.local
        : _Kind.fixed;
  }

  void _resolve(String name, int at, {bool state = false}) {
    for (final scope in _scopes.reversed) {
      if (scope.containsKey(name)) {
        if (state && scope[name] != _Kind.state) fail('$name 不是已声明的 state', at);
        return;
      }
    }
    if (state) fail('只能绑定或赋值给已声明的 state：$name', at);
    if (!_globals.contains(name)) {
      // 探测工具引用不求值，也不在遇到第一个未声明的派生值时中断。
      if (unresolved != null) {
        unresolved!.add(name);
        return;
      }
      _issue(at, '未声明的标识符 $name，不支持访问全局对象', '变量未声明');
    }
  }

  List<_Block> _nested({List<String> names = const [], bool element = false}) {
    if (_scopes.length > _maxDepth) fail('模板嵌套深度超过 $_maxDepth');
    _scopes.add({});
    for (final name in names) {
      _declare(name, pos);
    }
    if (element) _elementDepth++;
    final body = _blocks();
    if (element) _elementDepth--;
    final locals = _scopes.removeLast();
    // 元素中的声明从出现处起可供后续兄弟使用。循环与分支是独立作用域。
    if (element) {
      for (final entry in locals.entries) {
        _scopes.last.putIfAbsent(entry.key, () => entry.value);
      }
    }
    return body;
  }

  bool get _startsTag =>
      starts('<') &&
      (_elementDepth == 0 || gugaTextLessThan.matchAsPrefix(code, pos) == null);

  List<_Block> _blocks() {
    final body = <_Block>[];
    while (pos < end &&
        !starts('</') &&
        !starts('{/if}') &&
        !starts('{/each}') &&
        !starts('{:')) {
      final at = pos;
      List<_Declaration>? declarations;
      try {
        if (_startsTag) {
          pos++;
          final parent = _owner;
          _owner = at;
          body.add(_element(at));
          _owner = parent;
        } else if (take('{')) {
          if (take('@')) {
            final large = end - at >= 1024 && code.startsWith(_constStart, at);
            if (large) {
              final cached = _reuse(at);
              if (cached != null) {
                body.add(cached);
                continue;
              }
            }
            final state = eat('state');
            if (!state) expect('const');
            declarations = [];
            do {
              spaces();
              final start = pos;
              final name = identifier();
              _declare(name, start, state: state);
              try {
                expect('=');
                declarations.add(
                  _Declaration(start, state, name, _expression()),
                );
              } on GugaLangException {
                if (state) _states.remove(name);
                rethrow;
              }
            } while (eat(','));
            expect('}');
            if (large &&
                pos - at >= 1024 &&
                declarations.length == 1 &&
                declarations.single.at == at + _constStart.length &&
                _literal(declarations.single.value)) {
              final d = declarations.single;
              _lines[d] = code.substring(at, pos);
              _largeConstants.removeWhere((ref) => ref.target == null);
              if (_largeConstants.length >= 12) _largeConstants.removeAt(0);
              _largeConstants.add(WeakReference(d));
            }
            body.addAll(declarations);
          } else if (take('#')) {
            if (eat('each')) {
              final list = _expression();
              expect('as');
              final item = identifier();
              final index = eat(',') ? identifier() : null;
              expect('}');
              final children = _nested(names: [item, ?index]);
              if (!take('{/each}') && !prefix) fail('需要 {/each}');
              body.add(_Each(at, list, item, index, children));
            } else {
              expect('if');
              final branches = <(_Expr?, List<_Block>)>[];
              try {
                while (true) {
                  final test = _expression();
                  expect('}');
                  branches.add((test, _nested()));
                  if (!take('{:')) break;
                  expect('else');
                  if (!eat('if')) {
                    expect('}');
                    branches.add((null, _nested()));
                    break;
                  }
                }
              } on GugaLangException {
                if (!prefix || branches.isEmpty) rethrow;
                // 残缺的 {:else if ...} 不能吞掉前面已完成的分支。
                pos = end;
              }
              if (!take('{/if}') && !prefix) fail('需要 {/if}');
              body.add(_If(at, branches));
            }
          } else {
            final expr = _expression();
            expect('}');
            body.add(_Text(at, expr));
          }
        } else {
          while (pos < end && !_startsTag && !starts('{')) {
            pos++;
          }
          final value = code.substring(at, pos);
          if (value.trim().isNotEmpty ||
              !value.contains('\n') && body.lastOrNull is _Text) {
            if (value.length > _maxLiteral) fail('字符串长度超过 $_maxLiteral', at);
            body.add(_Text(at, _Literal(at, value)));
          }
        }
      } on GugaLangException {
        if (!prefix) rethrow;
        if (declarations != null) {
          for (final d in declarations) {
            if (d.state) _states.remove(d.name);
          }
        }
        // 只在当前层停止，外层仍能取得此前完整的节点。不要向前猜测
        // 引号或模板字符串中哪些字符可能是标签或表达式的边界。
        pos = end;
      }
    }
    return body;
  }

  // 旧回答把手册的属性组写成了对象。只展开当前图元已支持的字面量键，
  // 让每个字段仍沿用普通属性的求值、依赖追踪和绘制限制。
  Map<String, _Expr>? _svgGroup(String tag, String key, _Expr? expr) {
    if (key != 'paint' && key != 'svgText') return null;
    final group = gugaAttributeGroups[key];
    final allowed = gugaComponentProperties[tag];
    if (group == null || allowed == null) return null;
    if (key == 'paint' &&
        (tag == 'text' || tag == 'label') &&
        expr is _Literal &&
        expr.value is String &&
        RegExp(
          r'^#(?:[\da-fA-F]{3}|[\da-fA-F]{6})$',
        ).hasMatch(expr.value as String)) {
      return {'fill': expr};
    }
    if (expr is! _Object || expr.entries.isEmpty) return null;
    final keys = group.split(' ');
    final fields = <String, _Expr>{};
    for (final (k, value) in expr.entries) {
      final name = k is _Literal ? k.value : null;
      if (name is! String || !keys.contains(name) || !allowed.contains(name)) {
        return null;
      }
      fields[name] = value;
    }
    return fields;
  }

  _Element _element(int at) {
    final name = tagName();
    if (!known.contains(name)) _issue(at, '未知组件 <$name>', '未知组件');
    final props = <String, _Expr>{};
    Map<String, Map<String, _Expr>>? groupedStyles;
    final events = <String, _Event>{};
    String? binding;
    var selfClosing = false;
    while (true) {
      spaces();
      if (take('/>')) {
        selfClosing = true;
        break;
      }
      if (take('>')) break;
      final start = pos;
      final key = tagName();
      if (props.containsKey(key) ||
          events.containsKey(key) ||
          (binding != null && (key == 'value' || key == 'bind:value')) ||
          (key == 'bind:value' && props.containsKey('value'))) {
        fail('重复属性 $key', start);
      }
      if (!eat('=')) {
        if (key.startsWith('bind:') || RegExp(r'^on[A-Z]').hasMatch(key)) {
          fail('$key 需要表达式', start);
        }
        props[key] = _Literal(start, true);
      } else if (key == 'bind:value') {
        expect('{');
        spaces();
        final id = pos;
        binding = identifier();
        _resolve(binding, id, state: true);
        expect('}');
      } else if (key == 'onClick' || key == 'onChange') {
        expect('{');
        final args = _parameters();
        if (args == null) fail('事件需要箭头函数');
        _pushParameters(args);
        final grouped = eat('(');
        final writes = <(String, _Expr)>[];
        do {
          spaces();
          final id = pos;
          final target = identifier();
          _resolve(target, id, state: true);
          expect('=');
          writes.add((target, _expression()));
        } while (grouped && eat(','));
        if (grouped) expect(')');
        events[key] = _Event(args, writes);
        _scopes.removeLast();
        expect('}');
      } else if (key.startsWith('bind:') || RegExp(r'^on[A-Z]').hasMatch(key)) {
        unsupported(key, start);
      } else {
        spaces();
        if (starts('"') || starts("'")) {
          props[key] = _Literal(pos, attributeLiteral());
        } else {
          expect('{');
          props[key] = _expression();
          expect('}');
        }
      }
      if (gugaComponentProperties[name]?.contains(key) == false) {
        final ignored = ignoredAttributes;
        final style = _svgGroup(name, key, props[key]);
        if (style != null) {
          (groupedStyles ??= {})[key] = style;
        } else if (ignored != null && ignored.length < 8 && key.length <= 64) {
          ignored.add('<$name> $key');
        }
      }
    }
    if (groupedStyles != null) {
      for (final entry in groupedStyles.entries) {
        props.remove(entry.key);
        for (final field in entry.value.entries) {
          props.putIfAbsent(field.key, () => field.value);
        }
      }
    }
    if (selfClosing) {
      return _Element(at, name, props, binding, events, const []);
    }
    final children = _nested(element: true);
    final close = pos;
    var closed = false;
    if (!prefix || pos < end) {
      try {
        if (!take('</') || tagName() != name) fail('需要 </$name>', close);
        expect('>');
        closed = true;
      } on GugaLangException {
        if (!prefix) rethrow;
        pos = end;
      }
    }
    if (!closed && _issues.containsKey(at)) fail('标签尚未完成', at);
    return _Element(
      at,
      name,
      props,
      binding,
      events,
      children,
      incomplete: !closed,
    );
  }
}
