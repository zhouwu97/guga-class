import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/ask_user.dart';

void main() {
  const chapter = {
    'id': 'c',
    'question': '先学哪章？',
    'options': ['极限', '导数'],
  };
  const method = {
    'id': 'm',
    'question': '怎么学？',
    'multiple': true,
    'options': ['做题', '看书', '讨论'],
  };
  const time = {'id': 't', 'question': '几点开始？'};
  AskRequest ask(List<Object?> rows) => AskRequest.parse({'questions': rows});

  test('120 字题干和 40 字选项可以往返', () {
    final group = ask([
      {
        ...chapter,
        'question': '字' * 120,
        'options': ['字' * 40, '乙'],
      },
    ]);
    final result = group.submit([
      AskAnswer('c', selected: ['字' * 40]),
    ]);
    expect(group.readResult(result.toJson()).encode(), result.encode());
  });

  test('声明只提供提问，题目、选项和答案互不借用可变集合', () {
    final schema = askUserSchema['function'];
    expect(schema['name'], 'ask_user');
    expect(schema['parameters']['additionalProperties'], false);
    final labels = ['甲', '乙'];
    final group = ask([
      {...chapter, 'options': labels},
    ]);
    labels.clear();
    final choices = ['乙'];
    final result = group.submit([AskAnswer('c', selected: choices)]);
    choices.clear();
    expect(result.answers.single.selected, ['乙']);
    expect(() => group.questions.clear(), throwsUnsupportedError);
    expect(
      () => result.answers.single.selected.clear(),
      throwsUnsupportedError,
    );
    expect(AskRequest.parse(group.toJson()).questions.single.options, [
      '甲',
      '乙',
    ]);
  });

  test('拒绝额外载荷、重复题号、歧义选项、超限和类型不对的输入', () {
    for (final bad in [
      null,
      {
        'questions': [chapter],
        'intent': 'approval',
      },
      for (final rows in [
        [],
        [time, time],
        [chapter, method, time, chapter],
        [1],
        [
          {...time, 'id': ' '},
        ],
        [
          {...chapter, 'id': 'x' * 33},
        ],
        [
          {...time, 'question': '字' * 121},
        ],
        [
          {...time, 'multiple': null},
        ],
        [
          {...time, 'multiple': 1},
        ],
        [
          {...time, 'options': null},
        ],
        [
          {
            ...time,
            'options': ['甲'],
          },
        ],
        [
          {
            ...time,
            'options': ['1', '2', '3', '4', '5'],
          },
        ],
        [
          {
            ...time,
            'options': ['甲', ' 甲'],
          },
        ],
        [
          {
            ...time,
            'options': ['甲', ' '],
          },
        ],
        [
          {
            ...time,
            'options': ['甲', '字' * 41],
          },
        ],
        [
          {
            ...time,
            'options': ['甲', 2],
          },
        ],
        [
          {
            ...time,
            'options': [
              '甲',
              {'label': '乙', 'value': '同意'},
            ],
          },
        ],
        [
          {...time, 'action': 'save'},
        ],
        [
          {...time, 'question': 'a${'\u0301' * 4400}'},
        ],
      ])
        {'questions': rows},
    ]) {
      expect(() => AskRequest.parse(bad), throwsFormatException);
    }
  });

  test('逐题覆盖且只交一次，按题目和选项原序编码，保留自填原文', () {
    final group = ask([chapter, method, time]);
    final result = group.submit([
      const AskAnswer('t', custom: ' 8:00\n到 9:00 '),
      const AskAnswer('m', selected: ['看书', '做题'], custom: '再听课'),
      const AskAnswer.skip('c'),
    ]);
    expect(jsonDecode(result.encode()), {
      'status': 'answered',
      'answers': [
        {'id': 'c', 'status': 'skipped', 'selected': []},
        {
          'id': 'm',
          'status': 'answered',
          'selected': ['做题', '看书'],
          'custom': '再听课',
        },
        {
          'id': 't',
          'status': 'answered',
          'selected': [],
          'custom': ' 8:00\n到 9:00 ',
        },
      ],
    });
    expect(
      group.readResult(jsonDecode(result.encode())).encode(),
      result.encode(),
    );
  });

  test('拒绝错题、漏题、重复选择、单选夹带文字、空答和隐藏字段', () {
    final group = ask([chapter]);
    for (final answers in <List<AskAnswer>>[
      [],
      [const AskAnswer.skip('c'), const AskAnswer.skip('c')],
      [const AskAnswer.skip('m')],
      [const AskAnswer('c')],
      [const AskAnswer('c', custom: '  ')],
      [
        const AskAnswer('c', selected: ['极限', '导数']),
      ],
      [
        const AskAnswer('c', selected: ['看书']),
      ],
      [
        const AskAnswer('c', selected: ['极限'], custom: '导数'),
      ],
    ]) {
      expect(() => group.submit(answers), throwsFormatException);
    }
    expect(
      () => ask([method]).submit([
        const AskAnswer('m', selected: ['做题', '做题']),
      ]),
      throwsFormatException,
    );
    expect(
      () => ask([
        method,
        time,
      ]).submit([const AskAnswer.skip('m'), const AskAnswer.skip('m')]),
      throwsFormatException,
    );
    final good = group.submit([const AskAnswer.skip('c')]).toJson();
    for (final bad in [
      {...good, 'status': 'answered'},
      {...good, 'status': 'expired'},
      {...good, 'approved': true},
      {
        ...good,
        'answers': [
          {
            'id': 'c',
            'status': 'skipped',
            'selected': ['极限'],
          },
        ],
      },
      {
        ...good,
        'answers': [
          {'id': 'c', 'status': 'skipped', 'selected': [], 'approval': true},
        ],
      },
    ]) {
      expect(() => group.readResult(bad), throwsFormatException);
    }
  });

  test('自填按可见字符限长，另核对整包字节和宿主凭据', () {
    final group = ask([time]);
    final text = 'e\u0301' * 300;
    expect(
      group.submit([AskAnswer('t', custom: text)]).answers.single.custom,
      text,
    );
    for (final bad in ['${text}x', 'a${'\u0301' * 4400}', '私密值']) {
      expect(
        () => group.submit([
          AskAnswer('t', custom: bad),
        ], containsCredential: (s) => s.contains('私密值')),
        throwsFormatException,
      );
    }
  });

  test('结束不伪造答案，全跳过保留每道题的编号', () {
    final group = ask([chapter, time]);
    final skipped = group.submit([
      const AskAnswer.skip('c'),
      const AskAnswer.skip('t'),
    ]);
    expect(skipped.status, AskStatus.skipped);
    expect(skipped.answers.map((a) => a.id), ['c', 't']);
    for (final status in [
      AskStatus.dismissed,
      AskStatus.expired,
      AskStatus.unavailable,
    ]) {
      expect(jsonDecode(group.end(status).encode()), {
        'status': status.name,
        'answers': [],
      });
    }
    expect(() => group.end(AskStatus.answered), throwsFormatException);
    expect(() => group.end(AskStatus.skipped), throwsFormatException);
  });
}
