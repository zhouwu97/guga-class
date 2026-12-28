part of 'reasoning_replay.dart';

// 一轮内共享。估算、重试与写出前都复核工作区，未变时复用已核实的结果。
final class _ReplayWorkspace {
  _ReplayWorkspace(this.now);

  final LocalTerm Function() now;
  String? _previous;
  bool _checked = false;
  int _revision = 0;

  void invalidate() => _checked = false;

  int get revision {
    if (!_checked) {
      final current = jsonEncode([calendarDate(schoolToday()), now().toJson()]);
      if (_previous != current) {
        _previous = current;
        _revision++;
      }
      _checked = true;
    }
    return _revision;
  }
}

/// 一条已交付回答对应一组原生往返。任一步失效，整组退回原有文字投影。
/// 日程只保存结果指纹。只有当前仍有权限且本机能逐字还原时才可带回。
final class _ToolReplay {
  _ToolReplay(
    this.events,
    this.names,
    this.tail,
    this.question,
    this.answer,
    this.saved,
    this.termId,
    this.sessionId,
    this.credentials,
    this.projection,
    this.text,
  );

  static const _limit = 16384;
  static const _calculations = {
    'calculate',
    'describe_numbers',
    'lookup_trace',
  };
  static final _id = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
  final List<Data> events;
  final Set<String> names, credentials;
  final String tail, termId, sessionId, projection, text;
  final Data question, answer, saved;
  _ReplayWorkspace? workspace;
  late final _local = names.any(toolNames.containsKey);
  bool get _native => answer['replay']?['responses'] != null;
  int? _revision;
  List<Data>? _cached;
  bool Function(Set<String>)? authorized;
  bool Function()? originalCurrent;
  Data? _expanded;
  void reset() => _expanded = null;

  static String _digest(String value) =>
      base64Url.encode(const DartSha256().hashSync(utf8.encode(value)).bytes);

  static bool validEnvelope(Object? raw) =>
      raw is Data &&
      raw.length == 3 &&
      raw['allExams'] is bool &&
      validSourceId(raw['binding']) &&
      raw['events'] is String &&
      (raw['events'] as String).length <= _limit;

  // 加密存档负责防篡改。这里另外绑定问答内容，避免编辑、移动或拼接旧记录后错配。
  static String _binding(
    String term,
    String session,
    Data q,
    Data a,
    Data saved,
  ) => _digest(
    jsonEncode([
      term,
      session,
      q['sentAt'],
      q['content'],
      a['runId'],
      a['content'],
      a['toolNames'],
      a['replay']['model'],
      a['replay']['text'],
      if (a['replay']['directory'] != null) a['replay']['directory'],
      if (saved.isEmpty) a['replay']['calendar'],
      ReasoningReplay.revisions(a),
      saved['allExams'],
      saved['events'],
    ]),
  );

  static Data? archive(
    Data q,
    Data a,
    List<Data> rows,
    LocalTerm term,
    String sessionId,
    String finalText,
    bool allExams,
    Set<String> credentials,
  ) {
    if (q.containsKey('userSkills') ||
        !_safe(q['content'], credentials) ||
        a['status'] != null ||
        rows.length > 32 ||
        finalText.trim().isEmpty) {
      return null;
    }
    final snapshot = [for (final row in rows) Data.of(row)];
    final tail = _validate(snapshot, a, credentials, saving: true);
    if (tail == null || tail != finalText.trim()) return null;
    final events = jsonEncode(snapshot);
    if (events.length > _limit || utf8.encode(events).length > _limit) {
      return null;
    }
    final saved = <String, dynamic>{'events': events, 'allExams': allExams};
    saved['binding'] = _binding(term.id, sessionId, q, a, saved);
    return saved;
  }

  static _ToolReplay? restore(
    Data saved,
    String term,
    String sessionId,
    Data q,
    Data a,
    Data row,
    String text,
    Set<String> credentials,
  ) {
    if (q.containsKey('userSkills') ||
        !_safe(q['content'], credentials) ||
        a['content'] is! String ||
        a['status'] != null ||
        saved['binding'] != _binding(term, sessionId, q, a, saved) ||
        row['content'] !=
            toolHistoryPrefix(completedToolLabels(a)) + a['content'] ||
        utf8.encode(saved['events']).length > _limit) {
      return null;
    }
    try {
      final raw = jsonDecode(saved['events']);
      if (raw is! List || raw.any((e) => e is! Data)) return null;
      final events = raw.cast<Data>();
      final tail = _validate(events, a, credentials, saving: false);
      if (tail == null) return null;
      return _ToolReplay(
        events,
        (a['toolNames'] as List).cast<String>().toSet(),
        tail,
        q,
        a,
        saved,
        term,
        sessionId,
        credentials,
        row['content'],
        text,
      );
    } on FormatException {
      return null;
    }
  }

  // 凭据可能含引号、换行或反斜杠。外层 JSON 与解码后的每个值都要核对。
  static bool _safe(Object? raw, Set<String> credentials, [int depth = 0]) {
    if (depth > 32) return false;
    if (raw is String) {
      return !credentials.any((s) => s.isNotEmpty && raw.contains(s));
    }
    if (raw is List) {
      return raw.every((v) => _safe(v, credentials, depth + 1));
    }
    if (raw is Map) {
      return raw.entries.every(
        (e) =>
            _safe(e.key, credentials, depth + 1) &&
            _safe(e.value, credentials, depth + 1),
      );
    }
    return true;
  }

