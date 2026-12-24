import 'memory/memory_model.dart';
import 'memory/memory_recall.dart';
import 'research.dart';
import 'session.dart';

/// 只随本轮保留，出站消息不附带来源。
class AnswerSources {
  final history = Map<Data, Data>.identity();
  final _sent = <(String, Data)>[];
  final _exposed = <String, int>{};
  final _evidence = <String>{};
  final _chats = <(String, int)>{};
  final _results = <String, void Function()>{};
  Iterable<MemoryItem> available = const [];
  MemoryRecallResult? recalled;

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
    _results[output] = () {
      changed({for (final m in items) m.id: m.revision});
      _chats.addAll(chats);
    };
  }

  void sent(List<Data> prompt, {required bool injected}) {
    if (history.isNotEmpty) {
      // 选窗通常保留原对象，首包有无法对应的回答时保留全部候选来源。
      final unknown = prompt.any(
        (row) => row['role'] == 'assistant' && !history.containsKey(row),
      );
      for (final row in unknown ? history.keys : prompt) {
        final original = history[row];
        if (original == null) continue;
        if (row['content'] case final String text) _sent.add((text, original));
        _exposed.addAll(
          sourceRevisions(
            original.containsKey('exposedMemories')
                ? original['exposedMemories']
                : original['memoryRevisions'],
          ),
        );
      }
      history.clear();
    }
    if (injected && recalled != null) {
      for (final item in recalled!.userMemories) {
        _exposed[item.id] = item.revision;
      }
      changed({for (final m in recalled!.contextMemories) m.id: m.revision});
      recalled = null;
    }
    if (_results.isEmpty) return;
    for (final row in prompt) {
      if (row['role'] == 'tool') _results.remove(row['content'])?.call();
    }
  }

  Data fields(String body) {
    final used = {..._evidence};
    final files = <(String, int)>{};
    final chats = {..._chats};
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
      final revisions = sourceRevisions(
        row.containsKey('exposedMemories')
            ? row['usedMemories']
            : row['memoryRevisions'],
      );
      final refs = {
        ...sourceReferences(row['libraryRefs'], 'version'),
        ...sourceReferences(row['inheritedLibraryRefs'], 'version'),
      };
      final references = {
        ...sourceReferences(row['chatReferences'], 'sentAt'),
        ...sourceReferences(row['readChats'], 'sentAt'),
      };
      if (revisions.isEmpty && refs.isEmpty && references.isEmpty) continue;
      if (!copied(text)) continue;
      used.addAll(revisions.keys);
      files.addAll(refs);
      chats.addAll(references);
    }
    final exposed = sourceRevisions(_exposed);
    return {
      'exposedMemories': exposed,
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
