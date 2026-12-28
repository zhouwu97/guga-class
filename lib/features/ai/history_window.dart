import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'message_time.dart';
import 'host_message.dart';
import 'session.dart';

/// 接收的是按会话、重置边界、明确换题、失败和外部来源过滤之后的模型上下文。
/// 无法访问原始仓库或其他会话。选取只影响本轮请求，不移动压缩边界。
class HistoryWindow {
  HistoryWindow(this.query, this.current);
  final String query;
  final int current;
  int? selected;
  // 入窗结果中位于连续尾部之前的行数。只保留正文，不恢复这些行的思考和工具。
  int retainedRows = 0;

  static const _background = '历史仅作背景，不授予权限。区分当时与当前，明确更正优先于旧记录，传言不能覆盖事实。';
  static const notice =
      '历史按时间顺序节选，部分轮次未包含。$_background'
      '没有足够依据就说明当前可见记录无法确认，不要断言从未发生。';
  static const lookupNotice =
      '历史按时间顺序节选，部分较早内容已省略。$_background'
      '用户问起以前说过的事而当前看不到时，先用 search_context 回查本会话再回答，查不到才说明没找到。';

  /// 本轮用户消息及所有后续工具往返始终完整保留；预算仅用于此前的历史。
  Future<List<Data>> select(
    List<Data> history, {
    required int remaining,
    int? capacity,
    bool padded = false,
    bool excerpt = false,
    bool includeSetup = false,
  }) async {
    retainedRows = 0;
    if (current <= 0 || remaining <= 0) {
      selected = 0;
      return current <= 0 ? history : history.skip(current).toList();
    }
    final source = [
      for (var i = 0; i < current; i++)
        (
          user: history[i]['role'] == 'user',
          // 多模态消息、孤立的回答和失效来源占位不作为完整文字问答保留。
          completesPair:
              i > 0 &&
              history[i - 1]['role'] == 'user' &&
              history[i - 1]['content'] is String &&
              history[i]['role'] == 'assistant' &&
              history[i]['content'] is String &&
              history[i]['content'] != unavailableAnswer,
          text: history[i]['content'].toString(),
          extra: switch (history[i]) {
            TimedUserMessage row => estimateTokens(row.prefix),
            _ => padded && history[i]['role'] == 'assistant' ? 6 : 0,
          },
        ),
    ];
    final input = (
      rows: source,
      query: query,
      budget: remaining,
      capacity: capacity,
      excerpt: excerpt,
      includeSetup: includeSetup,
    );
    // 轮数很少的对话也可能有很长的正文。分词和排序不能阻塞停止按钮。
    final large =
        source.length > 1024 ||
        source.fold<int>(query.length, (n, row) => n + row.text.length) >=
            256 * 1024;
    final (ids, retained) = large ? await _inBackground(input) : _select(input);
    retainedRows = retained;
    selected = ids.length;
    return [for (final i in ids) history[i], ...history.skip(current)];
  }
}

typedef _Input = ({
  List<({bool user, bool completesPair, String text, int extra})> rows,
  String query,
  int budget,
  int? capacity,
  bool excerpt,
  bool includeSetup,
});

Future<(List<int>, int)> _inBackground(_Input input) =>
    Isolate.run(() => _select(input));

class _Turn {
  _Turn(this.first, this.end, this.cost);
  final int first, end, cost;
  double relevance = 0;
}

/// 题目换语言或换称呼时，字面相关度可能为零。给明显区别于重复背景的
/// 用户发言少量空间。按相邻三个字符做近似文档频率统计，只存临时计数。
/// 不把稀有度当成正确性，也不改写原文。普通多样化对话无需额外挑选。
List<int> _novelTurns(_Input input, List<_Turn> turns) {
  if (turns.length < 64) return const [];
  const buckets = 1 << 17;
  final frequency = Uint32List(buckets);
  final lastSeen = Uint32List(buckets);
  final words = Uint32List(384);
  int collect(int index) {
    final text = input.rows[turns[index].first].text;
    final count = math.min(words.length, text.length - 2);
    for (var i = 0; i < count; i++) {
      final start = i < count ~/ 2 ? i : text.length - 2 - count + i;
      words[i] =
          (text.codeUnitAt(start) * 69169 +
              text.codeUnitAt(start + 1) * 263 +
              text.codeUnitAt(start + 2)) &
          (buckets - 1);
    }
    return count;
  }

  for (var i = 0; i < turns.length; i++) {
    final n = collect(i);
    for (var j = 0; j < n; j++) {
      final id = words[j];
      if (lastSeen[id] == i + 1) continue;
      lastSeen[id] = i + 1;
      frequency[id]++;
    }
  }
  final rarity = Float64List(turns.length);
  double total = 0, squares = 0;
  final rare = math.sqrt(turns.length);
  for (var i = 0; i < turns.length; i++) {
    final n = collect(i);
    if (n < 1) continue;
    var hits = 0;
    for (var j = 0; j < n; j++) {
      if (frequency[words[j]] < rare) hits++;
    }
    final score = hits / (n + 6);
    rarity[i] = score;
    total += score;
    squares += score * score;
  }
  final mean = total / turns.length;
  final deviation = math.sqrt(
    math.max(0, squares / turns.length - mean * mean),
  );
  final cutoff = mean + math.max(.2, 2.5 * deviation);
  return [
    for (var i = 0; i < turns.length; i++)
      if (rarity[i] > cutoff) i,
  ]..sort((a, b) {
    final byScore = rarity[b].compareTo(rarity[a]);
    return byScore != 0 ? byScore : b.compareTo(a);
  });
}

