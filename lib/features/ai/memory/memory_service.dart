import '../security/memory_policy.dart';
import 'memory_filter.dart';
import 'memory_evidence.dart';
import 'memory_protocol.dart';
import 'memory_model.dart';
import 'memory_recall.dart';
import 'memory_store.dart';
import 'memory_statement.dart';

typedef ReviewSource = ({int index, int sentAt, String text});
typedef MemoryProposal = ({
  MemoryDraft draft,
  String input,
  int index,
  DateTime spokenAt,
});
typedef _Origin = ({String input, DateTime spokenAt, String? candidate});

// 隐藏候选一律取本机原句，工具已有的等价表述仍须通过原话核对。
String _currentText(String quote, {String? toolText}) =>
    statedChange(quote)?.current ?? toolText ?? quote;

typedef MemoryChange = ({
  MemoryItem item,
  MemoryItem? previous,
  List<MemoryItem> merged,
});

class PendingMemoryConfirmation {
  PendingMemoryConfirmation._(
    this._store,
    this._policy,
    this._snapshot,
    this._input,
    this._spokenAt,
    this._changes,
    this._candidates,
    this.summary,
    DateTime now,
  ) : expires = now.add(const Duration(minutes: 5));
  final MemoryStore _store;
  final MemoryPolicy _policy;
  final MemoryLoadResult _snapshot;
  final String _input;
  final DateTime _spokenAt;
  final Map<String, MemoryItem?> _changes;
  final Map<String, String> _candidates;
  final String summary;
  final DateTime expires;
  bool _used = false;
  Map<String, int> get proposedRevisions => {
    for (final item in _snapshot.items)
      if (_changes.containsKey(item.id) && _changes[item.id] == null)
        item.id: item.revision,
    for (final item in _changes.values.whereType<MemoryItem>())
      item.id: item.revision,
  };

  void reject() => _used = true;
}

class MemoryMutationOutcome {
  const MemoryMutationOutcome({
    required this.ok,
    required this.message,
    this.affectedIds = const [],
    this.savedCount = 0,
    this.saved = const [],
    this.requiresConfirmation = false,
    this.pendingConfirmation,
  });

  final bool ok;
  final String message;
  final List<String> affectedIds;
  final int savedCount;
  final List<MemoryChange> saved;
  final bool requiresConfirmation;
  final PendingMemoryConfirmation? pendingConfirmation;
}

/// 统一的本地记忆服务：所有模型工具、自动写入与管理操作均经由本服务 + [MemoryPolicy] 执行。
/// 模型绝不直接接触文件、加密密钥或权限配置。
class MemoryService {
  MemoryService({required this.store});

  final MemoryStore store;

  static bool canShare(MemoryItem m, MemoryPolicy policy) {
    if (!usableMemory(m) ||
        policy.hasCredential(m.text) ||
        policy.hasCredential(m.path)) {
      return false;
    }
    // 旧库或导入的偏好可能把范围单独存在 qualifier，新增的外发字段也要复核。
    final q = m.qualifier;
    if (m.category != MemoryCategory.preference ||
        q == null ||
        !q.startsWith('topic:')) {
      return true;
    }
    final scope = q.substring(6);
    return !policy.hasCredential(scope) &&
        !containsForbiddenMemory(scope) &&
        !isLiveMemory(scope) &&
        !scope.contains(RegExp(r'[\r\n]'));
  }

  Future<List<MemoryItem>> search({
    required MemoryPolicy policy,
    required String query,
    String? pathPrefix,
    MemoryScope? scope,
    int limit = 8,
    DateTime? now,
  }) async {
    final decision = policy.evaluate(MemoryOperation.activeSearch);
    if (!decision.isAllowed) {
      throw MemoryStoreException(MemoryStoreStatus.ok, decision.reason);
    }
    final all = await store.load(now: now);
    return searchMemoriesWithOptionalEmbedding(
      all.where((m) => canShare(m, policy)).toList(),
      query: query,
      policy: policy,
      pathPrefix: pathPrefix,
      scopeFilter: scope,
      limit: limit,
      now: now,
    );
  }

