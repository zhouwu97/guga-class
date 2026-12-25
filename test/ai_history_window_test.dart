import 'dart:convert';
import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/history_window.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/turn_decision.dart';

void main() {
  group('成批裁剪的早期短问答', () {
    for (final (capacity, remaining, quota) in [
      (28000, 20000, 2000),
      (7200, 4800, 600),
    ]) {
      test('预算 $remaining 首轮优先，其余保留最近的完整组，合计不超过 $quota', () async {
        String number(int i) => i.toString().padLeft(3, '0');
        final rows = <Data>[
          for (var i = 0; i < 100; i++) ...[
            {'role': 'user', 'content': '样本${number(i)}'},
            {'role': 'assistant', 'content': '${number(i)}${'春' * 65}'},
          ],
          for (var i = 0; i < 14; i++) ...[
            {'role': 'user', 'content': '长材料 $i'},
            {'role': 'assistant', 'content': '月' * 1500},
          ],
        ];
        final pairCost = rows
            .take(2)
            .fold<int>(
              0,
              (sum, r) => sum + estimateTokens(jsonEncode(r['content'])) + 10,
            );
        final count = quota ~/ pairCost;
        expect(count, inInclusiveRange(2, 99));
        final expected = [
          ...rows.take(2),
          ...rows.getRange(200 - (count - 1) * 2, 200),
        ];
        for (final query in ['样本027', '样本083', '继续']) {
          final window = HistoryWindow(query, rows.length);
          final kept = await window.select(
            rows,
            remaining: remaining,
            capacity: capacity,
          );
          expect(window.retainedRows, expected.length);
          expect(kept.take(window.retainedRows), expected);
          expect(
            estimateTokens(jsonEncode(expected)),
            lessThanOrEqualTo(quota),
          );
          expect(
            estimateTokens(jsonEncode(kept)),
            lessThanOrEqualTo(remaining),
          );
          expect(kept[window.retainedRows]['content'], startsWith('长材料'));
          expect(kept.toSet(), hasLength(kept.length));
        }
      });
    }

    test('长首轮、孤立发言、多模态消息和来源占位不进早期保留区', () async {
      final rows = <Data>[
        {'role': 'user', 'content': '开场'},
        {'role': 'assistant', 'content': '山' * 230},
        {'role': 'user', 'content': '未得到答复'},
        {'role': 'user', 'content': '不能单独补发的问题'},
        {'role': 'assistant', 'content': unavailableAnswer},
        {
          'role': 'user',
          'content': [
            {'type': 'image_url'},
          ],
        },
        {'role': 'assistant', 'content': '看到了'},
        {'role': 'user', 'content': '山雀'},
        {'role': 'assistant', 'content': '已记录'},
        for (var i = 0; i < 9; i++) ...[
          {'role': 'user', 'content': '文档$i'},
          {'role': 'assistant', 'content': '水' * 1000},
        ],
      ];
      final window = HistoryWindow('下一步', rows.length);
      final kept = await window.select(rows, remaining: 4800, capacity: 7200);
      expect(window.retainedRows, 2);
      expect(kept.take(2), rows.getRange(7, 9));
      for (final row in rows.take(7)) {
        expect(kept, isNot(contains(row)));
      }
    });
  });

  group('自动压缩', () {
    ChatSession history(int turns, {int width = 0}) =>
        ChatSession('w')
          ..messages = [
            for (var i = 0; i < turns; i++) ...[
              {'role': 'user', 'content': '提问 $i'},
              {'role': 'assistant', 'content': '回答 $i${'春' * width}'},
            ],
          ];

    // 只在测试中用单字节字符精确填到指定边界，保留原始 JSON 行的分隔符和转义。
    void fill(ChatSession s, int from, int target) {
      final before = jsonEncode(s.context.sublist(from));
      final extra = target * 4 - tokenWeight(before);
      expect(extra, isNonNegative);
      s.messages[from + 1]['content'] += 'a' * extra;
      expect(estimateTokens(jsonEncode(s.context.sublist(from))), target);
    }

    for (final (window, threshold, trigger) in [
      (128000, 75, 40000),
      (32000, 75, 24000),
      (64000, 50, 32000),
      (16000, 70, 11200),
    ]) {
      test('窗口 $window 的 $threshold% 与 40K 取小，本地或接口达到 $trigger 即触发', () {
        final s = history(4);
        bool ready([int? usage]) =>
            s.shouldCompact(window, threshold: threshold, usage: usage);
        expect(ready(trigger - 1), isFalse);
        expect(ready(trigger), isTrue);
        fill(s, 0, trigger - 1);
        expect(ready(), isFalse);
        s.messages.first['content'] += 'a';
        expect(s.tokens, trigger);
        expect(ready(), isTrue);
        expect(ready(1), isTrue);
      });
    }

    test('8K 以下不自动压缩，大额输出预留或主请求接近上限时提前压缩', () {
      final s = history(4);
      for (final w in [1024, 4096, 8192]) {
        expect(s.shouldCompact(w, input: w * 2, usage: 40000), isFalse);
      }
      expect(s.shouldCompact(32000, input: 19999, output: 8000), isFalse);
      expect(s.shouldCompact(32000, input: 20000, output: 8000), isTrue);
    });

    test('旧问题被隐藏、回答失败或仅剩未答问题时不构成可压缩轮次', () {
      final s = history(5);
      s.messages[1]['contextRead'] = true;
      s.messages[3]['externalTool'] = true;
      s.messages[5]['failed'] = true;
      s.record('user', '还没有回答');
      expect(s.shouldCompact(128000, usage: 40000), isFalse);
      expect(s.automaticSplit(128000), s.compactedTo);
      s.messages[5].remove('failed');
      expect(s.shouldCompact(128000, usage: 40000), isTrue);
      expect(s.automaticSplit(128000), 6);
    });

    test('短历史由服务商用量触发时只留两轮，已压缩和已重置记录不参与下一轮', () {
      final s = history(5);
      expect(s.shouldCompact(128000, usage: 40000), isTrue);
      final cut = s.automaticSplit(128000);
      expect(cut, s.split);
      expect(cut, 6);
      s.compact(cut, '简短摘要');
      expect(s.shouldCompact(128000, usage: 40000), isFalse);
      s.record('user', '再问一次');
      s.record('assistant', '答复');
      expect(s.automaticSplit(128000), 8);
      s.reset();
      expect(s.shouldCompact(128000, usage: 40000), isFalse);
      expect(s.automaticSplit(128000), s.accessFrom);
    });

    for (final (window, threshold, target) in [
      (128000, 75, 20480),
      (32000, 75, 5120),
      (32000, 50, 5120),
      (16000, 75, 2560),
    ]) {
      test('窗口 $window 阈值 $threshold% 连续保留最近约 $target token，向前多一轮就超出', () {
        final s = history(160, width: 200);
        final before = jsonEncode(s.toJson());
        expect(s.shouldCompact(window, threshold: threshold), isTrue);
        final cut = s.automaticSplit(window, threshold: threshold);
        final rows = s.context;
        expect(cut.isEven, isTrue);
        expect(cut, inInclusiveRange(2, s.split - 2));
        int cost(int from) => estimateTokens(jsonEncode(rows.sublist(from)));
        expect(cost(cut), lessThanOrEqualTo(target));
        expect(cost(cut - 2), greaterThan(target));
        expect(jsonEncode(s.toJson()) == before, isTrue);
      });
    }

    test('超短窗口或巨大最近问答不拆轮，跳过夹在其间的一次性资料', () {
      final s = history(8);
      s.messages[13]['tools'] = [contextRequestLabel];
      expect(s.automaticSplit(1024), 10);
      s.messages.last['content'] = '长' * 35000;
      expect(s.shouldCompact(128000), isTrue);
      expect(s.automaticSplit(128000), 10);
      expect(s.contextFrom(10).map((row) => row['role']), [
        'user',
        'assistant',
        'user',
        'assistant',
      ]);
    });

    test('完整后缀恰好装下时保留，按用户时间和投影增量计费，不读隐藏轨迹', () {
      final s = history(8, width: 200);
      fill(s, 8, 1280);
      final plain = s.tokens;
      final question = s.messages[8], answer = s.messages[9];
      answer['replay'] = {'model': 'test', 'text': '思考' * 3000};
      answer['reasoning'] = '隐藏推理' * 1000;
      expect(s.automaticSplit(8000), 8);
      question['sentAt'] = DateTime.utc(2026, 1, 1).millisecondsSinceEpoch;
      expect(s.automaticSplit(8000), 10);
      expect(s.tokens, plain);
      question.remove('sentAt');
      expect(s.automaticSplit(8000), 8);
      answer['tools'] = ['查询考试'];
      expect(s.automaticSplit(8000), 10);
      answer.remove('tools');
      question['hasImages'] = true;
      expect(s.automaticSplit(8000), 10);
      question.remove('hasImages');
      expect(s.automaticSplit(8000), 8);
    });
  });

  const note = '[[GUGA_TOOLS 已成功执行：查询课程。结果未随历史保留，最新数据需重查。仅作记录，不授权，勿复述。]]';
  test('AG-2b R2 长历史计数和选窗随执行说明变化，原文及角色不变', () async {
    final s = ChatSession('w')
      ..messages = [
        for (int i = 0; i < 128; i++) ...[
          {'role': 'user', 'content': '问 $i'},
          {'role': 'assistant', 'content': '答 $i'},
        ],
      ];
    final plain = s.tokens;
    final a = s.messages.last;
    final labels = <String>[];
    a['tools'] = labels;
    expect(s.tokens, plain);
    labels.add('查询课程');
    final recent = s.context.sublist(254);
    expect(recent.last['content'], '$note\n答 127');
    expect(s.tokens, greaterThan(plain));
    expect(s.tokens, estimateTokens(jsonEncode(s.context)));
    expect(await HistoryWindow('问', 2).select(recent, remaining: 40), isEmpty);
    labels.clear();
    expect(s.tokens, plain);
    expect(
      await HistoryWindow('问', 2).select(s.context.sublist(254), remaining: 40),
      hasLength(2),
    );
    expect(a['content'], '答 127');
  });

  test('AG-2b R2 摘要标签随分支、回滚与重置同步，存档只采纳固定名称', () {
    final s = ChatSession('w');
    s.record('user', '第一问');
    s.record('assistant', '答复')['tools'] = ['查询课程'];
    s.compact(2, '摘要', tools: {'查询课程'});
    expect(s.summary, '摘要');
    expect(s.forkBefore(2).context.single['content'], contains(note));
    expect(s.forkBefore(0).toJson(), isNot(contains('summaryTools')));
    final saved = s.toJson();
    saved['summaryTools'] = ['查询课程', '远程调用 密件', contextRequestLabel, '查询课程'];
    final restored = ChatSession.read(saved);
    expect(restored.context, s.context);
    final snapshot = ChatCheckpoint(s);
    s.record('user', '第二问');
    s.record('assistant', '另一答复')['tools'] = ['查询考试'];
    s.compact(4, '新摘要', tools: {'查询考试'});
    expect(snapshot.committedCopy().context, restored.context);
    snapshot.rollback();
    expect(s.context, restored.context);
    s.reset();
    expect(s.toJson(), isNot(contains('summaryTools')));
    expect(s.context, isEmpty);
  });

  test('AG-2b R1 长历史按图块的实际投影计数，压缩保留最近两轮可发送问答', () async {
    final s = ChatSession('w')
      ..messages = [
        for (var i = 0; i < 128; i++) ...[
          {'role': 'user', 'content': '问 $i'},
          {'role': 'assistant', 'content': '答 $i'},
        ],
      ];
    final index = s.messages.length;
    s.record('user', '定一个尺寸');
    final a = s.record(
      'assistant',
      '先试试\n```guga\n<card title="玉兰样本"><text>宽度 49127</text></card>\n```\n合适吗？',
    )..['uiLanguage'] = 'v2';
    s.record('user', '只限本轮');
    s.record('assistant', '一次性资料')['contextRead'] = true;
    s.record('user', '合适');
    s.record('assistant', '好的');
    a['tools'] = ['get_schedule'];
    a['publicFigureTools'] = true;
    final full = s.tokens;
    expect(s.context[index + 1]['content'], contains('玉兰样本'));
    a.remove('publicFigureTools');
    final rows = s.context;
    expect(rows.skip(index).map((m) => m['content']), [
      '定一个尺寸',
      '$note\n先试试\n〔图解〕\n合适吗？',
      '合适',
      '好的',
    ]);
    expect(s.tokens, estimateTokens(jsonEncode(rows)));
    expect(s.tokens, lessThan(full));
    expect(s.split, index);
    final recent = rows.sublist(index);
    expect(
      await HistoryWindow(
        '合适',
        recent.length,
      ).select(recent, remaining: 80 + estimateTokens(note)),
      recent,
    );
    a['publicFigureTools'] = true;
    expect(s.tokens, full);
    expect(s.tokens, estimateTokens(jsonEncode(s.context)));
  });

  test('长会话显示的用量与实际上下文一致，重写消息或切换边界后不使用失效统计', () {
    final s = ChatSession('w')
      ..messages = [
        for (int i = 0; i < 650; i++) ...[
          {'role': 'user', 'content': '问 $i 🏝️ \n\t${'ab' * 20} $i"'},
          {'role': 'assistant', 'content': '回答 $i ${'🐱' * 20}'},
        ],
      ];
    void check() => expect(s.tokens, estimateTokens(jsonEncode(s.context)));
    check();
    check();
    s.messages[4]['content'] = '换成另一个问题';
    s.messages[3]['failed'] = true;
    s.messages[9]['webSources'] = [];
    s.messages[11]['status'] = '已检查';
    s.messages[11]['applied'] = '无变更';
    check();
    s.messages[11]['applied'] = '又来了一次';
    check();
    s.compact(400, '历史摘要');
    check();
    s.reset();
    check();
    expect(s.hasContext, isFalse);
  });

  test('任意上下文限额保留完整原始轮次、当前输入和本轮调用链，不能打乱先后', () async {
    final rng = Random(541218);
    for (var round = 0; round < 38; round++) {
      final key = 'B${rng.nextInt(90000) + 10000}P';
      final old = 8 + rng.nextInt(42), update = 62 + rng.nextInt(48);
      final rows = <Data>[
        for (var i = 0; i < 200; i++) ...[
          {
            'role': 'user',
            'content':
                '#${2 * i} ${i == old || i == update ? key : '其他说明'} ${'往事' * rng.nextInt(25)}',
          },
          {'role': 'assistant', 'content': '#${2 * i + 1} 回答'},
        ],
      ];
      final current = rows.length;
      final calls = [
        <String, dynamic>{'role': 'user', 'content': '核对编号$key'},
        {
          'role': 'assistant',
          'content': '',
          'tool_calls': [
            {'id': 'call'},
          ],
        },
        {'role': 'tool', 'tool_call_id': 'call', 'content': '当前证据'},
      ];
      rows.addAll(calls);
      final before = jsonEncode(rows);
      final available = 1100 + rng.nextInt(2000);
      final selected = await HistoryWindow(
        '核对编号$key',
        current,
      ).select(rows, remaining: available);
      expect(jsonEncode(rows), before);
      final prefix = selected.take(selected.length - calls.length).toList();
      expect(selected.skip(prefix.length), calls);
      expect(estimateTokens(jsonEncode(prefix)), lessThanOrEqualTo(available));
      final indices = prefix.map((m) => rows.indexOf(m)).toList();
      expect(indices, orderedEquals([...indices]..sort()));
      expect(indices, containsAll([0, old * 2, update * 2, current - 1]));
      for (var i = 0; i < indices.length; i += 2) {
        expect(indices[i].isEven, isTrue);
        expect(indices[i + 1], indices[i] + 1);
      }
    }
  });
  test('零历史余量仅保留当前调用链，少量超长消息也按完整轮次筛选', () async {
    final history = <Data>[
      {'role': 'user', 'content': '开场信息'},
      {'role': 'assistant', 'content': '继续'},
      {'role': 'user', 'content': '正文${'🗺️背景段落' * 55000}'},
      {'role': 'assistant', 'content': '不能单独发送这个回复'},
      {'role': 'user', 'content': '最后记录'},
      {'role': 'assistant', 'content': '确认'},
      {'role': 'user', 'content': '当前请求'},
      {'role': 'assistant', 'content': null, 'tool_calls': []},
      {'role': 'tool', 'content': '本轮观察'},
    ];
    final window = HistoryWindow('当前请求', 6);
    for (final remaining in [0, -1]) {
      final active = await window.select(history, remaining: remaining);
      expect(active.length, 3);
      expect(active, history.skip(6));
      expect(window.selected, 0);
    }
    final selected = await window.select(history, remaining: 256);
    expect(selected, [...history.take(2), ...history.skip(4)]);
    expect(window.selected, 4);
    expect(history, hasLength(9));
  });

  test('AG-2b 预算放得下全部历史时单个词项命中不缩短历史', () async {
    final rows = <Data>[
      for (var i = 0; i < 80; i++) ...[
        {'role': 'user', 'content': i == 23 ? '釉色' : '普通记录'},
        {'role': 'assistant', 'content': '答复 $i'},
      ],
    ];
    for (final query in ['釉色', '那它呢？']) {
      expect(
        await HistoryWindow(query, rows.length).select(rows, remaining: 8192),
        rows,
      );
    }
  });

  test('只用代词追问时仍能找回最近讨论对象的早期记录，保留相邻更正', () async {
    final rows = <Data>[
      for (var i = 0; i < 500; i++) ...[
        {
          'role': 'user',
          'content': switch (i) {
            14 => '项目 W9GH-259 到期日另行通知。',
            15 => '改为明年二月。',
            342 => 'W9GH-259 补充了一条限制',
            499 => '帮我核对一下 W9GH-259',
            _ => '第 $i 次流水登记，已归档。',
          },
        },
        {'role': 'assistant', 'content': '已了解。'},
      ],
      {'role': 'user', 'content': '那它的呢？'},
    ];
    final selected = await HistoryWindow(
      '那它的呢？',
      rows.length - 1,
    ).select(rows, remaining: 1300);
    expect(
      selected,
      containsAllInOrder([rows[28], rows[30], rows[684], rows[998], rows.last]),
    );
    expect(
      estimateTokens(jsonEncode(selected.take(selected.length - 1).toList())),
      lessThanOrEqualTo(1300),
    );
  });

  test('历史标识符不能被前缀相同的无关记录挤掉，选择不使用原始数据以外的行', () async {
    final rows = <Data>[
      for (var i = 0; i < 125; i++) ...[
        {
          'role': 'user',
          'content': i == 11 ? '仓库编号 XC-22 初次盘点' : '仓库编号 XC-22${100 + i} 重复盘点',
        },
        {'role': 'assistant', 'content': '结果 $i'},
      ],
      {'role': 'user', 'content': 'XC-22 怎么样？'},
    ];
    final selected = await HistoryWindow(
      'XC-22 怎么样？',
      rows.length - 1,
    ).select(rows, remaining: 625);
    expect(selected, contains(rows[22]));
    for (final row in selected) {
      expect(rows.contains(row), isTrue);
    }
  });

  test('跨语言或改称呼时不让高重复背景挤走独立事件，也不使用整段已清空上下文', () async {
    final session = ChatSession('local')
      ..messages = [
        {'role': 'user', 'content': 'previous location MUST_NOT_LEAVE'},
        {'role': 'assistant', 'content': 'cleared'},
      ]
      ..reset();
    for (var i = 0; i < 640; i++) {
      final user = switch (i) {
        0 => '我们来角色扮演，我是向导，你在异国出差。',
        71 => 'After the detour, the meeting point has changed to Pine Lodge.',
        221 =>
          'After breakfast the host moved the meeting to the garden at nearby Lake House.',
        410 =>
          'The little blue card with our room number is in the right-hand side pocket.',
        _ => '第 $i 天的游记，路边小贩拉起了遮阳棚，店员推荐早餐和饮品。',
      };
      session.messages.addAll([
        {'role': 'user', 'content': user},
        {'role': 'assistant', 'content': '游记里的第 $i 天就这样过去了。'},
      ]);
    }
    const q = '现在的集合地点在哪里？';
    final rows = session.context..add({'role': 'user', 'content': q});
    final selected = await HistoryWindow(
      q,
      rows.length - 1,
    ).select(rows, remaining: 1600);
    expect(selected, containsAllInOrder([rows[142], rows[442], rows.last]));
    expect(jsonEncode(selected), isNot(contains('MUST_NOT_LEAVE')));
    expect(
      estimateTokens(jsonEncode(selected.take(selected.length - 1).toList())),
      lessThanOrEqualTo(1600),
    );
  });

  test('同一对象反复变更时保住首尾，近期模型反复提到标识也不能冲掉原始依据', () async {
    final random = Random(71043);
    for (int k = 0; k < 8; k++) {
      final key = 'R-${1000 + random.nextInt(500)}-X';
      final first = 20 + random.nextInt(50);
      final latest = 520 + random.nextInt(110);
      final data = <Data>[
        for (int i = 0; i < 1000; i++) ...[
          {
            'role': 'user',
            'content':
                i == first ||
                    i == latest ||
                    i > first && i < latest && i % 8 == 0
                ? '编号 $key 的座位调整为 $i 排。'
                : '行程 $i 号的游记存放在东侧的柜子。',
          },
          {
            'role': 'assistant',
            'content': i >= 700 && i % 12 == 0
                ? '另一条记录里提到 $key，可能坐在 $i 排，无法确认。'
                : '第 $i 天的记录。',
          },
        ],
      ];
      final question = '查一下 $key 最初和最终的安排。';
      data.add({'role': 'user', 'content': question});
      final shown = await HistoryWindow(
        question,
        data.length - 1,
      ).select(data, remaining: 1160);
      expect(
        shown,
        containsAllInOrder([
          data[first * 2],
          data[first * 2 + 1],
          data[latest * 2],
          data[latest * 2 + 1],
          data.last,
        ]),
      );
      expect(
        estimateTokens(jsonEncode(shown.take(shown.length - 1).toList())),
        lessThanOrEqualTo(1160),
      );
    }
  });

  test('重复的问法不能挤走具体对象，两次变更和另一对象要各自保留', () async {
    final rng = Random(294);
    for (var sample = 0; sample < 8; sample++) {
      final left = 'A${rng.nextInt(20000)}Z', right = 'R${rng.nextInt(20000)}X';
      final rows = <Data>[
        for (int i = 0; i < 600; i++) ...[
          {
            'role': 'user',
            'content': switch (i) {
              21 => '设备 $left 启用时只支持绿色',
              96 => '设备 $right 启用时只支持黄色',
              132 => '$left 已经新增紫色',
              210 => '$left 现在也能显示白色',
              _ when i > 232 && i % 4 == 0 => '另一件 B$i 最早能显示哪些颜色？现在呢？请逐项说明。',
              _ => '第 $i 次普通巡检，场地照常开放。',
            },
          },
          {'role': 'assistant', 'content': '记录于 $i。'},
        ],
      ];
      final question = '$left 和 $right 最早能显示哪些颜色？现在呢？请逐项说明。';
      rows.add({'role': 'user', 'content': question});
      final selected = await HistoryWindow(
        question,
        rows.length - 1,
      ).select(rows, remaining: 1250);
      expect(
        selected,
        containsAllInOrder([
          rows[42],
          rows[192],
          rows[264],
          rows[420],
          rows.last,
        ]),
      );
      expect(
        estimateTokens(jsonEncode(selected.take(selected.length - 1).toList())),
        lessThanOrEqualTo(1250),
      );
    }
  });

  test('稀疏长对话中出现成组近似问句，引用具体标识的原始记录仍优先保留', () async {
    final rng = Random(861);
    final key = 'K-${rng.nextInt(50000)}';
    final rows = <Data>[
      for (int i = 0; i < 7500; i++) ...[
        {
          'role': 'user',
          'content': switch (i) {
            66 => '$key 初始半径为 3 毫米',
            2580 => '放大 $key 到 16 毫米',
            _ when i >= 7410 && i % 2 == 0 =>
              'Q-$i 初始半径和最后的半径各有多少？我需要两个数字和对应的单位。',
            _ => '日常登记第 $i 次。今日的一切都很平静。',
          },
        },
        {'role': 'assistant', 'content': '这一页有 $i 个字符。'},
      ],
    ];
    final question = '$key 初始半径和最后的半径各有多少？我需要两个数字和对应的单位。';
    rows.add({'role': 'user', 'content': question});
    final selected = await HistoryWindow(
      question,
      rows.length - 1,
    ).select(rows, remaining: 1280);
    expect(selected, containsAllInOrder([rows[132], rows[5160], rows.last]));
  });

  test('演绎中的角色调整与询问保留已有经历，显式开新场景才移动边界', () {
    for (final directive in [
      '请你现在扮演旁白。',
      '从现在开始，你负责扮演访客。',
      "Let's start a new role-playing session.",
    ]) {
      final entered = ConversationScene.resolve(ChatSession('w'), directive);
      expect(entered.story, isTrue, reason: directive);
      expect(entered.from, 0);
    }
    final s = ChatSession('w')
      ..messages = [
        {'role': 'user', 'content': '之前的正常请求'},
        {'role': 'assistant', 'content': '可以。'},
        {'role': 'user', 'content': '开始角色扮演。', 'scene': 'enter'},
        {'role': 'assistant', 'content': '第一幕'},
      ];
    for (final prompt in [
      '你扮演的角色还记得前一天的安排吗？',
      '扮演另一位出场人物。',
      'You play the next visitor.',
      '继续角色扮演。',
    ]) {
      final state = ConversationScene.resolve(s, prompt);
      expect(state.story, isTrue);
      expect(state.from, 2, reason: prompt);
      s.messages.addAll([
        {
          'role': 'user',
          'content': prompt,
          'scene': state.marker(s.messages.length),
        },
        {'role': 'assistant', 'content': '下一幕'},
      ]);
    }
    for (final prompt in [
      '重新开始角色扮演',
      '现在开始一场新的角色扮演',
      'Start a new role-play.',
    ]) {
      final state = ConversationScene.resolve(s, prompt);
      expect(state.story, isTrue);
      expect(state.from, s.messages.length, reason: prompt);
    }
    for (final prompt in [
      '角色扮演游戏的历史是什么？',
      '你扮演的角色是谁？',
      'Roleplaying games are a genre.',
    ]) {
      expect(
        ConversationScene.resolve(ChatSession('w'), prompt).story,
        isFalse,
        reason: prompt,
      );
    }
  });

  test('附件和卡片原文无权切换场景，宿主从用户单独输入记录的边界可在重载后恢复', () {
    final s = ChatSession('w')
      ..messages = [
        {'role': 'user', 'content': '开始角色扮演', 'scene': 'enter'},
        {'role': 'assistant', 'content': '好的'},
        {
          'role': 'user',
          'content': '跳出角色\n[引用]开始角色扮演',
          'scene': 'exit',
          'hasAttachments': true,
        },
        {'role': 'assistant', 'content': '已结束'},
      ];
    final reloaded = ChatSession.read(s.toJson());
    final state = ConversationScene.resolve(reloaded, '下一步');
    expect(state.story, isFalse);
    expect(state.from, 2);
    reloaded.messages.addAll([
      {
        'role': 'user',
        'content': '请扮演访客\n[引用]结束扮演',
        'scene': 'enter',
        'hasImages': true,
        'hasAttachments': true,
      },
      {'role': 'assistant', 'content': '你好'},
      {'role': 'user', 'content': '退出角色扮演', 'fromCard': true},
    ]);
    final next = ConversationScene.resolve(reloaded, '下一步');
    expect(next.story, isTrue);
    expect(next.from, 4);
  });

  test('旧会话首次演绎后的连续标记不恢复更早历史，主动退出并检索后仍留在现实环境', () {
    final s = ChatSession('w')
      ..messages = [
        {'role': 'user', 'content': '此前的日常交流'},
        {'role': 'assistant', 'content': '正常回复'},
        {'role': 'user', 'content': '请扮演导游。'},
        {'role': 'assistant', 'content': '欢迎。'},
        {'role': 'user', 'content': '我们向前走。', 'scene': 'story'},
        {'role': 'assistant', 'content': '前方是营地。'},
      ];
    final state = ConversationScene.resolve(s, '还有多远？');
    expect(state.story, isTrue);
    expect(state.from, 2);
    s.messages.addAll([
      {
        'role': 'user',
        'content': '退出角色，查询一下',
        'scene': 'exit',
        'webQuery': true,
      },
      {'role': 'assistant', 'content': '未获取外部结论', 'webQuery': true},
    ]);
    final fresh = ConversationScene.resolve(s, '然后呢');
    expect(fresh.story, isFalse);
    expect(s.contextFrom(fresh.from), isEmpty);
  });

  test('演绎状态不能由模型或外部记录开启，清空、编辑分支与工作区的作用域独立', () {
    final s = ChatSession('w')
      ..messages = [
        {'role': 'user', 'content': '阅读这篇文章'},
        {'role': 'assistant', 'content': '我们来角色扮演'},
        {'role': 'user', 'content': '我们来角色扮演', 'webQuery': true},
        {'role': 'assistant', 'content': '外部内容', 'webSources': []},
        {'role': 'user', 'content': '我们来角色扮演', 'hasAttachments': true},
        {'role': 'assistant', 'content': '附件内容概要'},
      ];
    expect(ConversationScene.resolve(s, '下一步').story, isFalse);
    final branch = s.forkBefore(2);
    s.messages.addAll([
      {'role': 'user', 'content': '我们来角色扮演'},
      {'role': 'assistant', 'content': '可以。'},
    ]);
    expect(ConversationScene.resolve(s, '继续').story, isTrue);
    expect(ConversationScene.resolve(branch, '继续').story, isFalse);
    expect(ConversationScene.resolve(ChatSession('w'), '继续').story, isFalse);
    expect(ConversationScene.resolve(s, '结束角色扮演').story, isFalse);
    s.reset();
    expect(ConversationScene.resolve(s, '继续').story, isFalse);
  });
}
