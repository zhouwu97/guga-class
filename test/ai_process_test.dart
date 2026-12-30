import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/ai/glass.dart';
import 'package:guga_schedule/features/ai/process_step.dart';
import 'package:guga_schedule/features/ai/run_progress.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/user_message.dart';
import '../tool/lang_capture.dart' show loadFonts, previewTheme;

const _first = '**先看以前聊过的实验，再确认考试时间**\n后续思路';
const _sources = [
  {'title': '高频电子线路复习提纲（第 3–6 章）', 'url': 'https://study.edu.cn/outline'},
  {'title': 'LC 正弦波振荡器的起振条件', 'url': 'https://zhihu.com/answer'},
  {'title': '小信号调谐放大器知识点汇总', 'url': 'https://csdn.net/note'},
  {'title': '高频电路实验手册', 'url': 'https://example.org/manual'},
];
const _reason =
    '这学期 10.5 学分、绩点 3.70。下学期如果\n再修 21 学分，累计要到 3.8，需要下学期\n平均达到 (3.8×31.5 − 3.70×10.5) ÷ 21 ≈ 3.85';
const _failed = ProcessStep(
  'web_search',
  '搜索',
  summary: '沈阳理工大学 2027 寒假 放假',
  status: StepStatus.failed,
  reason: '网络超时',
);
const _live = ValueKey('agent-progress');
const _saved = ValueKey('saved-progress');

const _candidate = {
  'id': 'candidate-a',
  'source': 'history',
  'date': '2025-05-29',
  'title': '林木样本采集',
  'snippet': '不展示候选正文',
};

AgentRunView _lookupView({bool questionOnly = false}) {
  final run = AgentRun('lookup')
    ..start()
    ..beginTool(
      'search_context',
      args: {
        'query': '铁杉样本',
        'sources': ['history'],
      },
    )
    ..toolResult({
      'candidates': [_candidate],
    })
    ..finishTool('查找以前的对话')
    ..beginTool('read_context', args: {'id': _candidate['id'], 'query': '定位用词'})
    ..toolResult({
      'id': _candidate['id'],
      if (questionOnly) 'note': '不展示说明原文',
      'data': {'question': '不展示问题原文', if (!questionOnly) 'answer': '不展示回答原文'},
    })
    ..finishTool('读取以前的对话')
    ..present('你把铁杉样本叫作「苔湾」。')
    ..finish();
  return AgentRunView(
    body: run.view.body,
    metrics: const {'modelRequests': 3, 'elapsedMs': 5600},
    processSteps: ProcessStep.read(run.state.processRecord()),
  );
}

AgentRunView _view(
  String state, {
  String? text,
  bool long = false,
  String body = '',
}) {
  final extra = long ? '这是一条很长的摘要，需要在一行内截断并保留行尾状态。' * 6 : '';
  final running = state == 'running';
  final waiting = state == 'waiting';
  final first = running
      ? '要用到这学期的成绩，先查以前的对话'
      : waiting
      ? '用户说明了过敏原，以后推荐要避开'
      : _first;
  final steps = <ProcessStep>[
    ProcessStep('thinking', '思考', start: 0, end: first.length),
    if (waiting) ...[
      _failed,
      ProcessStep(
        'update_memory',
        '记住',
        summary: '对芒果过敏，推荐零食时避开$extra',
        status: StepStatus.waiting,
      ),
    ] else if (state == 'collapsed') ...[
      ProcessStep(
        'get_schedule',
        '查课表',
        summary: '12月28日–1月3日$extra',
        count: '4 节课',
      ),
      const ProcessStep(
        'find_free_time',
        '找空闲',
        summary: '12月28日–1月3日 · 至少 120 分钟',
        count: '5 段',
      ),
    ] else ...[
      ProcessStep(
        'search_context',
        '查对话',
        summary: running ? '这学期 绩点 学分$extra' : '高频 实验 振荡器$extra',
        count: running ? '1 条' : '2 条',
      ),
      ProcessStep(
        'read_context',
        '读取',
        summary: running ? '12月21日 · 帮我算一下这学期绩点' : '12月18日 · LC 振荡器起振不了',
      ),
      if (running) ...[
        const ProcessStep(
          'calculate',
          '计算',
          summary: '(4×4 + 3.3×3 + 3.7×3.5) ÷ 10.5',
          count: '3.70',
        ),
        ProcessStep(
          'thinking',
          '思考',
          start: first.length + 2,
          status: StepStatus.running,
        ),
      ] else ...[
        const ProcessStep('get_exams', '查考试', summary: '高频电子线路 · 12月22日 12:30'),
        ProcessStep(
          'web_search',
          '搜索',
          summary: '高频电子线路 期末 重点$extra',
          count: '4 个来源',
          refs: const [1, 2, 3, 4],
        ),
        const ProcessStep('figure', '图解', summary: 'LC 谐振选频演示'),
      ],
    ],
  ];
  return AgentRunView(
    body: body,
    thinking: running,
    seconds: waiting ? 3 : 8,
    thinkingMs: state == 'collapsed' ? 4000 : 6000,
    metrics: const {'modelRequests': 3, 'elapsedMs': 14200},
    sources: _sources,
    processSteps: steps,
    reasoning: running ? '$first\n\n${text ?? _reason}' : first,
  );
}