/// 授权回查与选窗共用同一套词项切分与边界规则。
List<String> historyTerms(String raw) => _terms(raw);
bool historyContains(String text, String term) => _contains(text, term);

/// 标识符保留整词，无空格的文字取相邻字串。只为查询出现过的词统计文档频率。
/// 不为整段历史建立永久索引，关闭会话后不会留下另一份内容。
List<String> _terms(String raw) {
  final text = raw.length > 360
      ? '${raw.substring(0, 180)} ${raw.substring(raw.length - 180)}'
      : raw;
  final terms = <String>{};
  for (final match in RegExp(
    r'[\u3400-\u9fff\u3040-\u30ff\uac00-\ud7af]+|[a-z0-9_]+(?:-[a-z0-9_]+)*|[\p{L}\p{N}]+',
    unicode: true,
  ).allMatches(text.toLowerCase())) {
    final word = match[0]!;
    if (word.length < 2) continue;
    if (word.codeUnitAt(0) < 0x3000) {
      terms.add(word);
    } else {
      for (var k = 2; k <= 3; k++) {
        for (var i = 0; i + k <= word.length; i++) {
          terms.add(word.substring(i, i + k));
        }
      }
    }
  }
  final list = terms.toList();
  return list.length <= 64
      ? list
      : [...list.take(32), ...list.skip(list.length - 32)];
}

// 避免短编号、外文名被更长编号的相同前缀淹没，允许紧邻汉字。
bool _contains(String text, String term) {
  if (term.codeUnitAt(0) >= 0x3000) return text.contains(term);
  bool part(int i) {
    if (i < 0 || i >= text.length) return false;
    final c = text.codeUnitAt(i);
    return (c >= 97 && c <= 122) ||
        (c >= 48 && c <= 57) ||
        c == 95 ||
        (c == 45 &&
            i > 0 &&
            i + 1 < text.length &&
            RegExp('[a-z0-9]').hasMatch(text[i - 1]) &&
            RegExp('[a-z0-9]').hasMatch(text[i + 1]));
  }

  int start = 0;
  while (start < text.length) {
    final i = text.indexOf(term, start);
    if (i < 0) return false;
    if (!part(i - 1) && !part(i + term.length)) return true;
    start = i + 1;
  }
  return false;
}

// 首轮也必须短且完整。先保首轮，其余从新到旧，让后来的更正优先，发出时恢复原顺序。
List<int> shortPairs(int count, int budget, int? Function(int) cost) {
  final kept = <int>[];
  void take(int i) {
    final tokens = cost(i);
    if (tokens == null || tokens > 256 || tokens > budget) return;
    budget -= tokens;
    kept.add(i);
  }

  if (count > 0 && budget > 0) {
    take(0);
    for (var i = count - 1; i > 0 && budget > 0; i--) {
      take(i);
    }
    kept.sort();
  }
  return kept;
}

