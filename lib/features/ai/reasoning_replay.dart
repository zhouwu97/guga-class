import 'dart:convert';

import 'package:cryptography/dart.dart';

import '../workspaces/workspace.dart';
import 'agent_runtime.dart';
import 'answer_sources.dart';
import 'model_adapter.dart';
import 'research.dart' show SearchPrivacy;
import 'security/repair_privacy.dart';
import 'responses_replay.dart';
import 'session.dart';
import 'tool_history.dart';
import 'tools.dart' show queryTerm, toolNames;

part 'tool_replay.dart';

final class ReasoningReplay {
  static bool safeLocalData(Object? value, Set<String> credentials) =>
      _ToolReplay._safe(value, credentials) &&
      RepairPrivacy.permitsFigure(jsonEncode(value), credentials: credentials);

  static bool _valid(Object? text) =>
      text is String && text.length <= 8192 && text.trim().isNotEmpty;

  static bool sanitize(Data row) {
    if (!row.containsKey('replay')) return false;
    var value = row['replay'];
    var stripped = false;
    if (value is Data &&
        value['responses'] != null &&
        value.containsKey('encrypted') &&
        ResponseCiphers.size(value['encrypted']) == null) {
      value = row['replay'] = Data.of(value)..remove('encrypted');
      stripped = true;
    }
    if (row['role'] == 'assistant' &&
        value is Map &&
        _shape(value) &&
        validSourceId(value['model']) &&
        _valid(value['text']) &&
        _answerAllowed(row) &&
        revisions(row) != null) {
      return stripped;
    }
    row.remove('replay');
    return true;
  }

  // 旧版把密文写在布局里。先验证原问答、工具轨迹和会话绑定，再拆分，
  // 不能借迁移给编辑过或挪动过的记录重新签发绑定。
  static bool migrateResponses(ChatSession session) {
    var changed = false;
    for (var i = session.historyFrom; i < session.messages.length; i++) {
      final a = session.messages[i];
      final old = a['replay'];
      if (old is! Data ||
          old['responses'] == null ||
          old['encrypted'] != null) {
        continue;
      }
      final trace = old['trace'] as Data?;
      if (!old['text'].contains('encrypted_content') &&
          trace?['events'].contains('encrypted_content') != true) {
        continue;
      }
      changed = true;
      final q = i > 0 ? session.messages[i - 1] : <String, dynamic>{};
      String binding(Data row, Data saved) =>
          _ToolReplay._binding(session.term, session.id, q, row, saved);
      if (q['role'] != 'user' ||
          old['responses'] != binding(a, const {}) ||
          trace != null && trace['binding'] != binding(a, trace)) {
        a.remove('replay');
        continue;
      }
      final ciphers = ResponseCiphers();
      final replay = Data.of(old);
      try {
        if (trace != null) {
          final events = jsonDecode(trace['events']);
          if (events is! List) throw const FormatException();
          for (final event in events.whereType<Data>()) {
            if (event['reasoning_content'] case final String layout) {
              event['reasoning_content'] = ciphers.detachLegacy(layout);
            }
          }
          replay['trace'] = {...trace, 'events': jsonEncode(events)};
        }
        replay['text'] = ciphers.detachLegacy(old['text']);
      } on FormatException {
        a.remove('replay');
        continue;
      }
      a['replay'] = replay;
      if (ciphers.blocks.isNotEmpty) replay['encrypted'] = ciphers.blocks;
      replay['responses'] = binding(a, const {});
      if (replay['trace'] case final Data saved) {
        saved['binding'] = binding(a, saved);
      }
    }
    return changed;
  }

  static bool _ids(Object? values, int limit) =>
      values is List && values.length <= limit && values.every(validSourceId);

  static bool _validDirectory(Object? raw) =>
      raw is Data &&
      raw.length == 2 &&
      _ids(raw['chats'], 8) &&
      _ids(raw['files'], 20);

  static Iterable<String> listedChats(Data row, String model) {
    final replay = row['replay'];
    if (replay is! Data || replay['model'] != model) return const [];
    final directory = replay['directory'];
    return _validDirectory(directory)
        ? (directory['chats'] as List).cast<String>()
        : const [];
  }

