import 'dart:convert';

import 'package:cryptography/dart.dart';

import '../workspaces/workspace.dart';
import 'agent_runtime.dart';
import 'answer_sources.dart';
import 'model_adapter.dart';
import 'research.dart' show SearchPrivacy;
import 'security/repair_privacy.dart';
import 'session.dart';
import 'tool_history.dart';
import 'tools.dart' show queryTerm, toolNames;

part 'tool_replay.dart';

final class ReasoningReplay {
  static bool _valid(Object? text) =>
      text is String && text.length <= 8192 && text.trim().isNotEmpty;

  static bool sanitize(Data row) {
    if (!row.containsKey('replay')) return false;
    final value = row['replay'];
    if (row['role'] == 'assistant' &&
        value is Map &&
        _shape(value) &&
        validSourceId(value['model']) &&
        _valid(value['text']) &&
        _answerAllowed(row) &&
        revisions(row) != null) {
      return false;
    }
    row.remove('replay');
    return true;
  }

  static bool _shape(Map value) {
    final calendar = value['calendar'];
    if (value.containsKey('calendar') &&
        (calendar is! String || calendar.length != 44)) {
      return false;
    }
    final size = value.length - (calendar == null ? 0 : 1);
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
    String? finalText,
    LocalTerm? term,
    String? sessionId,
    bool allExams = false,
  }) {
    if (adapter == null ||
        adapter.reasoningHistory != ReasoningHistory.fill ||
        sources.replayedWorkspace ||
        receivedCalendar && calendarSource == null ||
        !_valid(text) ||
        !_allowed(question, answer) ||
        !RepairPrivacy.permitsFigure(
          text,
          credentials: credentials,
          protected: protected,
        )) {
      return;
    }
    final refs = sources.fields(text);
    if (refs.containsKey('inheritedWebSources') ||
        refs.containsKey('inheritedLibraryRefs') ||
        refs.containsKey('readChats')) {
      return;
    }
    final replay = answer['replay'] = <String, dynamic>{
      'model': adapter.id,
      'text': text,
      if (calendarSource != null) 'calendar': calendarSource,
    };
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
    if (trace == null) return;
    final events = trace['events'] as String;
    if (!RepairPrivacy.permitsFigure(
          events,
          credentials: credentials,
          protected: protected,
        ) ||
        _protectedAnswer(sources.fields(events))) {
      return;
    }
    replay['trace'] = trace;
  }

  final _pending =
      <
        ({
          Data row,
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
      return (!calendar || authorized(const {'get_schedule'})) &&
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
        adapter.reasoningHistory != ReasoningHistory.fill ||
        value is! Map ||
        !_shape(value) ||
        value['model'] != adapter.id ||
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
      text: text,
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
      if (cost > limit) {
        start = i + 1;
        cost = traces = 0;
      }
    }
    for (final (:row, :text, :refs, :question, :answer, :originalCurrent)
        in _pending.skip(start)) {
      if (credentials.any((s) => s.isNotEmpty && text.contains(s)) ||
          !protected.permits(text)) {
        continue;
      }
      if (answer['replay']['trace'] case final Data saved
          when allowTools && term != null && sessionId != null) {
        final events = saved['events'] as String;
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
