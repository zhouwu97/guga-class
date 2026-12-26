import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

import 'memory_filter.dart';
import 'memory_model.dart';

const gugaMemoryArchiveSchema = 'app.guga.memory.archive';
const gugaMemoryArchiveVersion = 1;
const gugaMemoryFileExtension = 'gugamem';

/// 移动端实测兼顾安全与流畅度的 Argon2id 参数边界：
/// - 默认：19 MiB / 2 次迭代 / 1 并行（符合 OWASP Argon2id 建议基线，低端机可平稳完成）
/// - 安全下限：8 MiB / 2 次迭代 / 1 并行（单元测试可通过显式参数测试边界）
/// - 导入资源上限：64 MiB / 10 次迭代 / 4 并行 / 文件 8 MiB / 条目 5000，防恶意包耗尽资源。
class MemoryKdfParams {
  const MemoryKdfParams({
    this.memoryKiB = 19456,
    this.iterations = 2,
    this.parallelism = 1,
  });

  factory MemoryKdfParams.fromJson(Map<String, dynamic> data) =>
      MemoryKdfParams(
        memoryKiB: (data['memoryKiB'] as num?)?.toInt() ?? 0,
        iterations: (data['iterations'] as num?)?.toInt() ?? 0,
        parallelism: (data['parallelism'] as num?)?.toInt() ?? 0,
      );

  static const int minMemoryKiB = 8192;
  static const int maxMemoryKiB = 65536;
  static const int minIterations = 2;
  static const int maxIterations = 10;
  static const int minParallelism = 1;
  static const int maxParallelism = 4;

  final int memoryKiB;
  final int iterations;
  final int parallelism;

  bool get isValid =>
      memoryKiB >= minMemoryKiB &&
      memoryKiB <= maxMemoryKiB &&
      iterations >= minIterations &&
      iterations <= maxIterations &&
      parallelism >= minParallelism &&
      parallelism <= maxParallelism;

  Map<String, dynamic> toJson() => {
    'memoryKiB': memoryKiB,
    'iterations': iterations,
    'parallelism': parallelism,
  };
}

const maxGugaMemFileBytes = 8 * 1024 * 1024;
const maxGugaMemItems = 5000;

enum MemoryArchiveErrorCode {
  fileTooLarge,
  malformedJson,
  unsupportedSchema,
  unsupportedVersion,
  unsupportedAlgorithm,
  invalidKdfParams,
  invalidPayload,
  wrongPassphraseOrTampered,
  tooManyItems,
}

class MemoryArchiveException implements Exception {
  const MemoryArchiveException(this.code, this.message);
  final MemoryArchiveErrorCode code;
  final String message;

  @override
  String toString() => message;
}

enum PassphraseStrength { weak, medium, strong }

PassphraseStrength evaluatePassphraseStrength(String passphrase) {
  final p = passphrase.trim();
  if (p.length < 8) return PassphraseStrength.weak;
  var classes = 0;
  if (RegExp(r'[a-z]').hasMatch(p)) classes++;
  if (RegExp(r'[A-Z]').hasMatch(p)) classes++;
  if (RegExp(r'[0-9]').hasMatch(p)) classes++;
  if (RegExp(r'[^A-Za-z0-9]').hasMatch(p)) classes++;
  if (p.length >= 14 && classes >= 3) return PassphraseStrength.strong;
  if (p.length >= 10 && classes >= 2) return PassphraseStrength.medium;
  return PassphraseStrength.weak;
}

/// 生成高熵随机恢复口令（4 组 5 字符，去易混淆字符，约 100-bit 熵）。
String generateRecoveryPassphrase() {
  const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  final rng = Random.secure();
  String group() =>
      List.generate(5, (_) => alphabet[rng.nextInt(alphabet.length)]).join();
  return '${group()}-${group()}-${group()}-${group()}';
}

