import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/ai_import.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/agent_actions.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/plans/study_plan_model.dart';
import 'package:guga_schedule/features/ai/process_step.dart';
import 'package:guga_schedule/features/ai/security/capabilities.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/skills.dart';
import 'package:guga_schedule/features/ai/tools.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'ai_loopback.dart';
import 'fixtures/ai_layers.dart';

/// 开学在上周一，今天总在学期内。
LocalTerm _term() {
  final today = schoolToday();
  final monday = DateTime(
    today.year,
    today.month,
    today.day - today.weekday - 6,
  );
  final t = Workbook.initial().active
    ..start = monday
    ..weeks = 20;
  t.saveManual((
    name: '线性代数',
    weekday: 1,
    startSection: 1,
    endSection: 2,
    weeks: [for (var i = 1; i <= 18; i++) i],
    teacher: '王老师',
    location: '一教101',
    note: null,
  ));
  return t;
}

class _Host {
  _Host([this.reply = ActionReply.applied]);
  LocalTerm term = _term();
  ActionReply reply;
  final asked = <List<AiChange>>[];
  final plans = <StudyPlan>[];
  Future<void> Function()? wait;

  bool failListing = false;
  final saved = <StudyPlan>[];
  late final actions = AgentActions(
    read: () => term,
    plans: () => failListing ? throw StateError('计划库细节') : saved,
    confirmChanges: (items) async {
      asked.add(items);
      await wait?.call();
      if (reply == ActionReply.applied) {
        final next = LocalTerm.read(term.toJson());
        for (final item in items) {
          item.applyTo(next);
        }
        term = next;
      }
      return (
        reply: reply,
        applied: reply == ActionReply.applied ? items : <AiChange>[],
        term: term,
      );
    },
    confirmPlan: (plan) async {
      plans.add(plan);
      return (reply: reply, plan: reply == ActionReply.applied ? plan : null);
    },
  );

  Future<Data> change(Data args) async =>
      jsonDecode(await actions.submitChanges(args, allowed: (_) => true));
  Future<Data> plan(Data args) async =>
      jsonDecode(await actions.submitPlan(args));
}

/// 第 [failAt] 次建立连接时失败一次。
class _Flaky extends Fake implements HttpClient {
  _Flaky(this.inner, this.failAt);
  final HttpClient inner;
  final int failAt;
  int tries = 0;
  @override
  Future<HttpClientRequest> postUrl(Uri url) {
    if (++tries == failAt) throw const SocketException('连接被重置');
    return inner.postUrl(url);
  }

  @override
  void close({bool force = false}) => inner.close(force: force);
}

const _move = {
  'courses': [
    {
      'op': 'move',
      'name': '线性代数',
      'weekday': 1,
      'weeks': [3],
      'start_section': 1,
      'to_weekday': 3,
      'to_start_section': 3,
    },
  ],
};