  static bool _shape(Map value) {
    final calendar = value['calendar'];
    if (value.containsKey('calendar') &&
        (calendar is! String || calendar.length != 44)) {
      return false;
    }
    final native = value.containsKey('responses');
    if (native && !validSourceId(value['responses'])) return false;
    final directory = value.containsKey('directory');
    if (directory && (!native || !_validDirectory(value['directory']))) {
      return false;
    }
    final encrypted = value.containsKey('encrypted');
    if (encrypted &&
        (!native || ResponseCiphers.size(value['encrypted']) == null)) {
      return false;
    }
    final size =
        value.length -
        (directory ? 1 : 0) -
        (calendar == null ? 0 : 1) -
        (native ? 1 : 0) -
        (encrypted ? 1 : 0);
    return size == 2 || size == 3 && _ToolReplay.validEnvelope(value['trace']);
  }

  static bool _clear(Data row, List<String> flags) =>
      flags.every((key) => !row.containsKey(key) || row[key] == false);

  static bool _answerAllowed(Data a) {
    if (!_clear(a, const [
          'failed',
          'agentSearch',
          'webQuery',
          'webInContext',
          'hasAttachments',
          'hasImages',
          'fromCard',
          'externalTool',
          'contextRead',
          'privateFigures',
          'insufficientEvidence',
        ]) ||
        _protectedAnswer(a)) {
      return false;
    }
    for (final key in const ['tools', 'toolNames']) {
      if (!a.containsKey(key)) continue;
      final values = a[key];
      if (values is! List) return false;
      for (final name in values) {
        if (name is! String || name.isEmpty || name.trim() != name) {
          return false;
        }
        final id = key == 'tools' ? legacyToolNames[name] ?? name : name;
        if (const {
          ToolSource.publicWeb,
          ToolSource.remote,
          ToolSource.attachment,
          ToolSource.oneShot,
          ToolSource.discovery,
          ToolSource.reference,
        }.contains(AgentTool.sourceFor(id))) {
          return false;
        }
      }
    }
    return true;
  }

  static bool _allowed(Data q, Data a) =>
      q['role'] == 'user' &&
      q['userSkills'] == null &&
      !ChatSession.privateInput(q) &&
      _clear(q, const [
        'hasAttachments',
        'hasImages',
        'fromCard',
        'externalTool',
        'agentSearch',
        'webQuery',
      ]) &&
      _answerAllowed(a);

  static Map<String, int>? revisions(Data row) {
    final all = <String, int>{};
    for (final key in const ['exposedMemories', 'memoryRevisions']) {
      if (!row.containsKey(key)) continue;
      final raw = row[key];
      if (raw is! Map) return null;
      final refs = sourceRevisions(raw);
      if (refs.length != raw.length) return null;
      for (final e in refs.entries) {
        if (all.containsKey(e.key) && all[e.key] != e.value) return null;
        all[e.key] = e.value;
      }
    }
    return all;
  }

  static void save(
    ModelAdapter? adapter,
    Data question,
    Data answer,
    String text,
    AnswerSources sources, {
    required Set<String> credentials,
    required SearchPrivacy protected,
    String? calendarSource,
    bool receivedCalendar = false,
    List<Data> tools = const [],
    Data? encrypted,
    String? finalText,
    LocalTerm? term,
    String? sessionId,
    bool allExams = false,
  }) {
    if (adapter == null ||
        !adapter.reasoningHistory.replay ||
        sources.replayedWorkspace ||
        receivedCalendar && calendarSource == null ||
        !_valid(text) ||
        !_allowed(question, answer)) {
      return;
    }
    final native = adapter.usesResponses;
    final visible = native ? ResponsesReplay.visible(text) : text;
    if (!RepairPrivacy.permitsFigure(
      visible,
      credentials: credentials,
      protected: protected,
    )) {
      return;
    }
    if (native &&
        (term == null ||
            sessionId == null ||
            !sources.allowsToolReplay ||
            answer['status'] != null ||
            answer['content'] is! String ||
            tools.isEmpty &&
                (answer['toolNames']?.isNotEmpty == true ||
                    answer['content'] != finalText ||
                    ResponsesReplay.unpack(
                          text,
                          answer['content'],
                          const [],
                          encrypted: encrypted,
                        ) ==
                        null))) {
      return;
    }
    final refs = sources.fields(visible);
    if (refs.containsKey('inheritedWebSources') ||
        refs.containsKey('inheritedLibraryRefs') ||
        refs.containsKey('readChats')) {
      return;
    }
    final replay = answer['replay'] = <String, dynamic>{
      'model': adapter.id,
      'text': text,
      if (native &&
          (sources.listedChats.isNotEmpty || sources.listedFiles.isNotEmpty))
        'directory': <String, dynamic>{
          'chats': sources.listedChats.toList(),
          'files': sources.listedFiles.toList(),
        },
      if (native && encrypted != null && encrypted.isNotEmpty)
        'encrypted': encrypted,
      if (calendarSource != null) 'calendar': calendarSource,
    };
    if (native) {
      replay['responses'] = _ToolReplay._binding(
        term!.id,
        sessionId!,
        question,
        answer,
        const {},
      );
    }
    if (tools.isEmpty ||
        term == null ||
        sessionId == null ||
        finalText == null ||
        !sources.allowsToolReplay) {
      return;
    }
    final trace = _ToolReplay.archive(
      question,
      answer,
      tools,
      term,
      sessionId,
      finalText,
      allExams,
      credentials,
    );
    if (trace == null) {
      if (native) answer.remove('replay');
      return;
    }
    final raw = trace['events'] as String;
    final events = native ? ResponsesReplay.visible(raw, trace: true) : raw;
    if (!RepairPrivacy.permitsFigure(
          events,
          credentials: credentials,
          protected: protected,
        ) ||
        _protectedAnswer(sources.fields(events))) {
      if (native) answer.remove('replay');
      return;
    }
    replay['trace'] = trace;
  }