  Future<MemoryItem?> getById({
    required MemoryPolicy policy,
    required String id,
    DateTime? now,
  }) async {
    final decision = policy.evaluate(MemoryOperation.activeSearch);
    if (!decision.isAllowed) {
      throw MemoryStoreException(MemoryStoreStatus.ok, decision.reason);
    }
    final item = await store.getById(id, now: now);
    if (item == null || !canShare(item, policy)) return null;
    if (!policy.canAccessScope(
      scope: item.scope.name,
      itemWorkspaceId: item.workspaceId,
      itemSessionId: item.sessionId,
    )) {
      return null;
    }
    return item;
  }

  Future<Map<String, int>> listPaths({
    required MemoryPolicy policy,
    MemoryScope? scope,
    DateTime? now,
  }) async {
    final decision = policy.evaluate(MemoryOperation.activeSearch);
    if (!decision.isAllowed) {
      throw MemoryStoreException(MemoryStoreStatus.ok, decision.reason);
    }
    final all = await store.load(now: now);
    final counts = <String, int>{};
    for (final m in all.where((m) => canShare(m, policy))) {
      if (!policy.canAccessScope(
        scope: m.scope.name,
        itemWorkspaceId: m.workspaceId,
        itemSessionId: m.sessionId,
      )) {
        continue;
      }
      if (scope != null && m.scope != scope) continue;
      counts[m.path] = (counts[m.path] ?? 0) + 1;
    }
    return counts;
  }

  Future<List<MemoryItem>> readPath({
    required MemoryPolicy policy,
    required String path,
    MemoryScope? scope,
    DateTime? now,
  }) async {
    final decision = policy.evaluate(MemoryOperation.activeSearch);
    if (!decision.isAllowed) {
      throw MemoryStoreException(MemoryStoreStatus.ok, decision.reason);
    }
    final normalized = path.trim().toLowerCase();
    final all = await store.load(now: now);
    return [
      for (final m in all.where((m) => canShare(m, policy)))
        if (policy.canAccessScope(
              scope: m.scope.name,
              itemWorkspaceId: m.workspaceId,
              itemSessionId: m.sessionId,
            ) &&
            (scope == null || m.scope == scope) &&
            (m.path == normalized || m.path.startsWith('$normalized/')))
          m,
    ];
  }

  static const invalid = MemoryMutationOutcome(
    ok: false,
    message: '操作无效、已过期或超出记忆权限',
  );

  Future<MemoryMutationOutcome> confirm(
    PendingMemoryConfirmation pending, {
    required MemoryPolicy policy,
    DateTime? now,
    bool Function()? stillActive,
  }) async {
    if (pending._used || pending._store != store) return invalid;
    pending._used = true;
    final original = pending._policy;
    bool valid() =>
        (stillActive?.call() ?? true) &&
        (now ?? DateTime.now()).isBefore(pending.expires) &&
        original.activeSessionId == policy.activeSessionId &&
        original.activeWorkspaceId == policy.activeWorkspaceId &&
        original.providerUrl == policy.providerUrl &&
        policy.evaluate(MemoryOperation.explicitWrite).isAllowed;
    if (!valid()) return invalid;
    return _commit(
      snapshot: pending._snapshot,
      changes: pending._changes,
      policy: policy,
      operation: MemoryOperation.explicitWrite,
      source: (id) => (
        input: pending._input,
        spokenAt: pending._spokenAt,
        candidate: pending._candidates[id],
      ),
      current: valid,
      now: now,
    );
  }

