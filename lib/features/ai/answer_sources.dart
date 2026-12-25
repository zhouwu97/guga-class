import 'host_message.dart';
import 'memory/memory_model.dart';
import 'memory/memory_recall.dart';
import 'research.dart';
import 'session.dart';
import 'web_history.dart';

/// 按实际发出的消息登记本轮依赖。
class AnswerSources {
  final history = Map<Data, Data>.identity();
  final withheld = Set<Data>.identity();
  // 用户明确要求转换上一条回答时，即使改写后一个字都不相同，
  // 也继承实际入窗原件的依赖。此引用只在本轮有效。
  Data? transformationSource;
  Iterable<Data> get visibleHistory => history.entries
      .where((e) => !withheld.contains(e.key))
      .map((e) => e.value);
  final _sent = <(String, Data)>[];
  bool hasWeb = false;
  bool Function()? chatsCurrent;
  final _exposed = <String, int>{};
  bool get hasMemory => _exposed.isNotEmpty;
  final _evidence = <String>{};
  final _chats = <(String, int)>{};
  final _results =
      <String, ({Map<String, int> revisions, Iterable<(String, int)> chats})>{};
  final _dependencies = <String>{};
  final replayRevisions = Map<Data, Map<String, int>>.identity();
  final _replayed = <String, int>{};
  bool Function(String, int)? replayAllowed;
  bool get replayCurrent => _replayed.entries.every(
    (e) => replayAllowed?.call(e.key, e.value) == true,
  );
  int? _oldestLegacy;
  bool memoriesCurrent(int reviewAfter, bool Function(String) accessible) =>
      (_oldestLegacy == null || _oldestLegacy! > reviewAfter) &&
      _dependencies.every(accessible);
  Iterable<MemoryItem> available = const [];
  MemoryRecallResult? recalled;

  // 仅拒绝记忆时使用。自动保存和周期整理的证据时间是用户发言时间。
  final localOrigins = <String, ({int index, MemoryEvidenceKey evidence})>{};
  void locateEvidence(ChatSession session, int? scene) {
    final start = session.conversationStart(scene) ?? session.historyFrom;
    final byTime = <(int, String?), int>{};
    for (var i = start; i < session.messages.length - 1; i++) {
      final row = session.messages[i];
      final stamp = row['sentAt'];
      if (row['role'] == 'user' && stamp is int && stamp > 0) {
        byTime[(stamp, 'm$i')] = i;
        // 未登记消息编号时，同一毫秒有多条原话就无法确定来源。
        byTime.update((stamp, null), (_) => -1, ifAbsent: () => i);
      }
    }
    for (final m in available) {
      final evidence = m.originalUserEvidence;
      if (evidence == null || evidence.sessionId != session.id) continue;
      final index = byTime[(evidence.timestamp, evidence.messageId)];
      if (index != null && index >= 0) {
        localOrigins[m.id] = (index: index, evidence: evidence);
      }
    }
  }

  // 后续包会重新解码首包，跨包只保留历史区内的位置。
  final _required = <int, ({int original, Set<int> users})>{};
  void requireOriginals(int position, Data row, Set<int> users) {
    if (users.contains(-1)) {
      _withhold(row);
    } else if (users.isNotEmpty) {
      _required[position] = (original: position, users: users);
    }
  }

  void _withhold(Data row) {
    row.remove('reasoning_content');
    row['content'] = unavailableAnswer;
    withheld.add(row);
  }

  void narrowHistory(
    List<Data> prior,
    List<Data> selected,
    void Function(int)? withholdFigure,
  ) {
    if (_required.isEmpty) return;
    final positions = {for (final (i, row) in selected.indexed) row: i};
    final previous = Map.of(_required);
    _required.clear();
    for (final entry in previous.entries) {
      final row = prior[entry.key];
      final position = positions[row];
      if (position == null) continue;
      final (:original, :users) = entry.value;
      final retained = {for (final i in users) ?positions[prior[i]]};
      if (retained.length != users.length) {
        _withhold(row);
        withholdFigure?.call(original);
      } else {
        _required[position] = (original: original, users: retained);
      }
    }
  }

  void changed(Map<String, int> revisions) {
    _exposed.addAll(revisions);
    _evidence.addAll(revisions.keys);
  }

  // 工具成功后仍可能撤权、取消或超预算，等实际写出结果再登记。
  void result(
    String output,
    Iterable<MemoryItem> items, [
    Iterable<(String, int)> chats = const [],
  ]) {
    _results[output] = (
      revisions: {for (final m in items) m.id: m.revision},
      chats: chats,
    );
  }