String suggestedMemoryArchiveFilename([DateTime? now]) {
  final d = now ?? DateTime.now();
  final y = d.year.toString().padLeft(4, '0');
  final m = d.month.toString().padLeft(2, '0');
  final day = d.day.toString().padLeft(2, '0');
  return 'guga-memory-$y$m$day.$gugaMemoryFileExtension';
}

List<int> _archiveAad({
  required String schema,
  required int formatVersion,
  required String kdf,
  required MemoryKdfParams kdfParams,
  required String cipher,
}) => utf8.encode(
  '$schema|v$formatVersion|$kdf|m=${kdfParams.memoryKiB}|i=${kdfParams.iterations}|p=${kdfParams.parallelism}|$cipher',
);

/// 在独立 Isolate 中派生 Argon2id 256-bit 密钥，避免阻塞 Flutter 主线程渲染。
Future<List<int>> deriveArchiveKeyInIsolate({
  required String passphrase,
  required List<int> salt,
  required MemoryKdfParams params,
}) async {
  final memory = params.memoryKiB;
  final iterations = params.iterations;
  final parallelism = params.parallelism;
  final saltCopy = List<int>.from(salt);
  return Isolate.run(() async {
    final algorithm = Argon2id(
      memory: memory,
      parallelism: parallelism,
      iterations: iterations,
      hashLength: 32,
    );
    final secretKey = await algorithm.deriveKeyFromPassword(
      password: passphrase,
      nonce: saltCopy,
    );
    return secretKey.extractBytes();
  });
}

Map<String, dynamic> _exportItem(MemoryItem item) {
  final json = item.toJson()..remove('sessionId');
  if (json['evidence'] case final Map ev) {
    ev
      ..remove('sessionId')
      ..remove('messageId')
      ..remove('quote')
      ..remove('additional');
    if (ev.isEmpty) json.remove('evidence');
  }
  return json;
}

/// 导出为加密 `.gugamem` 迁移包（仅含用户选中的长期记忆与分类元数据，绝不含密钥、凭据、授权或聊天记录）。
Future<String> exportMemoryArchive({
  required List<MemoryItem> items,
  required String passphrase,
  MemoryKdfParams kdfParams = const MemoryKdfParams(),
  DateTime? now,
}) async {
  if (passphrase.isEmpty) {
    throw const MemoryArchiveException(
      MemoryArchiveErrorCode.invalidPayload,
      '迁移口令不能为空',
    );
  }
  if (!kdfParams.isValid) {
    throw const MemoryArchiveException(
      MemoryArchiveErrorCode.invalidKdfParams,
      'KDF 参数不在安全范围内',
    );
  }
  final clock = now ?? DateTime.now();
  final cleanItems = <Map<String, dynamic>>[];
  for (final item in items) {
    if (!item.isActive || item.isExpired(clock)) continue;
    if (containsForbiddenMemory(item.text)) continue;
    // 剥离来源会话正文或敏感字段，仅保留迁移所需长期记忆元数据
    cleanItems.add(_exportItem(item));
    if (cleanItems.length > maxGugaMemItems) {
      throw const MemoryArchiveException(
        MemoryArchiveErrorCode.tooManyItems,
        '导出记忆条目数量超出上限（最多 $maxGugaMemItems 条）',
      );
    }
  }

  final rng = Random.secure();
  final salt = List<int>.generate(16, (_) => rng.nextInt(256));
  final keyBytes = await deriveArchiveKeyInIsolate(
    passphrase: passphrase,
    salt: salt,
    params: kdfParams,
  );
  final cipher = AesGcm.with256bits();
  final nonce = cipher.newNonce();
  final aad = _archiveAad(
    schema: gugaMemoryArchiveSchema,
    formatVersion: gugaMemoryArchiveVersion,
    kdf: 'argon2id',
    kdfParams: kdfParams,
    cipher: 'aes-256-gcm',
  );
  final plaintext = utf8.encode(
    jsonEncode({
      'exportedAt': clock.millisecondsSinceEpoch,
      'itemCount': cleanItems.length,
      'items': cleanItems,
    }),
  );
  final box = await cipher.encrypt(
    plaintext,
    secretKey: SecretKey(keyBytes),
    nonce: nonce,
    aad: aad,
  );

  return const JsonEncoder.withIndent('  ').convert({
    'schema': gugaMemoryArchiveSchema,
    'formatVersion': gugaMemoryArchiveVersion,
    'kdf': 'argon2id',
    'kdfParams': kdfParams.toJson(),
    'salt': base64Encode(salt),
    'cipher': 'aes-256-gcm',
    'nonce': base64Encode(box.nonce),
    'ciphertext': base64Encode(box.cipherText),
    'authenticationTag': base64Encode(box.mac.bytes),
  });
}

