import 'dart:convert';
import 'dart:io';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/accent.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/ai_import.dart';
import 'package:guga_schedule/ai_settings.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/assistant.dart';
import 'package:guga_schedule/features/ai/host_message.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/skill_detail_page.dart';
import 'package:guga_schedule/features/ai/skill_manager.dart';
import 'package:guga_schedule/features/ai/skills.dart';
import 'package:guga_schedule/features/ai/tools.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';
import 'package:guga_schedule/ios.dart';

class _LocalHttp extends HttpOverrides {}

class _MemoryChat extends ChatStorage {
  final Map<String, dynamic> storedPrefs = {};
  final List<ChatSession> sessions = [];
  @override
  Future<void> save(ChatSession s, {bool delete = false}) async {}
  @override
  Future<List<ChatSession>> list(String? term) async => [
    for (final s in sessions)
      if (term == null || s.term == term) s,
  ];
  @override
  Future<Data> prefs() async => Map<String, dynamic>.from(storedPrefs);
  @override
  Future<void> savePrefs(Data value) async {
    storedPrefs
      ..clear()
      ..addAll(value);
  }
}

class _MemoryStore extends WorkspaceStore {
  _MemoryStore() : super(File('unused')) {
    book = Workbook.initial();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final term = LocalTerm.create('测试')..start = DateTime(2026, 12, 14);

  test('已有接口可继续使用，缺失配置不会把密钥发往默认地址', () async {
    FlutterSecureStorage.setMockInitialValues({'ai.key': 'old'});
    expect((await AiProfiles.load()).endpoint, isNull);
    FlutterSecureStorage.setMockInitialValues({
      'ai.key': 'old',
      'ai.url': 'https://test.example/v1',
      'ai.model': 'custom',
    });
    final profiles = await AiProfiles.load();
    expect(profiles.endpoint?.model, 'custom');
    profiles.active['url'] = 'http://test.example';
    expect(profiles.endpoint, isNull);
    profiles.active.remove('url');
    expect(profiles.endpoint, isNull);
  });

  test('8 个内置技能元数据完整且路由规则覆盖典型输入', () {
    expect(AiSkill.values.length, 8);
    final cases = <String, AiSkill>{
      '你好，介绍一下你自己': AiSkill.free,
      '帮我识别这张课表截图': AiSkill.scan,
      '明天的高数停课了': AiSkill.adjust,
      '周三的英语换教室到三教201': AiSkill.adjust,
      '今天有什么课': AiSkill.agenda,
      '明天上午安排是什么': AiSkill.agenda,
      '下周哪天有空': AiSkill.freeTime,
      '近期考试时间': AiSkill.exams,
      '把高数考试改到下周五': AiSkill.exams,
      '帮我安排期末复习计划': AiSkill.study,
      '统计一下这学期各门课的课时': AiSkill.stats,
      '帮我看看总课时统计': AiSkill.stats,
    };
    for (final MapEntry(key: input, value: expected) in cases.entries) {
      expect(AiSkill.route(input), expected, reason: input);
    }
    expect(AiSkill.fromMessage('今天有什么课\n[通知.txt]调课'), AiSkill.agenda);
    expect(AiSkill.route('/自由对话 调课'), AiSkill.free);
    expect(AiSkill.route('帮我导入考试', image: true), AiSkill.scan);
    expect(AiSkill.route('识别期末考试安排', image: true), AiSkill.scan);
    expect(
      AiSkill.fromMessage([
        {'type': 'image_url'},
      ]),
      AiSkill.scan,
    );
    for (final skill in AiSkill.values) {
      expect(skill.title, isNotEmpty);
      expect(skill.summary, isNotEmpty);
      expect(skill.maxSteps, skill == AiSkill.study ? 6 : 5);
      expect(skill.readOnly, !skill.needsConfirm);
      expect(AiSkill.byName(skill.name), skill);
      expect(AiSkill.route('/${skill.title} 明天'), skill);
      if (skill.example.isNotEmpty) {
        expect(AiSkill.route(skill.example), skill);
      }
      expect(
        toolsFor(skill).map((t) => t['function']['name']),
        unorderedEquals(skill.allowed),
      );
      final prompt = agentPrompt(term, false, skill);
      for (final name in toolNames.keys) {
        expect(prompt.contains(name), skill.allowed.contains(name));
      }
    }
  });

  test('禁用的技能自动回退到自由对话，兜底技能不可禁用', () {
    final parsed = AiSkill.parseDisabled(['free', 'stats', 'unknown', 123]);
    expect(parsed, {AiSkill.stats});
    expect(AiSkill.route('统计这学期课时', disabled: parsed), AiSkill.free);
    expect(
      AiSkill.fromMessage('明天有空吗', disabled: {AiSkill.freeTime}),
      AiSkill.free,
    );
    expect(
      AiSkill.fromMessage(
        [
          {'type': 'image_url'},
        ],
        disabled: {AiSkill.scan},
      ),
      AiSkill.free,
    );
    expect(AiSkill.route('明天停课', disabled: {AiSkill.stats}), AiSkill.adjust);
  });

  test('权限校验：只读技能与跨类技能拒绝越权提案', () {
    final sample = LocalTerm.create('权限测试')..start = DateTime(2026, 12, 14);
    parseAiReply(
      '{"courses":[{"name":"高数","date":"2026-12-14","start_section":1,"end_section":2}]}',
      sample,
    ).single.applyTo(sample);
    sample.saveExam(
      LocalExam(
        id: 'ex1',
        name: '高数',
        date: '2026-12-20',
        start: '09:00',
        end: '11:00',
      ),
    );
    final addCourse = parseAiReply(
      '{"courses":[{"name":"线代","date":"2026-12-15","start_section":1,"end_section":2}]}',
      sample,
    ).single;
    final adjustCourse = parseAiReply(
      '{"courses":[{"op":"cancel","name":"高数","date":"2026-12-14","start_section":1}]}',
      sample,
    ).single;
    final addExam = parseAiReply(
      '{"exams":[{"name":"英语","date":"2026-12-21","start":"09:00"}]}',
      sample,
    ).single;
    final deleteExam = parseAiReply(
      '{"exams":[{"op":"delete","id":"ex1","name":"高数"}]}',
      sample,
    ).single;

    for (final ro in [
      AiSkill.agenda,
      AiSkill.freeTime,
      AiSkill.study,
      AiSkill.stats,
    ]) {
      expect(ro.readOnly, isTrue);
      for (final c in [addCourse, adjustCourse, addExam, deleteExam]) {
        expect(ro.permits(c), isFalse, reason: '${ro.name} 不应允许变更');
      }
    }
    expect(AiSkill.scan.permits(addCourse), isTrue);
    expect(AiSkill.scan.permits(addExam), isTrue);
    expect(AiSkill.scan.permits(adjustCourse), isFalse);
    expect(AiSkill.scan.permits(deleteExam), isFalse);

    expect(AiSkill.adjust.permits(adjustCourse), isTrue);
    expect(AiSkill.adjust.permits(addCourse), isFalse);
    expect(AiSkill.adjust.permits(addExam), isFalse);

    expect(AiSkill.exams.permits(addExam), isTrue);
    expect(AiSkill.exams.permits(deleteExam), isTrue);
    expect(AiSkill.exams.permits(addCourse), isFalse);
    expect(AiSkill.exams.permits(adjustCourse), isFalse);
  });

  test('错误的日期、参数、未知工具和未授权工具均不算成功查询', () {
    final log = <String>[];
    for (final arg in [
      '{',
      '[]',
      'null',
      '{"from":"2026-02-30"}',
      '{"to":1}',
      '{"from":"2026-01-01","to":"2026-02-01"}',
      '{"unexpected":true}',
    ]) {
      expect(
        jsonDecode(
          executeQuery(term, AiSkill.exams, 'get_exams', arg, log.add),
        ),
        contains('error'),
      );
    }
    expect(
      jsonDecode(
        executeQuery(term, AiSkill.freeTime, 'get_exams', {}, log.add),
      ),
      containsPair('error', '当前技能不允许该查询'),
    );
    expect(
      jsonDecode(
        executeQuery(term, AiSkill.free, 'delete_everything', {}, log.add),
      ),
      containsPair('error', '未知工具'),
    );
    expect(log, isEmpty);
    expect(executeQuery(term, AiSkill.exams, 'get_exams', '', log.add), '[]');
    expect(log, ['查询考试']);
  });

  test('原生调用参数错误可重试一次修正，连续错误提示用户，只读任务拒绝后续变动', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final client = HttpOverrides.runWithHttpOverrides(
      HttpClient.new,
      _LocalHttp(),
    );
    addTearDown(() async {
      client.close(force: true);
      await server.close(force: true);
    });
    final requests = <Data>[];
    var mode = 'recover';
    server.listen((req) async {
      requests.add(jsonDecode(await utf8.decoder.bind(req).join()));
      final n = requests.length;
      final Object message;
      if (mode == 'persistent_error') {
        message = {
          'tool_calls': [
            {
              'id': 'bad$n',
              'function': {'name': 'unknown_tool', 'arguments': '{'},
            },
          ],
        };
      } else {
        message = n <= 2
            ? {
                'tool_calls': [
                  {
                    'id': 'call$n',
                    'function': {
                      'name': 'get_exams',
                      'arguments': n == 1 ? '{' : {},
                    },
                  },
                ],
              }
            : {
                'content': n == 3
                    ? '没有考试'
                    : '{"courses":[{"name":"A","weekday":1,"start_section":1,"end_section":2,"weeks":[9]}]}',
              };
      }
      req.response.write(
        jsonEncode({
          'choices': [
            {'message': message},
          ],
        }),
      );
      await req.response.close();
    });

    final log = <String>[];
    final skills = <AiSkill>[];
    var text = '';
    Future<void> send([AiSkill? skill, String content = '/查询日程 今天']) =>
        runAgent(
          client,
          (
            url: 'http://127.0.0.1:${server.port}',
            key: 'local',
            model: 'local',
            effort: null,
          ),
          term,
          [
            {'role': 'user', 'content': content},
          ],
          selectedSkill: skill,
          onSkill: skills.add,
          update: (v) => text = v.text,
          onTool: log.add,
          budget: 32000,
        );

    await send();
    expect(skills.last, AiSkill.agenda);
    expect(requests[1]['messages'].last['content'], contains('error'));
    final last = requests[2]['messages'] as List;
    expect(last.last['role'], 'user');
    expect(last.last['content'], startsWith('$hostMarker\n现在只交付最终回答'));
    expect(last[last.length - 2], {
      'role': 'tool',
      'tool_call_id': 'call2',
      'content': '[]',
    });
    expect(text, '没有考试');
    expect(log, ['查询考试']);

    // 只读技能（含 stats）拒绝修改提案
    await expectLater(send(), throwsA(isA<AiEndpointException>()));
    await expectLater(send(AiSkill.stats), throwsA(isA<AiEndpointException>()));
    for (final skill in [AiSkill.adjust, AiSkill.exams]) {
      await expectLater(send(skill), throwsA(isA<AiEndpointException>()));
    }
    await send(AiSkill.scan);
    expect(text, contains('"courses"'));
    expect(term.blocks, isEmpty, reason: '允许的提案仍须用户确认');

    // 工具参数持续异常：重试一次仍失败就撤下工具要一次最终回答，
    // 收尾轮还要调用工具才中止并提示用户，不再多发请求。
    requests.clear();
    mode = 'persistent_error';
    await expectLater(
      send(),
      throwsA(
        isA<AiEndpointException>().having(
          (e) => '$e',
          'message',
          contains('连续失败'),
        ),
      ),
    );
    expect(requests.length, 3);
    expect(requests[1]['tools'], isNotEmpty);
    expect(requests.last.containsKey('tools'), isFalse);
  });