  /// 模型只能提交候选文本。槽位、路径、替换目标和证据都从本机重新取得。
  Future<MemoryMutationOutcome> candidates({
    required MemoryLoadResult snapshot,
    required Iterable<MemoryProposal> proposals,
    required MemoryPolicy policy,
    required bool Function() current,
    bool periodic = false,
    int? currentIndex,
    Set<String>? correctionTargets,
    DateTime? now,
  }) async {
    final operation = periodic
        ? MemoryOperation.periodicReview
        : MemoryOperation.autoWrite;
    final sid = policy.activeSessionId;
    if (sid == null ||
        snapshot.readOnlyProtected ||
        !current() ||
        !policy.evaluate(operation).isAllowed) {
      return invalid;
    }
    final next = {for (final item in snapshot.items) item.id: item};
    final changes = <String, MemoryItem?>{};
    final origins = <String, MemoryProposal>{};
    for (final p in proposals.take(16)) {
      final d = p.draft;
      if (d.source != MemorySource.auto ||
          d.days != null ||
          d.category == MemoryCategory.task ||
          d.category == MemoryCategory.event ||
          !policy.canAccessScope(
            scope: d.scope.name,
            itemWorkspaceId: d.workspaceId,
            itemSessionId: sid,
          )) {
        continue;
      }
      final quote = personalEvidence(
        d.text,
        p.input,
        p.spokenAt,
        verbatim: true,
      );
      if (quote == null || !withinMemoryRequest(d.scope, p.input)) continue;
      final draft = groundedDraft(
        MemoryDraft(
          category: d.category,
          scope: d.scope,
          workspaceId: d.workspaceId,
          text: _currentText(quote),
          confidence: d.confidence,
          source: MemorySource.auto,
        ),
        sid,
        quote: quote,
        messageId: 'm${p.index}',
        periodic: periodic,
        now: p.spokenAt,
      );
      final result = consolidateMemory(
        next.values.toList(),
        draft,
        sessionId: sid,
        now: now,
        tombstones: snapshot.tombstones,
        reviewAfter: snapshot.reviewAfter,
        freshStatement:
            !periodic && (currentIndex == null || p.index == currentIndex),
      );
      final saved = result.saved;
      if (saved == null ||
          origins.containsKey(saved.id) ||
          correctionTargets != null && !correctionTargets.contains(saved.id) ||
          result.previous?.text == saved.text ||
          (result.previous != null && !_editable(result.previous!))) {
        continue;
      }
      // 跨可见范围的重复候选只丢这一条，不能让最终事务把同轮的其他事实一起回滚。
      final same = normalizeMemoryText(saved.text);
      if (next.values.any(
        (m) =>
            m.id != saved.id &&
            policy.canAccessScope(
              scope: m.scope.name,
              itemWorkspaceId: m.workspaceId,
              itemSessionId: m.sessionId,
            ) &&
            normalizeMemoryText(m.text) == same,
      )) {
        continue;
      }
      next[saved.id] = saved;
      changes[saved.id] = saved;
      origins[saved.id] = p;
    }
    return _commit(
      snapshot: snapshot,
      changes: changes,
      operation: operation,
      policy: policy,
      current: current,
      now: now,
      correctionTargets: correctionTargets,
      source: (id) => (
        input: origins[id]!.input,
        spokenAt: origins[id]!.spokenAt,
        candidate: origins[id]!.draft.text,
      ),
    );
  }