  // 发送前绑定实际入窗的依据。仅接触过的历史记忆仍参与撤权核验。
  void Function() prepare(
    List<Data> prompt, {
    required bool injected,
    bool replay = false,
  }) {
    final unknown =
        history.isNotEmpty &&
        prompt.any(
          (row) => row['role'] == 'assistant' && !history.containsKey(row),
        );
    final rows = [
      for (final row in unknown ? history.keys : prompt)
        if (history[row] case final original? when !withheld.contains(row))
          (row, original),
    ];
    for (final (row, original) in rows) {
      if (replay && row['reasoning_content'] != null) {
        final refs = replayRevisions[row];
        if (refs != null) {
          _dependencies.addAll(refs.keys);
          _replayed.addAll(refs);
        }
      }
      _dependencies.addAll(usedRevisions(original).keys);
      final stamp = original['memoryAt'];
      if (!original.containsKey('exposedMemories') &&
          original['memoryRevisions'] != null &&
          stamp is int &&
          (_oldestLegacy == null || stamp < _oldestLegacy!)) {
        _oldestLegacy = stamp;
      }
    }
    final recall = injected ? recalled : null;
    if (recall != null) _dependencies.addAll(recall.all.map((m) => m.id));
    final results = {
      for (final row in prompt)
        if (row['role'] == 'tool')
          if (_results[row['content']] case final result?)
            row['content']: result,
    };
    for (final result in results.values) {
      _dependencies.addAll(result.revisions.keys);
    }
    return () {
      for (final (row, original) in rows) {
        if (row['content'] case final String text) {
          final web = hasWebHistory(original);
          if (web) hasWeb = true;
          _sent.add((
            web ? webHistoryBody(stripHostMarker(text)) : text,
            original,
          ));
        }
        _exposed.addAll(
          sourceRevisions(
            original.containsKey('exposedMemories')
                ? original['exposedMemories']
                : original['memoryRevisions'],
          ),
        );
      }
      history.clear();
      if (replayRevisions.isNotEmpty) {
        _exposed.addAll(_replayed);
        // 工具往返和兼容重发仍会携带首包的推理，保留版本约束直到本轮结束。
        replayRevisions.clear();
      }
      withheld.clear();
      if (recall != null) {
        for (final item in recall.userMemories) {
          _exposed[item.id] = item.revision;
        }
        changed({for (final m in recall.contextMemories) m.id: m.revision});
        recalled = null;
      }
      for (final result in results.values) {
        changed(result.revisions);
        _chats.addAll(result.chats);
      }
      for (final key in results.keys) {
        _results.remove(key);
      }
    };
  }

  Data fields(String body) {
    final used = {..._evidence};
    final files = <(String, int)>{};
    final chats = {..._chats};
    final web = <String, Data>{};
    if (_exposed.isNotEmpty) {
      final terms = memorySearchTerms(body);
      for (final m in available) {
        if (_exposed.containsKey(m.id) &&
            !used.contains(m.id) &&
            memorySearchTerms(m.text).any(terms.contains)) {
          used.add(m.id);
        }
      }
    }
    late final copied = SearchPrivacy.passageMatcher(body);
    for (final (text, row) in _sent) {
      final revisions = usedRevisions(row);
      final refs = {
        ...sourceReferences(row['libraryRefs'], 'version'),
        ...sourceReferences(row['inheritedLibraryRefs'], 'version'),
      };
      final references = chatSources(row);
      final online = hasWebHistory(row);
      if (!online && revisions.isEmpty && refs.isEmpty && references.isEmpty) {
        continue;
      }
      if (!identical(row, transformationSource) && !copied(text)) continue;
      if (online) {
        for (final ref in webReferences(row)) {
          if (web.length == 16) break;
          web[ref['url']] = ref;
        }
      }
      used.addAll(revisions.keys);
      files.addAll(refs);
      chats.addAll(references);
    }
    final exposed = sourceRevisions(_exposed);
    return {
      if (web.isNotEmpty) 'inheritedWebSources': web.values.toList(),
      'exposedMemories': exposed,
      if (exposed.isNotEmpty) 'memoryRevisions': exposed,
      'usedMemories': {
        for (final id in used)
          if (exposed[id] case final version?) id: version,
      },
      if (files.isNotEmpty)
        'inheritedLibraryRefs': [
          for (final (id, version) in files) {'id': id, 'version': version},
        ],
      if (chats.isNotEmpty)
        'readChats': [
          for (final (id, stamp) in chats)
            if (validSourceId(id) && stamp > 0) {'id': id, 'sentAt': stamp},
        ],
    };
  }
}
