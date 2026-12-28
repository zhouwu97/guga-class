part of 'session.dart';

/// 加密会话中的一次状态变化。只有应用生成的规则、校历和作息随档冻结。
/// 画像与按题召回只存有序版本引用，发送前必须重取并复核整条渲染指纹。
class StateUpdate {
  const StateUpdate._(
    this.index,
    this.route,
    this.scope,
    this.calendar,
    this.access,
    this.task,
    this.profile,
    this.related,
    this.renderHash,
    this._binding,
  );

  final int index;
  final String route, scope, renderHash, _binding;
  final String? calendar, access, task;
  final Map<String, int>? profile;
  final Map<String, int> related;
  Map<String, int> get memories => {...?profile, ...related};

  static String digest(Object? value) => base64Url.encode(
    const DartSha256().hashSync(utf8.encode(jsonEncode(value))).bytes,
  );

  static String _bind(ChatSession s, int index) {
    final q = s.messages[index];
    return digest([
      s.id,
      s.term,
      s.accessFrom,
      s.compactedTo,
      index,
      q['role'],
      q['sentAt'],
      q['content'],
      q['originalInput'],
    ]);
  }

  bool matches(ChatSession s) =>
      index >= s.historyFrom &&
      index < s.messages.length &&
      s.messages[index]['role'] == 'user' &&
      s.messages[index]['sentAt'] is int &&
      s.messages[index]['failed'] != true &&
      _bind(s, index) == _binding;

  factory StateUpdate.capture(
    ChatSession s, {
    required int index,
    required String route,
    required String scope,
    String? calendar,
    String? access,
    String? task,
    Map<String, int>? profile,
    Map<String, int> related = const {},
    required String rendered,
  }) => StateUpdate._(
    index,
    route,
    scope,
    calendar,
    access,
    task,
    profile == null ? null : Map.unmodifiable(profile),
    Map.unmodifiable(related),
    digest(rendered),
    _bind(s, index),
  );

  Data _fields() => {
    'v': 1,
    'index': index,
    'route': route,
    'scope': scope,
    'q': _binding,
    if (calendar != null) 'calendar': calendar,
    if (access != null) 'access': access,
    if (task != null) 'task': task,
    if (profile != null) 'profile': profile,
    if (related.isNotEmpty) 'related': related,
    'render': renderHash,
  };

  // 整批核对，少一条或调换次序也不能令更早的许可重新生效。
  static List<Data> encode(List<StateUpdate> updates) {
    final rows = updates.map((u) => u._fields()).toList();
    rows.first['batch'] = digest(rows);
    return rows;
  }

  static List<StateUpdate> read(ChatSession s, Object? raw) {
    if (raw is! List || raw.isEmpty || raw.length > s.messages.length) {
      return const [];
    }
    final result = <StateUpdate>[];
    int previous = s.historyFrom - 1;
    for (final row in raw) {
      if (row is! Data || row['v'] != 1 || row['index'] is! int) {
        return const [];
      }
      final int i = row['index'];
      if (i <= previous ||
          i + 1 >= s.messages.length ||
          s.messages[i + 1]['role'] != 'assistant') {
        return const [];
      }
      previous = i;
      for (final field in ['q', 'route', 'scope', 'render']) {
        if (row[field] is! String || (row[field] as String).length != 44) {
          return const [];
        }
      }
      for (final field in ['calendar', 'access', 'task']) {
        if (row.containsKey(field) &&
            (row[field] is! String || (row[field] as String).length > 16384)) {
          return const [];
        }
      }
      for (final field in ['profile', 'related']) {
        if (!row.containsKey(field)) continue;
        final refs = row[field];
        if (refs is! Map ||
            refs.length > 128 ||
            sourceRevisions(refs).length != refs.length) {
          return const [];
        }
      }
      final u = StateUpdate._(
        i,
        row['route'],
        row['scope'],
        row['calendar'],
        row['access'],
        row['task'],
        row.containsKey('profile')
            ? Map.unmodifiable(sourceRevisions(row['profile']))
            : null,
        Map.unmodifiable(sourceRevisions(row['related'])),
        row['render'],
        row['q'],
      );
      if (!u.matches(s)) return const [];
      result.add(u);
    }
    if (jsonEncode(raw) != jsonEncode(encode(result))) return const [];
    return List.unmodifiable(result);
  }
}
