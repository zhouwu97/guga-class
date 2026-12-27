import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/app_info.dart';
import 'package:guga_schedule/features/school_import/school_import.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';
import 'package:guga_schedule/updates/adapters.dart';
import 'package:guga_schedule/updates/adapter_page.dart';
import 'package:guga_schedule/updates/checker.dart';
import 'package:guga_schedule/updates/strict_json.dart';
import 'package:guga_schedule/updates/transport.dart';

/// 默认不让公告检查联网；专门的公告测试自己注入。
Future<Uint8List> offlineNotice({DownloadCancel? cancel}) async =>
    throw const SocketException('offline');

class MemoryAssets extends CachingAssetBundle {
  MemoryAssets(this.values);
  final Map<String, String> values;
  @override
  Future<ByteData> load(String key) async =>
      ByteData.sublistView(Uint8List.fromList(utf8.encode(values[key]!)));
}

/// 文件事务由单元测试覆盖；组件测试在内存中激活快照，
/// 避免 Flutter 假时钟阻塞 Windows 文件 IO。
class PageRepository extends AdapterRepository {
  PageRepository({
    required super.bundle,
    required super.directory,
    required super.enabled,
    required super.targetPlatform,
    required super.download,
    required super.keys,
    required super.sources,
    required this.resource,
  });
  final Uint8List resource;
  Completer<void>? installation;
  DownloadCancel? installationToken;
  AdapterSnapshot? displayed;
  @override
  AdapterSnapshot get current => displayed ?? super.current;
  @override
  Future<void> install(
    AdapterCandidate candidate, {
    DownloadCancel? cancel,
  }) async {
    installationToken = cancel;
    if (installation != null) await installation!.future;
    cancel?.check();
    displayed = await verifyBundle(resource, candidate);
    available = null;
    notifyListeners();
  }

  @override
  Future<void> restoreBundled() async {
    displayed = bundled;
    notifyListeners();
  }
}

class PageChecker extends UpdateChecker {
  PageChecker({
    required super.adapters,
    required super.stateFile,
    required super.enabled,
    super.now,
  });
  Completer<AdapterCandidate?>? pending;
  int directoryChecks = 0;
  @override
  Future<void> syncSchoolAdapters({bool openingDirectory = false}) async {
    if (openingDirectory) directoryChecks++;
  }

