import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/memory/memory_model.dart';
import 'package:guga_schedule/features/ai/memory/memory_portability.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';

final _devKeyA = List<int>.generate(32, (i) => (i + 10) & 0xff);
final _devKeyB = List<int>.generate(32, (i) => (i + 88) & 0xff);
// 测试中采用满足安全下限的最小参数以加速自动化验证
const _fastSafeKdf = MemoryKdfParams(
  memoryKiB: MemoryKdfParams.minMemoryKiB,
  iterations: MemoryKdfParams.minIterations,
  parallelism: 1,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('阶段三：加密记忆迁移 (.gugamem)', () {
    test('正确口令加密导出与跨设备解密重加密，且不含凭据或会话正文', () async {
      final dirA = await Directory.systemTemp.createTemp('guga-dev-a-');
      final dirB = await Directory.systemTemp.createTemp('guga-dev-b-');
      addTearDown(() async {
        await dirA.delete(recursive: true);
        await dirB.delete(recursive: true);
      });

      final storeA = MemoryStore(root: dirA, keyProvider: () async => _devKeyA);
      await storeA.upsert(
        const MemoryDraft(
          category: MemoryCategory.profile,
          text: '软件工程大三学生',
          source: MemorySource.manual,
          path: 'user/profile',
        ),
        sessionId: 'secret-session-id',
      );
      await storeA.upsert(
        const MemoryDraft(
          category: MemoryCategory.routine,
          text: '工作日早上 7:30 起床',
          source: MemorySource.manual,
          scope: MemoryScope.workspace,
          workspaceId: 'term-2026-fall',
        ),
      );

      final entry = (await storeA.load()).first;
      await storeA.updateItem(
        entry.copyWith(
          important: true,
          evidence: const MemoryEvidence(
            sessionId: 'secret-session-id',
            messageId: 'm0',
            quote: '第一段原话',
            additional: [
              MemoryEvidence(
                sessionId: '另一会话',
                messageId: 'm6',
                quote: '第二段原话',
              ),
            ],
          ),
        ),
      );
      final pass = generateRecoveryPassphrase();
      expect(evaluatePassphraseStrength(pass), PassphraseStrength.strong);
      expect(evaluatePassphraseStrength('123456'), PassphraseStrength.weak);

      final archive = await exportMemoryArchive(
        items: await storeA.load(),
        passphrase: pass,
        kdfParams: _fastSafeKdf,
      );
      // 密文封装字段齐全且不泄露出任何明文记忆或 sessionId
      final env = jsonDecode(archive) as Map<String, dynamic>;
      expect(env['schema'], gugaMemoryArchiveSchema);
      expect(env['formatVersion'], gugaMemoryArchiveVersion);
      expect(env['kdf'], 'argon2id');
      expect(env['cipher'], 'aes-256-gcm');
      expect(archive, isNot(contains('软件工程')));
      expect(archive, isNot(contains('secret-session-id')));

      // 设备 B 用不同设备密钥导入
      final decrypted = await decryptMemoryArchive(
        rawContent: archive,
        passphrase: pass,
      );
      expect(decrypted.items.length, 2);
      expect(
        decrypted.items.singleWhere((m) => m.id == entry.id).important,
        isTrue,
      );
      for (final raw in [
        jsonEncode(decrypted.items),
        exportMemoriesAsPlainJson(await storeA.load()),
      ]) {
        for (final secret in ['第一段原话', '第二段原话', '另一会话', 'secret-session-id']) {
          expect(raw, isNot(contains(secret)));
        }
      }
      expect(decrypted.items.every((m) => m.sessionId == null), isTrue);

      final storeB = MemoryStore(root: dirB, keyProvider: () async => _devKeyB);
      final preview = previewMemoryImport(
        existing: await storeB.load(),
        incoming: decrypted.items,
        localWorkspaceIds: const {'term-2026-fall'},
      );
      expect(preview.addCount, 2);
      final merged = applyMemoryImportMerge(
        existing: await storeB.load(),
        preview: preview,
      );
      await storeB.commitImported(merged);
      final loadedB = await storeB.load();
      expect(loadedB.length, 2);
      expect(loadedB.any((m) => m.text == '软件工程大三学生'), isTrue);
    });

    test('错误口令、密文篡改、元数据篡改、非法 KDF、超大文件与未知版本全部拒绝', () async {
      final items = [
        MemoryItem.create(
          category: MemoryCategory.goal,
          text: '期末高数 90 分以上',
          source: MemorySource.manual,
        ),
      ];
      final archive = await exportMemoryArchive(
        items: items,
        passphrase: 'Correct-Horse-Battery-99',
        kdfParams: _fastSafeKdf,
      );

      // 1. 错误口令
      await expectLater(
        decryptMemoryArchive(
          rawContent: archive,
          passphrase: 'Wrong-Passphrase-00',
        ),
        throwsA(
          isA<MemoryArchiveException>().having(
            (e) => e.code,
            'code',
            MemoryArchiveErrorCode.wrongPassphraseOrTampered,
          ),
        ),
      );

      // 2. 密文篡改
      final tamperedCt = Map<String, dynamic>.from(jsonDecode(archive) as Map);
      final ctBytes = base64Decode(tamperedCt['ciphertext'] as String);
      ctBytes[0] ^= 0xff;
      tamperedCt['ciphertext'] = base64Encode(ctBytes);
      await expectLater(
        decryptMemoryArchive(
          rawContent: jsonEncode(tamperedCt),
          passphrase: 'Correct-Horse-Battery-99',
        ),
        throwsA(
          isA<MemoryArchiveException>().having(
            (e) => e.code,
            'code',
            MemoryArchiveErrorCode.wrongPassphraseOrTampered,
          ),
        ),
      );

      // 3. 元数据篡改（修改 kdfParams.iterations 破坏 AAD）
      final tamperedMeta = Map<String, dynamic>.from(
        jsonDecode(archive) as Map,
      );
      tamperedMeta['kdfParams'] = {
        'memoryKiB': _fastSafeKdf.memoryKiB,
        'iterations': _fastSafeKdf.iterations + 1,
        'parallelism': 1,
      };
      await expectLater(
        decryptMemoryArchive(
          rawContent: jsonEncode(tamperedMeta),
          passphrase: 'Correct-Horse-Battery-99',
        ),
        throwsA(
          isA<MemoryArchiveException>().having(
            (e) => e.code,
            'code',
            MemoryArchiveErrorCode.wrongPassphraseOrTampered,
          ),
        ),
      );

      // 4. 非法 KDF 参数（恶意超大内存 DoS 与低于安全下限）
      for (final badMem in [1024, 512 * 1024]) {
        final badKdf = Map<String, dynamic>.from(jsonDecode(archive) as Map);
        badKdf['kdfParams'] = {
          'memoryKiB': badMem,
          'iterations': 2,
          'parallelism': 1,
        };
        await expectLater(
          decryptMemoryArchive(
            rawContent: jsonEncode(badKdf),
            passphrase: 'Correct-Horse-Battery-99',
          ),
          throwsA(
            isA<MemoryArchiveException>().having(
              (e) => e.code,
              'code',
              MemoryArchiveErrorCode.invalidKdfParams,
            ),
          ),
        );
      }

      // 5. 超大文件（> 8 MiB）在解析前立即拒绝
      final huge = ' ' * (maxGugaMemFileBytes + 16);
      await expectLater(
        decryptMemoryArchive(
          rawContent: huge,
          passphrase: 'Correct-Horse-Battery-99',
        ),
        throwsA(
          isA<MemoryArchiveException>().having(
            (e) => e.code,
            'code',
            MemoryArchiveErrorCode.fileTooLarge,
          ),
        ),
      );

      // 6. 未知版本拒绝
      final unknownVer = Map<String, dynamic>.from(jsonDecode(archive) as Map)
        ..['formatVersion'] = 99;
      await expectLater(
        decryptMemoryArchive(
          rawContent: jsonEncode(unknownVer),
          passphrase: 'Correct-Horse-Battery-99',
        ),
        throwsA(
          isA<MemoryArchiveException>().having(
            (e) => e.code,
            'code',
            MemoryArchiveErrorCode.unsupportedVersion,
          ),
        ),
      );
    });

    test('非破坏性合并：重复跳过、冲突三选一、锁定保护、已删跳过、未映射课表保持隔离', () {
      final now = DateTime(2026, 12, 13, 12);
      final localSame = MemoryItem.create(
        category: MemoryCategory.preference,
        text: '回答尽量简短',
        source: MemorySource.manual,
        now: now,
      );
      final localLocked = MemoryItem.create(
        category: MemoryCategory.routine,
        text: '晚上 11 点必须睡觉',
        source: MemorySource.manual,
        locked: true,
        now: now,
      );
      final localConflict = MemoryItem.create(
        category: MemoryCategory.goal,
        text: '本学期绩点目标 3.6',
        source: MemorySource.manual,
        now: now,
      );
      const deletedText = '已手动删除的旧记忆';
      final deletedItem = MemoryItem.create(
        category: MemoryCategory.preference,
        text: deletedText,
        source: MemorySource.manual,
        now: now,
      );
      final tombstone = MemoryTombstone(
        id: deletedItem.id,
        textHash: 'unused-hash',
        deletedAt: now.millisecondsSinceEpoch,
      );

      final incoming = [
        localSame, // 重复
        localLocked.copyWith(text: '晚上 12 点再睡'), // 命中锁定
        localConflict.copyWith(text: '本学期绩点目标 3.9'), // 同 ID 冲突
        deletedItem, // 已删 tombstone
        MemoryItem.create(
          category: MemoryCategory.topic,
          text: '旧课表专属复习进度',
          source: MemorySource.manual,
          scope: MemoryScope.workspace,
          workspaceId: 'unknown-ws-999',
          now: now,
        ),
        MemoryItem.create(
          category: MemoryCategory.profile,
          text: '来自新设备的补充背景',
          source: MemorySource.manual,
          now: now,
        ),
      ];

      final preview = previewMemoryImport(
        existing: [localSame, localLocked, localConflict],
        incoming: incoming,
        localWorkspaceIds: const {'ws-local-1'},
        tombstones: [tombstone],
        now: now,
      );
      expect(preview.addCount, 1);
      expect(preview.conflictCount, 1);
      expect(preview.unmappedCount, 1);
      expect(preview.skipCount, 3); // duplicate + locked + tombstoned

      // 未提供映射时，未映射课表保持隔离；冲突选 useImported；锁定项仍保留原值
      final merged = applyMemoryImportMerge(
        existing: [localSame, localLocked, localConflict],
        preview: preview,
        conflictChoices: {localConflict.id: MemoryConflictChoice.useImported},
        now: now,
      );
      expect(merged.any((m) => m.text == '旧课表专属复习进度'), isFalse);
      expect(merged.any((m) => m.text == '晚上 11 点必须睡觉'), isTrue);
      expect(merged.any((m) => m.text == '本学期绩点目标 3.9'), isTrue);
      expect(merged.any((m) => m.text == '来自新设备的补充背景'), isTrue);

      // 提供映射后，未映射课表记忆正确进入目标课表
      final mergedMapped = applyMemoryImportMerge(
        existing: [localSame, localLocked, localConflict],
        preview: preview,
        workspaceMapping: const {'unknown-ws-999': 'ws-local-1'},
        now: now,
      );
      final mapped = mergedMapped.firstWhere((m) => m.text == '旧课表专属复习进度');
      expect(mapped.workspaceId, 'ws-local-1');
    });

    test('旧版 v1 MemoryItem 无损升级及明文 Markdown/JSON 导出格式校验', () {
      final v1Json = {
        'id': 'legacy-1',
        'category': 'routine',
        'text': '午休半小时',
        'source': 'manual',
        'created': 1700000000000,
        'updated': 1700000000000,
        'pinned': true,
      };
      final upgraded = MemoryItem.fromJson(v1Json);
      expect(upgraded.schemaVersion, MemoryItem.currentSchemaVersion);
      expect(upgraded.type, MemoryType.user);
      expect(upgraded.path, 'user/routine');
      expect(upgraded.scope, MemoryScope.global);
      expect(upgraded.pinned, isTrue);
      expect(upgraded.important, isFalse);

      final md = exportMemoriesAsMarkdown([upgraded]);
      expect(md, contains('未加密明文'));
      expect(md, contains('午休半小时'));

      final plainJson =
          jsonDecode(exportMemoriesAsPlainJson([upgraded])) as Map;
      expect((plainJson['items'] as List).length, 1);
    });
  });
}
