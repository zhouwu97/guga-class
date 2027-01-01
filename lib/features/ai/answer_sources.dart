import 'generative_ui/figure_context.dart' show HistoryFigure;
import 'host_message.dart';
import 'memory/memory_model.dart';
import 'memory/memory_recall.dart';
import 'research.dart';
import 'session.dart';
import 'web_history.dart';

/// 按实际发出的消息登记本轮依赖。
class AnswerSources {
  // 页码只按本轮附件目录解释，不能从模型引用、上一轮材料或工具入参恢复。
  final pdfPages = <(int, int)>{};
  Map<int, int> pdfDocuments = const {};
  final history = Map<Data, Data>.identity();
  // 仅当题干随本次投影发出，才给原回答追加提问时的记忆依据。
  final questionSources = Map<Data, QuestionSource>.identity();
  final withheld = Set<Data>.identity();
  Iterable<Data> get visibleHistory => history.entries
      .where((e) => !withheld.contains(e.key))
      .map((e) => e.value);
  final _sent = <(String, Data)>[];
  // 工具轨迹包含中间推理，不能仅凭最终回答没有照抄就认定来源安全。
  final privateInputs = Set<Data>.identity();
  bool _sentPrivateInput = false;
  // 读过历史课表结果后，本轮推理也可能含其中的字段，不能脱离原授权单独留存。
  bool replayedWorkspace = false;
  // 步骤也可能引用原回答的资料。节选历史时仍保留这项来源依赖。
  Data? continuedSteps;
  // 受限追问自身也会标记为私有输入。仅允许在没有装入任何旧回答时接续
  // 本轮公开展示的文字，不给推理记录或工具轨迹重放权限。
  bool get isolatedLesson => !hasWeb && _chats.isEmpty && _sent.isEmpty;

  bool get allowsToolReplay =>
      !_sentPrivateInput &&
      !hasWeb &&
      _chats.isEmpty &&
      !_sent.any((entry) {
        final row = entry.$2;
        return row['externalTool'] == true ||
            row['agentSearch'] == true ||
            row['webQuery'] == true ||
            row['webInContext'] == true ||
            row['contextRead'] == true ||
            row['privateFigures'] == true ||
            // 旧存档可能没有标记，实际入窗的图仍可能带有本机数据。
            HistoryFigure.inMessage(row).any((figure) => figure.bound) ||
            row['libraryRefs'] != null ||
            row['inheritedLibraryRefs'] != null ||
            row['chatReferences'] != null ||
            row['readChats'] != null ||
            row['tools'] is List &&
                (row['tools'] as List).contains(contextRequestLabel);
      });
  bool hasWeb = false;
  bool Function()? historyCurrent;
  // 切回对话时，流式视图也要复核已用来源，不能直接重放后台缓存。
  bool Function()? canResumeReply;
  final _exposed = <String, int>{};
  bool get hasMemory => _exposed.isNotEmpty;
  final _evidence = <String>{};
  final _chats = <(String, int)>{};
  // 仅在完整的工具读取结果真正写入请求后登记。目录、搜索预览和总览仍只跟踪来源。
  final toolReads = <String, int>{};
  final _results =
      <
        String,
        ({Map<String, int> revisions, Iterable<(String, int)> chats, bool read})
      >{};
  final _dependencies = <String>{};
  Map<String, int>? _questionMemories;

  // 只绑定模型提问前实际收到的依据。旧历史的单纯曝光和提问后读取的资料不算。
  void captureQuestion() {
    _questionMemories = {
      for (final id in _dependencies)
        if (_exposed[id] case final revision?) id: revision,
    };
  }

  // 旧记录和已发送的历史也可能用到记忆，即使当前没有直接展示的条目。
  bool get hasMemoryInputs =>
      hasMemory || _dependencies.isNotEmpty || _oldestLegacy != null;
  final replayRevisions = Map<Data, Map<String, int>>.identity();
  final _replayed = <String, int>{};
  final _sentReplay = <String, int>{};
  bool Function(String, int)? replayAllowed;
  bool get replayCurrent => _replayed.entries.every(
    (e) => replayAllowed?.call(e.key, e.value) == true,
  );
  int? _oldestLegacy;
  // 加密文件提交时轮次已关闭，仍需单独核实原始记忆是否存在且可读。
  bool memoryInputsCurrent(int reviewAfter, bool Function(String) accessible) =>
      (_oldestLegacy == null || _oldestLegacy! > reviewAfter) &&
      _dependencies.every(accessible);
  bool memoriesCurrent(int reviewAfter, bool Function(String) accessible) =>
      memoryInputsCurrent(reviewAfter, accessible) &&
      _sentReplay.entries.every(
        (e) => replayAllowed?.call(e.key, e.value) == true,
      );
  Iterable<MemoryItem> available = const [];
  MemoryRecallResult? recalled;
  // 看过目录只约束原生回放，不算读过正文。总览里的记忆由 _exposed 按版本核对。
  final listedChats = <String>{}, listedFiles = <String>{};
  bool replayedTitles = false;
  bool Function(Data)? directoryAllowed;