  Future<void> pumpSkills(
    WidgetTester tester, {
    required ValueChanged<Set<AiSkill>> onChanged,
    ValueChanged<String>? onTry,
    Brightness brightness = Brightness.light,
  }) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: brightness),
        home: SkillManagerPage(
          disabled: const {},
          onChanged: onChanged,
          onTry: onTry,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder chip(String name) => find.byKey(ValueKey('skill-filter-$name'));
  Finder chipText(String name, String text) =>
      find.descendant(of: chip(name), matching: find.text(text));

  testWidgets('技能列表：分组、启停与详情同步', (tester) async {
    Set<AiSkill> disabled = const {};
    String? tried;
    await pumpSkills(
      tester,
      onChanged: (next) => disabled = next,
      onTry: (text) => tried = text,
    );

    expect(find.text('8 个已开启 · 咕嘎会按你的问题自动挑选'), findsOneWidget);
    for (final g in ['默认', '课表', '时间', '考试与统计']) {
      expect(find.text(g), findsOneWidget);
    }
    expect(find.text('兜底'), findsOneWidget);
    expect(find.text('课时统计'), findsOneWidget);
    // 列表页不再列出工具清单，自由对话没有开关
    expect(find.textContaining('内置 ·'), findsNothing);
    expect(find.byKey(const ValueKey('skill-switch-free')), findsNothing);

    // 关闭「课时统计」：计数和说明同步
    final statsSwitch = find.byKey(const ValueKey('skill-switch-stats'));
    await tester.ensureVisible(statsSwitch);
    await tester.tap(statsSwitch);
    await tester.pumpAndSettle();
    expect(disabled, {AiSkill.stats});
    expect(find.text('7 个已开启 · 咕嘎会按你的问题自动挑选'), findsOneWidget);
    expect(chipText('off', '1'), findsOneWidget);

    // 进详情页：开关是关的；打开后返回，列表同步
    await tester.tap(find.text('课时统计'));
    await tester.pumpAndSettle();
    expect(find.text('内置技能 · 1 个工具'), findsOneWidget);
    expect(find.text('get_statistics'), findsOneWidget);
    expect(find.textContaining('关掉后咕嘎不再自动挑选或点名使用它'), findsOneWidget);
    // 说明指向真正管读写的能力权限
    expect(find.textContaining('AI 设置 → 能力权限'), findsOneWidget);
    final detailSwitch = find.byKey(
      const ValueKey('skill-detail-switch-stats'),
    );
    expect(tester.widget<IosSwitch>(detailSwitch).value, isFalse);
    await tester.tap(detailSwitch);
    await tester.pumpAndSettle();
    expect(disabled, isEmpty);
    expect(tester.widget<IosSwitch>(detailSwitch).value, isTrue);

    // 示例问题交给 onTry，不自动发送
    await tester.tap(find.text('“这学期每门课一共多少课时？”'));
    expect(tried, '这学期每门课一共多少课时？');
    await tester.tap(find.text('在对话中试用'));
    expect(tried, '这学期每门课一共多少课时？');

    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('8 个已开启 · 咕嘎会按你的问题自动挑选'), findsOneWidget);
    expect(
      tester
          .widget<IosSwitch>(find.byKey(const ValueKey('skill-switch-stats')))
          .value,
      isTrue,
    );

    // 自由对话详情：始终开启，没有开关
    await tester.tap(find.text('自由对话'));
    await tester.pumpAndSettle();
    expect(find.text('始终开启'), findsOneWidget);
    expect(find.byType(IosSwitch), findsNothing);
    expect(find.text('自由对话负责兜底，不能关闭。'), findsOneWidget);
  });

  testWidgets('技能列表：筛选胶囊与搜索', (tester) async {
    Set<AiSkill> disabled = const {};
    await pumpSkills(
      tester,
      onChanged: (next) => disabled = next,
      brightness: Brightness.dark,
    );
    expect(chipText('all', '8'), findsOneWidget);
    expect(chipText('readOnly', '4'), findsOneWidget);
    expect(chipText('confirm', '4'), findsOneWidget);
    expect(chipText('off', '0'), findsOneWidget);

    // 只读：自由对话（需确认）和「课表」里的识别、调课隐藏
    await tester.tap(chip('readOnly'));
    await tester.pumpAndSettle();
    for (final t in ['查询日程', '查找空闲', '复习规划', '课时统计']) {
      expect(find.text(t), findsOneWidget);
    }
    for (final t in ['自由对话', '识别课表', '处理调课', '考试助手', '默认']) {
      expect(find.text(t), findsNothing);
    }

    // 需确认：「时间」整组隐藏
    await tester.tap(chip('confirm'));
    await tester.pumpAndSettle();
    for (final t in ['自由对话', '识别课表', '处理调课', '考试助手']) {
      expect(find.text(t), findsOneWidget);
    }
    expect(find.text('时间'), findsNothing);
    expect(find.text('查找空闲'), findsNothing);

    // 已关闭：没有关闭的技能时显示空状态
    await tester.tap(chip('off'));
    await tester.pumpAndSettle();
    expect(find.text('没有找到相关技能'), findsOneWidget);

    // 关掉一个后，已关闭里只剩它
    await tester.tap(chip('all'));
    await tester.pumpAndSettle();
    final scanSwitch = find.byKey(const ValueKey('skill-switch-scan'));
    await tester.tap(scanSwitch);
    await tester.pumpAndSettle();
    expect(disabled, {AiSkill.scan});
    await tester.tap(chip('off'));
    await tester.pumpAndSettle();
    expect(find.text('识别课表'), findsOneWidget);
    expect(find.text('课表'), findsOneWidget);
    expect(find.text('查询日程'), findsNothing);
    expect(find.text('没有找到相关技能'), findsNothing);

    // 搜索「空闲」：命中技能名、简介和工具名
    await tester.tap(chip('all'));
    await tester.enterText(find.byType(CupertinoSearchTextField), '空闲');
    await tester.pumpAndSettle();
    expect(find.text('查找空闲'), findsOneWidget);
    expect(find.text('复习规划'), findsOneWidget);
    expect(find.text('自由对话'), findsOneWidget);
    expect(find.text('查询日程'), findsNothing);
    expect(find.text('考试与统计'), findsNothing);

    // 搜索「冲突」：带「检查日程冲突」工具的技能
    await tester.enterText(find.byType(CupertinoSearchTextField), '冲突');
    await tester.pumpAndSettle();
    for (final t in ['处理调课', '识别课表', '考试助手', '复习规划']) {
      expect(find.text(t), findsOneWidget);
    }
    expect(find.text('查找空闲'), findsNothing);
    expect(find.text('课时统计'), findsNothing);

    // 全空：空状态，点「显示全部」恢复
    await tester.enterText(find.byType(CupertinoSearchTextField), '天气预报');
    await tester.pumpAndSettle();
    expect(find.text('没有找到相关技能'), findsOneWidget);
    expect(find.text('课表'), findsNothing);
    await tester.tap(find.text('显示全部'));
    await tester.pumpAndSettle();
    expect(find.text('查询日程'), findsOneWidget);
  });

  testWidgets('技能列表与详情在三种主色和深浅色下均正常渲染且命中区不小于 44', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    for (final accent in GugaAccent.values) {
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('${accent.name}-${brightness.name}'),
            theme: accent.theme(brightness),
            home: SkillManagerPage(
              disabled: const {},
              onChanged: (_) {},
              onTry: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 一屏可见搜索、筛选胶囊、自由对话卡片和「课表」分组
        expect(find.byType(CupertinoSearchTextField), findsOneWidget);
        expect(find.byKey(const ValueKey('skill-filter-all')), findsOneWidget);
        expect(find.text('自由对话'), findsOneWidget);
        expect(find.text('课表'), findsOneWidget);

        // 搜索框与筛选胶囊点击区高度均不小于 44
        expect(
          tester.getSize(find.byType(CupertinoSearchTextField)).height,
          greaterThanOrEqualTo(44),
        );
        expect(
          tester.getSize(find.byKey(const ValueKey('skill-filter-all'))).height,
          greaterThanOrEqualTo(44),
        );

        // 进详情页也无渲染异常
        await tester.tap(find.text('识别课表'));
        await tester.pumpAndSettle();
        expect(find.text('在对话中试用'), findsOneWidget);
        expect(
          tester.getSize(find.text('在对话中试用').hitTestable()).height,
          greaterThan(0),
        );
      }
    }
  });

  testWidgets('技能列表与详情在 320 宽、放大字号和深浅色下不溢出、不截断技能名', (tester) async {
    tester.view.physicalSize = const Size(320, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    for (final brightness in Brightness.values) {
      for (final scale in [1.3, 2.0]) {
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('${brightness.name}-$scale'),
            theme: GugaAccent.blue.theme(brightness),
            builder: (c, child) => MediaQuery(
              data: MediaQuery.of(
                c,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: SkillManagerPage(
              disabled: const {AiSkill.stats},
              onChanged: (_) {},
              onTry: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 技能名完整显示；权限标签随字号长高，字不被裁掉
        for (final s in AiSkill.values) {
          final title = tester.renderObject<RenderParagraph>(
            find.text(s.title).first,
          );
          expect(title.didExceedMaxLines, isFalse, reason: s.title);
        }
        final tags = find.byType(SkillTag);
        expect(tags, findsWidgets);
        for (final e in tags.evaluate()) {
          final text = find.descendant(
            of: find.byWidget(e.widget),
            matching: find.byType(RichText),
          );
          final p = tester.renderObject<RenderParagraph>(text);
          final need = p.getMaxIntrinsicHeight(double.infinity);
          expect(p.size.height, greaterThanOrEqualTo(need - .5));
          expect(
            (e.renderObject! as RenderBox).size.height,
            greaterThanOrEqualTo(need),
          );
        }

        for (final s in AiSkill.values) {
          await tester.tap(find.text(s.title).first);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: s.title);
          await tester.tap(find.byTooltip('返回'));
          await tester.pumpAndSettle();
        }
      }
    }
  });

  if (aiBuiltinEnabled) {
    testWidgets('完整版右上角菜单进入技能管理，试用填字不自动发送，回复展开后显示所用技能', (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final chat = _MemoryChat();
      final store = _MemoryStore();
      await tester.pumpWidget(
        MaterialApp(home: AssistantPage(store, storage: chat)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      expect(find.text('技能'), findsOneWidget);
      expect(find.text('8 个'), findsOneWidget);

      await tester.tap(find.text('技能'));
      await tester.pumpAndSettle();
      expect(find.text('8 个已开启 · 咕嘎会按你的问题自动挑选'), findsOneWidget);

      final statsSwitch = find.byKey(const ValueKey('skill-switch-stats'));
      await tester.scrollUntilVisible(
        statsSwitch,
        240,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(statsSwitch);
      await tester.pumpAndSettle();
      expect(chat.storedPrefs['disabled_skills'], ['stats']);

      // 进「课时统计」详情点示例问题：回到对话页并填入文字，不自动发送
      await tester.tap(find.text('课时统计'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('“这学期每门课一共多少课时？”'),
        240,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('“这学期每门课一共多少课时？”'));
      await tester.pumpAndSettle();
      expect(find.text('技能'), findsNothing);
      final inputField = tester.widget<TextField>(find.byType(TextField).first);
      expect(inputField.controller?.text, '这学期每门课一共多少课时？');
      expect(chat.sessions, isEmpty);

      // 旧工具标签降级成动词，技术面板仍显示技能名。
      final saved = ChatSession(store.book.active.id)
        ..title = '空闲查询'
        ..messages = [
          {'role': 'user', 'content': '下周哪天有空'},
          {
            'role': 'assistant',
            'content': '周一下午有空。',
            'skill': 'freeTime',
            'tools': ['✓ 计算空闲时间（08:00–22:00）'],
          },
        ];
      chat.sessions.add(saved);
      await tester.tap(find.byKey(const ValueKey('guga-ai-sidebar')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('空闲查询'));
      await tester.pumpAndSettle();
      expect(find.text('找空闲'), findsOneWidget);
      await tester.tap(find.byTooltip('查看过程'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('详细信息 ›'));
      await tester.pumpAndSettle();
      expect(find.text('技能 · 查找空闲'), findsOneWidget);
    });
  }
}
