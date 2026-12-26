import 'dart:convert';

import '../session_availability.dart';
import 'card_model.dart';

/// 只识别宿主卡。旧消息的 kind=availability 在回放组件内单独解码。
Map? availabilityRequest(String lang, String body) {
  if (lang != 'guga-card' || !body.trimLeft().startsWith('{')) return null;
  try {
    final raw = jsonDecode(body);
    if (raw is! Map ||
        GugaCardType.fromWire(raw['type']) != GugaCardType.freeTime) {
      return null;
    }
    return raw['data'] is Map ? raw['data'] as Map : const {};
  } on FormatException {
    return null;
  }
}

class AvailabilityBinding {
  AvailabilityBinding(
    this.observed,
    this.question, {
    required this.automatic,
    required this.allowed,
  });

  final SessionAvailability observed;
  final String question;
  final bool automatic;
  final bool Function() allowed;

  /// 日期只取本轮成功的本地查询。未知字段一律丢弃，操作、样式与时间段均由客户端产生。
  String? card(Map request) {
    final range = observed.lastRange;
    if (range == null || !allowed()) return null;
    final options = AvailabilityOptions.read(request);
    final periods = FreePeriod.values
        .skip(1)
        .where((p) => question.contains(p.label));
    final period = periods.isEmpty
        ? options.period
        : periods.length == 1
        ? periods.single
        : FreePeriod.all;
    final proposed = request['min_minutes'];
    final requested = _duration(question);
    // 控件支持的范围以外保留正文，不能把 15 小时的要求悄悄改成 14 小时。
    if (requested != null && (requested < 15 || requested > 840)) return null;
    final minutes = requested ?? (proposed is int ? proposed : 60);
    final data = {
      'from': range.from,
      'to': range.to,
      'min_minutes': minutes.clamp(15, 840),
      'period': period.name,
      'sections': [for (final part in options.sections) part.name],
      'view': options.view.name,
    };
    return '```guga-card\n${jsonEncode({'type': 'free_time', 'data': data})}\n```';
  }

  static int? _duration(String question) {
    final text = question.replaceAll(RegExp(r'\s+'), '');
    final match = RegExp(
      r'(\d+(?:\.\d+)?|[一二两三四五六七八九十]+)(?:个)?(半)?(小时|钟头|分钟|分\b|hours?|mins?|h\b)',
      caseSensitive: false,
    ).firstMatch(text);
    if (match == null) return RegExp('半个?小时').hasMatch(text) ? 30 : null;
    const digits = {
      '一': 1,
      '二': 2,
      '两': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '七': 7,
      '八': 8,
      '九': 9,
    };
    final raw = match[1]!;
    final parts = raw.split('十');
    final num? n =
        num.tryParse(raw) ??
        digits[raw] ??
        (parts.length == 2
            ? (digits[parts.first] ?? 1) * 10 + (digits[parts.last] ?? 0)
            : null);
    if (n == null || !n.isFinite || n <= 0) return null;
    final unit = match[3]!.toLowerCase();
    if (unit.startsWith('分') || unit.startsWith('m')) return n.round();
    if (n > 24) return 1440;
    final tail = text.substring(match.end);
    final extra = RegExp(r'^(\d{1,2})分').firstMatch(tail);
    return (n * 60).round() +
        (match[2] != null || tail.startsWith('半')
            ? 30
            : int.tryParse(extra?[1] ?? '') ?? 0);
  }
}
