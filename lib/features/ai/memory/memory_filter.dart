import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import 'memory_model.dart';

// 同一接收方、同一次 PDF 追问也不能引用明确的凭据或个人身份信息。
final _prefixedKey = RegExp(
  r'\b(?:sk|pk|rk|ak|ghp|gho|ghu|glpat)-[A-Za-z0-9_-]{10,}\b',
);
final _privateDetails = <RegExp>[
  // 密码 / 口令
  RegExp(
    r'我的?(?:密码|口令|验证码|令牌|证件号)(?!学)|\bmy (?:password|passcode|token)\b',
    caseSensitive: false,
  ),
  // API Key / Bearer Token / 常见密钥前缀
  RegExp(r'\bAIza[A-Za-z0-9_-]{20,}\b'),
  RegExp(r'\bBearer\s+[A-Za-z0-9._-]{12,}\b', caseSensitive: false),
  RegExp(
    r'(?:api[\s_-]?key|access[\s_-]?token|secret[\s_-]?key|私钥|密钥)\s*(?:是|为|:|：|=)?\s*[A-Za-z0-9._-]{6,}',
    caseSensitive: false,
  ),
  // 学号
  RegExp(
    r'(?:学号|学生证号|student[\s_-]?id)\s*(?:是|为|:|：|=)?\s*[A-Za-z0-9]{5,}',
    caseSensitive: false,
  ),
  // 中国居民身份证号（18 位）或明确标注身份证
  RegExp(
    r'(?<!\d)[1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dXx](?!\d)',
  ),
  RegExp(r'身份证(?:号|号码)?\s*(?:是|为|:|：|=)?\s*\d{15,18}[\dXx]?'),
  // 中国大陆 11 位手机号或明确标注手机号
  RegExp(r'(?<!\d)1[3-9]\d{9}(?!\d)'),
  RegExp(r'(?:手机号|手机号码|联系电话|电话号码)\s*(?:是|为|:|：|=)?\s*\d{7,}'),
  // 具体住址（门牌/宿舍号/省市区+路街小区楼室）
  RegExp(r'(?:家庭住址|具体住址|详细地址|居住地址|收货地址|现住址|门牌号|宿舍号)\s*(?:是|为|:|：|=)?\s*\S{2,}'),
];

// “区域”中的“区”不是行政区后缀。仅在同一对话的摘录中区分，长期记忆仍从严。
RegExp _address(String district) => RegExp(
  r'[\u4e00-\u9fa5]{2,}'
  '(?:省|市|$district|县)'
  r'[\u4e00-\u9fa50-9A-Za-z\-]{2,}(?:路|街|道|巷|弄|小区|花园|公寓|大厦|号院|栋|幢|单元|室|号楼)',
);
final _quoteAddress = _address('区(?!域)');

bool containsPrivateDetails(String text) =>
    _privateDetails.any((pattern) => pattern.hasMatch(text)) ||
    _quoteAddress.hasMatch(text) ||
    _prefixedKey
        .allMatches(text)
        .any((m) => !text.startsWith('sk-', m.start) || m.end - m.start >= 35);

// 存入长期记忆时维持原有的保守范围。教材中的变量名或独立长数值
// 不能单独令同一场对话刚展示的整段讲解消失。
final _forbiddenPatterns = <RegExp>[
  ..._privateDetails,
  _address('区'),
  _prefixedKey,
  RegExp(
    r'(?:密码(?!学)|口令|解锁码|pin码|验证码|令牌|证件号|password|passwd|pwd|verification code|one[- ]time code|otp|token)\s*(?:是|为|:|：|=|\bis\b)?\s*[^\s，。；,;]{2,}',
    caseSensitive: false,
  ),
  // 支付卡号的连续数字或分组格式。
  RegExp(r'(?<!\d)(?:\d[ \-]?){12,18}\d(?!\d)'),
];

// 没有原话的旧式直接导入也不能写入转述或推测。对话来源统一在 personalEvidence 核对上下文。
bool containsSensitiveMemory(String text) =>
    _forbiddenPatterns.any((pattern) => pattern.hasMatch(text));