void main() {
  test('限额前后完全相同的课程、考试、计划只确认一次', () async {
    final host = _Host();
    final add = {
      'courses': [
        {
          'name': '高数',
          'weekday': 2,
          'start_section': 3,
          'end_section': 4,
          'weeks': [2, 3],
        },
      ],
      'exams': [
        {'name': '高数', 'date': '2030-03-21', 'start': '09:00', 'end': '11:00'},
      ],
    };
    expect((await host.change(add))['status'], 'applied');
    host.actions.beginTurn();
    for (final key in add.keys) {
      final result = await host.change({key: add[key]});
      expect(result['status'], 'exists');
      expect(result['message'], contains('已经有了'));
      expect(result, isNot(contains('error')));
    }
    expect(host.asked, hasLength(1));
    final plan = {
      'title': '备考',
      'days': 7,
      'tasks': [
        {'subject': '高数', 'title': '做题', 'minutes': 15},
      ],
    };
    expect((await host.plan(plan))['status'], 'saved');
    host.saved.add(host.plans.single);
    host.actions.beginTurn();
    final result = await host.plan(plan);
    expect(result['status'], 'exists');
    expect(result['message'], contains('已经有了'));
    expect(result, isNot(contains('error')));
    expect(host.plans, hasLength(1));
  });
  group('动手工具', () {
    test('同意后返回实际改了什么，后续查询用新课表', () async {
      final host = _Host();
      final result = await host.change(_move);
      expect(result['status'], 'applied');
      expect(result['applied'].single, contains('线性代数'));
      expect(result['new_conflicts'], isEmpty);
      expect(host.actions.term.overrides, hasLength(1));
    });

    test('写错时退回原因，不打扰用户', () async {
      final host = _Host();
      for (final bad in [
        {
          'courses': [
            {
              'op': 'move',
              'name': '高等数学',
              'weekday': 1,
              'weeks': [3],
            },
          ],
        },
        {
          'courses': [
            {'op': 'cancel', 'name': '线性代数', 'date': '2020-01-01'},
          ],
        },
        <String, dynamic>{},
      ]) {
        final result = await host.change(bad);
        expect(result['error'], isA<String>(), reason: '$bad');
      }
      expect(host.asked, isEmpty);
    });

    test('调过的、停掉的、换过教室的都能恢复原样', () async {
      for (final (change, back) in [
        // 用调整后的时间找。
        (
          _move,
          {
            'op': 'restore',
            'name': '线性代数',
            'weekday': 3,
            'weeks': [3],
          },
        ),
        // 停掉的课已经不在课表里，用原来的时间找。
        (
          {
            'courses': [
              {
                'op': 'cancel',
                'name': '线性代数',
                'weekday': 1,
                'weeks': [3],
              },
            ],
          },
          {
            'op': 'restore',
            'name': '线性代数',
            'weekday': 1,
            'weeks': [3],
          },
        ),
        (
          {
            'courses': [
              {
                'op': 'move',
                'name': '线性代数',
                'weekday': 1,
                'weeks': [3],
                'location': '二教305',
              },
            ],
          },
          {
            'op': 'restore',
            'name': '线性代数',
            'weekday': 1,
            'weeks': [3],
          },
        ),
      ]) {
        final host = _Host();
        final before = jsonEncode(host.term.toJson()['overrides']);
        expect((await host.change(change))['status'], 'applied');
        expect(host.term.overrides, hasLength(1));
        final result = await host.change({
          'courses': [back],
        });
        expect(result['status'], 'applied', reason: '$result');
        expect(result['applied'].single, contains('恢复原安排'));
        expect(jsonEncode(host.term.toJson()['overrides']), before);
      }
    });

    test('只恢复说到的那一周，没调过的不能恢复', () async {
      final host = _Host();
      await host.change({
        'courses': [
          {
            'op': 'cancel',
            'name': '线性代数',
            'weekday': 1,
            'weeks': [3, 4],
          },
        ],
      });
      await host.change({
        'courses': [
          {
            'op': 'restore',
            'name': '线性代数',
            'weekday': 1,
            'weeks': [3],
          },
        ],
      });
      expect(host.term.overrides.single.affectedWeeks, {4});
      final none = await host.change({
        'courses': [
          {
            'op': 'restore',
            'name': '线性代数',
            'weekday': 1,
            'weeks': [3],
          },
        ],
      });
      expect(none['error'], contains('没有调整过'));
    });

    test('不同意、没回应、写入失败都说清楚没有改', () async {
      for (final (reply, key) in [
        (ActionReply.declined, 'status'),
        (ActionReply.unanswered, 'status'),
        (ActionReply.failed, 'error'),
      ]) {
        final host = _Host(reply);
        final result = await host.change(_move);
        expect(result[key], isNotNull, reason: '$reply');
        expect(result['status'], isNot('applied'));
        expect(host.term.overrides, isEmpty);
      }
    });

    test('超出本轮权限不弹确认', () async {
      final host = _Host();
      final result = jsonDecode(
        await host.actions.submitChanges(_move, allowed: (_) => false),
      );
      expect(result['error'], contains('不能做这类修改'));
      expect(host.asked, isEmpty);
    });

    test('参数说明只开放本轮允许的操作', () {
      List ops(Set<ChangeKind> kinds, String key) => AgentActions.changeSchema(
        kinds,
      )['function']['parameters']['properties'][key]['items']['properties']['op']['enum'];
      expect(ops({ChangeKind.adjustCourse}, 'courses'), [
        'move',
        'cancel',
        'restore',
        'delete',
      ]);
      expect(ops({ChangeKind.addExam}, 'exams'), ['add']);
      expect(
        AgentActions.changeSchema({
          ChangeKind.addExam,
        })['function']['parameters']['properties'].keys,
        ['exams'],
      );
    });
  });

  group('复习计划', () {
    final tomorrow = calendarDate(schoolToday().add(const Duration(days: 1)));

    test('没写时间的自动排进空档，写了时间的照用户的来', () async {
      final host = _Host();
      final result = await host.plan({
        'title': '期末复习',
        'days': 7,
        'tasks': [
          {'subject': '线代', 'title': '第一章', 'minutes': 90},
          {
            'subject': '英语',
            'title': '背单词',
            'minutes': 30,
            'date': tomorrow,
            'start': '19:00',
          },
        ],
      });
      expect(result['status'], 'saved');
      expect(result['tasks'], contains(contains('$tomorrow 19:00–19:30 英语')));
      expect(host.plans.single.tasks.every((t) => t.hasValidSlot), isTrue);
      expect(detectStudyPlanConflicts(host.plans.single, host.term), isEmpty);
    });

    test('只写日期就在那天找空档，同一天的不重叠', () async {
      final host = _Host();
      final days = [
        for (var i = 1; i <= 3; i++)
          calendarDate(schoolToday().add(Duration(days: i))),
      ];
      final result = await host.plan({
        'title': '每天一小时',
        'days': 4,
        'tasks': [
          for (final day in days)
            {'subject': '线代', 'title': day, 'minutes': 60, 'date': day},
          {'subject': '英语', 'title': '听力', 'minutes': 30, 'date': days.first},
        ],
      });
      expect(result['status'], 'saved', reason: '$result');
      final tasks = host.plans.single.tasks;
      expect(
        tasks.where((t) => t.subject == '线代').map((t) => t.date).toSet(),
        days.toSet(),
      );
      expect(detectStudyPlanConflicts(host.plans.single, host.term), isEmpty);
      final full = await host.plan({
        'title': '塞满',
        'days': 4,
        'tasks': [
          for (var i = 0; i < 2; i++)
            {
              'subject': '线代',
              'title': '$i',
              'minutes': 600,
              'date': days.first,
            },
        ],
      });
      expect(full['error'], contains('放不下'));
    });

    test('放不下、撞课、过去的日期都退回，不打扰用户', () async {
      final host = _Host();
      final monday = host.term.start;
      final next = DateTime(monday.year, monday.month, monday.day + 14);
      for (final (tasks, reason) in [
        (
          [
            for (var i = 0; i < 30; i++)
              {'subject': '线代', 'title': '第 $i 遍', 'minutes': 600},
          ],
          '放不下',
        ),
        (
          [
            {
              'subject': '线代',
              'title': '撞课',
              'minutes': 60,
              'date': calendarDate(next),
              'start': host.term.starts.first,
            },
          ],
          '冲突',
        ),
        (
          [
            {
              'subject': '线代',
              'title': '过去',
              'minutes': 60,
              'date': '2020-01-01',
              'start': '09:00',
            },
          ],
          '已经过去',
        ),
        (
          [
            {
              'subject': '线代',
              'title': '今天零点',
              'minutes': 5,
              'date': calendarDate(schoolToday()),
              'start': '00:00',
            },
          ],
          '已经过去',
        ),
      ]) {
        final result = await host.plan({
          'title': '复习',
          'days': 3,
          'tasks': tasks,
        });
        expect(result['error'], contains(reason));
      }
      expect(host.plans, isEmpty);
    });
  });

  test('能看到已有计划，修改时保留已完成的，不和别的计划撞时间', () async {
    final host = _Host();
    final day = calendarDate(schoolToday().add(const Duration(days: 2)));
    Future<StudyPlan> make(String subject, String start) async {
      final result = await host.plan({
        'title': '$subject 复习',
        'days': 7,
        'tasks': [
          for (final (i, title) in ['一', '二'].indexed)
            {
              'subject': subject,
              'title': title,
              'minutes': 60,
              'date': day,
              'start': i == 0 ? start : '21:00',
            },
        ],
      });
      expect(result['status'], 'saved', reason: '$result');
      return host.plans.last;
    }

    final first = await make('线代', '19:00');
    final done = first.copyWith(
      tasks: [first.tasks.first.copyWith(completed: true), first.tasks.last],
    );
    host.saved.add(done);
    final list = jsonDecode(host.actions.listPlans())['plans'] as List;
    expect(list.single['id'], done.id);
    expect(list.single['remaining'], 0);
    final detail = jsonDecode(host.actions.listPlans({'plan_id': done.id}));
    expect(list.single, detail);
    expect(detail['tasks'].map((t) => t['done']), [true, false]);

    final result = await host.plan({
      'plan_id': done.id,
      'title': '线代 复习',
      'days': 7,
      'tasks': [
        {
          'subject': '线代',
          'title': '二',
          'minutes': 60,
          'date': day,
          'start': '20:00',
        },
      ],
    });
    expect(result['status'], 'saved');
    final next = host.plans.last;
    expect(next.id, done.id);
    expect(next.tasks.map((t) => (t.id, t.completed, t.start)), [
      (first.tasks.first.id, true, '19:00'),
      (first.tasks.last.id, false, '20:00'),
    ]);

    // 另起一份计划不能占用已有计划的时间。
    final clash = await host.plan({
      'title': '英语',
      'days': 7,
      'tasks': [
        {
          'subject': '英语',
          'title': '听力',
          'minutes': 30,
          'date': day,
          'start': '21:15',
        },
      ],
    });
    expect(clash['error'], contains('冲突'));
    final missing = await host.plan({
      'plan_id': '不存在',
      'title': '英语',
      'days': 1,
      'tasks': [
        {'subject': '英语', 'title': '听力', 'minutes': 30},
      ],
    });
    expect(missing['error'], contains('没有这份计划'));
  });

  test('任务清单只收规范的步骤', () {
    expect(
      AgentActions.readSteps([
        {'title': '查考试', 'status': 'done'},
        {'title': '排复习', 'status': 'doing'},
      ])!.map((s) => s.status),
      [TaskStatus.done, TaskStatus.doing],
    );
    for (final bad in [
      null,
      [],
      [
        {'title': '', 'status': 'done'},
      ],
      [
        {'title': '查考试', 'status': '完成'},
      ],
      [
        for (var i = 0; i < 13; i++) {'title': '$i', 'status': 'todo'},
      ],
    ]) {
      expect(AgentActions.readSteps(bad), isNull, reason: '$bad');
    }
  });

  testWidgets('等用户确认时不计时，之后按剩余时间重新算', (tester) async {
    final budget = AgentBudget(deadline: const Duration(minutes: 3));
    var fired = 0;
    final watch = budget.watch(() => fired++);
    addTearDown(watch.cancel);
    final gate = Completer<void>();
    unawaited(budget.hold(() => gate.future));
    await tester.pump(const Duration(minutes: 10));
    expect(fired, 0);
    expect(budget.active, isTrue);
    gate.complete();
    await tester.pump(const Duration(seconds: 2));
    expect(fired, 0);
    await tester.pump(const Duration(minutes: 4));
    expect(fired, 1);
  });

  group('工具循环', () {
    Future<(Completion, AgentRun, _Host, ModelLoopback)> play(
      void Function(ModelLoopback) script, {
      String text = '第三周周一的线代调到周三',
      ActionReply reply = ActionReply.applied,
      bool actions = true,
      AgentBudget? budget,
      Future<void> Function()? wait,
      void Function(Completion)? update,
      void Function(String?)? onDisclosure,
      String? previousNote,
      void Function(_Host)? prepare,
    }) async {
      final host = _Host(reply)..wait = wait;
      prepare?.call(host);
      final model = await HttpOverrides.runWithHttpOverrides(
        ModelLoopback.start,
        LoopbackHttp(),
      );
      script(model);
      final run = AgentRun('s', budget: budget)..start();
      // 组件测试的环境会拦下网络，本机服务要用真实客户端。
      final client = LoopbackHttp().createHttpClient(null);
      addTearDown(() => client.close(force: true));
      final answer = await HttpOverrides.runWithHttpOverrides(
        () => runAgent(
          client,
          model.endpoint,
          host.term,
          [
            {'role': 'user', 'content': text},
          ],
          update: update ?? (_) {},
          onDisclosure: onDisclosure,
          previousNote: previousNote,
          onTool: (_) {},
          budget: 32000,
          run: run,
          actions: actions ? host.actions : null,
        ),
        LoopbackHttp(),
      );
      return (answer, run, host, model);
    }

    List<String> offered(ModelLoopback model, int i) => [
      for (final t in model.bodies[i]['tools'] as List? ?? const [])
        t['function']['name'] as String,
    ];

    for (final n in [40, 41]) {
      test('补1 全部计划合计$n项时列表按总量选择是否直接带任务', () async {
        final plans = [
          for (final size in [19, n - 19])
            StudyPlan.create(
              workspaceId: 't',
              title: '复习$size',
              startDate: '2026-03-01',
              endDate: '2026-03-09',
              tasks: [
                for (var j = 0; j < size; j++)
                  StudyTask.create(subject: '数学', title: '题$j'),
              ],
            ),
        ];
        final (_, run, host, m) = await play((m) {
          m
            ..tool('get_study_plans', {})
            ..reply('两份计划。');
        }, prepare: (h) => h.saved.addAll(plans));
        expect(m.bodies, hasLength(2));
        final result = jsonDecode(m.bodies.last['messages'].last['content']);
        expect(result['total'], 2);
        expect(run.state.processSteps.single.count, '2 份');
        for (final (i, p) in plans.indexed) {
          final row = result['plans'][i];
          expect(row['task_count'], p.tasks.length);
          if (n == 40) {
            expect(row, jsonDecode(host.actions.listPlans({'plan_id': p.id})));
            expect(row['remaining'], 0);
          } else {
            expect(row, isNot(contains('tasks')));
            expect(row, isNot(contains('remaining')));
          }
        }
      }, skip: !aiBuiltinEnabled);
    }

    test('列出全部计划后用第六份编号取详情，标明未列任务', () async {
      final plans = [
        for (var i = 1; i <= 6; i++)
          StudyPlan.create(
            workspaceId: 't',
            title: '计划$i',
            startDate: '2026-03-01',
            endDate: '2026-03-09',
            tasks: [
              for (var j = 0; j < 43; j++)
                StudyTask.create(subject: '数学', title: '题$j'),
            ],
          ),
      ];
      final (_, run, host, model) = await play((m) {
        m
          ..tool('get_study_plans', {})
          ..tool('get_study_plans', {'plan_id': plans.last.id})
          ..reply('还剩三项未列出。');
      }, prepare: (h) => h.saved.addAll(plans));
      final rows = [
        for (final m in model.bodies.last['messages'] as List)
          if (m['role'] == 'tool') jsonDecode(m['content']),
      ];
      expect(rows.first['total'], 6);
      expect(
        (rows.first['plans'] as List).map((p) => p['id']),
        plans.map((p) => p.id),
      );
      expect(rows.first['plans'].last['task_count'], 43);
      expect(rows.last['id'], plans.last.id);
      expect(rows.last['tasks'], hasLength(40));
      expect(rows.last['remaining'], 3);
      expect(
        jsonDecode(host.actions.listPlans({'plan_id': 'unknown'})),
        contains('error'),
      );
      final tail = jsonDecode(
        host.actions.listPlans({'plan_id': plans.last.id, 'offset': 40}),
      );
      expect(tail['tasks'], hasLength(3));
      expect(tail['remaining'], 0);
      expect(run.state.processSteps.map((s) => s.count), ['6 份', '40 项']);
    }, skip: !aiBuiltinEnabled);

    test('G6 调课已确认，后续查询异常保留回执且不再写入', () async {
      final (answer, run, host, model) = await play((m) {
        m
          ..tool('change_schedule', _move)
          ..tool('get_study_plans', {})
          ..reply('调课已完成，计划未能查询。');
      }, prepare: (host) => host.failListing = true);
      final results = [
        for (final row in model.bodies.last['messages'] as List)
          if (row['role'] == 'tool') jsonDecode(row['content']),
      ];
      expect(results, hasLength(2));
      expect(results.first['status'], 'applied');
      expect(results.last['error'], isNotEmpty);
      expect(jsonEncode(model.bodies.last), isNot(contains('计划库细节')));
      expect(host.asked, hasLength(1));
      expect(run.budget.attempts('change_schedule'), 1);
      expect(model.bodies, hasLength(3));
      expect(answer.text, '调课已完成，计划未能查询。');
    }, skip: !aiBuiltinEnabled);

    test('G6 已确认但回执异常时不允许换参数再次提交', () async {
      final (answer, _, host, model) = await play((m) {
        m
          ..tool('change_schedule', _move)
          ..tool('change_schedule', {..._move, 'exams': []})
          ..reply('调课结果无法确认，请核对。');
      }, wait: () => throw StateError('内部回执异常'));
      expect(host.asked, hasLength(1));
      expect(model.bodies, hasLength(3));
      for (final row in (model.bodies.last['messages'] as List).where(
        (m) => m['role'] == 'tool',
      )) {
        expect(jsonDecode(row['content'])['error'], contains('核对'));
      }
      expect(jsonEncode(model.bodies.last), isNot(contains('内部回执异常')));
      expect(answer.text, contains('无法确认'));
    }, skip: !aiBuiltinEnabled);

    test('G6 读取异常同时取消，不回传结果也不重复执行', () async {
      final budget = AgentBudget();
      late ModelLoopback model;
      await expectLater(
        play(
          (m) {
            model = m;
            m
              ..tool('change_schedule', _move)
              ..reply('不应接受');
          },
          budget: budget,
          wait: () {
            budget.cancel(reason: '用户取消');
            throw StateError('已取消');
          },
        ),
        throwsA(isA<AiEndpointException>()),
      );
      expect(model.bodies, hasLength(1));
    }, skip: !aiBuiltinEnabled);

    test('同名同参同结果第二次才提醒，仍执行，换页和数据变化不提醒', () async {
      final from = calendarDate(_term().start.add(const Duration(days: 14)));
      final to = calendarDate(_term().start.add(const Duration(days: 18)));
      final (_, run, _, model) = await play((m) {
        m
          ..tool('get_schedule', {'from': from, 'to': to})
          ..tool('get_schedule', {'to': to, 'from': from})
          ..tool('change_schedule', _move)
          ..tool('get_schedule', {'from': from, 'to': to})
          ..tool('get_schedule', {'from': to, 'to': to})
          ..reply('已核对。');
      });
      final rows = [
        for (final row in model.bodies.last['messages'] as List)
          if (row['role'] == 'tool') jsonDecode(row['content']),
      ];
      expect(rows, hasLength(5));
      expect(rows.first, isA<List>());
      expect(rows.first, isNotEmpty);
      expect(rows[1], isA<Map>());
      expect(rows[1]['result'], rows.first);
      expect(rows[1]['reminder'], contains('相同'));
      expect(rows[1]['reminder'], isNot(contains(from)));
      expect(rows[3], isA<List>());
      expect(rows[3], isNot(equals(rows.first)));
      expect(rows[4], isA<List>());
      expect(
        run.state.processSteps.where((s) => s.status == StepStatus.done),
        hasLength(5),
      );
    }, skip: !aiBuiltinEnabled);

    test('写错一次，看到原因后改正，确认后核对冲突再收尾', () async {
      final (answer, run, host, model) = await play((m) {
        m
          ..tool('change_schedule', {
            'courses': [
              {
                'op': 'move',
                'name': '线代',
                'weekday': 2,
                'weeks': [3],
                'to_weekday': 3,
              },
            ],
          })
          ..tool('change_schedule', _move)
          ..tool('check_conflicts', {})
          ..reply('改好了，没有冲突。');
      });
      expect(answer.text, '改好了，没有冲突。');
      expect(host.asked, hasLength(1));
      expect(host.term.overrides, hasLength(1));
      final results = [
        for (final m in model.bodies.last['messages'] as List)
          if (m['role'] == 'tool') jsonDecode(m['content']),
      ];
      expect(results[0]['error'], contains('课表里'));
      expect(results[1]['status'], 'applied');
      expect(run.state.processSteps.map((s) => (s.verb, s.status)), [
        ('改课表', StepStatus.failed),
        ('改课表', StepStatus.done),
        ('查冲突', StepStatus.done),
      ]);
      expect(run.state.processSteps[1].count, '已改 1 项');
    }, skip: !aiBuiltinEnabled);

    const exam = {
      'name': '代数',
      'date': '2030-03-21',
      'start': '09:00',
      'end': '11:00',
    };
    for (final (scenario, reply, status, note) in [
      ('全部重复', ActionReply.applied, 'exists', null),
      ('部分重复，其余已应用', ActionReply.applied, 'applied', null),
      ('部分重复，其余被拒绝', ActionReply.declined, 'declined', '课表没有改动。'),
    ]) {
      test('已有考试的应用说明：$scenario', () async {
        final notes = <String?>[];
        final (_, _, host, model) = await play(
          (m) => m
            ..tool('change_schedule', {
              'exams': [exam],
              if (status != 'exists') ..._move,
            })
            ..reply('收到。'),
          reply: reply,
          prepare: (h) => h.term.exams.add(
            LocalExam(
              id: 'old',
              name: '代数',
              date: '2030-03-21',
              start: '09:00',
              end: '11:00',
            ),
          ),
          onDisclosure: notes.add,
        );
        final result = jsonDecode(
          model.bodies.last['messages'].last['content'],
        );
        expect(result['status'], status);
        expect(result['not_applied'], isNull);
        expect(
          host.asked.expand((items) => items).any((c) => c.exam != null),
          isFalse,
        );
        expect(host.asked, hasLength(status == 'exists' ? 0 : 1));
        expect(notes.single, note);
      }, skip: !aiBuiltinEnabled);
    }

    test('重复计划不附未保存的应用说明', () async {
      final notes = <String?>[];
      final (_, _, host, model) = await play(
        (m) => m
          ..tool('save_study_plan', {
            'title': '备考',
            'days': 7,
            'tasks': [
              {'subject': '高数', 'title': '做题', 'minutes': 15},
            ],
          })
          ..reply('收到。'),
        prepare: (h) => h.saved.add(
          StudyPlan.create(
            workspaceId: h.term.id,
            title: '备考',
            startDate: '2030-03-21',
            endDate: '2030-03-22',
            tasks: [
              StudyTask.create(subject: '高数', title: '做题', plannedMinutes: 15),
            ],
          ),
        ),
        onDisclosure: notes.add,
      );
      expect(
        jsonDecode(model.bodies.last['messages'].last['content'])['status'],
        'exists',
      );
      expect(host.plans, isEmpty);
      expect(notes.single, isNull);
    }, skip: !aiBuiltinEnabled);

    test('已有、获准和已拒绝的修改混在一起时只列出真正未写入的项', () async {
      final host = _Host();
      expect(
        (await host.change({
          'exams': [exam],
        }))['status'],
        'applied',
      );
      host.actions.beginTurn();
      host.reply = ActionReply.declined;
      expect((await host.change(_move))['status'], 'declined');
      host.reply = ActionReply.applied;
      final result = await host.change({
        ..._move,
        'exams': [
          exam,
          {...exam, 'name': '英语', 'date': '2030-03-22'},
        ],
      });
      expect(result['applied'].single, contains('英语'));
      expect(result['not_applied'].single, contains('线性代数'));
      host.actions.settle(AgentActions.change, jsonEncode(result));
      expect(host.actions.disclosure, '还有修改没有写入课表。');
    }, skip: !aiBuiltinEnabled);

    /// 课名没写对，本机退回。
    const wrong = {
      'courses': [
        {
          'op': 'cancel',
          'name': '',
          'weekday': 1,
          'weeks': [3],
        },
      ],
    };

    test('写入参数无效时原样交付并把独立回执带进下一轮', () async {
      for (final args in <Object>[wrong, '{"courses":[']) {
        String? note;
        final (answer, _, host, model) = await play(
          (m) => m
            ..tool('change_schedule', args)
            ..reply('已经停课了。'),
          onDisclosure: (s) => note = s,
        );
        expect(answer.text, '已经停课了。');
        expect(note, '课表没有改动。');
        expect(host.asked, isEmpty);
        expect(host.term.overrides, isEmpty);
        expect(model.bodies, hasLength(2));
        final (_, _, _, next) = await play(
          (m) => m.reply('收到'),
          previousNote: note,
          onDisclosure: (_) => fail('没有调用写工具'),
        );
        expect(
          jsonEncode(next.bodies.single['messages']),
          contains('上轮应用说明：课表没有改动。'),
        );
      }
    }, skip: !aiBuiltinEnabled);

    test('写入失败后可以原样再交，仍要用户再点一次', () async {
      late _Host host;
      final (answer, _, played, _) = await play(
        (m) => m
          ..tool('change_schedule', _move)
          ..tool('change_schedule', _move)
          ..reply('调好了。'),
        reply: ActionReply.failed,
        prepare: (h) {
          host = h;
          h.wait = () async {
            if (host.asked.length == 2) host.reply = ActionReply.applied;
          };
        },
      );
      expect(answer.text, '调好了。');
      expect(played.asked, hasLength(2));
      expect(played.term.overrides, hasLength(1));
    }, skip: !aiBuiltinEnabled);

    test('前面写入过、后面一次没成，说明还有没写入的', () async {
      String? note;
      final (answer, _, host, _) = await play((m) {
        m
          ..tool('change_schedule', _move)
          ..tool('change_schedule', wrong)
          ..reply('都改好了。');
      }, onDisclosure: (s) => note = s);
      expect(host.term.overrides, hasLength(1));
      expect(answer.text, '都改好了。');
      expect(note, '还有修改没有写入课表。');
    }, skip: !aiBuiltinEnabled);

    test('B1 作息和权限分项不混入日期、用户记忆或系统协议', () {
      final term = _term();
      final parts = <({String calendar, String access})>[];
      for (var i = 0; i < 2; i++) {
        final prompt = agentPrompt(
          term,
          true,
          AiSkill.free,
          '私密$i',
          '',
          '',
          AiCapabilityPolicy.allowAll,
          '',
          false,
          null,
          true,
          null,
          false,
          true,
          DateTime(2026, 12, 24 + i),
          parts.add,
        );
        expect(prompt, contains('私密$i'));
        expect(parts.last.calendar, contains('第一周'));
        expect(parts.last.access, contains('开放的格式'));
        expect(parts.last.toString(), isNot(contains('私密')));
      }
      expect(parts.last, parts.first);
    });

    test('应用状态只报告可用的记忆能力，确认规则由执行处决定', () {
      String prompt(String memory) => agentPrompt(
        _term(),
        true,
        AiSkill.free,
        '',
        memory,
        '',
        AiCapabilityPolicy.allowAll,
        '',
        false,
        null,
        true,
        null,
        false,
        true,
      );
      expect(prompt('允许'), contains('记忆提议'));
      expect(prompt(''), isNot(contains('记忆提议')));
    });

    for (final reply in [ActionReply.declined, ActionReply.unanswered]) {
      test('同轮拒绝或未答后改目标日不再确认，其他课程照常确认 $reply', () async {
        final (_, _, host, model) = await play(
          (m) {
            m
              ..batch(
                'change_schedule',
                3,
                (i) => {
                  'courses': [
                    {
                      ..._move['courses']!.single,
                      if (i == 1) 'to_weekday': 4,
                      if (i == 2) 'name': '数学',
                    },
                  ],
                },
              )
              ..reply('没有改动。');
          },
          reply: reply,
          prepare: (h) => h.term.saveManual((
            name: '数学',
            weekday: 1,
            startSection: 1,
            endSection: 2,
            weeks: [3],
            teacher: '',
            location: '',
            note: null,
          )),
        );
        expect(host.asked, hasLength(2));
        expect(host.term.overrides, isEmpty);
        final results = (model.bodies.last['messages'] as List)
            .where((m) => m['role'] == 'tool')
            .toList();
        expect(jsonDecode(results[1]['content'])['status'], reply.name);
        expect(jsonDecode(results[1]['content'])['message'], contains('直接说明'));
        final next = _Host(reply);
        await next.change(_move);
        expect(next.asked, hasLength(1));
        // 批量入口会在不同问题之间复用回调对象。
        model
          ..tool('change_schedule', _move)
          ..reply('这次也未修改。');
        final again = LoopbackHttp().createHttpClient(null);
        addTearDown(() => again.close(force: true));
        await runAgent(
          again,
          model.endpoint,
          host.term,
          [
            {'role': 'user', 'content': '请再试一次。'},
          ],
          budget: 32000,
          actions: host.actions,
          update: (_) {},
          onTool: (_) {},
        );
        expect(host.asked, hasLength(3));
      }, skip: !aiBuiltinEnabled);
    }

    test('没同意就不记成已执行', () async {
      final (_, run, host, model) = await play((m) {
        m
          ..tool('change_schedule', _move)
          ..reply('好的，没有改。');
      }, reply: ActionReply.declined);
      expect(host.term.overrides, isEmpty);
      expect(run.state.tools, isEmpty);
      expect(run.state.processSteps.single.reason, '你没有同意');
      expect(run.state.processSteps.single.status, StepStatus.skipped);
      expect(
        jsonDecode((model.bodies.last['messages'] as List).last['content']),
        containsPair('status', 'declined'),
      );
    }, skip: !aiBuiltinEnabled);

    test('简单问题不多发请求，也没有动手工具以外的变化', () async {
      final (answer, _, host, model) = await play(
        (m) => m.reply('1 英寸等于 2.54 厘米。'),
        text: '1 英寸是多少厘米',
      );
      expect(answer.text, contains('2.54'));
      expect(model.bodies, hasLength(1));
      expect(host.asked, isEmpty);
    });

    test('没有动手工具时系统不提示旧变更协议', () async {
      final (_, _, _, model) = await play((m) => m.reply('好的'), actions: false);
      expect(offered(model, 0), isNot(contains('change_schedule')));
      final rows = model.bodies[0]['messages'] as List;
      expect(rows.first['content'], isNot(contains('json 围栏块')));
      expect(turnInstructions(rows), isNot(contains('json 围栏块')));
    });

    test('提供动手工具时不再教模型写变更代码块', () async {
      final (_, _, _, model) = await play((m) => m.reply('好的'));
      expect(
        offered(model, 0),
        containsAll(['change_schedule', 'save_study_plan', 'plan_steps']),
      );
      expect(
        combinedInstructions(model.bodies[0]['messages']),
        isNot(contains('json 围栏块')),
      );
    }, skip: !aiBuiltinEnabled);

    test('中途连不上会重连，一开始就连不上仍立即报错', () async {
      for (final (failAt, ok) in [(2, true), (1, false)]) {
        final host = _Host();
        final model = await HttpOverrides.runWithHttpOverrides(
          ModelLoopback.start,
          LoopbackHttp(),
        );
        model
          ..tool('change_schedule', _move)
          ..reply('改好了。');
        final client = _Flaky(LoopbackHttp().createHttpClient(null), failAt);
        final run = AgentRun('s')..start();
        final future = runAgent(
          client,
          model.endpoint,
          host.term,
          [
            {'role': 'user', 'content': '把第三周的线代调到周三'},
          ],
          update: (_) {},
          onTool: (_) {},
          budget: 32000,
          run: run,
          actions: host.actions,
        );
        if (ok) {
          expect((await future).text, '改好了。');
          expect(client.tries, 3);
          expect(host.asked, hasLength(1));
        } else {
          await expectLater(future, throwsA(isA<SocketException>()));
          expect(client.tries, 1);
        }
      }
    }, skip: !aiBuiltinEnabled);

    test('G5 最后一包即使收到清单中的写入请求也不弹确认或执行', () async {
      final budget = AgentBudget();
      for (var i = 0; i < AgentBudget.maxModels - 2; i++) {
        budget.model();
      }
      late _Host host;
      late ModelLoopback model;
      await expectLater(
        play(
          (m) {
            model = m;
            m
              ..tool('get_exams', {})
              ..tool('change_schedule', _move);
          },
          budget: budget,
          prepare: (h) => host = h,
        ),
        throwsA(isA<AiEndpointException>()),
      );
      expect(model.bodies, hasLength(2));
      expect(offered(model, 0), contains('change_schedule'));
      expect(model.bodies.last['tools'], model.bodies.first['tools']);
      expect(model.bodies.last['tool_choice'], 'none');
      expect(host.asked, isEmpty);
      expect(budget.attempts('change_schedule'), 0);
      expect(budget.remainingModels, 0);
    }, skip: !aiBuiltinEnabled);

    for (final valid in [true, false]) {
      test('A5 ${valid ? "有效" : "无效"}清单沿用普通步数和收尾限制', () async {
        final (_, run, host, model) = await play((m) {
          m.tool('plan_steps', {
            'steps': [
              if (valid) {'title': '计算平均值', 'status': 'doing'},
            ],
          });
          if (valid) {
            for (var i = 2; i < 5; i++) {
              m.tool('describe_numbers', {
                'values': [i, i + 1],
              });
            }
          } else {
            // 连续两次参数不合格后就应收尾，不借动手任务多试一轮。
            m.tool('plan_steps', {
              'steps': [
                {'title': '', 'status': 'todo'},
              ],
            });
          }
          m.reply('已结束。');
        }, text: '分别计算几组数字的平均值');
        expect(offered(model, 0), contains('plan_steps'));
        expect(run.view.tasks, hasLength(valid ? 1 : 0));
        expect(host.asked, isEmpty);
        expect(host.plans, isEmpty);
        expect(model.bodies, hasLength(valid ? 5 : 3));
        expect(run.metrics['stepLimit'], AgentBudget.maxModels);
        if (!valid) expect(model.bodies.last['tool_choice'], 'none');
        expect(
          model.bodies.last['tools'],
          model.bodies[model.bodies.length - 2]['tools'],
        );
      });
    }

    test('清单和查询同一批发出，不多一次请求，只显示不占步骤', () async {
      final (_, run, _, model) = await play((m) {
        m.replies.add(
          (res) => res.write(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'tool_calls': [
                      {
                        'id': 'a',
                        'type': 'function',
                        'function': {
                          'name': 'plan_steps',
                          'arguments': jsonEncode({
                            'steps': [
                              {'title': '查考试', 'status': 'doing'},
                              {'title': '排复习', 'status': 'todo'},
                            ],
                          }),
                        },
                      },
                      {
                        'id': 'b',
                        'type': 'function',
                        'function': {'name': 'get_exams', 'arguments': '{}'},
                      },
                    ],
                  },
                },
              ],
            }),
          ),
        );
        m.reply('最近没有考试。');
      }, text: '帮我安排期末复习');
      expect(model.bodies, hasLength(2));
      expect(run.view.tasks.map((t) => t.title), ['查考试', '排复习']);
      expect(run.state.processSteps.map((s) => s.name), ['get_exams']);
      expect(run.state.processRecord()['taskSteps'], hasLength(2));
    }, skip: !aiBuiltinEnabled);
  });
}