  /// 本次整理只允许修改实际给出编号的旧值。独立正文与逐段原文分开核验。
  Future<MemoryMutationOutcome> applyReview({
    required MemoryLoadResult snapshot,
    required List<ReviewSource> sources,
    required List<MemoryItem> targets,
    required List<dynamic> operations,
    required MemoryPolicy policy,
    required bool Function() current,
    required DateTime now,
    bool existingOnly = false,
  }) async {
    final sid = policy.activeSessionId;
    final stamp = now.millisecondsSinceEpoch;
    bool visible(MemoryItem item) => policy.canAccessScope(
      scope: item.scope.name,
      itemWorkspaceId: item.workspaceId,
      itemSessionId: item.sessionId,
    );
    bool authorized() =>
        current() &&
        policy.evaluate(MemoryOperation.periodicReview).isAllowed &&
        policy.evaluate(MemoryOperation.autoWrite).isAllowed;
    if (sid == null ||
        snapshot.readOnlyProtected ||
        !authorized() ||
        operations.length > 16) {
      return invalid;
    }
    final live = await store.loadDetailed(now: now);
    if (live.readOnlyProtected || !authorized()) return invalid;
    final originals = {for (final m in live.items) m.id: m};
    final changes = <String, MemoryItem?>{};
    final saved = <MemoryChange>[];
    final seen = {
      for (final m in live.items)
        if (visible(m) && !m.isExpired(now)) normalizeMemoryText(m.text),
    };
    // 整理过程的旧值标记只供撤销配对。用户在删除之后重新说出的事实可以重记。
    bool deleted(String text, int sentAt) {
      // 手改不会产生删除标记。仅挡更正前的旧证据，不能用 add 绕开手改保护。
      if (live.items.any(
        (m) =>
            visible(m) &&
            m.source == MemorySource.manual &&
            m.updated >= sentAt &&
            m.history.any((h) => h.text == text),
      )) {
        return true;
      }
      final hash = syncMemoryTextFingerprint(text);
      return live.tombstones.any(
        (t) => !t.review && t.textHash == hash && sentAt <= t.deletedAt,
      );
    }

    final superseded = <String>{};
    final eligible = {for (final s in sources) s.index: s};
    if (operations.any(
      (row) =>
          row is! Map ||
          !const {'add', 'update', 'merge', 'unchanged'}.contains(row['op']),
    )) {
      return invalid;
    }
    List<MemoryEvidence>? proof(Object? raw) {
      if (raw is! List || raw.isEmpty || raw.length > 16) return null;
      final result = <MemoryEvidence>[];
      for (final e in raw) {
        if (e is! Map || e['quote'] is! String || e['message'] is! int) {
          return null;
        }
        final source = eligible[e['message']];
        if (source == null ||
            source.sentAt <= snapshot.reviewAfter ||
            source.sentAt > stamp ||
            containsSensitiveMemory(source.text) ||
            policy.hasCredential(source.text)) {
          return null;
        }
        final quote = alignedQuote(source.text, e['quote']);
        if (quote == null ||
            containsForbiddenMemory(quote) ||
            policy.hasCredential(quote) ||
            deleted(quote, source.sentAt)) {
          return null;
        }
        result.add(
          MemoryEvidence(
            sessionId: sid,
            messageId: 'm${source.index}',
            timestamp: source.sentAt,
            quote: quote,
          ),
        );
      }
      result.sort((a, b) => b.timestamp!.compareTo(a.timestamp!));
      return result;
    }

    // 对同一目标先看最近的证据，时间相同则按发言编号。模型负责识别同一事实。
    final rows = [
      for (final row in operations.whereType<Map>())
        if (row['op'] != 'unchanged')
          if (proof(row['evidence']) case final evidence?)
            (row: row, evidence: evidence),
    ];
    rows.sort((a, b) {
      final order = b.evidence.first.timestamp!.compareTo(
        a.evidence.first.timestamp!,
      );
      return order != 0
          ? order
          : int.parse(
              b.evidence.first.messageId!.substring(1),
            ).compareTo(int.parse(a.evidence.first.messageId!.substring(1)));
    });
    for (final (:row, :evidence) in rows) {
      final op = row['op'];
      final indices = row['targets'];
      if (row['category'] is! String ||
          row['scope'] is! String ||
          row['text'] is! String ||
          row['important'] is! bool ||
          !row.containsKey('expires') ||
          indices is! List ||
          indices.any((i) => i is! int || i < 0 || i >= targets.length) ||
          indices.toSet().length != indices.length ||
          op == 'add' && (existingOnly || indices.isNotEmpty) ||
          op == 'update' && indices.length != 1 ||
          op == 'merge' && indices.length < 2) {
        continue;
      }
      final category = MemoryCategory.byName(row['category']);
      final scope = MemoryScope.byName(row['scope']);
      if (category == null ||
          scope == null ||
          category == MemoryCategory.task ||
          category == MemoryCategory.event) {
        continue;
      }
      final text = (row['text'] as String).trim();
      if (containsForbiddenMemory(text) ||
          policy.hasCredential(text) ||
          evidence.any((e) => deleted(text, e.timestamp!))) {
        continue;
      }
      final key = normalizeMemoryText(text);
      final latest = evidence.first;
      final prior = [for (final i in indices) targets[i]];
      if (key.isEmpty ||
          seen.contains(key) ||
          prior.any(
            (m) =>
                originals[m.id]?.revision != m.revision ||
                originals[m.id]?.text != m.text ||
                !visible(m) ||
                !canShare(m, policy) ||
                !_editable(m) ||
                m.isExpired(now) ||
                m.scope != scope ||
                m.category != category ||
                changes.containsKey(m.id) ||
                latest.timestamp! < (m.evidence?.timestamp ?? m.updated),
          )) {
        continue;
      }
      final date = row['expires'];
      int? expires;
      if (date != null) {
        if (date is! String || date.length != 10) continue;
        final parsed = DateTime.tryParse(date);
        if (parsed == null ||
            parsed.toIso8601String().split('T').first != date) {
          continue;
        }
        expires = DateTime(
          parsed.year,
          parsed.month,
          parsed.day + 1,
        ).millisecondsSinceEpoch;
        if (expires <= stamp) continue;
      }
      final additional = [
        ...evidence.skip(1),
        if (op == 'merge')
          for (final m in prior) ...?m.evidence?.parts,
      ];
      if (additional.any(
        (e) =>
            containsForbiddenMemory(e.quote ?? '') ||
            policy.hasCredential(e.quote ?? ''),
      )) {
        continue;
      }
      final basis = MemoryEvidence(
        sessionId: sid,
        messageId: latest.messageId,
        timestamp: latest.timestamp,
        quote: latest.quote,
        additional: [
          for (final e in additional)
            MemoryEvidence(
              sessionId: e.sessionId,
              messageId: e.messageId,
              timestamp: e.timestamp,
              quote: e.quote,
            ),
        ],
      );
      // 限定标签必须来自本条用户证据；完整适用条件仍写在正文里。
      final condition = row['condition'];
      if (condition != null &&
          (condition is! String ||
              condition.length > 40 ||
              condition.trim().isEmpty ||
              containsSensitiveMemory(condition) ||
              policy.hasCredential(condition) ||
              !evidence.any((e) => e.quote!.contains(condition)))) {
        continue;
      }
      final qualifier = condition == null ? null : 'topic:$condition';
      final fresh = MemoryItem.create(
        qualifier: qualifier,
        category: category,
        text: text,
        source: MemorySource.periodic,
        scope: scope,
        workspaceId: policy.activeWorkspaceId,
        sessionId: sid,
        important: row['important'],
        expires: expires,
        evidence: basis,
        now: now,
      );
      if (fresh.scope != scope || !visible(fresh)) continue;
      final previous = prior.firstOrNull;
      final item = previous == null
          ? fresh
          : previous
                .withNextRevision(
                  text: text,
                  source: MemorySource.periodic,
                  updatedAt: stamp,
                  sessionId: sid,
                  evidence: basis,
                  expires: fresh.expires,
                  clearExpires: fresh.expires == null,
                  reason: op == 'merge' ? '整理合并' : '整理更新',
                )
                .copyWith(
                  important: fresh.important,
                  clearSlots: true,
                  undoItems: prior,
                )
                .copyWith(qualifier: qualifier);
      seen.add(key);
      changes[item.id] = item;
      if (previous != null) superseded.add(previous.id);
      final merged = prior.skip(1).toList();
      for (final m in merged) {
        changes[m.id] = null;
      }
      saved.add((item: item, previous: previous, merged: merged));
    }
    if (!authorized()) return invalid;
    if (changes.isNotEmpty &&
        !await store.commitPreview(
          revisions: {for (final m in live.items) m.id: m.revision},
          reviewAfter: live.reviewAfter,
          changes: changes,
          review: true,
          superseded: superseded,
          canCommit: authorized,
          now: now,
        )) {
      return invalid;
    }
    return MemoryMutationOutcome(
      ok: true,
      message: '已整理 ${saved.length} 条记忆',
      saved: saved,
      savedCount: saved.length,
      affectedIds: changes.keys.toList(),
    );
  }