  final _pending =
      <
        ({
          Data row,
          ModelAdapter adapter,
          String text,
          Map<String, int> refs,
          Data question,
          Data answer,
          bool Function()? originalCurrent,
        })
      >[];

  // 挂在单轮出站副本上。普通历史、回查、手动压缩和按行选窗看不到原生工具轮。
  static final _traces = Expando<_ToolReplay>();
  static final _calendar = Expando<bool>();
  static final _responseCurrent = Expando<bool Function()>();

  static void rebind(Data original, Data copy) {
    if (_traces[original] case final trace?) _traces[copy] = trace;
    if (_calendar[original] == true) _calendar[copy] = true;
  }

  static List<Data>? expand(Data row, Set<String> offered) =>
      _traces[row]?.expand(row, offered);

  static bool stale(Iterable<Data> rows) =>
      rows.any((row) => _traces[row]?.stale == true);

  static Iterable<String> workspaceTools(Data row) sync* {
    if (_calendar[row] == true) yield 'get_schedule';
    final trace = _traces[row];
    if (trace != null && trace.expandedWorkspace) {
      yield* trace.names.where(toolNames.containsKey);
    }
  }

  static bool hasWorkspace(Iterable<Data> rows) =>
      rows.any((row) => _traces[row]?.expandedWorkspace == true);

  static void beginProjection(Iterable<Data> rows) {
    for (final row in rows) {
      if (_traces[row] case final trace?) {
        trace.workspace?.invalidate();
        trace.reset();
      }
    }
  }

  static bool Function() guard(
    List<Data> messages, {
    required LocalTerm Function() now,
    required bool Function(Set<String>) authorized,
  }) {
    final workspace = _ReplayWorkspace(now);
    final calendar = messages.any((row) => _calendar[row] == true);
    final traces = [
      for (final row in messages)
        if (_traces[row] case final trace?)
          trace
            ..workspace = workspace
            ..authorized = authorized,
    ];
    return () {
      workspace.invalidate();
      return messages.every((row) => _responseCurrent[row]?.call() != false) &&
          (!calendar || authorized(const {'get_schedule'})) &&
          traces.every((t) => t.current());
    };
  }

  void collect({
    required ModelAdapter? adapter,
    required Data row,
    required Data question,
    required Data answer,
    required bool Function(String, int) available,
    bool Function()? originalCurrent,
  }) {
    final value = answer['replay'];
    if (adapter == null ||
        !adapter.reasoningHistory.replay ||
        value is! Map ||
        !_shape(value) ||
        value['model'] != adapter.id ||
        value.containsKey('responses') != adapter.usesResponses ||
        !_allowed(question, answer)) {
      return;
    }
    final text = value['text'];
    if (text is! String || !_valid(text)) return;
    final refs = revisions(answer);
    if (refs == null || !refs.entries.every((e) => available(e.key, e.value))) {
      return;
    }
    _pending.add((
      row: row,
      adapter: adapter,
      text: adapter.usesResponses ? ResponsesReplay.project(text, value) : text,
      refs: refs,
      question: question,
      answer: answer,
      originalCurrent: originalCurrent,
    ));
  }

