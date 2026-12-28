import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart' show AiEndpointException;
import 'package:guga_schedule/features/ai/agent_reply.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/companion.dart';
import 'package:guga_schedule/features/ai/completion.dart';
import 'package:guga_schedule/features/ai/components/availability_binding.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/repair.dart';
import 'package:guga_schedule/features/ai/plain_reply.dart';
import 'package:guga_schedule/features/ai/session_availability.dart';
import 'package:guga_schedule/features/ai/turn_access.dart';

AgentReply _reply({List<AgentRunView>? views}) {
  final run = AgentRun('plain', visualization: false);
  final reply = AgentReply(
    run: run,
    active: () => true,
    publish: (view) => views?.add(view),
  )..start();
  addTearDown(() {
    reply.close();
    run.finish();
  });
  return reply;
}

Future<String> _finish(AgentReply reply, Completion answer) {
  reply.assemble(answer);
  return reply.finalize(
    answer,
    question: '问题',
    budget: 32000,
    repair: (_) => fail('关闭可视化时不得请求修图'),
  );
}

const _binding = '{@const file_table_2=[{"value":"内部值"}]}';
const _raw = '$_binding\n<card title="标题"><text>{file_table_2}</text></card>';
const _legacy =
    '{"kind":"start","version":1,"root":"内部值"}\n'
    '{"kind":"node","id":"内部值"}\n{"kind":"end"}';
const _html = '<!DOCTYPE html>\n<html><body>内部值</body></html>';
const _svg = '<svg viewBox="0 0 20 20"><text>内部值</text></svg>';
const _chart = '```guga-card\n{"type":"chart","data":{"title":"内部值"}}\n```';

