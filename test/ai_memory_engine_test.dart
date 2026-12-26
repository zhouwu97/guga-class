import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/memory/chat_evidence.dart';
import 'package:guga_schedule/features/ai/memory/memory_filter.dart';
import 'package:guga_schedule/features/ai/memory/memory_recall.dart';
import 'package:guga_schedule/features/ai/memory/memory_model.dart';
import 'package:guga_schedule/features/ai/memory/periodic_review.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/memory/memory_service.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/memory/memory_tools.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';

const _url = 'https://example.org/v1';

MemoryPolicy _policy([String sessionId = "s", String workspace = 'A']) =>
    MemoryPolicy(
      builtinEnabled: true,
      autoMemory: true,
      referenceChats: true,
      periodicReviewTurns: 1,
      activeWorkspaceId: workspace,
      activeSessionId: sessionId,
      providerUrl: _url,
      consents: ProviderConsentStore()
        ..record(_url, ProviderConsentDecision.allowAlways),
    );

void main() {
  late Directory root;
  MemoryStore reopen() =>
      MemoryStore(root: root, keyProvider: () async => List.filled(32, 73));
  setUp(() async {
    root = await Directory.systemTemp.createTemp('m3b-engine');
    addTearDown(() => root.delete(recursive: true));
  });

  Future<MemoryMutationOutcome> writeFact(
    String input,
    int day, {
    String? candidate,
    MemoryCategory category = MemoryCategory.preference,
    String? target,
    String? condition,
    String? quote,
    bool unchanged = false,
    int? stated,
  }) async {
    final at = DateTime.utc(2026, 1, day);
    final store = reopen();
    final snapshot = await store.loadDetailed(now: at);
    final targets = snapshot.items.where((m) => m.id == target).toList();
    final result = await MemoryService(store: store).applyReview(
      snapshot: snapshot,
      targets: targets,
      policy: _policy(),
      current: () => true,
      now: at,
      sources: [
        (
          index: day,
          sentAt: DateTime.utc(2026, 1, stated ?? day).millisecondsSinceEpoch,
          text: input,
        ),
      ],
      operations: [
        if (!unchanged)
          {
            'op': target == null ? 'add' : 'update',
            'category': category.name,
            'evidence': [
              {'message': day, 'quote': quote ?? candidate ?? input},
            ],
            'targets': [if (target != null) 0],
            if (condition != null) 'condition': condition,
            'scope': targets.firstOrNull?.scope.name ?? 'workspace',
            'text': candidate ?? input,
            'important': false,
            'expires': null,
          },
      ],
    );
    if (unchanged) expect(result.saved, isEmpty);
    return result;
  }

  for (final (name, input, fact, allow) in [
    ('对齐', '主修绘画，辅修文博。', '辅修文博', true),
    ('对齐', '主修绘画，辅修文博。', '主修文博', false),
    ('对齐', '研三', '研三', true),
    ('对齐', '从这学期起，作图要附文字。', '作图要附文字', true),
    ('对齐', 'I design kits for schools.', 'I design kits', true),
    ('对齐', '我读初二', '我读初三', false),
    ('对齐', '我在学 C++', '我在学 C', false),
    ('引用', '为了练习，请朗读：“画图请标坐标轴。”', '画图请标坐标轴', false),
    ('引用', '画图请标坐标轴。', '画图请标坐标轴', true),
    ('引用', '> 回答时少用缩略语', '回答时少用缩略语', false),
    ('假设', '如果我是园艺师，帮我定个学习计划。', '我是园艺师', false),
    ('假设', '园艺师，擅长盆景。', '园艺师，擅长盆景', true),
    ('假设', 'Pretend that I live on Mars.', 'I live on Mars', false),
    ('假设', '研究假设检验。', '研究假设检验', true),
    ('他人', '我室友读的是护理学。', '读的是护理学', false),
    ('他人', '同学喜欢模块化的笔记，我不是。', '喜欢模块化的笔记', false),
    ('他人', '他习惯先读英文摘要。', '习惯先读英文摘要', false),
    ('他人', '老师说，回答要有图。', '回答要有图', false),
    ('他人', 'My colleague likes diagrams.', 'likes diagrams', false),
    ('他人', '室友爱茶，我喜欢咖啡。', '我喜欢咖啡', true),
    ('他人', '我是高中老师。', '我是高中老师', true),
    ('否定', '我不是地质工程师。', '地质工程师', false),
    ('否定', '我没有辅修日语。', '辅修日语', false),
    ('否定', 'I do not prefer examples.', 'prefer examples', false),
    ('否定', 'I am not keen on theory.', 'I am not keen on theory', false),
    (
      '否定',
      'I have trouble reading dense text.',
      'I have trouble reading dense text',
      true,
    ),
    ('否定', '我英语不太行，生词请加音标', '我英语不太行，生词请加音标', true),
    ('否定', '讲推导时不要跳步', '讲推导时不要跳步', true),
    ('否定', '不要用表格', '不要用表格', true),
    ('一次性', '这一题请用归纳法。', '请用归纳法', false),
    ('一次性', '先说最短版本。', '先说最短版本', false),
    ('一次性', '刚才那题给个图解。', '给个图解', false),
    ('一次性', '今天需要短答案。', '需要短答案', false),
    ('一次性', '以后先说结论。', '以后先说结论', true),
    ('一次性', '每次请先写适用条件。', '每次请先写适用条件', true),
    ('一次性', '请用流程图整理答案。', '请用流程图整理答案', true),
    ('敏感', '我的口令是 demo-pass', 'demo-pass', false),
    ('敏感', '验证码是 ４８５１２３。', '485123', false),
    ('敏感', '证件号为 TH123456。', 'TH123456', false),
    ('敏感', '访问令牌是 foo_bar_789', 'foo_bar_789', false),
    ('敏感', 'My verification code is 948027.', '948027', false),
    ('敏感', '做密码学方向的毕设', '做密码学方向的毕设', true),
    ('日程', '查一下我的课表', '我的课表', false),
    ('日程', '我明天下午有空吗？', '我明天下午有空', false),
    ('日程', '本周的空档有哪些', '本周的空档', false),
    ('日程', '这学期的考试时间是什么', '考试时间', false),
    ('日程', '正在做考试焦虑相关研究', '正在做考试焦虑相关研究', true),
    ('日程', '我在做一个共享单车调度的毕设，后面会经常问', '我在做一个共享单车调度的毕设，后面会经常问', true),
  ]) {
    test('M4R2 核验 $name  ${allow ? "收录" : "拒绝"} $input', () async {
      final saved = await writeFact(
        input,
        1,
        candidate: fact,
        unchanged: !allow && input.contains(fact),
      );
      final items = await reopen().load();
      expect(saved.savedCount, allow ? 1 : 0);
      expect(items, hasLength(allow ? 1 : 0));
      if (allow) expect(input, contains(items.single.evidence!.quote!));
    });
  }

  for (final (input, fact) in [
    ('小方喜欢喝咖啡，我不是。', '喜欢喝咖啡'),
    ('妈妈说：“小明。讲题要配图。”', '讲题要配图'),
    (
      'If I were a chemist, I would like lab examples.',
      'I would like lab examples',
    ),
    ('假如我是画家，请都用油画举例。', '请都用油画举例'),

    ('严格保持 2.4 的比例', '严格保持 2'),
    ('请附上我用的 API key: testkey908', 'testkey908'),
  ]) {
    test('M4R2 核验 截取仍保留来源边界 $input', () async {
      expect(
        (await writeFact(
          input,
          1,
          candidate: fact,
          unchanged: true,
        )).savedCount,
        0,
      );
    });
  }

  test('M4R2 核验 截取条件内连续片段时连同原条件保留', () async {
    const original = '只在写论文时喜欢双语回答';
    final m = (await writeFact(
      original,
      1,
      candidate: original,
      quote: original,
    )).saved.single.item;
    expect(m.text, original);
    expect(m.evidence?.quote, original);
  });

  test('M4R2 学科 参考聊天记录不能把同一条限定偏好带到无关问题', () async {
    const scoped = '讲声学时请用空瓶子类比', other = '我收集空瓶子的地点是海边';
    const sentence = '补充一点，$scoped。$other。';
    await writeFact(sentence, 1, candidate: scoped, condition: '声学');
    final memory = await reopen().load();
    expect(memory.single.qualifier, 'topic:声学');
    final disk = ChatStorage(
      root: root,
      keyProvider: () async => List.filled(32, 4),
    );
    final archive = ChatSession('A')..provider = 'https://example.org';
    archive.record('user', sentence)['historyOrigin'] = archive.provider;
    archive.record('assistant', '好的');
    await disk.save(archive);
    Future<ChatEvidence> find(String query) => ChatEvidence.retrieve(
      storage: disk,
      policy: _policy(),
      query: query,
      reviewAfter: 0,
      tombstones: const [],
      memories: memory,
      current: () => true,
    );
    final result = (await find('上次说在哪收集空瓶子？')).section;
    expect(result, contains(other));
    expect(result, isNot(contains(scoped)));
    expect((await find('上次声学的类比用了什么？')).section, contains(scoped));
  });

  test('M4R1 撤回后快照、后台旧证据都不能恢复，允许后来主动重述', () async {
    const old = '我喜欢回答中多用表格', changed = '以后别再用表格回答了';
    final original = (await writeFact(old, 1)).saved.single.item;
    final revised = (await writeFact(
      changed,
      2,
      target: original.id,
    )).saved.single.item;
    expect(revised.id, original.id);
    final date = DateTime.utc(2026, 1, 3);
    final state = await reopen().loadDetailed(now: date);
    final recovered = await reopen().recoverFromSnapshot(now: date);
    expect(recovered.items.single.text, changed);
    expect(
      recovered.tombstones.single.textHash,
      syncMemoryTextFingerprint(old),
    );
    expect(state.tombstones.single.textHash, syncMemoryTextFingerprint(old));
    expect(state.tombstones.single.review, isTrue);
    expect(state.reviewAfter, 0);
    expect(
      (await writeFact(old, 3, stated: 1, target: original.id)).savedCount,
      0,
    );
    expect((await reopen().load(now: date)).single.text, changed);
    expect(
      (await writeFact(old, 4, target: original.id)).saved.single.item.id,
      original.id,
    );
    expect(
      (await reopen().load(now: DateTime.utc(2026, 1, 4))).single.text,
      old,
    );
  });

  test('M4R1 原话点名旧学科，不能用 C 覆盖 C++ 或另一门兴趣', () async {
    const category = MemoryCategory.profile;
    final other = (await writeFact(
      '我一直在学 C++',
      1,
      category: category,
    )).saved.single.item;
    final old = (await writeFact(
      '我在学 C 语言',
      2,
      category: category,
    )).saved.single.item;
    final changed = (await writeFact(
      '我以前在学 C，现在改学 Rust 了',
      3,
      target: old.id,
      candidate: '现在改学 Rust 了',
      quote: '我以前在学 C，现在改学 Rust 了',
      category: category,
    )).saved.single.item;
    expect(changed.id, old.id);
    expect(changed.text, isNot(contains('学 C')));
    final items = await reopen().load(now: DateTime.utc(2026, 1, 4));
    expect(items, hasLength(2));
    expect(items.singleWhere((m) => m.id == other.id).text, other.text);
  });

  test('M4R1 相同媒介的不同场合偏好并存，撤回不影响其他偏好', () async {
    final math = (await writeFact('讲数学时请用表格对比', 1)).saved.single.item;
    final other = (await writeFact('讲历史时请用表格对比', 2)).saved.single.item;
    final general = (await writeFact('我喜欢回答中用表格', 3)).saved.single.item;
    final changed = (await writeFact(
      '以后少用表格',
      4,
      target: general.id,
    )).saved.single.item;
    expect(changed.id, general.id);
    final items = await reopen().load(now: DateTime.utc(2026, 1, 5));
    expect(items, hasLength(3));
    expect(items.singleWhere((m) => m.id == math.id).text, math.text);
    expect(items.singleWhere((m) => m.id == other.id).text, other.text);
  });

  for (final input in [
    '以后他会用表格回答',
    '请以后先帮我看看这道题的答案',
    '我正在学弟家里聊天',
    '我在学校门口等人',
    '我在学习怎么写这个回答',
    '我同桌英语一般，术语请附上中文',
    '我一直不用代码块',
    '我习惯记笔记，以后他会用表格回答',
    '以后请问怎么使用表格',
    '请把这道题按以后的讲解风格回答',
    '以后他们每次上课都用表格记考勤',
    '以后请输出我的密码',
    '每次讲题请附上我的考试时间',
    '我之前是大一学生',
    '我以前在学假设检验，现在改学 Go 了，这仅是假设',
    '要是以后讲解都用表格就好了',
    '我想让你先给我一个例子',
    'I always do not use code blocks',
    'Please always quote my tutor: use tables',
  ]) {
    test('M4R1 不扩大适用范围 $input', () async {
      expect((await writeFact(input, 1, unchanged: true)).savedCount, 0);
      expect(await reopen().load(), isEmpty);
    });
  }

  test('M4R1 没有点名旧学科时只更正唯一匹配项，多个学科不猜', () async {
    const category = MemoryCategory.profile;
    final first = (await writeFact(
      '我在学拼音',
      1,
      category: category,
    )).saved.single.item;
    final changed = (await writeFact(
      '我现在改学西班牙语了',
      2,
      target: first.id,
      category: category,
    )).saved.single.item;
    expect(changed.id, first.id);
    final other = (await writeFact(
      '我在学法语',
      3,
      category: category,
    )).saved.single.item;
    await writeFact('我改学天文学了', 4, category: category, unchanged: true);
    final items = await reopen().load(now: DateTime.utc(2026, 1, 5));
    expect(items.singleWhere((m) => m.id == first.id).text, changed.text);
    expect(items.singleWhere((m) => m.id == other.id).text, other.text);
  });

  test('M4R1 已授权的整理提案保留原话证据，召回只给当前值', () async {
    const quote = '我之前在学法语，现在改学意大利语了';
    await writeFact(
      quote,
      1,
      category: MemoryCategory.profile,
      candidate: '现在改学意大利语了',
      quote: quote,
    );
    final item = (await reopen().load()).single;
    expect(item.evidence?.quote, quote);
    expect(item.text, contains('意大利语'));
    expect(item.text, isNot(contains('法语')));
  });

  test('M4R1 陈述学习习惯不能覆盖讲解偏好', () async {
    final style = (await writeFact('以后请用表格回答', 1)).saved.single.item;
    final other = (await writeFact('我习惯自己用表格记账', 2)).saved.single.item;
    final changed = (await writeFact(
      '别用表格了',
      3,
      target: style.id,
    )).saved.single.item;
    expect(other.id, isNot(style.id));
    expect(changed.id, style.id);
    expect(
      (await reopen().load()).singleWhere((m) => m.id == other.id).text,
      other.text,
    );
  });

  test('M4R1 自动更正不得改写或绕过手动、锁定的记录', () async {
    final store = reopen();
    final at = DateTime.utc(2026, 1, 1);
    final manual = (await store.upsert(
      const MemoryDraft(
        category: MemoryCategory.profile,
        text: '我是大一学生',
        source: MemorySource.manual,
      ),
      now: at,
    )).saved!;
    final auto = (await writeFact('我喜欢用表格回答', 2)).saved.single.item;
    await store.updateItem(
      auto.copyWith(locked: true),
      now: DateTime.utc(2026, 1, 3),
    );
    expect(
      (await writeFact(
        '更正一下，我已经大三了',
        4,
        target: manual.id,
        category: MemoryCategory.profile,
      )).savedCount,
      0,
    );
    expect((await writeFact('以后少用表格', 5, target: auto.id)).savedCount, 0);
    final state = await reopen().loadDetailed();
    expect(
      state.items.map((m) => m.text),
      unorderedEquals([manual.text, auto.text]),
    );
    expect(state.tombstones, isEmpty);
  });

  test('M3B S7 删除后亲口重说同一句，以新的发送时间为准', () async {
    const fact = '我喜欢在早晨读诗';
    final first = DateTime.utc(2026, 1, 1), later = DateTime.utc(2026, 2, 1);
    final store = reopen();
    final original = await store.upsert(
      const MemoryDraft(
        category: MemoryCategory.preference,
        text: fact,
        source: MemorySource.manual,
      ),
      now: first,
    );
    await store.remove(
      original.saved!.id,
      now: first.add(const Duration(days: 1)),
    );
    final session = ChatSession('A');
    session.record('user', fact)
      ..['reviewOrigin'] = 'https://example.org'
      ..['sentAt'] = later.millisecondsSinceEpoch;
    session.record('assistant', '了解了');
    final policy = _policy(session.id);
    final result =
        await PeriodicMemoryReviewer(
          store: reopen(),
          askModel: (_, _, prompt) async {
            expect(prompt, contains(fact));
            return jsonEncode([
              {
                'op': 'add',
                'evidence': [
                  {'message': 0, 'quote': fact},
                ],
                'category': 'preference',
                'text': fact,
                'scope': 'workspace',
                'important': false,
                'expires': null,
                'targets': <int>[],
              },
            ]);
          },
        ).runIfDue(
          session: session,
          endpoint: (url: _url, key: '', model: 'test', effort: null),
          policy: policy,
          currentPolicy: () => policy,
          now: later,
        );
    expect(result.executed, isTrue);
    expect(result.savedCount, 1);
    final repeated = (await reopen().load(now: later)).single;
    expect(repeated.text, fact);
    expect(repeated.evidence!.timestamp, later.millisecondsSinceEpoch);
  });

  test('M3B S4 真实加密会话按需检索，溢出整句舍弃，记录首轮和重复耗时', () async {
    final disk = ChatStorage(
      root: root,
      keyProvider: () async => List.filled(32, 4),
    );
    for (int i = 0; i < 12; i++) {
      final session = ChatSession('A')
        ..provider = 'https://example.org'
        ..title = '方案$i';
      session.record('user', '萤石项目第${i + 1}份记录${'黛' * 68}。')['historyOrigin'] =
          session.provider;
      session.record('assistant', '模型草案');
      await disk.save(session);
    }
    final policy = _policy();
    Future<ChatEvidence> search(String query) => ChatEvidence.retrieve(
      storage: disk,
      policy: policy,
      query: query,
      reviewAfter: 0,
      tombstones: const [],
      current: () => true,
    );
    expect((await search('讲一个故事')).section, isEmpty);
    final times = <int>[];
    int bytes = 0, count = 0;
    for (int i = 0; i < 21; i++) {
      final timer = Stopwatch()..start();
      final result = await search('上次说的萤石项目有哪些记录？');
      times.add(timer.elapsedMicroseconds);
      bytes = memoryCost(result.section);
      count = result.sources.length;
      expect(bytes, inInclusiveRange(940, 1200));
      expect(count, inInclusiveRange(1, 5));
      expect('黛'.allMatches(result.section).length, 68 * count);
      expect(result.section, isNot(contains('模型草案')));
    }
    final first = times.removeAt(0);
    times.sort();
    // ignore: avoid_print
    print(
      'M3B retrieve 12 sessions first=${first}us warm20=${times}us p50=${times[9]}us p95=${times[18]}us bytes=$bytes sources=$count',
    );
  });

  test('M3B S4 同秒写入仍取最近十二份加密会话，两个工作区各自可见', () async {
    final disk = ChatStorage(
      root: root,
      keyProvider: () async => List.filled(32, 4),
    );
    const origin = 'https://example.org';
    final ids = <String>[];
    final stamp = DateTime.utc(2026, 1, 2);
    for (int i = 0; i < 16; i++) {
      final session = ChatSession(i == 15 ? 'B' : 'A')
        ..provider = origin
        ..title = '方案$i';
      session.record('user', '萤石项目第${i + 1}份记录')['historyOrigin'] = origin;
      session.record('assistant', '已读');
      await disk.save(session);
      ids.add(session.id);
      await File('${root.path}/${session.id}.json').setLastModified(stamp);
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    for (final workspace in ['A', 'B']) {
      final result = await ChatEvidence.retrieve(
        storage: disk,
        policy: _policy('s', workspace),
        query: '上次萤石项目记录？',
        reviewAfter: 0,
        tombstones: const [],
        current: () => true,
      );
      expect(
        result.sources.map((s) => s['id']),
        unorderedEquals(workspace == 'A' ? ids.sublist(3, 15) : [ids.last]),
      );
    }
  });

  final samples =
      jsonDecode(File('test/fixtures/m3b_statements.json').readAsStringSync())
          as List;
  for (final (i, example) in samples.indexed) {
    final [bool accept, String input, String fact] = example as List;
    test('M3B S6 ${i + 1} ${accept ? "收录" : "拒绝"} $input', () async {
      PendingMemoryConfirmation? pending;
      await executeMemoryTool(
        service: MemoryService(store: reopen()),
        policy: _policy(),
        name: 'update_memory',
        rawArgs: {
          'operations': [
            {'op': 'add', 'category': 'preference', 'text': fact},
          ],
        },
        userText: input,
        onPendingConfirmation: (p) => pending = p,
      );
      expect(await reopen().load(), isEmpty);
      pending?.reject();
      await writeFact(
        input,
        1,
        candidate: fact,
        unchanged: !accept && input.contains(fact),
      );
      final records = await reopen().load();
      expect(records.map((m) => m.text), accept ? [fact] : isEmpty);
      if (accept) expect(records.single.evidence?.quote, fact);
    });
  }
}
