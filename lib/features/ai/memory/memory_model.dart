import 'package:uuid/uuid.dart';

/// 记忆双层体系（参考 Open WebUI User / Context Memory）。
/// 类型 [MemoryType] 与分类 [MemoryCategory] 为两个独立字段。
enum MemoryType {
  user('核心记忆', '稳定、长期影响回答的个人背景与偏好'),
  context('情景记忆', '特定学科进展、项目历史、阶段决策与短期任务');

  const MemoryType(this.title, this.hint);
  final String title, hint;

  static MemoryType? byName(String? raw) {
    if (raw == null) return null;
    final k = raw.trim().toLowerCase();
    for (final t in values) {
      if (t.name == k || t.title == raw.trim()) return t;
    }
    return null;
  }
}

/// 长期记忆分类。课表和考试安排一律实时查询，不进入记忆。
enum MemoryCategory {
  profile('个人信息', '年级、专业、称呼等长期背景', MemoryType.user, 'user/profile', null),
  preference(
    '学习偏好',
    '复习方式、学科强弱、输出风格等',
    MemoryType.user,
    'user/preferences',
    null,
  ),
  routine('作息习惯', '起床睡觉、午休、空档偏好等', MemoryType.user, 'user/routine', null),
  goal('学习目标', '考试目标、绩点计划、备考方向等', MemoryType.user, 'user/goals', null),
  task('临时任务', '短期提醒，到期后自动失效', MemoryType.context, 'tasks/general', 7),
  topic('学科主题', '某学科复习进展、薄弱点与资料偏好', MemoryType.context, 'study/topics', 180),
  event('阶段事件', '备考里程碑、重要决定与阶段安排', MemoryType.context, 'events/general', 60),
  project('项目方案', '长期项目历史与已讨论方案', MemoryType.context, 'projects/general', 180);

  const MemoryCategory(
    this.title,
    this.hint,
    this.defaultType,
    this.defaultPath,
    this.defaultTtlDays,
  );

  final String title, hint;
  final MemoryType defaultType;
  final String defaultPath;
  final int? defaultTtlDays;

  bool get writableByModel => this != task && this != event;

  MemoryScope get defaultScope => defaultType == MemoryType.user
      ? MemoryScope.global
      : MemoryScope.workspace;

  bool get hasDefaultExpiry => defaultTtlDays != null;

  static MemoryCategory? byName(String? raw) {
    if (raw == null) return null;
    final key = raw.trim().toLowerCase();
    for (final c in values) {
      if (c.name == key || c.title == raw.trim()) return c;
    }
    return null;
  }
}

/// 记忆作用域：默认不同作用域严格隔离，不得跨课表泄漏未授权记忆。
enum MemoryScope {
  global('全局', '跨所有课表生效'),
  workspace('当前课表', '仅在当前课表/学期内生效'),
  session('当前会话', '仅在当前对话内生效，可设期限');

  const MemoryScope(this.title, this.hint);
  final String title, hint;

  static MemoryScope? byName(String? raw) {
    if (raw == null) return null;
    final key = raw.trim().toLowerCase();
    for (final s in values) {
      if (s.name == key || s.title == raw.trim()) return s;
    }
    return null;
  }
}

enum MemorySource {
  manual('手动', 4),
  explicit('明确记住', 4),
  auto('自动', 2),
  periodic('后台整理', 2),
  imported('导入', 3);

  const MemorySource(this.label, this.priority);
  final String label;
  final int priority;

  static MemorySource byName(String? raw) {
    if (raw == null) return MemorySource.manual;
    final key = raw.trim().toLowerCase();
    for (final s in values) {
      if (s.name == key || s.label == raw.trim()) return s;
    }
    return MemorySource.manual;
  }
}

enum MemoryStatus {
  active,
  superseded;

  static MemoryStatus byName(String? raw) =>
      raw == 'superseded' ? MemoryStatus.superseded : MemoryStatus.active;
}

/// 规范化记忆目录路径（例如 `user/preferences`、`study/english/cet4`）。
String normalizeMemoryPath(String? raw, {required MemoryCategory fallback}) {
  if (raw == null || raw.trim().isEmpty) return fallback.defaultPath;
  final segments = raw
      .trim()
      .toLowerCase()
      .replaceAll('\\', '/')
      .split('/')
      .map((s) => s.replaceAll(RegExp(r'[^a-z0-9_\u4e00-\u9fa5-]'), '').trim())
      .where((s) => s.isNotEmpty && s != '.' && s != '..')
      .take(4)
      .toList();
  if (segments.isEmpty) return fallback.defaultPath;
  final joined = segments.join('/');
  return joined.length > 80 ? joined.substring(0, 80) : joined;
}

