import 'dart:convert';

import '../answer.dart' show fences;
import 'memory_model.dart';

const _maxProtocolPayloadBytes = 32 * 1024;
const _maxDraftsPerReply = 16;
const _maxTextLength = 240;
const _maxShortFieldLength = 80;
const _maxJsonDepth = 6;

bool _isMemoryJsonBlock(String body) {
  final trimmed = body.trim();
  if (!trimmed.startsWith('{')) return false;
  return RegExp(r'"(?:memory|memory_candidates)"\s*:').hasMatch(trimmed);
}

bool _exceedsDepth(Object? value, int depth) {
  if (depth > _maxJsonDepth) return true;
  if (value is List) {
    if (value.length > _maxDraftsPerReply * 2) return true;
    for (final e in value) {
      if (_exceedsDepth(e, depth + 1)) return true;
    }
  } else if (value is Map) {
    if (value.length > 32) return true;
    for (final e in value.values) {
      if (_exceedsDepth(e, depth + 1)) return true;
    }
  }
  return false;
}

String? _readShortString(Map item, String key) {
  final raw = item[key];
  if (raw == null) return null;
  if (raw is! String) return null;
  final s = raw.trim();
  if (s.isEmpty || s.length > _maxShortFieldLength) return null;
  return s;
}

class MemoryProtocolParseResult {
  const MemoryProtocolParseResult({
    required this.manual,
    required this.auto,
    this.droppedCount = 0,
  });

  final List<MemoryDraft> manual;
  final List<MemoryDraft> auto;
  final int droppedCount;
}

({List<MemoryDraft> items, int dropped}) _parseList(
  Object? raw,
  MemorySource source, {
  String? workspaceId,
}) {
  if (raw is! List && raw is! Map) {
    return (items: const [], dropped: 1);
  }
  final list = raw is List ? raw : [raw];
  final out = <MemoryDraft>[];
  var dropped = 0;

  for (final item in list) {
    if (out.length >= _maxDraftsPerReply) {
      dropped++;
      continue;
    }
    if (item is! Map) {
      dropped++;
      continue;
    }
    // 拒绝未知操作字段（防止模型借 JSON 协议注入非法 op）
    if (item.containsKey('op')) {
      final op = item['op'];
      if (op is! String || !const {'add', 'replace', 'update'}.contains(op)) {
        dropped++;
        continue;
      }
    }
    final rawText = item['text'];
    if (rawText is! String) {
      dropped++;
      continue;
    }
    final text = rawText.trim();
    if (text.isEmpty || text.length > _maxTextLength) {
      dropped++;
      continue;
    }

    // 严格校验 category，拒绝非法未知类别（单条局部降级，不影响其他合法条目）
    final rawCat = item['category'];
    final MemoryCategory? category;
    if (rawCat == null) {
      category = MemoryCategory.preference;
    } else if (rawCat is String) {
      category = MemoryCategory.byName(rawCat);
    } else {
      category = null;
    }
    if (category == null) {
      dropped++;
      continue;
    }

    // 校验可选 type
    MemoryType? type;
    if (item['type'] != null) {
      if (item['type'] is! String) {
        dropped++;
        continue;
      }
      type = MemoryType.byName(item['type'] as String);
      if (type == null) {
        dropped++;
        continue;
      }
    }

    // 校验可选 scope
    var scope = MemoryScope.global;
    if (item['scope'] != null) {
      if (item['scope'] is! String) {
        dropped++;
        continue;
      }
      final parsedScope = MemoryScope.byName(item['scope'] as String);
      if (parsedScope == null) {
        dropped++;
        continue;
      }
      scope = parsedScope;
    }

    // 校验可选 days
    int? days;
    if (item['days'] != null) {
      final rawDays = item['days'];
      if (rawDays is int) {
        days = rawDays;
      } else if (rawDays is num &&
          rawDays.isFinite &&
          rawDays == rawDays.truncate()) {
        days = rawDays.toInt();
      } else if (rawDays is String) {
        days = int.tryParse(rawDays.trim());
      } else {
        dropped++;
        continue;
      }
      if (days == null || days < 1 || days > 365) {
        dropped++;
        continue;
      }
    }

    // 校验可选 confidence
    double? confidence;
    if (item['confidence'] != null) {
      final rawConf = item['confidence'];
      if (rawConf is! num || !rawConf.isFinite || rawConf < 0 || rawConf > 1) {
        dropped++;
        continue;
      }
      confidence = rawConf.toDouble();
    }

    out.add(
      MemoryDraft(
        category: category,
        type: type,
        path: _readShortString(item, 'path'),
        scope: scope,
        workspaceId: scope == MemoryScope.workspace ? workspaceId : null,
        text: text,
        subject: _readShortString(item, 'subject'),
        semanticKey: _readShortString(item, 'key'),
        semanticValue: _readShortString(item, 'value'),
        qualifier: _readShortString(item, 'qualifier'),
        confidence: confidence,
        source: source,
        days: days,
        replaces: _readShortString(item, 'replaces'),
        reason: _readShortString(item, 'reason'),
      ),
    );
  }
  return (items: out, dropped: dropped);
}