void main() {
  test('普通文字、公式、Markdown、代码围栏和课表提案保持原样', () async {
    const text = '''结论是 **4**。x < 5 且 y > 1，`<card>` 是示例。

| 名称 | 次数 |
| --- | --- |
| 甲 | 4 |

```dart
print("<card></card>");
```
~~~~markdown
```guga
<card>普通文档里的代码示例</card>
```
~~~~
```json
{"courses":[{"name":"示例"}]}
```''';
    expect(plainReply(text), text);
    expect(plainReply(text, streaming: true), text);
    expect(plainReply('  普通文本 \n'), '  普通文本 \n');
    expect(plainReply(''), isEmpty);
    final reply = _reply()..configure(question: '解释代码');
    expect(await _finish(reply, Completion()..text = text), text);
  });

  test('只剔除图解、网页、补丁与旧协议，保留图前图后的 Markdown', () {
    for (final visual in [
      _raw,
      '```guga\n$_raw\n```',
      '```\n<card>内部值</card>\n```',
      '~~~GUGA_PATCH\r\n[["内部值","替换"]]\r\n~~~',
      'guga-patch\n[["}内部值", "替换"]]',
      '````Guga-UI\n$_legacy\n````',
      '```guga-failure\n内部值\n```',
      '```html\n<div>内部值</div>\n```',
      '```svg\n$_svg\n```',
      '```xml\n$_svg\n```',
      _html,
      '<html>\n```dart\n内部值\n```\n</html>',
      _svg,
      _legacy,
      'guga_ui\n$_legacy',
      '{"kind":"bars","items":["内部值"]}',
      '{\n  "kind": "bars",\n  "items": ["}内部值"]\n}',
      '{"kind":"availability","slots":["内部值"]}',
      '```jsonl\n$_legacy\n```',
      _chart,
      '<chart data={file_table_2}/>',
      '<plot curves={[]}/>',
    ]) {
      final result = plainReply('**前文**\n$visual\n- 后文');
      expect(result.trim().split(RegExp(r'\s*\n\s*')), [
        '**前文**',
        '- 后文',
      ], reason: visual);
      expect(plainReply(visual), contains('可视化已关闭'), reason: visual);
      expect(plainReply(visual, streaming: true), isEmpty, reason: visual);
    }
  });

  test('逐字收到或截断时，画面、停止快照与立绘都不公开协议及数据', () async {
    for (final raw in [
      '```guga\n$_raw\n```',
      '~~~guga-patch\n[["内部值","替换"]]\n~~~',
      _raw,
      _legacy,
      _chart,
      '```html\n$_html\n```',
      _html,
      _svg,
      '<card><text>内部值</broken>',
      '{@const get_schedule={"课程":"内部值',
    ]) {
      final views = <AgentRunView>[];
      final reply = _reply(views: views)
        ..companion = true
        ..configure(
          question: '看看结果',
          decision: TurnAccess.resolve(text: '看看结果'),
        )
        ..pendingEdit = () => fail('关闭时不读取待编辑原图');
      reply.run.figures.add('file_table_2', ['另一份数据']);
      final answer = Completion()..text = '[表情:开心]**结论**\n';
      for (final char in raw.split('')) {
        answer.text += char;
        reply.update(answer);
        reply.refresh();
        expect(reply.visible.trim(), '**结论**', reason: answer.text);
        expect(reply.saying, '**结论**', reason: answer.text);
        expect(reply.run.state.body.trim(), '**结论**', reason: answer.text);
      }
      expect(reply.face, PetFace.happy);
      expect(views.every((v) => v.figures == 0 && !v.figurePending), isTrue);
      expect(reply.run.state.figures, 0);
      expect(await _finish(reply, answer..finishReason = 'length'), '**结论**');
    }
  });

  test('只有图解时给可读说明，跳过核对、绑定、修图与修复审计', () async {
    final reply = _reply()..renderCheck = (_, _) => fail('不应离屏绘图');
    reply.pendingEdit = () => fail('不应取原图');
    final answer = Completion()..text = '```guga\n$_raw\n```';
    reply.update(answer);
    expect(reply.run.state.body, isEmpty);
    expect(reply.visible, contains('可视化已关闭'));
    final audit = GugaReplyAudit();
    final body = await reply.finalize(
      answer,
      question: '问题',
      budget: 32000,
      audit: audit,
      repair: (_) => fail('不应修图'),
    );
    expect(body, reply.visible);
    expect(body, isNot(contains('内部值')));
    expect(reply.run.state.body, body);
    expect(audit.attempted, isFalse);
    expect(audit.delivered, isEmpty);
  });

  test('工具轮边界隔离未闭合图解，保留后续正文与权限撤回', () async {
    final reply = _reply()..configure(question: '结果');
    final first = Completion()..text = '先核对。\n```guga\n<card>内部值';
    first.calls[0] = {'id': 'tool'};
    reply.nextRound(first);
    expect(reply.visible, '先核对。');
    expect(
      await _finish(reply, Completion()..text = '共 **2** 项。'),
      '先核对。\n\n共 **2** 项。',
    );
    reply.historyCurrent = () => false;
    expect(reply.visible, isEmpty);
    expect(reply.saying, isEmpty);
    await expectLater(
      _finish(reply, Completion()..text = '新内容'),
      throwsA(isA<AiEndpointException>()),
    );
    expect(reply.run.state.body, isEmpty);
  });

  test('空档卡仍核对本轮查询范围与授权，统计图不再显示', () async {
    const card =
        '```guga-card\n{"type":"free_time","data":{"from":"伪造日期"}}\n```';
    final observed = SessionAvailability()
      ..observe('{"2027-06-16":[],"2027-06-17":["15:15–17:45"]}');
    for (final permitted in [true, false]) {
      final reply = _reply()
        ..configure(
          question: '空档',
          decision: TurnAccess.resolve(text: '空档'),
          availability: AvailabilityBinding(observed, allowed: () => permitted),
        );
      final answer = Completion()..text = '结果\n$card\n$_chart';
      reply.update(answer);
      final finalBody = await _finish(reply, answer);
      for (final body in [reply.visible, finalBody]) {
        expect(body, isNot(contains('伪造日期')));
        expect(body, isNot(contains('内部值')));
        expect(body.contains('2027-06-16'), permitted);
      }
    }
    expect(plainReply('文字\n$card', allowCards: false), '文字');
  });
}
