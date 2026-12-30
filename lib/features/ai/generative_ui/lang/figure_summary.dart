part of 'guga_lang.dart';

/// 只投影可见节点。首次检查、旧存档和交互完成后的帧共用同一个投影。
/// 不保留模板、事件、隐藏分支或任意 @state 值。
class GugaFigureSummary {
  GugaFigureSummary._(
    this.title,
    this.controls,
    this.values,
    this.readings,
    this.otherReadings,
    this.shapes,
    this.lineStyles,
    this.omissions,
    this.displayed,
  );

  final String title;
  final String displayed;
  final List<String> omissions, lineStyles;
  final List<String> readings;
  final List<String> otherReadings;
  final Map<String, ({String spec, String value, String? id})> controls;
  final Map<String, num> values;
  final Map<String, int> shapes;

  static final _spaces = RegExp(r'\s+');
  static final _digit = RegExp(r'\d');
  static String _short(Object? v, [int max = 40]) {
    if (v is num) return v.toString().replaceFirst(RegExp(r'\.0$'), '');
    if (v is! String && v is! bool) return '';
    final s = '$v'.trim().replaceAll(_spaces, ' ');
    return s.length <= max ? s : '${String.fromCharCodes(s.runes.take(max))}…';
  }

  /// [onVisible] 只供本机侧栏按首帧建立索引。逐项交付可见文字和已选列的图表，
  /// 不把索引写入历史摘要，也不让摘要的行数和字数上限截断本地查找。
  factory GugaFigureSummary.from(
    GugaResult frame, {
    void Function(Object value)? onVisible,
  }) {
    void index(Object? value) {
      if (value is String || value is num || value is bool) {
        onVisible?.call(value!);
      }
    }

    var title = '', first = '';
    final counts = <String, int>{};
    final controls = <String, ({String spec, String value, String? id})>{};
    final values = <String, num>{};
    final readings = <String>{};
    final otherReadings = <String>{};
    final data = _DisplayedRows();
    final omissions = <String>[], styles = <String>[];
    void lines(List series, double width) {
      for (final (i, spec) in series.indexed) {
        if (spec is! Map ||
            spec.containsKey('scatter') ||
            spec['paths'] is List && (spec['paths'] as List).isEmpty) {
          continue;
        }
        final style = GugaLineStyle(spec, width);
        if (style.explicit && styles.length < 6) {
          final label = _short(spec['label'], 16);
          styles.add(style.describe(label.isEmpty ? '第 ${i + 1} 条' : label));
        }
      }
    }

    void count(String name, [int n = 1]) {
      if (n > 0) counts[name] = (counts[name] ?? 0) + n;
    }

    void read(String text, {bool chart = false}) {
      if (!_digit.hasMatch(text)) return;
      if (readings.length < 8) readings.add(text);
      if (!chart && otherReadings.length < 8) otherReadings.add(text);
    }

    void visit(GugaNode node, {bool svg = false}) {
      final type = node.type, p = node.props;
      if (type == '#omitted') {
        if (omissions.length < 16) omissions.add(p['location'] as String);
        return;
      }
      if (type == 'defs' || type == 'marker' || p['opacity'] == 0) return;
      // 节点保留了未注册的属性和子树。只读绘制器实际采用的字段，例如
      // metric 只画 value，chart 与 image 不显示标签体。
      final fields = gugaComponentProperties[type];
      String? str(String key) => p[key] is String ? p[key] as String : null;
      final value = fields?.contains('value') == true ? p['value'] : null;
      final content = switch (type) {
        'text' || 'label' when svg && p['fill'] == 'none' => null,
        'text' || 'label' when svg =>
          str('text') ?? (node.text.isNotEmpty ? node.text : value),
        '#text' || 'title' || 'text' || 'caption' || 'button'
            when node.children.isEmpty =>
          node.text.isNotEmpty ? node.text : value,
        'math' => str('value') ?? str('tex') ?? node.text,
        'callout' when p['inline'] == true && node.text.isNotEmpty => node.text,
        'metric' || 'progress' || 'callout' => value,
        _ when _containers.contains(type) && type != 'carousel' => node.text,
        _ => null,
      };
      final text = type == 'metric' && content is num
          ? formatGugaMetric(
              content,
              digits: (p['digits'] as num?)?.toInt(),
              trimZeros: p['trimZeros'] == true,
            )
          : _short(content);
      if (onVisible != null) {
        if (type == 'metric' && content is num && p['digits'] is num) {
          onVisible((
            content,
            (p['digits'] as num).toInt(),
            p['trimZeros'] == true,
          ));
        } else if (type != 'button') {
          index(content);
        }
        for (final key in const [
          'title',
          'subtitle',
          'tag',
          'unit',
          'alt',
          'caption',
        ]) {
          if (fields?.contains(key) == true) index(str(key));
        }
        if (type == 'button') {
          if (node.children.isEmpty) index(str('label') ?? content);
        } else if (type != 'lookup' && fields?.contains('label') == true) {
          index(str('label'));
        }
        if (type == 'sequence') {
          (p['actors'] as List).forEach(index);
          for (final message in p['messages'] as List) {
            index(message[2]);
            if (message.length > 4) index(message[4]);
          }
        }
        if (type == 'tabs' && p['labels'] is List) {
          (p['labels'] as List).forEach(index);
        }
      }
      if (title.isEmpty) {
        if (type == 'title') {
          title = text;
        } else if (fields?.contains('title') == true) {
          title = _short(str('title'));
        }
      }
      if (_controls.contains(type)) {
        final id = node.boundState;
        final label = _short(switch (type) {
          'button' when node.children.isNotEmpty => null,
          'button' => str('label') ?? text,
          'lookup' => id,
          _ => str('label') ?? id,
        }, 16);
        var displayed = value;
        var rule = '';
        if (type == 'slider' || type == 'stepper' || type == 'lookup') {
          final (min, step, n) = node.controlRange;
          displayed = node.number('value', min);
          rule = ' ${_short(min)}–${_short(node.controlTick(min, step, n))}';
          if (id != null &&
              id.length <= 48 &&
              value is num &&
              value.isFinite &&
              values.length < 12) {
            values[id] = value;
          }
        }
        if (controls.length < 12 || onVisible != null) {
          final name = id == null || id == label ? label : '$label($id)';
          if (type == 'select' || type == 'segmented') {
            // 原生选择器按字符串键去重。值不在选项中时显示第一项。
            final labels = <String, Object>{};
            if (p['options'] case final List options) {
              for (final option in options.take(32)) {
                final v = option is Map ? option['value'] : option;
                if (v is! String && v is! num && v is! bool) continue;
                labels.putIfAbsent(
                  '$v',
                  () => option is Map && option['label'] is String
                      ? option['label'] as String
                      : v as Object,
                );
              }
            }
            if (type == 'segmented' && onVisible != null) {
              labels.values.forEach(index);
            }
            displayed = labels['$value'] ?? labels.values.firstOrNull;
          } else if (type == 'checkbox') {
            displayed = value == true;
          }
          final unit = fields?.contains('unit') == true ? str('unit') : null;
          if (onVisible != null &&
              type != 'button' &&
              type != 'input' &&
              type != 'checkbox') {
            index(displayed);
          }
          if (controls.length < 12) {
            controls[node.path] = (
              spec: '$type $name$rule'.trim(),
              // 用户键入的文字只留在图里，要发给模型时由追问按钮带出。
              value: displayed == null || type == 'input' && value is! num
                  ? ''
                  : '${_short(displayed, 16)}${_short(unit, 8)}',
              id: id,
            );
          }
        }
      } else {
        if (first.isEmpty && text.isNotEmpty) first = text;
        switch (type) {
          case 'plot':
            count('plot');
            lines(p['curves'] as List, GugaLineStyle.plotWidth);
            count(
              '曲线',
              (p['curves'] as List)
                  .where((c) => (c['paths'] as List).isNotEmpty)
                  .length,
            );
            for (final c in p['curves'] as List) {
              if (c['scatter'] case final List points) {
                count('散点', points.length);
              }
            }
            // 图注按实际宽度截断，历史不复述未完整显示的标签。
            if (p['span'] is List) count('区间');
            count('标注点', (p['marks'] as List?)?.length ?? 0);
            for (final m in p['marks'] as List? ?? const []) {
              if (m.length >= 3 && m[2] != null) read(_short(m[2]));
            }
          case 'plane':
            count('plane');
            count('点', (p['points'] as Map).length);
            count('线段', (p['segments'] as List?)?.length ?? 0);
            count('圆', (p['circles'] as List?)?.length ?? 0);
          case 'tiles':
            final rows = p['values'] as List;
            count('tiles');
            count('格', rows.length * (rows.first as List).length);
            read(
              rows
                  .take(2)
                  .map(
                    (r) =>
                        (r as List).take(6).map((v) => _short(v, 8)).join(','),
                  )
                  .join('/'),
            );
          case 'network':
            count('network');
            count('节点', (p['nodes'] as List).length);
            count('边', (p['edges'] as List? ?? const []).length);
          case 'metric':
            read('${_short(str('label'))} $text${_short(str('unit'))}'.trim());
          case 'progress':
            final before = p['before'] == null
                ? ''
                : '${_short(p['before'])} → ';
            final target = p['target'] == null
                ? ''
                : ' → ${_short(p['target'])}';
            final max =
                p['showMax'] == false ||
                    (before.isNotEmpty || target.isNotEmpty) &&
                        p['showMax'] != true
                ? ''
                : '/${_short(p['max'] ?? 100)}';
            count(type);
            read(
              '${_short(str('label'))} $before$text$target$max${_short(str('unit'))}'
                  .trim(),
            );
          case 'sequence':
            count(type);
            count('消息', (p['messages'] as List).length);
          case 'chart':
            final chart = GugaChartData.read(p);
            onVisible?.call(chart);
            count(chart.type);
            count('数据点', chart.labels.length * chart.series.length);
            data.add(
              [chart.axisLabel, for (final s in chart.series) s.label],
              chart.labels.length,
              (i) => [
                chart.labels[i],
                for (final s in chart.series) s.values[i],
              ],
              unit: chart.unit,
            );
            for (final s in chart.series) {
              final row = [
                for (final (i, v) in s.values.take(6).indexed)
                  '${_short(chart.labels[i], 8)} ${_short(v)}',
              ].join(',');
              final more = s.values.length > 6 ? '…' : '';
              read(
                '${_short(s.label, 16)} $row$more${_short(chart.unit, 8)}',
                chart: true,
              );
            }
          case 'table':
            count(type);
            final rows = p['rows'], columns = p['columns'];
            if (rows is List &&
                columns is List &&
                columns.isNotEmpty &&
                rows.every((r) => r is List && r.length == columns.length)) {
              if (onVisible != null) {
                columns.forEach(index);
                for (final row in rows) {
                  (row as List).forEach(index);
                }
              }
              data.add(columns, rows.length, (i) => rows[i] as List);
            }
          case 'image':
            count(type);
          case 'bar_chart' when p['labels'] is List:
            count(type);
            for (final s in p['series'] as List) {
              final row = (s['values'] as List)
                  .take(6)
                  .map((v) => _short(v))
                  .join(',');
              read('${_short(s['label'])} $row${_short(p['unit'])}');
            }
          case '#text' || 'title' || 'text' || 'caption' || 'label' || 'math':
            read(text);
          case 'line_chart' || 'function_plot':
            count(type);
            read(text);
            if (type == 'line_chart') {
              lines([p], GugaLineStyle.chartWidth);
            } else if (p['fns'] is List) {
              lines(p['fns'] as List, GugaLineStyle.functionWidth);
            }
          default:
            if (!const {
              'card',
              'box',
              'col',
              'column',
              'row',
              'grid',
              'grid-item',
              'spacer',
              'divider',
              'g',
            }.contains(type)) {
              count(type);
            }
            read(text);
        }
      }
      if (svg
          ? type == 'g'
          : _containers.contains(type) ||
                const {
                  'tabs',
                  'text',
                  'title',
                  'caption',
                  'button',
                  'svg',
                }.contains(type)) {
        for (final child
            in type == 'tabs' ? node.children.take(1) : node.children) {
          visit(child, svg: svg || type == 'svg');
        }
      }
    }

    for (final node in frame.nodes) {
      visit(node);
    }
    return GugaFigureSummary._(
      title.isEmpty ? first : title,
      controls,
      values,
      readings.toList(),
      otherReadings.toList(),
      counts,
      List.unmodifiable(styles),
      List.unmodifiable(omissions),
      data.summary,
    );
  }
}

