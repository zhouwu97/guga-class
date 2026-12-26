import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show Listenable, ValueNotifier;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import '../security/memory_policy.dart';
import 'memory_filter.dart';
import 'memory_model.dart';

const _memoryVault = FlutterSecureStorage(
  aOptions: AndroidOptions(encryptedSharedPreferences: true),
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  ),
);
const _memoryKeyName = 'ai.memory.key';
const _maxSupportedEnvelopeVersion = 2;
const _maxSupportedDocVersion = 2;
const _snapshotRetention = Duration(days: 7);
const _tombstoneRetention = Duration(days: 90);
const _maxTombstones = 256;

enum MemoryStoreStatus {
  ok,
  empty,
  fileMissing,
  readError,
  keyUnavailable,
  authFailed,
  unsupportedVersion,
  corrupted;

  bool get isFailure =>
      this == readError ||
      this == keyUnavailable ||
      this == authFailed ||
      this == unsupportedVersion ||
      this == corrupted;

  String get userMessage => switch (this) {
    ok || empty || fileMissing => '',
    readError => '无法读取本地记忆文件，已进入只读保护模式',
    keyUnavailable => '系统安全密钥不可用，已暂停写入以保护记忆数据',
    authFailed => '记忆文件完整性校验失败（AES-GCM 认证未通过），已进入只读保护模式',
    unsupportedVersion => '记忆文件版本高于当前应用支持范围，已进入只读保护模式',
    corrupted => '记忆文件结构已损坏，已进入只读保护模式',
  };
}

class MemoryStoreException implements Exception {
  const MemoryStoreException(this.status, this.message);
  final MemoryStoreStatus status;
  final String message;

  @override
  String toString() => message;
}

class MemoryLoadResult {
  const MemoryLoadResult({
    required this.status,
    required this.items,
    this.tombstones = const [],
    this.reviewAfter = 0,
    this.errorMessage,
    this.hasRecoverySnapshot = false,
    this.generation = 0,
  });

  final MemoryStoreStatus status;
  final int generation;
  final List<MemoryItem> items;
  final List<MemoryTombstone> tombstones;

  /// 只允许整理此时刻之后的新证据。与有期限的内容指纹分开保存。
  final int reviewAfter;
  final String? errorMessage;
  final bool hasRecoverySnapshot;

  bool get readOnlyProtected => status.isFailure;
}

class _MemoryState {
  _MemoryState({
    required this.status,
    required this.items,
    required this.tombstones,
    this.reviewAfter = 0,
    this.errorMessage,
  });

  final MemoryStoreStatus status;
  final List<MemoryItem> items;
  final List<MemoryTombstone> tombstones;
  final int reviewAfter;
  final String? errorMessage;
}

/// 长期记忆加密存储：
/// 固定落在 ApplicationSupportDirectory/ai_memory/memories.json，
/// 使用系统安全存储里的 256-bit 密钥做 AES-256-GCM 加密，不进课表备份和导出。
///
/// 安全保证：
/// - 区分空库、文件不存在、读失败、密钥不可用、GCM 认证失败、版本不支持、结构损坏；
/// - 任何读取/解密异常绝不返回可覆盖的空库，而是进入只读保护态并阻止写入覆盖原文件；
/// - 维护带保留期的加密恢复快照，且严格遵守删除记忆与清空记忆操作；
/// - 所有读改写通过串行队列执行，避免并发覆盖。
class MemoryStore {
  MemoryStore({this.root, this.keyProvider});

  final Directory? root;
  final Future<List<int>> Function()? keyProvider;
  final _cipher = AesGcm.with256bits();
  Future<void> _tail = Future.value();
  List<int>? _cachedKey;

  MemoryStoreStatus _lastStatus = MemoryStoreStatus.empty;
  String? _lastError;
  bool _readOnlyProtected = false;

  int _generation = 0;
  int get generation => _generation;
  // 外发回查结果只绑定内容变更，成功交付后的使用次数更新不撤销原件。
  final _contentGeneration = ValueNotifier<int>(0);
  int _clearEpoch = 0;
  int get clearEpoch => _clearEpoch;
  int get contentGeneration => _contentGeneration.value;
  // 通知在途请求重新核对自己的来源，不广播记忆正文或标识。
  Listenable get contentChanges => _contentGeneration;
  MemoryStoreStatus get lastStatus => _lastStatus;
  String? get lastError => _lastError;
  bool get readOnlyProtected => _readOnlyProtected;

