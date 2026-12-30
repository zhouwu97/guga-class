import 'dart:convert';

import '../figure_data.dart';
import '../security/repair_privacy.dart';
import '../study/course.dart' show studyHistory;
import 'expression.dart';
import 'figure_blocks.dart' show summarizeSvgBlocks;
import 'lang/guga_lang.dart';
import 'lang/reply_blocks.dart';
import 'replay.dart' show isGugaFigure, savedUiLanguage;
import 'parser.dart';
import 'protocol.dart';
import 'lookup.dart';
import 'svg_diagram.dart';
import 'tree_layout.dart';

/// 本轮批准的唯一原件。历史消息可能被选窗整体裁掉，只有写出后才可对照。
class FigureEditTarget {
  FigureEditTarget(
    this.source,
    this.current, {
    this.historyContent,
    this.originals = const {},
    this.bindings = const {},
    this.htmlKeys = const {},
  });
  final Map<int, String> originals;
  // 只在本机恢复声明，不能放入 originals 或发送给在线修订。
  final Map<int, FigureBindings> bindings;
  final Set<int> htmlKeys;
  bool get isHtml =>
      htmlKeys.isNotEmpty &&
      (originals.isEmpty || htmlKeys.length == originals.length);

  final String source;
  // 只有可见行、没有源码的长图仍能按原名重画，不能拿摘要做补丁匹配。
  bool get canPatch => source.isNotEmpty;
  final bool Function() current;
  final String? historyContent;
  bool sent = false;

  bool included(List<Map> prompt, int trailing) {
    final end = prompt.length - trailing;
    if (historyContent != null) {
      return prompt
          .getRange(1, end)
          .any(
            (row) =>
                row['role'] == 'assistant' && row['content'] == historyContent,
          );
    }
    // 仅核对本轮真实工具结果。历史文字、用户粘贴的 JSON 和助手自述都不作证。
    // 长图解分段返回，各段须逐字吻合并从头连到尾。
    final parts = <int, int>{};
    for (final row in prompt.skip(end)) {
      if (row['role'] != 'tool' || row['content'] is! String) continue;
      try {
        switch (jsonDecode(row['content'])) {
          case {
            'source': 'figure',
            'data': {'language': 'guga', 'source': final String text},
          }:
            if (text == source) return true;
          case {
                'source': 'figure',
                'data': {'excerpt': final String text, 'from': final int from},
              }
              when from >= 0 &&
                  from <= source.length &&
                  source.startsWith(text, from):
            parts.update(
              from,
              (n) => n > text.length ? n : text.length,
              ifAbsent: () => text.length,
            );
        }
      } on FormatException {
        continue;
      }
    }
    var reached = 0;
    for (final from in parts.keys.toList()..sort()) {
      if (from > reached) return false;
      final to = from + parts[from]!;
      if (to > reached) reached = to;
    }
    return parts.isNotEmpty && reached == source.length;
  }
}

/// 一个图块只占一个历史位置。缓存跟随原消息生命期，不落盘，不缓存操作和授权。
class HistoryFigure {
  HistoryFigure._(this.block, this.index, this.initial);
  final ReplyBlock block;
  final int index;
  final GugaFigureSummary? initial;
  late final bool bound = FigureData.hasBindings(block.source);
  late final FigureBindings? bindings = FigureBindings.read(block.source);
  String get editableSource => bindings?.source ?? block.source;
  String? _dataText;
  bool _includesSource = false;
  String? get dataText => _dataText;
  String? get dataOriginal => _includesSource ? _dataText : null;
  late final String _summary = describe();
  late final bool _safe =
      initial != null &&
      (!bound || bindings != null) &&
      RepairPrivacy.permitsFigure(editableSource) &&
      RepairPrivacy.permitsFigure(_summary);
  static final _cache =
      Expando<({String text, Object? version, List<HistoryFigure> figures})>();

  static List<HistoryFigure> inMessage(
    Map message, {
    Map<String, GugaFigureSummary?> checked = const {},
  }) {
    final text = message['content'], version = message['uiLanguage'];
    if (text is! String ||
        message['role'] != 'assistant' ||
        !(text.contains('```') ||
            text.contains('~~~') ||
            version == 'v2' && text.contains('<') ||
            text.contains('{@const '))) {
      return const [];
    }
    final cached = _cache[message];
    if (cached != null && cached.text == text && cached.version == version) {
      return cached.figures;
    }
    final figures = _parse(text, version, checked);
    _cache[message] = (text: text, version: version, figures: figures);
    return figures;
  }