class DecryptedMemoryArchive {
  const DecryptedMemoryArchive({
    required this.exportedAt,
    required this.items,
    required this.skippedInvalidCount,
  });

  final int exportedAt;
  final List<MemoryItem> items;
  final int skippedInvalidCount;
}

/// 校验并解密 `.gugamem` 文件。
/// 在执行 KDF 前严格检查文件体积、格式版本、算法和 KDF 参数上下限。
Future<DecryptedMemoryArchive> decryptMemoryArchive({
  required String rawContent,
  required String passphrase,
  DateTime? now,
}) async {
  final byteLen = utf8.encode(rawContent).length;
  if (byteLen > maxGugaMemFileBytes) {
    throw const MemoryArchiveException(
      MemoryArchiveErrorCode.fileTooLarge,
      '迁移文件体积超过 8 MB 上限，已拒绝导入',
    );
  }
  if (passphrase.isEmpty) {
    throw const MemoryArchiveException(
      MemoryArchiveErrorCode.wrongPassphraseOrTampered,
      '请输入迁移口令',
    );
  }

  Object? decoded;
  try {
    decoded = jsonDecode(rawContent);
  } on FormatException {
    throw const MemoryArchiveException(
      MemoryArchiveErrorCode.malformedJson,
      '迁移文件不是合法的 JSON 封装格式',
    );
  }
  if (decoded is! Map) {
    throw const MemoryArchiveException(
      MemoryArchiveErrorCode.malformedJson,
      '迁移文件结构无效',
    );
  }

  final schema = decoded['schema'];
  if (schema != gugaMemoryArchiveSchema) {
    throw const MemoryArchiveException(
      MemoryArchiveErrorCode.unsupportedSchema,
      '不支持的迁移文件类型',
    );
  }
  final formatVersion = decoded['formatVersion'];
  if (formatVersion is! int || formatVersion != gugaMemoryArchiveVersion) {
    throw const MemoryArchiveException(
      MemoryArchiveErrorCode.unsupportedVersion,
      '不支持的迁移文件版本，请升级应用后再试',
    );
  }
  if (decoded['kdf'] != 'argon2id' || decoded['cipher'] != 'aes-256-gcm') {
    throw const MemoryArchiveException(
      MemoryArchiveErrorCode.unsupportedAlgorithm,
      '不支持的加密或密钥派生算法',
    );
  }
  if (decoded['kdfParams'] is! Map) {
    throw const MemoryArchiveException(
      MemoryArchiveErrorCode.invalidKdfParams,
      '缺少合法的 KDF 参数',
    );
  }
  final kdfParams = MemoryKdfParams.fromJson(
    Map<String, dynamic>.from(decoded['kdfParams'] as Map),
  );
  if (!kdfParams.isValid) {
    throw const MemoryArchiveException(
      MemoryArchiveErrorCode.invalidKdfParams,
      'KDF 参数超出允许范围（防止资源耗尽），已拒绝解密',
    );
  }

  List<int> salt, nonce, ciphertext, tag;
  try {
    salt = base64Decode(decoded['salt'] as String);
    nonce = base64Decode(decoded['nonce'] as String);
    ciphertext = base64Decode(decoded['ciphertext'] as String);
    tag = base64Decode(decoded['authenticationTag'] as String);
  } catch (_) {
    throw const MemoryArchiveException(
      MemoryArchiveErrorCode.invalidPayload,
      '迁移文件密文或认证标签字段损坏',
    );
  }
  if (salt.length < 8 ||
      salt.length > 64 ||
      nonce.length != 12 ||
      tag.length != 16) {
    throw const MemoryArchiveException(
      MemoryArchiveErrorCode.invalidPayload,
      '迁移文件加密参数长度异常',
    );
  }

  final keyBytes = await deriveArchiveKeyInIsolate(
    passphrase: passphrase,
    salt: salt,
    params: kdfParams,
  );
  final aad = _archiveAad(
    schema: gugaMemoryArchiveSchema,
    formatVersion: formatVersion,
    kdf: 'argon2id',
    kdfParams: kdfParams,
    cipher: 'aes-256-gcm',
  );
  final cipher = AesGcm.with256bits();
  List<int> plainBytes;
  try {
    plainBytes = await cipher.decrypt(
      SecretBox(ciphertext, nonce: nonce, mac: Mac(tag)),
      secretKey: SecretKey(keyBytes),
      aad: aad,
    );
  } on SecretBoxAuthenticationError {
    throw const MemoryArchiveException(
      MemoryArchiveErrorCode.wrongPassphraseOrTampered,
      '口令错误，或迁移文件密文/元数据已被篡改',
    );
  } catch (_) {
    throw const MemoryArchiveException(
      MemoryArchiveErrorCode.wrongPassphraseOrTampered,
      '解密失败，请核对迁移口令与文件完整性',
    );
  }

  Object? inner;
  try {
    inner = jsonDecode(utf8.decode(plainBytes));
  } on FormatException {
    throw const MemoryArchiveException(
      MemoryArchiveErrorCode.invalidPayload,
      '解密后的记忆数据格式无效',
    );
  }
  if (inner is! Map || inner['items'] is! List) {
    throw const MemoryArchiveException(
      MemoryArchiveErrorCode.invalidPayload,
      '解密后的记忆结构缺失 items 列表',
    );
  }
  final rawList = inner['items'] as List;
  if (rawList.length > maxGugaMemItems) {
    throw const MemoryArchiveException(
      MemoryArchiveErrorCode.tooManyItems,
      '迁移包内记忆条目超过上限（最多 $maxGugaMemItems 条）',
    );
  }

  final clock = now ?? DateTime.now();
  final items = <MemoryItem>[];
  var skipped = 0;
  for (final raw in rawList) {
    if (raw is! Map) {
      skipped++;
      continue;
    }
    final item = MemoryItem.fromJson(Map<String, dynamic>.from(raw));
    if (item.id.isEmpty ||
        item.text.isEmpty ||
        containsForbiddenMemory(item.text) ||
        !item.isActive ||
        item.isExpired(clock)) {
      skipped++;
      continue;
    }
    items.add(item);
  }

  return DecryptedMemoryArchive(
    exportedAt: (inner['exportedAt'] as num?)?.toInt() ?? 0,
    items: items,
    skippedInvalidCount: skipped,
  );
}