  static bool _safeJson(String raw, Set<String> credentials) {
    try {
      return _safe(jsonDecode(raw), credentials);
    } on FormatException {
      return false;
    }
  }

  // 原生顺序为一条 assistant 调用，紧跟每个调用的唯一工具结果。
  // 只接收解析器实际构造的字段。不能借持久化的片段插入用户行或额外指令。
  static String? _validate(
    List<Data> rows,
    Data a,
    Set<String> credentials, {
    required bool saving,
  }) {
    final attempted = a['toolNames'],
        succeeded = a['tools'],
        body = a['content'];
    if (rows.isEmpty ||
        rows.length > 32 ||
        body is! String ||
        attempted is! List ||
        succeeded is! List ||
        succeeded.length != attempted.length ||
        !_safe(rows, credentials) ||
        !_safe(body, credentials)) {
      return null;
    }
    var i = 0, n = 0;
    final ids = <String>{};
    final prefix = <String>[];
    while (i < rows.length) {
      final step = rows[i++];
      final content = step['content'], calls = step['tool_calls'];
      if (step.length != 4 ||
          step['role'] != 'assistant' ||
          !ReasoningReplay._valid(step['reasoning_content']) ||
          content is! String ||
          content.length > _limit ||
          calls is! List ||
          calls.isEmpty ||
          calls.length > 6) {
        return null;
      }
      if (content.trim().isNotEmpty) prefix.add(content.trim());
      for (final call in calls) {
        if (call is! Data ||
            call.length != 3 ||
            call['type'] != 'function' ||
            call['id'] is! String ||
            !_id.hasMatch(call['id']) ||
            !ids.add(call['id']) ||
            i >= rows.length) {
          return null;
        }
        final fn = call['function'];
        if (fn is! Data ||
            fn.length != 2 ||
            fn['name'] is! String ||
            fn['arguments'] is! String ||
            (fn['arguments'] as String).length > _limit ||
            !_safeJson(fn['arguments'], credentials) ||
            fn['name'] != attempted.elementAtOrNull(n++)) {
          return null;
        }
        final result = rows[i++], name = fn['name'] as String;
        final value = result['content'];
        if (result.length != 3 ||
            result['role'] != 'tool' ||
            result['tool_call_id'] != call['id'] ||
            value is! String ||
            value.length > _limit) {
          return null;
        }
        if ((saving || _calculations.contains(name)) &&
            !_safeJson(value, credentials)) {
          return null;
        }
        if (toolNames.containsKey(name)) {
          if (saving) result['content'] = _digest(value);
        } else if (!_calculations.contains(name)) {
          return null;
        }
      }
    }
    if (n != attempted.length) return null;
    final start = prefix.isEmpty ? '' : '${prefix.join("\n\n")}\n\n';
    if (!body.startsWith(start)) return null;
    final tail = body.substring(start.length);
    return tail.trim().isEmpty ? null : tail;
  }

  bool get _authorized =>
      originalCurrent?.call() != false &&
      authorized?.call(names) == true &&
      workspace?.now().id == termId &&
      ReasoningReplay._allowed(question, answer) &&
      answer['replay'] is Map &&
      saved['binding'] == _binding(termId, sessionId, question, answer, saved);

  /// 校验时只读当前课表，不调用执行器，不写数据，不把历史成功计入本轮。
  List<Data>? _resolve() {
    if (!_authorized) return null;
    final term = workspace!.now();
    final revision = _local ? workspace!.revision : 0;
    if (revision == _revision) return _cached;
    _revision = revision;
    _cached = null;
    final messages = <Data>[];
    var i = 0;
    while (i < events.length) {
      final assistant = events[i++];
      messages.add(assistant);
      for (final call in assistant['tool_calls']) {
        final result = events[i++];
        final fn = call['function'];
        final name = fn['name'] as String;
        if (_calculations.contains(name)) {
          messages.add(result);
          continue;
        }
        try {
          final args = jsonDecode(fn['arguments']);
          if (args is! Data || args.keys.any((k) => k != 'from' && k != 'to')) {
            return null;
          }
          final value = queryTerm(
            term,
            name,
            args,
            allExams: saved['allExams'],
          );
          if (value.length > _limit ||
              _digest(value) != result['content'] ||
              !_safeJson(value, credentials) ||
              !RepairPrivacy.permitsFigure(value, credentials: credentials)) {
            return null;
          }
          messages.add({...result, 'content': value});
        } on FormatException {
          return null;
        }
      }
    }
    messages.add({
      'role': 'assistant',
      'content': tail,
      'reasoning_content': text,
    });
    return _cached = messages;
  }

  List<Data>? expand(Data row, Set<String> offered) {
    _expanded = null;
    if (row['role'] != 'assistant' ||
        row['content'] != projection ||
        row['reasoning_content'] != text) {
      if (_local || _native) row.remove('reasoning_content');
      return null;
    }
    final messages = offered.containsAll(names) ? _resolve() : null;
    if (messages == null && (_local || _native)) {
      row.remove('reasoning_content');
    }
    if (messages != null) _expanded = row;
    return messages;
  }

  bool get expandedWorkspace =>
      _local && _expanded?['reasoning_content'] != null;

  // 已发出的结果是本轮快照。只有再次发送时才要求课表可逐字还原。
  bool current() => _expanded?['reasoning_content'] == null || _authorized;
  bool get stale => expandedWorkspace && _resolve() == null;
}