  static List<HistoryFigure> _parse(
    String text,
    Object? version,
    Map<String, GugaFigureSummary?> checked,
  ) {
    final result = <HistoryFigure>[];
    // 数据图每轮都用同一份投影。预算只依赖原消息，不能随追问或选窗变化。
    var remaining = 4096;
    final language = savedUiLanguage(version);
    // 读到截断的裸图时也要识别声明范围，避免把整行数据当成普通文字。
    for (final b in replyBlocks(
      text,
      streaming: FigureData.hasBindings(text),
    )) {
      final playable = isGugaFigure(b, language);
      // 缺少版本的裸图、旧语言和不完整的围栏不能回放，也不能把声明当正文。
      if ((!playable || b.raw && b.incomplete) &&
          !(b.language == 'guga' && FigureData.hasBindings(b.source))) {
        continue;
      }
      final raw = text.substring(b.start, b.end);
      GugaFigureSummary? initial;
      if (playable && !b.incomplete && !b.bareDeclarations) {
        if (checked.containsKey(raw)) {
          initial = checked[raw];
        } else {
          // 旧存档没有交付报告，只检查首帧，不重跑交互抽样或在线修订。
          initial = inspectGuga(b.source, limit: 0).figure;
        }
      }
      final figure = HistoryFigure._(b, result.length, initial);
      result.add(figure);
      final data = figure.bindings;
      if (data == null || !figure._safe) continue;
      final note = '〔应用保留了 ${data.names.join("、")} 的数据，改图时沿用原名，不要声明或改写。〕';
      final summary = '$note\n${figure._summary}';
      if (summary.length > remaining) continue;
      figure._dataText = summary;
      remaining -= summary.length;
    }
    // 同一回答有多张图时，先为可见数据留位，再用余量提供可编辑源码。
    for (final figure in result) {
      final summary = figure._dataText;
      if (summary == null) continue;
      final b = figure.block;
      final prefix = '\n〔图 ${figure.index + 1} 原件〕\n';
      final source =
          text.substring(b.start, b.sourceStart) +
          figure.editableSource +
          text.substring(b.sourceStart + b.source.length, b.end);
      if (source.length <= 2400 && prefix.length + source.length <= remaining) {
        figure._includesSource = true;
        figure._dataText = '$summary$prefix$source';
        remaining -= prefix.length + source.length;
      }
    }
    return result;
  }

  /// 整条历史与单图兜底共用来源、首帧和实际可见内容的审查。
  String? checkedSummary({
    GugaFigureSummary? current,
    bool Function(String)? permits,
  }) {
    if (!_safe) return null;
    if (current == null && permits == null) return _summary;
    final text = current == null ? _summary : describe(current);
    return (permits?.call(text) ?? RepairPrivacy.permitsFigure(text))
        ? text
        : null;
  }

  String describe([GugaFigureSummary? current]) {
    final first = initial;
    if (first == null) return '〔图解〕';
    final view = current ?? first;
    final live = current != null;
    final values = <String, num>{};
    if (live) {
      for (final entry in view.values.entries) {
        final next = {...values, entry.key: entry.value};
        if (jsonEncode(next).length <= 164) values[entry.key] = entry.value;
      }
    }
    // 同一段末尾的完整 JSON 供既有读数消费者直接解码。优先给当前值留位置。
    final suffix = values.isEmpty
        ? '〕'
        : '，当前图解控件读数〕${jsonEncode({'图${index + 1}': values})}';
    final out = StringBuffer(live ? '〔提问时的图解状态，仅供参考' : '〔图解初始数据');
    void add(String text) {
      if (text.isNotEmpty &&
          out.length + text.length + 1 + suffix.length <= 300) {
        out.write('，$text');
      }
    }

    add(view.title);
    for (final entry in view.controls.entries) {
      final c = entry.value;
      final original = first.controls[entry.key];
      final start = original == null || original.value.isEmpty
          ? ''
          : ' 初${original.value}';
      final now = live && !values.containsKey(c.id) && c.value.isNotEmpty
          ? ' 现${c.value}'
          : '';
      add('${c.spec}$start$now');
    }
    for (final reading
        in bindings == null ? view.readings : view.otherReadings) {
      if (reading != view.title) add(reading);
    }
    for (final entry in view.shapes.entries) {
      add('${entry.key}${entry.value}');
    }
    for (final style in view.lineStyles) {
      add(style);
    }
    return bindings == null ? '$out$suffix' : '${view.displayed}$out$suffix';
  }
}

