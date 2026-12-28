import 'dart:math' as math;

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../workspaces/workspace.dart' show calendarDate, schoolToday;
import 'generative_ui/figure_context.dart';
import 'history_window.dart' show historyContains, historyTerms;
import 'generative_ui/lang/reply_blocks.dart';
import 'memory/memory_filter.dart';
import 'research.dart' show SearchPrivacy;
import 'security/repair_privacy.dart';
import 'session.dart';
import 'study/course.dart' show traceSummary;

/// 授权后只查本轮问题之前的原始问答，不查摘要、选窗副本或其他会话。
Data lookupHistory(
  ChatSession session,
  String basis, {
  required int? sceneStart,
  bool figure = false,
  DateTime? spokenAt,
  Set<String> credentials = const {},
  SearchPrivacy? privacy,
  void Function(bool Function())? onSource,
}) {
  const missing = {'status': '未找到'};
  final key = basis.toLowerCase().trim();
  final rows = session.messages;
  final end = rows.length - 1;
  if (key.length < 2 ||
      key.length > 80 ||
      end < 2 ||
      rows.last['role'] != 'user') {
    return missing;
  }
  int lowerBound() {
    final scene = session.legacySceneFrom(end: end, forRecall: true);
    return math.max(session.accessFrom, math.max(sceneStart ?? 0, scene ?? 0));
  }

  final from = lowerBound();
  final current = rows[end], question = current['content'];
  onSource?.call(
    () =>
        identical(session.messages.elementAtOrNull(end), current) &&
        current['role'] == 'user' &&
        current['content'] == question &&
        !ChatSession.privateInput(current) &&
        lowerBound() == from,
  );
  final protected = SearchPrivacy();
  for (var i = from; i < end; i++) {
    final row = rows[i];
    if (ChatSession.privateInput(row) && row['content'] is String) {
      protected.protectText(row['content']);
    }
  }
  bool safe(String text) =>
      (privacy?.permits(text) ?? true) &&
      RepairPrivacy.permitsFigure(
        text,
        credentials: credentials,
        protected: protected,
      );
  final today = schoolToday(spokenAt);
  final range = _dates(key, today);
  // 图解回查的引文可能只截取了图名。原话中的日期只能进一步收窄范围。
  final candidates = <_Hit>[];
  final texts = <String>[];
  final checks = <bool Function()>[];
  for (
    var i = end - 2;
    i >= from && i >= end - 2 - _rowLimit && candidates.length < _scanLimit;
    i--
  ) {
    if (!session.canRecallPair(i)) continue;
    final q = rows[i], a = rows[i + 1];
    final user = q['content'] as String, answer = a['content'] as String;
    if (containsForbiddenMemory(user) ||
        user.contains('```') ||
        user.contains('~~~') ||
        !safe(user) ||
        !safe(answer)) {
      continue;
    }
    final stamp = q['sentAt'], run = a['runId'], language = a['uiLanguage'];
    final date = historyDate(stamp);
    if (!withinDates(date, range)) {
      continue;
    }
    final prose = historyProse(answer);
    final text = '${user.toLowerCase()}\n${prose.join('\n').toLowerCase()}';
    bool current() =>
        identical(session.messages.elementAtOrNull(i), q) &&
        identical(session.messages.elementAtOrNull(i + 1), a) &&
        q['content'] == user &&
        a['content'] == answer &&
        q['sentAt'] == stamp &&
        a['runId'] == run &&
        a['uiLanguage'] == language &&
        session.canRecallPair(i);
    if (figure) {
      for (final f in HistoryFigure.inMessage(a)) {
        if (f.bound) continue;
        final title = f.initial?.title ?? '';
        if (f.checkedSummary(permits: safe) == null ||
            !safe(f.block.source) ||
            !safe(title)) {
          continue;
        }
        candidates.add(_Hit(user, prose, date, answer, f));
        texts.add('${title.toLowerCase()}\n$text');
        checks.add(current);
      }
    } else {
      candidates.add(_Hit(user, prose, date, answer));
      texts.add(text);
      checks.add(current);
    }
  }
  var ranked = rankLookup(
    texts,
    range == null ? historyTerms(key) : null,
    key: key,
  );
  // 用户只说“之前那张图”时，范围内唯一的合格图解就是所指对象。
  // 有多张时不能替用户挑，只列最近的目录。
  if (figure && ranked.order.isEmpty && candidates.isNotEmpty) {
    ranked = (
      order: [for (var i = 0; i < candidates.length; i++) i],
      unique: candidates.length == 1,
      weak: true,
      matched: [for (final _ in candidates) const <String>[]],
    );
  }
  if (ranked.order.isEmpty) return missing;
  final shown = ranked.unique
      ? ranked.order.take(1).toList()
      : ranked.order.take(3).toList();
  for (final i in shown) {
    onSource?.call(checks[i]);
  }
  final hits = [for (final i in shown) candidates[i]];
  if (!ranked.unique) {
    return {
      'status': '多项匹配，请用户明确目标',
      'candidates': [
        for (final (i, hit) in hits.indexed)
          {
            'date': hit.date == null ? null : calendarDate(hit.date!),
            'label': hit.label(i + 1),
          },
      ],
    };
  }
  final hit = hits.single;
  final terms = ranked.matched[shown.single];
  // 只靠偶然片段或“范围内仅此一张”定位时，可能不是用户所指，交给模型核对。
  final weak = ranked.weak;
  final f = hit.figure;
  final result = f != null
      ? <String, Object?>{'source': f.block.source, 'language': 'guga'}
      : hit.excerpts(terms);
  if (weak) result['match'] = '弱匹配，可能不是用户所指，核对内容后再用';
  return result;
}

