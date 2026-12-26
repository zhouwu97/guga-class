import 'protocol.dart';

/// 局部计算的来源由客户端标记，生成内容不能自行宣称通过核算。
final gugaLocalClaim = RegExp(
  r'(?:本机|本地|客户端)(?:已|已经)?(?:验算|核算|验证|计算)|(?:verified|validated|calculated) (?:locally|on.device)',
  caseSensitive: false,
);

/// 只接受有界的有限数和布尔值，旧卡片与表达式求值后的属性共用。
class GugaLineStyle {
  static const plotWidth = 2.2, functionWidth = 2.6, chartWidth = 2.4;

  GugaLineStyle(Map spec, double fallback)
    : width = (spec['width'] as num?)?.toDouble() ?? fallback,
      dashed = spec['dashed'] == true,
      explicit = spec.containsKey('width') || spec.containsKey('dashed');

  final double width;
  final bool dashed, explicit;

  String describe(String label) =>
      '$label，${dashed ? "虚线" : "实线"}，线宽 ${width == width.round() ? width.round() : width}';

  static String? error(Map spec) {
    final w = spec['width'];
    if (spec.containsKey('width') &&
        (w is! num || !w.isFinite || w < 1 || w > 4)) {
      return 'width 须为 1 到 4 的有限数';
    }
    if (spec.containsKey('dashed') && spec['dashed'] is! bool) {
      return 'dashed 须为布尔值';
    }
    return null;
  }
}

const Set<String> gugaUiAllowedColors = {
  'blue',
  'teal',
  'purple',
  'orange',
  'gray',
  'green',
  'red',
};

const Set<String> gugaUiAllowedActions = {
  'copy',
  'set_state',
  'reset_state',
  'send_prompt',
  'draft_prompt',
  'open_schedule',
  'open_exam',
  'preview_plan',
  'save_plan',
};

/// 追问展示的文字就是回填的文字。不插值，不允许多行、隐形控制符或指令载荷。
bool isDraftQuestion(Object? text) =>
    text is String &&
    text.trim() == text &&
    text.isNotEmpty &&
    text.runes.length <= 80 &&
    !RegExp(
      r'[\p{C}\p{Zl}\p{Zp}<>{}\x60]|://|^(?:/|javascript:|data:)',
      caseSensitive: false,
      unicode: true,
    ).hasMatch(text);

class GugaSchema {
  const GugaSchema(this.fields, {this.container = false, this.binding});
  final Map<String, String> fields;
  final bool container;
  final GugaStateKind? binding;
  String describe(String name) =>
      '$name${container ? " +children" : ""}{${fields.entries.map((e) => "${e.key}:${e.value}").join(",")}}';
  void check(Map<String, dynamic> props) {
    for (final key in props.keys) {
      if (!fields.containsKey(key)) {
        throw GugaUiProtocolException('不支持属性 $key', code: 'unknown_prop');
      }
    }
    for (final field in fields.entries) {
      final value = props[field.key];
      final optional = field.value.startsWith('?');
      if (!props.containsKey(field.key)) {
        if (optional) continue;
        throw GugaUiProtocolException(
          '缺少属性 ${field.key}',
          code: 'missing_prop',
        );
      }
      final kind = field.value.replaceFirst('?', '');
      if (value == null ||
          (kind == 'color' && !gugaUiAllowedColors.contains(value)) ||
          (kind.contains('|') && !kind.split('|').contains(value)) ||
          (kind == 'str' && value is! String) ||
          (kind == 'bool' && value is! bool)) {
        throw GugaUiProtocolException(
          '${field.key} 应为 $kind',
          code: 'prop_type',
        );
      }
    }
  }
}