  // 写出请求前不能再异步读盘。只保留范围、期限和证据标识，不缓存正文。
  final _access =
      <
        String,
        ({
          MemoryScope scope,
          int revision,
          String? workspace,
          String? session,
          int? expires,
          MemoryEvidenceKey? evidence,
        })
      >{};
  int _reviewAfter = 0;
  int get reviewAfter => _reviewAfter;

  void _indexAccess(List<MemoryItem> active, int reviewAfter) {
    _reviewAfter = reviewAfter;
    _access.clear();
    for (final m in active) {
      if (!usableMemory(m)) continue;
      _access[m.id] = (
        scope: m.scope,
        revision: m.revision,
        workspace: m.workspaceId,
        session: m.sessionId,
        expires: m.expires,
        evidence: m.originalUserEvidence,
      );
    }
  }

  bool accessible(
    String id,
    MemoryPolicy policy, {
    MemoryEvidenceKey? evidence,
    int? revision,
  }) {
    final item = _access[id];
    return !readOnlyProtected &&
        item != null &&
        (revision == null || revision == item.revision) &&
        (evidence == null || item.evidence == evidence) &&
        (item.expires == null ||
            item.expires! > DateTime.now().millisecondsSinceEpoch) &&
        policy.canAccessScope(
          scope: item.scope.name,
          itemWorkspaceId: item.workspace,
          itemSessionId: item.session,
        );
  }

  Future<File> file() async {
    final dir =
        root ??
        Directory('${(await getApplicationSupportDirectory()).path}/ai_memory');
    return File('${dir.path}/memories.json');
  }

  Future<File> snapshotFile() async {
    final mainFile = await file();
    return File('${mainFile.parent.path}/memories.bak.json');
  }

  Future<SecretKey> _key({required bool allowCreate}) async {
    if (_cachedKey != null) return SecretKey(_cachedKey!);
    if (keyProvider != null) {
      try {
        final provided = await keyProvider!();
        if (provided.length != 32) {
          throw const MemoryStoreException(
            MemoryStoreStatus.keyUnavailable,
            '记忆加密密钥长度无效',
          );
        }
        _cachedKey = List<int>.from(provided);
        return SecretKey(_cachedKey!);
      } catch (e) {
        if (e is MemoryStoreException) rethrow;
        throw const MemoryStoreException(
          MemoryStoreStatus.keyUnavailable,
          '无法读取记忆加密密钥',
        );
      }
    }
    try {
      final existing = await _memoryVault.read(key: _memoryKeyName);
      if (existing != null && existing.isNotEmpty) {
        final bytes = base64Decode(existing);
        if (bytes.length == 32) {
          _cachedKey = bytes;
          return SecretKey(bytes);
        }
        throw const MemoryStoreException(
          MemoryStoreStatus.keyUnavailable,
          '系统安全存储中的记忆密钥格式异常',
        );
      }
      if (!allowCreate) {
        throw const MemoryStoreException(
          MemoryStoreStatus.keyUnavailable,
          '系统安全存储中缺少记忆解密密钥',
        );
      }
      final rng = Random.secure();
      final fresh = List<int>.generate(32, (_) => rng.nextInt(256));
      await _memoryVault.write(key: _memoryKeyName, value: base64Encode(fresh));
      _cachedKey = fresh;
      return SecretKey(fresh);
    } catch (e) {
      if (e is MemoryStoreException) rethrow;
      throw const MemoryStoreException(
        MemoryStoreStatus.keyUnavailable,
        '无法访问系统安全存储',
      );
    }
  }

  Future<T> _serialize<T>(Future<T> Function() action) {
    final task = _tail.then((_) => action());
    _tail = task.then((_) {}, onError: (_) {});
    return task;
  }

