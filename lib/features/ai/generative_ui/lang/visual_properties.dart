part of 'guga_lang.dart';

// 在表达式求值后校验。首帧、状态抽样和用户操作共用同一份组件契约。
extension _VisualProperties on _Runtime {
  void _validateVisual(String type, Map<String, Object?> p, int at) {
    Never invalid(String field, String reason) =>
        fail(at, '<$type> $field $reason');

    void icon(Object? name) {
      if (name is! String || !gugaIconPaths.containsKey(name)) {
        invalid('图标名', '无效，请用内置名称，如 cpu、globe、check-circle');
      }
    }

    void boolean(String key) {
      if (p.containsKey(key) && p[key] is! bool) invalid(key, '应为布尔值');
    }

    void text(String key) {
      if (p.containsKey(key) && p[key] is! String) invalid(key, '应为字符串');
    }

    num? maximum() {
      if (!p.containsKey('max')) return null;
      final v = p['max'];
      if (v is! num || !v.isFinite || v <= 0) invalid('max', '应为正的有限数');
      return v;
    }

    void check(String field, Object? value, num? max) {
      if (value is! num ||
          !value.isFinite ||
          value < 0 ||
          max != null && value > max) {
        invalid(field, '须为非负有限数且不超过 max');
      }
    }

    switch (type) {
      case 'chart':
        try {
          final chart = GugaChartData._project(p);
          tick(at, 200 + chart.labels.length * chart.series.length * 4);
        } on FormatException catch (e) {
          fail(at, '<chart> ${e.message}');
        }
      case 'image':
        text('src');
        text('alt');
      case 'input':
        if (p.containsKey('type') &&
            !const {'text', 'number'}.contains(p['type'])) {
          invalid('type', '应为 text 或 number');
        }
      case 'date':
        for (final key in ['value', 'min', 'max']) {
          final v = p[key];
          if (v == null || v == '') continue;
          final d = gugaDate(v);
          if (d == null || d.year < 2000 || d.year > 2100) {
            invalid(key, '应为 2000 至 2100 年间的 "YYYY-MM-DD"');
          }
        }
        final min = gugaDate(p['min']), max = gugaDate(p['max']);
        if (min != null && max != null && min.isAfter(max)) {
          invalid('min', '不能晚于 max');
        }
      case 'timer':
        final minutes = p['minutes'] ?? 0, seconds = p['seconds'] ?? 0;
        if (minutes is! num ||
            seconds is! num ||
            !minutes.isFinite ||
            !seconds.isFinite ||
            minutes < 0 ||
            minutes > 1440 ||
            seconds < 0 ||
            seconds > 86400 ||
            minutes * 60 + seconds < 1 ||
            minutes * 60 + seconds > 86400) {
          invalid('时长', '用 minutes、seconds 给出 1 秒至 24 小时');
        }
      case 'line_chart':
        if (GugaLineStyle.error(p) case final reason?) invalid('折线', reason);
      case 'function_plot' when p['fns'] is List:
        for (final f in (p['fns'] as List).whereType<Map>()) {
          if (GugaLineStyle.error(f) case final reason?) invalid('fns', reason);
        }
      case 'metric':
        if (p['value'] case final num value when !value.isFinite) {
          invalid('value', '读数必须是有限数');
        }
      case 'icon':
        icon(p['name']);
      case 'title':
        text('tag');
      case 'grid-item':
        text('title');
        if (p.containsKey('icon')) icon(p['icon']);
      case 'list':
        if (delivery &&
            p.containsKey('connector') &&
            !const {'solid', 'divider', 'arrow'}.contains(p['connector'])) {
          invalid('connector', '应为 solid、divider 或 arrow');
        }
      case 'list-item':
        text('title');
        text('tag');
        text('label');
        boolean('current');
        text('group');
        if (p.containsKey('icon')) icon(p['icon']);
      case 'callout':
        boolean('inline');
      case 'donut_chart':
        boolean('percent');
      case 'progress':
        if (delivery ||
            p.containsKey('before') ||
            p.containsKey('showMax') ||
            p.containsKey('target')) {
          boolean('showMax');
          final max = maximum() ?? 100;
          check('value', p['value'], max);
          if (p.containsKey('before')) check('before', p['before'], max);
          if (p.containsKey('target')) {
            if (p.containsKey('before')) invalid('target', '与 before 二选一');
            check('target', p['target'], max);
          }
        }
      case 'sequence':
        final actors = p['actors'], messages = p['messages'];
        bool validText(Object? v) =>
            v is String && v.trim().isNotEmpty && v.length <= 256;
        if (actors is! List ||
            actors.length < 2 ||
            actors.length > 4 ||
            !actors.every(validText)) {
          invalid('actors', '需要 2 至 4 个参与者名称，每项 1 至 256 字');
        }
        if (messages is! List || messages.isEmpty || messages.length > 32) {
          invalid('messages', '需要 1 至 32 条消息');
        }
        tick(at, messages.length * 64);
        bool lane(Object? v) =>
            v is num && v >= 0 && v < actors.length && v % 1 == 0;
        for (final (i, m) in messages.indexed) {
          if (m is! List ||
              m.length < 3 ||
              m.length > 5 ||
              !lane(m[0]) ||
              !lane(m[1]) ||
              m[0] == m[1] ||
              !validText(m[2]) ||
              m.length == 5 && !validText(m[4])) {
            invalid(
              'messages[$i]',
              '应为 [起点,终点,消息,可选颜色,可选说明]，双方用不同的有效下标，文字每项 1 至 256 字',
            );
          }
        }
      case 'bar_chart':
        boolean('ranked');
        if (p['ranked'] == true && p.containsKey('labels')) {
          invalid('ranked', '仅用于横条');
        }
        final series = p['series'];
        if (!p.containsKey('labels')) {
          if (series is List) {
            for (final s in series) {
              if (s is! Map) continue;
              if (s.containsKey('values')) invalid('labels', '分组柱图需要横轴标签');
            }
          }
          return;
        }
        final labels = p['labels'];
        bool isLabel(Object? v) =>
            v is String && v.trim().isNotEmpty && v.length <= 256;
        if (labels is! List ||
            labels.isEmpty ||
            labels.length > 16 ||
            !labels.every(isLabel)) {
          invalid('labels', '需要 1 至 16 个非空横轴标签，每项至多 256 字');
        }
        if (series is! List || series.isEmpty || series.length > 4) {
          invalid('series', '需要 1 至 4 组数据');
        }
        final digits = p['digits'];
        if (p.containsKey('digits') &&
            (digits is! num || digits < 0 || digits > 6 || digits % 1 != 0)) {
          invalid('digits', '应为 0 至 6 的整数');
        }
        text('title');
        text('unit');
        final max = maximum();
        tick(at, labels.length * series.length * 32);
        for (final (i, s) in series.indexed) {
          if (s is! Map || !isLabel(s['label'])) {
            invalid('series[$i].label', '需要非空系列名，至多 256 字');
          }
          final values = s['values'];
          if (values is! List || values.length != labels.length) {
            invalid('series[$i].values', '应与 labels 等长');
          }
          for (final (j, v) in values.indexed) {
            check('series[$i].values[$j]', v, max);
          }
        }
    }
  }
}