typedef MemoryEvidenceKey = ({
  String sessionId,
  int timestamp,
  String? messageId,
});

class MemoryEvidence {
  const MemoryEvidence({
    this.sessionId,
    this.messageId,
    this.timestamp,
    this.quote,
    this.reason,
    this.additional = const [],
  });

  factory MemoryEvidence.fromJson(Map<String, dynamic> data) =>
      MemoryEvidence._read(data, true);
  factory MemoryEvidence._read(
    Map data,
    bool includeAdditional,
  ) => MemoryEvidence(
    additional: [
      if (includeAdditional && data['additional'] is List)
        for (final entry in (data['additional'] as List).whereType<Map>())
          MemoryEvidence._read(entry, false),
    ],
    sessionId: data['sessionId'] is String ? data['sessionId'] as String : null,
    messageId: data['messageId'] is String ? data['messageId'] as String : null,
    timestamp: (data['timestamp'] as num?)?.toInt(),
    quote: data['quote'] is String ? (data['quote'] as String).trim() : null,
    reason: data['reason'] is String ? (data['reason'] as String).trim() : null,
  );

  final String? sessionId;
  final String? messageId;
  final int? timestamp;
  final String? quote;
  // 第一段仍用旧字段保存，旧版照常显示来源。其余片段不递归展开。
  final List<MemoryEvidence> additional;
  Iterable<MemoryEvidence> get parts sync* {
    if (quote != null) yield this;
    yield* additional;
  }

  final String? reason;

  Map<String, dynamic> toJson() => {
    if (sessionId != null && sessionId!.isNotEmpty) 'sessionId': sessionId,
    if (messageId != null && messageId!.isNotEmpty) 'messageId': messageId,
    if (timestamp != null) 'timestamp': timestamp,
    if (quote != null && quote!.isNotEmpty) 'quote': quote,
    if (additional.isNotEmpty)
      'additional': [for (final part in additional) part.toJson()],
    if (reason != null && reason!.isNotEmpty) 'reason': reason,
  };
}

class MemoryRevisionEntry {
  const MemoryRevisionEntry({
    required this.revision,
    required this.text,
    required this.updatedAt,
    required this.source,
    this.reason,
  });

  factory MemoryRevisionEntry.fromJson(Map<String, dynamic> data) =>
      MemoryRevisionEntry(
        revision: (data['revision'] as num?)?.toInt() ?? 1,
        text: '${data['text'] ?? ''}'.trim(),
        updatedAt: (data['updatedAt'] as num?)?.toInt() ?? 0,
        source: MemorySource.byName(data['source'] as String?),
        reason: data['reason'] is String ? data['reason'] as String : null,
      );

  final int revision;
  final String text;
  final int updatedAt;
  final MemorySource source;
  final String? reason;

  Map<String, dynamic> toJson() => {
    'revision': revision,
    'text': text,
    'updatedAt': updatedAt,
    'source': source.name,
    if (reason != null && reason!.isNotEmpty) 'reason': reason,
  };
}

/// 最小化删除标记：绝不保存原文，仅保存 ID 与归一化文本摘要哈希，
/// 用于防止周期性审查从旧对话中复活已被用户显式删除的记忆。
class MemoryTombstone {
  const MemoryTombstone({
    required this.id,
    required this.textHash,
    required this.deletedAt,
    this.review = false,
  });

  factory MemoryTombstone.fromJson(Map<String, dynamic> data) =>
      MemoryTombstone(
        id: '${data['id'] ?? ''}',
        textHash: '${data['textHash'] ?? ''}',
        review: data['review'] == true,
        deletedAt: (data['deletedAt'] as num?)?.toInt() ?? 0,
      );

  final String id;
  final String textHash;
  final int deletedAt;
  final bool review;

  Map<String, dynamic> toJson() => {
    'id': id,
    'textHash': textHash,
    'deletedAt': deletedAt,
    if (review) 'review': true,
  };
}

class MemoryItem {
  MemoryItem({
    required this.id,
    this.schemaVersion = currentSchemaVersion,
    MemoryType? type,
    required this.category,
    String? path,
    this.scope = MemoryScope.global,
    this.workspaceId,
    required this.text,
    this.subject,
    this.semanticKey,
    this.semanticValue,
    this.qualifier,
    required this.source,
    this.sessionId,
    this.evidence,
    this.confidence = 0.85,
    required this.created,
    required this.updated,
    this.lastUsedAt,
    this.useCount = 0,
    this.expires,
    this.pinned = false,
    this.important = false,
    this.locked = false,
    this.revision = 1,
    this.status = MemoryStatus.active,
    this.history = const [],
    this.undoItems = const [],
  }) : type = type ?? category.defaultType,
       path = path ?? category.defaultPath;

