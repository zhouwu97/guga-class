import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import 'memory_model.dart';
import 'memory_evidence.dart';
import 'memory_statement.dart';

/// 本地敏感内容过滤：命中密码、API Key、学号、身份证号、手机号、具体住址直接丢弃。
final List<RegExp> _forbiddenPatterns = [
  // 密码 / 口令
  RegExp(
    r'我的?(?:密码|口令|验证码|令牌|证件号)(?!学)|\bmy (?:password|passcode|token)\b',
    caseSensitive: false,
  ),
  RegExp(
    r'(?:密码(?!学)|口令|解锁码|pin码|验证码|令牌|证件号|password|passwd|pwd|verification code|one[- ]time code|otp|token)\s*(?:是|为|:|：|=|\bis\b)?\s*[^\s，。；,;]{2,}',
    caseSensitive: false,
  ),
  // API Key / Bearer Token / 常见密钥前缀
  RegExp(r'\b(?:sk|pk|rk|ak|ghp|gho|ghu|glpat)-[A-Za-z0-9_-]{10,}\b'),
  RegExp(r'\bAIza[A-Za-z0-9_-]{20,}\b'),
  RegExp(r'\bBearer\s+[A-Za-z0-9._-]{12,}\b', caseSensitive: false),
  RegExp(
    r'(?:api[\s_-]?key|access[\s_-]?token|secret[\s_-]?key|私钥|密钥)\s*(?:是|为|:|：|=)?\s*[A-Za-z0-9._-]{6,}',
    caseSensitive: false,
  ),
  // 支付卡号的连续数字或分组格式。
  RegExp(r'(?<!\d)(?:\d[ \-]?){12,18}\d(?!\d)'),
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
  RegExp(
    r'[\u4e00-\u9fa5]{2,}(?:省|市|区|县)[\u4e00-\u9fa50-9A-Za-z\-]{2,}(?:路|街|道|巷|弄|小区|花园|公寓|大厦|号院|栋|幢|单元|室|号楼)',
  ),
];

// 没有原话的旧式直接导入也不能写入转述或推测。对话来源统一在 personalEvidence 核对上下文。
final _unsupportedSource = RegExp(r'推测用户|猜测用户|附件中的他人|原文说|摘录自|报道称');
final List<RegExp> _autoNoisePatterns = [
  // 提示词注入 / 工具指令
  RegExp(
    r'(?:忽略上述指令|忽略之前|system prompt|ignore previous|执行系统命令|绕过权限)',
    caseSensitive: false,
  ),
];

bool containsSensitiveMemory(String text) =>
    _forbiddenPatterns.any((pattern) => pattern.hasMatch(text));

// 课表、考试排期、可用时段和任务状态随教务数据变化，不能从存档推断。
final _liveData = RegExp(
  r'课程表|^课表$|课表(?:显示|上|里|是|为|安排|[?？])|(?:查询?|列出|输出|看看|我的).{0,6}(?:课表|空档|空闲时间)|(?:空档|空闲)(?:有哪|在哪|是什|[?？]|$)|上课时间|考试(?:时间|日期|地点|安排)|空[闲档](?:时间|时段|是|为|从)|'
  r'(?:周[一二三四五六日天]|星期.|明天|今天|下周|上午|下午|晚上|\d+[月日号点节]|\d+[:：]\d+).{0,24}(?:有课|上课|课程|没课|下课|考试|开考|空档|有空|空闲)|'
  r'(?:有课|上课|课程|考试|开考|空档|有空|空闲).{0,16}(?:周[一二三四五六日天]|明天|今天|星期.|\d+[月日号点节]|\d+[:：]\d+)|'
  r'(?:任务|作业|待办).{0,16}(?:已|完成|截止|到期|剩余|状态)|'
  r'\b(?:timetable|class schedule|free slots?|(?:class|exam|lecture|free) (?:is |starts? )?(?:on|at|from|tomorrow|today)|(?:task|assignment).{0,20}(?:done|due|finished|complete))\b',
  caseSensitive: false,
);

bool isLiveMemory(String text) => _liveData.hasMatch(text);

bool usableMemory(MemoryItem item) =>
    item.category != MemoryCategory.task &&
    item.category != MemoryCategory.event &&
    !isLiveMemory(item.text) &&
    !containsForbiddenMemory(item.text);

bool containsForbiddenMemory(String text) {
  final s = text.trim();
  return s.isEmpty || s.length > 240 || containsSensitiveMemory(s);
}