Widget _page(
  AgentRunView v, {
  bool live = false,
  bool interrupted = false,
  bool still = false,
  double scale = 1,
  bool conversation = false,
  Brightness mode = Brightness.light,
  GlobalKey? boundary,
}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: boundary == null ? ThemeData(brightness: mode) : previewTheme(mode),
  home: MediaQuery(
    data: MediaQueryData(
      size: const Size(320, 640),
      disableAnimations: still,
      textScaler: TextScaler.linear(scale),
    ),
    child: Scaffold(
      body: SingleChildScrollView(
        child: RepaintBoundary(
          key: boundary,
          child: Material(
            color: mode == Brightness.dark
                ? const Color(0xff14161a)
                : Colors.white,
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (conversation)
                    const UserMessage(
                      text: '我上次给铁杉样本取了什么名字？',
                      sentAt: null,
                      onEdit: null,
                    ),
                  RunProgress(
                    v,
                    interrupted: interrupted,
                    details: live ? null : (_) => const Text('测试面板内容'),
                  ),
                  if (conversation) Answer(v.body),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

void main() {
  test('校历与课程的查询摘要不会把作息数作一节课', () {
    final step = ProcessStep.tool('get_schedule', {'view': 'calendar'});
    expect(step.summary, '校历与作息');
    expect(
      step.completed([
        {'calendar': '学期与作息'},
      ]).count,
      '已读取',
    );
    expect(
      ProcessStep.tool('get_schedule', {}).completed(['课次']).count,
      '1 节课',
    );
  });

  test('AG-3a 回查来源、敏感查询、有结果、无结果、部分结果及失效', () {
    for (final (sources, verb) in [
      (null, '查对话'),
      (['history'], '查对话'),
      (['figure'], '查对话'),
      (['memory', 'history'], '查对话'),
      (['memory'], '查记忆'),
    ]) {
      final step = ProcessStep.tool('search_context', {
        'query': '  林木 样本 ',
        if (sources != null) 'sources': sources,
      });
      expect(step.verb, verb);
      expect(step.summary, '林木 样本');
      expect(
        step.completed({
          'candidates': [_candidate],
        }).count,
        '1 条',
      );
      expect(step.completed({'candidates': []}).count, '没有找到');
      expect(
        step.completed({
          'candidates': [_candidate],
          'partial': true,
        }).count,
        '1 条 · 部分结果',
      );
      expect(
        step.completed({'candidates': [], 'partial': true}).count,
        '没有找到 · 部分结果',
      );
    }
    expect(ProcessStep.tool('search_context', {}, lookup: '查找记忆').verb, '查记忆');
    final run = AgentRun('error')..start();
    for (final name in ['search_context', 'read_context']) {
      run
        ..beginTool(name, args: {'query': '我的密码是 secret'})
        ..toolResult({'error': '参数无效或资料不可用'})
        ..toolError('rejected')
        ..finishTool();
      expect(run.view.processSteps.last.status, StepStatus.failed);
      expect(run.view.processSteps.last.reason, '资料不可用');
    }
    expect(run.view.processSteps.first.summary, '已隐藏敏感详情');
    run.finish();
  });

  test('AG-3a 读取按本轮编号匹配多次搜索，忽略伪造标题、定位词和其他轮次编号', () {
    final run = AgentRun('same-session')..start();
    for (final candidate in [
      _candidate,
      {..._candidate, 'id': 'b', 'title': '次条'},
    ]) {
      run
        ..beginTool('search_context', args: {'query': '林木'})
        ..toolResult({
          'candidates': [candidate],
        })
        ..finishTool('查找以前的对话');
    }
    void read(AgentRun current, String id, String expected) {
      current.beginTool(
        'read_context',
        args: {
          'id': id,
          'date': '2026-01-01',
          'title': '伪造标题',
          'query': '定位用词',
        },
      );
      expect(current.view.processSteps.last.summary, expected);
      current
        ..toolResult({
          'id': id,
          'data': {'answer': '不展示回答'},
        })
        ..finishTool('读取以前的对话');
      expect(current.view.processSteps.last.summary, expected);
    }

    read(run, 'candidate-a', '5月29日 · 林木样本采集');
    read(run, 'b', '5月29日 · 次条');
    read(run, 'missing', '');
    run.finish();
    final next = AgentRun('same-session')..start();
    read(next, 'candidate-a', '');
    next.finish();
    final old = ProcessStep.read({
      'tools': ['查找记忆', '查找记忆', '读取以前的图解'],
      'toolNames': ['search_context', 'read_context', 'read_context'],
    });
    expect(old.map((s) => s.verb), ['查记忆', '读取', '读取']);
  });

  for (final only in [false, true]) {
    testWidgets('AG-3a 回查行回放、展开与隐私 · ${only ? "仅用户原话" : "日期标题"}', (t) async {
      final v = _lookupView(questionOnly: only);
      expect(
        jsonEncode(v.processSteps.map((s) => s.toJson()).toList()),
        isNot(contains('不展示')),
      );
      await t.pumpWidget(_page(v, conversation: true));
      expect(find.bySemanticsLabel('查对话、读取'), findsOneWidget);
      await t.tap(find.byKey(_saved));
      await t.pumpAndSettle();
      expect(find.bySemanticsLabel('查对话，铁杉样本，已完成，1 条'), findsOneWidget);
      final title = '5月29日 · 林木样本采集${only ? " · 仅用户原话" : ""}';
      final row = find.bySemanticsLabel('读取，$title，已完成');
      await t.tap(row);
      await t.pumpAndSettle();
      expect(find.text('$title · 已完成'), findsOneWidget);
      expect(find.textContaining('不展示'), findsNothing);
      expect(find.textContaining('定位用词'), findsNothing);
      await t.tap(row);
      await t.pumpAndSettle();
      expect(find.text('$title · 已完成'), findsNothing);
    });
  }

  test('宿主按实际参数与返回值映射动词、表达式、范围和数量', () {
    final schedule = ProcessStep.tool('get_schedule', {
      'from': '2026-12-21',
      'to': '2026-12-22',
    }).completed(['A', 'B']);
    expect(schedule.summary, '12月21日–12月22日');
    expect(schedule.count, '2 节课');
    final slots = ProcessStep.tool('find_free_time', {'minMinutes': 90})
        .completed({
          'a': [1, 2],
          'b': [3],
        });
    expect(slots.summary, contains('至少 90 分钟'));
    expect(slots.count, '3 段');
    final calc = ProcessStep.tool('calculate', {
      'expr': {
        'op': 'div',
        'args': [
          {
            'op': 'add',
            'args': [2, 3],
          },
          2,
        ],
      },
    }).completed({'value': 2.5});
    expect(calc.summary, '(2 + 3) ÷ 2');
    expect(calc.count, '2.5');
    expect(
      ProcessStep.tool('fetch_url', {'source': 1}, sources: _sources).summary,
      'study.edu.cn',
    );
    expect(ProcessStep.tool('unknown', {}).summary, 'unknown');
    expect(ProcessStep.tool('web_search', {'query': '尚未授权'}).summary, isEmpty);
    expect(
      ProcessStep.tool('request_context', {'source': 'courses'}).summary,
      '课程安排',
    );
    expect(
      ProcessStep.tool('forget_memory', {'id': 'private-id'}).summary,
      '指定的记忆',
    );
    expect(
      ProcessStep.tool('update_memory', {
        'operations': [
          {'text': '我的密码是 secret'},
        ],
      }).summary,
      '已隐藏敏感详情',
    );
    expect(
      ProcessStep.tool('load_skills', {
        'ids': ['a', 'b'],
      }).summary,
      'a、b',
    );
    expect(
      ProcessStep.tool('mcp_42', {}, label: '本机服务 · read').summary,
      '本机服务 · read',
    );
    expect(
      ProcessStep.tool('read_file', {}, label: '文件.pdf · 第 2 页').summary,
      '文件.pdf · 第 2 页',
    );
    expect(
      ProcessStep.figure('图解 1 · 原图对照 · 移除 1 个滑块')?.summary,
      '修改原图：移除 1 个滑块',
    );
    expect(ProcessStep.figure('图解 1 · 修复成功')?.summary, '已修复');
  });

  test('逐步状态、来源引用与加密回放一致，历史、复制及诊断不带步骤', () async {
    final root = await Directory('build').createTemp('process-');
    addTearDown(() => root.delete(recursive: true));
    Future<List<int>> key() async => List.filled(32, 52);
    ChatStorage disk() => ChatStorage(root: root, keyProvider: key);
    const secret = 'UI_ONLY_78231';
    final run = AgentRun('s')
      ..start()
      ..reason('第一段')
      ..beginTool('web_search')
      ..webStep([1], query: secret)
      ..source(_sources.first)
      ..finishTool('联网搜索')
      ..reason('第二段')
      ..beginTool('request_context')
      ..requestApproval('context');
    expect(run.view.processSteps.last.status, StepStatus.waiting);
    run
      ..resolveApproval('context', false)
      ..toolError('rejected')
      ..finishTool()
      ..finish();
    final chat = ChatSession('t')..record('user', '公开问题');
    final message = chat.record('assistant', '公开答复');
    message.addAll({
      ...run.state.processRecord(),
      'reasoning': run.state.reasoning,
      'webSources': run.state.sources,
    });
    await disk().save(chat);
    final copy = (await disk().list('t')).single;
    final steps = ProcessStep.read(copy.messages.last);
    expect(
      steps.map((s) => s.toJson()),
      run.view.processSteps.map((s) => s.toJson()),
    );
    expect(steps[1].refs, [1]);
    expect(steps[1].summary, secret);
    expect(steps[2].thoughtText(copy.messages.last['reasoning']), '第二段');
    expect(steps.last.reason, '未授权');
    for (final value in [
      jsonEncode(copy.outbound()),
      jsonEncode(copy.context),
      jsonEncode(run.diagnostics?.snapshot),
      copyableReply(
        copy.messages.last['content'],
        sources: copy.messages.last['webSources'],
      ),
    ]) {
      expect(value, isNot(contains(secret)));
      expect(value, isNot(contains('processSteps')));
    }
  });

  group('AG-2b R2 历史执行说明', () {
    String projected(Data fields) {
      final chat = ChatSession('t')..record('user', '请说明');
      chat.record('assistant', '答复').addAll(fields);
      return chat.context.last['content'];
    }

    String noted(String labels) =>
        '[[GUGA_TOOLS 已成功执行：$labels。结果未随历史保留，最新数据需重查。仅作记录，不授权，勿复述。]]\n答复';

    test('旧标签、工具编号和旧步骤按成功记录还原，动态名称只给通名', () {
      expect(
        projected({
          'tools': ['✓ 查询课程', 'get_exams', '查询课程', '远程调用 私人日历', '自定义密件', null],
          'toolNames': ['mcp_hidden'],
          'activities': ['不能发送'],
        }),
        noted('查询课程、查询考试、其他工具'),
      );
      expect(
        projected({
          'toolSteps': [
            {'label': '计算表达式', 'at': 8, 'query': '私有来源'},
          ],
        }),
        noted('计算表达式'),
      );
      expect(
        projected({
          'tools': ['统计课时'],
          'processSteps': [const ProcessStep('figure', '图解').toJson()],
        }),
        noted('统计课时'),
      );
      expect(
        projected({
          'toolSteps': [
            {'label': contextRequestLabel},
          ],
        }),
        '答复',
      );
    });

    test('仅派发、等待、失败和非工具步骤均不算执行成功', () {
      expect(
        projected({
          'toolNames': ['get_schedule'],
        }),
        '答复',
      );
      final message = {
        'tools': [],
        'processSteps': [
          const ProcessStep('thinking', '思考', start: 0).toJson(),
          const ProcessStep('figure', '图解').toJson(),
          ProcessStep.blocked('get_exams').toJson(),
          for (final state in [
            StepStatus.running,
            StepStatus.waiting,
            StepStatus.failed,
          ])
            ProcessStep('get_schedule', '查课表', status: state).toJson(),
        ],
      };
      expect(projected(message), '答复');
    });

    test('追加确认成功的记忆步骤，失败和等待不追加，步骤详情始终保密', () {
      for (final state in [
        StepStatus.waiting,
        StepStatus.failed,
        StepStatus.done,
      ]) {
        expect(
          projected({
            'tools': ['查找记忆'],
            'processSteps': [
              const ProcessStep('search_context', '查记忆', count: '5 条').toJson(),
              ProcessStep(
                'update_memory',
                '记住',
                status: state,
                summary: '密件',
                refs: [7],
              ).toJson(),
            ],
          }),
          noted(state == StepStatus.done ? '查找记忆、更新长期记忆' : '查找记忆'),
        );
      }
    });

    test('整行隐藏时不透露工具执行事实，用户行也不附加说明', () {
      for (final flags in <Data>[
        {'contextRead': true},
        {
          'tools': ['查询课程', contextRequestLabel],
        },
        {'chatReferences': []},
        {'memoryOrigin': '失效'},
        {'memories': []},
        {'webQuery': true},
        {'webSources': []},
        {'externalTool': true},
        {'failed': true},
      ]) {
        final s = ChatSession('w');
        s.record('user', '本地问题')['tools'] = ['统计课时'];
        s.record('assistant', '本地回答').addAll({
          'tools': ['查询课程'],
          ...flags,
        });
        expect(s.context.where((m) => m['role'] == 'assistant'), isEmpty);
        expect(
          jsonEncode(s.context),
          isNot(contains('GUGA_TOOLS')),
          reason: '$flags',
        );
        expect(s.tokens, estimateTokens(jsonEncode(s.context)));
      }
    });
  });

  test('旧工具名只有动词，兼容旧标签和无效记录', () {
    final rows = ProcessStep.read({
      'processSteps': [null, {}],
      'tools': ['✓ 查询课程', 'find_free_time', '联网搜索', '远程调用 xyz', '未知'],
    });
    expect(rows.map((s) => s.verb), ['查课表', '找空闲', '搜索', '远程工具', '工具']);
    expect(rows.every((s) => s.summary.isEmpty), isTrue);
  });

  test('撤销记忆提案、中断和拦截后不再显示等待或执行中', () {
    final run = AgentRun('s')
      ..start()
      ..beginTool('update_memory')
      ..toolResult({'requires_confirmation': true})
      ..finishTool()
      ..cancelMemorySteps()
      ..blockedTool('missing')
      ..beginTool('fetch_url');
    final steps = ProcessStep.read(run.state.processRecord(interrupted: true));
    expect(steps.map((s) => s.reason), ['已取消', '已拦截', '已中断']);
    expect(steps.every((s) => s.status == StepStatus.failed), isTrue);
    run.finish(stopped: true);
  });

  test('核对来源复用本轮已验证的检索词和编号', () {
    final run = AgentRun('s')
      ..start()
      ..beginTool('web_search')
      ..webStep([1], query: '实验大纲')
      ..finishTool('联网搜索')
      ..beginTool('search_sources')
      ..toolResult({
        'sources': [
          {'id': 1},
        ],
      })
      ..finishTool('核对来源')
      ..finish();
    final row = run.view.processSteps.last;
    expect(row.summary, '实验大纲');
    expect(row.refs, [1]);
    expect(row.count, '1 个来源');
  });

  testWidgets('进行中固定三行跟随末尾，正文到达收起，手动开合优先', (t) async {
    await t.pumpWidget(_page(_view('running', text: '一行'), live: true));
    final size = t.getSize(find.byType(RunProgress));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(AiShimmerLabel), findsOneWidget);
    await t.pumpWidget(
      _page(_view('running', text: '一\n二\n三\n四\n五'), live: true),
    );
    expect(t.getSize(find.byType(RunProgress)), size);
    final text = find.text('一\n二\n三\n四\n五');
    final clip = find.ancestor(of: text, matching: find.byType(ClipRect)).first;
    expect(t.getSize(clip).height, 63);
    expect(t.getBottomLeft(text).dy, t.getBottomLeft(clip).dy);
    await t.pumpWidget(_page(_view('expanded', body: '正文'), live: true));
    expect(find.textContaining('先看以前'), findsNothing);
    await t.tap(find.byKey(_live));
    await t.pump();
    await t.pumpWidget(_page(_view('expanded', body: '正文继续'), live: true));
    expect(find.textContaining('思考 · 先看以前'), findsOneWidget);
    await t.tap(find.byKey(_live));
    await t.pump();
    await t.pumpWidget(_page(_view('running'), live: true));
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  for (final mode in Brightness.values) {
    testWidgets('A5 $mode 窄屏长清单仅在实时回复中显示进行中', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 640);
      addTearDown(t.view.reset);
      const title = '核对各组读数的差异并逐一列出需要复查的实验记录';
      const view = AgentRunView(
        tasks: [TaskStep(title, TaskStatus.doing)],
        processSteps: [ProcessStep('calculate', '计算')],
      );
      await t.pumpWidget(_page(view, live: true, mode: mode, scale: 1.6));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.bySemanticsLabel('$title，进行中'), findsOneWidget);

      // 旧档可能在最后一次更新后直接结束，没有补发完成清单。
      await t.pumpWidget(_page(view, mode: mode, scale: 1.6));
      await t.tap(find.byKey(_saved));
      await t.pump();
      expect(find.textContaining(title), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.bySemanticsLabel('$title，进行中'), findsNothing);
      await t.tap(find.byKey(_saved));
      await t.pumpAndSettle();
      expect(find.textContaining(title), findsNothing);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('等待确认、失败与语义按钮，窄屏大字时保留行尾状态', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 640);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      _page(_view('waiting', long: true), live: true, scale: 1.6),
    );
    expect(find.text('等待你确认 · 3 秒'), findsOneWidget);
    expect(find.text('等待确认'), findsOneWidget);
    expect(find.text('网络超时'), findsNothing);
    expect(find.byIcon(Icons.close_rounded), findsNothing);
    final semantics = t.getSemantics(
      find.bySemanticsLabel(RegExp('记住，.*等待确认')),
    );
    expect(semantics.flagsCollection.isButton, isTrue);
    expect(
      semantics.getSemanticsData().hasAction(ui.SemanticsAction.tap),
      isTrue,
    );
    expect(t.takeException(), isNull);
  });

  testWidgets('完成默认收起、原位展开、单步全文和来源、技术面板返回', (t) async {
    await t.pumpWidget(_page(_view('expanded')));
    expect(find.bySemanticsLabel('思考 6 秒 · 查对话、读取、查考试 等 6 步'), findsOneWidget);
    expect(find.textContaining('后续思路'), findsNothing);
    await t.tap(find.byKey(_saved));
    await t.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    final first = find.textContaining('思考 · 先看以前');
    await t.tap(first);
    await t.pumpAndSettle();
    expect(find.textContaining('后续思路'), findsOneWidget);
    await t.tap(first);
    await t.pumpAndSettle();
    expect(find.textContaining('后续思路'), findsNothing);
    await t.tap(find.textContaining('搜索 ·'));
    await t.pumpAndSettle();
    expect(find.text('还有 1 个来源'), findsOneWidget);
    await t.tap(find.text('还有 1 个来源'));
    await t.pumpAndSettle();
    expect(find.text('高频电路实验手册'), findsOneWidget);
    await t.tap(find.text('14.2 秒 · 模型请求 3 次 · 详细信息 ›'));
    await t.pumpAndSettle();
    expect(find.text('查看过程'), findsOneWidget);
    expect(find.text('测试面板内容'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('高频电路实验手册'), findsOneWidget);
  });

  testWidgets('进度合并 · 读页与搜索穿插其他操作只更新原行，逐次记录原样保留', (t) async {
    final run = AgentRun('group')
      ..start()
      ..beginTool(
        'read_file',
        args: {'file': 1, 'part': 3},
        label: '图册 · 第 3 页',
      );
    Future<void> live() async {
      await t.pumpWidget(_page(run.view, live: true, still: true));
      await t.pump();
    }

    await live();
    final first = find.textContaining('查阅附件 · 第 3 页 · ');
    expect(first, findsOneWidget);
    expect(find.textContaining('查阅附件'), findsOneWidget);
    run
      ..toolResult({
        'file': 1,
        'unit': '页',
        'items': [
          {'source': 3},
        ],
      })
      ..finishTool('读取所选文件')
      ..beginTool('calculate', args: {'expr': 32})
      ..toolResult({'value': 32})
      ..finishTool('计算表达式')
      ..beginTool(
        'search_file',
        args: {'file': 1, 'part': 2},
        label: '图册 · 第 2 页',
      )
      ..toolResult({
        'file': 1,
        'unit': '页',
        'matches': [
          {'source': 4, 'excerpt': '正文不得进入步骤'},
          {'source': 3},
        ],
      })
      ..finishTool('查找所选文件');
    await live();
    final top = t.getTopLeft(find.text('查阅附件 · 第 3、4 页')).dy;
    run
      ..beginTool('calculate', args: {'expr': 43})
      ..toolResult({'error': '参数有误'})
      ..finishTool()
      ..beginTool('read_file', args: {'file': 1}, label: '图册 · 第 1 页');
    await live();
    final files = find.text('查阅附件 · 第 1、3、4 页');
    expect(files, findsOneWidget);
    expect(t.getTopLeft(files).dy, top);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    run
      ..toolResult({
        'file': 1,
        'unit': '页',
        'items': [
          {'source': 1},
        ],
      })
      ..finishTool('读取所选文件')
      ..beginTool('calculate', args: {'expr': 54})
      ..toolResult({'value': 54})
      ..finishTool('计算表达式');
    await live();
    final maths = find.text('数值验算 · 3 次');
    expect(maths, findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsNothing);
    expect(find.byType(SelectableText), findsNothing);
    await t.tap(maths);
    await t.pump();
    expect(find.textContaining('参数无效'), findsOneWidget);
    expect(find.textContaining('32 · 32'), findsOneWidget);
    expect(find.textContaining('54 · 54'), findsOneWidget);
    await t.tap(maths);
    await t.pump();
    expect(find.byType(SelectableText), findsNothing);
    await t.tap(files);
    await t.pump();
    expect(find.textContaining('读取 · 图册 · 第 3 页'), findsOneWidget);
    expect(find.textContaining('搜索 · 第 3、4 页'), findsOneWidget);
    expect(find.textContaining('正文不得进入步骤'), findsNothing);
    run.finish();
    final raw = run.state.processRecord();
    final all = jsonEncode(raw);
    expect(raw['processSteps'], hasLength(6));
    expect((raw['processSteps'] as List)[2], {
      'name': 'search_file',
      'verb': '读文件',
      'summary': '图册 · 第 2 页',
      'status': 'done',
    });
    expect(all, isNot(contains('正文不得进入步骤')));
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpWidget(
      _page(AgentRunView(processSteps: ProcessStep.read(raw))),
    );
    expect(find.text('查阅附件、数值验算'), findsOneWidget);
    await t.tap(find.byKey(_saved));
    await t.pump();
    expect(files, findsOneWidget);
    expect(maths, findsOneWidget);
    expect(find.byType(SelectableText), findsNothing);
    expect(jsonEncode(raw), all);
    expect(
      jsonEncode(
        ProcessStep.read(jsonDecode(all)).map((s) => s.toJson()).toList(),
      ),
      jsonEncode(raw['processSteps']),
    );
  });

  testWidgets('进度合并 · 写入与授权失败保留，最终未完成也显示失败', (t) async {
    const fail = ProcessStep(
      'change_schedule',
      '改课表',
      status: StepStatus.failed,
      reason: '时间冲突',
    );
    const deny = ProcessStep(
      'request_context',
      '申请资料',
      status: StepStatus.failed,
      reason: '未授权',
    );
    await t.pumpWidget(
      _page(
        const AgentRunView(
          processSteps: [fail, ProcessStep('change_schedule', '改课表'), deny],
        ),
        live: true,
        still: true,
      ),
    );
    expect(find.text('时间冲突'), findsOneWidget);
    expect(find.text('未授权'), findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsNWidgets(2));
    await t.pumpWidget(
      _page(const AgentRunView(processSteps: [_failed]), interrupted: true),
    );
    await t.tap(find.byKey(_saved));
    await t.pump();
    expect(find.textContaining('网络超时'), findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsOneWidget);
  });

  testWidgets('进度合并 · 多份附件区分页码，概览、段号、搜索起点不充当已查页', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 640);
    addTearDown(t.view.reset);
    final run = AgentRun('distinct')..start();
    for (final id in [1, 2]) {
      run
        ..beginTool(
          'read_file',
          args: {'file': id, 'part': 7},
          label: '文档 · 第 7 页',
        )
        ..toolResult({
          'file': id,
          'unit': '页',
          'items': [
            {'source': 7},
          ],
        })
        ..finishTool('读取所选文件');
    }
    run
      ..beginTool(
        'read_file',
        args: {'file': 1, 'view': 'overview'},
        label: '文档 · 第 1 页',
      )
      ..toolResult({
        'file': 1,
        'unit': '页',
        'view': 'overview',
        'items': [
          {'source': 1},
          {'source': 2},
        ],
      })
      ..finishTool('读取所选文件')
      ..beginTool(
        'search_file',
        args: {'file': 1, 'part': 9},
        label: '文档 · 第 9 页',
      )
      ..toolResult({'file': 1, 'unit': '页', 'matches': []})
      ..finishTool('查找所选文件')
      ..beginTool('read_file', args: {'file': 3}, label: '说明 · 第 6 段')
      ..toolResult({
        'file': 3,
        'unit': '段',
        'items': [
          {'source': 6},
        ],
      })
      ..finishTool('读取所选文件')
      ..finish();
    await t.pumpWidget(_page(run.view, scale: 1.6, mode: Brightness.dark));
    final row = find.textContaining('查阅附件 · 文件 1 第 7 页，文件 2 第 7 页 · ');
    expect(row, findsOneWidget);
    expect(find.byType(SelectableText), findsNothing);
    await t.tap(row);
    await t.pumpAndSettle();
    expect(find.byType(SelectableText), findsNWidgets(5));
    expect(find.textContaining('说明 · 第 6 段'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('进度合并 · 重复思考可逐次查看，其他操作仍各有一行', (t) async {
    await t.pumpWidget(
      _page(
        const AgentRunView(
          reasoning: '前半后半',
          processSteps: [
            ProcessStep('thinking', '思考', start: 0, end: 2),
            ProcessStep('calculate', '计算'),
            ProcessStep('thinking', '思考', start: 2, end: 4),
            ProcessStep('describe_numbers', '计算'),
            ProcessStep('get_schedule', '查课表'),
            ProcessStep('get_schedule', '查课表'),
          ],
        ),
      ),
    );
    await t.tap(find.byKey(_saved));
    await t.pumpAndSettle();
    expect(find.text('数值验算'), findsOneWidget);
    expect(find.text('数值统计'), findsOneWidget);
    expect(find.text('查课表 · 2 次'), findsOneWidget);
    expect(find.byType(SelectableText), findsNothing);
    await t.tap(find.text('思考 · 2 次'));
    await t.pumpAndSettle();
    expect(find.text('前半'), findsOneWidget);
    expect(find.text('后半'), findsOneWidget);
  });

  testWidgets('进度合并 · 已恢复的中间失败仅在明细展示，减少动画停转和关闭闪光', (t) async {
    await t.pumpWidget(
      _page(const AgentRunView(processSteps: [_failed, _failed])),
    );
    expect(find.bySemanticsLabel('搜索 · 2 次 · 0 秒'), findsOneWidget);
    expect(find.textContaining('步失败'), findsNothing);
    expect(find.byIcon(Icons.close_rounded), findsNothing);
    expect(find.textContaining('网络超时'), findsNothing);
    await t.tap(find.byKey(_saved));
    await t.pump();
    expect(find.textContaining('网络超时'), findsNWidgets(2));
    await t.pumpWidget(_page(_view('running'), live: true, still: true));
    await t.pumpAndSettle();
    expect(
      t
          .widget<CircularProgressIndicator>(
            find.byType(CircularProgressIndicator),
          )
          .value,
      isNotNull,
    );
    expect(find.byType(AiShimmerLabel), findsNothing);
    expect(t.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('单步回放区分未计时、用时不足一秒和已中断，页码只显示一次', (t) async {
    const read = ProcessStep('read_file', '读文件', summary: '图册 · 第 3 页');
    const title = '查阅附件 · 第 3 页';
    for (final (ms, interrupted, expected) in [
      (null, false, title),
      (450, false, '$title · 0 秒'),
      (4200, false, '$title · 4 秒'),
      (4200, true, title),
    ]) {
      await t.pumpWidget(
        _page(
          AgentRunView(
            processSteps: const [read],
            metrics: {if (ms != null) 'elapsedMs': ms},
            seconds: (ms ?? 0) ~/ 1000,
          ),
          interrupted: interrupted,
        ),
      );
      expect(find.text(expected), findsOneWidget);
      expect(find.textContaining('查阅附件'), findsOneWidget);
    }
  });

  for (final live in [true, false]) {
    testWidgets('单一操作 · ${live ? "进行中" : "回放"}标题展示页码、次数和时长，点一次直达明细', (t) async {
      for (final (title, steps) in [
        (
          '查阅附件 · 第 3、4 页',
          [
            const ProcessStep('read_file', '读文件', summary: '图册 · 第 3 页'),
            ProcessStep(
              'read_file',
              '读文件',
              summary: '图册 · 第 4 页',
              status: live ? StepStatus.running : StepStatus.done,
            ),
          ],
        ),
        (
          '数值验算 · 3 次',
          [
            for (final value in [12, 17, 23])
              ProcessStep('calculate', '计算', summary: '$value'),
          ],
        ),
        (
          '思考 · 2 次',
          [
            const ProcessStep('thinking', '思考', start: 0, end: 2),
            ProcessStep(
              'thinking',
              '思考',
              start: 2,
              end: 4,
              status: live ? StepStatus.running : StepStatus.done,
            ),
          ],
        ),
      ]) {
        await t.pumpWidget(const SizedBox.shrink());
        await t.pumpWidget(
          _page(
            AgentRunView(processSteps: steps, seconds: 22, reasoning: '前半后半'),
            live: live,
            still: true,
          ),
        );
        final row = find.text('$title · 22 秒');
        expect(row, findsOneWidget);
        expect(find.textContaining(title.split(' · ').first), findsOneWidget);
        expect(find.byType(SelectableText), findsNothing);
        await t.tap(row);
        await t.pumpAndSettle();
        expect(find.textContaining(title.split(' · ').first), findsOneWidget);
        expect(find.byType(SelectableText), findsNWidgets(steps.length));
        await t.tap(row);
        await t.pumpAndSettle();
        expect(find.byType(SelectableText), findsNothing);
      }
    });
  }

  if (const bool.fromEnvironment('AG_UI1_SHOTS') ||
      Platform.environment['AG_UI1_SHOTS'] == 'true') {
    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      await loadFonts();
      await Directory('build/ag-ui1-shots').create(recursive: true);
    });
    for (final variant in ['light', 'dark', '320', 'long', 'context']) {
      final lookup = variant == 'context';
      for (final state in [
        if (!lookup) ...['running', 'waiting'],
        'collapsed',
        'expanded',
      ]) {
        testWidgets('离屏 $variant $state', (t) async {
          t.view.devicePixelRatio = 1;
          t.view.physicalSize = Size(variant == '320' ? 320 : 393, 700);
          addTearDown(t.view.reset);
          final key = GlobalKey();
          await t.pumpWidget(
            _page(
              lookup ? _lookupView() : _view(state, long: variant == 'long'),
              conversation: lookup,
              live: state == 'running' || state == 'waiting',
              mode: variant == 'dark' ? Brightness.dark : Brightness.light,
              boundary: key,
            ),
          );
          if (state == 'expanded') {
            await t.tap(find.byKey(_saved));
            await t.pumpAndSettle();
            if (lookup) {
              expect(find.textContaining('读取 · 5月29日'), findsOneWidget);
            } else {
              await t.tap(find.textContaining('搜索 ·'));
              await t.pumpAndSettle();
            }
          }
          await t.pump(const Duration(milliseconds: 480));
          final box =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          await t.runAsync(() async {
            final image = await box.toImage(pixelRatio: 2);
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            image.dispose();
            await File(
              'build/ag-ui1-shots/$variant-$state.png',
            ).writeAsBytes(bytes!.buffer.asUint8List());
          });
          expect(t.takeException(), isNull);
        });
      }
    }
  }
}
