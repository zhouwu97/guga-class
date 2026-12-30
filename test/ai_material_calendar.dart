part of 'ai_context_boundary_test.dart';

void _materialCalendarTests(_Fixture Function() create) {
  const calendar = '第一周周一是';
  List<ChatAttachment> material() => [
    (
      name: '园区说明.txt',
      content: SelectedDocument.parse('txt', utf8.encode('首周开放两天。')),
      image: null,
      mime: null,
      view: null,
    ),
  ];
  List<String> names(Data packet) => [
    for (final tool in packet['tools'] as List)
      tool['function']['name'] as String,
  ];
  test('材料先读，按本包目录拒绝同批夹带的个人查询，看到文档后才可按权限核对', () async {
    final f = create();
    const batch = ['read_file', 'get_schedule', 'get_exams'];
    f.model.replies.add(
      (response) => response.write(
        f.model.encode({
          'choices': [
            {
              'message': {
                'tool_calls': [
                  for (final name in batch)
                    {
                      'id': 'call_$name',
                      'type': 'function',
                      'function': {
                        'name': name,
                        'arguments': name == 'read_file' ? '{"file":1}' : '{}',
                      },
                    },
                ],
              },
            },
          ],
        }),
      ),
    );
    f.model.tool('get_exams', {});
    f.model.reply('比对完毕。');
    await f.send(question: '读完材料后再核对我个人的考试。', files: material());
    final packets = f.model.bodies;
    expect(packets, hasLength(3));
    expect(names(packets.first), containsAll(['read_file', 'calculate']));
    for (final name in [
      'get_schedule',
      'get_exams',
      'get_statistics',
      'check_conflicts',
      'find_free_time',
      'get_study_plans',
      'change_schedule',
      'save_study_plan',
    ]) {
      expect(names(packets.first), isNot(contains(name)));
    }
    expect(names(packets[1]), containsAll(['get_exams', 'get_schedule']));
    final seen = (packets[1]['messages'] as List)
        .where((m) => m['role'] == 'tool')
        .toList();
    expect(seen, hasLength(3));
    expect(seen.first['content'], contains('首周开放两天'));
    for (final row in seen.skip(1)) {
      expect(jsonDecode(row['content']), contains('error'));
    }
    final rows = packets.last['messages'] as List;
    expect(
      jsonDecode(rows.where((m) => m['role'] == 'tool').last['content']),
      isA<List>(),
    );
  }, skip: !aiBuiltinEnabled);
  test('材料先读，文件参数错误或仅计算都不能开放个人查询', () async {
    final f = create();
    f.model.tool('read_file', {'file': 2});
    f.model.tool('get_schedule', {});
    f.model.reply('还没有读到材料。');
    await f.send(question: '读一下。', files: material());
    expect(f.model.bodies, hasLength(3));
    for (final packet in f.model.bodies) {
      expect(names(packet), isNot(contains('get_schedule')));
    }
    final rows = f.model.bodies.last['messages'] as List;
    for (final row in rows.where((m) => m['role'] == 'tool')) {
      expect(jsonDecode(row['content']), contains('error'));
    }
  }, skip: !aiBuiltinEnabled);
  for (final append in [true, false]) {
    test('材料与校历分开，普通对话的旧状态不会夹进材料，append=$append', () async {
      final f = create();
      f.model.reply('好。');
      await f.send(question: '我准备复习。', appendState: append);
      final initial = f.model.bodies.single;
      expect(jsonEncode(initial['messages']), contains(calendar));
      expect(jsonEncode(initial['tools']), isNot(contains('"calendar"')));
      f.model.reply('按材料作答。');
      await f.send(question: '帮我解释文档。', files: material(), appendState: append);
      final packet = f.model.bodies.last;
      expect(jsonEncode(packet['messages']), isNot(contains(calendar)));
      expect(jsonEncode(packet['messages']), contains('我准备复习。'));
      expect(names(packet), isNot(contains('get_schedule')));
      expect(names(packet), isNot(contains('get_exams')));
      expect(jsonEncode(packet['tools']), contains('read_file'));
    }, skip: !aiBuiltinEnabled);
  }
  test('材料与校历分开，只有图片的复习也不预发学期信息', () async {
    final f = create();
    f.model.reply('按图作答。');
    await f.send(
      question: '根据图片给一个提示。',
      files: [
        (
          name: '附图',
          image: utf8.encode('photo'),
          mime: 'jpeg',
          content: null,
          view: null,
        ),
      ],
    );
    final packet = f.model.bodies.single;
    expect(jsonEncode(packet['messages']), contains('image_url'));
    expect(jsonEncode(packet['messages']), isNot(contains(calendar)));
    expect(jsonEncode(packet['tools']), contains('"calendar"'));
  }, skip: !aiBuiltinEnabled);
  test('材料与校历分开，按需取得经授权的校历，不顺便提取课程', () async {
    final f = create();
    f.model.tool('read_file', {'file': 1});
    f.model.tool('get_schedule', {'view': 'calendar'});
    f.model.reply('核对完毕。');
    await f.send(question: '结合我学校的学期起始日说明附件里的日期。', files: material());
    final packets = f.model.bodies;
    expect(jsonEncode(packets.first['messages']), isNot(contains(calendar)));
    expect(names(packets.first), isNot(contains('get_schedule')));
    final function = (packets[1]['tools'] as List).singleWhere(
      (t) => t['function']['name'] == 'get_schedule',
    )['function'];
    expect(function['parameters']['properties']['view']['enum'], ['calendar']);
    final rows = packets.last['messages'] as List;
    final result = jsonDecode(
      rows.where((m) => m['role'] == 'tool').last['content'],
    );
    expect(result, isA<List>());
    expect(result, hasLength(1));
    expect(result.single.keys, ['calendar']);
    expect(result.single['calendar'], contains(calendar));
  }, skip: !aiBuiltinEnabled);
  test('材料与校历分开，未开放课程读取时不声明亦不提供校历', () async {
    final f = create();
    f.model.tool('read_file', {'file': 1});
    f.model.reply('按材料作答。');
    await f.send(
      question: '帮我理解文档。',
      files: material(),
      capabilities: const AiCapabilityPolicy(
        disabled: {AiCapability.readSchedule},
      ),
    );
    expect(f.model.bodies, hasLength(2));
    for (final packet in f.model.bodies) {
      expect(jsonEncode(packet['messages']), isNot(contains(calendar)));
      expect(names(packet), isNot(contains('get_schedule')));
    }
  }, skip: !aiBuiltinEnabled);
  test('材料与校历分开，错误的视图或混用日期不得扩大成课程查询', () async {
    final f = create();
    f.model.tool('read_file', {'file': 1});
    f.model.tool('get_schedule', {'view': 'calendar', 'from': '2026-01-01'});
    f.model.tool('get_schedule', {'view': 'other'});
    f.model.reply('没有执行。');
    await f.send(question: '一起核对资料。', files: material());
    final rows = f.model.bodies.last['messages'] as List;
    final results = rows.where((m) => m['role'] == 'tool').skip(1);
    expect(results, hasLength(2));
    for (final row in results) {
      expect(jsonDecode(row['content']), contains('error'));
    }
    expect(jsonEncode(rows), isNot(contains(calendar)));
  }, skip: !aiBuiltinEnabled);
}