  bool _editable(MemoryItem item) =>
      !item.locked &&
      (item.source == MemorySource.auto ||
          item.source == MemorySource.periodic);

  /// 所有对话写入的唯一提交点。预览也只是一份提案，最终授权以串行事务为准。
  Future<MemoryMutationOutcome> _commit({
    required MemoryLoadResult snapshot,
    required Map<String, MemoryItem?> changes,
    required MemoryPolicy policy,
    required MemoryOperation operation,
    Set<String>? correctionTargets,
    required _Origin Function(String id) source,
    required bool Function() current,
    DateTime? now,
  }) async {
    if (snapshot.readOnlyProtected || changes.isEmpty) return invalid;
    final before = {for (final m in snapshot.items) m.id: m};
    final automated = operation != MemoryOperation.explicitWrite;
    bool visible(MemoryItem m) => policy.canAccessScope(
      scope: m.scope.name,
      itemWorkspaceId: m.workspaceId,
      itemSessionId: m.sessionId,
    );
    bool authorized() {
      if (!current() || !policy.evaluate(operation).isAllowed) return false;
      for (final entry in changes.entries) {
        final previous = before[entry.key], item = entry.value;
        if (previous != null && !visible(previous)) return false;
        if (correctionTargets != null &&
            (!correctionTargets.contains(entry.key) ||
                previous == null ||
                item == null ||
                item.category != previous.category ||
                item.scope != previous.scope)) {
          return false;
        }
        if (item == null) {
          if (automated || previous == null) return false;
          continue;
        }
        if (item.id != entry.key ||
            !visible(item) ||
            item.isExpired(now) ||
            item.revision <= (previous?.revision ?? 0) ||
            policy.hasCredential(item.text) ||
            policy.hasCredential(item.path) ||
            containsForbiddenMemory(item.text) ||
            isLiveMemory(item.text)) {
          return false;
        }
        final origin = source(item.id);
        if (declinesMemoryStorage(origin.input) ||
            policy.hasCredential(origin.input)) {
          return false;
        }
        if (automated ||
            item.source == MemorySource.auto && previous?.text != item.text) {
          if (previous != null && !_editable(previous)) return false;
          final stamp = origin.spokenAt.millisecondsSinceEpoch;
          // 重新核对模型原始提案与用户整句，再独立核对落盘正文，防止裁剪句子绕过证据检查。
          final quote = personalEvidence(
            origin.candidate ?? item.text,
            origin.input,
            origin.spokenAt,
            verbatim: automated,
          );
          if (!policy.evaluate(MemoryOperation.autoWrite).isAllowed ||
              !usableMemory(item) ||
              quote == null ||
              quote != item.evidence?.quote ||
              item.text !=
                  _currentText(
                    quote,
                    toolText: automated ? null : origin.candidate,
                  ) ||
              stamp != item.evidence?.timestamp ||
              stamp <= snapshot.reviewAfter ||
              !withinMemoryRequest(item.scope, origin.input, days: null)) {
            return false;
          }
        } else if (origin.input.isNotEmpty && previous?.text != item.text) {
          // 明确操作只允许用户原话支持的正文。移位与删除由确认过的逐项差异授权。
          if (!withinMemoryRequest(item.scope, origin.input) ||
              (explicitMemoryText(
                        item.text,
                        origin.input,
                        spokenAt: origin.spokenAt,
                      ) !=
                      item.text &&
                  personalEvidence(
                        item.text,
                        origin.input,
                        origin.spokenAt,
                        verbatim: true,
                      ) ==
                      null)) {
            return false;
          }
        }
      }
      return true;
    }

    // 模型不能用另一个可见范围再存一次已有事实。其他工作区的内容不参与本次判重。
    final seen = {
      for (final m in before.values)
        if (visible(m) && !changes.containsKey(m.id))
          normalizeMemoryText(m.text),
    };
    for (final m in changes.values.whereType<MemoryItem>()) {
      if (!seen.add(normalizeMemoryText(m.text))) return invalid;
    }
    if (!authorized()) return invalid;
    final ok = await store.commitPreview(
      revisions: {for (final m in before.values) m.id: m.revision},
      reviewAfter: snapshot.reviewAfter,
      changes: changes,
      // 遗忘旧偏好与写入新修订必须在同一事务，避免旧历史和恢复快照重新引入它。
      superseded: {
        for (final item in changes.values.whereType<MemoryItem>())
          if (before.containsKey(item.id) &&
              before[item.id]!.text != item.text &&
              (automated || item.source == MemorySource.auto) &&
              item.category == MemoryCategory.preference &&
              item.semanticKey?.startsWith('reply_') == true)
            item.id,
      },
      canCommit: authorized,
      now: now,
    );
    if (!ok) return invalid;
    final saved = [
      for (final item in changes.values.whereType<MemoryItem>())
        (item: item, previous: before[item.id], merged: const <MemoryItem>[]),
    ];
    return MemoryMutationOutcome(
      ok: true,
      message: '已更新 ${changes.length} 条记忆',
      affectedIds: changes.keys.toList(),
      savedCount: saved.length,
      saved: saved,
    );
  }

