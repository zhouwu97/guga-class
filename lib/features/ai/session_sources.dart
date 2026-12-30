part of 'session.dart';

// disabled 仅表示设置明确关闭。临时拒绝、待授权和读取失败仍用 paused。
enum SourceAccess { available, paused, disabled, deleted }

// 估算时假设已登记的来源均可用，缺失编号的旧记录仍不能发送。
bool _allAvailable(Data row) {
  if ((row['chatReferences'] != null || row['readChats'] != null) &&
      chatSources(row).isEmpty) {
    return false;
  }
  if (row['exposedMemories'] is! Map &&
      (row['memoryOrigin'] != null || row['memories'] != null) &&
      row['memoryRevisions'] is! Map) {
    return false;
  }
  return true;
}

bool validSourceId(Object? id) {
  if (id is! String || id.isEmpty) return false;
  var length = 0;
  for (final r in id.runes) {
    if (++length > 64 ||
        r < 0x20 ||
        r >= 0x7f && r <= 0x9f ||
        String.fromCharCode(r).trim().isEmpty) {
      return false;
    }
  }
  return true;
}

bool _validRevision(MapEntry entry) =>
    validSourceId(entry.key) && entry.value is int && entry.value > 0;

Map<String, int> sourceRevisions(Object? raw) => {
  if (raw is Map)
    for (final entry in raw.entries)
      if (_validRevision(entry)) entry.key as String: entry.value as int,
};

Map<String, int> usedRevisions(Data row) => sourceRevisions(
  row.containsKey('exposedMemories')
      ? row['usedMemories'] ?? row['exposedMemories']
      : row['memoryRevisions'],
);

Set<(String, int)> sourceReferences(Object? raw, String field) => {
  if (raw is List)
    for (final row in raw)
      if (row is Map &&
          validSourceId(row['id']) &&
          row[field] is int &&
          row[field] > 0)
        (row['id'] as String, row[field] as int),
};

Set<(String, int)> chatSources(Data row) => {
  ...sourceReferences(row['chatReferences'], 'sentAt'),
  ...sourceReferences(row['readChats'], 'sentAt'),
};

Data summaryDependencies(
  Iterable<Data> rows, {
  Map<String, int> replayed = const {},
  Set<String> workspaceTools = const {},
}) {
  final exposed = <String, int>{}, used = <String, int>{};
  // 思考与参数可能使用正文未提及的资料。只继承版本与权限，不保存轨迹本身。
  final revisions = <String, int>{...replayed};
  final queries = <String>{...workspaceTools};
  final files = <(String, int)>{}, chats = <(String, int)>{};
  final web = <String, Data>{};
  var online = false;
  for (final row in rows) {
    exposed.addAll(
      sourceRevisions(row['exposedMemories'] ?? row['memoryRevisions']),
    );
    used.addAll(usedRevisions(row));
    revisions.addAll(sourceRevisions(row['replayMemories']));
    if (row['workspaceTools'] case final List tools) {
      queries.addAll(tools.whereType<String>().where(toolNames.containsKey));
    }
    files.addAll(sourceReferences(row['libraryRefs'], 'version'));
    files.addAll(sourceReferences(row['inheritedLibraryRefs'], 'version'));
    chats.addAll(chatSources(row));
    if (!hasWebHistory(row)) continue;
    online = true;
    for (final ref in webReferences(row)) {
      if (web.length == 16) break;
      web.putIfAbsent(
        ref['url'],
        () => {'title': ref['title'], 'url': ref['url']},
      );
    }
  }
  exposed.addAll(revisions);
  used.addAll(revisions);
  if (exposed.isEmpty &&
      files.isEmpty &&
      chats.isEmpty &&
      !online &&
      queries.isEmpty) {
    return const {};
  }
  return {
    'exposedMemories': exposed,
    'usedMemories': {for (final id in used.keys) id: exposed[id]},
    if (revisions.isNotEmpty) 'replayMemories': revisions,
    if (queries.isNotEmpty) 'workspaceTools': queries.toList(),
    if (files.isNotEmpty)
      'libraryRefs': [
        for (final (id, version) in files) {'id': id, 'version': version},
      ],
    if (chats.isNotEmpty)
      'readChats': [
        for (final (id, stamp) in chats) {'id': id, 'sentAt': stamp},
      ],
    if (online) 'webSources': web.values.toList(),
  };
}

