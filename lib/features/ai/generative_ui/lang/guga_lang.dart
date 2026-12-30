/// 只解释围栏内容。入口为 [GugaParser.parse] 和 [GugaTemplate.evaluate]。
library;

import 'dart:convert' show jsonEncode;
import 'dart:math' as math;
import 'dart:typed_data';

import '../expression.dart' show formatGugaMetric;
import '../protocol.dart' show GugaStateDef;
import '../schema.dart';

part 'ast.dart';
part 'parser.dart';
part 'expressions.dart';
part 'statements.dart';
part 'runtime.dart';
part 'omissions.dart';
part 'builtins.dart';
part 'chart_data.dart';
part 'values.dart';
part 'components.dart';
part 'icon_paths.dart';
part 'visual_properties.dart';
part 'figures.dart';
part 'curves.dart';
part 'inspection.dart';
part 'figure_edit.dart';
part 'figure_summary.dart';
part 'prefix.dart';

class GugaLangException implements Exception {
  final int line;
  final int column;
  final String message;
  const GugaLangException(this.line, this.column, this.message);

  @override
  String toString() => '第 $line 行第 $column 列：$message';
}

class GugaParser {
  final Set<String> knownComponents;
  GugaParser({Set<String>? knownComponents})
    : knownComponents = knownComponents ?? gugaComponentNames;

  /// 接受去掉 Markdown 标记的内容，也接受单个完整的 guga 围栏。
  GugaTemplate parse(String source) => _Parser(source, knownComponents).parse();

  /// 仅用于生成中的预览。完整的开标签及控制块可以隐式闭合，
  /// 末尾尚未读完的语法单元不进入 AST。结束时必须重新调用 parse。
  GugaTemplate parsePrefix(String source) =>
      _Parser(source, knownComponents, prefix: true).parse();

  /// 按表达式作用域收集外部名字，跳过文字、属性名、局部声明及函数参数。
  Set<String> unresolvedNames(String source, {Set<String>? declarations}) {
    final names = <String>{};
    try {
      _Parser(
        source,
        knownComponents,
        prefix: true,
        unresolved: names,
        declarations: declarations,
      ).parse();
    } on GugaLangException {
      // 流式前缀可能不完整，保留错误之前已经看到的引用。
    }
    return names;
  }
}

/// 模型有时把省略花括号的声明单独放入图解围栏。只读语法，不求值。
/// 必须整段都是声明，带说明、标签或其他内容时仍交给正常渲染。
bool gugaBareDeclarations(String source, {required bool incomplete}) {
  if (source.length > 256 * 1024 || !source.trimLeft().startsWith('@')) {
    return false;
  }
  final p = _Parser(source, gugaComponentNames, unresolved: <String>{});
  try {
    p.spaces();
    // 流式的 <text>42 也可能刚好能解析成两次比较，优先识别组件行。
    if (p._headerEnd() != 0) return false;
    while (p.pos < p.end) {
      if (!p.eat('@')) {
        // 一次分片可能停在多字符运算符中间。闭合后仍只认完整表达式。
        final token = p.token;
        return incomplete &&
            p.pos + token.length == p.end &&
            _precedence.keys.any((op) => op.startsWith(token));
      }
      if (!p.eat('state') && !p.eat('const')) {
        final tail = source.substring(p.pos);
        return incomplete &&
            ('state'.startsWith(tail) || 'const'.startsWith(tail));
      }
      do {
        p.identifier();
        p.expect('=');
        p._expression();
      } while (p.eat(','));
      p.eat(';');
      p.spaces();
    }
    return true;
  } on GugaLangException {
    return incomplete && p.pos == p.end;
  }
}

class GugaTemplate {
  final _Source _source;
  final List<_Block> _body;
  final Set<String> stateNames;
  final Map<int, _Issue> _issues;
  GugaTemplate._(this._source, this._body, this.stateNames, this._issues);

  // 检查整棵语法树，输入后隐藏控件的分支仍可能通过其他节点显示输入值。
  late final bool _hasPrivateInput = _body.any(_private);
  static bool _private(_Block b) => switch (b) {
    _Element() => b.type == 'input' || b.type == 'date' || b.body.any(_private),
    _If() => b.branches.any((branch) => branch.$2.any(_private)),
    _Each() => b.body.any(_private),
    _ => false,
  };

  /// 新建一次独立求值。快照中已有的 state 不再执行初始化表达式。
  GugaResult evaluate([Map<String, Object?> state = const {}]) =>
      _Runtime(this).render(state);
}

/// 已闭合模板没有展开出节点时，不占据回复版面。解析失败交给失败卡处理。
bool gugaIsEmpty(String source) {
  try {
    // 根层标签一定产生节点。只对可能展开为空的模板额外求值。
    if (source.trimLeft().startsWith('<')) return false;
    final template = GugaParser().parse(source);
    if (template._body.any((block) => block is _Element)) return false;
    return template.evaluate().nodes.isEmpty;
  } on GugaLangException {
    return false;
  }
}