  Future<MemoryMutationOutcome> applyToolOperations({
    required MemoryPolicy policy,
    required List<Map<String, dynamic>> operations,
    String userText = '',
    DateTime? spokenAt,
    bool Function()? stillActive,
    bool deleteAll = false,
    bool requireConfirmation = false,
    required bool isExplicitUserRequest,
    String? sessionId,
    DateTime? now,
  }) async {
    if (operations.length > 16 ||
        !policy.evaluate(MemoryOperation.explicitWrite).isAllowed) {
      return invalid;
    }
    final load = await store.loadDetailed(now: now);
    if (load.readOnlyProtected) return invalid;
    final clock = now ?? DateTime.now();
    bool visible(MemoryItem m) => policy.canAccessScope(
      scope: m.scope.name,
      itemWorkspaceId: m.workspaceId,
      itemSessionId: m.sessionId,
    );
    final before = {
      for (final m in load.items)
        if (visible(m)) m.id: m,
    };
    final next = {...before};
    final candidates = <String, String>{};
    final sid = policy.activeSessionId ?? sessionId;
    bool ask = requireConfirmation || deleteAll;
    if (deleteAll) next.clear();
    for (final op in operations) {
      final action = op['op'];
      final text = op['text'] is String ? (op['text'] as String).trim() : '';
      final path = op['path'] as String?;
      if (path != null &&
          (path.trim().isEmpty ||
              path.length > 80 ||
              containsForbiddenMemory(path))) {
        return invalid;
      }
      if (action != 'move' &&
          action != 'remove' &&
          (text.isEmpty || containsForbiddenMemory(text))) {
        return invalid;
      }
      if (action == 'add') {
        final category = MemoryCategory.byName(op['category'] as String?);
        final scope = MemoryScope.byName((op['scope'] ?? 'global') as String);
        if (category == null ||
            scope == null ||
            !policy.canAccessScope(
              scope: scope.name,
              itemWorkspaceId: policy.activeWorkspaceId,
              itemSessionId: sid,
            )) {
          return invalid;
        }
        final quote =
            !isExplicitUserRequest &&
                policy.evaluate(MemoryOperation.autoWrite).isAllowed
            ? personalEvidence(
                text,
                userText,
                spokenAt ?? clock,
                verbatim: false,
              )
            : null;
        final auto = quote != null;
        if (!auto && !isExplicitUserRequest) ask = true;
        if (userText.isNotEmpty) {
          final withinScope = withinMemoryRequest(
            scope,
            userText,
            days: op['days'] as int?,
          );
          final manualMatch =
              !isExplicitUserRequest ||
              (explicitMemoryText(
                        text,
                        userText,
                        spokenAt: spokenAt ?? clock,
                      ) ==
                      text &&
                  (path == null || userText.contains(path)));
          if (!withinScope || !manualMatch) ask = true;
        }
        final draft = MemoryDraft(
          category: category,
          type: MemoryType.byName(op['type'] as String?),
          scope: scope,
          workspaceId: scope == MemoryScope.workspace
              ? policy.activeWorkspaceId
              : null,
          text: auto ? _currentText(quote, toolText: text) : text,
          path: path,
          days: op['days'] as int?,
          evidence: auto
              ? MemoryEvidence(
                  sessionId: sid,
                  quote: quote,
                  timestamp: (spokenAt ?? clock).millisecondsSinceEpoch,
                )
              : null,
          source: auto ? MemorySource.auto : MemorySource.explicit,
        );
        final result = consolidateMemory(
          next.values.toList(),
          draft,
          sessionId: sid,
          now: clock,
          tombstones: load.tombstones,
          reviewAfter: load.reviewAfter,
          allowOverwriteLocked: !auto,
        );
        final saved = result.saved;
        if (saved == null || !visible(saved)) return invalid;
        if (result.previous?.locked == true) ask = true;
        if (auto) candidates[saved.id] = text;
        next[saved.id] = saved;
        continue;
      }
      // 对已有条目的直接编辑、删除与合并必须展示实际差异。
      ask = true;
      final ids = action == 'merge' ? op['ids'] : [op['id']];
      if (ids is! List ||
          ids.isEmpty ||
          ids.length > 16 ||
          ids.toSet().length != ids.length ||
          ids.any((id) => !next.containsKey(id))) {
        return invalid;
      }
      final item = next[ids.first]!;
      switch (action) {
        case 'remove':
          next.remove(item.id);
        case 'move':
          if (path == null) return invalid;
          final scope = MemoryScope.byName(
            (op['scope'] ?? item.scope.name) as String,
          );
          if (scope == null) return invalid;
          final moved = item.copyWith(
            path: path,
            scope: scope,
            workspaceId: scope == MemoryScope.workspace
                ? policy.activeWorkspaceId
                : null,
            sessionId: sid,
            revision: item.revision + 1,
            updated: clock.millisecondsSinceEpoch,
          );
          if (!visible(moved)) return invalid;
          next[item.id] = moved;
        case 'merge':
        case 'replace':
          if (action == 'merge') {
            if (ids.length < 2 ||
                ids.any((id) => next[id]!.scope != item.scope)) {
              return invalid;
            }
            for (final id in ids.skip(1)) {
              next.remove(id);
            }
          }
          next[item.id] = item.withNextRevision(
            text: text,
            path: path,
            category: MemoryCategory.byName(op['category'] as String?),
            source: MemorySource.explicit,
            evidence: MemoryEvidence(
              sessionId: sid,
              timestamp: clock.millisecondsSinceEpoch,
            ),
            updatedAt: clock.millisecondsSinceEpoch,
          );
        default:
          return invalid;
      }
    }
    final changes = <String, MemoryItem?>{
      for (final id in {...before.keys, ...next.keys})
        if (before[id] != next[id]) id: next[id],
    };
    if (changes.isEmpty) return invalid;
    final summary = [
      if (deleteAll) '清空当前可访问的全部记忆（含全局）',
      for (final id in changes.keys)
        [
          if (before[id] != null)
            '原内容 [${before[id]!.scope.name}/${before[id]!.path}] ${before[id]!.text}',
          if (next[id] != null)
            '保存 [${next[id]!.scope.name}/${next[id]!.path}] ${next[id]!.text}'
          else
            '删除',
        ].join(' → '),
    ].join('\n');
    final pending = PendingMemoryConfirmation._(
      store,
      policy,
      load,
      userText,
      spokenAt ?? clock,
      changes,
      candidates,
      summary,
      clock,
    );
    if (ask || operations.length > 3 || changes.length > 3) {
      return MemoryMutationOutcome(
        ok: false,
        message: '等待用户确认',
        requiresConfirmation: true,
        pendingConfirmation: pending,
      );
    }
    return confirm(pending, policy: policy, now: now, stillActive: stillActive);
  }

  Future<MemoryMutationOutcome> forget({
    required MemoryPolicy policy,
    String? id,
    String? query,
    bool deleteAll = false,
    bool requireConfirmation = false,
    required bool isExplicitUserRequest,
    DateTime? now,
    bool Function()? stillActive,
  }) async {
    if (!policy.evaluate(MemoryOperation.activeSearch).isAllowed) {
      return invalid;
    }
    final ids = <String>[];
    if (!deleteAll) {
      if (id != null && id.trim().isNotEmpty) {
        ids.add(id.trim());
      } else if (query != null && query.trim().isNotEmpty) {
        final matches = await search(
          policy: policy,
          query: query,
          limit: 5,
          now: now,
        );
        ids.addAll(matches.map((m) => m.id));
      }
    }
    return applyToolOperations(
      policy: policy,
      operations: [
        for (final id in ids) {'op': 'remove', 'id': id},
      ],
      deleteAll: deleteAll,
      requireConfirmation: requireConfirmation,
      isExplicitUserRequest: isExplicitUserRequest,
      now: now,
      stillActive: stillActive,
    );
  }
}