// 摘要不能像单条旧回答一样丢弃损坏的字段后继续使用。
bool _validSummarySources(Data data) {
  final exposed = data['exposedMemories'], used = data['usedMemories'];
  if (exposed is! Map ||
      used is! Map ||
      !exposed.entries.every(_validRevision) ||
      !used.entries.every(
        (e) => _validRevision(e) && exposed[e.key] == e.value,
      )) {
    return false;
  }
  if (data.containsKey('replayMemories')) {
    final refs = data['replayMemories'];
    if (refs is! Map ||
        refs.isEmpty ||
        !refs.entries.every(
          (e) => _validRevision(e) && used[e.key] == e.value,
        )) {
      return false;
    }
  }
  if (data.containsKey('workspaceTools')) {
    final names = data['workspaceTools'];
    if (names is! List ||
        names.isEmpty ||
        !names.every(toolNames.containsKey)) {
      return false;
    }
  }
  for (final (key, field) in const [
    ('libraryRefs', 'version'),
    ('readChats', 'sentAt'),
  ]) {
    if (!data.containsKey(key)) continue;
    final refs = data[key];
    if (refs is! List ||
        refs.isEmpty ||
        sourceReferences(refs, field).length != refs.length ||
        refs.any((r) => r.length != 2)) {
      return false;
    }
  }
  if (data.containsKey('webSources')) {
    final refs = data['webSources'];
    final clean = webReferences(data);
    if (refs is! List || clean.length != refs.length) return false;
    for (final (i, r) in refs.indexed) {
      if (r is! Map ||
          r.length != 2 ||
          clean[i]['title'] != r['title'] ||
          clean[i]['url'] != r['url']) {
        return false;
      }
    }
  }
  return (exposed.isNotEmpty || data.length > 2) &&
      data.keys.every(
        const {
          'exposedMemories',
          'usedMemories',
          'replayMemories',
          'workspaceTools',
          'libraryRefs',
          'readChats',
          'webSources',
        }.contains,
      );
}

bool _sanitizeSources(Data message) {
  var changed = ReasoningReplay.sanitize(message);
  final assistant = message['role'] == 'assistant';
  if (message.containsKey('exposedMemories') ||
      message.containsKey('usedMemories')) {
    final exposed = message['exposedMemories'];
    final used = message.containsKey('usedMemories')
        ? message['usedMemories']
        : const {};
    if (!assistant ||
        exposed is! Map ||
        used is! Map ||
        !exposed.entries.every(_validRevision) ||
        !used.entries.every(_validRevision) ||
        !used.keys.every(exposed.containsKey)) {
      // 新格式标记必须和完整的来源一起保留，否则退回旧版核验。
      message.remove('exposedMemories');
      message.remove('usedMemories');
      message.remove('replay');
      changed = true;
    } else if (used.keys.any((id) => used[id] != exposed[id])) {
      message['usedMemories'] = {
        for (final id in used.keys) id as String: exposed[id] as int,
      };
      changed = true;
    }
  }
  for (final (field, key) in const [
    ('inheritedLibraryRefs', 'version'),
    ('readChats', 'sentAt'),
  ]) {
    if (!message.containsKey(field)) continue;
    final raw = message[field];
    final refs = sourceReferences(raw, key);
    if (!assistant || refs.isEmpty) {
      message.remove(field);
      changed = true;
    } else if (raw is List &&
        (refs.length != raw.length || raw.any((r) => r.length != 2))) {
      message[field] = [
        for (final (id, value) in refs) {'id': id, key: value},
      ];
      changed = true;
    }
  }
  return changed;
}

/// 清理单条消息中的敏感记忆引用正文与可选的内部协议块。
/// 记忆引用仅持久化 ID 与非敏感元信息（类别/作用域/类型），展示时按 ID 从加密记忆库读取。
bool sanitizeSessionMessage(
  Data message, {
  String Function(String)? stripInternalProtocol,
}) {
  var changed = _sanitizeSources(message);
  if (message['role'] == 'assistant' &&
      message['content'] is String &&
      stripInternalProtocol != null) {
    final original = message['content'] as String;
    final cleaned = stripInternalProtocol(original);
    if (cleaned != original) {
      message['content'] = cleaned;
      changed = true;
    }
  }
  if (message['role'] == 'assistant' &&
      stripInternalProtocol != null &&
      message['reasoning'] is String) {
    final clean = stripInternalProtocol(message['reasoning']);
    if (clean != message['reasoning']) {
      message['reasoning'] = clean;
      changed = true;
    }
  }
  if (message['memories'] is List) {
    final rawList = message['memories'] as List;
    final sanitized = <Data>[];
    for (final entry in rawList) {
      if (entry is! Map) {
        changed = true;
        continue;
      }
      final id = entry['id'] is String ? (entry['id'] as String).trim() : '';
      if (id.isEmpty) {
        changed = true;
        continue;
      }
      if (entry.containsKey('text')) changed = true;
      final item = <String, dynamic>{
        'id': id,
        if (entry['category'] is String &&
            (entry['category'] as String).trim().isNotEmpty)
          'category': (entry['category'] as String).trim(),
        if (entry['type'] is String &&
            (entry['type'] as String).trim().isNotEmpty)
          'type': (entry['type'] as String).trim(),
        if (entry['scope'] is String &&
            (entry['scope'] as String).trim().isNotEmpty)
          'scope': (entry['scope'] as String).trim(),
      };
      sanitized.add(item);
    }
    message['memories'] = sanitized;
  }
  return changed;
}