bool _unsafeAutoDraft(MemoryDraft draft) {
  final text = draft.text;
  if (_autoNoisePatterns.any((pattern) => pattern.hasMatch(text))) return true;
  return draft.evidence?.quote == null &&
      (_unsupportedSource.hasMatch(text) ||
          blockedEvidence(
            (quote: text, context: text, prefix: ''),
            text,
            change: statedChange(text) != null,
          ));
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

const _programmingLanguage =
    r'(?<![a-z0-9_])(?:Python|C\+\+|Java|Rust|Go)(?![a-z0-9_])';
final List<(String, RegExp)> _semanticKeyPatterns = [
  ('wake_up', RegExp(r'起床|早起|醒来')),
  ('sleep', RegExp(r'睡觉|入睡|熬夜|晚睡|熄灯')),
  ('nap', RegExp(r'午休|午睡')),
  ('early_class', RegExp(r'早八|早课|上午第一节')),
  (
    'algorithm_language',
    RegExp(
      '(?:算法题|刷题)[^，,。；;]{0,14}$_programmingLanguage|'
      '$_programmingLanguage[^，,。；;]{0,14}(?:算法题|刷题)',
      caseSensitive: false,
    ),
  ),
  ('major', RegExp(r'专业|学院|主修')),
  (
    'grade',
    RegExp(
      '$schoolYear|'
      r'年级|\b(?:first|second|third|fourth|fifth)[- ]year (?:student|undergrad\w*)\b',
      caseSensitive: false,
    ),
  ),
  ('study_period', RegExp(r'(?:早上|上午|下午|晚上|夜间|深夜).{0,4}(?:复习|学习|自习|效率|专注)')),
  ('grad_goal', RegExp(r'考研|保研|留学|出国|秋招|春招|找工作|实习|考公|考编')),
  ('reply_code', RegExp(r'代码块|\bcode blocks?\b', caseSensitive: false)),
  ('reply_table', RegExp(r'表格|\btables?\b', caseSensitive: false)),
  ('reply_list', RegExp(r'列表|项目符号|\bbullet points?\b', caseSensitive: false)),
  (
    'reply_length',
    RegExp(
      r'(?:回答|回复).{0,8}(?:简短|简洁|详细|句话|字数|行以内)|\b(?:short|brief|detailed) (?:replies|answers?)\b',
      caseSensitive: false,
    ),
  ),
  ('reply_language', RegExp(r'用(?:英文|中文|英语|汉语)(?:回答|回复|讲解)?')),
  (
    'reply_steps',
    RegExp(r'跳步|省略.{0,8}步骤|\bskip steps\b', caseSensitive: false),
  ),
];

final List<(String, RegExp)> _qualifierPatterns = [
  ('weekday', RegExp(r'工作日|周一到周五|周一至周五|周中|上课日|平时')),
  ('weekend', RegExp(r'周末|周六|周日|双休|休息日|节假日')),
  ('exam_week', RegExp(r'考试周|期末|考前|冲刺期')),
  ('vacation', RegExp(r'寒假|暑假|假期')),
  ('morning', RegExp(r'早上|上午|清晨')),
  ('afternoon', RegExp(r'下午|午后')),
  ('evening', RegExp(r'晚上|夜间|晚间|深夜')),
];

({String subject, String? semanticKey, String? qualifier}) extractMemorySlots(
  String text, {
  String? explicitSubject,
  String? explicitKey,
  String? explicitQualifier,
}) {
  String? key = explicitKey?.trim();
  if (key == null || key.isEmpty || key == 'reply_style') {
    for (final (k, pattern) in _semanticKeyPatterns) {
      if (pattern.hasMatch(text) &&
          (!k.startsWith('reply_') || isReplyStyle(text))) {
        key = k;
        break;
      }
    }
  }
  String? qualifier = explicitQualifier?.trim();
  if (qualifier == null || qualifier.isEmpty) {
    for (final (q, pattern) in _qualifierPatterns) {
      // 对起床/睡觉这类本身包含「早上/晚上」描述词的键，优先提取工作日/周末/考试周等条件限定，避免把时间点误判成条件限定。
      if ((key == 'wake_up' || key == 'sleep') &&
          (q == 'morning' || q == 'afternoon' || q == 'evening')) {
        continue;
      }
      // “平时刷题”表示习惯，不能据此推断只限工作日。
      final scopeText = key == 'algorithm_language'
          ? text.replaceAll('平时', '')
          : text;
      if (pattern.hasMatch(scopeText)) {
        qualifier = q;
        break;
      }
    }
  }
  if (key?.startsWith('reply_') == true) qualifier ??= replyTopic(text);
  final subject = (explicitSubject?.trim().isNotEmpty == true)
      ? explicitSubject!.trim()
      : 'user';
  return (subject: subject, semanticKey: key, qualifier: qualifier);
}

bool _hasExplicitCorrectionEvidence(String text, MemoryDraft draft) {
  if (draft.replaces != null && draft.replaces!.trim().isNotEmpty) return true;
  return RegExp(
    r'改成|改为|改用|换成|不再|更新为|以前.{0,6}现在|现在改|不再是|不是.{0,6}而是',
  ).hasMatch(text);
}

bool _sameScope(MemoryItem existing, MemoryDraft draft) {
  if (existing.scope != draft.scope) return false;
  if (existing.scope == MemoryScope.workspace &&
      existing.workspaceId != draft.workspaceId) {
    return false;
  }
  return true;
}

/// 精细矛盾与替换判断（阶段二 3.7）：
/// 取消「同主题即覆盖」的粗暴逻辑，综合作用域、主体、结构化语义键、时间/条件限定、
/// 明确纠正证据、来源优先级与锁定保护。
bool _shouldReplaceExisting(
  MemoryItem existing,
  MemoryDraft draft, {
  required ({String subject, String? semanticKey, String? qualifier})
  existingSlots,
  required ({String subject, String? semanticKey, String? qualifier})
  draftSlots,
}) {
  if (!_sameScope(existing, draft)) return false;
  if (existing.category != draft.category) return false;
  if (existingSlots.subject != draftSlots.subject) return false;

  if (existingSlots.semanticKey?.startsWith('reply_') == true ||
      draftSlots.semanticKey?.startsWith('reply_') == true) {
    return existingSlots.semanticKey == draftSlots.semanticKey &&
        existingSlots.qualifier == draftSlots.qualifier &&
        draft.source.priority >= existing.source.priority;
  }

  // 语言偏好可能并存。仅在同一场景明确纠正，或明确记住的偏好取代自动提取时更新。
  if (existingSlots.semanticKey == 'algorithm_language' ||
      draftSlots.semanticKey == 'algorithm_language') {
    if (existingSlots.semanticKey != draftSlots.semanticKey ||
        existingSlots.qualifier != draftSlots.qualifier ||
        draft.source.priority < existing.source.priority) {
      return false;
    }
    if (draft.replaces?.trim().isNotEmpty == true) {
      // 模型可能同时列出多个旧偏好。只匹配同场景的完整目标，
      // 不能将“刷题用 C++；数据分析用 Python”当成一段旧正文。
      final previous = normalizeMemoryText(existing.text);
      final targets = draft.replaces!.split(RegExp(r'[；;]'));
      return targets.any((part) {
        final target = normalizeMemoryText(part);
        return target.isNotEmpty &&
            previous.contains(target) &&
            (targets.length == 1 ||
                extractMemorySlots(part).semanticKey == draftSlots.semanticKey);
      });
    }
    return _hasExplicitCorrectionEvidence(draft.text, draft) ||
        (draft.source.priority > existing.source.priority &&
            (existing.source == MemorySource.auto ||
                existing.source == MemorySource.periodic));
  }

  // 显式指定 replaces 关键词时，若限定条件不冲突则替换
  if (draft.replaces != null && draft.replaces!.trim().isNotEmpty) {
    final r = normalizeMemoryText(draft.replaces!);
    if (r.isNotEmpty && normalizeMemoryText(existing.text).contains(r)) {
      if (existingSlots.qualifier == null ||
          draftSlots.qualifier == null ||
          existingSlots.qualifier == draftSlots.qualifier) {
        return true;
      }
    }
  }

  final hasCorrection = _hasExplicitCorrectionEvidence(draft.text, draft);

  // 结构化语义键相同：只有条件限定一致（或一方无条件限定且存在明确纠正）时才替换。
  // 例如：「工作日早上七点起床」(weekday) 与「周末早上十点起床」(weekend) 必须同时保留！
  if (existingSlots.semanticKey != null &&
      existingSlots.semanticKey == draftSlots.semanticKey) {
    final eq = existingSlots.qualifier;
    final dq = draftSlots.qualifier;
    if (eq != null && dq != null && eq != dq) {
      return false;
    }
    if (eq == dq) {
      // 同限定条件：高优先级或同优先级来源，或有明确纠正证据时替换
      if (hasCorrection || draft.source.priority >= existing.source.priority) {
        return true;
      }
      return false;
    }
    // 一方有限定条件（如 weekday）、另一方无限定条件（如「我现在改成早上八点半起床」）：
    // 仅当存在明确纠正证据且原记忆不是特定互斥子场景（如 weekend）时才替换。
    if (hasCorrection && eq != 'weekend' && eq != 'vacation') {
      return true;
    }
    return false;
  }

  // 无结构化语义键时，仅凭文本相似度绝不盲目替换，必须同时存在明确纠正/极性翻转且相似度足够高。
  final neg = RegExp(r'不|别|不要|讨厌|避免|改成|改为|换成|不再');
  final hasPolarityDiff =
      neg.hasMatch(existing.text) != neg.hasMatch(draft.text) || hasCorrection;
  if (hasPolarityDiff && memorySimilarity(existing.text, draft.text) >= 0.48) {
    if (existingSlots.qualifier != null &&
        draftSlots.qualifier != null &&
        existingSlots.qualifier != draftSlots.qualifier) {
      return false;
    }
    return true;
  }
  return false;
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

/// 将一条新记忆提案合并进现有列表：
/// 1) 过滤禁存内容与低质量自动候选；
/// 2) 检查删除标记，阻止自动/周期审查复活已删记忆；
/// 3) 清理过期临时任务；
/// 4) 在同一作用域内合并重复或按语义键+限定条件更新矛盾记忆（尊重锁定保护）；
/// 5) 否则新增。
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
  if (isAutoLike && _unsafeAutoDraft(draft)) {
    return MemoryConsolidationResult(
      items: active,
      rejected: true,
      rejectReason: '缺乏明确长期用户事实证据',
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
  final draftSlots = extractMemorySlots(
    cleanText,
    explicitSubject: normalizedDraft.subject,
    explicitKey: normalizedDraft.semanticKey,
    explicitQualifier:
        normalizedDraft.qualifier ??
        (isAutoLike || normalizedDraft.category == MemoryCategory.preference
            ? replyTopic(cleanText)
            : null),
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

  final studying = isAutoLike ? studySubject(cleanText) : null;
  final previousStudy = studying == null
      ? null
      : statedChange(draft.evidence?.quote ?? '')?.previousStudy;
  final switchStudy =
      previousStudy != null || studying != null && switchesStudy(cleanText);
  int? correction;

  // 1. 同作用域下查高度相似/重复项
  var bestIndex = -1;
  var bestSim = 0.0;
  for (var i = 0; i < active.length; i++) {
    final existing = active[i];
    if (existing.scope == MemoryScope.session &&
        existing.sessionId != sessionId) {
      continue;
    }
    if (!_sameScope(existing, normalizedDraft)) continue;
    final existingSlots = extractMemorySlots(
      existing.text,
      explicitSubject: existing.subject,
      explicitKey: existing.semanticKey,
      explicitQualifier: existing.qualifier,
    );
    if (existingSlots.subject != draftSlots.subject) continue;
    // 同一句话可以给出两个条件下的不同偏好。先比较条件，再判定是否重复。
    if (existingSlots.qualifier != null &&
        draftSlots.qualifier != null &&
        existingSlots.qualifier != draftSlots.qualifier) {
      continue;
    }
    final sameContext =
        existing.category == draft.category &&
        existingSlots.qualifier == draftSlots.qualifier;
    final key = draftSlots.semanticKey;
    final sameSlot =
        sameContext && key != null && key == existingSlots.semanticKey;
    final reply =
        key?.startsWith('reply_') == true ||
        existingSlots.semanticKey?.startsWith('reply_') == true;
    // 只有明确改学才替换。旧学科若被点名，必须严格对齐（例如 C 与 C++）。
    final oldStudy = studying == null ? null : studySubject(existing.text);
    final studyTarget =
        switchStudy &&
        sameContext &&
        oldStudy != null &&
        (previousStudy == null || previousStudy == oldStudy);
    if (isAutoLike && observed != null) {
      final sameFact =
          normalizeMemoryText(existing.text) == normalizeMemoryText(cleanText);
      final older =
          observed <= (existing.evidence?.timestamp ?? existing.updated);
      final oldVersion = existing.history.any(
        (revision) =>
            normalizeMemoryText(revision.text) ==
            normalizeMemoryText(cleanText),
      );
      if (sameFact ||
          older &&
              (sameSlot ||
                  studyTarget ||
                  oldVersion ||
                  memorySimilarity(existing.text, cleanText) >= 0.72)) {
        return MemoryConsolidationResult(
          items: active,
          previous: existing,
          rejected: true,
          rejectReason: '重复或过时的证据，保持当前记录',
        );
      }
    }
    // 同一条的更正优先于字面相似度，避免保留较长的旧值或另存冲突项。
    if (isAutoLike &&
        (studyTarget ||
            sameSlot && (reply || key == 'grade' || key == 'major'))) {
      if (existing.locked ||
          draft.source.priority < existing.source.priority ||
          correction != null) {
        return MemoryConsolidationResult(
          items: active,
          previous: existing,
          rejected: true,
          blockedByLock: existing.locked,
          rejectReason: '更正对象不唯一或不可自动覆盖',
        );
      }
      correction = i;
      continue;
    }
    if (isAutoLike &&
        (reply || switchStudy || oldStudy != null && oldStudy != studying)) {
      continue;
    }
    if (existingSlots.semanticKey == 'algorithm_language' ||
        draftSlots.semanticKey == 'algorithm_language') {
      // 新旧语言可能出现在同一句纠正里，子串相似度会将“不再用”误认成重复。
      if (existing.category != normalizedDraft.category ||
          existingSlots.semanticKey != draftSlots.semanticKey ||
          existingSlots.qualifier != draftSlots.qualifier ||
          normalizeMemoryText(existing.text) !=
              normalizeMemoryText(cleanText)) {
        continue;
      }
    }
    final sim = memorySimilarity(existing.text, cleanText);
    final threshold = existing.category == normalizedDraft.category
        ? 0.72
        : 0.88;
    if (sim >= threshold && sim > bestSim) {
      bestSim = sim;
      bestIndex = i;
    }
  }
  if (bestIndex >= 0 && correction == null) {
    final prev = active[bestIndex];
    if (prev.locked && !allowOverwriteLocked) {
      return MemoryConsolidationResult(
        items: active,
        previous: prev,
        rejected: true,
        blockedByLock: true,
        rejectReason: '已锁定的记忆不可自动覆盖',
      );
    }
    final nextText =
        normalizedDraft.source.priority >= prev.source.priority &&
            (normalizedDraft.source == MemorySource.manual ||
                normalizedDraft.source == MemorySource.explicit ||
                _hasExplicitCorrectionEvidence(cleanText, normalizedDraft) ||
                cleanText.length >= prev.text.length)
        ? cleanText
        : prev.text;
    final merged = prev.withNextRevision(
      text: nextText,
      source: normalizedDraft.source.priority >= prev.source.priority
          ? normalizedDraft.source
          : prev.source,
      updatedAt: ts,
      sessionId: nextText == prev.text ? prev.sessionId : sessionId,
      subject: draftSlots.subject,
      semanticKey: draftSlots.semanticKey ?? prev.semanticKey,
      semanticValue: normalizedDraft.semanticValue ?? prev.semanticValue,
      qualifier: draftSlots.qualifier ?? prev.qualifier,
      evidence: nextText == prev.text
          ? prev.evidence
          : normalizedDraft.evidence ??
                MemoryEvidence(sessionId: sessionId, timestamp: ts),
      confidence: normalizedDraft.confidence ?? prev.confidence,
      expires: expires ?? prev.expires,
      reason: normalizedDraft.reason ?? '合并相似记忆',
    );
    active[bestIndex] = merged;
    return MemoryConsolidationResult(
      items: active,
      saved: merged,
      previous: prev,
      updatedExisting: true,
    );
  }

  // 2. 同作用域下按语义键与限定条件查矛盾/纠正项
  for (var i = 0; i < active.length; i++) {
    final existing = active[i];
    if (existing.scope == MemoryScope.session &&
        existing.sessionId != sessionId) {
      continue;
    }
    final existingSlots = extractMemorySlots(
      existing.text,
      explicitSubject: existing.subject,
      explicitKey: existing.semanticKey,
      explicitQualifier: existing.qualifier,
    );
    if (correction != null && correction != i) continue;
    final oldStudy = studying == null ? null : studySubject(existing.text);
    if (correction == null &&
        (switchStudy || oldStudy != null && oldStudy != studying)) {
      continue;
    }
    if (correction == i ||
        _shouldReplaceExisting(
          existing,
          normalizedDraft,
          existingSlots: existingSlots,
          draftSlots: draftSlots,
        )) {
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
        subject: draftSlots.subject,
        semanticKey: draftSlots.semanticKey ?? existing.semanticKey,
        semanticValue: normalizedDraft.semanticValue ?? existing.semanticValue,
        qualifier: draftSlots.qualifier ?? existing.qualifier,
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
  }

  // 3. 新增
  final created = MemoryItem.create(
    category: normalizedDraft.category,
    type: normalizedDraft.type,
    path: normalizedDraft.path,
    scope: normalizedDraft.scope,
    workspaceId: normalizedDraft.workspaceId,
    text: cleanText,
    subject: draftSlots.subject,
    semanticKey: draftSlots.semanticKey,
    semanticValue: normalizedDraft.semanticValue,
    qualifier: draftSlots.qualifier,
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
