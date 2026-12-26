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
  AvailabilityBinding(this.observed, {required this.allowed});

  final SessionAvailability observed;
  final bool Function() allowed;

  /// 日期只取本轮成功的本地查询。未知字段一律丢弃，操作、样式与时间段均由客户端产生。
  String? card(Map request) {
    final range = observed.lastRange;
    if (range == null || !allowed()) return null;
    final minutes = request.containsKey('min_minutes')
        ? request['min_minutes']
        : 60;
    if (minutes is! int || minutes < 15 || minutes > 840) return null;
    if (request.containsKey('period') &&
        !FreePeriod.values.asNameMap().containsKey(request['period'])) {
      return null;
    }
    if (request.containsKey('view') &&
        !AvailabilityView.values.asNameMap().containsKey(request['view'])) {
      return null;
    }
    final parts = request['sections'];
    if (request.containsKey('sections') &&
        (parts is! List ||
            parts.length > AvailabilitySection.values.length ||
            !parts.contains('filters') ||
            parts.toSet().length != parts.length ||
            !parts.every(AvailabilitySection.values.asNameMap().containsKey))) {
      return null;
    }
    final options = AvailabilityOptions.read(request);
    final data = {
      'from': range.from,
      'to': range.to,
      'min_minutes': minutes,
      'period': options.period.name,
      'sections': [for (final part in options.sections) part.name],
      'view': options.view.name,
    };
    return '```guga-card\n${jsonEncode({'type': 'free_time', 'data': data})}\n```';
  }
}