const _option = GugaSchema({
  'label': 'str',
  'bind': 'stringId',
  'options': '[{label,value}]',
}, binding: GugaStateKind.string);
const _chart = {
  'title': '?str',
  'digits': '?0..6',
  'unit': '?str',
  'color': '?color',
};
const gugaSchemas = <String, GugaSchema>{
  'card': GugaSchema({}, container: true),
  'column': GugaSchema({}, container: true),
  'row': GugaSchema({}, container: true),
  'grid': GugaSchema({'columns': '1..4'}, container: true),
  'tabs': GugaSchema({'labels': '[str]'}, container: true),
  'divider': GugaSchema({}),
  'text': GugaSchema({
    'value': 'expr',
    'subtitle': '?str',
    'style': '?heading|section|caption|body',
    'icon': '?stairs|array|check|calendar|week|chart|shape|book|spark',
    'tag': '?str',
  }),
  'metric': GugaSchema({
    'label': 'str',
    'value': 'expr',
    'digits': '?0..6',
    'trimZeros': '?bool',
    'unit': '?str',
    'accent': '?bool',
    'color': '?color',
  }),
  'progress': GugaSchema({
    'label': 'str',
    'value': 'expr',
    'max': '?expr',
    'unit': '?str',
    'digits': '?0..6',
    'color': '?color',
  }),
  'callout': GugaSchema({
    'title': '?str',
    'value': 'expr',
    'tone': '?info|warning|success|danger',
  }),
  'table': GugaSchema({
    'caption': '?str',
    'columns': '[str]',
    'rows': '[[expr]]',
  }),
  'slider': GugaSchema({
    'label': 'str',
    'bind': 'numberId',
    'unit': '?str',
  }, binding: GugaStateKind.number),
  'segmented': _option,
  'select': _option,
  'checkbox': GugaSchema({
    'label': 'str',
    'bind': 'booleanId',
  }, binding: GugaStateKind.boolean),
  'donut_chart': GugaSchema({
    'center': 'expr',
    'centerLabel': '?str',
    'unit': '?str',
    'digits': '?0..6',
    'series': 'series',
  }),
  'bar_chart': GugaSchema({
    'title': '?str',
    'digits': '?0..6',
    'unit': '?str',
    'series': 'series',
    'scale': '?relative|fixed',
    'max': '?expr',
  }),
  'line_chart': GugaSchema({
    ..._chart,
    'points': '[{label,value:expr}]',
    'width': '?num',
    'dashed': '?bool',
  }),
  'button': GugaSchema({'label': 'str', 'action': 'action'}),
  // 讲解组件：数组格子、步骤播放器、公式、代码、台阶图。
  'cells': GugaSchema({
    'parents': '?[int]',
    'items': '[expr]',
    'states': '?[expr]',
    'captions': '?[expr]',
    'arcs': '?[{from:expr,to:expr,color?:color}]',
    'marks': '?[{at:expr,label:str,color?:color,top?:bool}]',
    'range': '?{from:expr,to:expr,color?:color}',
    'size': '?s|l',
    'indexFrom': '?0..99',
  }),
  'lookup': GugaSchema({
    'items': '[int]',
    'method': 'linear|binary',
    'indexFrom': '?0..1',
    'bind': 'numberId',
    'target': '{ref:numberId}',
  }, binding: GugaStateKind.number),
  'stepper': GugaSchema({
    'label': 'str',
    'bind': 'numberId',
    'unit': '?str',
  }, binding: GugaStateKind.number),
  'math': GugaSchema({
    'tex': 'str',
    'vars': '?{name:expr}',
    'display': '?inline|block',
  }),
  'code': GugaSchema({'lang': 'str', 'source': 'str', 'highlight': '?[expr]'}),
  'diagram': GugaSchema({
    'kind': 'str',
    'count': 'expr',
    'cur': '?expr',
    'values': '?[expr]',
    'arrows': '?[{from:expr,to:expr,label?:str,color?:color}]',
  }),
  'function_plot': GugaSchema({
    'x': '[num,num]',
    'y': '?[num,num]',
    'fns': '[{y:expr(x),label?:str,color?:color,width?:num,dashed?:bool}]',
    'points':
        '?[{x:expr,y?:expr,label?:str,color?:color,hollow?:bool,coords?:bool,pin?:bool}]',
    'guides': '?[{x?:expr,y?:expr,color?:color}]',
  }),
  'vector': GugaSchema({
    'description': 'str',
    'shapes':
        '[{kind:vectorKind,points:[[expr,expr]],angle?:expr,pivot?:[expr,expr],translate?:[expr,expr],scale?:expr,visible?:expr,radius?:expr,text?:str,color?:color,fill?:bool,dashed?:bool}]',
  }),
  'geometry': GugaSchema({
    'points': '{name:[expr,expr]}',
    'shapes':
        '[{kind:shapeKind,of:[name],color?:color,fill?:bool,dashed?:bool,label?:str}]',
    'labels': '?[{at:name,text:str,color?:color}]',
    'view': '?[num,num,num,num]',
  }),
  'matrix': GugaSchema({
    'values': '[[expr]]',
    'rowLabels': '?[str]',
    'columnLabels': '?[str]',
    'marks': '?[{row:expr,column:expr,state?:matrixState}]',
  }),
  'graph': GugaSchema({
    'nodes': '[{id,label,x,y,color?,state?:expr}]',
    'edges': '?[{from,to,label?,color?,directed?}]',
  }),
  // 本机数据组件：数据由本机课表直接读取，模型只给范围，不给日期与时间。
  'timeline': GugaSchema({'from': '?str', 'to': '?str', 'examIds': '?[str]'}),
  'week_grid': GugaSchema({'date': '?str', 'changes': '?[change]'}),
};

/// 讲解组件的 cells 状态取值。
const Set<String> gugaCellStates = {
  'done',
  'srcA',
  'srcB',
  'mid',
  'cur',
  'pick',
  'skip',
  'pend',
};

/// 在基础模式也开放的讲解组件。
const Set<String> gugaUiTeachingBasicTypes = {
  'function_plot',
  'cells',
  'matrix',
  'graph',
  'stepper',
  'lookup',
  'math',
  'code',
};

/// Composable diagrams do not expose commands, private data or specialised
/// controls that already have a separate compact representation.
bool composableNode(String type) =>
    gugaSchemas.containsKey(type) &&
    !const {
      'button',
      'timeline',
      'week_grid',
      'card',
      'lookup',
      'diagram',
    }.contains(type);

final gugaUiKnownTypes = Set<String>.unmodifiable(gugaSchemas.keys);
final gugaUiContainerTypes = Set<String>.unmodifiable(
  gugaSchemas.keys.where((k) => gugaSchemas[k]!.container),
);

/// geometry 图形种类与 of 需要的点数（最少, 最多）。
const Map<String, (int, int)> gugaGeometryKinds = {
  'segment': (2, 2),
  'polygon': (3, 8),
  'circle': (2, 2),
  'angle': (3, 3),
  'right': (3, 3),
  'square': (2, 2),
};
