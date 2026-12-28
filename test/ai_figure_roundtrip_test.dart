import 'dart:io';

import 'package:flutter/material.dart' show MediaQueryData, Size, ThemeData;
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/render_probe.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/reply_blocks.dart';
import 'package:guga_schedule/features/ai/host_message.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/token_usage.dart';

import '../tool/eval_csv.dart';
import '../tool/eval_session.dart';
import 'ai_loopback.dart';
import 'fixtures/ai_clock.dart';
import 'fixtures/ai_layers.dart';

String _plot(int i) =>
    '''```guga
{@state k=$i}
<card title="样本 $i">
<slider min={0} max={20} bind:value={k}/>
<plot x={[-4,4]} y={[-80,80]} curves={[x=>k*x]}/>
</card>
```''';

String _experiment(int i) =>
    '''```guga
{@state k=2}
{@state a=1}
<card title="实验 $i">
  <text>观察振幅和周期</text>
  <plot x={[-4,4]} y={[-5,5]} curves={[{fn:x=>a*Math.sin(k*x),color:"blue"},{fn:x=>Math.cos(x),color:"red"}]}/>
  <card title="参数">
    <slider min={1} max={5} step={1} bind:value={k}/>
    <slider min={1} max={4} step={1} bind:value={a}/>
    {#if k>2}<text>高频 {k}</text>{:else}<text>低频 {k}</text>{/if}
  </card>
</card>
```''';

