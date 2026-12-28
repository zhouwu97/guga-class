import 'dart:convert';
import 'dart:io';
import 'package:guga_schedule/features/ai/agent_reply.dart';
import 'package:guga_schedule/features/ai/completion.dart';
import 'package:guga_schedule/features/ai/generative_ui/figure_context.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/handbook.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/preview_examples.dart';
import 'package:guga_schedule/features/ai/session.dart' show estimateTokens;

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/reply_protocol.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/repair.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/reply_blocks.dart';

void main() {
  const source = '<card><text>aaa</text><metric value={2}/></card>\n';
  String patch(Object pairs) => '```guga-patch\n${jsonEncode(pairs)}\n```';
  final calls = <String>[], rendered = <String>[];
  setUp(() {
    calls.clear();
    rendered.clear();
  });
  Future<String> check(
    String body, {
    String? edit = source,
    Map<int, String> originals = const {},
    String response = '',
    String? reject,
  }) async {
    final run = AgentRun('local')..start();
    addTearDown(run.finish);
    return checkGugaReply(
      body,
      run: run,
      contextLimit: 32000,
      question: '把读数增大',
      editSource: edit,
      originals: originals,
      active: () => true,
      plain: false,
      renderCheck: (s, _) {
        rendered.add(s);
        return reject != null && s.contains(reject) ? '无法绘制' : null;
      },
      request: (p) async {
        calls.add(p);
        run.budget.model(repair: true);
        return response;
      },
    );
  }

  test('回退整图带语法、用户要求和固定原因，不发补丁片段', () async {
    for (final (reason, edits) in [
      (
        '重复',
        [
          ['aa', '坏片段'],
        ],
      ),
      (
        '找不到',
        [
          ['不存在', '坏片段'],
        ],
      ),
      (
        '交叠',
        [
          ['aaa', '坏片段'],
          ['aaa</', '2'],
        ],
      ),
    ]) {
      calls.clear();
      await check(patch(edits));
      final message = calls.single;
      expect(message, contains(gugaSyntax));
      expect(message, contains('把读数增大'));
      expect(message, contains(reason));
      expect(message, contains(source));
      expect(message, isNot(contains('坏片段')));
      expect(message, isNot(contains('不存在')));
    }
  });
  test('两图时即使第一张有操作帧，也按原文改第二张，公共片段不误改', () async {
    final second = source.replaceFirst('aaa', 'bbb');
    final raw = '```guga\n$source```\n```guga\n$second```';
    final figs = HistoryFigure.inMessage({
      'role': 'assistant',
      'content': raw,
      'uiLanguage': 'v2',
    });
    expect(figs, hasLength(2));
    for (final moved in [false, true]) {
      final shown = figureContext(
        raw,
        figures: figs,
        originals: {figs[0]: 1, figs[1]: 2},
        live: moved ? (figure: figs.first, frame: figs.first.initial!) : null,
      );
      expect(shown, contains('图 1 原件'));
      expect(shown, contains('图 2 原件'));
      expect(shown, contains(source));
      expect(shown, contains(second));
      final candidates = {1: source, 2: second};
      final fixed = await check(
        patch([
          ['bbb', 'blue'],
        ]),
        originals: candidates,
      );
      expect(fixed, contains('blue'));
      expect(fixed, isNot(contains('aaa')));
    }
    expect(calls, isEmpty);
    final rejected = await check(
      patch([
        ['{2}', '{7}'],
      ]),
      originals: {1: source, 2: second},
    );
    expect(calls, hasLength(1));
    expect(rejected, isNot(contains('{7}')));
  });
  test('只换一条线的线型，合并后的整图通过核对和渲染，不请求重写', () async {
    const before = '<plot curves={[{fn:x=>x,color:"blue"},x=>-x]}/>\n';
    const old = 'color:"blue"', styled = 'color:"blue",width:4,dashed:true';
    final result = await check(
      patch([
        [old, styled],
      ]),
      edit: before,
    );
    final after = before.replaceFirst(old, styled);
    expect(calls, isEmpty);
    expect(rendered.map((s) => s.trim()), contains(after.trim()));
    expect(result, contains(after));
    expect(result, isNot(contains('guga-patch')));
  });
  test('片段无变化和等价属性均保留原图，不发整图请求', () async {
    for (final e in [
      [
        ['aaa', 'aaa'],
      ],
      [
        ['{2}', '{ 2 }'],
      ],
      [
        ['aaa', 'aaa'],
        ['{2}', '{2}'],
      ],
    ]) {
      final result = await check(patch(e));
      expect(calls, isEmpty);
      expect(result, isNot(contains('图没有变化')));
      expect(result, contains(source));
    }
  });
  test('流式修改和校验显示进度，停止快照只保留获准原图', () async {
    var allowed = true;
    final run = AgentRun('edit')..start();
    final stages = <String>[];
    final reply =
        AgentReply(
            run: run,
            active: () => true,
            publish: (v) => stages.add(v.stage),
          )
          ..configure(question: '修改图1')
          ..edit = (FigureEditTarget(source, () => allowed)..sent = true);
    addTearDown(() {
      reply.close();
      run.finish();
    });
    final text = patch([
      ['aaa', '替换'],
    ]);
    for (final prefix in [
      for (var i = 1; i < 14; i++) text.substring(0, i),
      text.substring(0, text.length - 3),
      text,
    ]) {
      reply.update(Completion()..text = prefix);
      reply.refresh();
      expect(run.view.body, isEmpty);
      expect(stages.last, '正在修改图解');
      expect(reply.visible, '```guga\n$source```');
      allowed = false;
      expect(reply.visible, isEmpty);
      allowed = true;
    }
    final result = await reply.finalize(
      Completion()..text = text,
      question: '修改图1',
      budget: 32000,
      repair: (_) async => fail('不应送修'),
    );
    expect(stages, contains('正在核对图解'));
    expect(result, contains('替换'));
  });
  test('例图改动按完整输出围栏核算', () async {
    final examples = gugaPreviewExamples.toList()
      ..sort(
        (a, b) => estimateTokens(a.source).compareTo(estimateTokens(b.source)),
      );
    for (final (index, color, value) in [
      (0, ['<text>', '<text color="blue">'], ['m = 5', 'm = 6']),
      (
        examples.length ~/ 2,
        ['stroke="#3b82f6"', 'stroke="#7c3aed"'],
        ['2.8', '3.2'],
      ),
      (
        examples.length - 1,
        ['st.i===i?"#2563eb"', 'st.i===i?"#7c3aed"'],
        ['idx=3', 'idx=4'],
      ),
    ]) {
      final sample = examples[index];
      for (final changes in [
        [color],
        [value],
        [color, value],
      ]) {
        var next = sample.source;
        for (final pair in changes) {
          expect(pair.first.allMatches(sample.source), hasLength(1));
          next = next.replaceFirst(pair.first, pair.last);
        }
        final whole = '```guga\n$next```', delta = patch(changes);
        expect(await check(delta, edit: sample.source), whole);
        expect(calls, isEmpty);
        stdout.writeln(
          'cost ${sample.name} ${estimateTokens(whole)}/${estimateTokens(delta)}',
        );
      }
    }
  });
  test('先定位后替换，允许交换、删除，原样保留上下文', () async {
    final result = await check(
      '前\n${patch([
        ['{2}', '{3}'],
        ['aaa', '{2}'],
      ])}\n后',
    );
    expect(
      result,
      '前\n```guga\n${source.replaceFirst("{2}", "{3}").replaceFirst("aaa", "{2}")}```\n后',
    );
    expect(rendered.single, replyBlocks(result).single.source);
    expect(calls, isEmpty);
  });
  test('重复含自重叠、交叠、空串、非精确匹配及坏格式只退一次，禁止补丁套补丁', () async {
    for (final pairs in [
      [
        ['aa', 'b'],
      ],
      [
        ['aaa', 'b'],
        ['aaa</', 'c'],
      ],
      [
        ['', 'p'],
      ],
      [
        ['AAA', 'p'],
      ],
      [
        ['aaa ', 'p'],
      ],
      [
        ['aaa', 3],
      ],
      [],
      ['bad'],
    ]) {
      calls.clear();
      final result = await check(
        patch(pairs),
        response: patch([
          ['aaa', '哈'],
        ]),
      );
      expect(calls, hasLength(1), reason: '$pairs');
      expect(result, contains(source));
      expect(result, isNot(contains('guga-patch')));
    }
  });
  test('没有原件、混入业务协议、多个补丁、引入本机数据不能借补丁改图', () async {
    final valid = patch([
      ['aaa', 'bbb'],
    ]);
    for (final body in [
      await check(valid, edit: null),
      await check('$valid\n$valid'),
      await check('$valid\n```json\n{"courses":[]}\n```'),
      await check(
        patch([
          ['aaa', '<timeline/>'],
        ]),
      ),
    ]) {
      expect(body, isNot(contains('bbb')));
      expect(body, isNot(contains('guga-patch')));
      expect(body, isNot(contains('courses')));
      expect(body, isNot(contains('timeline')));
    }
    expect(calls, isEmpty);
  });
  test('合并后走整图检查和离屏检查，失败保留原图', () async {
    for (final text in ['</title>', '溢出']) {
      calls.clear();
      final result = await check(
        patch([
          ['aaa', text],
        ]),
        reject: '溢出',
      );
      expect(result, contains(source));
      expect(calls, hasLength(1));
    }
    expect(rendered.any((s) => s.contains('溢出')), isTrue);
  });
  test('流式、停止和纯文字同样识别下划线协议', () async {
    final delta = patch([
      ['aaa', 'bbb'],
    ]).replaceFirst('guga-patch', 'guga_patch');
    expect(ReplyProtocol('修改图1').present(delta, streaming: true), isEmpty);
    expect(await check(delta), contains('<text>bbb</text>'));
  });
  test('流式、停止和纯文字不展示补丁，代码举例保留', () {
    final body = patch([
      ['aaa', 'bbb'],
    ]);
    final protocol = ReplyProtocol('修改图1');
    for (final v in [body, body.substring(0, body.length - 4)]) {
      expect(protocol.present('前\n$v', streaming: true), '前\n');
    }
    expect(ReplyProtocol('只要文字').present(body, streaming: false), body);
    final example = '~~~~md\n$body\n~~~~';
    expect(protocol.present(example, streaming: true), example);
  });
}