enum MemoryImportDisposition {
  add,
  duplicateSkip,
  conflict,
  lockedKeepLocal,
  tombstonedSkip,
  unmappedWorkspace,
}

enum MemoryConflictChoice { keepLocal, useImported, keepBoth }

class MemoryImportPreviewEntry {
  const MemoryImportPreviewEntry({
    required this.incoming,
    required this.disposition,
    this.existing,
    this.reason = '',
  });

  final MemoryItem incoming;
  final MemoryImportDisposition disposition;
  final MemoryItem? existing;
  final String reason;
}

class MemoryImportPreview {
  const MemoryImportPreview({
    required this.entries,
    required this.unmappedWorkspaceIds,
  });

  final List<MemoryImportPreviewEntry> entries;
  final Set<String> unmappedWorkspaceIds;

  int get addCount =>
      entries.where((e) => e.disposition == MemoryImportDisposition.add).length;
  int get conflictCount => entries
      .where((e) => e.disposition == MemoryImportDisposition.conflict)
      .length;
  int get skipCount => entries
      .where(
        (e) =>
            e.disposition == MemoryImportDisposition.duplicateSkip ||
            e.disposition == MemoryImportDisposition.lockedKeepLocal ||
            e.disposition == MemoryImportDisposition.tombstonedSkip,
      )
      .length;
  int get unmappedCount => entries
      .where((e) => e.disposition == MemoryImportDisposition.unmappedWorkspace)
      .length;
}

