import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/ai/context_redaction.dart';
import 'package:guga_schedule/features/ai/conversation_search.dart';
import 'package:guga_schedule/features/ai/generative_ui/figure_context.dart';
import 'package:guga_schedule/features/ai/history_lookup.dart';
import 'package:guga_schedule/features/ai/plain_reply.dart';
import 'package:guga_schedule/features/ai/reply_protocol.dart';
import 'package:guga_schedule/features/ai/research.dart' show SearchPrivacy;
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/study/course.dart';

const _title = '琥珀换位';
const _source =
    '''
{
  "title":"$_title","kind":"array","parameter":"隐藏参数",
  "cases":[{"name":"隐藏场景","initial":["隐藏输入","乙"],
    "steps":[{"ask":"隐藏问题","choices":["隐藏选项","乙"],"answer":0,
      "values":["乙","隐藏结果"],"active":[0,1],"why":"隐藏解析"}]}]
}''';
const _block = '```trace\n$_source\n```';
const _answer = '前段讲解\n$_block\n后续建议';

void _check(String text, {bool title = true}) {
  expect(text, contains('交互推演'));
  expect(text, title ? contains(_title) : isNot(contains(_title)));
  for (final token in ['隐藏', 'answer', 'trace', 'cases', 'steps']) {
    expect(text, isNot(contains(token)), reason: token);
  }
}

void main() {
  final redaction = ContextRedaction({}, SearchPrivacy());

  testWidgets('关闭可视化、停止或未完整生成的推演不能操作，不留源码和分享入口', (t) async {
    final protocol = ReplyProtocol('请演示');
    final incomplete = _block.substring(0, _block.length - 3);
    for (final s in [_block, incomplete]) {
      expect(plainReply(s), isNot(contains('隐藏')));
      expect(plainReply(s, streaming: true), isNot(contains('隐藏')));
      expect(protocol.present(s, streaming: true), '正在整理推演…');
    }
    expect(protocol.present(incomplete, streaming: false), contains('请重试'));
    expect(protocol.present(_block, streaming: false), _block);
    var mounts = 0;
    for (final sample in [
      (text: _block, visualize: false, stopped: false, streaming: false),
      (text: _block, visualize: true, stopped: true, streaming: false),
      (text: _block, visualize: true, stopped: false, streaming: true),
      (text: incomplete, visualize: true, stopped: false, streaming: false),
      (text: _block, visualize: true, stopped: false, streaming: false),
    ]) {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Answer(
              sample.text,
              visualization: sample.visualize,
              stopped: sample.stopped,
              streaming: sample.streaming,
              traceBuilder: (s, i) {
                mounts++;
                return const Text('已挂载');
              },
            ),
          ),
        ),
      );
      expect(find.textContaining('隐藏', findRichText: true), findsNothing);
      expect(find.byType(CodeCard), findsNothing);
      expect(find.byType(PageCard), findsNothing);
      expect(
        mounts,
        sample.visualize &&
                !sample.stopped &&
                !sample.streaming &&
                sample.text == _block
            ? 1
            : 0,
      );
    }
  });

  test('有效推演只复制、回查和索引标题，保留相邻正文与原卡片', () async {
    final session = ChatSession('term')
      ..record('user', '举个例子')
      ..record('assistant', _answer);
    for (final projected in [
      copyableReply(_answer),
      withoutDataFigures(_answer),
      redaction.prose(_answer),
      historyProse(_answer).join('\n'),
      session.outbound().last['content'] as String,
    ]) {
      _check(projected);
      expect(projected, contains('前段讲解'));
      expect(projected, contains('后续建议'));
    }
    final search = await ConversationSearch.build([session]);
    expect(search.matches(session, _title), isTrue);
    expect(search.matches(session, '后续建议'), isTrue);
    for (final token in ['隐藏', 'answer', 'steps']) {
      expect(search.matches(session, token), isFalse);
    }
    expect(session.messages.last['content'], _answer);
  });

  test('未闭合、无效和截断的推演不显示标题、原文或答案', () async {
    for (final block in [
      '```trace\n$_source',
      '~~~TRACE\r\n$_source\r\n~~',
      _block.replaceFirst('"answer":0', '"answer":99'),
      _block.replaceFirst('"title"', '"version":2,"title"'),
      '```trace\n{"title":"$_title","steps":["隐藏结果"]\n```',
    ]) {
      final session = ChatSession('term')
        ..record('user', '举个例子')
        ..record('assistant', block);
      expect(hasStudyBlock(block), isTrue);
      for (final projected in [
        copyableReply(block),
        redaction.prose(block),
        historyProse(block).join('\n'),
        session.outbound().last['content'] as String,
      ]) {
        _check(projected, title: false);
      }
      final search = await ConversationSearch.build([session]);
      expect(search.matches(session, _title), isFalse);
      expect(search.matches(session, '隐藏'), isFalse);
    }
  });

  test('重建图解读数、压缩与保留问答的副本都隔离推演内容', () {
    const mixed = '```guga-ui\n{}\n```\n$_answer';
    _check(figureContext(mixed, onReading: (_) {}));
    _check(figureContext(mixed, hideFigures: true), title: false);
    final session = ChatSession('term')
      ..record('user', '一起推演')
      ..record('assistant', _answer);
    _check(
      session.historyRows(visualization: false).last.row['content'] as String,
      title: false,
    );
    session.compact(2, _answer, pairs: [0]);
    final rows = session.outbound();
    _check(rows.first['content'] as String, title: false);
    _check(rows.last['content'] as String);
    expect(session.messages.last['content'], _answer);
  });

  test('保留普通代码示例和用户原话，分离同条消息的课程、推演与正文', () {
    const code = '````markdown\n$_block\n````';
    expect(hasStudyBlock(code), isFalse);
    expect(copyableReply(code), code);
    expect(studyHistory(code, titles: true), code);
    final session = ChatSession('term')
      ..record('user', _block)
      ..record('assistant', '普通回复');
    expect(session.outbound().first['content'], _block);

    const course =
        '```guga-study\n'
        '{"title":"文法","questions":[["题干",["甲","乙"],1,"隐藏解析"]]}\n```';
    const mixed = '$course\n$_block\n~~~TRACE\n$_source\n~~~';
    final history = studyHistory(mixed, titles: true);
    _check(history);
    expect(_title.allMatches(history), hasLength(2));
    expect(history, contains('文法'));
    _check(copyableReply(mixed));
    _check(studyHistory(mixed, titles: false), title: false);
  });
}