/// 解析回复里的手动 `memory` 提案与（当 [allowAuto] 为真时的）自动 `memory_candidates`。
/// 逐字段严格校验类型、长度与嵌套深度；单条错误局部降级，绝不让整条回答失败。
({List<MemoryDraft> manual, List<MemoryDraft> auto}) parseMemoryPayloads(
  String text, {
  required bool allowAuto,
  String? workspaceId,
}) {
  final res = parseMemoryPayloadsDetailed(
    text,
    allowAuto: allowAuto,
    workspaceId: workspaceId,
  );
  return (manual: res.manual, auto: res.auto);
}

MemoryProtocolParseResult parseMemoryPayloadsDetailed(
  String text, {
  required bool allowAuto,
  String? workspaceId,
}) {
  final manual = <MemoryDraft>[];
  final auto = <MemoryDraft>[];
  var dropped = 0;

  final candidates = <String>[
    for (final m in fences.allMatches(text))
      if (['json', ''].contains(m[1]!.trim().toLowerCase())) m[2]!.trim(),
    if (_isMemoryJsonBlock(text)) text.trim(),
  ];
  for (final block in candidates) {
    if (!_isMemoryJsonBlock(block)) continue;
    if (utf8.encode(block).length > _maxProtocolPayloadBytes) {
      dropped++;
      continue;
    }
    try {
      final data = jsonDecode(block);
      if (data is! Map || _exceedsDepth(data, 0)) {
        dropped++;
        continue;
      }
      if (data.containsKey('memory')) {
        final parsed = _parseList(
          data['memory'],
          MemorySource.manual,
          workspaceId: workspaceId,
        );
        manual.addAll(parsed.items);
        dropped += parsed.dropped;
      }
      if (allowAuto && data.containsKey('memory_candidates')) {
        final parsed = _parseList(
          data['memory_candidates'],
          MemorySource.auto,
          workspaceId: workspaceId,
        );
        auto.addAll(parsed.items);
        dropped += parsed.dropped;
      }
    } on FormatException {
      dropped++;
      continue;
    }
  }
  return MemoryProtocolParseResult(
    manual: manual,
    auto: auto,
    droppedCount: dropped,
  );
}

/// 隐藏回复里纯记忆提案的 json 围栏块，避免原样暴露给用户或落盘至会话正文；
/// 含 courses/exams 的变动块保持不动（若混在同一对象里，仅剥离 memory/memory_candidates 字段）。
String withoutMemoryPayload(String text) {
  var result = text;
  final matches = fences.allMatches(text).toList().reversed;
  for (final m in matches) {
    final lang = m[1]!.trim().toLowerCase();
    final body = m[2]!.trim();
    if (!['json', ''].contains(lang) || !_isMemoryJsonBlock(body)) continue;
    if (RegExp(r'"(?:courses|exams)"\s*:').hasMatch(body)) {
      // 混合块：仅移除 memory/memory_candidates 字段，保留 courses/exams
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map) {
          final cleaned = Map<String, dynamic>.from(decoded)
            ..remove('memory')
            ..remove('memory_candidates');
          final replacement = '```json\n${jsonEncode(cleaned)}\n```';
          result =
              result.substring(0, m.start) +
              replacement +
              result.substring(m.end);
          continue;
        }
      } on FormatException {
        // 非法混合块整体丢弃。
      }
    }
    result = (result.substring(0, m.start) + result.substring(m.end)).trim();
  }
  final marker = RegExp(
    r'"(?:memory|memory_candidates)"\s*:',
  ).firstMatch(result);
  if (marker != null) {
    final start = result.lastIndexOf('{', marker.start);
    if (start >= 0) {
      try {
        final obj = jsonDecode(result.substring(start)) as Map;
        obj.remove('memory');
        obj.remove('memory_candidates');
        return (result.substring(0, start) +
                (obj.isEmpty ? '' : jsonEncode(obj)))
            .trimRight();
      } catch (_) {
        final fence = result.lastIndexOf('\x60\x60\x60', start);
        return result.substring(0, fence >= 0 ? fence : start).trimRight();
      }
    }
  }
  return result;
}