/// 生成非破坏性合并预览：逐项识别相同 UUID、同语义键同作用域、相似内容、
/// 冲突条目、锁定保护、已删除记录以及无法映射到本机课表的 workspaceId。
MemoryImportPreview previewMemoryImport({
  required List<MemoryItem> existing,
  required List<MemoryItem> incoming,
  required Set<String> localWorkspaceIds,
  List<MemoryTombstone> tombstones = const [],
  DateTime? now,
}) {
  final clock = now ?? DateTime.now();
  final existingById = {for (final m in existing) m.id: m};
  final tombstoneIds = {for (final t in tombstones) t.id};
  final tombstoneHashes = {for (final t in tombstones) t.textHash};
  final entries = <MemoryImportPreviewEntry>[];
  final unmappedWs = <String>{};

  for (final item in incoming) {
    if (item.isExpired(clock) || containsForbiddenMemory(item.text)) continue;

    final fp = syncMemoryTextFingerprint(item.text);
    if (tombstoneIds.contains(item.id) || tombstoneHashes.contains(fp)) {
      entries.add(
        MemoryImportPreviewEntry(
          incoming: item,
          disposition: MemoryImportDisposition.tombstonedSkip,
          reason: '本机曾显式删除过该记忆，默认跳过',
        ),
      );
      continue;
    }

    // 无法映射到新设备课表的 workspace 记忆保持隔离
    if (item.scope == MemoryScope.workspace &&
        (item.workspaceId == null ||
            !localWorkspaceIds.contains(item.workspaceId))) {
      if (item.workspaceId != null && item.workspaceId!.isNotEmpty) {
        unmappedWs.add(item.workspaceId!);
      }
      entries.add(
        MemoryImportPreviewEntry(
          incoming: item,
          disposition: MemoryImportDisposition.unmappedWorkspace,
          reason: '原课表在当前设备不存在，将保持隔离直至映射目标课表',
        ),
      );
      continue;
    }

    // 1. 相同 UUID
    final byId = existingById[item.id];
    if (byId != null) {
      if (normalizeMemoryText(byId.text) == normalizeMemoryText(item.text) &&
          byId.category == item.category &&
          byId.path == item.path) {
        entries.add(
          MemoryImportPreviewEntry(
            incoming: item,
            existing: byId,
            disposition: MemoryImportDisposition.duplicateSkip,
            reason: '本机已有相同记忆',
          ),
        );
      } else if (byId.locked) {
        entries.add(
          MemoryImportPreviewEntry(
            incoming: item,
            existing: byId,
            disposition: MemoryImportDisposition.lockedKeepLocal,
            reason: '本机对应记忆已锁定，默认保留本机版本',
          ),
        );
      } else {
        entries.add(
          MemoryImportPreviewEntry(
            incoming: item,
            existing: byId,
            disposition: MemoryImportDisposition.conflict,
            reason: '同 ID 记忆内容不同，需要选择保留本机、采用导入或同时保留',
          ),
        );
      }
      continue;
    }

    // 2. 同作用域 + 同语义键/高度相似
    MemoryItem? semanticMatch;
    final inSlots = extractMemorySlots(
      item.text,
      explicitSubject: item.subject,
      explicitKey: item.semanticKey,
      explicitQualifier: item.qualifier,
    );
    for (final loc in existing) {
      if (loc.scope != item.scope) continue;
      if (loc.scope == MemoryScope.workspace &&
          loc.workspaceId != item.workspaceId) {
        continue;
      }
      if (normalizeMemoryText(loc.text) == normalizeMemoryText(item.text)) {
        semanticMatch = loc;
        break;
      }
      final locSlots = extractMemorySlots(
        loc.text,
        explicitSubject: loc.subject,
        explicitKey: loc.semanticKey,
        explicitQualifier: loc.qualifier,
      );
      if (loc.category == item.category &&
          locSlots.semanticKey != null &&
          locSlots.semanticKey == inSlots.semanticKey &&
          locSlots.qualifier == inSlots.qualifier) {
        semanticMatch = loc;
        break;
      }
      if (loc.category == item.category &&
          memorySimilarity(loc.text, item.text) >= 0.78 &&
          locSlots.qualifier == inSlots.qualifier) {
        semanticMatch = loc;
        break;
      }
    }

    if (semanticMatch != null) {
      if (normalizeMemoryText(semanticMatch.text) ==
          normalizeMemoryText(item.text)) {
        entries.add(
          MemoryImportPreviewEntry(
            incoming: item,
            existing: semanticMatch,
            disposition: MemoryImportDisposition.duplicateSkip,
            reason: '与本机记忆内容一致',
          ),
        );
      } else if (semanticMatch.locked) {
        entries.add(
          MemoryImportPreviewEntry(
            incoming: item,
            existing: semanticMatch,
            disposition: MemoryImportDisposition.lockedKeepLocal,
            reason: '命中本机已锁定记忆，默认保留本机版本',
          ),
        );
      } else {
        entries.add(
          MemoryImportPreviewEntry(
            incoming: item,
            existing: semanticMatch,
            disposition: MemoryImportDisposition.conflict,
            reason: '与本机同语义记忆存在差异（不单凭时间戳覆盖）',
          ),
        );
      }
      continue;
    }

    entries.add(
      MemoryImportPreviewEntry(
        incoming: item,
        disposition: MemoryImportDisposition.add,
        reason: '新增记忆',
      ),
    );
  }

  return MemoryImportPreview(
    entries: entries,
    unmappedWorkspaceIds: unmappedWs,
  );
}

