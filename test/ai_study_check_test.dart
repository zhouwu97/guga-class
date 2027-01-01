import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/agent_context.dart';
import 'package:guga_schedule/features/ai/agent_reply.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/reply_blocks.dart';
import 'package:guga_schedule/features/ai/model_adapter.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/study/course.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'ai_loopback.dart';

const _old = [
  '白封走哪条路？',
  ['风道', '水道', '山道'],
  2,
  '原解析仅在首稿中',
];
const _new = [
  '红封下一站？',
  ['亭', '桥'],
  1,
  '新解析只供交付',
];
const _first = [
  '一天有多少小时？',
  ['24', '12'],
  0,
  '一天共二十四小时',
];
const _last = [
  '一小时有多少分钟？',
  ['30', '60'],
  1,
  '一小时共六十分钟',
];
const _one = {
  'title': '原题标题',
  'questions': [_old],
};
const _two = {
  'title': '时分',
  'questions': [_first, _last],
};
const _all =
    '[{"id":0,"answers":[2]},{"id":1,"answers":[0]},{"id":2,"answers":[1]}]';
const _differ = '[{"id":0,"answers":[0]}]';
const _pass = '[{"id":0,"answers":[1]}]';
final _rewrite = jsonEncode([
  {'id': 0, 'question': _new},
]);

String _quiz(Data data) => '```guga-study\n${jsonEncode(data)}\n```';

Data _delivered(String text) {
  final source = replyBlocks(text).single.source;
  expect(StudyCourse.parse(source), isNotNull);
  return jsonDecode(source);
}

