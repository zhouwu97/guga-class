import 'session.dart' show Data;

final _plainNumber = RegExp(
  r'^[+-]?(?:(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?|\.\d+)(?:[eE][+-]?\d+)?$',
);
final _padded = RegExp(r'^[+-]?0\d');
final _decimal = RegExp(r'[.eE]');

num? _number(String raw) {
  // 前导零多为编号或学号，保持文字。
  if (!_plainNumber.hasMatch(raw) || _padded.hasMatch(raw)) {
    return null;
  }
  final text = raw.replaceAll(',', '');
  if (!_decimal.hasMatch(text)) return int.tryParse(text);
  final n = double.tryParse(text);
  return n != null && n.isFinite ? n : null;
}

/// 默认只转换整列同单位的数字，保留混合列原文。
List<Data> tableRows(List<String> header, List<List<String>> rows) =>
    readTable(header, rows).rows;

typedef TableColumn = ({
  String name,
  bool numeric,
  int valid,
  int nonNumeric,
  List<String> examples,
  String? blocked,
});

/// numericIndices 为已选列在 header 中的下标。先扫完整列再决定能否转换，
/// 使预览、图解、异常计数与汇总使用完全相同的数值和单位。
({List<Data> rows, List<TableColumn> columns}) readTable(
  List<String> header,
  List<List<String>> rows, {
  Set<int> numericIndices = const {},
  int? groupIndex,
}) {
  final columns = <TableColumn>[];
  String cell(List<String> row, int i) => (row.elementAtOrNull(i) ?? '').trim();
  final values = <List<Object?>>[];
  for (final (i, title) in header.indexed) {
    final raw = [for (final row in rows) cell(row, i)];
    final numbers = <num?>[];
    final examples = <String>{};
    var valid = 0, percentages = 0, nonNumeric = 0;
    var padded = false;
    for (final v in raw) {
      if (v.isEmpty) {
        numbers.add(null);
        continue;
      }
      final percent = v.endsWith('%');
      final value = percent ? v.substring(0, v.length - 1).trimRight() : v;
      final n = _number(value);
      numbers.add(n);
      if (n != null) {
        valid++;
        if (percent) percentages++;
      } else {
        nonNumeric++;
        if (_padded.hasMatch(value) && _plainNumber.hasMatch(value)) {
          padded = true;
        }
        if (examples.length < 2) examples.add(_preview(v));
      }
    }
    final blocked = padded
        ? '含前导零编号，保留文字'
        : valid == 0
        ? '没有可用数值'
        : percentages != 0 && percentages != valid
        ? '百分数与普通数混用，请先统一单位'
        : null;
    // 分组按原文，不能把班级 1.10 和 1.1 归并，也不能丢掉百分号。
    final numeric =
        i != groupIndex &&
        blocked == null &&
        (nonNumeric == 0 || numericIndices.contains(i));
    values.add(numeric ? numbers : raw);
    // 加上单位之后再去重。表头不能覆盖另一列，也不能成为语言保留的对象键。
    final trimmed = title.trim().replaceAll(RegExp(r'\s+'), ' ');
    var base = trimmed.isEmpty
        ? '第${i + 1}列'
        : String.fromCharCodes(trimmed.runes.take(40));
    if (numeric && percentages > 0 && !base.endsWith('(%)')) base += '(%)';
    var name = base;
    for (
      var n = 2;
      columns.any((c) => c.name == name) ||
          const {'__proto__', 'prototype', 'constructor'}.contains(name);
      n++
    ) {
      name = '$base$n';
    }
    columns.add((
      name: name,
      numeric: numeric,
      valid: valid,
      nonNumeric: nonNumeric,
      examples: examples.toList(),
      blocked: blocked,
    ));
  }
  return (
    columns: columns,
    rows: [
      for (var r = 0; r < rows.length; r++)
        {for (final (i, c) in columns.indexed) c.name: values[i][r]},
    ],
  );
}

String _preview(String value) => value.runes.length > 80
    ? '${String.fromCharCodes(value.runes.take(80))}…'
    : value;

/// 预览返回给模型，完整单元格留给本机取行和分组。截断只作用于预览。
List<Data> tableSample(Iterable<Data> rows) => [
  for (final row in rows)
    row.map(
      (key, value) => MapEntry(key, value is String ? _preview(value) : value),
    ),
];