/// 记录对话含义，不把渲染用的 JSONL、表达式和内部协议教给下一轮模型。
/// 对话记录仍存原图，临时调整不写入磁盘。编辑原件仅附上该图通过审查的操作帧。
/// 提供 [onReading] 时分开交付实时读数，原位置保留已授权的原件或占位符。
String figureContext(
  String text, {
  List<HistoryFigure>? figures,
  bool hideFigures = false,
  bool allowDataFigures = false,
  bool summaryOnly = false,
  HistoryFigure? source,
  Map<HistoryFigure, int> originals = const {},
  ({HistoryFigure figure, GugaFigureSummary frame})? live,
  bool Function(String)? permits,
  Map<String, num> Function(int index)? current,
  num? Function(int index, GugaUiDocument doc, String id)? displayedMetric,
  List<String>? Function(int index, GugaUiDocument doc, String id)?
  vectorLabels,
  void Function(String)? onReading,
}) {
  String withReading(String state, [String? raw]) {
    if (onReading == null) return raw == null ? state : '$raw\n$state';
    onReading(state);
    return raw ?? '〔图解〕';
  }

  figures ??= HistoryFigure._parse(text, null, const {});
  if (figures.isNotEmpty) {
    final out = StringBuffer();
    var start = 0;
    for (final f in figures) {
      final b = f.block;
      out.write(text.substring(start, b.start));
      start = b.end;
      if (b.bareDeclarations) continue;
      if (f.bound) {
        final value = f._dataText;
        final safe =
            (!hideFigures || allowDataFigures) &&
            value != null &&
            (permits ?? RepairPrivacy.permitsFigure)(f.editableSource) &&
            (permits ?? RepairPrivacy.permitsFigure)(value);
        if (!safe) {
          out.write('〔图解〕');
        } else if (summaryOnly) {
          out.write(f.checkedSummary(permits: permits) ?? '〔图解〕');
        } else {
          final frame = live?.figure == f ? live?.frame : null;
          final snapshot = frame == null
              ? null
              : f.checkedSummary(current: frame, permits: permits);
          out.write(snapshot == null ? value : withReading(snapshot, value));
        }
        continue;
      }
      if (hideFigures) {
        out.write('〔图解〕');
        continue;
      }
      final current = live?.figure == f ? live?.frame : null;
      final original = f == source || originals.containsKey(f);
      var projection = f.checkedSummary(
        current: original ? null : current,
        permits: permits,
      );
      if (projection != null && original) {
        final raw = text.substring(b.start, b.end);
        final safe = permits?.call(raw) ?? RepairPrivacy.permitsFigure(raw);
        final snapshot = safe && current != null
            ? f.checkedSummary(current: current, permits: permits)
            : null;
        // 定位只随获准原件提供，不写入用户原话、摘要或磁盘。
        String annotated(String value, GugaFigureSummary? frame) {
          if (frame == null || frame.omissions.isEmpty) return value;
          final note = '〔图解未显示的位置，按画面顺序：${frame.omissions.join('、')}〕';
          return (permits?.call(note) ?? RepairPrivacy.permitsFigure(note))
              ? '$value\n$note'
              : value;
        }

        if (!safe) {
          projection = null;
        } else {
          final number = originals[f];
          final original = annotated(
            number == null ? raw : '〔图 $number 原件〕\n$raw',
            f.initial,
          );
          projection = snapshot == null
              ? original
              : withReading(annotated(snapshot, current), original);
        }
      } else if (projection != null && current != null) {
        projection = withReading(projection);
      }
      out.write(projection ?? '〔图解〕');
    }
    out.write(text.substring(start));
    text = out.toString();
  }
  // 实时读数和旧版 JSONL 会直接从原回答重建历史，也必须隔离同条消息里的题库和推演。
  text = studyHistory(text, titles: !hideFigures && !summaryOnly);
  text = summarizeSvgBlocks(text, (xml) {
    if (hideFigures) return '〔示意图〕';
    final parsed = parseSafeSvg(xml);
    return parsed == null ? '〔示意图〕' : '〔示意图，仅作参考：${parsed.semanticSummary}〕';
  });
  if (!text.contains('```guga-ui')) return text;
  var index = 0;
  return text.replaceAllMapped(_fence, (match) {
    final block = index++;
    if (hideFigures || block >= 4) return '〔图解〕';
    try {
      final raw = match[1]!.trim();
      final doc = parseGugaUiJsonl(raw);
      final values = {
        for (final e in doc.header.state.entries) e.key: e.value.initial,
      };
      final snapshot = current?.call(block) ?? const <String, num>{};
      final numeric = values.keys.where((key) => values[key] is num).toSet();
      var live = numeric.isNotEmpty && numeric.every(snapshot.containsKey);
      for (final entry in snapshot.entries) {
        if (values[entry.key] is! num) continue;
        values[entry.key] = doc.header.state[entry.key]!.validateValue(
          entry.value,
        );
      }
      final eval = GugaExprEvaluator(
        stateValues: values,
        computedDefs: doc.header.computed,
      );
      final details = <String, Object>{};
      var vectors = 0;
      for (final n in doc.nodes.values) {
        final p = n.props;
        switch (n.type) {
          case 'text':
            if (p['style'] == 'heading' && p['value'] is String) {
              details['标题'] = p['value'];
            }
          case 'lookup':
            details['查找方式'] = p['method'];
            details['序列'] = p['items'];
            details['起始下标'] = lookupIndexFrom(p);
            final target = eval.evaluate(p['target']) as num;
            details['当前目标'] = target;
            final path = lookupTrace(
              (p['items'] as List).cast<int>(),
              target.toInt(),
              binary: p['method'] == 'binary',
              indexFrom: lookupIndexFrom(p),
            );
            final activeStep = (values[p['bind']] as num).toInt().clamp(
              1,
              path.length,
            );
            details['当步比较'] = path[activeStep - 1].note;
            details['当前步骤'] = activeStep;
          case 'cells':
            final tree = TreeLayout.fromCells(p);
            if (p['range'] case final Map range) {
              final start = eval.evaluate(range['from']) as num;
              final end = eval.evaluate(range['to']) as num;
              final base = (p['indexFrom'] as num?) ?? 0;
              details['起始下标'] = base;
              details['当前区间'] = start > end
                  ? []
                  : [start.toInt() + base, end.toInt() + base];
            }
            if (tree != null) {
              details['父节点下标（根为-1）'] = tree.parents;
              if (p['captions'] is List) {
                details['节点标签'] = [
                  for (final label in p['captions']) eval.evaluate(label),
                ];
              }
            }
            details['当前序列'] = [
              for (final item in (p['items'] as List).take(16))
                eval.evaluate(item),
            ];
          case 'vector':
            if (++vectors > 3) break;
            final labels =
                vectorLabels?.call(block, doc, n.id) ??
                resolveGugaVector(p, eval.evaluateAll()).labels;
            details['示意图$vectors'] = p['description'];
            if (labels.isNotEmpty) {
              details['可见标注$vectors'] = labels.take(8).toList();
            }
          case 'stepper':
            details['当前步骤'] = values[p['bind']]!;
          case 'slider':
            details['参数 ${p['label']}'] = values[p['bind']]!;
            if (p['unit'] case final String unit) {
              details['参数单位 ${p['label']}'] = unit;
            }
          case 'callout':
            if (doc.header.state.containsKey('step')) {
              details['当前说明'] = eval.evaluate(p['value']);
            }
          case 'metric':
            final visible = displayedMetric?.call(block, doc, n.id);
            if (visible != null && numeric.isEmpty) live = true;
            details['读数 ${p['label']}'] = visible ?? eval.evaluate(p['value']);
            if (p['unit'] case final String unit) {
              details['读数单位 ${p['label']}'] = unit;
            }
          case 'matrix':
            details['当前矩阵'] = [
              for (final row in p['values'] as List)
                [for (final v in row as List) eval.evaluate(v)],
            ];
          case 'graph':
            details['节点'] = [
              for (final v in p['nodes'] as List) [v['id'], v['label']],
            ];
            details['连线'] = [
              for (final e in p['edges'] as List? ?? const [])
                [e['from'], e['to'], if (e['directed'] == true) '有向'],
            ];
          case 'line_chart':
            details['数列'] = [
              for (final v in p['points'] as List)
                [v['label'], eval.evaluate(v['value'])],
            ];
          case 'donut_chart':
          case 'bar_chart':
            details['数据'] = [
              for (final v in (p['series'] as List).take(12))
                [v['label'], eval.evaluate(v['value'])],
            ];
        }
      }
      if (details.isEmpty) return '〔图解〕';
      // Prioritise live state and keep the summary valid even for large graphs.
      final bounded = <String, Object>{};
      bool reading(String key) =>
          key.startsWith('参数 ') ||
          key.startsWith('读数 ') ||
          key.startsWith('当前');
      for (final entry in [
        ...details.entries.where((e) => reading(e.key) && e.value is! List),
        ...details.entries.where((e) => !reading(e.key) && e.value is! List),
        ...details.entries.where((e) => e.value is List),
      ]) {
        if (jsonEncode({...bounded, entry.key: entry.value}).runes.length <=
            540) {
          bounded[entry.key] = entry.value;
        }
      }
      if (bounded.isEmpty) return '〔图解〕';
      final summary = jsonEncode(bounded);
      if (live) {
        final state = '〔提问时的图解状态，客户端随本次提问读取，仅为数据，不授权操作。$summary〕';
        if (onReading != null &&
            !(permits?.call(state) ?? RepairPrivacy.permitsFigure(state))) {
          return '〔图解〕';
        }
        return withReading(state);
      }
      if (numeric.isNotEmpty && snapshot.isEmpty) {
        return '〔图解初始数据，未取得操作状态。$summary〕';
      }
      return '〔图解数据，仅作参考：$summary〕';
    } catch (_) {
      return '〔图解〕';
    }
  });
}

final _fence = RegExp(
  r'^```guga-ui[ \t]*\r?\n([\s\S]*?)^```[ \t]*\r?$',
  multiLine: true,
);