  // 仅拒绝记忆时使用。自动保存和周期整理的证据时间是用户发言时间。
  final localOrigins = <String, ({int index, MemoryEvidenceKey evidence})>{};
  void locateEvidence(ChatSession session, int? scene) {
    final start = session.conversationStart(scene) ?? session.historyFrom;
    final byTime = <(int, String?), int>{};
    for (var i = start; i < session.messages.length - 1; i++) {
      final row = session.messages[i];
      final stamp = row['sentAt'];
      if (!row.containsKey('continues') &&
          row['role'] == 'user' &&
          stamp is int &&
          stamp > 0) {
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

  // 首包即使遭到协议拒绝，已写出的来源也不能撤销。另存原投影的配对和
  // 证据身份，供缩窗或改用文本协议后补选，不把首包选窗的下标用于重试。
  final _earlier =
      Map<
        Data,
        ({Data question, Data original, bool private, List<Data> users})
      >.identity();

  void rememberEarlier(List<Data> prior) {
    for (var i = 1; i < prior.length; i++) {
      final answer = prior[i], question = prior[i - 1];
      final original = history[answer];
      if (original == null ||
          answer['role'] != 'assistant' ||
          question['role'] != 'user' ||
          answer['content'] is! String ||
          answer['content'] == unavailableAnswer ||
          question['content'] is! String ||
          (question['content'] as String).startsWith(hostMarker) ||
          withheld.contains(answer)) {
        continue;
      }
      final users = _required[i]?.users;
      if (users != null && users.any((index) => index < 0 || index >= i)) {
        continue;
      }
      _earlier[answer] = (
        question: question,
        original: original,
        private: privateInputs.contains(question),
        users: users == null
            ? const []
            : [for (final index in users) prior[index]],
      );
    }
  }

  bool allowEarlier(Data question, Data answer, Set<Data> selected) {
    final pair = _earlier[answer];
    return pair != null &&
        identical(pair.question, question) &&
        pair.users.every(selected.contains);
  }

  void requireOriginals(int position, Data row, Set<int> users) {
    if (users.contains(-1)) {
      _withhold(row);
    } else if (users.isNotEmpty) {
      _required[position] = (original: position, users: users);
    }
  }

  void _withhold(Data row) {
    _earlier.remove(row);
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
    bool read = true,
  ]) {
    _results[output] = (
      read: read,
      revisions: {for (final m in items) m.id: m.revision},
      chats: chats,
    );
  }

  void repeatedResult(String original, String sent) {
    if (_results[original] case final refs?) _results[sent] = refs;
  }

  // 发送前绑定实际入窗的依据。仅接触过的历史记忆仍参与撤权核验。
  void Function() prepare(
    List<Data> prompt, {
    required bool injected,
    Iterable<MemoryItem> stateMemories = const [],
    bool replay = false,
    List<Data> earlier = const [],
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
    final steps = continuedSteps;
    if (steps != null && !rows.any((pair) => identical(pair.$2, steps))) {
      rows.add(({'content': ''}, steps));
    }
    var privateEarlier = false;
    if (earlier.isNotEmpty) {
      final registered = Set<Data>.identity()
        ..addAll(_sent.map((e) => e.$2))
        ..addAll(rows.map((e) => e.$2));
      for (var i = 1; i < earlier.length; i += 2) {
        final answer = earlier[i];
        final pair = _earlier[answer];
        if (pair == null ||
            !identical(pair.question, earlier[i - 1]) ||
            !registered.add(pair.original)) {
          continue;
        }
        privateEarlier |= pair.private;
        // 节选只包含正文，不能按原行上的思考或工具轨迹追加授权依赖。
        rows.add(({'content': answer['content']}, pair.original));
      }
    }
    for (final (row, original) in rows) {
      if (replay && row['reasoning_content'] != null) {
        final refs = replayRevisions[row];
        if (refs != null) {
          _dependencies.addAll(refs.keys);
          _replayed.addAll(refs);
        }
      }
      _dependencies.addAll(
        usedRevisions(questionSources[original]?.row ?? original).keys,
      );
      final stamp = original['memoryAt'];
      if (!original.containsKey('exposedMemories') &&
          original['memoryRevisions'] != null &&
          stamp is int &&
          (_oldestLegacy == null || stamp < _oldestLegacy!)) {
        _oldestLegacy = stamp;
      }
    }
    _dependencies.addAll(stateMemories.map((m) => m.id));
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
      _sentPrivateInput |= privateEarlier;
      if (privateInputs.isNotEmpty) {
        _sentPrivateInput |= prompt.any(privateInputs.contains);
        privateInputs.clear();
      }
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
        // 已写出的思考仍会出现在兼容重试和本轮后续请求里，直到本轮结束都要核版本。
        _sentReplay.addAll(_replayed);
        _replayed.clear();
        replayRevisions.clear();
      }
      withheld.clear();
      for (final item in stateMemories) {
        // 本轮已经读到的更新提议版本优先于原先的状态。
        if ((_exposed[item.id] ?? 0) < item.revision) {
          _exposed[item.id] = item.revision;
        }
      }
      if (recall != null) {
        for (final item in recall.userMemories) {
          _exposed[item.id] = item.revision;
        }
        changed({for (final m in recall.contextMemories) m.id: m.revision});
        recalled = null;
      }
      for (final result in results.values) {
        changed(result.revisions);
        if (result.read) toolReads.addAll(result.revisions);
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
      // 复述普通讲解或用户手填的文字，不继承同一行中题干和选项的依据。
      final card = questionSources[row];
      if (card != null && card.modelText.any(copied)) {
        used.addAll(usedRevisions(card.row).keys);
      }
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
      if (!copied(text)) continue;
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
      if (studyPageReferences(body, pdfPages) case final pages?) ...{
        'studyPages': pages,
        if (pdfDocuments.isNotEmpty)
          'studyDocuments': [
            for (final file in pages.map((p) => p.first).toSet())
              if (pdfDocuments[file] case final document?) [file, document],
          ],
      },
      if (web.isNotEmpty) 'inheritedWebSources': web.values.toList(),
      'exposedMemories': exposed,
      if (_questionMemories != null && exposed.isNotEmpty)
        'questionMemories': _questionMemories,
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