GugaRenderProbe _probe(TestWidgetsFlutterBinding binding) => GugaRenderProbe(
  view: binding.platformDispatcher.views.first,
  width: 368,
  media: const MediaQueryData(size: Size(400, 1600)),
  theme: ThemeData.light(),
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('M3B R3 12 图交付与下一轮组装有界，正常图不触发修复', () async {
    final root = await Directory('build').createTemp('figure-perf-');
    addTearDown(() => root.delete(recursive: true));
    final probe = _probe(binding);
    final charts = [for (var i = 1; i <= 12; i++) _experiment(i)];
    final body = charts.join('\n\n观察左右两条曲线的变化。\n\n');
    final delivery = <int>[], history = <int>[], outbound = <int>[];
    for (var i = 0; i < 3; i++) {
      final model = await ModelLoopback.start();
      model.reply(body);
      model.reply('已收到。');
      final turns = <Data>[];
      await askEvalCase(
        EvalProfiles(model.endpoint),
        EvalCase(['正弦振荡', '帮我列一下实验报告格式要求清单']),
        File('${root.path}/result.md'),
        null,
        probe.check,
        turns,
      );
      expect(model.bytes, hasLength(2));
      final first = turns.first, next = turns.last;
      expect(first['answer'], body);
      expect(first['modelRequests'], 1);
      expect(first['repairRequests'], 0);
      expect(first['repairUs'], 0);
      expect(first['firstFailureStage'], isNull);
      // 12 个首帧和共用的 24 个交互样本都要真正绘制。
      expect(first['layoutFrames'], 36);
      expect(first['layoutUs'], greaterThan(0));
      expect(first['inspectionUs'], greaterThanOrEqualTo(first['layoutUs']));
      final rows = model.bodies.last['messages'] as List;
      final previous = rows.where((row) => row['role'] == 'assistant').single;
      final historyText = previous['content'] as String;
      expect(historyText, contains(charts.last));
      expect('<plot'.allMatches(historyText), hasLength(charts.length));
      expect(next['answer'], '已收到。');
      delivery.add(first['finalizeUs'] as int);
      history.add(next['historyUs'] as int);
      outbound.add(next['firstDispatchMs'] as int);
    }
    // 首次编译和并发测试可能拖慢单次测量。取三次中位数，留出并发余量。
    expect((delivery..sort())[1], lessThan(5000000), reason: '$delivery µs');
    expect((history..sort())[1], lessThan(1000000), reason: '$history µs');
    expect((outbound..sort())[1], lessThan(2000), reason: '$outbound ms');
  }, skip: !aiBuiltinEnabled);

  group('M3B R2 长历史评测回环', () {
    for (final (count, last, repair, target) in [
      (8, '帮我列一下实验报告要求清单', false, 8),
      (8, '帮我列一下投稿指南中图3的调整要求清单', false, 8),
      (14, '摘要的格式是什么，字数限制多少？', true, 14),
      (14, '毕业设计答辩规范', false, 14),
      (14, '介绍论文中图3的调整要求', false, 14),
      (1, '帮我列一下实验报告要求清单', false, 1),
      (1, '帮我列一下论文格式调整要求清单', false, 1),
      (8, '把线条加粗一点', false, 8),
      (8, '请修改图3', false, 3),
    ]) {
      test('$count 张 · $last', () async {
        final root = await Directory('build').createTemp('figure-turn-');
        addTearDown(() => root.delete(recursive: true));
        final model = await ModelLoopback.start();
        const topics = [
          '热传导',
          '板块构造',
          '季风环流',
          '城市交通',
          '云层形成',
          '生态平衡',
          '光合作用',
          '透镜成像',
          '海水盐度',
          '运动轨迹',
        ];
        const usage = {'prompt_tokens': 1000, 'completion_tokens': 20};
        for (final topic in topics.take(topics.length - 1)) {
          model.reply('$topic\n${'这段说明只属于当前主题。' * 250}', usage: usage);
        }
        final charts = [for (var i = 1; i <= count; i++) _plot(i)];
        model.reply(
          '运动轨迹\n${[...charts.take(count - 1), repair ? '```guga\n<unknown/>\n```' : charts.last].join('\n\n')}',
          usage: usage,
        );
        if (repair) model.reply(charts.last, usage: usage);
        // 服务商可以不回传用量。用接收端字节与 usageRequests 判断是否发包。
        model.reply('已收到本轮问题。', usage: repair ? null : usage);
        final turns = <Data>[];
        final probe = _probe(binding);
        final result = await askEvalCase(
          EvalProfiles(model.endpoint),
          EvalCase([...topics, last]),
          File('${root.path}/answer.md'),
          null,
          probe.check,
          turns,
        );
        expect(turns, hasLength(topics.length + 1));
        expect(turns.last['status'], 'completed');
        if (observeTokenUsage) {
          expect(turns.last['usageRequests'], 1);
          expect(turns.last['reportedRequests'], repair ? 0 : 1);
        }
        expect(result.body, '已收到本轮问题。');
        expect(model.bytes, hasLength(turns.length + (repair ? 1 : 0)));
        if (repair) {
          final repaired = turns[topics.length - 1];
          expect(repaired['repairRequests'], 1);
          expect(repaired['repairUs'], greaterThan(0));
          expect(repaired['firstFailureStage'], '解析');
        }
        final previous = turns[topics.length - 1]['answer'] as String;
        expect(
          replyBlocks(previous).where((b) => b.language == 'guga'),
          hasLength(count),
        );
        expect(previous, contains(charts.last));
        final rows = model.bodies.last['messages'] as List;
        if (stateProtocol(rows)) {
          final temporary = temporaryInstructions(rows);
          expect(temporary, contains('历史按时间顺序节选'));
          expect(rows.last, hostMessage('本轮说明\n$temporary'));
          expect(rows[rows.length - 2], {
            'role': 'user',
            'content': sentText(last),
          });
        } else {
          expect(rows.last['content'], endsWith(last));
        }
        final history = rows
            .where((m) => m['role'] == 'assistant')
            .map((m) => m['content'] as String)
            .join('\n');
        final originals = replyBlocks(
          history,
        ).where((b) => b.language == 'guga').map((b) => b.source);
        expect(
          originals,
          charts.map((chart) => replyBlocks(chart).single.source),
        );
        expect(originals, contains(replyBlocks(_plot(target)).single.source));
      });
    }
  }, skip: !aiBuiltinEnabled);
}
