import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart' show aiBuiltinEnabled;
import 'package:guga_schedule/features/ai/agent_context.dart';
import 'package:guga_schedule/features/ai/answer.dart' show copyableReply;
import 'package:guga_schedule/features/ai/context_redaction.dart';
import 'package:guga_schedule/features/ai/conversation_search.dart';
import 'package:guga_schedule/features/ai/files/pdf_explanation.dart';
import 'package:guga_schedule/features/ai/history_lookup.dart';
import 'package:guga_schedule/features/ai/research.dart' show SearchPrivacy;
import 'package:guga_schedule/features/ai/session.dart'
    show ChatSession, estimateTokens;
import 'package:guga_schedule/features/ai/study/course.dart';

const _core = [
  '去云岛走哪条路？',
  ['红桥', '蓝桥', '白桥'],
  1,
  '云岛对应蓝桥。',
];
const _details = {
  'hint': '先找图中箭头的朝向。',
  'topic': '路线辨识',
  'miss': ['误看成回程', '', '混淆了起点'],
  'file': 2,
  'page': 12,
};

String _source(List row) => jsonEncode({
  'title': '地图',
  'questions': [row],
});

StudyQuestion _question(List row) =>
    StudyCourse.parse(_source(row))!.lessons.single.questions.single;

void main() {
  if (aiBuiltinEnabled) {
    test('完整版固定提示不挤占小窗口的工具结果和长历史节选', () {
      // 同样的字符数可能有不同的选窗开销，两种前缀都要守住原有余量。
      for (final (compact, chars, tokens) in [
        (false, 10036, 5674),
        (true, 3742, 2852),
      ]) {
        final prompt =
            AgentContext.header(compact: compact)['content'] as String;
        expect(prompt.length, lessThanOrEqualTo(chars));
        expect(estimateTokens(jsonEncode(prompt)), lessThanOrEqualTo(tokens));
      }
    });
  }

  test('四项题和可选第五项都可读，合法字段单独保留', () {
    expect(_question(_core).toRow(), _core);
    expect(_question([..._core, _details]).toRow(), [..._core, _details]);
    for (final entry in _details.entries) {
      final row = [
        ..._core,
        {entry.key: entry.value},
      ];
      expect(_question(row).toRow(), row);
    }
    for (final extra in [
      null,
      false,
      '备注',
      {},
      {'unknown': 1},
    ]) {
      expect(_question([..._core, extra]).toRow(), _core);
    }
    final max = {
      'hint': '字' * 120,
      'topic': '点' * 16,
      'miss': ['错' * 30, '', '误' * 30],
    };
    expect(_question([..._core, max]).toRow(), [..._core, max]);
  });

  test('练习卡回归 · 合法 JSON 第五项嵌套下一题不能被吞掉', () {
    final nested = _source([
      ..._core,
      [
        '回程走哪条路？',
        ['红桥', '蓝桥'],
        0,
        '红桥是回程。',
      ],
    ]);
    expect(StudyCourse.parse(nested), isNull);
    expect(StudyCourse.repairTail(nested), isNull);
    expect(StudyCourse.parse(_source([..._core, []])), isNull);
    expect(_question([..._core, 42]).toRow(), _core);
  });

  final invalid = {
    'hint': ['字' * 121, ' ', 99],
    'topic': [
      '字' * 17,
      '',
      ['甲'],
    ],
    'miss': [
      '错了',
      ['长度不符', ''],
      ['过长', '', '字' * 31],
      ['错误', '正确项非空', '错误'],
      [false, '', '类型错误'],
      ['空白', '', ' '],
    ],
    'file': [0, -1, 2.5, '2', 11],
    'page': [0, -1, 3.5, '3', 201],
  };
  for (final entry in invalid.entries) {
    test('可选字段 ${entry.key} 无效时不丢失其余字段', () {
      final keep = {..._details}..remove(entry.key);
      for (final value in [...entry.value, null]) {
        final q = _question([
          ..._core,
          {..._details, entry.key: value},
        ]);
        expect(q.toRow(), [..._core, keep], reason: '$value');
      }
    });
  }

  test('附加字段不能使题目越界、重复选项、空文本或多余项通过校验', () {
    for (final (i, bad) in [
      (0, ''),
      (1, ['甲', '甲']),
      (2, 3),
      (2, 1.5),
      (3, ' '),
    ]) {
      final row = [..._core, _details]..[i] = bad;
      expect(StudyCourse.parse(_source(row)), isNull);
    }
    expect(StudyCourse.parse(_source([..._core, _details, {}])), isNull);
  });

  test('历史、复制、检索、题面引用与课后追问都不带提示和错因', () async {
    final source = _source([..._core, _details]);
    final answer = '先看地图。\n```guga-study\n$source\n```';
    final session = ChatSession('term')
      ..record('user', '帮我复习')
      ..record('assistant', answer);
    final book = StudyBook(StudyCourse.parse(source)!)..choose(0, 0, 0);
    final chapter = book.chapters.single;
    final prompt = chapter.lesson.questions.single.prompt;
    final search = await ConversationSearch.build([session]);
    expect(search.matches(session, '先看地图'), isTrue);
    expect(jsonDecode(prompt), {'question': _core[0], 'choices': _core[1]});
    for (final hidden in ['箭头的朝向', '误看成回程', '混淆了起点']) {
      expect(search.matches(session, hidden), isFalse);
      for (final text in [
        copyableReply(answer),
        ContextRedaction({}, SearchPrivacy()).prose(answer),
        historyProse(answer).join('\n'),
        session.outbound().last['content'] as String,
        pdfExplanation(answer, const [], followUp: true)!,
        book.outline(),
        chapter.quote('地图', 0, hint: true),
        chapter.quote('地图', 0, hint: false),
        chapter.similar(0),
        chapter.followUp('地图'),
        chapter.nextLessonDraft,
      ]) {
        expect(text, isNot(contains(hidden)));
      }
    }
  });
}