  static const int currentSchemaVersion = 2;

  factory MemoryItem.create({
    required MemoryCategory category,
    required String text,
    required MemorySource source,
    MemoryType? type,
    String? path,
    MemoryScope scope = MemoryScope.global,
    String? workspaceId,
    String? sessionId,
    String? subject,
    String? semanticKey,
    String? semanticValue,
    String? qualifier,
    MemoryEvidence? evidence,
    double? confidence,
    DateTime? now,
    int? expires,
    bool pinned = false,
    bool important = false,
    bool locked = false,
  }) {
    final ts = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final cleanScope =
        scope == MemoryScope.workspace &&
            (workspaceId == null || workspaceId.isEmpty)
        ? MemoryScope.global
        : scope;
    final resolvedExpires =
        expires ??
        (category == MemoryCategory.task || cleanScope == MemoryScope.session
            ? (now ?? DateTime.now())
                  .add(Duration(days: category.defaultTtlDays ?? 7))
                  .millisecondsSinceEpoch
            : null);
    final effectiveExpires =
        (category == MemoryCategory.task ||
            category == MemoryCategory.event ||
            cleanScope == MemoryScope.session ||
            expires != null)
        ? resolvedExpires
        : null;
    return MemoryItem(
      id: const Uuid().v4(),
      schemaVersion: currentSchemaVersion,
      type: type ?? category.defaultType,
      category: category,
      path: normalizeMemoryPath(path, fallback: category),
      scope: cleanScope,
      workspaceId: cleanScope == MemoryScope.workspace ? workspaceId : null,
      text: text.trim(),
      subject: subject?.trim().isEmpty == true ? null : subject?.trim(),
      semanticKey: semanticKey?.trim().isEmpty == true
          ? null
          : semanticKey?.trim(),
      semanticValue: semanticValue?.trim().isEmpty == true
          ? null
          : semanticValue?.trim(),
      qualifier: qualifier?.trim().isEmpty == true ? null : qualifier?.trim(),
      source: source,
      sessionId: sessionId,
      evidence:
          evidence ??
          (sessionId != null
              ? MemoryEvidence(sessionId: sessionId, timestamp: ts)
              : null),
      confidence:
          (confidence ??
                  (source == MemorySource.manual ||
                          source == MemorySource.explicit
                      ? 1.0
                      : 0.78))
              .clamp(0.0, 1.0),
      created: ts,
      updated: ts,
      expires: effectiveExpires,
      pinned: pinned,
      important: important,
      locked: locked,
      revision: 1,
      status: MemoryStatus.active,
      history: const [],
    );
  }

  /// 无损兼容 v1 旧版 MemoryItem 与 v2 新模型。
  factory MemoryItem.fromJson(Map<String, dynamic> data) {
    final category =
        MemoryCategory.byName(data['category'] as String?) ??
        MemoryCategory.preference;
    final type =
        MemoryType.byName(data['type'] as String?) ?? category.defaultType;
    final scope =
        MemoryScope.byName(data['scope'] as String?) ?? MemoryScope.global;
    final source = MemorySource.byName(data['source'] as String?);
    final rawExpires = (data['expires'] as num?)?.toInt();
    final historyRaw = data['history'];
    final history = <MemoryRevisionEntry>[
      if (historyRaw is List)
        for (final entry in historyRaw)
          if (entry is Map)
            MemoryRevisionEntry.fromJson(Map<String, dynamic>.from(entry)),
    ];
    final evidenceRaw = data['evidence'];
    return MemoryItem(
      id: '${data['id'] ?? ''}',
      schemaVersion: currentSchemaVersion,
      type: type,
      category: category,
      path: normalizeMemoryPath(data['path'] as String?, fallback: category),
      scope: scope,
      workspaceId: data['workspaceId'] is String
          ? data['workspaceId'] as String
          : null,
      text: '${data['text'] ?? ''}'.trim(),
      subject: data['subject'] is String ? data['subject'] as String : null,
      semanticKey: data['key'] is String
          ? data['key'] as String
          : (data['semanticKey'] is String
                ? data['semanticKey'] as String
                : null),
      semanticValue: data['value'] is String
          ? data['value'] as String
          : (data['semanticValue'] is String
                ? data['semanticValue'] as String
                : null),
      qualifier: data['qualifier'] is String
          ? data['qualifier'] as String
          : null,
      source: source,
      sessionId: data['sessionId'] is String
          ? data['sessionId'] as String
          : null,
      evidence: evidenceRaw is Map
          ? MemoryEvidence.fromJson(Map<String, dynamic>.from(evidenceRaw))
          : null,
      confidence:
          ((data['confidence'] as num?)?.toDouble() ??
                  (source == MemorySource.manual ||
                          source == MemorySource.explicit
                      ? 1.0
                      : 0.8))
              .clamp(0.0, 1.0),
      created: (data['created'] as num?)?.toInt() ?? 0,
      updated: (data['updated'] as num?)?.toInt() ?? 0,
      // 旧 lastUsedAt 和 useCount 包含每轮注入总览的曝光，不能当作工具读取。
      lastUsedAt: (data['lastToolReadAt'] as num?)?.toInt(),
      useCount: (data['toolReadCount'] as num?)?.toInt() ?? 0,
      expires: rawExpires,
      pinned: data['pinned'] == true,
      important: data['important'] == true,
      locked: data['locked'] == true,
      revision: ((data['revision'] as num?)?.toInt() ?? 1).clamp(1, 1000000),
      status: MemoryStatus.byName(data['status'] as String?),
      history: history,
    );
  }