/// 事件绑定当前快照，返回新结果，不修改旧树或调用方的 Map。
typedef GugaEvent = GugaResult Function([Object? value]);

class GugaNode {
  final String type;
  final int _offset;

  /// 源码中的结构位置，循环每层另带迭代下标，不依赖展开后的兄弟数。
  final String path;
  final Map<String, Object?> props;
  final List<GugaNode> children;

  /// 纯文本内容直接合并。混排时在 children 中按原顺序保留 #text。
  final String text;
  final Map<String, GugaEvent> events;
  final String? boundState;

  /// 事件可写入的状态，供静态检查控件连线，不执行事件。
  final Set<String> eventTargets;
  final Map<String, Set<String>> propDependencies;
  final Set<String> textDependencies;
  final Set<String> structureDependencies;

  GugaNode._(
    this.type,
    this._offset,
    this.path,
    this.props,
    this.children,
    this.text,
    this.events,
    this.boundState,
    this.eventTargets,
    this.propDependencies,
    this.textDependencies,
    this.structureDependencies,
  );

  /// 散点先按整组拟合，再裁剪到视区。只计散点，不计曲线采样。
  String? get scatterNotice {
    if (type != 'plot') return null;
    var outside = 0;
    var trend = false;
    for (final curve in props['curves'] as List) {
      if (curve['scatter'] == null) continue;
      outside += curve['outside'] as int;
      trend |= (curve['paths'] as List).isNotEmpty;
    }
    if (outside == 0) return null;
    final note = '另有 $outside 个点在坐标范围外';
    return trend ? '$note，趋势线按全部数据计算' : note;
  }

  /// 追问没有事件闭包，按钮显示和点击发送共用同一份已校验的文字。
  String? get draftQuestion => type == 'button' && props['ask'] == true
      ? (props['label'] as String?) ?? text
      : null;

  /// 节点自身（含控制流和绑定）的读取，不包含子组件和未执行的事件。
  late final Set<String> dependencies = Set.unmodifiable({
    ...structureDependencies,
    ...textDependencies,
    for (final names in propDependencies.values) ...names,
  });
}

class GugaResult {
  final GugaTemplate _template;
  bool get hasPrivateInput => _template._hasPrivateInput;
  final Map<_Declaration, _Binding> _cache;
  final Map<String, Object?> state;
  final List<GugaNode> nodes;

  GugaResult._(this._template, this._cache, this.state, this.nodes);

  /// 排除纯声明、未展开的条件/循环、空容器和只含定义的 SVG。
  bool get hasVisibleNodes {
    bool visible(GugaNode node) {
      // 高层图是叶子。求值时已经验证非空数据和裁剪后的可见性。
      if (node.type == '#omitted') return false;
      if (gugaFigureNames.contains(node.type)) return true;
      if (const {'defs', 'marker', 'spacer'}.contains(node.type) ||
          node.props['opacity'] == 0) {
        return false;
      }
      if (node.text.trim().isNotEmpty) return true;
      if (const {
        '#text',
        'text',
        'caption',
        'title',
        'label',
        'math',
      }.contains(node.type)) {
        return [
              'value',
              'text',
              'tex',
            ].any((k) => (node.props[k]?.toString().trim() ?? '').isNotEmpty) ||
            node.children.any(visible);
      }
      if (node.type == 'svg' || node.type == 'g') {
        return node.children.any(visible);
      }
      if (const {
        'box',
        'row',
        'column',
        'col',
        'grid',
        'grid-item',
        'list',
        'list-item',
        'card',
        'carousel',
      }.contains(node.type)) {
        return [
              'title',
              'subtitle',
              if (node.type == 'grid-item') 'icon',
              if (node.type == 'list-item') ...['label', 'tag'],
              'background',
              'border',
              'height',
              'size',
            ].any((k) => node.props[k] != null) ||
            node.children.any(visible);
      }
      return true;
    }

    return nodes.any(visible);
  }

  /// 保留未变更的状态及其派生数据。显式传入的键视为已变更。
  GugaResult update(Map<String, Object?> changes) =>
      _Runtime(_template, previous: this).render(changes);

  Iterable<GugaNode> get allNodes sync* {
    Iterable<GugaNode> visit(List<GugaNode> nodes) sync* {
      for (final node in nodes) {
        yield node;
        yield* visit(node.children);
      }
    }

    yield* visit(nodes);
  }

  /// 仅统计当前展开的输出，排除控件自己的绑定回显和事件。
  Iterable<GugaNode> affectedOutputs(String stateName) => allNodes.where(
    (node) =>
        node.dependencies.contains(stateName) &&
        node.boundState == null &&
        !node.events.containsKey('onChange'),
  );

  bool drivesOutput(GugaNode control) => control.eventTargets.any(
    (key) => affectedOutputs(key).any((node) => !identical(node, control)),
  );
}
