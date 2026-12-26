import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/reply_protocol.dart';
import 'package:guga_schedule/features/ai/report.dart';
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
    String response = '',
    String? reject,
  }) async {
    final run = AgentRun('local')..start();
    addTearDown(run.finish);
    return checkGugaReply(
      body,
      run: run,
      contextLimit: 32000,
      editSource: edit,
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
    expect(
      ReportWriting.supplement(body.substring(0, body.length - 4)),
      isNull,
    );
    for (final v in [body, body.substring(0, body.length - 4)]) {
      expect(protocol.present('前\n$v', streaming: true), '前');
    }
    expect(ReplyProtocol('只要文字').present(body, streaming: false), isEmpty);
    final example = '~~~~md\n$body\n~~~~';
    expect(protocol.present(example, streaming: true), example);
  });
}