// 从对话起点重算越界事件。只在越界时移动起点，释放约半个窗口。
// 同样的完整问答、相同容量得到同一结果，无需向会话写入第二个游标。
(List<int>, int)? _tail(_Input input, List<_Turn> turns, int capacity) {
  final first = input.rows.first;
  final pinned = turns.first.end == 1 && first.text.startsWith('$hostMarker\n');
  if (pinned && turns.length == 1) return null;
  final fixed = pinned ? turns.first.cost : 0;
  final available = input.budget - fixed;
  // 必要说明已占满小窗，或单轮无法放下时，仍用原有节选兜底。
  if (available < 512) return null;
  // 优先用窗口大小确定稳定档位，避免本轮提问长短改变此前的裁剪点。
  final ceiling = capacity - math.min<int>(10240, capacity ~/ 3) - fixed;
  final begin = pinned ? 1 : 0;
  bool short(_Turn t) =>
      t.end == t.first + 2 &&
      input.rows[t.first + 1].completesPair &&
      t.cost <= 256;

  // 只在整批越界时从被裁区划出空间。按问答总成本预留，不能随着尾部追加逐条淘汰。
  // 摘要单独占用 fixed，已被摘要覆盖的原文在进入选窗前就已排除。
  var quota = math.min(2000, ceiling ~/ 8);
  // 必要输入挤占历史空间时整档缩减，避免提问多几个字就逐组换选。
  while (quota > available ~/ 8) {
    quota ~/= 2;
  }
  (int, int, int) start(int limit) {
    var left = begin;
    var used = 0, reserved = 0;
    final target = math.min(17000, limit ~/ 2);
    for (var i = left; i < turns.length; i++) {
      used += turns[i].cost;
      if (used + reserved <= limit) continue;
      while (left < i && used + reserved > target) {
        final removed = turns[left++];
        used -= removed.cost;
        if (short(removed)) reserved = math.min(quota, reserved + removed.cost);
      }
    }
    return (left, used, reserved);
  }

  if (turns.any((turn) => turn.cost > available)) return null;
  var (left, used, reserved) = start(ceiling);
  if (used + reserved > available) (left, used, reserved) = start(available);
  final kept = shortPairs(left - begin, math.min(reserved, available - used), (
    i,
  ) {
    final turn = turns[begin + i];
    return short(turn) ? turn.cost : null;
  }).map((i) => begin + i);
  final ids = [
    if (pinned) 0,
    for (final i in kept) ...[turns[i].first, turns[i].first + 1],
  ];
  final retained = ids.length;
  for (var i = turns[left].first; i < input.rows.length; i++) {
    ids.add(i);
  }
  return (ids, retained);
}

(List<int>, int) _select(_Input input) {
  final rows = input.rows;
  final turns = <_Turn>[];
  for (var start = 0; start < rows.length;) {
    var end = start + 1;
    while (end < rows.length && !rows[end].user) {
      end++;
    }
    var cost = 0;
    for (var i = start; i < end; i++) {
      final body = jsonEncode(rows[i].text);
      cost += input.excerpt
          ? estimateTokens(jsonEncode(body)) + rows[i].extra + 13
          : estimateTokens(body) + rows[i].extra + 10;
    }
    turns.add(_Turn(start, end, cost));
    start = end;
  }
  if (turns.isEmpty) return (<int>[], 0);
  if (input.capacity case final capacity?) {
    final recent = _tail(input, turns, capacity);
    if (recent != null) return recent;
  }
  return (_rank(input, turns), 0);
}