typedef HistoryDates = ({DateTime start, DateTime end});

bool withinDates(DateTime? date, HistoryDates? range) =>
    range == null ||
    date != null && !date.isBefore(range.start) && date.isBefore(range.end);

HistoryDates? _dates(String key, DateTime today) {
  DateTime offset(int days) =>
      DateTime(today.year, today.month, today.day + days);
  final monday = 1 - today.weekday;
  switch (key) {
    case '上周' || '上星期' || 'last week':
      return (start: offset(monday - 7), end: offset(monday));
    case '本周' || '这周' || 'this week':
      return (start: offset(monday), end: offset(monday + 7));
    case '昨天' || 'yesterday':
      return (start: offset(-1), end: today);
    case '今天' || 'today':
      return (start: today, end: offset(1));
  }
  final day = DateTime.tryParse(key);
  if (day == null || calendarDate(day) != key) return null;
  return (start: day, end: DateTime(day.year, day.month, day.day + 1));
}

DateTime? historyDate(Object? stamp) {
  if (stamp is! int || stamp <= 0 || stamp >= 253402214400000) return null;
  return schoolToday(DateTime.fromMillisecondsSinceEpoch(stamp));
}

// 正文回查不能借围栏或裸图带出源代码、卡片或内部协议。
List<String> historyProse(String body) {
  final parts = <String>[];
  void append(String value) {
    if (value.trim().isNotEmpty) parts.add(value);
  }

  var cursor = 0;
  for (final b in replyBlocks(body)) {
    append(body.substring(cursor, b.start));
    if (b.language == 'trace') append(traceSummary(b));
    cursor = b.end;
  }
  append(body.substring(cursor));
  return parts;
}

const _scanLimit = 200, _rowLimit = 4000;

/// 回查定位分三层，越往后证据越弱：
/// 1. [key] 原样只出现在一个候选里 → 唯一。
/// 2. 只看不是人人都有的词项（区分项）计分，每项记 ln(1 + 候选数/出现数)。最高者的区分分
///    至少是第二名两倍，且证据扎实（至少两个区分项，或一个三字以上中文片段、外文词或数字）→ 唯一。
/// 3. 只有一个候选命中任何词项 → 唯一但标为弱匹配，交给模型核对。
/// 其余情况只给目录。按日期查找时（[terms] 为 null）范围内候选同等对待。
/// 候选按从新到旧传入，同分时较新的在前。
@visibleForTesting
({List<int> order, bool unique, bool weak, List<List<String>> matched})
rankLookup(List<String> texts, List<String>? terms, {String? key}) {
  final n = texts.length;
  if (n == 0) {
    return (order: const [], unique: false, weak: false, matched: const []);
  }
  if (terms == null) {
    return (
      order: [for (var i = 0; i < n; i++) i],
      unique: n == 1,
      weak: false,
      matched: [for (var i = 0; i < n; i++) <String>[]],
    );
  }
  if (key != null && key.length >= 2) {
    final exact = [
      for (var i = 0; i < n; i++)
        if (texts[i].contains(key)) i,
    ];
    if (exact.length == 1) {
      final i = exact.single;
      final matched = [for (var i = 0; i < n; i++) <String>[]];
      matched[i].addAll(terms.where((t) => historyContains(texts[i], t)));
      if (matched[i].isEmpty) matched[i].add(key);
      return (order: exact, unique: true, weak: false, matched: matched);
    }
  }
  final (:order, :matched, :df, :distinct) = scoreLookupTerms(texts, terms);
  if (order.isEmpty) {
    return (order: order, unique: false, weak: false, matched: matched);
  }
  final best = order.first;
  bool solid(int i) {
    final own = matched[i].where((t) => df[t]! < n).toList();
    return own.length >= 2 ||
        own.any((t) => t.length >= 3 || t.codeUnitAt(0) < 0x3000);
  }

  final second = order.length > 1 ? distinct[order[1]] : 0.0;
  if (distinct[best] > 0 && distinct[best] >= 2 * second && solid(best)) {
    return (order: order, unique: true, weak: false, matched: matched);
  }
  if (order.length == 1) {
    return (order: order, unique: true, weak: true, matched: matched);
  }
  return (order: order, unique: false, weak: false, matched: matched);
}