/// 按用户确认的冲突决策与课表映射，生成原子提交后的记忆集合。
/// 未映射作用域的记忆若未提供映射目标，则保持隔离（不混入当前课表或全局）。
List<MemoryItem> applyMemoryImportMerge({
  required List<MemoryItem> existing,
  required MemoryImportPreview preview,
  Map<String, MemoryConflictChoice> conflictChoices = const {},
  Map<String, String> workspaceMapping = const {},
  bool allowImportTombstoned = false,
  DateTime? now,
}) {
  final clock = now ?? DateTime.now();
  final ts = clock.millisecondsSinceEpoch;
  final merged = List<MemoryItem>.from(existing);

  for (final entry in preview.entries) {
    final inc = entry.incoming.copyWith(source: MemorySource.imported);
    switch (entry.disposition) {
      case MemoryImportDisposition.duplicateSkip:
      case MemoryImportDisposition.lockedKeepLocal:
        continue;
      case MemoryImportDisposition.tombstonedSkip:
        if (!allowImportTombstoned) continue;
        merged.add(inc);
      case MemoryImportDisposition.unmappedWorkspace:
        final mappedTarget = entry.incoming.workspaceId != null
            ? workspaceMapping[entry.incoming.workspaceId!]
            : null;
        if (mappedTarget == null || mappedTarget.isEmpty) {
          // 保持隔离：不放入未授权课表或全局
          continue;
        }
        if (mappedTarget == '__global__') {
          merged.add(
            inc.copyWith(scope: MemoryScope.global, clearWorkspaceId: true),
          );
        } else {
          merged.add(
            inc.copyWith(
              scope: MemoryScope.workspace,
              workspaceId: mappedTarget,
            ),
          );
        }
      case MemoryImportDisposition.add:
        merged.add(inc);
      case MemoryImportDisposition.conflict:
        final choice =
            conflictChoices[inc.id] ?? MemoryConflictChoice.keepLocal;
        if (choice == MemoryConflictChoice.keepLocal) continue;
        if (choice == MemoryConflictChoice.keepBoth) {
          merged.add(
            MemoryItem.create(
              category: inc.category,
              type: inc.type,
              path: inc.path,
              scope: inc.scope,
              workspaceId: inc.workspaceId,
              text: inc.text,
              subject: inc.subject,
              semanticKey: inc.semanticKey,
              semanticValue: inc.semanticValue,
              qualifier: inc.qualifier,
              source: MemorySource.imported,
              now: clock,
              expires: inc.expires,
              pinned: inc.pinned,
              important: inc.important,
            ),
          );
        } else if (choice == MemoryConflictChoice.useImported &&
            entry.existing != null) {
          final idx = merged.indexWhere((m) => m.id == entry.existing!.id);
          if (idx >= 0 && !merged[idx].locked) {
            merged[idx] = merged[idx]
                .withNextRevision(
                  text: inc.text,
                  category: inc.category,
                  type: inc.type,
                  path: inc.path,
                  source: MemorySource.imported,
                  updatedAt: ts,
                  subject: inc.subject,
                  semanticKey: inc.semanticKey,
                  semanticValue: inc.semanticValue,
                  qualifier: inc.qualifier,
                  expires: inc.expires,
                  reason: '从加密迁移包导入覆盖',
                  evidence: MemoryEvidence(timestamp: ts),
                )
                .copyWith(important: inc.important);
          }
        }
    }
  }
  return merged;
}

