import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/agent_reply.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/companion.dart';
import 'package:guga_schedule/features/ai/completion.dart';
import 'package:guga_schedule/features/ai/generative_ui/decision_marker.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/delivery_text.dart';
import 'package:guga_schedule/features/ai/session.dart' show ChatSession;
import 'package:guga_schedule/features/ai/tool_history.dart';

class _Local extends HttpOverrides {}

/// 本地 SSE 按给定切片到达，经过聊天的流式、拼轮和最终交付，再读回会话。
Future<
  ({String body, List<String> frames, List<String> prompts, PetFace? face})
>
receive(List<String> chunks, {bool companion = false, String? previous}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final client = HttpOverrides.runWithHttpOverrides(HttpClient.new, _Local());
  final run = AgentRun('local')..start();
  final reply = AgentReply(run: run, active: () => true, publish: (_) {})
    ..companion = companion
    ..configure(question: '说明这个例子');
  final frames = <String>[], prompts = <String>[];
  server.listen((req) async {
    final res = req.response
      ..headers.contentType = ContentType(
        'text',
        'event-stream',
        charset: 'utf-8',
      );
    for (final chunk in chunks) {
      final data = jsonEncode({
        'choices': [
          {
            'delta': {'content': chunk},
          },
        ],
      });
      res.write('data: $data\n\n');
      await res.flush();
    }
    res.write('data: [DONE]\n\n');
    await res.close();
  });
  try {
    if (previous != null) {
      final first = Completion()..text = previous;
      first.calls[0] = {'id': 'call'};
      reply.nextRound(first);
    }
    final req = await client.getUrl(Uri.http('127.0.0.1:${server.port}', '/'));
    final answer = await readCompletion(await req.close(), (value) {
      reply.update(value);
      frames.add(reply.visible);
    });
    reply.assemble(answer);
    frames.add(reply.visible);
    final body = await reply.finalize(
      answer,
      question: '说明这个例子',
      budget: 64000,
      repair: (prompt) async {
        prompts.add(prompt);
        return '';
      },
    );
    final session = ChatSession(
      'local',
    )..messages.add({'role': 'assistant', 'content': body, 'uiLanguage': 'v2'});
    expect(
      ChatSession.read(
        jsonDecode(jsonEncode(session.toJson())),
      ).messages.single['content'],
      body,
    );
    return (body: body, frames: frames, prompts: prompts, face: reply.face);
  } finally {
    reply.close();
    run.finish();
    client.close(force: true);
    await server.close(force: true);
  }
}