  void project({
    required AnswerSources sources,
    required int limit,
    required Set<String> credentials,
    required SearchPrivacy protected,
    bool allowTools = false,
    LocalTerm? term,
    String? sessionId,
  }) {
    // 已撤权的轮次不占回放窗口，发送前仍按原绑定复核。
    bool directoryCurrent(Map replay) =>
        replay['directory'] == null ||
        sources.directoryAllowed?.call(replay['directory']) == true;
    _pending.removeWhere((item) => !directoryCurrent(item.answer['replay']));
    // 原生工具和末段推理共用批次。顺序累加，越界才整体释放，不逐轮淘汰最旧一项。
    var start = 0, cost = 0, traces = 0;
    for (final (i, item) in _pending.indexed) {
      final saved = item.answer['replay']['trace'];
      if (saved is Data) {
        if (traces == 8) {
          start = i;
          cost = traces = 0;
        }
        traces++;
        cost += estimateTokens(saved['events']);
      }
      cost += estimateTokens(item.text);
      if (item.adapter.usesResponses) {
        cost += ResponsesReplay.turnExtra(item.answer['replay']);
      }
      if (cost > limit) {
        start = i + 1;
        cost = traces = 0;
      }
    }
    for (final item in _pending.take(start)) {
      if (item.adapter.usesResponses) {
        ResponsesReplay.retire(item.adapter, item.answer['replay']);
      }
    }
    for (final (
          :row,
          :adapter,
          :text,
          :refs,
          :question,
          :answer,
          :originalCurrent,
        )
        in _pending.skip(start)) {
      final visible = adapter.usesResponses
          ? ResponsesReplay.visible(text)
          : text;
      if (credentials.any((s) => s.isNotEmpty && text.contains(s)) ||
          !protected.permits(visible)) {
        continue;
      }
      if (answer['replay']['trace'] case final Data saved
          when allowTools && term != null && sessionId != null) {
        final raw = saved['events'] as String;
        final events = adapter.usesResponses
            ? ResponsesReplay.visible(raw, trace: true)
            : raw;
        if (RepairPrivacy.permitsFigure(
          events,
          credentials: credentials,
          protected: protected,
        )) {
          final trace = _ToolReplay.restore(
            saved,
            term.id,
            sessionId,
            question,
            answer,
            row,
            text,
            credentials,
          );
          if (trace != null) {
            _traces[row] = trace..originalCurrent = originalCurrent;
          }
        }
      }
      // 可能含课表原文的末段思考与整组同进退，旧档缺失复核依据时保留正文。
      final names = answer['toolNames'];
      if ((answer['replay']['trace'] != null ||
              names is List && names.any(toolNames.containsKey) ||
              completedToolLabels(answer).any(
                (label) => toolNames.containsKey(legacyToolNames[label]),
              )) &&
          _traces[row] == null) {
        continue;
      }
      if (adapter.usesResponses) {
        if (term == null || sessionId == null || answer['replay'] is! Data) {
          continue;
        }
        final replay = answer['replay'] as Data;
        final trace = _traces[row];
        bool current() =>
            originalCurrent?.call() != false &&
            identical(answer['replay'], replay) &&
            directoryCurrent(replay) &&
            _allowed(question, answer) &&
            replay['responses'] ==
                _ToolReplay._binding(
                  term.id,
                  sessionId,
                  question,
                  answer,
                  const {},
                );
        if (!current() ||
            trace == null && row['content'] != answer['content']) {
          continue;
        }
        if (replay['directory']?['chats']?.isNotEmpty == true) {
          sources.replayedTitles = true;
        }
        _responseCurrent[row] = current;
        ResponsesReplay.authorize(
          adapter,
          replay,
          text,
          trace?.events ?? const [],
        );
      }
      row['reasoning_content'] = text;
      if (answer['replay']['calendar'] != null) _calendar[row] = true;
      if (refs.isNotEmpty) sources.replayRevisions[row] = refs;
    }
  }

  static bool _protectedAnswer(Data row) => const [
    'webSources',
    'inheritedWebSources',
    'chatReferences',
    'readChats',
    'libraryRefs',
    'inheritedLibraryRefs',
  ].any(row.containsKey);
}