  Future<bool> _hasValidSnapshot({DateTime? now}) async {
    final snap = await snapshotFile();
    if (!await snap.exists()) return false;
    try {
      final raw = jsonDecode(await snap.readAsString());
      if (raw is! Map || raw['enc'] != 'aes-256-gcm') return false;
      final savedAt = (raw['snapshotAt'] as num?)?.toInt();
      if (savedAt == null) return true;
      final clock = now ?? DateTime.now();
      if (clock.millisecondsSinceEpoch - savedAt >
          _snapshotRetention.inMilliseconds) {
        await snap.delete();
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<_MemoryState> _readFile(File target, {DateTime? now}) async {
    if (!await target.exists()) {
      return _MemoryState(
        status: MemoryStoreStatus.fileMissing,
        items: [],
        tombstones: [],
      );
    }

    String rawString;
    try {
      rawString = await target.readAsString();
    } catch (_) {
      return _MemoryState(
        status: MemoryStoreStatus.readError,
        items: [],
        tombstones: [],
        errorMessage: MemoryStoreStatus.readError.userMessage,
      );
    }

    if (rawString.trim().isEmpty) {
      return _MemoryState(
        status: MemoryStoreStatus.corrupted,
        items: [],
        tombstones: [],
        errorMessage: MemoryStoreStatus.corrupted.userMessage,
      );
    }

    Object? raw;
    try {
      raw = jsonDecode(rawString);
    } on FormatException {
      return _MemoryState(
        status: MemoryStoreStatus.corrupted,
        items: [],
        tombstones: [],
        errorMessage: MemoryStoreStatus.corrupted.userMessage,
      );
    }

    if (raw is! Map) {
      return _MemoryState(
        status: MemoryStoreStatus.corrupted,
        items: [],
        tombstones: [],
        errorMessage: MemoryStoreStatus.corrupted.userMessage,
      );
    }

    final envVersion = (raw['v'] as num?)?.toInt() ?? 1;
    if (envVersion > _maxSupportedEnvelopeVersion || envVersion < 1) {
      return _MemoryState(
        status: MemoryStoreStatus.unsupportedVersion,
        items: [],
        tombstones: [],
        errorMessage: MemoryStoreStatus.unsupportedVersion.userMessage,
      );
    }

    String plain;
    if (raw['enc'] == 'aes-256-gcm') {
      final nonceRaw = raw['nonce'];
      final ctRaw = raw['ct'];
      final macRaw = raw['mac'];
      if (nonceRaw is! String || ctRaw is! String || macRaw is! String) {
        return _MemoryState(
          status: MemoryStoreStatus.corrupted,
          items: [],
          tombstones: [],
          errorMessage: MemoryStoreStatus.corrupted.userMessage,
        );
      }
      SecretKey key;
      try {
        key = await _key(allowCreate: false);
      } on MemoryStoreException catch (e) {
        return _MemoryState(
          status: e.status,
          items: [],
          tombstones: [],
          errorMessage: e.message,
        );
      }
      try {
        final box = SecretBox(
          base64Decode(ctRaw),
          nonce: base64Decode(nonceRaw),
          mac: Mac(base64Decode(macRaw)),
        );
        final aad = envVersion >= 2
            ? utf8.encode('guga-memory-v$envVersion')
            : const <int>[];
        final bytes = await _cipher.decrypt(box, secretKey: key, aad: aad);
        plain = utf8.decode(bytes);
      } on SecretBoxAuthenticationError {
        return _MemoryState(
          status: MemoryStoreStatus.authFailed,
          items: [],
          tombstones: [],
          errorMessage: MemoryStoreStatus.authFailed.userMessage,
        );
      } catch (_) {
        return _MemoryState(
          status: MemoryStoreStatus.corrupted,
          items: [],
          tombstones: [],
          errorMessage: MemoryStoreStatus.corrupted.userMessage,
        );
      }
    } else if (raw['items'] is List && raw['enc'] == null) {
      // 兼容旧版明文存储文件
      plain = jsonEncode(raw);
    } else {
      return _MemoryState(
        status: MemoryStoreStatus.corrupted,
        items: [],
        tombstones: [],
        errorMessage: MemoryStoreStatus.corrupted.userMessage,
      );
    }

    Object? doc;
    try {
      doc = jsonDecode(plain);
    } on FormatException {
      return _MemoryState(
        status: MemoryStoreStatus.corrupted,
        items: [],
        tombstones: [],
        errorMessage: MemoryStoreStatus.corrupted.userMessage,
      );
    }

    if (doc is! Map || doc['items'] is! List) {
      return _MemoryState(
        status: MemoryStoreStatus.corrupted,
        items: [],
        tombstones: [],
        errorMessage: MemoryStoreStatus.corrupted.userMessage,
      );
    }
    final docVersion = (doc['v'] as num?)?.toInt() ?? 1;
    if (docVersion > _maxSupportedDocVersion || docVersion < 1) {
      return _MemoryState(
        status: MemoryStoreStatus.unsupportedVersion,
        items: [],
        tombstones: [],
        errorMessage: MemoryStoreStatus.unsupportedVersion.userMessage,
      );
    }

    final clock = now ?? DateTime.now();
    final items = <MemoryItem>[];
    for (final entry in doc['items'] as List) {
      if (entry is! Map) continue;
      var item = MemoryItem.fromJson(Map<String, dynamic>.from(entry));
      if (raw['enc'] == 'aes-256-gcm' &&
          entry['undo'] is List &&
          (item.source == MemorySource.periodic ||
              item.source == MemorySource.explicit)) {
        item = item.copyWith(
          undoItems: [
            for (final old in (entry['undo'] as List).whereType<Map>().take(8))
              MemoryItem.fromJson(Map<String, dynamic>.from(old)),
          ],
        );
      }
      if (item.id.isNotEmpty &&
          item.text.isNotEmpty &&
          item.isActive &&
          !item.isExpired(clock)) {
        items.add(item);
      }
    }

    var reviewAfter = (doc['reviewAfter'] as num?)?.toInt() ?? 0;
    final tombstones = <MemoryTombstone>[];
    if (doc['tombstones'] is List) {
      final cutoff = clock.subtract(_tombstoneRetention).millisecondsSinceEpoch;
      for (final entry in doc['tombstones'] as List) {
        if (entry is! Map) continue;
        final t = MemoryTombstone.fromJson(Map<String, dynamic>.from(entry));
        if (!t.review) reviewAfter = max(reviewAfter, t.deletedAt);
        if (t.textHash.isNotEmpty && t.deletedAt >= cutoff) {
          tombstones.add(t);
        }
      }
    }

    return _MemoryState(
      status: items.isEmpty ? MemoryStoreStatus.empty : MemoryStoreStatus.ok,
      items: items,
      tombstones: tombstones,
      reviewAfter: reviewAfter,
    );
  }

  Future<_MemoryState> _readRaw({
    DateTime? now,
    required bool throwOnFailure,
  }) async {
    final f = await file();
    final state = await _readFile(f, now: now);
    _lastStatus = state.status;
    _lastError = state.errorMessage;
    _readOnlyProtected = state.status.isFailure;
    _indexAccess(state.items, state.reviewAfter);
    if (throwOnFailure && state.status.isFailure) {
      throw MemoryStoreException(
        state.status,
        state.errorMessage ?? state.status.userMessage,
      );
    }
    return state;
  }

  Future<String> _encryptEnvelope(
    List<MemoryItem> active,
    List<MemoryTombstone> tombstones, {
    required int reviewAfter,
    int? snapshotAt,
  }) async {
    final trimmedTombstones = tombstones.length > _maxTombstones
        ? tombstones.sublist(tombstones.length - _maxTombstones)
        : tombstones;
    final payload = utf8.encode(
      jsonEncode({
        'v': _maxSupportedDocVersion,
        if (reviewAfter > 0) 'reviewAfter': reviewAfter,
        'items': [
          for (final item in active)
            {
              ...item.toJson(),
              if (item.undoItems.isNotEmpty)
                'undo': [for (final m in item.undoItems) m.toJson()],
            },
        ],
        if (trimmedTombstones.isNotEmpty)
          'tombstones': [for (final t in trimmedTombstones) t.toJson()],
      }),
    );
    final key = await _key(allowCreate: true);
    final box = await _cipher.encrypt(
      payload,
      secretKey: key,
      nonce: _cipher.newNonce(),
      aad: utf8.encode('guga-memory-v$_maxSupportedEnvelopeVersion'),
    );
    return jsonEncode({
      'v': _maxSupportedEnvelopeVersion,
      'enc': 'aes-256-gcm',
      'nonce': base64Encode(box.nonce),
      'ct': base64Encode(box.cipherText),
      'mac': base64Encode(box.mac.bytes),
      if (snapshotAt != null) 'snapshotAt': snapshotAt,
    });
  }

  Future<void> _writeRaw(
    List<MemoryItem> items,
    List<MemoryTombstone> tombstones, {
    required int reviewAfter,
    DateTime? now,
    bool purgeSnapshot = false,
    bool usageOnly = false,
    bool Function()? canCommit,
  }) async {
    void requireCurrent() {
      if (canCommit != null && !canCommit()) throw StateError('记忆写入已取消');
    }

    requireCurrent();
    final clock = now ?? DateTime.now();
    final active = [
      for (final item in items)
        if (item.isActive && !item.isExpired(clock)) item,
    ];
    final cutoff = clock.subtract(_tombstoneRetention).millisecondsSinceEpoch;
    final cleanTombstones = [
      for (final t in tombstones)
        if (t.textHash.isNotEmpty && t.deletedAt >= cutoff) t,
    ];

    final f = await file();
    await f.parent.create(recursive: true);
    final snap = await snapshotFile();

    // 主文件和恢复快照一起准备，授权失效时两个文件都保持原样。
    String? backup;
    if (purgeSnapshot) {
      if (active.isNotEmpty) {
        backup = await _encryptEnvelope(
          active,
          cleanTombstones,
          reviewAfter: reviewAfter,
          snapshotAt: clock.millisecondsSinceEpoch,
        );
      }
    } else if (await f.exists() && !_readOnlyProtected) {
      try {
        final previous = await _readFile(f, now: clock);
        if (!previous.status.isFailure && previous.items.isNotEmpty) {
          backup = await _encryptEnvelope(
            previous.items,
            previous.tombstones,
            reviewAfter: previous.reviewAfter,
            snapshotAt: clock.millisecondsSinceEpoch,
          );
        }
      } catch (_) {}
    }

    final envelope = await _encryptEnvelope(
      active,
      cleanTombstones,
      reviewAfter: reviewAfter,
    );
    requireCurrent();
    final pending = File('${f.path}.tmp');
    final snapPending = File('${snap.path}.tmp');
    try {
      await pending.writeAsString(envelope, flush: true);
      if (backup != null) {
        await snapPending.writeAsString(backup, flush: true);
      }
      // 最后一次授权和替换之间不能再让出事件循环。先清理有删除内容的旧快照。
      requireCurrent();
      if (backup != null) {
        snapPending.renameSync(snap.path);
      } else if (purgeSnapshot && snap.existsSync()) {
        snap.deleteSync();
      }
      pending.renameSync(f.path);
      _indexAccess(active, reviewAfter);
      _generation++;
      if (!usageOnly) _contentGeneration.value++;
    } finally {
      if (pending.existsSync()) pending.deleteSync();
      if (snapPending.existsSync()) snapPending.deleteSync();
    }
    _lastStatus = active.isEmpty
        ? MemoryStoreStatus.empty
        : MemoryStoreStatus.ok;
    _lastError = null;
    _readOnlyProtected = false;
  }

  /// 读取记忆及完整状态（区分空库与各类故障，不静默降级）。
  Future<MemoryLoadResult> loadDetailed({DateTime? now}) =>
      _serialize(() async {
        final state = await _readRaw(now: now, throwOnFailure: false);
        final hasSnap = await _hasValidSnapshot(now: now);
        return MemoryLoadResult(
          status: state.status,
          items: state.items,
          tombstones: state.tombstones,
          reviewAfter: state.reviewAfter,
          errorMessage: state.errorMessage,
          hasRecoverySnapshot: hasSnap,
          generation: _generation,
        );
      });

  Future<List<MemoryItem>> load({DateTime? now}) => _serialize(() async {
    final state = await _readRaw(now: now, throwOnFailure: false);
    return state.items;
  });

  /// 按 ID 从加密记忆库读取单条记忆（用于渲染会话中仅存 ID 的引用）。
  Future<MemoryItem?> getById(String id, {DateTime? now}) =>
      _serialize(() async {
        final state = await _readRaw(now: now, throwOnFailure: false);
        for (final item in state.items) {
          if (item.id == id) return item;
        }
        return null;
      });

  Future<MemoryConsolidationResult> upsert(
    MemoryDraft draft, {
    String? sessionId,
    DateTime? now,
  }) => upsertWithOptions(draft, sessionId: sessionId, now: now);

  Future<MemoryConsolidationResult> upsertWithOptions(
    MemoryDraft draft, {
    String? sessionId,
    DateTime? now,
    bool allowOverwriteLocked = false,
    bool Function()? canCommit,
  }) => _serialize(() async {
    final state = await _readRaw(now: now, throwOnFailure: true);
    final result = consolidateMemory(
      state.items,
      draft,
      sessionId: sessionId,
      now: now,
      tombstones: state.tombstones,
      reviewAfter: state.reviewAfter,
      allowOverwriteLocked: allowOverwriteLocked,
    );
    if (!result.rejected) {
      await _writeRaw(
        result.items,
        state.tombstones,
        reviewAfter: state.reviewAfter,
        now: now,
        canCommit: canCommit,
      );
    }
    return result;
  });

  Future<void> update(MemoryItem item, {DateTime? now}) =>
      updateItem(item, now: now);

  Future<MemoryItem> updateItem(
    MemoryItem item, {
    DateTime? now,
    bool allowOverwriteLocked = true,
    int? expectedRevision,
    String? reason,
  }) => _serialize(() async {
    if (containsForbiddenMemory(item.text)) {
      throw const FormatException('记忆不能包含密码、密钥、学号、身份证、手机号或具体住址');
    }
    final state = await _readRaw(now: now, throwOnFailure: true);
    final clock = now ?? DateTime.now();
    final ts = clock.millisecondsSinceEpoch;
    final idx = state.items.indexWhere((e) => e.id == item.id);
    if (expectedRevision != null &&
        (idx < 0 || state.items[idx].revision != expectedRevision)) {
      throw const FormatException('记忆已修改或删除，请重新打开');
    }
    MemoryItem updated;
    if (idx >= 0) {
      final prev = state.items[idx];
      if (prev.locked && !allowOverwriteLocked) {
        throw const MemoryStoreException(MemoryStoreStatus.ok, '已锁定的记忆不可自动修改');
      }
      if (prev.text != item.text) {
        updated = prev
            .withNextRevision(
              text: item.text,
              category: item.category,
              type: item.type,
              path: item.path,
              scope: item.scope,
              workspaceId: item.workspaceId,
              source: MemorySource.manual,
              updatedAt: ts,
              subject: item.subject,
              semanticKey: item.semanticKey,
              semanticValue: item.semanticValue,
              qualifier: item.qualifier,
              // 手工改写的正文不能让旧引文继续为新的结论作证。
              evidence: MemoryEvidence(timestamp: ts),
              confidence: item.confidence,
              expires: item.expires,
              clearExpires: item.expires == null,
              reason: reason ?? '手动编辑',
            )
            .copyWith(pinned: item.pinned, locked: item.locked);
      } else {
        updated = item.copyWith(updated: ts, revision: prev.revision + 1);
      }
      state.items[idx] = updated;
    } else {
      updated = item.copyWith(updated: ts);
      state.items.add(updated);
    }
    await _writeRaw(
      state.items,
      state.tombstones,
      now: clock,
      reviewAfter: state.reviewAfter,
    );
    return updated;
  });

  /// 在同一串行事务内比对预览版本并提交，避免确认期间覆盖其它编辑。
  Future<bool> commitPreview({
    required Map<String, int> revisions,
    required int reviewAfter,
    required Map<String, MemoryItem?> changes,
    Set<String> superseded = const {},
    bool review = false,
    required bool Function() canCommit,
    DateTime? now,
  }) => _serialize(() async {
    final state = await _readRaw(now: now, throwOnFailure: true);
    if (!canCommit() ||
        reviewAfter != state.reviewAfter ||
        revisions.length != state.items.length ||
        state.items.any((m) => revisions[m.id] != m.revision)) {
      return false;
    }
    final tombstones = [...state.tombstones];
    final clock = now ?? DateTime.now();
    final forget = changes.containsValue(null) || superseded.isNotEmpty;
    for (final item in state.items) {
      if (changes.containsKey(item.id) &&
          (changes[item.id] == null || superseded.contains(item.id))) {
        tombstones.add(
          MemoryTombstone(
            id: item.id,
            textHash: syncMemoryTextFingerprint(item.text),
            deletedAt: clock.millisecondsSinceEpoch,
            review: review,
          ),
        );
      }
    }
    await _writeRaw(
      [
        for (final m in state.items)
          if (!changes.containsKey(m.id)) m,
        ...changes.values.whereType<MemoryItem>(),
      ],
      tombstones,
      // 模型整理会为被替换的旧值留下删除标记，但不能吞掉其他会话待整理的原话。
      reviewAfter: forget && !review
          ? max(state.reviewAfter, clock.millisecondsSinceEpoch)
          : state.reviewAfter,
      now: clock,
      purgeSnapshot: forget,
      canCommit: canCommit,
    );
    return true;
  });

  Future<void> remove(String id, {DateTime? now}) =>
      removeBatch([id], now: now);

  Future<int> removeBatch(Iterable<String> ids, {DateTime? now}) =>
      _serialize(() async {
        final idSet = ids.toSet();
        if (idSet.isEmpty) return 0;
        final state = await _readRaw(now: now, throwOnFailure: true);
        final clock = now ?? DateTime.now();
        final ts = clock.millisecondsSinceEpoch;
        var removed = 0;
        final remaining = <MemoryItem>[];
        final nextTombstones = List<MemoryTombstone>.from(state.tombstones);
        for (final item in state.items) {
          if (idSet.contains(item.id)) {
            removed++;
            nextTombstones.add(
              MemoryTombstone(
                id: item.id,
                textHash: syncMemoryTextFingerprint(item.text),
                deletedAt: ts,
              ),
            );
          } else {
            remaining.add(item);
          }
        }
        if (removed > 0) {
          await _writeRaw(
            remaining,
            nextTombstones,
            reviewAfter: max(state.reviewAfter, ts),
            now: clock,
            purgeSnapshot: true,
          );
        }
        return removed;
      });

  /// 删除指定会话派生的记忆（删除来源会话时由用户选择调用）。
  Future<int> removeBySession(String sessionId, {DateTime? now}) => _serialize(
    () async {
      final state = await _readRaw(now: now, throwOnFailure: true);
      final ids = [
        for (final item in state.items)
          if (item.sessionId == sessionId ||
              item.evidence?.sessionId == sessionId ||
              item.evidence?.additional.any((e) => e.sessionId == sessionId) ==
                  true)
            item.id,
      ];
      if (ids.isEmpty) return 0;
      final clock = now ?? DateTime.now();
      final ts = clock.millisecondsSinceEpoch;
      final idSet = ids.toSet();
      final remaining = <MemoryItem>[];
      final nextTombstones = List<MemoryTombstone>.from(state.tombstones);
      for (final item in state.items) {
        if (idSet.contains(item.id)) {
          nextTombstones.add(
            MemoryTombstone(
              id: item.id,
              textHash: syncMemoryTextFingerprint(item.text),
              deletedAt: ts,
            ),
          );
        } else {
          remaining.add(item);
        }
      }
      await _writeRaw(
        remaining,
        nextTombstones,
        reviewAfter: max(state.reviewAfter, ts),
        now: clock,
        purgeSnapshot: true,
      );
      return ids.length;
    },
  );

  /// 撤销单次变更并校验 revision，避免旧操作覆盖后来更新的记忆。
  Future<bool> undoChange({
    required String itemId,
    required int expectedRevision,
    MemoryItem? previous,
    List<MemoryItem> merged = const [],
    DateTime? now,
  }) => _serialize(() async {
    final state = await _readRaw(now: now, throwOnFailure: true);
    final idx = state.items.indexWhere((e) => e.id == itemId);
    if (idx < 0 || previous != null && previous.id != itemId) return false;
    if (state.items[idx].revision != expectedRevision) {
      return false;
    }
    final ts = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final tombstones = [...state.tombstones];
    if (merged.isNotEmpty) {
      final changed = state.items[idx];
      if (previous == null ||
          changed.source != MemorySource.periodic ||
          state.reviewAfter > changed.updated ||
          merged.map((m) => m.id).toSet().length != merged.length) {
        return false;
      }
      for (final m in merged) {
        final hash = syncMemoryTextFingerprint(m.text);
        if (m.isExpired(now) ||
            state.items.any((v) => v.id == m.id) ||
            !tombstones.any(
              (t) =>
                  t.id == m.id &&
                  t.deletedAt == changed.updated &&
                  t.textHash == hash,
            )) {
          return false;
        }
        tombstones.removeWhere((t) => t.id == m.id && t.textHash == hash);
        state.items.add(m.copyWith(revision: m.revision + 1, updated: ts));
      }
    }
    if (previous == null) {
      final removed = state.items.removeAt(idx);
      tombstones.add(
        MemoryTombstone(
          id: removed.id,
          textHash: syncMemoryTextFingerprint(removed.text),
          deletedAt: ts,
        ),
      );
    } else {
      // 撤销更正时恢复旧值的可用性，同时禁止后台用被撤销的证据重放。
      final restored = syncMemoryTextFingerprint(previous.text);
      final countBeforeRestore = tombstones.length;
      tombstones.removeWhere((t) => t.id == itemId && t.textHash == restored);
      if (tombstones.length < countBeforeRestore) {
        tombstones.add(
          MemoryTombstone(
            id: itemId,
            textHash: syncMemoryTextFingerprint(state.items[idx].text),
            deletedAt: ts,
          ),
        );
      }
      // 撤销也生成新版本，使旧预览失效。
      state.items[idx] = previous.copyWith(
        revision: expectedRevision + 1,
        updated: ts,
      );
    }
    await _writeRaw(
      state.items,
      tombstones,
      now: now,
      reviewAfter: max(state.reviewAfter, ts),
      purgeSnapshot: true,
    );
    return true;
  });

  Future<void> restore(MemoryItem item, {DateTime? now}) =>
      _serialize(() async {
        final state = await _readRaw(now: now, throwOnFailure: true);
        final fp = syncMemoryTextFingerprint(item.text);
        final nextTombstones = [
          for (final t in state.tombstones)
            if (t.id != item.id && t.textHash != fp) t,
        ];
        final idx = state.items.indexWhere((e) => e.id == item.id);
        if (idx >= 0) {
          state.items[idx] = item;
        } else {
          state.items.add(item);
        }
        await _writeRaw(
          state.items,
          nextTombstones,
          now: now,
          reviewAfter: state.reviewAfter,
        );
      });

  /// 记录实际由工具读到的记忆，更新 lastUsedAt 与 useCount。
  Future<void> recordUsage(
    Iterable<String> ids, {
    Map<String, int>? revisions,
    DateTime? now,
    bool Function()? canCommit,
  }) => _serialize(() async {
    if (canCommit != null && !canCommit()) return;
    final idSet = ids.toSet();
    if (idSet.isEmpty) return;
    final state = await _readRaw(now: now, throwOnFailure: false);
    if (state.status.isFailure || state.items.isEmpty) return;
    final ts = (now ?? DateTime.now()).millisecondsSinceEpoch;
    var changed = false;
    for (var i = 0; i < state.items.length; i++) {
      final item = state.items[i];
      if (idSet.contains(item.id) &&
          (revisions == null || revisions[item.id] == item.revision)) {
        state.items[i] = state.items[i].copyWith(
          lastUsedAt: ts,
          useCount: state.items[i].useCount + 1,
        );
        changed = true;
      }
    }
    if (changed) {
      await _writeRaw(
        state.items,
        state.tombstones,
        reviewAfter: state.reviewAfter,
        usageOnly: true,
        now: now,
        canCommit: canCommit,
      );
    }
  });

  /// 原子替换全部记忆（用于迁移导入提交，写入前校验非只读保护态）。
  Future<void> commitImported(
    List<MemoryItem> nextItems, {
    List<MemoryTombstone>? nextTombstones,
    DateTime? now,
  }) => _serialize(() async {
    final state = await _readRaw(now: now, throwOnFailure: true);
    await _writeRaw(
      nextItems,
      nextTombstones ?? state.tombstones,
      reviewAfter: state.reviewAfter,
      now: now,
    );
  });

  /// 清除全部记忆、删除标记及恢复快照。只保留加密的时间边界，
  /// 避免其他会话中尚未处理的原话在下次周期整理时重新生成个人资料。
  Future<void> clearAll({DateTime? now}) => _serialize(() async {
    _clearEpoch++;
    await _writeRaw(
      const [],
      const [],
      now: now,
      purgeSnapshot: true,
      reviewAfter: (now ?? DateTime.now()).millisecondsSinceEpoch,
    );
  });

  /// 从加密恢复快照恢复记忆库，解除只读保护态。
  Future<MemoryLoadResult> recoverFromSnapshot({DateTime? now}) =>
      _serialize(() async {
        final snap = await snapshotFile();
        if (!await snap.exists()) {
          throw const MemoryStoreException(
            MemoryStoreStatus.fileMissing,
            '没有可用的加密恢复快照',
          );
        }
        final state = await _readFile(snap, now: now);
        if (state.status.isFailure) {
          throw MemoryStoreException(state.status, '恢复快照也无法解密或已损坏');
        }
        _readOnlyProtected = false;
        await _writeRaw(
          state.items,
          state.tombstones,
          reviewAfter: state.reviewAfter,
          now: now,
          purgeSnapshot: true,
        );
        return MemoryLoadResult(
          status: state.items.isEmpty
              ? MemoryStoreStatus.empty
              : MemoryStoreStatus.ok,
          items: state.items,
          tombstones: state.tombstones,
          reviewAfter: state.reviewAfter,
          hasRecoverySnapshot: state.items.isNotEmpty,
        );
      });
}