  final String id;
  final int schemaVersion;
  final MemoryType type;
  final MemoryCategory category;
  final String path;
  final MemoryScope scope;
  final String? workspaceId;
  final String text;
  final String? subject;
  final String? semanticKey;
  final String? semanticValue;
  final String? qualifier;
  final MemorySource source;
  final String? sessionId;
  final MemoryEvidence? evidence;
  final double confidence;
  final int created;
  final int updated;
  final int? lastUsedAt;
  final int useCount;
  final int? expires;
  final bool pinned;
  final bool important;
  final bool locked;
  final int revision;
  final MemoryStatus status;
  final List<MemoryRevisionEntry> history;
  // 只跟随本机加密库保存一层，绝不放进导出、请求或对话。
  final List<MemoryItem> undoItems;

  bool get isActive => status == MemoryStatus.active;

  // 只有未经修订的自动记录能由单条发言作证，合并后不能只看最后一次证据。
  MemoryEvidenceKey? get originalUserEvidence {
    if (revision != 1 ||
        evidence?.additional.isNotEmpty == true ||
        history.isNotEmpty ||
        source != MemorySource.auto && source != MemorySource.periodic) {
      return null;
    }
    final sid = evidence?.sessionId, stamp = evidence?.timestamp;
    if (sid == null || stamp == null) return null;
    return (sessionId: sid, timestamp: stamp, messageId: evidence?.messageId);
  }

  bool isExpired([DateTime? now]) {
    if (expires == null) return false;
    return (now ?? DateTime.now()).millisecondsSinceEpoch >= expires!;
  }

  MemoryItem copyWith({
    MemoryType? type,
    MemoryCategory? category,
    String? path,
    MemoryScope? scope,
    String? workspaceId,
    bool clearWorkspaceId = false,
    String? text,
    String? subject,
    String? semanticKey,
    String? semanticValue,
    String? qualifier,
    MemorySource? source,
    String? sessionId,
    MemoryEvidence? evidence,
    double? confidence,
    int? created,
    int? updated,
    int? lastUsedAt,
    int? useCount,
    int? expires,
    bool clearExpires = false,
    bool? pinned,
    bool? important,
    bool clearSlots = false,
    List<MemoryItem>? undoItems,
    bool? locked,
    int? revision,
    MemoryStatus? status,
    List<MemoryRevisionEntry>? history,
  }) {
    final nextCategory = category ?? this.category;
    final nextScope = scope ?? this.scope;
    return MemoryItem(
      id: id,
      schemaVersion: currentSchemaVersion,
      type: type ?? this.type,
      category: nextCategory,
      path: path != null
          ? normalizeMemoryPath(path, fallback: nextCategory)
          : (category != null && this.path == this.category.defaultPath
                ? nextCategory.defaultPath
                : this.path),
      scope: nextScope,
      workspaceId: clearWorkspaceId || nextScope != MemoryScope.workspace
          ? null
          : (workspaceId ?? this.workspaceId),
      text: (text ?? this.text).trim(),
      subject: clearSlots ? null : subject ?? this.subject,
      semanticKey: clearSlots ? null : semanticKey ?? this.semanticKey,
      semanticValue: clearSlots ? null : semanticValue ?? this.semanticValue,
      qualifier: clearSlots ? null : qualifier ?? this.qualifier,
      source: source ?? this.source,
      sessionId: sessionId ?? this.sessionId,
      evidence: evidence ?? this.evidence,
      confidence: (confidence ?? this.confidence).clamp(0.0, 1.0),
      created: created ?? this.created,
      updated: updated ?? this.updated,
      lastUsedAt: lastUsedAt ?? this.lastUsedAt,
      useCount: useCount ?? this.useCount,
      expires: clearExpires ? null : (expires ?? this.expires),
      pinned: pinned ?? this.pinned,
      important: important ?? this.important,
      locked: locked ?? this.locked,
      revision: revision ?? this.revision,
      status: status ?? this.status,
      history: history ?? this.history,
      undoItems:
          undoItems ??
          (revision == null || revision == this.revision
              ? this.undoItems
              : const []),
    );
  }