/// 高级明文导出：Markdown 记忆摘要（使用前界面必须提示明文隐私风险并获得用户确认）。
String exportMemoriesAsMarkdown(List<MemoryItem> items) {
  final buf = StringBuffer()
    ..writeln('# 咕嘎 AI 长期记忆摘要（明文导出）')
    ..writeln()
    ..writeln('> 注意：本文件为未加密明文，请妥善保管，切勿随课表分享或上传至公共位置。')
    ..writeln();
  final byType = {
    MemoryType.user: [
      for (final m in items)
        if (m.type == MemoryType.user) m,
    ],
    MemoryType.context: [
      for (final m in items)
        if (m.type == MemoryType.context) m,
    ],
  };
  for (final entry in byType.entries) {
    if (entry.value.isEmpty) continue;
    buf.writeln('## ${entry.key.title}');
    buf.writeln();
    for (final m in entry.value) {
      final tags = [
        m.category.title,
        m.path,
        m.scope.title,
        if (m.pinned) '置顶',
        if (m.locked) '已锁定',
      ].join(' · ');
      buf.writeln('- [$tags] ${m.text}');
    }
    buf.writeln();
  }
  return buf.toString();
}

/// 高级明文导出：JSON 记忆数据（仅用于用户查看与自主留存，不承诺外部平台直接导入）。
String exportMemoriesAsPlainJson(List<MemoryItem> items) =>
    const JsonEncoder.withIndent('  ').convert({
      'format': 'guga-memory-plaintext-v1',
      'warning': 'Plaintext export for personal archival only.',
      'items': [
        for (final m in items)
          if (!containsForbiddenMemory(m.text)) _exportItem(m),
      ],
    });