/// 流式输出期间隐藏已完成及尚未闭合的内部记忆协议围栏块，避免流式阶段泄漏内部协议 JSON。
String stripStreamingMemoryProtocol(String text) {
  final stripped = withoutMemoryPayload(text);
  // 检查尾部是否存在尚未闭合的 ```json / ``` 围栏且包含 memory/memory_candidates 关键字
  final openFence = RegExp(
    r'```(?:json)?[ \t]*\r?\n([\s\S]*)$',
    caseSensitive: false,
  ).firstMatch(stripped);
  if (openFence != null) {
    final tail = openFence.group(1) ?? '';
    final isClosed = RegExp(r'^```[ \t]*\r?$', multiLine: true).hasMatch(tail);
    if (!isClosed) {
      final trimmedTail = tail.trim();
      final looksLikeMemory =
          RegExp(r'"(?:memory|memory_candidates)"\s*:').hasMatch(trimmedTail) ||
          RegExp(r'^\{\s*"memory(?:_candidates)?').hasMatch(trimmedTail);
      final looksLikeSchedule = RegExp(
        r'"(?:courses|exams)"\s*:',
      ).hasMatch(trimmedTail);
      if (looksLikeMemory && !looksLikeSchedule) {
        return stripped.substring(0, openFence.start).trimRight();
      }
    }
  }
  return stripped;
}

// 仅作历史资料外发的拒绝保护，不参与整理或替换判断。
// 历史外发和工具提交的拒存保护。后台整理的语义取舍不使用这份匹配。
final _optOutPattern = RegExp(
  r'不要记|别记|不用记|请勿记录|不允许记|不保存|不要保存|别保存|'
  r"\b(?:don['’]t|do not|never)\s+(?:remember|save|store|retain|record)\b",
  caseSensitive: false,
);
bool declinesMemoryStorage(String text) =>
    _optOutPattern.hasMatch(text) ||
    RegExp(
      r'忘掉|忘记|删除记忆|清空记忆|别存|勿存|禁止保存|\b(?:forget|erase|delete)\b',
      caseSensitive: false,
    ).hasMatch(text);

const pendingReviewNote = '（聊完后应用会自动整理，是否存入长期记忆可在「管理记忆」查看。）';
const unsavedMemoryNote = '（这条没有存进长期记忆，换个对话我不会记得；需要的话可以说“记住……”。）';

final _quotedExample = RegExp(
  r'^[ \t]*>.*$|`[^`\n]*`|“[^”\n]*”|「[^」\n]*」|"[^"\n]*"',
  multiLine: true,
);
final _remember = RegExp(
  r'我(?:也|一定|都)?(?:会|将)(?:一直|牢牢|都|好好)*(?:记住|记得|牢记|记下)|'
  r"\bi(?:\s+will|['’]ll)\s+(?:always\s+)?(?:remember\b|keep\b.{0,50}\bin mind\b)",
  caseSensitive: false,
);
final _future = RegExp(
  r'以后|今后|往后|之后|下次|下回|将来|从今|从现在起|每次|'
  r'\b(?:next time|from now on|going forward|(?:in|for) (?:the |all )?future|in (?:our |your )?next|whenever)\b',
  caseSensitive: false,
);
final _commitment = RegExp(
  r'我(?:以后|今后|往后|之后|下次|下回|将来|也|一定|都|每次)*会(?!不会)|'
  r'(?<!你|他|她|不|没|不一定|可能|怎么)会(?:先|特别|尽量|主动|优先)*(?:避开|避免|注意|留意|按|照做|记住|考虑|遵循|排除|提醒|帮你|为你|给你)|'
  r"\bi(?:\s+will|['’]ll)\s+(?!not\b|never\b)",
  caseSensitive: false,
);
final _localOnly = RegExp(
  r'(?:本次?|当前|这次?|这个)(?:对话|会话|聊天)(?:中|里|内|期间)|'
  r'\b(?:for|during|in) (?:this|the current) (?:chat|conversation|session)\b',
  caseSensitive: false,
);

/// 只判断展示正文是否需要应用回执，避免把无痕对话中的承诺当成已保存。
/// 是否可整理、能否写入、选哪一种回执由实际权限和来源决定。
bool promisesFutureMemory(String body) {
  final prose = body
      .replaceAll(fences, '\n')
      .replaceAll(_quotedExample, ' ')
      .replaceAll('**', '');
  for (final sentence in prose.split(RegExp(r'[。！？!?；;\n]|\.(?=\s|$)'))) {
    if (_localOnly.hasMatch(sentence)) continue;
    if (_remember.hasMatch(sentence) ||
        _future.hasMatch(sentence) && _commitment.hasMatch(sentence)) {
      return true;
    }
  }
  return false;
}

String emptyReplyFallback({
  required int savedCount,
  required int pendingConfirmations,
  required bool hadMemoryPayload,
}) {
  if (savedCount > 0) return '已保存 $savedCount 条记忆。';
  if (pendingConfirmations > 0) return '请确认下方的记忆变更。';
  if (hadMemoryPayload) return '这条信息没有保存到长期记忆。';
  return '这次没有可显示的回复。';
}