bool usableMemory(MemoryItem item) =>
    item.category != MemoryCategory.task &&
    item.category != MemoryCategory.event &&
    !containsForbiddenMemory(item.text);

bool containsForbiddenMemory(String text) {
  final s = text.trim();
  return s.isEmpty || s.length > 240 || containsSensitiveMemory(s);
}

String normalizeMemoryText(String text) => text.toLowerCase().replaceAll(
  RegExp(r'''[\s，。！？、；：""''（）()\[\]【】,.!?;:\-—~·]+'''),
  '',
);

/// 对归一化记忆文本计算 SHA-256 摘要，用于删除标记（绝不落盘原文）。
Future<String> computeMemoryTextHash(String text) async {
  final digest = await Sha256().hash(utf8.encode(normalizeMemoryText(text)));
  return [
    for (final b in digest.bytes) b.toRadixString(16).padLeft(2, '0'),
  ].join();
}

/// 同步确定性指纹（FNV-1a 64-bit 变体双 32 位哈希），用于同步场景判重与 tombstone 比对。
String syncMemoryTextFingerprint(String text) {
  final bytes = utf8.encode(normalizeMemoryText(text));
  var h1 = 0x811c9dc5;
  var h2 = 0x9e3779b9;
  for (final b in bytes) {
    h1 ^= b;
    h1 = (h1 * 0x01000193) & 0xffffffff;
    h2 ^= (b + 0x55) & 0xff;
    h2 = (h2 * 0x01000193) & 0xffffffff;
  }
  return '${h1.toRadixString(16).padLeft(8, '0')}${h2.toRadixString(16).padLeft(8, '0')}';
}

Set<String> memoryTokens(String text) {
  final norm = normalizeMemoryText(text);
  final tokens = <String>{};
  for (final m in RegExp(r'[a-z0-9]+').allMatches(norm)) {
    tokens.add(m.group(0)!);
  }
  final cjk = norm.replaceAll(RegExp(r'[^\u4e00-\u9fa5]'), '');
  if (cjk.length == 1) {
    tokens.add(cjk);
  } else {
    for (var i = 0; i < cjk.length - 1; i++) {
      tokens.add(cjk.substring(i, i + 2));
    }
  }
  return tokens;
}

List<String> memoryTokenList(String text) {
  final norm = normalizeMemoryText(text);
  final tokens = <String>[];
  for (final m in RegExp(r'[a-z0-9]+').allMatches(norm)) {
    tokens.add(m.group(0)!);
  }
  final cjk = norm.replaceAll(RegExp(r'[^\u4e00-\u9fa5]'), '');
  if (cjk.length == 1) {
    tokens.add(cjk);
  } else {
    for (var i = 0; i < cjk.length - 1; i++) {
      tokens.add(cjk.substring(i, i + 2));
    }
  }
  return tokens;
}

double memorySimilarity(String a, String b) {
  final na = normalizeMemoryText(a);
  final nb = normalizeMemoryText(b);
  if (na.isEmpty || nb.isEmpty) return 0;
  if (na == nb) return 1;
  if (na.contains(nb) || nb.contains(na)) {
    final shorter = na.length < nb.length ? na.length : nb.length;
    final longer = na.length > nb.length ? na.length : nb.length;
    return (shorter / longer).clamp(0.75, 0.99);
  }
  final ta = memoryTokens(a);
  final tb = memoryTokens(b);
  if (ta.isEmpty || tb.isEmpty) return 0;
  final common = ta.intersection(tb).length;
  return (2 * common) / (ta.length + tb.length);
}

bool _sameScope(MemoryItem existing, MemoryDraft draft) {
  if (existing.scope != draft.scope) return false;
  if (existing.scope == MemoryScope.workspace &&
      existing.workspaceId != draft.workspaceId) {
    return false;
  }
  return true;
}