void main() {
  test('立绘只消费每轮开头一个表情，正文、代码与后续段落逐字保留', () async {
    const text =
        '示例 [表情:开心] 和 `[表情:难过]`。\n```text\n[表情:惊讶]\n```\n[表情:害羞] 也是例子。';
    final r = await receive(['[表', '情:担心]', text], companion: true);
    expect(r.body, text);
    expect(r.face, PetFace.worried);
    expect(r.frames.last, text);
    expect(r.frames.join(), isNot(contains('担心')));
    expect(r.prompts, isEmpty);
  });
  test('工具前后的消息分段，标题、列表和代码围栏独立成行', () async {
    for (final tail in ['## 本周安排', '- 周三', '```text\n一\n```']) {
      for (final before in ['我先查课表', '我先查课表\n', '我先查课表\n\n']) {
        final r = await receive([tail], previous: before);
        expect(r.body, '我先查课表\n\n$tail');
        expect(r.frames.last, r.body);
      }
    }
  });
  test('工具前后的表情不入库，不重复消费紧邻的例子', () async {
    const text = '先看 [表情:开心]。\n\n[表情:平静] 是例子。';
    final r = await receive(
      ['[表情:得意]', '[表情:平静] 是例子。'],
      companion: true,
      previous: '[表情:担心]先看 [表情:开心]。',
    );
    expect(r.body, text);
    expect(r.face, PetFace.smug);
    expect(r.frames.last, text);
    expect(r.frames.join(), isNot(contains('得意')));
    expect(r.frames.join(), isNot(contains('担心')));
  });
  test('历史行缺结束符只隔离该行，后文中的双括号不能补闭合', () async {
    const start = '正文\n', end = '下一行 [[a,b]]\n下文 x = {3}';
    for (final tail in [end, '只保留这段后文']) {
      final r = await receive([start, '[[GUGA_', 'TOOLS 私有载荷', '\r\n', tail]);
      expect(r.body, '$start$tail');
      expect(r.frames.last, r.body);
      expect(r.frames.join(), isNot(contains('私有载荷')));
      expect(r.prompts, isEmpty);
    }
  });
  test('正文中举例、围栏和行内代码不执行历史和候选协议', () async {
    final line = toolHistoryPrefix({'查询课程'}).trimRight();
    final text =
        '例子 $line 原样。`$line` 和 `$gugaUiDecisionMarker`\n'
        '```text\n$line\n$gugaUiDecisionMarker\n```\n'
        '~~~text\n[[GUGA_TOOLS 例子\n~~~\n'
        '``多行\n$line\n``\n结束';
    final r = await receive([text]);
    expect(r.body, text);
    expect(r.frames.last, text);
    expect(r.prompts, isEmpty);
  });
  test('表情前缀隐藏后也不能在流中露出工具记录', () async {
    final line = toolHistoryPrefix({'查询课程'});
    final r = await receive(['[表情:开心]', line, '结果在这里。'], companion: true);
    expect(r.body, '结果在这里。');
    expect(r.frames.join(), isNot(contains('查询课程')));
    expect(r.frames.last, r.body);
  });
  test('上一行未配对的反引号不能使下一行的工具记录外露', () async {
    final line = toolHistoryPrefix({'查询课程'});
    final r = await receive(['上文 `\n', line, '下文']);
    expect(r.body, '上文 `\n下文');
    expect(r.frames.join(), isNot(contains('查询课程')));
  });
  test('摘要写入的前缀也只剥离工具记录', () async {
    final row = ChatSession.summaryRow('摘要末尾', {'查询课程'}, {});
    final r = await receive([row['content'] as String]);
    expect(r.body, ChatSession.summaryRow('摘要末尾', {}, {})['content']);
    expect(r.frames.last, r.body);
  });
  test('真实工具历史与候选后缀逐字隐藏，记忆载荷不交付', () async {
    final line = toolHistoryPrefix({'查询课程'});
    const secret = '```json\n{"memory":[{"content":"私有详情"}]}\n```';
    final r = await receive([
      ...line.split(''),
      '正常内容',
      ...gugaUiDecisionMarker.split(''),
      '\n$secret',
    ]);
    expect(r.body, '正常内容');
    for (final frame in r.frames) {
      expect(frame, isNot(contains('查询课程')));
      expect(frame, isNot(contains('GUGA_')));
      expect(frame, isNot(contains('私有详情')));
    }
    expect(r.prompts, isEmpty);
  });
  test('未闭合图后的公式、空行与行内代码逐字恢复，不能进入修图请求', () async {
    const source = '前文\n```guga\n<box>\n';
    for (final tail in [
      '结论 x = {a} < 3，故 y > 0。',
      '令 y = x²；\n\n当 x < 3 时，`y={x*x};`',
      r'\[ f(x) = \frac{1}{x} \]',
      'a<b && c>d; x={1,2}',
      '{x,y} = {1,2}',
      '取值集合为\n{1,2,3}\n由此可得。',
    ]) {
      final r = await receive([source, tail]);
      expect(r.body, '前文\n${failedFigure()}\n$tail');
      expect(r.prompts, isEmpty);
    }
  });
  test('多行属性和表达式内部不恢复为正文，真实图块仍送修一次', () async {
    const source =
        '前文\n```guga\n{@const k={\n value: "内部值"\n}}\n<box\n gap={2}\n>\n<text>{k.value}</text>\n</box>';
    final r = await receive([source]);
    expect(r.prompts, hasLength(1));
    expect(r.body, isNot(contains('内部值')));
    expect(r.body, isNot(contains('gap=')));
    expect(r.body, contains('图解暂时无法显示'));
  });
  test('图解跨行的闭合标签和私有属性不会跟着公式显示', () async {
    const source = '前文\n```guga\n<box><text>\n内部字样</text>\n结论 x = 2';
    final r = await receive([source]);
    expect(r.body, '前文\n${failedFigure()}\n结论 x = 2');
    expect(r.prompts, isEmpty);
  });
  test('图块尾文重新进入正文时仍隔离工具历史，不恢复协议 JSON', () async {
    const source = '前文\n```guga\n<box>\n';
    final line = toolHistoryPrefix({'查询课程'});
    for (final payload in [line, '{"tool":"查询课程"}\n']) {
      for (final end in ['', 'y = 2']) {
        final r = await receive([source, 'x = 1\n', payload, end]);
        expect(
          r.body,
          '前文\n${failedFigure()}\nx = 1${end.isEmpty ? "" : "\n$end"}',
        );
        expect(interruptedReply('${source}x = 1\n$payload$end').text, r.body);
        expect(r.prompts, isEmpty);
      }
    }
  });
  test('应用回执避开未闭合代码，普通正文和已闭合图后仍正常追加', () {
    const note = '课表没有改动。';
    const code = '图 1。\n~~~~dart\nprint("a");';
    const closed = '$code\n~~~~';
    expect(withDisclosure(code, note), '$note\n\n$code');
    expect(withDisclosure(closed, note), '$closed\n\n$note');
    expect(withDisclosure(' 说明', note), ' 说明\n\n$note');
    expect(withDisclosure('', note), note);
    expect(withDisclosure(code, null), code);
  });
  test('不完整图里的协议载荷不能随尾部外露或送修', () async {
    const source = '前文\n```guga\n<box>\n```guga-patch\n[["旧值","私有内容"]]';
    final r = await receive([source]);
    expect(r.body, '前文\n${failedFigure()}');
    expect(interruptedReply(source).text, r.body);
    expect(r.prompts, isEmpty);
  });
}
