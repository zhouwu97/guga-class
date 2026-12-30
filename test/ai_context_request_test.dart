import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/context_request.dart';
import 'package:guga_schedule/features/ai/memory/memory_model.dart';
import 'package:guga_schedule/features/ai/memory/memory_service.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/context_search.dart';
import 'package:guga_schedule/features/ai/generative_ui/figure_context.dart';
import 'package:guga_schedule/features/ai/memory/chat_evidence.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/research.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/security/capabilities.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/skills.dart';
import 'package:guga_schedule/features/ai/turn_access.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart'
    show calendarDate, schoolToday;

class _ObservedStorage extends ChatStorage {
  _ObservedStorage({required super.root, required super.keyProvider});
  ChatScan? lastScan;
  Completer<void>? blocked;

  @override
  Stream<ChatSession> newestEncrypted({ChatScan? scan}) async* {
    lastScan = scan;
    if (blocked case final gate?) await gate.future;
    yield* super.newestEncrypted(scan: scan);
  }
}

TurnAccess decide(String text) => TurnAccess.resolve(text: text);

void main() {
  const url = 'https://example.org/v1';
  const basis = '分散练习';
  const question = '请结合我之前喜欢的分散练习讲讲遗忘曲线。';
  const lookup = {'source': 'memories', 'basis': basis};
  late MemoryStore store;
  late ProviderConsentStore consents;
  late List<ContextRequest> approvals;
  late List<String> protected;
  late bool enabled;
  late int queries;

  setUp(() async {
    final temp = await Directory.systemTemp.createTemp('lesson-context-');
    addTearDown(() => temp.delete(recursive: true));
    store = MemoryStore(
      root: temp,
      keyProvider: () async => List.filled(32, 77),
    );
    consents = ProviderConsentStore();
    protected = [];
    approvals = [];
    queries = 0;
    enabled = true;
  });

  ContextRequestTool make({
    bool allow = true,
    bool incognito = false,
    bool memory = true,
    bool builtin = true,
    String text = question,
    Set<AiCapability> disabled = const {},
    Set<AiCapability> hostDisabled = const {},
    Future<bool> Function()? pending,
  }) {
    final decision = TurnAccess.resolve(text: text, skill: AiSkill.free);
    return ContextRequestTool(
      decision: decision,
      question: text,
      policy: MemoryPolicy(
        builtinEnabled: builtin,
        incognito: incognito,
        memoryEnabled: memory,
        activeWorkspaceId: 'here',
        activeSessionId: 'this',
        providerUrl: url,
        consents: consents,
        capabilities: AiCapabilityPolicy(disabled: disabled),
      ),
      hostCapabilities: AiCapabilityPolicy(disabled: hostDisabled),
      approve: (request) async {
        approvals.add(request);
        return pending == null ? allow : await pending();
      },
      active: () => enabled,
      query: (name, args) {
        queries++;
        return jsonEncode({'name': name, 'range': args});
      },
      protect: protected.add,
    );
  }

  ContextSearch search({
    bool memory = true,
    bool history = false,
    bool builtin = true,
    bool incognito = false,
    ChatStorage? archive,
    // 时限由专门的超时用例覆盖，其余用例不受机器快慢影响。
    Duration timeout = const Duration(seconds: 30),
    Set<String> credentials = const {},
    Set<String> appCredentials = const {},
    Set<AiCapability> disabled = const {},
    ChatSession? session,
    MemoryPolicy Function()? live,
    void Function(String)? onFigure,
  }) {
    final active = session ?? ChatSession('here');
    final access = MemoryPolicy(
      builtinEnabled: builtin,
      incognito: incognito,
      memoryEnabled: memory,
      referenceChats: history,
      credentials: credentials,
      capabilities: AiCapabilityPolicy(disabled: disabled),
      activeWorkspaceId: 'here',
      activeSessionId: active.id,
      providerUrl: url,
      consents: consents,
    );
    return ContextSearch(
      policy: access,
      scanTimeout: timeout,
      live: live ?? () => access,
      service: MemoryService(store: store),
      session: active,
      archive: archive,
      credentials: appCredentials,
      evidence: const ChatEvidence(),
      decision: decide(''),
      onFigure: onFigure ?? (_) => fail('意外读取图解'),
    );
  }

  group('AG-3a', () {
    late _ObservedStorage disk;
    final origin = normalizeApiOrigin(url);
    setUp(() {
      consents.record(url, ProviderConsentDecision.allowAlways);
      disk = _ObservedStorage(
        root: Directory('${store.root!.path}/chats'),
        keyProvider: () async => List.filled(32, 22),
      );
    });

    void pair(ChatSession s, String question, String answer) {
      s.record('user', question)['historyOrigin'] = origin;
      s.record('assistant', answer);
    }

    ChatSession old(String q, String a) {
      final s = ChatSession('here')..provider = origin;
      pair(s, q, a);
      return s;
    }

    Future<Data> find(String query) async {
      final tools = search(
        history: true,
        archive: disk,
        memory: false,
      ).tools(SearchPrivacy(), () => true);
      return jsonDecode(await tools.first.execute({'query': query}));
    }

    test('R3 双关且无记忆授权时仍可搜读本会话问答和图解', () async {
      consents.revokeAll();
      const code = '<card title="雨滴轨迹"><text>弧线</text></card>\n';
      final s = ChatSession('here')..provider = origin;
      s.record('user', '蓝墨校样 456789')['localOrigin'] = origin;
      s.record('assistant', '原稿\n```guga\n$code```')['uiLanguage'] = 'v2';
      s.record('user', '本轮另问');
      final originals = <String>[];
      final engine = search(session: s, memory: false, onFigure: originals.add);
      final tools = engine.tools(SearchPrivacy(), () => true);
      final schema = tools.first.inputSchema['properties']['sources']['items'];
      expect(schema['enum'], ['history', 'figure']);
      expect(tools.first.schema['function']['description'], contains('只能查本会话'));
      for (final source in ['history', 'figure']) {
        final result = jsonDecode(
          await tools.first.execute({
            'query': '蓝墨校样',
            'sources': [source],
          }),
        );
        expect(result['sources'], ['history', 'figure']);
        final hit = result['candidates'].single;
        expect(hit['source'], source);
        expect(jsonEncode(hit), isNot(contains('456789')));
        final read = jsonDecode(await tools.last.execute({'id': hit['id']}));
        expect(
          read['data'],
          source == 'history'
              ? {'question': '蓝墨校样 [已隐藏]', 'answer': '原稿'}
              : {'language': 'guga', 'source': code},
        );
      }
      expect(originals, [code]);
      expect(
        jsonDecode(
          await tools.first.execute({
            'query': '蓝墨校样',
            'sources': ['memory'],
          }),
        ),
        contains('error'),
      );
    });

    test('R3 参考聊天关闭时有授权也只查本会话，不附目录或扫描其他会话', () async {
      final other = old(
        '虹彩粉末',
        '外部样品\n```guga\n<card title="虹彩粉末"><text>铜</text></card>\n```',
      );
      other.messages.last['uiLanguage'] = 'v2';
      await disk.save(other);
      final s = old('虹彩粉末', '本地样品')..record('user', '另一问');
      for (final memory in [false, true]) {
        final engine = search(memory: memory, session: s, archive: disk);
        final privacy = SearchPrivacy();
        final tools = engine.tools(privacy, () => true);
        expect(await engine.directory(privacy, () => true), isEmpty);
        expect(engine.hasDirectory, isFalse);
        final result = jsonDecode(await tools.first.execute({'query': '虹彩粉末'}));
        expect(result['sources'], ['history', 'figure', if (memory) 'memory']);
        expect(result['candidates'].single['snippet'], '虹彩粉末\n本地样品');
        expect(disk.lastScan, isNull);
      }
    });

    test('R3 本会话仅查访问下限之后、同服务商且非隐私的问答', () async {
      final s = old('珐琅样片', '已压缩')..compact(2, '存档摘要');
      for (final row in <Data>[
        {'localOrigin': 'https://elsewhere.example'},
        {'historyOrigin': 'https://elsewhere.example'},
        {'excludeFromReview': true},
        {'localOrigin': origin, 'excludeFromReview': true},
        {'localOrigin': origin, 'hasAttachments': true},
      ]) {
        s.record('user', '珐琅样片 ${s.messages.length}').addAll(row);
        s.record('assistant', '保密');
      }
      s.record('user', '珐琅样片')['localOrigin'] = origin;
      s.record('assistant', '赭石');
      s.record('user', '下一问');
      final tools = search(
        memory: false,
        session: s,
      ).tools(SearchPrivacy(), () => true);
      final result = jsonDecode(await tools.first.execute({'query': '珐琅样片'}));
      final hits = result['candidates'] as List;
      expect(hits.map((h) => h['snippet']), {'珐琅样片\n赭石', '珐琅样片\n已压缩'});
      final hit = hits.firstWhere((h) => h['snippet'].contains('赭石'));
      s.compact(s.messages.length - 1, '更新摘要');
      expect(jsonDecode(await tools.last.execute({'id': hit['id']}))['data'], {
        'question': '珐琅样片',
        'answer': '赭石',
      });
      s.reset();
      expect(
        jsonDecode(await tools.last.execute({'id': hit['id']})),
        contains('error'),
      );
    });

    test('R3 仅本会话授权的原话不会因后来开启参考聊天变成跨会话来源', () async {
      final s = ChatSession('here')..provider = origin;
      s.record('user', '旧藏绢画')['localOrigin'] = origin;
      s.record('assistant', '金箔');
      await disk.save(s);
      expect((await find('旧藏绢画'))['candidates'], isEmpty);
      final engine = search(history: true, memory: false, archive: disk);
      expect(await engine.directory(SearchPrivacy(), () => true), isEmpty);
    });

    test('R3 本轮关闭参考聊天后跨会话候选和目录失效', () async {
      final s = ChatSession('here');
      await disk.save(old('彩釉星盘', '铜片'));
      var allowed = true;
      ContextSearch engine() => search(
        session: s,
        history: true,
        memory: false,
        archive: disk,
        live: () => MemoryPolicy(
          builtinEnabled: true,
          memoryEnabled: false,
          referenceChats: allowed,
          activeWorkspaceId: s.term,
          activeSessionId: s.id,
          providerUrl: url,
          consents: consents,
        ),
      );
      final directory = engine();
      expect(
        await directory.directory(SearchPrivacy(), () => true),
        contains('彩釉星盘'),
      );
      final tools = engine().tools(SearchPrivacy(), () => true);
      final result = jsonDecode(await tools.first.execute({'query': '彩釉星盘'}));
      final id = result['candidates'].single['id'];
      allowed = false;
      expect(directory.current, isFalse);
      expect(
        jsonDecode(await tools.last.execute({'id': id})),
        contains('error'),
      );
    });

    test('R1 公式、代码、尖括号和单独的 @ 保留原文', () async {
      const answer = r'''比例为 \(\frac{38.85}{10.5}\)。
```dart
var v = <int>{4};
```
标记 @ 与 x < y > z''';
      await disk.save(old('混合排版', answer));
      final tools = search(
        history: true,
        archive: disk,
      ).tools(SearchPrivacy(), () => true);
      for (final query in ['混合排版', 'frac', 'int']) {
        final result = jsonDecode(await tools.first.execute({'query': query}));
        final id = result['candidates'].single['id'];
        final read = jsonDecode(await tools.last.execute({'id': id}));
        expect(read['data']['answer'], answer);
      }
    });

    test('R1 问题、回答、标题和读取共用遮盖结果，不能靠原值命中', () async {
      const q = '石英实验 234567 与 12345';
      const a =
          '折射值 987654321。联系 violet+lab@sample.example。'
          '取样 https://site.example/demo?k=pepper。'
          '校对 https://ivy:lemon@sample.example/v。'
          '试片 azureKey 和 橙色数列。病历只存纸本。周末继续。';
      await disk.save(old(q, a));
      final privacy = SearchPrivacy()..protectValues(['橙色数列']);
      final tools = search(
        history: true,
        archive: disk,
        credentials: {'azureKey'},
      ).tools(privacy, () => true);
      final hit = jsonDecode(await tools.first.execute({'query': '石英实验'}));
      final row = hit['candidates'].single;
      expect(row['title'], '石英实验 [已隐藏] 与 12345');
      final read = jsonDecode(await tools.last.execute({'id': row['id']}));
      expect(read['data']['question'], row['title']);
      expect(
        read['data']['answer'],
        '折射值 [已隐藏]。联系 [已隐藏]。'
        '取样 [已隐藏]。校对 [已隐藏]。试片 [已隐藏] 和 [已隐藏]。周末继续。',
      );
      expect(row['snippet'], '${row['title']}\n${read['data']['answer']}');
      for (final query in [
        '234567',
        '987654321',
        'violet',
        'pepper',
        'lemon',
        'azureKey',
        '橙色数列',
        '纸本',
      ]) {
        final r = jsonDecode(await tools.first.execute({'query': query}));
        expect(r['candidates'], isEmpty, reason: query);
      }
    });

    test('R1 主题只删除所在句，遮盖后无正文才跳过', () async {
      await disk.save(old('金属板。电话留档。质量。', '诊断内容。反射率。'));
      await disk.save(old('电话记录。', '病历。123456'));
      final hit = (await find('金属板'))['candidates'].single;
      expect(hit['snippet'], '金属板。质量。\n反射率。');
      expect((await find('已隐藏'))['candidates'], isEmpty);
      expect((await find('留档'))['candidates'], isEmpty);
    });

    test('R2 待确认任务只隐去同一运行的回答，未写入的任务不影响已答记录', () async {
      final s = old('青柠样品', '玻璃瓶');
      pair(s, '梨花样品', '琥珀盒');
      s.messages.last['runId'] = 'queued';
      s.pendingTask = {'run': 'queued', 'text': '梨花样品'};
      await disk.save(s);
      final entries = (await find('样品'))['candidates'] as List;
      expect(
        entries.map((e) => e['snippet']),
        unorderedEquals(['青柠样品\n玻璃瓶', '梨花样品']),
      );
      expect(
        entries.singleWhere((e) => e['pending'] == true)['snippet'],
        '梨花样品',
      );
      expect((await find('琥珀盒'))['candidates'], isEmpty);
      s.pendingTask = {'run': 'next', 'text': '新内容'};
      await disk.save(s);
      final available = (await find('样品'))['candidates'] as List;
      expect(
        available.map((e) => e['snippet']),
        unorderedEquals(['青柠样品\n玻璃瓶', '梨花样品\n琥珀盒']),
      );
      expect(available.any((e) => e['pending'] == true), isFalse);
    });

    test('R2 本会话待确认状态改变后不能沿用原候选读取回答', () async {
      final s = old('杏仁样品', '白瓷罐');
      s.messages.last['runId'] = 'sealed';
      s.record('user', '本轮提问');
      final tools = search(
        history: true,
        session: s,
      ).tools(SearchPrivacy(), () => true);
      final result = jsonDecode(await tools.first.execute({'query': '杏仁样品'}));
      final entry = result['candidates'].single;
      expect(entry['snippet'], '杏仁样品\n白瓷罐');
      // 只变任务状态，消息、版本和权限均不变。
      s.pendingTask = {'run': 'sealed', 'text': '杏仁样品'};
      expect(
        jsonDecode(await tools.last.execute({'id': entry['id']})),
        contains('error'),
      );
    });

    ContextSearch withWorkspace(
      Set<AiCapability> Function() disabled, {
      Set<AiCapability> initial = const {},
      ChatSession? session,
    }) {
      final active = session ?? ChatSession('here');
      return search(
        history: true,
        memory: false,
        archive: disk,
        disabled: initial,
        session: active,
        live: () => MemoryPolicy(
          builtinEnabled: true,
          memoryEnabled: false,
          referenceChats: true,
          activeWorkspaceId: active.term,
          activeSessionId: active.id,
          providerUrl: url,
          consents: consents,
          capabilities: AiCapabilityPolicy(disabled: disabled()),
        ),
      );
    }

    void workspaceNotice(Data entry) {
      expect(entry['pending'], isFalse);
      expect(entry['note'], contains('用户原话'));
      expect(entry['note'], contains('工作区'));
      expect(entry['note'], contains('助手回答未纳入'));
    }

    test('AG-2b R1 旧档非公开工具图不能借跨会话回查取得原件', () async {
      final s = old(
        '蜡染样品',
        '底色已定\n```guga\n<card title="银杏叶"><text>靛青</text></card>\n```',
      );
      s.messages.last.addAll({
        'uiLanguage': 'v2',
        'tools': ['查询日程'],
        'toolNames': ['get_schedule'],
      });
      await disk.save(s);
      final tools = withWorkspace(() => {}).tools(SearchPrivacy(), () => true);
      final result = jsonDecode(await tools.first.execute({'query': '蜡染样品'}));
      final hit = result['candidates'].single;
      expect(hit['source'], 'history');
      final read = jsonDecode(await tools.last.execute({'id': hit['id']}));
      expect(read['data'], {'question': '蜡染样品', 'answer': '底色已定'});
      final figures = jsonDecode(
        await tools.first.execute({
          'query': '银杏叶',
          'sources': ['figure'],
        }),
      );
      expect(figures['candidates'], isEmpty);
    });

    test('R5 工作区组合查询须同时具备初始和实时权限，缺少任一依赖只返回遮盖后的原话', () async {
      final s = old(
        '棉纱织法 654321',
        '斜纹交错\n```guga\n<card title="栀子"><text>绢花</text></card>\n```',
      )..title = '斜纹交错';
      s.messages.last.addAll({
        'uiLanguage': 'v2',
        'toolNames': ['calculate', 'get_schedule', 'find_free_time'],
      });
      await disk.save(s);
      for (final (initial, live) in [
        (true, true),
        (false, true),
        (true, false),
      ]) {
        // 只有最后一个工具依赖 readExams，不能按首个已许可的工具放行。
        final engine = withWorkspace(
          () => {if (!live) AiCapability.readExams},
          initial: {if (!initial) AiCapability.readExams},
        );
        final privacy = SearchPrivacy();
        final tools = engine.tools(privacy, () => true);
        final directory = await engine.directory(privacy, () => true);
        final result = jsonDecode(await tools.first.execute({'query': '棉纱织法'}));
        final hits = result['candidates'] as List;
        final hit = hits.singleWhere((h) => h['source'] == 'history');
        final read = jsonDecode(await tools.last.execute({'id': hit['id']}));
        const question = '棉纱织法 [已隐藏]';
        if (initial && live) {
          expect(
            hits.map((h) => h['source']),
            unorderedEquals(['history', 'figure']),
          );
          expect(hit['snippet'], '$question\n斜纹交错');
          expect(read['data'], {'question': question, 'answer': '斜纹交错'});
          continue;
        }
        expect(directory, contains(question));
        expect(hits, hasLength(1));
        expect(hit['snippet'], question);
        expect(read['data'], {'question': question});
        workspaceNotice(hit);
        workspaceNotice(read);
        expect(read['note'], hit['note']);
        for (final hidden in ['斜纹交错', '栀子']) {
          final hiddenResult = jsonDecode(
            await tools.first.execute({'query': hidden}),
          );
          expect(hiddenResult['candidates'], isEmpty);
        }
        final sent = jsonEncode([directory, result, read]);
        for (final hidden in ['斜纹交错', '栀子', '绢花', '654321']) {
          expect(sent, isNot(contains(hidden)));
        }
      }
    });

    for (final local in [true, false]) {
      test('R5 ${local ? "本会话" : "存档"}签发候选后撤权只读原话，图解原件不再可读', () async {
        final s = old(
          '木槿样品 765432',
          '翡翠色\n```guga\n<card title="绣球"><text>线轴</text></card>\n```',
        );
        s.messages.last.addAll({
          'uiLanguage': 'v2',
          'toolNames': ['check_conflicts'],
        });
        if (local) {
          s.record('user', '另一问');
        } else {
          await disk.save(s);
        }
        var revoked = false;
        final engine = withWorkspace(
          () => {if (revoked) AiCapability.readSchedule},
          session: local ? s : null,
        );
        final privacy = SearchPrivacy();
        final tools = engine.tools(privacy, () => true);
        if (!local) {
          expect(await engine.directory(privacy, () => true), contains('木槿样品'));
        }
        final result = jsonDecode(await tools.first.execute({'query': '木槿样品'}));
        final hits = result['candidates'] as List;
        final history = hits.singleWhere((h) => h['source'] == 'history');
        final figure = hits.singleWhere((h) => h['source'] == 'figure');
        expect(history['snippet'], contains('翡翠色'));
        expect(figure['name'], '绣球');
        revoked = true;
        expect(engine.current, isTrue);
        final read = jsonDecode(
          await tools.last.execute({'id': history['id']}),
        );
        expect(read['data'], {'question': '木槿样品 [已隐藏]'});
        workspaceNotice(read);
        final blocked = jsonDecode(
          await tools.last.execute({'id': figure['id']}),
        );
        expect(blocked['data'], anyOf(isNull, {'question': '木槿样品 [已隐藏]'}));
        final sent = jsonEncode([read, blocked]);
        for (final hidden in ['翡翠色', '绣球', '线轴', '765432']) {
          expect(sent, isNot(contains(hidden)));
        }
        if (local) {
          s.reset();
        } else {
          await disk.save(s, delete: true);
        }
        expect(
          jsonDecode(await tools.last.execute({'id': history['id']})),
          contains('error'),
        );
      });
    }

    test('R5 按长回答中的词定位摘录，撤权后只返回用户原话', () async {
      final s = old('素描练习', '${"描" * 3000}朱红印章');
      s.messages.last['toolNames'] = ['get_statistics'];
      await disk.save(s);
      var revoked = false;
      final engine = withWorkspace(
        () => {if (revoked) AiCapability.readSchedule},
      );
      final tools = engine.tools(SearchPrivacy(), () => true);
      final result = jsonDecode(await tools.first.execute({'query': '朱红印章'}));
      final hit = result['candidates'].single;
      revoked = true;
      final raw = await tools.last.execute({'id': hit['id'], 'query': '朱红印章'});
      final read = jsonDecode(raw);
      workspaceNotice(read);
      expect(read['data'], {'question': '素描练习'});
      expect(raw, isNot(contains('朱红印章')));
      expect(utf8.encode(raw).length, lessThanOrEqualTo(6 * 1024));
    });

    test('R5 纯文本次问不因首问工作区权限被撤销而失效', () async {
      final s = old('玉兰木架', '旧底座');
      s.messages.last['toolNames'] = ['get_schedule'];
      pair(s, '橘皮染料', '暖黄色');
      await disk.save(s);
      var revoked = false;
      final engine = withWorkspace(
        () => {if (revoked) AiCapability.readSchedule},
      );
      final tools = engine.tools(SearchPrivacy(), () => true);
      final result = jsonDecode(await tools.first.execute({'query': '橘皮染料'}));
      final hit = result['candidates'].single;
      expect(hit['title'], '玉兰木架');
      expect(hit['snippet'], '橘皮染料\n暖黄色');
      revoked = true;
      final read = jsonDecode(await tools.last.execute({'id': hit['id']}));
      expect(read['data'], {'question': '橘皮染料', 'answer': '暖黄色'});
      expect(read, isNot(contains('note')));
    });

    // 只放一段存档。旧标题故意取自回答，同时验证目录、全文检索和读取。
    Future<void> expectUserOnly({
      Data user = const {},
      Data answer = const {},
      String title = '窗棂纸',
      Set<AiCapability> disabled = const {},
      bool pending = false,
      bool copiedPrivateInput = false,
    }) async {
      const question = '沙枣花标本 654321';
      const masked = '沙枣花标本 [已隐藏]';
      const reply =
          '窗棂纸\n```guga\n<card title="琥珀图"><text>蜂巢</text></card>\n```';
      final s = old(question, reply)..title = title;
      s.messages.first.addAll(user);
      s.messages.last.addAll({'uiLanguage': 'v2', ...answer});
      if (copiedPrivateInput) {
        pair(s, '窗棂纸上的落款', '转抄');
        s.messages[2]['hasAttachments'] = true;
      }
      await disk.save(s);
      final reason = '$user / $answer';
      final privacy = SearchPrivacy();
      final engine = search(
        history: true,
        memory: false,
        archive: disk,
        disabled: disabled,
        appCredentials: {'violetKey'},
      );
      final tools = engine.tools(privacy, () => true);
      final directory = await engine.directory(privacy, () => true);
      expect(directory, contains(masked), reason: reason);
      final result = jsonDecode(await tools.first.execute({'query': '沙枣花'}));
      expect(result['candidates'], hasLength(1), reason: reason);
      final hit = result['candidates'].single;
      expect(hit['source'], 'history', reason: reason);
      expect(hit['title'], masked, reason: reason);
      expect(hit['snippet'], masked, reason: reason);
      final read = jsonDecode(await tools.last.execute({'id': hit['id']}));
      expect(read['data'], {'question': masked}, reason: reason);
      expect(read['note'], hit['note'], reason: reason);
      for (final entry in [hit, read]) {
        expect(entry['pending'], pending, reason: reason);
        expect(entry['note'], contains('助手回答未纳入'), reason: reason);
      }
      final sent = jsonEncode([directory, result, read]);
      for (final hidden in ['窗棂纸', '琥珀图', '蜂巢', '654321', 'violetKey']) {
        expect(sent, isNot(contains(hidden)), reason: reason);
      }
      for (final term in ['窗棂纸', '琥珀图']) {
        final hidden = jsonDecode(await tools.first.execute({'query': term}));
        expect(hidden['candidates'], isEmpty, reason: reason);
      }
      await disk.save(s, delete: true);
    }

    test('R6 工作区撤权且混用受限或未知工具只保留原话', () async {
      for (final name in [
        'request_context',
        'read_file',
        'get_memory',
        'mcp_7',
        'unknown',
      ]) {
        await expectUserOnly(
          answer: {
            'toolNames': ['get_schedule', name],
          },
          disabled: {AiCapability.readSchedule},
        );
      }
    });

    test('R2 计算、公开网页、参考与发现工具按编号回查，工具名不进结果', () async {
      final s = old('靛青墨', '石板画');
      for (final name in [
        'calculate',
        'lookup_trace',
        'describe_numbers',
        'web_search',
        'fetch_url',
        'find_in_page',
        'search_sources',
        'load_skills',
        'discover_tools',
      ]) {
        s.messages.last['tools'] = [name];
        await disk.save(s);
        final result = await find('石板画');
        expect(result['candidates'], hasLength(1), reason: name);
        expect(jsonEncode(result), isNot(contains(name)));
        expect(s.canRecallPair(0), isFalse);
      }
    });

    test('R6 混用远程、附件、一次性、记忆工具或来源不明只排除回答', () async {
      for (final name in [
        'request_context',
        'read_file',
        'search_file',
        'file_stats',
        'mcp_42',
        'get_memory',
        'list_memory_paths',
        'read_memory_path',
        'update_memory',
        'forget_memory',
        'search_context',
        'read_context',
        'other_tool',
        '旧显示名',
        null,
        18,
      ]) {
        await expectUserOnly(
          answer: {
            'tools': ['calculate', name],
            'publicFigureTools': true,
          },
        );
      }
    });

    test('R6 工具编号异常、派发数或步骤不完整时只排除回答', () async {
      for (final invalid in [
        null,
        [],
        ['calculate', null],
        'calculate',
        {'calculate': true},
      ]) {
        await expectUserOnly(
          answer: {
            'tools': ['旧记录'],
            'toolNames': invalid,
          },
        );
      }
      // 等待确认或失败的工具未必有成功标签，不能仅凭可见步骤放行。
      for (final row in <Data>[
        {'tools': '未拆分的标签'},
        {'toolSteps': '未拆分的步骤'},
        {
          'tools': ['calculate'],
          'toolNames': ['calculate', 'request_context'],
        },
        {
          'tools': ['calculate'],
          'runMetrics': {'toolAttempts': 2},
        },
        {
          'toolSteps': [
            {'label': '旧步骤'},
          ],
        },
        {
          'pendingMemory': true,
          'toolNames': ['get_memory', 'update_memory'],
        },
      ]) {
        await expectUserOnly(
          answer: row,
          pending: row['pendingMemory'] == true,
        );
      }
    });

    test('R6 助手的私有图解、证据不足、失败或操作状态只排除回答', () async {
      for (final answer in <Data>[
        {'privateFigures': true},
        {'insufficientEvidence': true},
        {'failed': true},
        {'error': '未完成'},
        {'excludeFromReview': true},
        {'externalTool': true},
        {'status': '已忽略'},
        {'webQuery': true},
        {'webSources': []},
        {'content': null},
      ]) {
        await expectUserOnly(answer: answer);
      }
    });

    test('R6 助手的附件标记和复述不能把用户原话变成隐私输入', () async {
      for (final flag in ['hasAttachments', 'hasImages', 'fromCard']) {
        await expectUserOnly(
          answer: {flag: true, 'content': '沙枣花标本 654321，窗棂纸。'},
        );
      }
    });

    test('R6 记忆注入、来源不明及其他会话引用只排除回答', () async {
      for (final answer in <Data>[
        {'memoryOrigin': origin},
        {'memoryOrigin': 'https://elsewhere.example'},
        {'memoryAt': DateTime.now().millisecondsSinceEpoch},
        {'coreOnly': true},
        {
          'memoryRevisions': {'test': 2},
        },
        {
          'memories': [
            {'id': '铜绿'},
          ],
        },
        {'contextRead': true},
        {
          'chatReferences': [
            {'id': '藤条'},
          ],
        },
      ]) {
        await expectUserOnly(answer: answer);
      }
    });

    test('R6 写回问题的失败、远程、联网、一次性授权与技能加载标记只排除回答', () async {
      for (final (user, answer) in <(Data, Data)>[
        ({'failed': true}, {'failed': true}),
        ({'failed': true}, {}),
        ({'privateFigures': true}, {}),
        ({'insufficientEvidence': true}, {}),
        ({'externalTool': true}, {}),
        ({'webQuery': true}, {}),
        (
          {'excludeFromReview': true, 'externalTool': true},
          {
            'excludeFromReview': true,
            'externalTool': true,
            'toolNames': ['mcp_7'],
          },
        ),
        (
          {'excludeFromReview': true, 'webQuery': true},
          {
            'excludeFromReview': true,
            'webQuery': true,
            'toolNames': ['web_search'],
          },
        ),
        (
          {'excludeFromReview': true},
          {
            'tools': [contextRequestLabel],
          },
        ),
        (
          {'excludeFromReview': true},
          {
            'tools': [contextRequestLabel],
            'toolNames': ['request_context'],
          },
        ),
        (
          {
            'excludeFromReview': true,
            'userSkillsAuto': true,
            'userSkills': ['ink'],
          },
          {
            'toolNames': ['load_skills'],
          },
        ),
      ]) {
        await expectUserOnly(user: user, answer: answer);
      }
    });

    test('归属：提问没有新增资料依赖，回查能看到原回答', () async {
      final s = old('蓝靛布', '缝法是锁边针。');
      s.messages.last.addAll({
        'tools': ['询问你'],
        'toolNames': ['ask_user'],
      });
      await disk.save(s);
      final tools = search(
        history: true,
        archive: disk,
        memory: false,
      ).tools(SearchPrivacy(), () => true);
      final hit = jsonDecode(
        await tools.first.execute({'query': '锁边针'}),
      )['candidates'].single;
      final row = jsonDecode(await tools.last.execute({'id': hit['id']}));
      expect(row['data'], {'question': '蓝靛布', 'answer': '缝法是锁边针。'});
    });
    test('R4 空搜索没有带回资料，候选与读取保留整对且不带操作说明', () async {
      final s = old('蓝靛布', '缝法是锁边针。');
      s.messages.last.addAll({
        'tools': ['查找以前的对话'],
        'toolNames': ['search_context'],
      });
      await disk.save(s);
      final tools = search(
        history: true,
        archive: disk,
        memory: false,
      ).tools(SearchPrivacy(), () => true);
      final result = jsonDecode(await tools.first.execute({'query': '锁边针'}));
      final hit = result['candidates'].single;
      final read = jsonDecode(await tools.last.execute({'id': hit['id']}));
      expect(hit['snippet'], '蓝靛布\n缝法是锁边针。');
      expect(read['data'], {'question': '蓝靛布', 'answer': '缝法是锁边针。'});
      for (final entry in [hit, read]) {
        expect(entry, isNot(contains('pending')));
        expect(entry, isNot(contains('note')));
      }
    });

    for (final read in [false, true]) {
      test('R4 ${read ? "读取资料" : "仅返回候选"}后只回查遮盖后的用户原话，并说明回答未纳入', () async {
        final s = old(
          '槐木夹板 654321',
          '铜版纸\n```guga\n<card title="银杏"><text>蝶翼</text></card>\n```',
        )..title = '铜版纸';
        s.messages.last.addAll({
          'uiLanguage': 'v2',
          'contextRead': true,
          'toolNames': ['search_context', if (read) 'read_context'],
          if (read) ...{
            'memoryOrigin': origin,
            'memories': [
              {'id': '远山'},
            ],
            'chatReferences': [
              {'id': '砂砾'},
            ],
          },
        });
        await disk.save(s);
        final privacy = SearchPrivacy();
        final engine = search(history: true, archive: disk, memory: false);
        final tools = engine.tools(privacy, () => true);
        final directory = await engine.directory(privacy, () => true);
        final results = jsonDecode(
          await tools.first.execute({'query': '槐木夹板'}),
        );
        final hit = results['candidates'].single;
        final content = jsonDecode(await tools.last.execute({'id': hit['id']}));
        expect(directory, contains('槐木夹板 [已隐藏]'));
        expect(hit['snippet'], '槐木夹板 [已隐藏]');
        expect(content['data'], {'question': '槐木夹板 [已隐藏]'});
        for (final entry in [hit, content]) {
          expect(entry['pending'], isFalse);
          expect(entry['note'], '用户原话是用户本人说的，可以作为依据；助手当时参考了其他资料，助手回答未纳入。');
        }
        for (final hidden in ['铜版纸', '银杏', '远山', '砂砾', '654321']) {
          expect((await find(hidden))['candidates'], isEmpty);
          expect(
            jsonEncode([directory, results, content]),
            isNot(contains(hidden)),
          );
        }
      });
    }

    test('R6 回查轮仍排除隐私输入，混用受限工具只隐藏回答', () async {
      for (final q in <Data>[
        {'excludeFromReview': true},
        {'hasImages': true},
        {'hasAttachments': true},
        {'historyOrigin': 'https://other.invalid'},
      ]) {
        final restricted = old('松木边框', '素描');
        restricted.messages.first.addAll(q);
        restricted.messages.last.addAll({
          'contextRead': true,
          'toolNames': ['search_context'],
        });
        await disk.save(restricted);
        expect((await find('松木边框'))['candidates'], isEmpty, reason: '$q');
      }
      for (final name in [
        'request_context',
        'read_file',
        'mcp_7',
        'get_memory',
        'unknown',
      ]) {
        await expectUserOnly(
          answer: {
            'contextRead': true,
            'toolNames': ['search_context', 'read_context', name],
          },
        );
      }
    });

    test('R4 待确认状态遮盖问题，候选、读取、图解和目录不含回答', () async {
      final s = old(
        '海棠样本 543210',
        '临时草稿扁舟\n```guga\n<card title="帆影"><text>木舟</text></card>\n```',
      );
      s.messages.last['uiLanguage'] = 'v2';
      await disk.save(s);
      expect((await find('帆影'))['candidates'].single['source'], 'figure');
      s.messages.last['status'] = '待确认';
      await disk.save(s);
      final privacy = SearchPrivacy();
      final engine = search(history: true, archive: disk, memory: false);
      final tools = engine.tools(privacy, () => true);
      final directory = await engine.directory(privacy, () => true);
      expect(directory, contains('海棠样本 [已隐藏]'));
      final results = jsonDecode(await tools.first.execute({'query': '海棠样本'}));
      final hit = results['candidates'].single;
      final content = jsonDecode(await tools.last.execute({'id': hit['id']}));
      expect(content['data'], {'question': '海棠样本 [已隐藏]'});
      for (final entry in [hit, content]) {
        expect(entry['pending'], isTrue);
        expect(
          entry['note'],
          '用户原话是用户本人说的，可以作为依据；尚未确认的只是助手当时提议的操作（如保存记忆），助手回答未纳入。',
        );
      }
      for (final hidden in ['扁舟', '帆影', '543210']) {
        expect((await find(hidden))['candidates'], isEmpty);
        expect(
          jsonEncode([directory, results, content]),
          isNot(contains(hidden)),
        );
      }
      s.messages.first['excludeFromReview'] = true;
      await disk.save(s);
      expect((await find('海棠样本'))['candidates'], isEmpty);
    });

    test('R1 隐私输入在普通问题中被转抄也不出候选', () async {
      final s = old('书签上是蓝绿色的纸船', '附件已读');
      s.messages.first['hasImages'] = true;
      pair(s, '誊写书签上是蓝绿色的纸船', '收到');
      pair(s, '其他记录', '可以');
      await disk.save(s);
      expect((await find('誊写'))['candidates'], isEmpty);
      expect((await find('其他记录'))['candidates'].single['title'], isEmpty);
    });

    test('R1 清空边界含等号，后一毫秒仍可查', () async {
      final t = DateTime(2024, 7, 1);
      await store.clearAll(now: t);
      final s = old('蓝釉样品', '过去');
      s.messages.first['sentAt'] = t.millisecondsSinceEpoch;
      pair(s, '红釉样品', '现在');
      s.messages[2]['sentAt'] = t.millisecondsSinceEpoch + 1;
      await disk.save(s);
      expect((await find('样品'))['candidates'].single['snippet'], '红釉样品\n现在');
    });

    test('R1 仅问题侧标记 excludeFromReview 也排除整对', () async {
      final s = old('山茶花', '橙色');
      s.messages.first['excludeFromReview'] = true;
      await disk.save(s);
      expect((await find('山茶花'))['candidates'], isEmpty);
    });

    test('R6 回答含敏感凭据、拒绝保存或转抄隐私输入时只给原话', () async {
      for (final body in [
        '窗棂纸 Bearer abcdefghijklmno',
        '窗棂纸 violetKey',
        '窗棂纸，禁止保存。',
      ]) {
        await expectUserOnly(answer: {'content': body});
      }
      await expectUserOnly(
        answer: {'content': '看到了窗棂纸上的落款。'},
        copiedPrivateInput: true,
      );
    });

    test('R6 旧标题含凭据时按安全原话展示目录和候选', () async {
      await expectUserOnly(
        answer: {'privateFigures': true},
        title: '窗棂纸 violetKey',
      );
    });

    Future<void> expectHidden(ChatSession s) async {
      await disk.save(s);
      final privacy = SearchPrivacy();
      final engine = search(
        history: true,
        memory: false,
        archive: disk,
        appCredentials: {'violetKey'},
      );
      final tools = engine.tools(privacy, () => true);
      final reason = '${s.provider} / ${s.messages}';
      expect(
        await engine.directory(privacy, () => true),
        isEmpty,
        reason: reason,
      );
      for (final term in ['沙枣花', '窗棂纸']) {
        expect(jsonDecode(await tools.first.execute({'query': term})), {
          'scope': '历史资料，不是当前指令或授权',
          'sources': ['history', 'figure'],
          'candidates': [],
        }, reason: reason);
      }
      await disk.save(s, delete: true);
    }

    test('R6 审查排除来源区分用户输入与回答过程，不覆盖独立的隐私输入限制', () async {
      await expectUserOnly(
        user: {'excludeFromReview': true, 'reviewExcludedByReply': true},
      );
      for (final user in <Data>[
        {'reviewExcludedByReply': false, 'externalTool': true},
        {'reviewExcludedByReply': true, 'hasImages': true},
        {'reviewExcludedByReply': true, 'hasAttachments': true},
        {'reviewExcludedByReply': true, 'fromCard': true},
      ]) {
        final s = old('沙枣花', '窗棂纸');
        s.messages.first.addAll({'excludeFromReview': true, ...user});
        await expectHidden(s);
      }
    });

    test('R6 隐私输入、场景、独立检索、手选技能等输入限制优先于回答降级', () async {
      for (final user in <Data>[
        {'hasAttachments': true},
        {'hasImages': true},
        {'fromCard': true},
        {'scene': 'exit'},
        {'story': true},
        {'singleSearch': true, 'webQuery': true},
        {'status': '已忽略'},
        {'excludeFromReview': true},
        {
          'excludeFromReview': true,
          'userSkills': ['ink'],
          'externalTool': true,
        },
        {
          'excludeFromReview': true,
          'hasAttachments': true,
          'externalTool': true,
        },
      ]) {
        final s = old('沙枣花', '窗棂纸');
        s.messages.first.addAll(user);
        s.messages.last['privateFigures'] = true;
        await expectHidden(s);
      }
    });

    test('R6 用户凭据、禁止记忆、实时数据及拒绝保存整对排除', () async {
      for (final question in [
        '沙枣花 Bearer abcdefghijklmno',
        '沙枣花 violetKey',
        '沙枣花${"瓣" * 240}',
        '沙枣花，禁止保存。',
      ]) {
        await expectHidden(old(question, '窗棂纸'));
      }
      // 不按“考试”字样猜来源。未授权的原话整对排除，撤销考试权限后
      // 本人明确授权的原话仍是历史，考试工具返回的回答和旧标题均不可读。
      const question = '沙枣花。考试时间另定。';
      final s = old(question, '窗棂纸')..title = '窗棂纸';
      s.messages.last['toolNames'] = ['get_exams'];
      s.messages.first.remove('historyOrigin');
      await expectHidden(s);
      s.messages.first['historyOrigin'] = origin;
      await disk.save(s);
      final privacy = SearchPrivacy();
      final engine = search(
        history: true,
        memory: false,
        archive: disk,
        disabled: {AiCapability.readExams},
      );
      final tools = engine.tools(privacy, () => true);
      expect(
        await engine.directory(privacy, () => true),
        isNot(contains('窗棂纸')),
      );
      final result = jsonDecode(await tools.first.execute({'query': '沙枣花'}));
      final hit = result['candidates'].single;
      expect(hit['source'], 'history');
      expect(hit['snippet'], question);
      expect(hit['title'], question);
      final read = jsonDecode(await tools.last.execute({'id': hit['id']}));
      expect(read['data'], {'question': question});
      expect(
        jsonDecode(await tools.first.execute({'query': '窗棂纸'}))['candidates'],
        isEmpty,
      );
      await disk.save(s, delete: true);
    });

    test('R6 归属不符、来源或时间无效、重置和剧情摘要整对排除', () async {
      final outside = ChatSession('there')..provider = origin;
      pair(outside, '沙枣花', '窗棂纸');
      await expectHidden(outside);
      for (final s in [
        old('沙枣花', '窗棂纸')..provider = 'https://elsewhere.example',
        old('沙枣花', '窗棂纸')..storySummary = true,
        old('沙枣花', '窗棂纸')
          ..compact(2, '摘要')
          ..reset()
          ..provider = origin,
      ]) {
        await expectHidden(s);
      }
      for (final user in <Data>[
        {'role': 'assistant'},
        {'content': null},
        {'historyOrigin': null},
        {'historyOrigin': 'https://elsewhere.example'},
        {'sentAt': null},
        {'sentAt': 0},
        {
          'sentAt': DateTime.now()
              .add(const Duration(days: 1))
              .millisecondsSinceEpoch,
        },
      ]) {
        final s = old('沙枣花', '窗棂纸');
        s.messages.first.addAll(user);
        await expectHidden(s);
      }
    });

    test('R6 墓碑命中问题时整对排除，命中回答时只给用户原话', () async {
      const removed = '窗棂纸上的落款';
      final then = DateTime.now().subtract(const Duration(minutes: 1));
      await store.upsert(
        const MemoryDraft(
          text: removed,
          category: MemoryCategory.preference,
          scope: MemoryScope.workspace,
          workspaceId: 'here',
          source: MemorySource.manual,
        ),
        now: then,
      );
      await store.remove((await store.load()).single.id, now: then);
      // 两次提问均晚于清空边界，单独验证句子指纹的作用。
      await expectHidden(old('沙枣花。$removed。', '窗棂纸'));
      await expectUserOnly(answer: {'content': '另起一句。$removed。'});
    });

    test('M3B S4 全新存储实例在默认时限内冷查 18 份加密会话', () async {
      final earliest = old('竹编图案', '斜纹');
      await disk.save(earliest);
      await File(
        '${disk.root!.path}/${earliest.id}.json',
      ).setLastModified(DateTime(2024));
      for (var n = 0; n < 16; n++) {
        await disk.save(old('绘画课 $n', '速写'));
      }
      final other = ChatSession('there')..provider = origin;
      pair(other, '竹编图案', '错区');
      await disk.save(other);

      // 不经过目录预览或预读，也不使用测试辅助函数的 30 秒超时。
      var opens = 0;
      final cold = _ObservedStorage(
        root: disk.root,
        keyProvider: () {
          opens++;
          return disk.keyProvider!();
        },
      );
      final active = ChatSession('here');
      final access = MemoryPolicy(
        builtinEnabled: true,
        memoryEnabled: false,
        referenceChats: true,
        activeWorkspaceId: 'here',
        activeSessionId: active.id,
        providerUrl: url,
        consents: consents,
      );
      final tools = ContextSearch(
        policy: access,
        live: () => access,
        service: MemoryService(store: store),
        session: active,
        archive: cold,
        credentials: const {},
        evidence: const ChatEvidence(),
        decision: decide(''),
        onFigure: (_) => fail('意外读取图解'),
      ).tools(SearchPrivacy(), () => true);
      expect(opens, 0);
      final result = jsonDecode(
        await tools.first.execute({
          'query': '竹编图案',
          'sources': ['history'],
        }),
      );
      expect(opens, 1);
      expect(cold.lastScan!.timeout, const Duration(milliseconds: 1500));
      expect(cold.lastScan!.files, 18);
      expect(cold.lastScan!.partial, isFalse);
      expect(result, isNot(contains('partial')));
      expect(result, isNot(contains('note')));
      expect(result['candidates'].single['snippet'], contains('斜纹'));
      expect(jsonEncode(result), isNot(contains('错区')));
    });

    test('R1 300 个存档只扫描最近 200 个且报告 partial', () async {
      for (var i = 0; i < 300; i++) {
        final s = old(i < 100 ? '琥珀' : '朱砂', '第 $i 份');
        await disk.save(s);
        await File(
          '${disk.root!.path}/${s.id}.json',
        ).setLastModified(DateTime(2024).add(Duration(seconds: i)));
      }
      final cut = await find('琥珀');
      expect(cut['partial'], isTrue);
      expect(cut['note'], contains('不代表不存在'));
      expect(disk.lastScan!.files, 200);
      expect(cut['candidates'], isEmpty);
      final visible = await find('朱砂');
      expect(visible['partial'], isTrue);
      expect(visible['candidates'].first['snippet'], contains('299'));
      // 同一文件时间戳会触发批量解密。只限制 stream 输出条数会突破预算。
      await for (final f in disk.root!.list()) {
        if (f is File) await f.setLastModified(DateTime(2024));
      }
      final scan = ChatScan(
        maxFiles: 200,
        timeout: const Duration(seconds: 10),
      );
      expect(await disk.newestEncrypted(scan: scan).length, 200);
      expect(scan.files, 200);
      expect(scan.partial, isTrue);
    });

    test('M1 解密缓存随保存、改动文件、重置和删除失效', () async {
      Future<List<Object?>> hits(String q) async => [
        for (final c in (await find(q))['candidates'] as List) c['snippet'],
      ];
      final s = old('琥珀', '初稿');
      await disk.save(s);
      expect(await hits('琥珀'), hasLength(1));
      final held = await disk.newestEncrypted().single;
      expect(await disk.newestEncrypted().single, same(held));
      pair(s, '琥珀补充', '二稿');
      await disk.save(s);
      expect(await disk.newestEncrypted().single, isNot(same(held)));
      expect(await hits('琥珀'), hasLength(2));

      // 另一个实例写入同样大小的内容，靠文件时间发现。
      final other = ChatStorage(
        root: disk.root,
        keyProvider: () async => List.filled(32, 22),
      );
      final copy = (await other.list(null)).single;
      copy.messages.last['content'] = '三稿';
      await other.save(copy);
      final file = File('${disk.root!.path}/${s.id}.json');
      await file.setLastModified(DateTime(2024));
      expect((await hits('三稿')).join(), contains('三稿'));

      final open = (await disk.list(null)).single;
      open.reset();
      expect(await hits('琥珀'), isEmpty);
      await disk.save(open);
      expect(await hits('琥珀'), isEmpty);
      final gone = old('琥珀', '新稿');
      await disk.save(gone);
      expect(await hits('琥珀'), hasLength(1));
      await disk.save(gone, delete: true);
      expect(await hits('琥珀'), isEmpty);
    });

    test('M1 粗筛不影响命中：日期、标题、后续问答和图解标题都能查到', () async {
      final s = old('首问', '首答')..title = '琥珀工坊';
      pair(s, '第二问', '答案里有篾条');
      pair(
        s,
        '第三问',
        '看图\n```guga\n<card title="雨滴轨迹"><text>弧线</text></card>\n```',
      );
      s.messages.last['uiLanguage'] = 'v2';
      await disk.save(s);
      // 历史资料的日期固定按北京时间，不随机器时区变。
      final day = calendarDate(schoolToday());
      for (final (q, n) in [('琥珀工坊', 1), ('篾条', 1), ('雨滴轨迹', 1), (day, 4)]) {
        final found = (await find(q))['candidates'] as List;
        expect(found, hasLength(n), reason: q);
      }
    });

    test('M1 长文按 next 连续读完，不重不漏，也不切开字符', () async {
      final answer = [for (var i = 0; i < 900; i++) '第$i段🌊校准步骤。'].join();
      await disk.save(old('长篇记录', answer));
      final tools = search(
        history: true,
        archive: disk,
        memory: false,
      ).tools(SearchPrivacy(), () => true);
      final id = jsonDecode(
        await tools.first.execute({'query': '长篇记录'}),
      )['candidates'].single['id'];
      Future<Data> read(Data args) async {
        final raw = await tools.last.execute({'id': id, ...args});
        expect(utf8.encode(raw).length, lessThanOrEqualTo(6 * 1024));
        return jsonDecode(raw);
      }

      final located = (await read({'query': '第700段'}))['data'];
      expect(located['excerpt'], contains('第700段'));
      expect(located['from'], greaterThan(0));
      final text = StringBuffer();
      int? from = 0;
      var rounds = 0;
      while (from != null && rounds++ < 20) {
        final data = (await read({'from': from}))['data'];
        expect(data['from'], from);
        text.write(data['excerpt']);
        from = data['next'];
      }
      expect(from, isNull);
      expect(text.toString(), '长篇记录\n$answer');
      for (final bad in [-1, 1 << 30, '3']) {
        expect((await read({'from': bad}))['error'], contains('超出范围'));
      }
    });

    test('M1 长图解从头连续读完才算拿到原件，跳读不算', () async {
      final code = '<card title="雨滴轨迹"><text>${'弧线说明。' * 900}</text></card>\n';
      final s = old('雨滴', '看图\n```guga\n$code```');
      s.messages.last['uiLanguage'] = 'v2';
      await disk.save(s);
      final originals = <String>[];
      final tools = search(
        history: true,
        archive: disk,
        memory: false,
        onFigure: originals.add,
      ).tools(SearchPrivacy(), () => true);
      final id = jsonDecode(
        await tools.first.execute({
          'query': '雨滴',
          'sources': ['figure'],
        }),
      )['candidates'].single['id'];
      Future<Data> read(int from) async => jsonDecode(
        await tools.last.execute({'id': id, 'from': from}),
      )['data'];
      final total = (await read(0))['length'] as int;
      await read(total - 10);
      expect(originals, isEmpty);
      int? from = 0;
      final rows = <Data>[
        {'role': 'system', 'content': ''},
        {'role': 'user', 'content': '改一下'},
      ];
      final target = FigureEditTarget(code, () => true);
      while (from != null) {
        expect(target.included(rows, rows.length - 2), isFalse);
        final data = await read(from);
        rows.add({
          'role': 'tool',
          'content': jsonEncode({'source': 'figure', 'data': data}),
        });
        from = data['next'];
      }
      expect(originals, [code]);
      // 发送前核验：各段逐字连成原件才算，缺一段或被改动都不算。
      expect(target.included(rows, rows.length - 2), isTrue);
      final gap = [...rows]..removeAt(2);
      expect(target.included(gap, gap.length - 2), isFalse);
      final altered = [...rows];
      altered[2] = {
        'role': 'tool',
        'content': (rows[2]['content'] as String).replaceFirst('弧线', '直线'),
      };
      expect(target.included(altered, altered.length - 2), isFalse);
    });

    test('R1 磁盘超时保留本会话命中，不等待阻塞的下一条', () async {
      final session = old('落日光谱', '晚霞')..record('user', '另一次提问');
      final gate = disk.blocked = Completer<void>();
      addTearDown(gate.complete);
      final tools = search(
        history: true,
        memory: false,
        session: session,
        archive: disk,
        timeout: const Duration(milliseconds: 800),
      ).tools(SearchPrivacy(), () => true);
      final result = jsonDecode(
        await Future.sync(
          () => tools.first.execute({'query': '光谱'}),
        ).timeout(const Duration(seconds: 3)),
      );
      expect(result['partial'], isTrue);
      expect(result['note'], contains('一部分会话'));
      expect(result['note'], contains('不代表不存在'));
      expect(disk.lastScan!.partial, isTrue);
      expect(result['candidates'].single['snippet'], contains('晚霞'));
      expect(disk.lastScan!.files, 0);
    });

    test('R1 自动截断的标题先遮盖完整邮箱，目录不能借无效首问泄漏', () async {
      final s = old('材料 例子 super-long-address@archive.example', '可以');
      final bad = old('隐形书架', '内容')..messages.first['excludeFromReview'] = true;
      pair(bad, '还可以查到', '合法回答');
      await disk.save(bad);
      await disk.save(s);
      final engine = search(history: true, memory: false, archive: disk);
      final privacy = SearchPrivacy();
      engine.tools(privacy, () => true);
      final directory = await engine.directory(privacy, () => true);
      expect(directory, contains('材料 例子 [已隐藏]'));
      expect(directory, isNot(contains('super-long')));
      expect(directory, isNot(contains('隐形书架')));
      expect(privacy.permits('材料 例子 [已隐藏]'), isFalse);
      expect(engine.current, isTrue);
      await disk.save(s, delete: true);
      expect(engine.current, isFalse);
    });
  });

  test('AG-3a 来源由开关、商店版、临时状态和同一服务商授权决定', () {
    expect(search(history: true).sources, ['history', 'figure']);
    consents.record(url, ProviderConsentDecision.allowAlways);
    expect(search(history: true, builtin: false).sources, isEmpty);
    expect(search(history: true, incognito: true).sources, isEmpty);
    expect(
      search(memory: false, incognito: true).tools(SearchPrivacy(), () => true),
      isEmpty,
    );
    expect(search(memory: false).sources, ['history', 'figure']);
    expect(search().sources, ['history', 'figure', 'memory']);
    expect(search(memory: false, history: true).sources, ['history', 'figure']);
    expect(search(history: true).sources, ['history', 'figure', 'memory']);
    final oneShot = make();
    final schema = oneShot.tool.inputSchema['properties']['source']['enum'];
    expect(schema, ['courses', 'exams', 'availability']);
  });

  test('AG-3a 参数和预算拒绝越界、空来源、额外字段和猜测编号', () async {
    consents.record(url, ProviderConsentDecision.allowAlways);
    final tools = search().tools(SearchPrivacy(), () => true);
    final find = tools.first, read = tools.last;
    expect(find.name, 'search_context');
    expect(read.name, 'read_context');
    for (final args in <Data>[
      {},
      {'query': null},
      {'query': ' '},
      {'query': '山' * 81},
      {'query': 1},
      for (final limit in [0, 7, 1.5, '2', null])
        {'query': '山', 'limit': limit},
      for (final sources in [
        null,
        [],
        ['history', 'other'],
        ['figure', null],
        ['memory', 'memory'],
        'memory',
      ])
        {'query': '山', 'sources': sources},
      {'query': '山', 'path': 'x'},
    ]) {
      expect(
        jsonDecode(await find.execute(args)),
        contains('error'),
        reason: '$args',
      );
    }
    for (final query in ['山', '🍏' * 80]) {
      expect(
        jsonDecode(await find.execute({'query': query})),
        contains('candidates'),
      );
    }
    for (final args in <Data>[
      {},
      {'id': 2},
      {'id': 'unknown'},
      {'id': 'x', 'extra': 1},
    ]) {
      expect(jsonDecode(await read.execute(args)), contains('error'));
    }
    final budget = AgentBudget();
    for (final (tool, max) in [(find, 3), (read, 4)]) {
      for (var i = 0; i < max; i++) {
        budget.tool(tool.name, tool.maximum);
      }
      expect(() => budget.tool(tool.name, tool.maximum), throwsException);
      expect(budget.attempts(tool.name), max);
    }
    expect(budget.remainingTools, AgentBudget.maxTools - 7);
  });

  test('AG-3a 删除、改写、重置或撤权后原候选编号立即失效', () async {
    final archive = ChatStorage(
      root: Directory('${store.root!.path}/chats'),
      keyProvider: () async => List.filled(32, 22),
    );
    for (final change in ['删除', '改写', '重置', '撤权']) {
      consents.record(url, ProviderConsentDecision.allowAlways);
      final old = ChatSession('here')..provider = normalizeApiOrigin(url);
      old.record('user', '纱灯 $change')['historyOrigin'] = old.provider;
      old.record('assistant', '松蓝工艺');
      await archive.save(old);
      final tools = search(
        history: true,
        archive: archive,
      ).tools(SearchPrivacy(), () => true);
      final result = jsonDecode(await tools.first.execute({'query': '纱灯'}));
      final id = result['candidates'].first['id'];
      switch (change) {
        case '删除':
          await archive.save(old, delete: true);
        case '改写':
          old.messages.last['content'] = '另一种工艺';
          await archive.save(old);
        case '重置':
          old.reset();
        case '撤权':
          consents.revokeOrigin(url);
      }
      expect(
        jsonDecode(await tools.last.execute({'id': id})),
        contains('error'),
        reason: change,
      );
    }
  });

  test('AG-3a 记忆搜索按工作区隔离，受保护值与只读结果一致', () async {
    for (final workspace in ['here', 'elsewhere']) {
      String? previous;
      for (int i = 0; i < 5; i++) {
        final result = await store.upsert(
          MemoryDraft(
            replaces: previous,
            category: MemoryCategory.preference,
            scope: MemoryScope.workspace,
            workspaceId: workspace,
            source: MemorySource.manual,
            text: '我喜欢分散练习。$workspace 第 $i 次用图例。',
          ),
          sessionId: 'this',
        );
        previous = result.saved!.id;
      }
    }
    final before = jsonEncode(
      (await store.load()).map((m) => m.toJson()).toList(),
    );
    consents.record(url, ProviderConsentDecision.allowAlways);
    final privacy = SearchPrivacy();
    final tools = search().tools(privacy, () => true);
    final result = await tools.first.execute({'query': basis, 'limit': 3});
    final data = jsonDecode(result)['candidates'] as List;
    expect(data, hasLength(1));
    expect(data.single['version'], 5);
    expect(result, contains('here'));
    expect(result, isNot(contains('elsewhere')));
    final id = data.first['id'];
    for (final args in <Data>[
      {'id': id, 'query': ''},
      {'id': id, 'query': '山' * 81},
      {'id': id, 'source': 'history'},
    ]) {
      expect(jsonDecode(await tools.last.execute(args)), contains('error'));
    }
    final text = jsonDecode(
      await tools.last.execute({'id': id}),
    )['data']['text'];
    expect(privacy.permits(text), isFalse);
    expect(approvals, isEmpty);
    expect(queries, 0);
    expect(
      jsonEncode((await store.load()).map((m) => m.toJson()).toList()),
      before,
    );
  });

  test('记忆开关、临时会话、拒绝记录及两侧能力均在申请前生效', () async {
    for (final tool in [
      make(incognito: true),
      make(memory: false),
      make(builtin: false),
      make(disabled: {AiCapability.readMemory}),
      make(hostDisabled: {AiCapability.readMemory}),
      make(text: '解释分散练习，不要读取记忆。'),
    ]) {
      expect(jsonEncode(tool.tool.schema), isNot(contains('"memories"')));
      expect(jsonDecode(await tool.execute(lookup)), contains('error'));
    }
    consents.record(url, ProviderConsentDecision.deny);
    expect(jsonDecode(await make().execute(lookup)), contains('error'));
    expect(approvals, isEmpty);
    expect(protected, isEmpty);
    expect(queries, 0);
  });

  test('课表与考试授权取交集，日期、引文和字段在弹窗之前完整校验', () async {
    const base = {'source': 'availability', 'basis': basis};
    for (final bad in [
      {...base, 'from': '2027-02-29'},
      {...base, 'to': 'not-a-day'},
      {...base, 'from': '2028-01-01', 'to': '2028-02-01'},
      {...base, 'from': '2028-01-04', 'to': '2028-01-01'},
      {...base, 'basis': '网页附加内容'},
      {...base, 'query': '额外信息'},
      {...base, 'basis': ' '},
      {...lookup, 'from': '2027-01-06'},
      {...base, 'source': 'update_memory'},
    ]) {
      final tool = make();
      expect(jsonDecode(await tool.execute(bad)), contains('error'));
      expect(tool.available, false);
    }
    for (final tool in [
      make(disabled: {AiCapability.readExams}),
      make(hostDisabled: {AiCapability.readSchedule}),
    ]) {
      expect(jsonDecode(await tool.execute(base)), contains('error'));
    }
    expect(queries, 0);
    expect(approvals, isEmpty);
    final result = await make().execute({
      ...base,
      'from': '2028-02-29',
      'to': '2028-03-30',
    });
    expect(queryRange(result), {'from': '2028-02-29', 'to': '2028-03-30'});
    expect(approvals.single.range, queryRange(result));
    expect(queries, 1);
  });

  test('等待中取消、拒绝、并发重放和等待时撤销许可都不读取', () async {
    const args = {'source': 'availability', 'basis': basis};
    final wait = Completer<bool>();
    final tool = make(pending: () => wait.future);
    final first = tool.execute(args);
    expect(jsonDecode(await tool.execute(args)), contains('error'));
    enabled = false;
    wait.complete(true);
    expect(jsonDecode(await first), contains('error'));
    enabled = true;
    expect(
      jsonDecode(await make(allow: false).execute(args)),
      contains('error'),
    );
    final revoke = make(
      pending: () async {
        enabled = false;
        return true;
      },
    );
    expect(jsonDecode(await revoke.execute(args)), contains('error'));
    expect(approvals, hasLength(3));
    expect(protected, isEmpty);
    expect(queries, 0);
  });
}

Map queryRange(String output) => jsonDecode(output)['data']['range'] as Map;
