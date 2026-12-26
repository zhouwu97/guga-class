import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart' show aiBuiltinEnabled;
import 'package:guga_schedule/features/ai/files/document.dart';
import 'package:guga_schedule/features/ai/files/library_store.dart';
import 'package:guga_schedule/features/ai/files/library_text.dart';
import 'package:guga_schedule/features/ai/context_search.dart';
import 'package:guga_schedule/features/ai/memory/chat_evidence.dart';
import 'package:guga_schedule/features/ai/memory/memory_service.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/research.dart' show SearchPrivacy;
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/turn_access.dart';

SelectedDocument doc(String text, [String extension = 'md']) =>
    SelectedDocument.parse(extension, Uint8List.fromList(utf8.encode(text)));

void main() {
  late Directory root;
  setUp(() async => root = await Directory.systemTemp.createTemp('library'));
  tearDown(() => root.delete(recursive: true));
  LibraryStore open([int key = 7]) =>
      LibraryStore(root: root, keyProvider: () async => List.filled(32, key));
  const origin = 'https://api.test';

  group('存储', () {
    test('加密落盘，重新打开后内容、归属和授权都在', () async {
      final store = open();
      final file = await store.add(
        '提纲.md',
        doc('起振条件 CANARY-PLAIN\n第二行'),
        workspaceId: 't1',
      );
      await store.setAllowed(origin, true);
      for (final f in root.listSync().whereType<File>()) {
        expect(latin1.decode(f.readAsBytesSync()), isNot(contains('CANARY')));
      }
      final again = open();
      await again.load();
      expect(again.failed, isFalse);
      expect(again.files.single.name, '提纲.md');
      expect(again.files.single.size, '2 行');
      expect(again.allows(origin), isTrue);
      expect((await again.open(again.files.single)).text, contains('CANARY'));
      expect(again.holds(file, 't1', origin), isTrue);
      expect(again.holds(file, 't2', origin), isFalse);
    });

    test('密钥不对时不写入，原文件保持不变，清空后可重新使用', () async {
      await open().add('a.md', doc('内容'));
      final index = File('${root.path}/index');
      final before = index.readAsBytesSync();
      final broken = open(9);
      await broken.load();
      expect(broken.failed, isTrue);
      await expectLater(
        broken.add('b.md', doc('新')),
        throwsA(isA<LibraryException>()),
      );
      expect(index.readAsBytesSync(), before);
      await broken.reset();
      await broken.add('b.md', doc('新'));
      expect(broken.files.single.name, 'b.md');
    });

    test('替换换版本，旧正文从磁盘删除，旧引用不再允许', () async {
      final store = open();
      await store.setAllowed(origin, true);
      final old = await store.add('a.md', doc('旧内容'));
      final refs = [
        {'id': old.id, 'version': old.version},
      ];
      expect(store.allowsRefs(refs, 't', origin), isTrue);
      final next = await store.replace(old.id, 'a.md', doc('新内容'));
      expect(next.version, 2);
      expect(store.allowsRefs(refs, 't', origin), isFalse);
      expect(root.listSync(), hasLength(2));
      expect((await store.open(next)).text, '新内容');
      await expectLater(store.open(old), throwsA(isA<LibraryException>()));
    });

    test('等待撤销时查不到，撤销后恢复，删除后只剩目录', () async {
      final store = open();
      await store.setAllowed(origin, true);
      final file = await store.add('a.md', doc('内容'));
      store.hide(file.id);
      expect(store.files, isEmpty);
      expect(store.available('t', origin), isEmpty);
      store.unhide(file.id);
      expect(store.available('t', origin), hasLength(1));
      await store.remove(file.id);
      expect(store.files, isEmpty);
      expect(root.listSync(), hasLength(1));
    });

    test('停用、课表归属和接口授权都会收窄范围', () async {
      final store = open();
      final shared = await store.add('共用.md', doc('一'));
      final mine = await store.add('本表.md', doc('二'), workspaceId: 't1');
      await store.add('别表.md', doc('三'), workspaceId: 't2');
      expect(store.available('t1', origin), isEmpty);
      expect(store.allows(origin), isNull);
      await store.setAllowed(origin, true);
      expect(store.available('t1', origin).map((f) => f.name), [
        '本表.md',
        '共用.md',
      ]);
      expect(store.available('t1', 'https://other.test'), isEmpty);
      await store.update(shared.id, enabled: false);
      expect(store.available('t1', origin).single.id, mine.id);
      await store.update(mine.id, workspace: (id: null));
      expect(store.available('t2', origin), hasLength(2));
    });

    test('同名自动编号，内容相同可识别，超过数量拒绝', () async {
      final store = open();
      await store.add('a.md', doc('一'));
      expect((await store.add('a.md', doc('二'))).name, 'a (2).md');
      expect((await store.add('a.md', doc('三'))).name, 'a (3).md');
      expect((await store.duplicate(doc('二')))?.name, 'a (2).md');
      expect(await store.duplicate(doc('四')), isNull);
      for (var i = 3; i < LibraryStore.maxFiles; i++) {
        await store.add('f$i.md', doc('内容 $i'));
      }
      await expectLater(
        store.add('多.md', doc('多')),
        throwsA(isA<LibraryException>()),
      );
      expect(store.files, hasLength(LibraryStore.maxFiles));
    });

    test('残留的正文在下次读取时清掉', () async {
      await open().add('a.md', doc('内容'));
      File('${root.path}/x.1').writeAsStringSync('残留');
      File('${root.path}/index.tmp').writeAsStringSync('残留');
      final store = open();
      await store.load();
      expect(root.listSync(), hasLength(2));
      expect((await store.open(store.files.single)).text, '内容');
    });
  });

  group('正文', () {
    test('表格读回后单元格不变，片段带表头和行号', () {
      final source = doc(
        ['姓名,成绩', for (var i = 0; i < 200; i++) '同学$i,0$i'].join('\n'),
        'csv',
      );
      final back = SelectedDocument.restore(
        jsonDecode(jsonEncode(source.encode())),
      );
      expect(back.metadata, source.metadata);
      expect(back[5].cells, ['同学4', '04']);
      final text = LibraryText(back);
      final section = text.sections[1];
      expect(text.header(section.start), '姓名 | 成绩');
      expect(text.header(0), isNull);
      expect(text.location(section.start, section.end), startsWith('第 '));
      expect(
        text.sections.map((s) => s.end - s.start),
        everyElement(lessThan(1500)),
      );
    });

    test('段落覆盖全文，位置能对回原行', () {
      final lines = [for (var i = 1; i <= 300; i++) '第$i条 ${'内容' * (i % 20)}'];
      final text = LibraryText(doc(lines.join('\n')));
      expect(text.text, lines.join('\n'));
      expect(text.sections.first.start, 0);
      expect(text.sections.last.end, text.text.length);
      final at = text.text.indexOf('第150条');
      expect(text.location(at, at + 3), '第 150 行');
      final hit = text.sections.firstWhere((s) => s.search.contains('第150条'));
      expect(hit.start <= at && at < hit.end, isTrue);
    });

    test('超长的一行按上限切开，不切坏表情', () {
      final text = LibraryText(doc('😀' * 4000));
      expect(text.sections.length, greaterThan(4));
      expect(
        text.sections.map((s) => text.text.substring(s.start, s.end)).join(),
        text.text,
      );
      for (final s in text.sections) {
        expect(text.text.codeUnitAt(s.start) & 0xfc00, 0xd800);
      }
    });

    test('汉字之间的换行不影响查找', () {
      expect(LibraryText(doc('起振\n条件')).sections.single.search, '起振条件');
    });
  });

  group('AI 查找与读取', () {
    late LibraryStore store;
    setUp(() async {
      store = open();
      await store.setAllowed(origin, true);
    });

    ContextSearch engine({
      String question = '课件里怎么写的',
      bool incognito = false,
      Duration timeout = const Duration(seconds: 30),
      ChatSession? session,
    }) {
      final active = session ?? ChatSession('t1');
      final policy = MemoryPolicy(
        incognito: incognito,
        memoryEnabled: false,
        activeWorkspaceId: 't1',
        activeSessionId: active.id,
        providerUrl: '$origin/v1',
        consents: ProviderConsentStore(),
      );
      return ContextSearch(
        policy: policy,
        live: () => policy,
        fileTimeout: timeout,
        service: MemoryService(
          store: MemoryStore(
            root: Directory('${root.path}/memory'),
            keyProvider: () async => List.filled(32, 1),
          ),
        ),
        session: active,
        archive: null,
        library: store,
        credentials: const {},
        evidence: const ChatEvidence(),
        decision: TurnAccess.resolve(text: question),
        onFigure: (_) => fail('意外读取图解'),
      );
    }

    Future<Data> run(
      ContextSearch search,
      int tool,
      Data args, {
      SearchPrivacy? privacy,
    }) async => jsonDecode(
      await search
          .tools(privacy ?? SearchPrivacy(), () => true)[tool]
          .execute(args),
    );
    Future<List<Data>> find(ContextSearch search, String query) async => [
      for (final c in (await run(search, 0, {'query': query}))['candidates'])
        c as Data,
    ];

    test('按页给出候选和原文，记录读过的位置', () async {
      final pdf = SelectedDocument.restore({
        'unit': '页',
        'parts': [
          for (var i = 1; i <= 12; i++)
            [i, '第$i节 ${i == 7 ? '起振条件是环路增益大于一' : '普通内容'}\n${'说明' * 60}'],
        ],
      });
      final file = await store.add('模电.pdf', pdf, workspaceId: 't1');
      final search = engine();
      final hit = (await find(search, '起振条件')).first;
      expect(hit['source'], 'file');
      expect(hit['title'], '模电.pdf');
      expect(hit['location'], '第 7 页');
      expect(hit['snippet'], contains('环路增益'));
      expect(hit, isNot(contains('date')));
      // 只看过候选也要留下依据。
      expect(search.libraryRefs('').first['id'], file.id);
      final read = await run(search, 1, {'id': hit['id']});
      expect(read['data']['excerpt'], startsWith('第7节 起振条件'));
      expect(read['location'], startsWith('第 7'));
      expect(search.usedArchive, isFalse);
      expect(search.libraryRefs('').single, {
        'id': file.id,
        'version': 1,
        'name': '模电.pdf',
        'location': '第 7 页',
        'at': read['data']['from'],
      });
    });

    test('长文分段读完，每次不超过 12 KB，拼起来与原文一致', () async {
      final body = [
        for (var i = 0; i < 900; i++) '第 $i 行，讲解电容与电感的能量交换。',
      ].join('\n');
      final file = await store.add('长文.txt', doc(body, 'txt'));
      final text = (await store.open(file)).text;
      final search = engine();
      final id = (await find(search, '第 0 行')).first['id'];
      final parts = StringBuffer();
      int? from = 0;
      var calls = 0;
      while (from != null && calls < 40) {
        final raw = await search.tools(SearchPrivacy(), () => true)[1].execute({
          'id': id,
          'from': from,
        });
        expect(utf8.encode(raw).length, lessThanOrEqualTo(12 * 1024));
        final data = jsonDecode(raw)['data'];
        parts.write(data['excerpt']);
        expect(data['length'], text.length);
        from = data['next'] as int?;
        calls++;
      }
      expect(parts.toString(), text);
      expect(calls, lessThan(12));
      expect(
        await run(search, 1, {'id': id, 'from': text.length}),
        contains('error'),
      );
    });

    test('表格命中附表头，位置写行号；给出 query 时跳到最近一处', () async {
      final rows = [
        '姓名,成绩,备注',
        for (var i = 1; i <= 300; i++)
          '学生$i,${i % 100},${i == 260 ? '缓考' : '无'}',
      ].join('\n');
      await store.add('成绩.csv', doc(rows, 'csv'));
      final search = engine();
      final hit = (await find(search, '缓考')).first;
      expect(hit['header'], contains('姓名'));
      expect(hit['location'], contains('行'));
      final first = (await find(
        search,
        '学生1',
      )).firstWhere((c) => c['snippet'].toString().contains('学生1'));
      final read = await run(search, 1, {'id': first['id'], 'query': '缓考'});
      expect(read['data']['excerpt'], contains('缓考'));
      expect(read['header'], contains('成绩'));
    });

    test('按文件名能找到，并从开头读', () async {
      await store.add('线代提纲.md', doc('矩阵的秩\n特征值'));
      final hit = (await find(engine(), '线代提纲')).single;
      expect(hit['title'], '线代提纲.md');
      expect(hit['snippet'], contains('矩阵的秩'));
    });

    test('目录只列允许查找的文件名，内容不外露', () async {
      await store.add('可查.md', doc('CANARY-BODY'), workspaceId: 't1');
      await store.add('共用.md', doc('共用内容'));
      await store.add('别的课表.md', doc('隔壁学期'), workspaceId: 't2');
      final off = await store.add('关闭.md', doc('封存条目'), workspaceId: 't1');
      await store.update(off.id, enabled: false);
      final search = engine();
      final text = await search.directory(SearchPrivacy(), () => true);
      expect(text, contains('可查.md'));
      expect(text, contains('共用.md'));
      expect(text, isNot(contains('别的课表')));
      expect(text, isNot(contains('关闭')));
      expect(text, isNot(contains('CANARY')));
      expect(search.listsFiles, isTrue);
      expect(await find(search, '隔壁学期'), isEmpty);
      expect(await find(search, '封存条目'), isEmpty);
    });

    test('未授权、关闭授权和临时对话排除文件，措辞不改变来源', () async {
      await store.add('资料.md', doc('内容'), workspaceId: 't1');
      Future<void> closed(ContextSearch search) async {
        expect(search.sources, isNot(contains('file')));
        expect(await search.directory(SearchPrivacy(), () => true), isEmpty);
      }

      expect(engine().sources, contains('file'));
      await closed(engine(incognito: true));
      for (final text in [
        '别用我的资料，直接讲讲电感',
        '不要查看我的文件，凭常识回答',
        '不用资料，直接说结论',
        "Don't read my files, just explain it",
        '不使用工具，直接回答',
      ]) {
        expect(engine(question: text).sources, contains('file'), reason: text);
      }
      // 说的是别的动作，不算拒绝查找。
      for (final text in ['不要改动文件里的结论，帮我解释一下', '资料里没看懂起振条件', '别联网，看看课件怎么说']) {
        expect(engine(question: text).sources, contains('file'), reason: text);
      }
      await store.setAllowed(origin, false);
      await closed(engine());
    });

    test('查到后替换或关闭，旧编号立即失效', () async {
      final file = await store.add('提纲.md', doc('旧结论'), workspaceId: 't1');
      for (final change in [
        () => store.replace(file.id, '提纲.md', doc('新结论')),
        () => store.setAllowed(origin, false),
      ]) {
        final search = engine();
        await search.directory(SearchPrivacy(), () => true);
        final hit = (await find(search, '结论')).single;
        expect(search.current, isTrue);
        await change();
        expect(search.current, isFalse);
        expect(await run(search, 1, {'id': hit['id']}), contains('error'));
      }
    });

    test('文件与本会话历史一起查，都不会被挤掉', () async {
      for (var i = 0; i < 8; i++) {
        await store.add('讲义$i.md', doc('谐振频率 第$i份'), workspaceId: 't1');
      }
      final session = ChatSession('t1')..provider = origin;
      session.record('user', '谐振频率怎么算')['localOrigin'] = origin;
      session.record('assistant', '按公式算');
      session.record('user', '本轮另问');
      final hits = await find(engine(session: session), '谐振频率');
      expect(hits.map((h) => h['source']), containsAll(['file', 'history']));
    });

    test('时限用完先返回已找到的，并说明没有查完', () async {
      await store.add('甲.md', doc('谐振'), workspaceId: 't1');
      final result = await run(
        engine(timeout: const Duration(microseconds: -1)),
        0,
        {'query': '谐振'},
      );
      expect(result['partial'], isTrue);
      expect(result['note'], contains('不代表不存在'));
    });

    test('读过的整句不能原样拿去联网，名称可以', () async {
      const line = '本实验测得的谐振频率为一千五百九十赫兹左右';
      await store.add('实验.md', doc(line), workspaceId: 't1');
      final privacy = SearchPrivacy();
      final search = engine();
      final hit = (await run(search, 0, {
        'query': '谐振频率',
      }, privacy: privacy))['candidates'].single;
      await run(search, 1, {'id': hit['id']}, privacy: privacy);
      expect(privacy.permitsSearch(line), isFalse);
      expect(privacy.permitsSearch('RLC 串联谐振 公式'), isTrue);
    });

    test('引用过文件的回答只在文件有效时进入历史，压缩和回查都不用它', () async {
      final file = await store.add('讲义.md', doc('谐振频率'), workspaceId: 't1');
      final s = ChatSession('t1')..provider = origin;
      s.record('user', '讲义怎么写谐振频率')['localOrigin'] = origin;
      s.record('assistant', 'CANARY-ANSWER').addAll({
        'libraryRefs': [
          {'id': file.id, 'version': 1},
        ],
        'tools': ['查找资料'],
        'toolNames': ['search_context'],
      });
      s.record('user', '本轮另问');
      bool allowed(Data row) =>
          store.allowsRefs(row['libraryRefs'], 't1', origin);
      expect(s.inHistory(1, memoryAllowed: allowed), isTrue);
      expect(s.inHistory(1), isFalse);
      expect(s.canRecallPair(0), isFalse);
      final hits = await find(engine(session: s), '谐振频率');
      expect(jsonEncode(hits), isNot(contains('CANARY-ANSWER')));
      await store.remove(file.id);
      expect(s.inHistory(1, memoryAllowed: allowed), isFalse);
      expect(s.inHistory(0, memoryAllowed: allowed), isFalse);
    });

    test('没读原文时，来源只显示回答提到的文件，其余仍留记录', () async {
      for (final name in ['讲义', '实验', '通知']) {
        await store.add('$name.md', doc('谐振频率 $name'), workspaceId: 't1');
      }
      final search = engine();
      await find(search, '谐振频率');
      final refs = search.libraryRefs('依据实验.md 第 1 行');
      expect(refs, hasLength(3));
      expect(
        refs.where((r) => r.containsKey('location')).single['name'],
        '实验.md',
      );
      expect(
        search.libraryRefs('按资料作答').where((r) => r.containsKey('location')),
        hasLength(1),
      );
    });

    test('大资料库几秒内查完', () async {
      final body = [
        for (var i = 0; i < 4000; i++) '第 $i 条，信号与系统、卷积、采样定理的说明文字。',
      ].join('\n');
      for (var i = 0; i < 12; i++) {
        await store.add('大文件$i.txt', doc('$body\n编号$i 稀有词$i', 'txt'));
      }
      final clock = Stopwatch()..start();
      final hits = await find(engine(), '稀有词7');
      expect(hits.first['title'], '大文件7.txt');
      printOnFailure('${clock.elapsedMilliseconds} ms');
      // ignore: avoid_print
      print('12 个文件共约 150 万字，首次查找 ${clock.elapsedMilliseconds} ms');
    });
  }, skip: !aiBuiltinEnabled);
}