void main() {
  late ModelLoopback server;
  late HttpClient client;
  late AgentRun run;
  var authorized = true;

  setUp(() async {
    server = await ModelLoopback.start();
    client = HttpOverrides.runWithHttpOverrides(HttpClient.new, LoopbackHttp());
    addTearDown(() => client.close(force: true));
    authorized = true;
  });

  Future<Completion> send({AgentBudget? budget, bool includeTools = false}) {
    run = AgentRun('quiz', budget: budget)..start();
    final reply = includeTools
        ? (AgentReply(run: run, active: () => true, publish: (_) {})
            ..configure(question: '按刚才的规则出题'))
        : null;
    if (reply != null) addTearDown(reply.close);
    if (server.responses) {
      run.adapter = ModelAdapter(server.endpoint, saved: {'responses': true});
    }
    addTearDown(run.finish);
    return runAgent(
      client,
      server.endpoint,
      LocalTerm.create('学期'),
      [
        {'role': 'user', 'content': '沿用云汀驿站规则'},
        {'role': 'assistant', 'content': '已读过信封分拣表'},
        {'role': 'user', 'content': '按刚才的规则出题'},
      ],
      budget: 32000,
      run: run,
      update: reply?.update ?? (_) {},
      onToolRound: reply?.nextRound,
      includeStudyPrefix: reply?.includeStudyPrefix,
      onTool: (_) {},
      sourceCurrent: () => authorized,
    );
  }

  final one = _quiz(_one);
  final two = _quiz(_two);
  const stem = r'读到 "}]}"、[ 和 \\" 时，白封走哪条路？';
  final exam = _quiz({
    'title': '送信整卷',
    'mode': 'exam',
    'questions': [
      [
        stem,
        ..._old.skip(1),
        {
          'hint': '看符号 }、] 和 "。',
          'topic': '标记',
          'miss': ['漏了 [', '误读了 {', ''],
        },
      ],
    ],
  }).replaceFirst('"questions":', '\n  "questions" : ');
  final missingArray = exam.replaceFirst('}]]}\n', '}]}\n');
  final course = _quiz({
    'title': '计时课程',
    'lessons': [
      {
        'title': '日',
        'questions': [_first],
      },
      {
        'title': '时',
        'questions': [_last],
      },
    ],
  }).replaceFirst('guga-study', 'guga_study');
  final missingObject = course.replaceFirst(']}\n```', ']\n```');
  test('本机修复 · 只改末尾右括号，保留转义写法和换行缩进', () {
    final source = jsonEncode(_one).replaceFirst('白', r'\u767d');
    final indented = source.replaceFirst(']]}', ']\r\n  ]\t}\r\n');
    expect(StudyCourse.repairTail(indented), isNull);
    expect(
      StudyCourse.repairTail(indented.replaceFirst(']\t}', '}\t]')),
      indented,
    );
    expect(
      StudyCourse.repairTail(indented.replaceFirst('}\r\n', '}}\r\n')),
      indented,
    );
    for (final suffix in ['', ',{]}', ',']) {
      expect(
        StudyCourse.repairTail(source.replaceFirst(']]}', suffix)),
        isNull,
      );
    }
  });
  for (final responses in [false, true]) {
    final protocol = responses ? 'Responses' : 'Chat';
    test('本机修复 · $protocol 整卷缺 ]、课程缺 }，不补发，核对与读档使用同一份题', () async {
      expect(missingArray, isNot(exam));
      expect(missingObject, isNot(course));
      server
        ..responses = responses
        ..reply('先看题。\n$missingArray\n继续。\n$missingObject\n结尾。');
      if (aiBuiltinEnabled) server.reply(_all);
      final answer = await send();
      final expected = '先看题。\n$exam\n继续。\n$course\n结尾。';
      expect(answer.text, expected);
      expect(
        server.paths,
        List.filled(
          aiBuiltinEnabled ? 2 : 1,
          responses ? '/v1/responses' : '/v1/chat/completions',
        ),
      );
      expect(answer.studyCheck, aiBuiltinEnabled ? [true, true] : null);
      if (aiBuiltinEnabled) {
        final text = server.bodies.last['messages'].last['content'] as String;
        final data = jsonDecode(text.split('\n').last);
        expect(data['questions'], [
          {'id': 0, 'question': stem, 'choices': _old[1]},
          {'id': 1, 'question': _first[0], 'choices': _first[1]},
          {'id': 2, 'question': _last[0], 'choices': _last[1]},
        ]);
      }
      final chat = ChatSession('学期')..record('user', '出题');
      final row = chat.record('assistant', answer.text);
      if (answer.studyCheck != null) row['studyCheck'] = answer.studyCheck;
      final saved = ChatSession.read(jsonDecode(jsonEncode(chat.toJson())));
      expect(saved.messages.last['content'], expected);
      expect(saved.messages.last['studyCheck'], answer.studyCheck);
      final history = saved.outbound().last['content'] as String;
      expect(history, contains('送信整卷'));
      expect(history, contains('计时课程'));
      expect(history, isNot(contains(_old.last as String)));
    });

    test('本机修复 · $protocol 只补发中间缺括号、内容截断、校验失败或围栏未闭合的块', () async {
      final invalid = [
        two.replaceFirst('],["一小时', ',["一小时'),
        two.replaceFirst('],0,', '},0,'),
        one.replaceFirst('"]]}', ']]}'),
        one.replaceFirst('],2,', ']2,'),
        missingArray.replaceFirst('],2,', '],9,'),
        missingArray.substring(0, missingArray.lastIndexOf('\n```')),
      ];
      final good = one.replaceFirst('"title":', '"title" : ');
      final draft = invalid.join('\n');
      final replacement = List.filled(invalid.length, one).join('\n');
      server
        ..responses = responses
        ..reply('$missingArray\n$good\n$draft')
        ..reply(replacement);
      if (aiBuiltinEnabled) {
        server.reply(
          jsonEncode([
            for (var i = 0; i < invalid.length + 2; i++)
              {
                'id': i,
                'answers': [2],
              },
          ]),
        );
      }
      final answer = await send();
      expect(server.bytes, hasLength(aiBuiltinEnabled ? 3 : 2));
      final repair = server.bodies[1]['messages'] as List;
      expect(repair[repair.length - 2]['content'], draft);
      expect(answer.text, '$exam\n$good\n$replacement');
    });
  }

  for (final truncated in [false, true]) {
    test('本机修复 · 额度耗尽时仍能修复，截断响应不修 $truncated', () async {
      server.replies.add((r) {
        r.write(
          server.encode({
            'choices': [
              {
                'finish_reason': truncated ? 'length' : 'stop',
                'message': {'content': missingArray},
              },
            ],
          }),
        );
      });
      final answer = await send(budget: AgentBudget(requestLimit: 1));
      expect(server.bytes, hasLength(1));
      expect(answer.text, truncated ? missingArray : exam);
      expect(
        answer.studyCheck,
        aiBuiltinEnabled && !truncated ? [false] : null,
      );
    });
  }

  test('普通正文、推演和代码示例都不请求核对', () async {
    final text = '这是讲解。\n```trace\n{}\n```\n````markdown\n$one\n````';
    server.reply(text);
    final answer = await send();
    expect(answer.text, text);
    expect(answer.studyCheck, isNull);
    expect(server.bytes, hasLength(1));
  });
  if (!aiBuiltinEnabled) {
    test('商店版收到合格练习也不增加请求', () async {
      server.reply(one);
      final answer = await send();
      expect(answer.text, one);
      expect(answer.studyCheck, isNull);
      expect(server.bytes, hasLength(1));
    });
    return;
  }

  Data payload(int index) {
    final body = server.bodies[index];
    expect(body['tool_choice'], 'none');
    final text = body['messages'].last['content'] as String;
    expect(text, contains('资料'));
    return jsonDecode(text.split('\n').last);
  }

  for (final responses in [false, true]) {
    final protocol = responses ? 'Responses' : 'Chat';
    for (final progress in [false, true]) {
      final channel = progress ? '进度' : '正文';
      test('$protocol 工具前$channel中的解析提示错因不进入续写和核对原始报文', () async {
        const markers = ['explain_5fc8', 'hint_4bb2', 'miss_9783'];
        final quiz = _quiz({
          'title': '独立练习',
          'questions': [
            [
              ..._first.take(3),
              markers[0],
              {
                'hint': markers[1],
                'miss': ['', markers[2]],
              },
            ],
          ],
        });
        server.responses = responses;
        server.replies.add((r) {
          final message = {
            'content': !progress
                ? '条件甲\n$quiz\n组间答案_0184'
                : responses
                ? quiz
                : '',
            if (progress && !responses) 'reasoning_content': quiz,
            'tool_calls': [
              {
                'id': 'calc_9',
                'type': 'function',
                'function': {
                  'name': 'calculate',
                  'arguments': '{"expr":{"op":"add","args":[12,3]}}',
                },
              },
            ],
          };
          final packet = jsonDecode(
            server.encode({
              'choices': [
                {'message': message},
              ],
            }),
          );
          if (responses && progress) {
            packet['output'].first['phase'] = 'commentary';
          }
          r.write(jsonEncode(packet));
        });
        server
          ..reply(one)
          ..reply(
            progress
                ? '[{"id":0,"answers":[2]}]'
                : '[{"id":0,"answers":[0]},{"id":1,"answers":[2]}]',
          );
        final answer = await send(includeTools: true);
        expect(
          server.paths,
          List.filled(3, responses ? '/v1/responses' : '/v1/chat/completions'),
        );
        expect(answer.studyCheck, progress ? [true] : [true, true]);
        expect(answer.text, progress ? one : contains(quiz));
        expect(answer.text, contains(one));
        for (final bytes in server.bytes.skip(1)) {
          final raw = utf8.decode(bytes);
          expect(raw, contains('calc_9'));
          expect(
            raw,
            contains(responses ? 'function_call_output' : 'tool_call_id'),
          );
          for (final marker in markers) {
            expect(raw.contains(marker), isFalse, reason: marker);
          }
        }
        expect(payload(2)['context'], progress ? null : '条件甲');
        expect(utf8.decode(server.bytes[2]), isNot(contains('组间答案_0184')));
      });
    }
  }

  test('多课同题干按本课条件核对，重出和复核只发对应课次并重新编号', () async {
    const a = {'title': '晨班', 'summary': '按蓝线走', 'example': '入口为西门'};
    const b = {'title': '夜班', 'summary': '按红线走', 'example': '入口为东门'};
    final quiz = _quiz({
      'title': '路线课',
      'lessons': [
        for (final lesson in [a, b])
          {
            ...lesson,
            'questions': [
              [
                ..._old,
                {
                  'hint': '课程提示',
                  'topic': '课程考点',
                  'miss': ['错因甲', '错因乙', ''],
                },
              ],
            ],
          },
      ],
    });
    server
      ..reply(quiz)
      ..reply('[{"id":0,"answers":[2]},{"id":1,"answers":[]}]')
      ..reply(_rewrite)
      ..reply(_pass);
    final answer = await send();
    expect(answer.studyCheck, [true]);
    for (final i in [1, 2, 3]) {
      expect(payload(i)['lessons'], [
        if (i == 1)
          {
            ...a,
            'ids': [0],
          },
        {
          ...b,
          'ids': [i == 1 ? 1 : 0],
        },
      ]);
      final raw = utf8.decode(server.bytes[i]);
      for (final secret in [
        _old.last,
        _new.last,
        '课程提示',
        '课程考点',
        '错因甲',
        '错因乙',
      ]) {
        expect(raw, isNot(contains(secret as String)));
      }
    }
  });

  test('多组交叉复核逐行撤题，异常行保留未核对，正常组独立通过', () async {
    server
      ..reply('$one\n$two')
      ..reply(
        '[{"id":0,"answers":[]},{"id":1,"answers":[]},{"id":2,"answers":[]}]',
      )
      ..reply(
        jsonEncode([
          for (final (i, q) in [_new, _last, _first].indexed)
            {'id': i, 'question': q},
        ]),
      )
      ..reply(
        '[{"id":0,"answers":[1]},{"id":1,"answers":[0]},{"id":2,"answers":[99]}]',
      );
    final answer = await send();
    expect(answer.studyCheck, [true, false]);
    final blocks = replyBlocks(answer.text).toList();
    expect(jsonDecode(blocks.first.source)['questions'], [_new]);
    expect(jsonDecode(blocks.last.source)['questions'], [_first]);
    expect(run.studySnapshot!.text, answer.text);
    expect(run.studySnapshot!.checks, [true, false]);
  });

  test('分批耗尽预算时保留后组原题，前组分歧不能回到快照', () async {
    const gap = '前组答案_286c\n```dart\nprint(73562);\n```';
    server
      ..reply('$one\n$gap\n$two')
      ..reply(_differ);
    final answer = await send(budget: AgentBudget(requestLimit: 2));
    expect(server.bytes, hasLength(2));
    expect(payload(1)['questions'], hasLength(1));
    expect(payload(1)['context'], isNull);
    expect(answer.text, endsWith('$gap\n$two'));
    expect(answer.text, isNot(contains(_old.first as String)));
    expect(answer.studyCheck, [false]);
    expect(run.studySnapshot!.text, answer.text);
  });

  test('异常行在前也不影响后续分歧题重出和合格题通过', () async {
    server
      ..reply('$one\n$two')
      ..reply('[{"id":0},{"id":1,"answers":null},{"id":2,"answers":[1]}]')
      ..reply(_rewrite)
      ..reply(_pass);
    final answer = await send();
    expect(payload(2)['questions'].single['question'], _first.first);
    expect(answer.studyCheck, [false, true]);
    expect(answer.text, startsWith('$one\n'));
    expect(jsonDecode(replyBlocks(answer.text).last.source)['questions'], [
      _new,
      _last,
    ]);
  });

  for (final answers in ['[]', '[0,1]', 'null', '[1]', '[0]']) {
    test('原题只改下标必须符合唯一重做答案 $answers，快照与交付一致', () async {
      final changed = [..._old.take(2), 0, '只换下标'];
      server
        ..reply(one)
        ..reply('[{"id":0,"answers":$answers}]')
        ..reply(
          jsonEncode([
            {'id': 0, 'question': changed},
          ]),
        );
      final answer = await send(budget: AgentBudget(requestLimit: 3));
      expect(server.bytes, hasLength(3));
      expect(run.studySnapshot!.text, answer.text);
      if (answers == '[0]') {
        expect(_delivered(answer.text)['questions'], [changed]);
        expect(answer.studyCheck, [false]);
      } else {
        expect(replyBlocks(answer.text), isEmpty);
        expect(answer.studyCheck, isEmpty);
      }
    });
  }

  test('公开思考里复述的练习不提前显示，也不影响正文核对', () async {
    final draft = '只公开开头。\n${one.replaceAll('```', '~~~')}';
    server.replies.add((r) {
      r.write(
        server.encode({
          'choices': [
            {
              'message': {'content': one, 'reasoning_content': draft},
            },
          ],
        }),
      );
    });
    server.reply('[{"id":0,"answers":[2]}]');
    final answer = await send();
    expect(answer.studyCheck, [true]);
    expect(run.state.reasoning, isNot(contains(_old.first as String)));
    expect(utf8.decode(server.bytes.last), isNot(contains('只公开开头')));
  });

  for (final responses in [false, true]) {
    final protocol = responses ? 'Responses' : 'Chat';
    test('$protocol 缺少或写错附加字段只影响对应字段，不触发补发或重出', () async {
      final quiz = _quiz({
        ..._two,
        'questions': [
          _first,
          [
            ..._last,
            {
              'hint': false,
              'topic': '时间换算',
              'miss': ['错因'],
            },
          ],
        ],
      });
      server
        ..responses = responses
        ..reply(quiz)
        ..reply('[{"id":0,"answers":[0]},{"id":1,"answers":[1]}]');
      final answer = await send();
      expect(server.bytes, hasLength(2));
      final guide = server.bodies.first['messages'].first['content'] as String;
      expect(guide, contains('每题必写${AgentContext.studyQuestionFormat}'));
      expect(guide, contains('解析,{"hint":'));
      expect(guide, contains('"topic":'));
      expect(guide, contains('"miss":['));
      expect(guide, contains('不编页码'));
      expect(
        guide,
        contains(
          '用户要互动推演或带着逐步预测时，数据齐全就直接输出含全部步骤的 ```trace 围栏，由卡片逐步提问和揭晓，不改成文字来回问。缺数据才先问。',
        ),
      );
      expect(guide, contains('labels、edges均在每个case内'));
      expect(payload(1)['questions'], hasLength(2));
      expect(answer.studyCheck, [true]);
      final lesson = exerciseBlocks(answer.text).single.course.lessons.single;
      expect(lesson.questions.first.toRow(), _first);
      expect(lesson.questions.last.toRow(), [
        ..._last,
        {'topic': '时间换算'},
      ]);
    });

    test('$protocol 代码题保留完整代码块，排除推演和题后答案', () async {
      const code = '```python\nvalues = [5, 8, 13]\nprint(values[1])\n```';
      const trace = '~~~trace\n{"title":"不要回传的推演"}\n~~~';
      const summary = '总结一下，正确答案是第二项，程序会输出八。';
      final quiz = _quiz({
        'title': '列表访问',
        'questions': [
          [
            '上面这段代码输出什么？',
            ['5', '8', '13'],
            1,
            '下标从零开始。',
          ],
        ],
      });
      final body = '$code\n$trace\n$quiz\n$summary';
      server
        ..responses = responses
        ..reply(body)
        ..reply(_pass);
      final answer = await send();
      expect(answer.text, body);
      expect(answer.studyCheck, [true]);
      expect(payload(1)['context'], code);
      final wire = utf8.decode(server.bytes.last);
      for (final hidden in ['不要回传的推演', '下标从零开始。', summary]) {
        expect(wire, isNot(contains(hidden)));
      }
    });

    test('$protocol 看图题保留两组练习之间的表格和图解，重出和再核对也排除题后总结', () async {
      const table = '|时隙|频道|\n|---|---|\n|2|甲|';
      const figure = '```guga\n<text>时隙 2 的发送方为海燕</text>\n```';
      const summary = '本题总结，海燕占用第二个时隙。';
      final quiz = _quiz({
        'title': '读图',
        'questions': [
          [
            '图里时隙 2 谁在发送？',
            ['海鸥', '海燕'],
            1,
            '图中给出发送方。',
          ],
        ],
      }).replaceFirst('guga-study', 'guga_study');
      server
        ..responses = responses
        ..reply('$one\n$table\n$figure\n$quiz\n$summary')
        ..reply('[{"id":0,"answers":[2]}]')
        ..reply('[{"id":0,"answers":null}]')
        ..reply(_rewrite)
        ..reply(_pass);
      final answer = await send();
      expect(answer.studyCheck, [true, true]);
      expect(answer.text, endsWith(summary));
      expect(server.bytes, hasLength(5));
      expect(payload(1)['context'], isNull);
      expect(payload(1)['questions'], [
        {'id': 0, 'question': _old.first, 'choices': _old[1]},
      ]);
      for (final index in [1, 2, 3, 4]) {
        if (index > 1) expect(payload(index)['context'], '$table\n$figure');
        final wire = utf8.decode(server.bytes[index]);
        if (index == 1) {
          expect(wire, isNot(contains('时隙')));
        }
        for (final hidden in ['原解析仅在首稿中', '图中给出发送方。', summary]) {
          expect(wire, isNot(contains(hidden)));
        }
      }
    });

    test('$protocol 合并核对所有合格题块，资料不含答案、解析或原稿', () async {
      final text =
          '白封按原表走。\n$one\n讲解继续。\n${two.replaceFirst('guga-study', 'guga_study')}';
      server
        ..responses = responses
        ..reply(text)
        ..reply(_all);
      final answer = await send();
      expect(answer.text, text);
      expect(answer.studyCheck, [true, true]);
      expect(run.budget.counts['modelRequests'], 2);
      expect(
        server.paths,
        List.filled(2, responses ? '/v1/responses' : '/v1/chat/completions'),
      );
      final raw = utf8.decode(server.bytes.last);
      for (final value in ['云汀驿站规则', '信封分拣表', '按刚才的规则出题']) {
        expect(raw, contains(value));
      }
      final material = payload(1);
      expect(material.keys, unorderedEquals(['questions', 'context']));
      expect(material['context'], '白封按原表走。');
      expect(material['questions'], [
        for (final (i, q) in [_old, _first, _last].indexed)
          {'id': i, 'question': q[0], 'choices': q[1]},
      ]);
      for (final secret in [
        _one['title'],
        _old.last,
        _first.last,
        _last.last,
      ]) {
        expect(raw, isNot(contains(secret as String)));
      }
    });

    test('$protocol 只重出分歧题，新题独立重做且不携带旧题与重出答案', () async {
      const data = {
        'title': '混合练习',
        'questions': [_first, _old],
      };
      server
        ..responses = responses
        ..reply(_quiz(data))
        ..reply('[{"id":0,"answers":[0]},{"id":1,"answers":[1]}]')
        ..reply(_rewrite)
        ..reply(_pass);
      final answer = await send();
      expect(server.bytes, hasLength(4));
      expect(run.budget.counts['modelRequests'], 4);
      expect(answer.studyCheck, [true]);
      expect(_delivered(answer.text), {
        ...data,
        'questions': [_first, _new],
      });
      final requests = server.bodies;
      String instruction(int index) {
        final messages = requests[index]['messages'] as List;
        return messages[messages.length - 2]['content'] as String;
      }

      for (final index in [1, 3]) {
        final solve = instruction(index);
        expect(solve, contains('所考范围和通常理解'));
        expect(solve, contains('题干给定语境中同样成立才算多解'));
        expect(solve, contains('罕见义项、生僻约定或改变题意'));
        expect(solve, contains('多解列全'));
        expect(solve, contains('条件不足或无法判断返回 null'));
        expect(solve, contains('计算与选项不符时以计算结果为准'));
      }
      expect(instruction(2), contains('每题必写 hint、topic、miss'));
      expect(instruction(2), contains(AgentContext.studyQuestionFormat));
      final repair = utf8.decode(server.bytes[2]);
      expect(repair, contains(_old.first as String));
      expect(repair, isNot(contains(_first.first as String)));
      expect(payload(2)['questions'], [
        {
          'id': 0,
          'question': _old.first,
          'choices': _old[1],
          'original': 2,
          'answers': [1],
        },
      ]);
      expect(payload(3)['questions'], [
        {'id': 0, 'question': _new.first, 'choices': _new[1]},
      ]);
      for (final secret in [_old.first, _old.last, _new.last]) {
        expect(
          utf8.decode(server.bytes.last),
          isNot(contains(secret as String)),
        );
      }
    });

    test('$protocol 重做仅给题面，重出与撤题后各题只保留自己的附加字段', () async {
      const retained = [
        ..._first,
        {
          'hint': '保留的提示',
          'topic': '保留的考点',
          'miss': ['', '保留的错因'],
          'file': 1,
          'page': 2,
        },
      ];
      const outdated = [
        ..._old,
        {
          'hint': '原题提示',
          'topic': '原题考点',
          'miss': ['原题错因甲', '原题错因乙', ''],
          'file': 1,
          'page': 8,
        },
      ];
      const replacement = [
        ..._new,
        {
          'hint': '重出提示',
          'topic': '重出考点',
          'miss': ['重出错因', ''],
          'file': 2,
          'page': 15,
        },
      ];
      const removed = [
        '删除题干',
        ['东', '西'],
        0,
        '解析',
        {
          'hint': '撤题提示',
          'topic': '撤题考点',
          'miss': ['', '撤题错因'],
        },
      ];
      server
        ..responses = responses
        ..reply(
          _quiz({
            'title': '练习',
            'questions': [retained, outdated, _last],
          }),
        )
        ..reply(
          '[{"id":0,"answers":[0]},{"id":1,"answers":[]},{"id":2,"answers":null}]',
        )
        ..reply(
          jsonEncode([
            {'id': 0, 'question': replacement},
            {'id': 1, 'question': removed},
          ]),
        )
        ..reply('[{"id":0,"answers":[1]},{"id":1,"answers":[1]}]');
      final answer = await send();
      expect(answer.studyCheck, [true]);
      expect(_delivered(answer.text)['questions'], [retained, replacement]);
      final first = utf8.decode(server.bytes.first);
      for (final name in ['hint', 'miss', 'topic', 'file', 'page']) {
        expect(first, contains(name));
      }
      for (final (index, items) in [
        (1, [retained, outdated, _last]),
        (3, [replacement, removed]),
      ]) {
        expect(payload(index), {
          'questions': [
            for (final (i, row) in items.indexed)
              {'id': i, 'question': row[0], 'choices': row[1]},
          ],
        });
        final wire = utf8.decode(server.bytes[index]);
        for (final row in [retained, outdated, replacement, removed]) {
          final details = row.last as Map;
          for (final text in [
            details['hint'],
            details['topic'],
            ...details['miss'] as List,
          ]) {
            if (text != '') expect(wire, isNot(contains(text)));
          }
        }
      }
    });
  }

  for (final language in ['', 'json']) {
    test('重做、重出、再重做均接受单层${language.isEmpty ? "无语言" : language}围栏', () async {
      String fenced(String text) => '  ```$language\r\n$text\r\n```\n';
      server
        ..reply(one)
        ..reply(fenced(_differ))
        ..reply(fenced(_rewrite))
        ..reply(fenced(_pass));
      final answer = await send();
      expect(server.bytes, hasLength(4));
      expect(answer.studyCheck, [true]);
      expect(_delivered(answer.text)['questions'], [_new]);
    });
  }

  test('重出结果围栏外有文字时不接纳新题，也不再请求', () async {
    server
      ..reply(one)
      ..reply(_differ)
      ..reply('```json\n$_rewrite\n```\n补充说明');
    final answer = await send();
    expect(server.bytes, hasLength(3));
    expect(replyBlocks(answer.text), isEmpty);
    expect(answer.text, contains('重新出题'));
  });

  test('续写、格式补发后才统一核对，历史中剔除续写前草稿和无效题块', () async {
    const bad = '```guga-study\n{"title":"残缺题块"}\n```';
    server.replies.add((r) {
      r.write(
        server.encode({
          'choices': [
            {
              'finish_reason': 'length',
              'message': {'content': '$one\n', 'reasoning_content': '草稿隐藏推理'},
            },
          ],
        }),
      );
    });
    server
      ..reply(bad)
      ..reply(two)
      ..reply(_all);
    final answer = await send();
    expect(server.bytes, hasLength(4));
    expect(utf8.decode(server.bytes[2]), contains('残缺题块'));
    for (final secret in ['草稿隐藏推理', '原解析仅在首稿中', '残缺题块', '一天共二十四小时']) {
      expect(utf8.decode(server.bytes.last), isNot(contains(secret)));
    }
    expect(answer.text, '$one\n$two');
    expect(answer.studyCheck, [true, true]);
  });

  for (final course in [false, true]) {
    final label = course ? '多课' : '整卷';
    test('$label 再次不一致只撤掉分歧题，删掉空课，保留顺序和其余字段', () async {
      const meta = {
        'title': '课次',
        'minutes': 9,
        'summary': '概述',
        'example': '演示',
      };
      const a = {
        ...meta,
        'questions': [_first],
      };
      const c = {
        'title': '末课',
        'mode': 'exam',
        'questions': [_last],
      };
      const common = {'title': '练习册', 'mode': 'exam'};
      Data data({required bool keep}) => course
          ? {
              ...common,
              'lessons': [a, if (keep) _one, c],
            }
          : {
              ...meta,
              ...common,
              'questions': [_first, if (keep) _old, _last],
            };
      server
        ..reply(_quiz(data(keep: true)))
        ..reply(
          '[{"id":0,"answers":[0]},{"id":1,"answers":[]},{"id":2,"answers":[1]}]',
        )
        ..reply(_rewrite)
        ..reply(_differ);
      final answer = await send();
      expect(server.bytes, hasLength(4));
      expect(_delivered(answer.text), data(keep: false));
      expect(answer.studyCheck, [true]);
    });
  }

  test('无解、多解、无法判断都重出，再不一致时原位说明，不留空卡', () async {
    const wrong =
        '[{"id":0,"answers":[]},{"id":1,"answers":[0,1]},{"id":2,"answers":null}]';
    final quiz = _quiz({
      'title': '题集',
      'questions': [_first, _old, _last],
    });
    server
      ..reply('开头\n$quiz\n结尾')
      ..reply(wrong)
      ..reply(
        jsonEncode([
          for (final i in [0, 1, 2])
            {
              'id': i,
              'question': [
                '新题$i',
                ['甲', '乙'],
                0,
                '新解$i',
              ],
            },
        ]),
      )
      ..reply(wrong);
    final answer = await send();
    expect(server.bytes, hasLength(4));
    expect(replyBlocks(answer.text), isEmpty);
    expect(answer.text, startsWith('开头\n'));
    expect(answer.text, endsWith('\n结尾'));
    expect(answer.text, contains('核对'));
    expect(answer.text, contains('重新出题'));
  });

  test('有限算式逐条验算，合理舍入和无效算式不影响判分，其余冲突重出', () async {
    const third = {
      'op': 'div',
      'args': [1, 3],
    };
    const invalid = {
      'expr': {
        'op': 'eval',
        'args': ['x'],
      },
      'value': -1,
    };
    server
      ..reply(two)
      ..reply(
        jsonEncode([
          {
            'id': 0,
            'answers': [0],
            'checks': [
              {'expr': third, 'value': 0.33},
              {'expr': third, 'value': '0.333'},
              invalid,
            ],
          },
          {
            'id': 1,
            'answers': [1],
            'checks': [
              invalid,
              {'expr': third, 'value': '0.330'},
            ],
          },
        ]),
      )
      ..reply(_rewrite)
      ..reply(_pass);
    final answer = await send();
    expect(server.bytes, hasLength(4));
    expect(payload(2)['questions'].single['mismatch'], isTrue);
    expect(payload(2)['questions'].single['checks'], hasLength(1));
    expect(_delivered(answer.text)['questions'], [_first, _new]);
    expect(run.budget.hasToolAttempts, isFalse);
  });

  const sum = {
    'op': 'add',
    'args': [21, 3],
  };
  const valid = {'expr': sum, 'value': 24};
  const wrong = {'expr': sum, 'value': 23};
  const optional = {
    '空值': null,
    '非数组': wrong,
    '缺字段或非对象': [
      null,
      {'value': 23},
      {'expr': sum},
    ],
    '多字段或非数字': [
      {...wrong, 'more': null},
      {'expr': sum, 'value': 'NaN'},
      {'expr': sum, 'value': false},
    ],
    '带单位': [
      {'expr': sum, 'value': '23 小时'},
    ],
    '第四条不符': [valid, valid, valid, wrong],
  };
  for (final entry in optional.entries) {
    test('可选算式${entry.key}只跳过无效或超额项，正常答案照常通过', () async {
      server
        ..reply(two)
        ..reply(
          jsonEncode([
            {
              'id': 0,
              'answers': [0],
              'checks': entry.value,
            },
            {
              'id': 1,
              'answers': [1],
            },
          ]),
        );
      final answer = await send();
      expect(server.bytes, hasLength(2));
      expect(answer.text, two);
      expect(answer.studyCheck, [true]);
    });
  }

  test('坏算式与超额项不影响前三条内的有效分歧，也不随重出请求回传', () async {
    server
      ..reply(two)
      ..reply(
        jsonEncode([
          {
            'id': 0,
            'answers': [0],
            'checks': null,
          },
          {
            'id': 1,
            'answers': [1],
            'checks': [
              {'expr': sum, 'value': '23 小时'},
              {},
              wrong,
              valid,
            ],
          },
        ]),
      )
      ..reply(_rewrite)
      ..reply('[{"id":0,"answers":[1],"checks":"省略"}]');
    final answer = await send();
    expect(server.bytes, hasLength(4));
    final dispute = payload(2)['questions'].single;
    expect(dispute['mismatch'], isTrue);
    expect(dispute['checks'], [wrong]);
    expect(_delivered(answer.text)['questions'], [_first, _new]);
    expect(answer.studyCheck, [true]);
  });

  const matching = '[{"id":0,"answers":[0]},{"id":1,"answers":[1]}]';
  const wrapped = '```json\n$matching\n```';
  const malformed = {
    '缺题': '[{"id":0,"answers":[1]}]',
    '顺序颠倒': '[{"id":1,"answers":[1]},{"id":0,"answers":[0]}]',
    '围栏前有正文': '核对结果如下。\n$wrapped',
    '围栏后有正文': '$wrapped\n以上是答案。',
    '其他围栏语言': '```dart\n$matching\n```',
    '围栏嵌套': '```\n$wrapped\n```',
    '围栏未闭合': '```json\n$matching',
    '围栏内编号类型错误': '```\n[{"id":0,"answers":[0]},{"id":"1","answers":[1]}]\n```',
    '非 JSON': '结果无法判断',
  };
  for (final entry in malformed.entries) {
    test('核对结果${entry.key}时整份作废，保留原题并标记未经核对', () async {
      server
        ..reply(two)
        ..reply(entry.value);
      final answer = await send();
      expect(server.bytes, hasLength(2));
      expect(answer.text, two);
      expect(answer.studyCheck, [false]);
    });
  }

  for (final entry in const {
    '下标越界': '[{"id":0,"answers":[1]},{"id":1,"answers":[2]}]',
    '额外字段': '[{"id":0,"answers":[1]},{"id":1,"answers":[1],"ok":true}]',
    '缺少答案': '[{"id":0,"answers":[1]},{"id":1}]',
    '重复下标': '[{"id":0,"answers":[1]},{"id":1,"answers":[0,0]}]',
  }.entries) {
    test('第二行${entry.key}且首题通过时原文不变，整卡仍标为未经核对', () async {
      server
        ..reply(two)
        ..reply(entry.value.replaceFirst('"answers":[1]', '"answers":[0]'));
      final answer = await send();
      expect(server.bytes, hasLength(2));
      expect(answer.text, two);
      expect(answer.studyCheck, [false]);
    });
    test('第二行${entry.key}不撤销第一题分歧，额度不足时只留未核对的第二题', () async {
      server
        ..reply(two)
        ..reply(entry.value);
      final answer = await send(budget: AgentBudget(requestLimit: 2));
      expect(server.bytes, hasLength(2));
      expect(_delivered(answer.text), {
        ..._two,
        'questions': [_last],
      });
      expect(answer.studyCheck, [false]);
    });
  }

  for (final timeout in [false, true]) {
    test('核对${timeout ? '超时' : '请求失败'}不重试，保留题目并标记未经核对', () async {
      server.reply(one);
      server.replies.add((r) {
        if (timeout) {
          run.budget.expire();
          r.write(server.encode(ModelLoopback.answer(_differ)));
        } else {
          r.statusCode = 503;
        }
      });
      final answer = await send();
      expect(server.bytes, hasLength(2));
      expect(answer.text, one);
      expect(answer.studyCheck, [false]);
    });
  }

  for (final (name, budget) in [
    ('次数', () => AgentBudget(requestLimit: 1)),
    ('输入', () => AgentBudget(policy: const TaskLimits(input: 49900))),
    ('输出', () => AgentBudget(policy: const TaskLimits(output: 512))),
    (
      '费用',
      () => AgentBudget(
        policy: const TaskLimits(cost: 0.05, inputPrice: 1, outputPrice: 1),
      ),
    ),
  ]) {
    test('首稿耗尽$name预算，不再请求并标记未经核对', () async {
      server.reply(
        one,
        usage: {'prompt_tokens': 49900, 'completion_tokens': 512},
      );
      final answer = await send(budget: budget());
      expect(server.bytes, hasLength(1));
      expect(answer.text, one);
      expect(answer.studyCheck, [false]);
    });
  }

  test('仅余核对额度，已发现分歧的题不能当作未核对交付', () async {
    server
      ..reply(two)
      ..reply('[{"id":0,"answers":[0]},{"id":1,"answers":null}]');
    final answer = await send(budget: AgentBudget(requestLimit: 2));
    expect(server.bytes, hasLength(2));
    expect(_delivered(answer.text)['questions'], [_first]);
    expect(answer.studyCheck, [true]);
  });

  test('重出时服务失败，不能恢复已知有分歧的题', () async {
    server
      ..reply(two)
      ..reply('[{"id":0,"answers":[0]},{"id":1,"answers":null}]');
    server.replies.add((r) => r.statusCode = 503);
    final answer = await send();
    expect(server.bytes, hasLength(3));
    expect(_delivered(answer.text)['questions'], [_first]);
    expect(answer.studyCheck, [true]);
  });

  test('重出只换解析不能恢复原题，其他重出题仍可重新核对', () async {
    server
      ..reply(two)
      ..reply('[{"id":0,"answers":[1]},{"id":1,"answers":null}]')
      ..reply(
        jsonEncode([
          {
            'id': 0,
            'question': [..._first.take(3), '新解析'],
          },
          {'id': 1, 'question': _new},
        ]),
      )
      ..reply(_pass);
    final answer = await send();
    expect(payload(3)['questions'], hasLength(1));
    expect(_delivered(answer.text)['questions'], [_new]);
    expect(answer.studyCheck, [true]);
  });

  test('新题与保留题重名时不破坏同一课的其余题目', () async {
    server
      ..reply(two)
      ..reply('[{"id":0,"answers":[0]},{"id":1,"answers":[]}]')
      ..reply(
        jsonEncode([
          {
            'id': 0,
            'question': [_first.first, ..._new.skip(1)],
          },
        ]),
      )
      ..reply(_pass);
    final answer = await send();
    expect(server.bytes, hasLength(3));
    expect(_delivered(answer.text)['questions'], [_first]);
    expect(answer.studyCheck, [true]);
  });

  test('重出时停止，快照只含已通过的题，迟到的新题不会被采纳或再次发送', () async {
    server
      ..reply(two)
      ..reply('[{"id":0,"answers":[0]},{"id":1,"answers":null}]');
    server.replies.add((r) {
      run.budget.cancel();
      r.write(server.encode(ModelLoopback.answer(_rewrite)));
    });
    await expectLater(send(), throwsA(isA<AiEndpointException>()));
    expect(server.bytes, hasLength(3));
    final snapshot = run.studySnapshot!;
    expect(_delivered(snapshot.text)['questions'], [_first]);
    expect(snapshot.checks, [true]);
  });

  test('第二次核对额度不足，仅有新题的题组标为未经核对', () async {
    server
      ..reply('$one\n$two')
      ..reply(
        '[{"id":0,"answers":[0]},{"id":1,"answers":[0]},{"id":2,"answers":[1]}]',
      )
      ..reply(_rewrite);
    final answer = await send(budget: AgentBudget(requestLimit: 3));
    expect(server.bytes, hasLength(3));
    expect(answer.text, contains(_new.first as String));
    expect(answer.text, isNot(contains(_old.first as String)));
    expect(answer.studyCheck, [false, true]);
  });

  test('核对返回时资料已撤权，拒绝结果并且不发重出请求', () async {
    server.reply(one);
    server.replies.add((r) {
      authorized = false;
      r.write(server.encode(ModelLoopback.answer(_differ)));
    });
    await expectLater(send(), throwsA(isA<AiEndpointException>()));
    expect(server.bytes, hasLength(2));
  });
}
