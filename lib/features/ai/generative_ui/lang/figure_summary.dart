part of 'guga_lang.dart';

/// 只投影可见节点。首次检查、旧存档和交互完成后的帧共用同一个投影。
/// 不保留模板、事件、隐藏分支或任意 @state 值。
class GugaFigureSummary {
  GugaFigureSummary._(
    this.title,
    this.controls,
    this.values,
    this.readings,
    this.shapes,
    this.lineStyles,
    this.omissions,
  );

  final String title;
  final List<String> omissions, lineStyles;
  final List<String> readings;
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

  factory GugaFigureSummary.from(GugaResult frame) {
    var title = '', first = '';
    final counts = <String, int>{};
    final controls = <String, ({String spec, String value, String? id})>{};
    final values = <String, num>{};
    final readings = <String>{};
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

    void read(String text) {
      if (readings.length < 8 && _digit.hasMatch(text)) readings.add(text);
    }

    void visit(GugaNode node) {
      final type = node.type, p = node.props;
      if (type == '#omitted') {
        if (omissions.length < 16) omissions.add(p['location'] as String);
        return;
      }
      if (type == 'defs' || type == 'marker' || p['opacity'] == 0) return;
      final text = _short(
        node.text.isNotEmpty ? node.text : p['value'] ?? p['text'],
      );
      if (title.isEmpty) title = _short(type == 'title' ? text : p['title']);
      if (_controls.contains(type)) {
        final id = node.boundState;
        final label = _short(p['label'] ?? (type == 'button' ? text : id), 16);
        final value = p['value'];
        var rule = '';
        if (type == 'slider' || type == 'stepper' || type == 'lookup') {
          final (min, step, n) = node.controlRange;
          rule = ' ${_short(min)}–${_short(min + n * step)}';
          if (id != null &&
              id.length <= 48 &&
              value is num &&
              value.isFinite &&
              values.length < 12) {
            values[id] = value;
          }
        }
        if (controls.length < 12) {
          final name = id == null || id == label ? label : '$label($id)';
          var displayed = value;
          if (p['options'] case final List options) {
            for (final option in options.take(32)) {
              if (option is Map && option['value'] == value) {
                displayed = option['label'] ?? value;
                break;
              }
            }
          }
          controls[node.path] = (
            spec: '$type $name$rule'.trim(),
            value: value == null
                ? ''
                : '${_short(displayed, 16)}${_short(p['unit'], 8)}',
            id: id,
          );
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
            read('${_short(p['label'])} $text${_short(p['unit'])}'.trim());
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
              '${_short(p['label'])} $before$text$target$max${_short(p['unit'])}'
                  .trim(),
            );
          case 'sequence':
            count(type);
            count('消息', (p['messages'] as List).length);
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
      for (final child in node.children) {
        visit(child);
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
      counts,
      List.unmodifiable(styles),
      List.unmodifiable(omissions),
    );
  }
}