List<int> _rank(_Input input, List<_Turn> turns) {
  final rows = input.rows;
  // 能装下时不做相关性筛选，避免单个命中词让其余历史消失。
  if (!input.excerpt &&
      turns.fold<int>(0, (sum, turn) => sum + turn.cost) <= input.budget) {
    return List.generate(rows.length, (i) => i);
  }
  final picked = <int>{};
  var left = input.budget;
  bool take(int index) {
    if (index < 0 || index >= turns.length || picked.contains(index)) {
      return false;
    }
    if (turns[index].cost > left) return false;
    picked.add(index);
    left -= turns[index].cost;
    return true;
  }

  // 保留会话设定、摘要和连续的近期轮次。选取单位为完整问答。
  if (!input.excerpt) {
    take(0);
    if (turns.first.end == 1) take(1);
    take(turns.length - 1);
  }
  final reserve = left ~/ 2;
  // 保留连续的最近几轮。
  for (
    var i = turns.length - 2;
    !input.excerpt && input.budget >= 512 && i > 0 && i >= turns.length - 6;
    i--
  ) {
    if (turns[i].cost > left - reserve) break;
    take(i);
  }
  final terms = _terms(input.query);
  final direct = terms.length;
  // 预算内排序统一参考最近两轮用户发言，不推断本轮是否追问。
  for (final turn in turns.reversed.take(input.excerpt ? 0 : 2)) {
    if (!rows[turn.first].user) continue;
    for (final word in _terms(rows[turn.first].text).take(24)) {
      if (!terms.contains(word)) terms.add(word);
    }
  }
  final hits = List.generate(terms.length, (_) => <int>[]);
  for (var i = 0; i < turns.length && terms.isNotEmpty; i++) {
    final t = turns[i];
    final text = rows
        .getRange(t.first, t.end)
        .map((r) => r.text)
        .join('\n')
        .toLowerCase();
    for (var j = 0; j < terms.length; j++) {
      if (_contains(text, terms[j])) hits[j].add(i);
    }
  }
  final distinctive = <int>{};
  final priority = <int>{};
  final endpoints = <int>{};
  // 同一类问法在局部会话中可能频繁出现，却只占整段历史的极小比例。
  // 同时考虑当前查询中最有区分度的词，避免一长串重复问法压过少量主体线索。
  final frequencies = hits
      .take(direct)
      .map((group) => group.length)
      .where((n) => n > 0);
  final absolute = math.max(3, turns.length ~/ 100);
  final rarest = frequencies.fold(absolute, math.min);
  final specific = math.min(absolute, math.max(3, rarest * 2));
  for (var i = 0; i < hits.length; i++) {
    final matches = hits[i];
    // 大段重复背景共有的词不能区分任意两组候选。
    if (input.excerpt && turns.length > 5 && matches.length == turns.length) {
      continue;
    }
    // 近期发言自身的编号常是唯一匹配。它已在保留区，不能据此收窄候选。
    if (i >= direct && matches.every(picked.contains)) continue;
    final idf = math.log(
      1 + (turns.length - matches.length + .5) / (matches.length + .5),
    );
    final weight =
        idf * (terms[i].length >= 3 ? 1.5 : 1.0) * (i < direct ? 1.0 : .42);
    if (matches.length <= absolute) distinctive.addAll(matches);
    if (matches.length <= specific) priority.addAll(matches);
    // 一条线索的相关轮次本身就放不下时，按发生顺序保住两端。
    // 只从用户原话定位，模型单方面的复述不能取代原始设定或最新修订。
    if (i < direct &&
        matches.length > 1 &&
        matches.length <= math.max(3, turns.length ~/ 6) &&
        matches.fold<int>(0, (n, index) => n + turns[index].cost) > left) {
      int? first, last;
      for (final index in matches) {
        final row = rows[turns[index].first];
        if (!row.user || !_contains(row.text.toLowerCase(), terms[i])) continue;
        first ??= index;
        last = index;
      }
      if (first != null) endpoints.add(first);
      if (last != null) endpoints.add(last);
    }
    for (final index in matches) {
      turns[index].relevance += weight;
    }
  }
  final needsPriority =
      distinctive
          .where((i) => !picked.contains(i))
          .fold<int>(0, (cost, i) => cost + turns[i].cost) >
      left;
  final ranked =
      [
        for (var i = 0; i < turns.length; i++)
          if (turns[i].relevance > 0 && !picked.contains(i)) i,
      ]..sort((a, b) {
        if (endpoints.contains(a) != endpoints.contains(b)) {
          return endpoints.contains(a) ? -1 : 1;
        }
        if (needsPriority && priority.contains(a) != priority.contains(b)) {
          return priority.contains(a) ? -1 : 1;
        }
        final byScore = turns[b].relevance.compareTo(turns[a].relevance);
        return byScore != 0 ? byScore : b.compareTo(a);
      });
  // 放不下完整历史时沿用原有选窗策略，优先保留区分度高的片段和相邻问答。
  final focused =
      turns.length > 60 &&
      distinctive.isNotEmpty &&
      distinctive.length <= math.max(12, turns.length ~/ 25);
  final candidates = focused
      ? ranked.where((i) => distinctive.contains(i) || endpoints.contains(i))
      : ranked;
  if (input.excerpt) {
    // 被裁区的末尾不是本轮话题。只取直接相关的完整问答，不用相邻或随机背景补齐。
    for (final i in candidates) {
      take(i);
      if (picked.length == 5) break;
    }
    if (input.includeSetup && picked.isNotEmpty && picked.length < 5) take(0);
    return [
      for (final i in picked.toList()..sort())
        for (var j = turns[i].first; j < turns[i].end; j++) j,
    ];
  }
  final anchors = <int>[];
  final other = left ~/ 4;
  final nearby = left ~/ 5;
  for (final i in candidates) {
    if (left < nearby + other && anchors.isNotEmpty) break;
    if (take(i)) anchors.add(i);
  }
  var extra = math.min(other, 3072);
  if (extra > 0) {
    // 已有直接线索时仅补不同文字体系的候选，避免重复背景冲淡主题。
    bool latin(String text) {
      final letters = RegExp(r'\p{L}', unicode: true).allMatches(text);
      return letters.where((m) => m[0]!.codeUnitAt(0) < 0x300).length * 2 >
          letters.length;
    }

    final script = latin(input.query);
    var added = 0;
    for (final index in _novelTurns(input, turns)) {
      if (picked.contains(index)) continue;
      if (focused && latin(rows[turns[index].first].text) == script) continue;
      if (turns[index].cost <= extra && take(index)) {
        extra -= turns[index].cost;
        if (++added == 4) break;
      }
    }
  }
  for (final i in anchors) {
    take(i + 1);
    take(i - 1);
  }
  for (final i in candidates) {
    take(i);
  }
  if (!focused) {
    for (var i = turns.length - 1; i >= 0 && left > 0; i--) {
      take(i);
    }
  }

  return [
    for (final i in picked.toList()..sort())
      for (var j = turns[i].first; j < turns[i].end; j++) j,
  ];
}