/// 回查和本机工具目录共用词项打分，只返回有命中的下标，同分保持输入顺序。
({
  List<int> order,
  List<List<String>> matched,
  Map<String, int> df,
  List<double> distinct,
})
scoreLookupTerms(List<String> texts, List<String> terms) {
  final n = texts.length;
  final matched = [for (var i = 0; i < n; i++) <String>[]];
  final df = <String, int>{};
  for (final t in terms) {
    for (var i = 0; i < n; i++) {
      if (historyContains(texts[i], t)) {
        matched[i].add(t);
        df[t] = (df[t] ?? 0) + 1;
      }
    }
  }
  final total = List.filled(n, 0.0), distinct = List.filled(n, 0.0);
  for (var i = 0; i < n; i++) {
    for (final t in matched[i]) {
      final w = math.log(1 + n / df[t]!);
      total[i] += w;
      if (df[t]! < n) distinct[i] += w;
    }
  }
  final order =
      [
        for (var i = 0; i < n; i++)
          if (total[i] > 0) i,
      ]..sort((a, b) {
        final c = distinct[b].compareTo(distinct[a]);
        if (c != 0) return c;
        final d = total[b].compareTo(total[a]);
        return d != 0 ? d : a.compareTo(b);
      });
  return (order: order, matched: matched, df: df, distinct: distinct);
}

class _Hit {
  const _Hit(this.user, this.prose, this.date, this.answer, [this.figure]);
  final String user;
  final String answer;
  final List<String> prose;
  final DateTime? date;
  final HistoryFigure? figure;

  // 目录标签让用户能分辨候选：图解用标题，问答用当时的提问开头。
  // 两者都已通过回查过滤；含控制字符或为空时退回编号。
  String label(int number) {
    final raw = figure == null
        ? user.replaceAll(RegExp(r'\s+'), ' ').trim()
        : figure?.initial?.title.trim() ?? '';
    if (raw.isEmpty ||
        RegExp(
          r'[\x00-\x1f\x7f\u200b-\u200f\u202a-\u202e\u2066-\u2069]',
        ).hasMatch(raw)) {
      return figure == null ? '问答 $number' : '图解 $number';
    }
    return String.fromCharCodes(raw.runes.take(24));
  }

  Data excerpts(List<String> terms) {
    final segments = <String>[];
    // 先定位命中最长词项的正文块，避免早先的长段或代码示例挤掉实际依据。
    final ordered = [...terms]..sort((a, b) => b.length.compareTo(a.length));
    int at(String part) {
      final lower = part.toLowerCase();
      for (final t in ordered) {
        final i = lower.indexOf(t);
        if (i >= 0) return i;
      }
      return -1;
    }

    final match = prose.indexWhere((p) => at(p) >= 0);
    var truncated = prose.length != 1 || prose.first != answer;
    for (final part in prose.skip(math.max(0, match))) {
      final offset = at(part);
      var start = math.max(0, math.min(offset - 900, part.length - 1800));
      if (start > 0) {
        truncated = true;
        if (_lowSurrogate(part, start)) start++;
      }
      while (start < part.length && segments.length < 3) {
        var stop = math.min(start + 600, part.length);
        if (stop < part.length && _lowSurrogate(part, stop)) stop--;
        segments.add(part.substring(start, stop));
        start = stop;
      }
      if (start < part.length) truncated = true;
    }
    return {
      'priorUserStatements': [user],
      'assistantSegments': segments,
      'truncated': truncated,
    };
  }

  bool _lowSurrogate(String text, int at) =>
      (text.codeUnitAt(at) & 0xfc00) == 0xdc00;
}
