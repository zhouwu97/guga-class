import 'agent_runtime.dart';
import 'answer_sources.dart';
import 'model_adapter.dart';
import 'research.dart' show SearchPrivacy;
import 'security/repair_privacy.dart';
import 'session.dart';

final class ReasoningReplay {
  static bool _valid(Object? text) =>
      text is String && text.length <= 8192 && text.trim().isNotEmpty;

  static bool sanitize(Data row) {
    if (!row.containsKey('replay')) return false;
    final value = row['replay'];
    if (row['role'] == 'assistant' &&
        value is Map &&
        value.length == 2 &&
        validSourceId(value['model']) &&
        _valid(value['text']) &&
        _answerAllowed(row) &&
        revisions(row) != null) {
      return false;
    }
    row.remove('replay');
    return true;
  }

  static bool _clear(Data row, List<String> flags) =>
      flags.every((key) => !row.containsKey(key) || row[key] == false);

  static bool _answerAllowed(Data a) {
    if (!_clear(a, const [
          'failed',
          'webQuery',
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
        if (key == 'tools') {
          if (name == contextRequestLabel) return false;
        } else if (const {
          ToolSource.publicWeb,
          ToolSource.remote,
          ToolSource.attachment,
          ToolSource.oneShot,
          ToolSource.discovery,
        }.contains(AgentTool.sourceFor(name))) {
          return false;
        }
      }
    }
    return true;
  }

  static bool _allowed(Data q, Data a) =>
      q['role'] == 'user' &&
      !ChatSession.privateInput(q) &&
      _clear(q, const [
        'hasAttachments',
        'hasImages',
        'fromCard',
        'externalTool',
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
  }) {
    if (adapter == null ||
        adapter.reasoningHistory != ReasoningHistory.fill ||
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
    answer['replay'] = {'model': adapter.id, 'text': text};
  }

  final _pending = <({Data row, String text, Map<String, int> refs})>[];

  void collect({
    required ModelAdapter? adapter,
    required Data row,
    required Data question,
    required Data answer,
    required bool Function(String, int) available,
  }) {
    final value = answer['replay'];
    if (adapter == null ||
        adapter.reasoningHistory != ReasoningHistory.fill ||
        value is! Map ||
        value.length != 2 ||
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
    _pending.add((row: row, text: text, refs: refs));
  }

  void project({
    required AnswerSources sources,
    required int limit,
    required Set<String> credentials,
    required SearchPrivacy protected,
  }) {
    // 光是思考就已超限时，整批让位给正文。
    var total = 0;
    for (final item in _pending) {
      total += estimateTokens(item.text);
      if (total > limit) return;
    }
    for (final (:row, :text, :refs) in _pending) {
      if (credentials.any((s) => s.isNotEmpty && text.contains(s)) ||
          !protected.permits(text)) {
        continue;
      }
      row['reasoning_content'] = text;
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