  /// 生成新修订版本并把旧正文写入受限修订历史（最多保留 10 条）。
  MemoryItem withNextRevision({
    required String text,
    required MemorySource source,
    required int updatedAt,
    MemoryCategory? category,
    MemoryType? type,
    String? path,
    MemoryScope? scope,
    String? workspaceId,
    String? sessionId,
    String? subject,
    String? semanticKey,
    String? semanticValue,
    String? qualifier,
    MemoryEvidence? evidence,
    double? confidence,
    int? expires,
    bool clearExpires = false,
    String? reason,
  }) {
    final entry = MemoryRevisionEntry(
      revision: revision,
      text: this.text,
      updatedAt: updated,
      source: this.source,
      reason: reason,
    );
    final nextHistory = [...history, entry];
    if (nextHistory.length > 10) {
      nextHistory.removeRange(0, nextHistory.length - 10);
    }
    return copyWith(
      category: category,
      type: type,
      path: path,
      scope: scope,
      workspaceId: workspaceId,
      text: text,
      subject: subject,
      semanticKey: semanticKey,
      semanticValue: semanticValue,
      qualifier: qualifier,
      source: source,
      sessionId: sessionId,
      evidence: evidence,
      confidence: confidence,
      updated: updatedAt,
      expires: expires,
      clearExpires: clearExpires,
      revision: revision + 1,
      history: nextHistory,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'schemaVersion': schemaVersion,
    'type': type.name,
    'category': category.name,
    'path': path,
    'scope': scope.name,
    if (workspaceId != null && workspaceId!.isNotEmpty)
      'workspaceId': workspaceId,
    'text': text,
    if (subject != null && subject!.isNotEmpty) 'subject': subject,
    if (semanticKey != null && semanticKey!.isNotEmpty) 'key': semanticKey,
    if (semanticValue != null && semanticValue!.isNotEmpty)
      'value': semanticValue,
    if (qualifier != null && qualifier!.isNotEmpty) 'qualifier': qualifier,
    'source': source.name,
    if (sessionId != null && sessionId!.isNotEmpty) 'sessionId': sessionId,
    if (evidence != null) 'evidence': evidence!.toJson(),
    'confidence': confidence,
    'created': created,
    'updated': updated,
    if (lastUsedAt != null) 'lastToolReadAt': lastUsedAt,
    if (useCount > 0) 'toolReadCount': useCount,
    if (expires != null) 'expires': expires,
    if (pinned) 'pinned': true,
    if (important) 'important': true,
    if (locked) 'locked': true,
    'revision': revision,
    if (status != MemoryStatus.active) 'status': status.name,
    if (history.isNotEmpty) 'history': [for (final h in history) h.toJson()],
  };
}

class MemoryDraft {
  const MemoryDraft({
    required this.category,
    required this.text,
    required this.source,
    this.type,
    this.path,
    this.scope = MemoryScope.global,
    this.workspaceId,
    this.subject,
    this.semanticKey,
    this.semanticValue,
    this.qualifier,
    this.evidence,
    this.confidence,
    this.days,
    this.replaces,
    this.reason,
  });

  final MemoryCategory category;
  final String text;
  final MemorySource source;
  final MemoryType? type;
  final String? path;
  final MemoryScope scope;
  final String? workspaceId;
  final String? subject;
  final String? semanticKey;
  final String? semanticValue;
  final String? qualifier;
  final MemoryEvidence? evidence;
  final double? confidence;
  final int? days;
  final String? replaces;
  final String? reason;
}
