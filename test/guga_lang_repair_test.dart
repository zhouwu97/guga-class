import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/agent_reply.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/completion.dart'
    show serializeStreamingRequest;
import 'package:guga_schedule/features/ai/memory/memory_model.dart';
import 'package:guga_schedule/features/ai/research.dart' show SearchPrivacy;
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/delivery_text.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/handbook.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/repair.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/render_probe.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/security/repair_privacy.dart';
import 'package:guga_schedule/features/ai/session.dart'
    show ChatSession, estimateTokens;
import 'package:guga_schedule/features/workspaces/workspace.dart';

class _Local extends HttpOverrides {}

const bad = '```guga\n<box>\n<unknown/>\n</box>\n```';
const good = '```guga\n<box>已修正</box>\n```';
const sample =
    '```guga\n{@state x=1}<slider min={0} max={4} bind:value={x}/><metric value={2/x}/>\n```';
const corrected =
    '```guga\n{@state x=1}<slider min={1} max={4} bind:value={x}/><metric value={2/x}/>\n```';

typedef _Result = ({
  String body,
  String live,
  String log,
  List<Map> requests,
  int count,
  int degraded,
  int failed,
});

Future<_Result> _finish(
  String body, {
  String response = good,
  int limit = 64000,
  bool exhaust = false,
  bool private = false,
  int status = 200,
  GugaFrameCheck? check,
  String question = '你好',
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final client = HttpOverrides.runWithHttpOverrides(HttpClient.new, _Local());
  final endpoint = (
    url: 'http://127.0.0.1:${server.port}',
    key: 'local',
    model: 'local',
    effort: 'high',
  );
  final requests = <Map>[];
  server.listen((request) async {
    requests.add(jsonDecode(await utf8.decoder.bind(request).join()));
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType(
      'text',
      'event-stream',
      charset: 'utf-8',
    );
    final json = jsonEncode({
      'choices': [
        {
          'delta': {'content': response},
        },
      ],
    });
    request.response.write(
      status == 200
          ? 'data: $json\n\ndata: [DONE]\n\n'
          : 'unsupported parameter reasoning_effort',
    );
    await request.response.close();
  });
  final run = AgentRun('local')..start();
  if (exhaust) {
    for (var i = 0; i < AgentBudget.maxModels; i++) {
      run.budget.model();
    }
  }
  final reply = AgentReply(run: run, active: () => true, publish: (_) {})
    ..renderCheck = check
    ..configure(question: question);
  try {
    final completion = Completion()..text = body;
    reply.update(completion);
    final live = run.state.body;
    expect(requests, isEmpty);
    final result = await reply.finalize(
      completion,
      question: question,
      budget: limit,
      repair: (prompt) => repairUiCompletion(
        client,
        endpoint,
        prompt,
        () => true,
        privacy: RepairPrivacy(
          endpoint: endpoint,
          prompt: prompt,
          workspace: 'w',
          session: 'local',
          sources: {
            if (private) RepairSource.attachment,
            ...reply.repairSources,
          },
          current: () => MemoryPolicy(
            providerUrl: endpoint.url,
            activeSessionId: 'local',
            activeWorkspaceId: 'w',
          ),
        ),
        budget: run.budget,
        singleRequest: true,
        maxTokens: repairOutputLimit(prompt, limit),
      ),
    );
    expect(run.state.body, result);
    return (
      body: result,
      live: live,
      degraded: run.degraded,
      failed: run.failedDelivery,
      log: run.view.activities.join('\n'),
      requests: requests,
      count: run.metrics['modelRequests']!,
    );
  } finally {
    reply.close();
    run.finish();
    client.close(force: true);
    await server.close(force: true);
  }
}

void main() {
  for (final (label, text) in [
    ('实验报告编号', '图表分别编号并附标题，例如‘图 1’‘表 1’。'),
    ('改图说明', '已修改原图：移除调节滑块'),
    ('解释上轮图解', '拖动滑块时会同步更新。'),
    ('独立网页', '```html\n<input type="range">\n```\n拖动滑块调整摆长。'),
    ('其他软件', '在编辑器里点击按钮即可保存。'),
    ('引用用户材料', '你提供的材料中，“图 2”展示了实验装置。'),
  ]) {
    test('$label的正文逐字保留，不生成失败卡、不送修或计为降级', () async {
      final result = await _finish(text);
      expect(result.live, text);
      expect(result.body, text);
      expect(result.requests, isEmpty);
      expect((result.count, result.degraded, result.failed), (0, 0, 0));
    });
  }

  testWidgets('流式、完成和从会话重开均展示同一句图解说明', (t) async {
    const text = '下图是图 1，点击按钮后拖动滑块。';
    final r = (await t.runAsync(() => _finish(text)))!;
    final session = ChatSession('term')
      ..messages.add({
        'role': 'assistant',
        'content': r.body,
        'uiLanguage': 'v2',
      });
    final saved = ChatSession.read(
      jsonDecode(jsonEncode(session.toJson())),
    ).messages.single;
    for (final (body, live) in [
      (r.live, true),
      (r.body, false),
      (saved['content'] as String, false),
    ]) {
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Answer(
              body,
              streaming: live,
              uiLanguage: savedUiLanguage(saved['uiLanguage']),
            ),
          ),
        ),
      );
      expect(body, text);
      expect(find.text(text, findRichText: true), findsWidgets);
      expect(find.text('图解暂时无法显示'), findsNothing);
    }
    expect(r.requests, isEmpty);
  });

  test('中断时只隔离已知图解，保留前文与其他代码围栏', () {
    const prefix = '看图 1。\n$good\n拖动滑块，点击按钮。\n';
    for (final tail in ['```', '```g', '```gu', '```gug', '```html\n<input>']) {
      expect(interruptedReply('$prefix$tail'), (
        text: '$prefix$tail',
        figure: false,
      ));
    }
    expect(interruptedReply('$prefix```guga\n<box>'), (
      text: '$prefix${failedFigure()}',
      figure: true,
    ));
  });

  testWidgets('真实空图只送修一次，失败卡留在两段完整操作说明之间', (t) async {
    const before = '图 1 如下图所示。';
    const after = '拖动滑块，点击按钮。';
    const empty = '```guga\n{@const n=1}\n```';
    final r = (await t.runAsync(
      () => _finish('$before\n$empty\n$after', response: empty),
    ))!;
    expect(r.requests, hasLength(1));
    expect((r.count, r.degraded, r.failed), (1, 1, 0));
    expect(r.body, '$before\n${failedFigure()}\n$after');
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Answer(r.body, uiLanguage: UiLanguage.v2)),
      ),
    );
    final card = find.text('图解暂时无法显示');
    expect(card, findsOneWidget);
    expect(find.textContaining('操作暂时不可用'), findsOneWidget);
    expect(
      t.getCenter(card).dy,
      greaterThan(t.getCenter(find.text(before, findRichText: true).first).dy),
    );
    expect(
      t.getCenter(card).dy,
      lessThan(t.getCenter(find.text(after, findRichText: true).first).dy),
    );
    final only = (await t.runAsync(() => _finish(empty, response: empty)))!;
    expect((only.count, only.degraded, only.failed), (1, 0, 1));
  });

  test('M1 S4 完整序列化信封逐字段拒绝越权，已授权记忆允许原接收方处理', () {
    const endpoint = (
      url: 'https://chat.example/v1',
      key: 'synthetic-credential',
      model: 'sample',
      effort: null,
    );
    const other = (
      url: 'https://other.example/v1',
      key: 'synthetic-credential',
      model: 'sample',
      effort: null,
    );
    final consents = ProviderConsentStore()
      ..record(endpoint.url, ProviderConsentDecision.allowAlways);
    final value = MemoryItem.create(
      category: MemoryCategory.preference,
      text: '喜欢双栏对照',
      source: MemorySource.manual,
      scope: MemoryScope.session,
      sessionId: 's',
    );
    final protected = SearchPrivacy()..protectValues([value.text, '仅供本机处理的片段']);
    MemoryPolicy policy({
      String workspace = 'w',
      String session = 's',
      String? provider,
    }) => MemoryPolicy(
      builtinEnabled: true,
      providerUrl: provider ?? endpoint.url,
      activeWorkspaceId: workspace,
      activeSessionId: session,
      consents: consents,
    );
    MemoryPolicy? live = policy();
    const prompt = '```guga\n<unknown>喜欢双栏对照</unknown>\n```';
    RepairPrivacy scope({
      String text = prompt,
      Set<RepairSource> sources = const {},
    }) => RepairPrivacy(
      endpoint: endpoint,
      prompt: text,
      workspace: 'w',
      session: 's',
      current: () => live,
      sources: sources,
      protected: protected,
      recalled: [value],
      history: const ['上一轮完整的私有记录'],
    );
    String encode(String content, {Map<String, dynamic> extra = const {}}) =>
        serializeStreamingRequest(endpoint, {
          'max_tokens': 512,
          'messages': [
            {'role': 'user', 'content': content},
          ],
          ...extra,
        });
    final body = encode(prompt);
    final guard = scope();
    expect(guard.permits(body, endpoint, 512), isTrue);
    expect(guard.permits(body, other, 512), isFalse);
    for (final extra in [
      {'tools': []},
      {'summary': '没有敏感词也不能加入'},
      {'model': 'second'},
      {
        'messages': [
          {'role': 'system', 'content': '其他用途'},
          {'role': 'user', 'content': prompt},
        ],
      },
      {
        'messages': [
          {'role': 'user', 'content': prompt, 'attachment': '文件'},
        ],
      },
    ]) {
      expect(
        guard.permits(encode(prompt, extra: extra), endpoint, 512),
        isFalse,
      );
    }
    for (final origin in RepairSource.values) {
      expect(
        scope(sources: {origin}).permits(body, endpoint, 512),
        isFalse,
        reason: origin.name,
      );
    }
    for (final text in [
      '报错：学号 987654',
      '摘要：仅供本机处理的片段',
      '上一轮完整的私有记录',
      endpoint.key,
    ]) {
      expect(scope(text: text).permits(encode(text), endpoint, 512), isFalse);
    }
    for (final current in [
      policy(workspace: 'x'),
      policy(session: 'y'),
      policy(provider: other.url),
      null,
    ]) {
      live = current;
      expect(guard.permits(body, endpoint, 512), isFalse);
    }
    live = policy();
    consents.record(endpoint.url, ProviderConsentDecision.deny);
    expect(guard.permits(body, endpoint, 512), isFalse);
  });

  test('M1 S2 同轮修订额度在恢复后仍受请求、Token 和费用预算约束', () {
    const limits = TaskLimits(
      input: 2000,
      output: 1500,
      cost: 0.006,
      inputPrice: 1,
      outputPrice: 2,
    );
    final b = AgentBudget(policy: limits);
    b.model(input: 300, output: 200);
    b.model(input: 300, output: 200, compatibility: true);
    b.model(input: 300, output: 200, repair: true);
    final restored = AgentBudget.restore(b.snapshot, limits);
    expect(restored.counts['estimatedMicros'], 2100);
    expect(restored.counts['compatibilityRetries'], 1);
    expect(restored.counts['repairRequests'], 1);
    expect(
      () => restored.model(input: 1, output: 1, repair: true),
      throwsException,
    );
    expect(() => restored.model(input: 1101, output: 1), throwsException);
    expect(restored.counts['modelRequests'], 3);
  });
  test('M1 S1 空展开独立于正文和声明语法，候选也必须有可见节点', () async {
    for (final source in [
      '{@const count=9}',
      '{#if false}<text>不可见</text>{/if}',
      '{#each [] as v}<metric value={v}/>{/each}',
      '<svg height={120} viewBox="0 0 40 40"><defs/></svg>',
    ]) {
      expect(inspectGuga(source).failed, isTrue, reason: source);
      final r = await _finish(
        '说明\n```guga\n$source\n```',
        response: '```guga\n{@const count=9}\n```',
      );
      expect(r.requests, hasLength(1));
      expect(r.log, contains('无可见节点'));
      expect(r.log, isNot(contains('修复成功')));
      expect(r.body, contains('图解暂时无法显示'));
    }
  });
  test('M1 S1 S2 候选只与实际图源核对，多图前的操作描述原样保留', () async {
    final r = await _finish('下图可拖动“数量”滑块。结论保留。\n$bad', response: good);
    expect(r.log, contains('修复成功'));
    expect((r.count, r.degraded, r.failed), (1, 0, 0));
    expect(r.body, '下图可拖动“数量”滑块。结论保留。\n$good');
    const fig =
        '```guga\n{@state n=1}<slider label="数量" bind:value={n}/><text>{n}</text>\n```';
    const text = '图 1 拖动“数量”滑块。图 2 拖动“数量”滑块。图 2 调整 @state n。\n$fig\n$good';
    final two = await _finish(text);
    expect(two.body, text);
    expect((two.degraded, two.failed), (0, 0));
    expect(two.requests, isEmpty);
  });
  test('M1 S2 两张独立坏图共用一份请求，修订无工具或其他副作用入口', () async {
    final r = await _finish('$bad\n$bad', response: '$good\n$good');
    expect(r.requests, hasLength(1));
    expect(r.requests.single['messages'], hasLength(1));
    expect(r.requests.single.containsKey('tools'), isFalse);
    expect(r.body, '$good\n$good');
  });
  test('局部错误原位提示，保留源码与读数，不发修复请求', () async {
    const body = '说明\n```guga\n<metric label="读数" value={7}/><unknown/>\n```';
    final r = await _finish(body);
    expect(r.body, body);
    expect(r.requests, isEmpty);
    expect(r.log, contains('未显示'));
  });
  test('M1 S2 S9 修订不替换数值字面量、不引入本机数据组件', () async {
    const body = '说明\n```guga\n<metric label="读数" value={7}/><unknown>\n```';
    for (final changed in [
      '<metric label="读数" value={8}/>',
      '<metric label="读数" value="7"/>',
      '<metric label="读数" value={7}/><week_grid/>',
    ]) {
      final r = await _finish(body, response: '```guga\n$changed\n```');
      expect(r.requests, hasLength(1));
      expect(r.body, body, reason: changed);
      expect(r.log, isNot(contains('修复成功')));
    }
  });
  test('M1 S1 S2 语法中断前的数据与交互不能被静态文字替换', () async {
    final sample = File(
      'test/fixtures/empty-figure-projectile.md',
    ).readAsStringSync();
    const valid = '''```guga
{@state angle=35}{@const speed=20}{@const g=9.81}
<slider label="Angle" unit="°" min={0} max={90} bind:value={angle}/>
<metric label="Range" unit="m" value={speed*speed*Math.sin(2*angle*Math.PI/180)/g}/>
```''';
    for (final candidate in [
      good,
      valid.replaceFirst('9.81', '3.4'),
      '```guga\n{@state angle=35}{@const speed=20}{@const g=9.81}<text>无互动</text>\n```',
    ]) {
      final r = await _finish(sample, response: candidate);
      expect(r.log, isNot(contains('修复成功')));
      expect(r.body, startsWith(sample.split('```guga').first));
    }
    final r = await _finish(sample, response: valid);
    expect(r.body, contains(valid));
    expect(r.body, contains('Adjust the angle below'));
    expect(r.log, contains('修复成功'));
  });
  test('M1 S1 图号、控件、状态和代码原样保留，不凭文字标注或追加失败卡', () async {
    const fig =
        '```guga\n{@state k=1}<slider label="长度" bind:value={k}/><text>{k}</text>\n```';
    const ok = '见图 1。拖动“长度”滑块。调整 @state k。';
    const code = '```md\n见图 8。拖动“数量”滑块。\n```';
    for (final text in [
      '$ok\n见图 2。拖动“数量”滑块。调整 @state absent。结论不变。\n$fig\n$code',
      '下面的图中拖动滑块。结论仍是 42。',
    ]) {
      final r = await _finish(text);
      expect(r.body, text);
      expect(r.log, isNot(contains('引导')));
      expect((r.count, r.degraded, r.failed), (0, 0, 0));
      expect(r.requests, isEmpty);
    }
  });
  test('M1 S2 不采纳只删控件、改数据、改单位或注入业务协议的修订', () async {
    const source =
        '{@state v=2}{@const rate=7}<slider unit="cm" bind:value={v}/><metric value={rate/v}/>';
    final fixed = source.replaceFirst('<slider', '<slider min={1}');
    for (final changed in [
      fixed.replaceFirst(RegExp('<slider[^>]+>'), ''),
      fixed.replaceFirst('rate=7', 'rate=9'),
      fixed.replaceFirst('cm', 'km'),
      '$fixed\n```\n```json\n{"courses":[]}',
    ]) {
      final r = await _finish(
        '```guga\n$source\n```',
        response: '```guga\n$changed\n```',
      );
      expect(r.requests, hasLength(1));
      expect(r.log, isNot(contains('修复成功')), reason: changed);
      expect(r.body, isNot(contains(changed)));
      expect(r.log, contains('安全降级'));
    }
  });
  test('M1 S3 事实、简短、纯文字和正常图解不修订不重写', () async {
    for (final (question, body) in [
      ('2+2？', '4。'),
      ('一句话解释', '两个量的比。'),
      ('只用文字', '无需图示。'),
      ('演示', good),
      ('代码示例', '```text\n下图，拖动滑块。\n```'),
    ]) {
      final r = await _finish(body, question: question);
      expect(r.requests, isEmpty);
      expect(r.body, body);
    }
  });
  test('M1 S5 边界明确的未闭合围栏可在线修复，失败无源码', () async {
    const partial = '开头\n```guga\n<text>说明</text>';
    const fixed = '```guga\n<text>说明</text>\n```';
    final r = await _finish(partial, response: fixed);
    expect(r.requests, hasLength(1));
    expect(r.body, '开头\n$fixed');
    final failed = await _finish(partial, response: '拒绝');
    expect(failed.body, isNot(contains('<text>')));
    expect(failed.body, contains('图解暂时无法显示'));
  });
  test('M1 S6 重置、分步、隐藏分支、间接依赖与未驱动控件完整保留', () async {
    const body = '''```guga
{@state n=0}{@state z=0}{@state idle=1}{@const k=n*2}
<button onClick={()=>n=0}>重置</button>
<button onClick={()=>n=n+1}>步进</button>
{#if n>3}<stepper bind:value={z}/><text>{z}</text>{/if}
<slider bind:value={idle}/><text>{k}</text>
```''';
    final r = await _finish(body);
    expect(r.body, body);
    expect(r.requests, isEmpty);
    expect(r.log, contains('未驱动可见输出'));
    expect(r.log, isNot(contains('静态状态 @state z')));
  });
  testWidgets('M1 S7 离屏检查初态、滑块端点、中点和连续按钮的布局及 viewBox', (t) async {
    final probe = GugaRenderProbe(
      view: t.view,
      width: 340,
      media: MediaQueryData.fromView(t.view),
      theme: ThemeData(),
    );
    const slider = '<slider min={0} max={4} bind:value={n}/>';
    for (final (control, state, reason) in [
      (slider, 0, '布局'),
      (slider, 4, 'viewBox'),
      (slider, 2, 'viewBox'),
      ('<button onClick={()=>n=n+1}>步进</button>', 4, '布局'),
      (slider, 1, 'viewBox'),
    ]) {
      final panel = reason == '布局'
          ? '<box height={1}><box height={45}/></box>'
          : '<svg viewBox="5 0 100 70"><g transform="translate(5 0)"><circle cx={99} cy={30} r={4}/></g></svg>';
      final body =
          '```guga\n{@state n=1}$control{#if n===$state}$panel{/if}<text>{n}</text>\n```';
      final r = (await t.runAsync(
        () => _finish(body, response: body, check: probe.check),
      ))!;
      expect(r.requests, hasLength(1), reason: body);
      expect(r.log, contains(reason));
      expect(r.log, contains('安全降级'));
      expect(r.body, isNot(contains(panel)));
    }
    expect(t.takeException(), isNull);
  });
  testWidgets('布局首因和语法共用一次修复，候选重新渲染，TeX 源码保持原样', (t) async {
    final probe = GugaRenderProbe(
      view: t.view,
      width: 368,
      media: MediaQueryData.fromView(t.view),
      theme: ThemeData(),
    );
    const broken = '```guga\n<box height={1}><box height={45}/></box>\n```';
    const formula = r'<math block value="\frac{dx}{dt}=\varphi"/>';
    const fixed = '```guga\n$formula\n```';
    final result = (await t.runAsync(
      () =>
          _finish('前文\n$broken\n$bad\n尾段', response: fixed, check: probe.check),
    ))!;
    expect(result.count, 1);
    expect(result.body, '前文\n$fixed\n$bad\n尾段');
    final prompt =
        result.requests.single['messages'].single['content'] as String;
    expect(prompt, contains('RenderFlex overflowed'));
    expect(
      prompt.substring(0, prompt.indexOf(broken)),
      isNot(contains('unknown')),
    );
    expect(prompt.indexOf(bad), greaterThan(prompt.indexOf(broken)));
    final room =
        estimateTokens(
          jsonEncode([
            {'role': 'user', 'content': prompt},
          ]),
        ) +
        32 +
        600;
    final priority = (await t.runAsync(
      () => _finish(
        '前文\n$broken\n$bad\n尾段',
        limit: room,
        response: fixed,
        check: probe.check,
      ),
    ))!;
    final only =
        priority.requests.single['messages'].single['content'] as String;
    expect(only, contains(broken));
    expect(only, isNot(contains('unknown')));
    expect(priority.log, contains('预算不足'));
    expect(prompt, isNot(contains('.dart')));
    expect(result.log, contains('布局或绘制失败'));
    expect(result.log, contains('修复成功'));
    expect(
      GugaParser().parse(fixed).evaluate().nodes.single.props['value'],
      r'\frac{dx}{dt}=\varphi',
    );
    final invalid = (await t.runAsync(
      () => _finish(bad, response: broken, check: probe.check),
    ))!;
    expect(invalid.body, bad);
    expect(invalid.requests, hasLength(1));
    expect(invalid.log, contains('布局或绘制失败'));
    final limited = (await t.runAsync(
      () => _finish(broken, exhaust: true, check: probe.check),
    ))!;
    expect(limited.requests, isEmpty);
    expect(limited.log, contains('预算不足'));
    await t.pump();
    expect(t.takeException(), isNull);
  });

  test('解析修复只替换一段，保留相邻图、代码块和正文，请求不带工具或历史', () async {
    const prefix = '前文\n```guga\n<text>邻图</text>\n```\n中间\n';
    const suffix = '\n后文\n```dart\nx\n```';
    final r = await _finish('$prefix$bad$suffix');
    expect(r.body, '$prefix$good$suffix');
    expect(r.count, 1);
    expect(r.log, contains('图解 2 · 修复成功'));
    final request = r.requests.single;
    expect(request['model'], 'local');
    expect(request.containsKey('tools'), isFalse);
    final msg = (request['messages'] as List).single;
    expect(msg['role'], 'user');
    final prompt = msg['content'] as String;
    expect(prompt, contains(bad));
    expect(prompt, contains(gugaSyntax));
    expect(prompt, contains('第 2 行第'));
    expect(prompt, contains('unknown'));
    for (final other in ['前文', '邻图', '后文', '你好', '## 结构示例', '## 已注册组件']) {
      expect(prompt, isNot(contains(other)));
    }
  });

  testWidgets('修复仍失败时保留原始源码与正文，展开后能复制', (t) async {
    final result = await t.runAsync(
      () => _finish('前文\n$bad\n后文', response: bad),
    );
    expect(result!.requests, hasLength(1));
    expect(result.log, contains('修复失败'));
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Answer(result.body, uiLanguage: UiLanguage.v2)),
      ),
    );
    expect(find.text('图解暂时无法显示'), findsOneWidget);
    expect(find.text('前文', findRichText: true), findsWidgets);
    expect(find.text('后文', findRichText: true), findsWidgets);
    expect(find.textContaining('第 2 行第'), findsNothing);
    expect(find.text('复制源码'), findsNothing);
    await t.tap(find.text('图解暂时无法显示'));
    await t.pumpAndSettle();
    expect(find.textContaining('第 2 行第'), findsOneWidget);
    String? copied;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await t.tap(find.text('复制源码'));
    await t.pump();
    expect(copied, '<box>\n<unknown/>\n</box>\n');
  });

  for (final brightness in Brightness.values) {
    testWidgets('改图抽样失败后，原图滑块能拖到修改稿出错的端点（${brightness.name}）', (t) async {
      t.view.physicalSize = const Size(320, 720);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final theme = ThemeData(brightness: brightness);
      final probe = GugaRenderProbe(
        view: t.view,
        width: 320,
        media: MediaQueryData.fromView(t.view),
        theme: theme,
      );
      const original = '''
{@state x=2}
<slider min={0} max={4} step={1} bind:value={x}/>
<text>读数{2*x}</text>
''';
      final draft = original.replaceFirst('2*x', '2/x');
      final run = AgentRun('local')..start();
      addTearDown(run.finish);
      final body = await t.runAsync(
        () => checkGugaReply(
          '已修改原图。\n```guga\n$draft```',
          editSource: original,
          run: run,
          renderCheck: probe.check,
          active: () => true,
          plain: false,
          contextLimit: 64000,
          request: (_) async => bad,
        ),
      );
      await t.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(body: Answer(body!, uiLanguage: UiLanguage.v2)),
        ),
      );
      expect(
        find.textContaining('文中提到的改动没有生效。', findRichText: true),
        findsNothing,
      );
      expect(find.text('图解暂时无法显示'), findsNothing);
      expect(find.text('读数4'), findsOneWidget);
      await t.drag(find.byType(Slider), const Offset(-320, 0));
      await t.pumpAndSettle();
      expect(find.text('读数0'), findsOneWidget);
      expect(find.text('图解暂时无法显示'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }

  test('抽样发现除零并复查修复结果，失败则保留初始图', () async {
    final r = await _finish(sample, response: corrected);
    expect(r.requests, hasLength(1));
    expect(r.body, corrected);
    expect(r.log, contains('除数为零'));
    expect(r.log, contains('抽样 3 次通过'));
    final failed = await _finish(sample, response: sample);
    expect(failed.body, sample);
    expect(failed.log, contains('修复失败'));
    expect(failed.count, 1);
  });
  test('首次求值异常与抽样异常共用一次修复，优先修复无法显示的图', () async {
    const broken = '```guga\n<text>{null.x}</text>\n```';
    final r = await _finish('$sample\n$broken\n$bad');
    expect(r.requests, hasLength(1));
    expect(r.body, '$sample\n$good\n$bad');
    expect(r.log, contains('首次求值失败'));
    expect(r.log, contains('其余图解保留原文'));
  });
  test('拒绝围栏之外的文字、多个围栏和空围栏，不重试 HTTP 错误', () async {
    for (final text in ['说明\n$good', '$good\n$good', '```guga\n\n```']) {
      final r = await _finish(bad, response: text);
      expect(r.body, bad);
      expect(r.requests, hasLength(1));
    }
    final r = await _finish(bad, status: 400);
    expect(r.requests, hasLength(1));
    expect(r.body, bad);
  });
  test('上下文、模型请求数预算不足及隐私边界都不发送请求', () async {
    for (final r in [
      await _finish(bad, limit: 100),
      await _finish(bad, exhaust: true),
      await _finish(bad, private: true),
    ]) {
      expect(r.requests, isEmpty);
      expect(r.log, contains('未发起修复'));
      expect(r.body, bad);
    }
  });
  test('未知属性不单独发起修复，已有错误时只附上目标图的属性名', () async {
    const source =
        '<svg><text svgText="样式" x={10}>x < 3</text><rect paint="red"/></svg>';
    const clean = '```guga\n$source\n```';
    final quiet = await _finish(clean);
    expect(quiet.requests, isEmpty);
    expect(quiet.body, clean);

    for (final bad in [true, false]) {
      final result = await _finish(
        '```guga\n<box ignoredElsewhere>有效邻图</box>\n```\n```guga\n$source${bad ? '<unknown/>' : ''}\n```',
        response: clean
            .replaceFirst(' svgText="样式"', '')
            .replaceFirst(' paint="red"', ''),
        check: (s, _) =>
            s.contains('svgText') ? 'RenderBox was not laid out' : null,
      );
      final prompt =
          result.requests.single['messages'].single['content'] as String;
      expect(prompt, contains('忽略的未知属性：<text> svgText、<rect> paint\n'));
      expect(prompt, isNot(contains('ignoredElsewhere')));
      expect(result.log, contains('修复成功'));
    }
  });

  test('控件没有驱动输出时只记录警告', () async {
    const body = '```guga\n{@state x=1}<slider bind:value={x}/>\n```';
    final r = await _finish(body);
    expect(r.requests, isEmpty);
    expect(r.log, contains('未驱动可见输出'));
    expect(r.body, body);
  });
  test('无围栏语法修复只替换原位配对块，代码和正文不进入请求', () async {
    const raw = '<card><text>{1+}</text></card>';
    const prefix = '前文\n~~~md\n<box><unknown/></box>\n~~~\n';
    const suffix = '\n后文\n<box>不变</box>';
    final r = await _finish('$prefix$raw$suffix');
    expect(r.body, '$prefix<box>已修正</box>$suffix');
    final prompt = r.requests.single['messages'].single['content'];
    expect(prompt, contains(raw));
    expect(prompt, isNot(contains('前文')));
    expect(prompt, isNot(contains('unknown')));
    expect(prompt, isNot(contains('不变')));
    final failed = await _finish(raw, response: bad);
    expect(failed.body, raw);
    expect(failed.log, contains('修复失败'));
  });

  test('无围栏触发抽样修复，静态状态只记录，未配对不外发', () async {
    const badRaw =
        '<card>{@state x=1}<slider min={0} max={4} bind:value={x}/><metric value={2/x}/></card>';
    final goodRaw = badRaw.replaceFirst('min={0}', 'min={1}');
    final r = await _finish(
      '头\n$badRaw\n尾',
      response: '```guga\n$goodRaw\n```',
    );
    expect(r.body, '头\n$goodRaw\n尾');
    expect(r.log, contains('除数为零'));
    expect(r.log, contains('修复成功'));
    final quiet = await _finish(
      '<card>{@state t=0}<text>{t}</text></card>\n<card>\n后文',
    );
    expect(quiet.requests, isEmpty);
    expect(quiet.log, contains('静态状态'));
  });

  test('未闭合围栏不把后文当源码外发', () async {
    const body = '前文\n```guga\n<box>\n尾部文本';
    final r = await _finish(body);
    expect(r.body, startsWith('前文\n'));
    expect(r.body, endsWith('\n尾部文本'));
    expect(r.body, contains('图解暂时无法显示'));
    expect(r.body, isNot(contains('<box>')));
    expect(r.requests, isEmpty);
    expect(r.log, contains('围栏未闭合'));
  });
  test('不同控件从原快照独立抽样，按钮连续点击，遍历每个选项', () {
    final r = inspectGuga('''
{@state x=1}{@state b=false}{@state s="A"}{@state k=0}
<slider min={0} max={4} bind:value={x}/>
<stepper min={1} max={3} bind:value={x}/>
<checkbox bind:value={b}/>
<select bind:value={s} options={["A","B","C"]}/>
<segmented bind:value={s} options={[{label:"一",value:"A"},{label:"二",value:"B"}]}/>
<button disabled={k===2} onClick={()=>k=k+1}>切换</button>
<text>{s} {x} {k} {b} {b && x!==1 ? null.x : 0}</text>''');
    expect(r.error, isNull);
    expect(r.warnings, isEmpty);
    expect(r.samples, 3 + 3 + 2 + 3 + 2 + 2);
  });
  test('抽样遇到错误后仍检查同图其他控件', () {
    final r = inspectGuga(
      '{@state x=1}{@state b=false}<slider bind:value={x}/><checkbox bind:value={b}/><text>{1/x} {b}</text>',
    );
    expect(r.samples, 5);
    expect(r.error!.message, contains('除数为零'));
  });
  test('按钮第三次点击时的越界、选项错误和中点超限均能捕获', () {
    for (final source in [
      '{@state k=0}<button onClick={()=>k=k+1}>切换</button><text>{[{x:0},{x:1},{x:2}][k].x}</text>',
      '{@state x=0}<slider min={0} max={4} bind:value={x}/>{#if x===2}{#each Array.from({length:601}) as i}<box/>{/each}{/if}',
      '{@state v="A"}<select bind:value={v} options={["A","B","C"]}/><text>{v==="C"?null.x:v}</text>',
    ]) {
      final r = inspectGuga(source);
      expect(r.stage, '运行抽样');
      expect(r.samples, 3);
      expect(r.error, isNotNull);
    }
  });
  test('保留合法越界回退、未触发分支和普通 JS 的除零语义', () {
    final r = inspectGuga(
      '{@state k=0}<slider bind:value={k}/><text>{[1][k]??0}</text>',
    );
    expect(r.error, isNull);
    expect(
      GugaParser().parse('<text>{1/0}</text>').evaluate().nodes.single.text,
      'Infinity',
    );
    expect(
      inspectGuga('{@state k=0}<slider bind:value={k}/>', limit: 1).limited,
      isTrue,
    );
  });
}