class MemoryConsolidationResult {
  const MemoryConsolidationResult({
    required this.items,
    this.saved,
    this.previous,
    this.updatedExisting = false,
    this.rejected = false,
    this.blockedByLock = false,
    this.blockedByTombstone = false,
    this.rejectReason,
  });

  final List<MemoryItem> items;
  final MemoryItem? saved;
  final MemoryItem? previous;
  final bool updatedExisting;
  final bool rejected;
  final bool blockedByLock;
  final bool blockedByTombstone;
  final String? rejectReason;
}

/// 手写和兼容导入只认指定编号、已有结构字段及同文，不从正文推断替换关系。
MemoryConsolidationResult consolidateMemory(
  List<MemoryItem> current,
  MemoryDraft draft, {
  String? sessionId,
  DateTime? now,
  List<MemoryTombstone> tombstones = const [],
  int reviewAfter = 0,
  bool allowOverwriteLocked = false,
  bool freshStatement = false,
}) {
  final clock = now ?? DateTime.now();
  final active = [
    for (final item in current)
      if (item.isActive && !item.isExpired(clock)) item,
  ];
  final cleanText = draft.text.trim();
  if (containsForbiddenMemory(cleanText) ||
      [
        draft.evidence?.quote,
        draft.path,
      ].whereType<String>().any(containsForbiddenMemory)) {
    return MemoryConsolidationResult(
      items: active,
      rejected: true,
      rejectReason: '包含敏感或超长内容',
    );
  }
  final isAutoLike =
      draft.source == MemorySource.auto ||
      draft.source == MemorySource.periodic;
  if (isAutoLike &&
      (draft.evidence?.quote == null ||
          draft.evidence?.timestamp == null ||
          draft.category == MemoryCategory.task ||
          draft.category == MemoryCategory.event)) {
    return MemoryConsolidationResult(
      items: active,
      rejected: true,
      rejectReason: '自动记忆缺少可核验的来源或不属于长期资料',
    );
  }

  // 删除后不得因自动/周期审查从旧历史自动恢复
  final observed = draft.evidence?.timestamp;
  if (isAutoLike && reviewAfter > 0 && (observed ?? 0) <= reviewAfter) {
    return MemoryConsolidationResult(
      items: active,
      rejected: true,
      blockedByTombstone: true,
      rejectReason: '证据早于本机最近一次遗忘，不能自动恢复',
    );
  }
  if (isAutoLike && tombstones.isNotEmpty) {
    final fp = syncMemoryTextFingerprint(cleanText);
    if (tombstones.any(
      (t) =>
          !t.review &&
          t.textHash == fp &&
          !(freshStatement &&
              draft.source == MemorySource.auto &&
              observed != null &&
              observed > t.deletedAt),
    )) {
      return MemoryConsolidationResult(
        items: active,
        rejected: true,
        blockedByTombstone: true,
        rejectReason: '该记忆曾被用户显式删除，已阻止自动恢复',
      );
    }
  }

  final ts = clock.millisecondsSinceEpoch;
  final effectiveScope =
      draft.scope == MemoryScope.workspace &&
          (draft.workspaceId == null || draft.workspaceId!.isEmpty)
      ? MemoryScope.global
      : draft.scope;
  final normalizedDraft = MemoryDraft(
    category: draft.category,
    text: cleanText,
    source: draft.source,
    type: draft.type ?? draft.category.defaultType,
    path: normalizeMemoryPath(draft.path, fallback: draft.category),
    scope: effectiveScope,
    workspaceId: effectiveScope == MemoryScope.workspace
        ? draft.workspaceId
        : null,
    subject: draft.subject,
    semanticKey: draft.semanticKey,
    semanticValue: draft.semanticValue,
    qualifier: draft.qualifier,
    evidence: draft.evidence,
    confidence: draft.confidence,
    days: draft.days,
    replaces: draft.replaces,
    reason: draft.reason,
  );
  final expires = normalizedDraft.category == MemoryCategory.task
      ? clock
            .add(Duration(days: (normalizedDraft.days ?? 7).clamp(1, 90)))
            .millisecondsSinceEpoch
      : (normalizedDraft.days != null
            ? clock
                  .add(Duration(days: normalizedDraft.days!.clamp(1, 365)))
                  .millisecondsSinceEpoch
            : (normalizedDraft.scope == MemoryScope.session
                  ? clock.add(const Duration(days: 7)).millisecondsSinceEpoch
                  : null));

  final targets = <int>[];
  for (final (index, item) in active.indexed) {
    if (!_sameScope(item, normalizedDraft) ||
        item.scope == MemoryScope.session && item.sessionId != sessionId ||
        (item.subject ?? 'user') != (draft.subject ?? 'user')) {
      continue;
    }
    final sameText =
        normalizeMemoryText(item.text) == normalizeMemoryText(cleanText);
    final sameField =
        item.category == draft.category &&
        draft.semanticKey?.isNotEmpty == true &&
        item.semanticKey == draft.semanticKey &&
        item.qualifier == draft.qualifier;
    if (draft.replaces != null
        ? item.id == draft.replaces
        : (sameText || sameField)) {
      targets.add(index);
    }
  }
  if (targets.length > 1 || draft.replaces != null && targets.isEmpty) {
    return MemoryConsolidationResult(
      items: active,
      rejected: true,
      rejectReason: '替换目标不存在或不唯一',
    );
  }
  if (targets.isNotEmpty) {
    final i = targets.single;
    final existing = active[i];
    if (isAutoLike &&
        (existing.source.priority > draft.source.priority ||
            observed != null &&
                observed <=
                    (existing.evidence?.timestamp ?? existing.updated) ||
            normalizeMemoryText(existing.text) ==
                normalizeMemoryText(cleanText))) {
      return MemoryConsolidationResult(
        items: active,
        rejected: true,
        previous: existing,
        blockedByLock: existing.locked,
        rejectReason: '重复、过时或当前值受保护',
      );
    }
    if (existing.locked && !allowOverwriteLocked) {
      return MemoryConsolidationResult(
        items: active,
        previous: existing,
        rejected: true,
        blockedByLock: true,
        rejectReason: '已锁定的记忆不可自动覆盖',
      );
    }
    final replaced = existing.withNextRevision(
      text: cleanText,
      source: normalizedDraft.source,
      updatedAt: ts,
      path: normalizedDraft.path,
      sessionId: sessionId ?? existing.sessionId,
      subject: normalizedDraft.subject,
      semanticKey: normalizedDraft.semanticKey ?? existing.semanticKey,
      semanticValue: normalizedDraft.semanticValue ?? existing.semanticValue,
      qualifier: normalizedDraft.qualifier ?? existing.qualifier,
      // 没有新引文时只记录本次修订来源，不能拿旧偏好的原句为新偏好作证。
      evidence:
          normalizedDraft.evidence ??
          MemoryEvidence(sessionId: sessionId, timestamp: ts),
      confidence: normalizedDraft.confidence ?? existing.confidence,
      expires: expires,
      reason: normalizedDraft.reason ?? '更新已有记忆',
    );
    active[i] = replaced;
    return MemoryConsolidationResult(
      items: active,
      saved: replaced,
      previous: existing,
      updatedExisting: true,
    );
  }

  final created = MemoryItem.create(
    category: normalizedDraft.category,
    type: normalizedDraft.type,
    path: normalizedDraft.path,
    scope: normalizedDraft.scope,
    workspaceId: normalizedDraft.workspaceId,
    text: cleanText,
    subject: normalizedDraft.subject,
    semanticKey: normalizedDraft.semanticKey,
    semanticValue: normalizedDraft.semanticValue,
    qualifier: normalizedDraft.qualifier,
    source: normalizedDraft.source,
    sessionId: sessionId,
    evidence: normalizedDraft.evidence,
    confidence: normalizedDraft.confidence,
    now: clock,
    expires: expires,
  );
  active.add(created);
  return MemoryConsolidationResult(items: active, saved: created);
}