/// 从求值后的横轴、系列和表格取行，不访问组件的原始 data 或模板状态。
/// 仅按完整行截短，列位置始终与表头对应。
class _DisplayedRows {
  final _out = StringBuffer();
  int _total = 0, _shown = 0;
  bool _full = false;

  String get summary => _total == 0
      ? ''
      : '图中数据（共$_total行${_shown < _total ? '，仅列前$_shown行' : ''}）\n$_out';

  void add(
    List columns,
    int count,
    List Function(int) row, {
    String unit = '',
  }) {
    _total += count;
    if (_full || count == 0) return;
    String encode(List cells) => jsonEncode([
      for (final value in cells)
        if (value is num && value.isFinite)
          value is double &&
                  value.abs() < 1e15 &&
                  value == value.truncateToDouble()
              ? value.toInt()
              : value
        else if (value == null || value is bool)
          value
        else
          GugaFigureSummary._short(value, 64),
    ]).replaceAll('`', r'\u0060').replaceAll('<', r'\u003c');
    final header = encode(columns);
    final suffix = unit.isEmpty ? '' : ' 单位${encode([unit])}';
    for (var i = 0; i < count; i++) {
      final line = "${i == 0 ? '$header$suffix\n' : ''}${encode(row(i))}\n";
      if (_shown == 32 || _out.length + line.length > 900) {
        _full = true;
        break;
      }
      _out.write(line);
      _shown++;
    }
  }
}