  @override
  Future<AdapterCandidate?> checkAdapters({bool automatic = false}) =>
      pending?.future ?? super.checkAdapters(automatic: automatic);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Python 和 Dart 共享 Ed25519 签名与摘要向量', () async {
    final vector =
        jsonDecode(
              File('test/fixtures/adapter-signature.json').readAsStringSync(),
            )
            as Map<String, dynamic>;
    final envelope = vector['envelope'] as Map<String, dynamic>;
    final payload = base64Decode(envelope['payload'] as String);
    expect(
      await Ed25519().verify(
        payload,
        signature: Signature(
          base64Decode(envelope['signature'] as String),
          publicKey: SimplePublicKey(
            base64Decode(vector['publicKey'] as String),
            type: KeyPairType.ed25519,
          ),
        ),
      ),
      isTrue,
    );
    expect(
      (await Sha256().hash(
        payload,
      )).bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
      vector['payloadSha256'],
    );
  });
  late Directory temp;
  late SimpleKeyPair key;
  late String publicKey;
  late MemoryAssets assets;
  late Map<String, dynamic> row;
  final sources = [
    Uri.parse('https://primary.invalid/'),
    Uri.parse('https://mirror.invalid/'),
  ];
  late Map<String, Uint8List> responses;
  late List<Uri> requests;
  late DateTime clock;
  Future<Uint8List> download(
    Uri uri, {
    required int limit,
    required Duration timeout,
    DownloadCancel? cancel,
    void Function(int)? progress,
  }) async {
    requests.add(uri);
    cancel?.check();
    final raw = responses[uri.toString()];
    if (raw == null) throw const SocketException('offline');
    if (raw.length > limit) throw const FormatException('too large');
    progress?.call(raw.length);
    return raw;
  }

  AdapterRepository repo({bool enabled = true, UpdateDownload? downloader}) =>
      AdapterRepository(
        bundle: assets,
        directory: () async => Directory('${temp.path}/resources'),
        enabled: enabled,
        targetPlatform: 'android',
        download: downloader ?? download,
        keys: {'test': publicKey},
        sources: sources,
      );

  Future<
    ({Uint8List envelope, Uint8List resource, Map<String, dynamic> candidate})
  >
  release({
    int sequence = 1,
    int? indexSequence,
    void Function(Map<String, dynamic>)? mutate,
    int minBuild = 1,
  }) async {
    final compatibility = {
      'platforms': ['android'],
      'minBuild': minBuild,
      'maxBuild': appBuild + 1,
      'schemaVersion': 1,
      'bridgeApi': 1,
    };
    final data = <String, dynamic>{
      'schemaVersion': 1,
      'sequence': sequence,
      'publishedAt': '2026-12-06T00:00:00Z',
      'notes': '修复课表',
      'compatibility': compatibility,
      'catalog': [Map<String, dynamic>.of(row)],
      'scripts': {'school.js': 'return 42;'},
      'licenses': {
        'warehouse-MIT.txt': 'MIT',
        'nju-Apache-2.0.txt': 'Apache',
        'adapter-sources.txt': 'source',
      },
    };
    mutate?.call(data);
    final raw = Uint8List.fromList(utf8.encode(jsonEncode(data)));
    final hash = (await Sha256().hash(
      raw,
    )).bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final candidate = <String, dynamic>{
      'sequence': sequence,
      'compatibility': compatibility,
      'file': 'adapters-$sequence-${hash.substring(0, 12)}.json',
      'bytes': raw.length,
      'sha256': hash,
      'notes': '修复课表',
      'schools': ['school/one'],
    };
    final payload = utf8.encode(
      jsonEncode({
        'sequence': indexSequence ?? sequence,
        'channel': 'adapter-stable-v1',
        'publishedAt': '2026-12-06T00:00:00Z',
        'candidates': [candidate],
      }),
    );
    final signature = await Ed25519().sign(payload, keyPair: key);
    final envelope = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'keyId': 'test',
          'payload': base64Encode(payload),
          'signature': base64Encode(signature.bytes),
        }),
      ),
    );
    return (envelope: envelope, resource: raw, candidate: candidate);
  }

  void serve(dynamic r, {bool primary = true}) {
    for (final source in sources.skip(primary ? 0 : 1)) {
      responses[source.resolve('index.json').toString()] =
          r.envelope as Uint8List;
      responses[source.resolve(r.candidate['file'] as String).toString()] =
          r.resource as Uint8List;
    }
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('guga-adapters-');
    key = await Ed25519().newKeyPairFromSeed(List.generate(32, (i) => i));
    publicKey = base64Encode((await key.extractPublicKey()).bytes);
    row = {
      'id': 'school/one',
      'school': '学校',
      'title': '学校教务',
      'source': 'local',
      'script': 'school.js',
      'status': 'script',
      'url': 'https://school.invalid/login',
      'origins': ['https://school.invalid'],
      'captureOrigins': ['https://school.invalid'],
    };
    assets = MemoryAssets({
      'assets/adapter-policy.json': File(
        'assets/adapter-policy.json',
      ).readAsStringSync(),
      'assets/schools.json': jsonEncode([row]),
      'assets/adapters/school.js': 'return 1;',
    });
    responses = {};
    requests = [];
    clock = DateTime.utc(2026, 12, 6);
  });
  tearDown(() async => temp.delete(recursive: true));

  test('缓存恢复性能样本：大包、多候选与事件循环心跳', () async {
    final r = await release(
      mutate: (data) {
        for (var i = 0; i < 5; i++) {
          (data['scripts'] as Map)['pad$i.js'] = 'x' * 900000;
        }
      },
    );
    final candidates = [
      for (var i = 2; i <= 30; i++)
        {
          ...r.candidate,
          'sequence': i,
          'sha256': '0' * 64,
          'file': 'adapters-$i-${'0' * 12}.json',
        },
      r.candidate,
    ];
    final payload = utf8.encode(
      jsonEncode({
        'channel': 'adapter-stable-v1',
        'sequence': 1,
        'publishedAt': '2026-12-06T00:00:00Z',
        'candidates': candidates,
      }),
    );
    final signature = await Ed25519().sign(payload, keyPair: key);
    final envelope = jsonEncode({
      'keyId': 'test',
      'payload': base64Encode(payload),
      'signature': base64Encode(signature.bytes),
    });
    final id = '1-${r.candidate['sha256']}';
    final cache = Directory('${temp.path}/resources/snapshots/$id');
    await cache.create(recursive: true);
    await File('${cache.path}/bundle.json').writeAsBytes(r.resource);
    await File('${cache.path}/index.json').writeAsString(envelope);
    await File(
      '${temp.path}/resources/state.json',
    ).writeAsString(jsonEncode({'active': id}));
    final watch = Stopwatch()..start();
    var previous = 0, longest = 0;
    final heartbeat = Timer.periodic(const Duration(milliseconds: 1), (_) {
      final elapsed = watch.elapsedMicroseconds;
      final gap = elapsed - previous;
      if (gap > longest) longest = gap;
      previous = elapsed;
    });
    final repository = repo();
    try {
      await repository.initialize();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(repository.current.sequence, 1);
      debugPrint(
        '缓存恢复：${watch.elapsedMilliseconds} ms，主 isolate 最大心跳间隔 ${(longest / 1000).toStringAsFixed(1)} ms',
      );
    } finally {
      heartbeat.cancel();
    }
  });

  testWidgets('管理页展示候选、应用更新、确认恢复内置', (tester) async {
    late PageRepository repository;
    late PageChecker checker;
    await tester.runAsync(() async {
      final r = await release();
      serve(r);
      repository = PageRepository(
        bundle: assets,
        directory: () async => Directory('${temp.path}/resources'),
        enabled: true,
        targetPlatform: 'android',
        download: download,
        keys: {'test': publicKey},
        sources: sources,
        resource: r.resource,
      );
      checker = PageChecker(
        adapters: repository,
        stateFile: () async => File('${temp.path}/checks.json'),
        enabled: false,
        now: () => clock,
      );
      await checker.initialize();
      await repository.checkUpdate();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: AdapterUpdatesPage(repository: repository, checker: checker),
      ),
    );
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pumpAndSettle();
    expect(find.text('下载并应用'), findsOneWidget);
    repository.installation = Completer<void>();
    await tester.tap(find.text('下载并应用'));
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(repository.installationToken!.cancelled, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(repository.installationToken!.cancelled, isTrue);
    repository.installation!.complete();
    await tester.pumpAndSettle();
    expect(find.text('已取消，仍在使用原有适配'), findsOneWidget);
    repository.installation = null;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.tap(find.text('下载并应用'));
    for (
      var step = 0;
      step < 200 && find.text('学校适配已更新').evaluate().isEmpty;
      step++
    ) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.pumpAndSettle();
    expect(
      repository.current.remote,
      isTrue,
      reason: find
          .byType(Text)
          .evaluate()
          .map((e) => (e.widget as Text).data)
          .join('|'),
    );
    expect(find.text('学校适配已更新'), findsOneWidget);
    checker.pending = Completer<AdapterCandidate?>();
    await tester.tap(find.text('检查更新'));
    await tester.pump();
    expect(find.text('取消下载'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    checker.pending!.complete(null);
    for (var i = 0; i < 5; i++) {
      await tester.pump();
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复内置适配'));
    await tester.pumpAndSettle();
    expect(find.text('恢复内置适配？'), findsOneWidget);
    await tester.tap(find.text('恢复'));
    for (var step = 0; step < 20; step++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.pumpAndSettle();
    expect(repository.current.remote, isFalse);
    expect(find.text('内置适配 · 0'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('导入页自动检查，新增学校立即匹配当前搜索，不用重新打开', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final query = TextEditingController(text: '新学校');
    addTearDown(query.dispose);
    final store = WorkspaceStore(File('${temp.path}/book.json'))
      ..book = Workbook.initial();
    late PageRepository repository;
    await tester.runAsync(() async {
      final r = await release(
        mutate: (d) {
          (d['catalog'] as List).add({
            ...row,
            'id': 'school/two',
            'school': '新学校',
            'title': '新学校本科生综合教务管理系统校内统一身份认证登录入口',
          });
        },
      );
      serve(r);
      repository = PageRepository(
        bundle: assets,
        directory: () async => Directory('${temp.path}/resources'),
        enabled: true,
        targetPlatform: 'android',
        download: download,
        keys: {'test': publicKey},
        sources: sources,
        resource: r.resource,
      );
      await repository.initialize();
    });
    final checker = PageChecker(
      adapters: repository,
      stateFile: () async => File('${temp.path}/checks.json'),
      enabled: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: SchoolDirectory(store, query: query, checker: checker),
        ),
      ),
    );
    await tester.runAsync(() async => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(checker.directoryChecks, 1);
    expect(find.text('未收录此学校'), findsOneWidget);
    await tester.runAsync(() async {
      await repository.install((await repository.checkUpdate())!);
    });
    await tester.pumpAndSettle();
    expect(query.text, '新学校');
    expect(find.text('新学校'), findsOneWidget);
    expect(find.text('找到 1 个入口'), findsOneWidget);
    expect(checker.directoryChecks, 1);
    await repository.restoreBundled();
    await tester.pumpAndSettle();
    expect(find.text('未收录此学校'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('严格 JSON 拒绝重复键、尾部与过深结构', () {
    for (final raw in [
      '{"a":1,"a":2}',
      '{"a":1,}',
      '[1,]',
      '${'[' * 70}0${']' * 70}',
    ]) {
      expect(() => strictJson(utf8.encode(raw)), throwsFormatException);
    }
    expect(strictJson(utf8.encode('{"a":[true,null,"中文\\"x"]}')), {
      'a': [true, null, '中文"x'],
    });
  });

  test('镜像回退、只检查索引、激活及重新启动验签', () async {
    final r = await release();
    serve(r, primary: false);
    final repository = repo();
    await repository.initialize();
    final pinned = repository.current;
    final candidate = await repository.checkUpdate();
    expect(requests.every((u) => u.path.endsWith('index.json')), isTrue);
    expect(candidate!.sequence, 1);
    await repository.install(candidate);
    expect(repository.current.sequence, 1);
    expect(await pinned.loadScript('school.js'), 'return 1;');
    expect(await repository.current.loadScript('school.js'), 'return 42;');
    final restarted = repo();
    await restarted.initialize();
    expect(restarted.current.remote, isTrue);
    await restarted.restoreBundled();
    expect(restarted.current.remote, isFalse);
    expect(restarted.highestResource, 1);
    final restored = repo();
    await restored.initialize();
    expect(restored.current.remote, isFalse);
  });

  test('签名篡改、摘要篡改和删除官方 ID 不会替换当前资源', () async {
    final r = await release();
    final repository = repo();
    await repository.initialize();
    final tampered = Map<String, dynamic>.from(
      jsonDecode(utf8.decode(r.envelope)) as Map,
    );
    tampered['payload'] = base64Encode(utf8.encode('{}'));
    await expectLater(
      repository.verifyIndex(
        Uint8List.fromList(utf8.encode(jsonEncode(tampered))),
      ),
      throwsFormatException,
    );
    serve(r);
    final c = (await repository.checkUpdate())!;
    for (final source in sources) {
      responses[source.resolve(c.file).toString()] = Uint8List.fromList(
        List.filled(c.size, 32),
      );
    }
    await expectLater(repository.install(c), throwsFormatException);
    expect(repository.current.remote, isFalse);
    final deleted = await release(mutate: (d) => d['catalog'] = <dynamic>[]);
    final dc = AdapterCandidate(deleted.candidate, deleted.envelope, 1);
    await expectLater(
      repository.verifyBundle(deleted.resource, dc),
      throwsFormatException,
    );
  });

  test('仅用 HTTPS 的新学校可随签名资源加入，恢复内置后移除', () async {
    const origin = 'https://new.invalid';
    final update = await release(
      mutate: (d) {
        (d['catalog'] as List).add({
          ...row,
          'id': 'school/two',
          'url': '$origin/login',
          'origins': [origin],
          'captureOrigins': [origin],
          'script': 'new.js',
        });
        (d['scripts'] as Map)['new.js'] = 'return 2;';
      },
    );
    serve(update);
    final repository = repo();
    final candidate = (await repository.checkUpdate())!;
    expect(repository.current.catalog, hasLength(1));
    await repository.install(candidate);
    expect(repository.current.catalog.last['id'], 'school/two');
    expect(await repository.current.loadScript('new.js'), 'return 2;');
    await repository.restoreBundled();
    expect(repository.current.catalog, hasLength(1));
  });

  test('新增 HTTP、桥接脚本与缺失许可被拒绝', () async {
    final repository = repo();
    await repository.initialize();
    for (final mutate in <void Function(Map<String, dynamic>)>[
      (d) => ((d['catalog'] as List).first as Map)['origins'] = [
        'https://school.invalid',
        'http://new.invalid',
      ],
      (d) => (d['scripts'] as Map)['bridge.js'] = 'evil',
      (d) => d['licenses'] = <String, String>{},
    ]) {
      final r = await release(mutate: mutate);
      await expectLater(
        repository.verifyBundle(
          r.resource,
          AdapterCandidate(r.candidate, r.envelope, 1),
        ),
        throwsFormatException,
      );
    }
  });

  test('状态损坏后从已验签快照恢复高水位并拒绝旧索引', () async {
    final newer = await release(sequence: 4);
    serve(newer);
    final repository = repo();
    await repository.install((await repository.checkUpdate())!);
    await File('${temp.path}/resources/state.json').writeAsString('{broken');
    final restarted = repo();
    await restarted.initialize();
    expect(restarted.current.remote, isFalse);
    expect(restarted.highestResource, 4);
    expect(restarted.highestIndex, 4);
    serve(await release());
    await expectLater(restarted.checkUpdate(), throwsFormatException);
  });

  test('重新下载可修复同序号的损坏磁盘快照', () async {
    final r = await release();
    serve(r);
    final repository = repo();
    final candidate = (await repository.checkUpdate())!;
    await repository.install(candidate);
    final path =
        '${temp.path}/resources/snapshots/1-${candidate.digest}/bundle.json';
    await File(path).writeAsString('broken');
    final restarted = repo();
    await restarted.initialize();
    expect(restarted.current.remote, isFalse);
    await restarted.install((await restarted.checkUpdate())!);
    final repaired = repo();
    await repaired.initialize();
    expect(repaired.current.remote, isTrue);
    expect(await repaired.current.loadScript('school.js'), 'return 42;');
  });

  test('后台恢复写状态失败仍保留已验证的最高序号', () async {
    serve(await release(sequence: 4));
    final repository = repo();
    await repository.install((await repository.checkUpdate())!);
    final state = File('${temp.path}/resources/state.json');
    await state.delete();
    await Directory(state.path).create();
    final restarted = repo();
    await restarted.initialize();
    expect(restarted.current.remote, isFalse);
    expect(restarted.highestIndex, 4);
    expect(restarted.highestResource, 4);
    serve(await release(sequence: 1));
    await expectLater(restarted.checkUpdate(), throwsFormatException);
  });

  test('状态写入失败和下载取消保留内置快照', () async {
    final r = await release();
    serve(r);
    final repository = repo();
    final c = (await repository.checkUpdate())!;
    final state = File('${temp.path}/resources/state.json');
    await state.delete();
    await Directory(state.path).create();
    await expectLater(
      repository.install(c),
      throwsA(isA<FileSystemException>()),
    );
    expect(repository.current.remote, isFalse);
    await Directory(state.path).delete();
    final cancel = DownloadCancel()..cancel();
    await expectLater(
      repository.install(c, cancel: cancel),
      throwsA(isA<UpdateCancelled>()),
    );
    expect(repository.busy, isFalse);
  });

  test('商店能力关闭时不联网，也不读取远程缓存', () async {
    serve(await release());
    final full = repo();
    await full.install((await full.checkUpdate())!);
    requests.clear();
    final store = repo(enabled: false);
    await store.initialize();
    expect(store.current.remote, isFalse);
    expect(await store.checkUpdate(), isNull);
    expect(requests, isEmpty);
  });

  test('首次启动自动安装适配，App 保持首日免检、独立退避和未读提示', () async {
    serve(await release());
    var appCalls = 0;
    var fail = false;
    final checker = UpdateChecker(
      fetchNotice: offlineNotice,
      adapters: repo(),
      stateFile: () async => File('${temp.path}/checks.json'),
      enabled: true,
      now: () => clock,
      fetchApp: ({cancel}) async {
        appCalls++;
        if (fail) throw const SocketException('offline');
        return (
          version: '${int.parse(appVersion.split('.').first) + 1}.0.0',
          url: 'https://example.invalid',
          notes: '',
          date: null,
          size: null,
          download: null,
          sums: null,
          source: 'Gitee',
        );
      },
    );
    await checker.checkDue();
    expect(appCalls, 0);
    expect(checker.adapters.current.sequence, 1);
    expect(requests, hasLength(2));
    expect(requests.first.path, '/index.json');
    expect(requests.last.path, startsWith('/adapters-1-'));
    expect(checker.adapterUnread, isFalse);
    await checker.checkDue();
    expect(requests, hasLength(2));
    clock = clock.add(const Duration(hours: 24));
    await checker.checkDue();
    expect(appCalls, 1);
    expect(checker.appUnread, isTrue);
    expect(checker.adapterUnread, isFalse);
    expect(requests, hasLength(3)); // 相同版本只取索引
    expect(checker.appPromptDue, isTrue);
    await checker.markAppPrompted();
    expect(checker.appPromptDue, isFalse, reason: '同一版本只自动弹一次');
    expect(checker.appUnread, isTrue, reason: '弹过之后红点仍保留');
    await checker.markAppSeen();
    await checker.markAdapterSeen();
    expect(checker.appUnread, isFalse);
    expect(checker.adapterUnread, isFalse);
    await checker.checkDue();
    expect(appCalls, 1);
    clock = clock.add(const Duration(hours: 24));
    fail = true;
    await checker.checkDue();
    expect(appCalls, 2);
    clock = clock.add(const Duration(hours: 5));
    await checker.checkDue();
    expect(appCalls, 2);
    clock = clock.add(const Duration(hours: 1));
    await checker.checkDue();
    expect(appCalls, 3);
    expect(requests, hasLength(4));
    await checker.setAutomatic(false);
    clock = clock.add(const Duration(days: 2));
    await checker.checkDue();
    expect(appCalls, 3);
    expect(requests, hasLength(4));
  });

  UpdateChecker schoolChecker(AdapterRepository repository) => UpdateChecker(
    adapters: repository,
    stateFile: () async => File('${temp.path}/checks.json'),
    enabled: true,
    now: () => clock,
    fetchNotice: offlineNotice,
  );

  test('旧版首日免检记录不再挡住学校更新，升级仍保留用户关闭的开关', () async {
    final file = File('${temp.path}/checks.json');
    final old = {
      'install': 'full-$appBuild',
      'adapterNotBefore': clock.add(const Duration(days: 1)).toIso8601String(),
      'adapterSuccess': clock.toIso8601String(),
      'appNotBefore': clock.add(const Duration(days: 1)).toIso8601String(),
    };
    await file.writeAsString(jsonEncode(old));
    serve(await release());
    final checker = schoolChecker(repo());
    await checker.syncSchoolAdapters();
    expect(checker.adapters.current.sequence, 1);
    expect(checker.due('app'), isFalse);
    requests.clear();
    await file.writeAsString(
      jsonEncode({...old, 'install': 'old', 'automatic': false}),
    );
    final upgraded = schoolChecker(repo());
    await upgraded.checkDue();
    await upgraded.syncSchoolAdapters(openingDirectory: true);
    expect(upgraded.automatic, isFalse);
    expect(requests, isEmpty);
  });

  test('Gitee 返回错误资源时自动从备用源取回同一份签名包', () async {
    final r = await release();
    serve(r);
    responses[sources.first.resolve(r.candidate['file']).toString()] =
        Uint8List(1);
    final checker = schoolChecker(repo());
    await checker.syncSchoolAdapters();
    expect(checker.adapters.current.sequence, 1);
    expect(requests.map((u) => u.host), [
      'primary.invalid',
      'primary.invalid',
      'mirror.invalid',
    ]);
    expect(requests.last.path, requests[1].path);
    if (adapterRepository.sources.isNotEmpty) {
      expect(adapterRepository.sources.first.toString(), adapterPrimarySource);
      expect(adapterRepository.sources.first.host, 'gitee.com');
      expect(adapterRepository.sources[1].host, 'raw.githubusercontent.com');
    }
  });

  test('导入页自动同步走镜像，限频，恢复后跨重启跳过同版并允许手动检查', () async {
    serve(await release(), primary: false);
    var checker = schoolChecker(repo());
    Future<void> open() => checker.syncSchoolAdapters(openingDirectory: true);
    await Future.wait([open(), open(), checker.checkDue()]);
    expect(checker.adapters.current.sequence, 1);
    expect(requests, hasLength(3));
    expect(requests.last.host, 'mirror.invalid');
    await checker.adapters.restoreBundled();
    checker = schoolChecker(repo());
    await checker.adapters.initialize();
    await open();
    expect(requests, hasLength(3));
    clock = clock.add(const Duration(minutes: 15));
    await open();
    expect(checker.adapters.current.remote, isFalse);
    expect(checker.adapterUnread, isFalse);
    expect((await checker.checkAdapters())!.sequence, 1);
    expect(checker.adapters.current.remote, isFalse);
    expect(checker.adapterUnread, isTrue);
    await checker.markAdapterSeen();
    expect(checker.adapterUnread, isFalse);
    serve(await release(sequence: 2));
    clock = clock.add(const Duration(minutes: 15));
    await open();
    expect(checker.adapters.current.sequence, 2);
    expect(checker.adapterUnread, isFalse);
    final restarted = repo();
    await restarted.initialize();
    expect(restarted.current.sequence, 2);
  });

  test('自动包摘要错误保留旧版，导入页稍后可重试，开关关闭时不下载', () async {
    final checker = schoolChecker(repo());
    serve(await release());
    await checker.syncSchoolAdapters();
    final next = await release(sequence: 2);
    serve(next);
    for (final source in sources) {
      responses[source.resolve(next.candidate['file']).toString()] = Uint8List(
        1,
      );
    }
    clock = clock.add(const Duration(minutes: 15));
    await checker.syncSchoolAdapters(openingDirectory: true);
    expect(checker.adapters.current.sequence, 1);
    expect(checker.adapters.available!.sequence, 2);
    serve(next);
    requests.clear();
    await checker.syncSchoolAdapters(openingDirectory: true);
    expect(requests, isEmpty);
    await checker.setAutomatic(false);
    clock = clock.add(const Duration(minutes: 5));
    await checker.syncSchoolAdapters(openingDirectory: true);
    expect(requests, isEmpty);
    await checker.setAutomatic(true);
    await checker.syncSchoolAdapters(openingDirectory: true);
    expect(checker.adapters.current.sequence, 2);
  });

  test('关闭自动更新或进入后台会取消正在下载的适配，取消后可立即重试', () async {
    serve(await release());
    for (final background in [false, true]) {
      final gate = Completer<void>();
      final started = Completer<DownloadCancel>();
      final repository = repo(
        downloader:
            (uri, {required limit, required timeout, cancel, progress}) async {
              if (!uri.path.endsWith('index.json') && !started.isCompleted) {
                started.complete(cancel);
                await gate.future;
              }
              return download(
                uri,
                limit: limit,
                timeout: timeout,
                cancel: cancel,
              );
            },
      );
      final checker = schoolChecker(repository);
      final pending = checker.syncSchoolAdapters();
      final token = await started.future;
      if (background) {
        checker.setForeground(false);
      } else {
        await checker.setAutomatic(false);
      }
      expect(token.cancelled, isTrue);
      gate.complete();
      await pending;
      expect(repository.current.remote, isFalse);
      expect(repository.busy, isFalse);
      expect(checker.due('adapter'), isTrue);
      if (!background) {
        await File('${temp.path}/checks.json').delete();
      } else {
        checker.setForeground(true);
        await checker.checkDue();
        expect(repository.current.sequence, 1);
      }
    }
  });

  test('手动与自动共享进行中的请求；后台取消', () async {
    final gate = Completer<void>();
    final started = Completer<void>();
    DownloadCancel? request;
    var count = 0;
    final checker = UpdateChecker(
      fetchNotice: offlineNotice,
      adapters: repo(),
      stateFile: () async => File('${temp.path}/checks.json'),
      enabled: true,
      now: () => clock,
      fetchApp: ({cancel}) async {
        request = cancel;
        count++;
        started.complete();
        await gate.future;
        cancel?.check();
        return null;
      },
    );
    await checker.initialize();
    final a = checker.checkApp(automatic: true);
    final b = checker.checkApp();
    expect(identical(a, b), isTrue);
    await started.future;
    await checker.handleLifecycle(AppLifecycleState.inactive);
    expect(request!.cancelled, isFalse);
    expect(checker.foreground, isTrue);
    await checker.handleLifecycle(AppLifecycleState.paused);
    expect(request!.cancelled, isTrue);
    gate.complete();
    await expectLater(a, throwsA(isA<UpdateCancelled>()));
    expect(count, 1);
  });

  test('未知公钥、不兼容版本和 HTTPS 下载边界', () async {
    final repository = repo();
    await repository.initialize();
    final r = await release(minBuild: appBuild + 1);
    serve(r);
    expect(await repository.checkUpdate(), isNull);
    final envelope =
        jsonDecode(utf8.decode(r.envelope)) as Map<String, dynamic>;
    envelope['keyId'] = 'unknown';
    await expectLater(
      repository.verifyIndex(
        Uint8List.fromList(utf8.encode(jsonEncode(envelope))),
      ),
      throwsFormatException,
    );
    await expectLater(
      downloadUpdate(
        Uri.parse('http://localhost/index.json'),
        limit: 10,
        timeout: const Duration(seconds: 1),
      ),
      throwsFormatException,
    );
  });
}
