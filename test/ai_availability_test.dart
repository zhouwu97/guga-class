import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/components/card_model.dart';
import 'package:guga_schedule/features/ai/components/availability_binding.dart';
import 'package:guga_schedule/features/ai/components/card_state.dart';
import 'package:guga_schedule/features/ai/components/cards.dart';
import 'package:guga_schedule/features/ai/components/renderer.dart';
import 'package:guga_schedule/features/ai/reply_protocol.dart';
import 'package:guga_schedule/features/ai/turn_decision.dart';
import 'package:guga_schedule/features/ai/turn_shape.dart';
import 'package:guga_schedule/features/ai/skills.dart';
import 'package:guga_schedule/features/ai/session_availability.dart';
import 'package:guga_schedule/features/ai/tools.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

Widget _card(
  LocalTerm term,
  CardStateStore state, {
  Map<String, dynamic> options = const {},
  GugaCardActions actions = const GugaCardActions(),
  String session = 's',
  double width = 354,
  double scale = 1,
  Brightness brightness = Brightness.light,
  bool disableAnimations = false,
}) => MaterialApp(
  theme: ThemeData(brightness: brightness),
  home: Scaffold(
    body: MediaQuery(
      data: MediaQueryData(
        textScaler: TextScaler.linear(scale),
        disableAnimations: disableAnimations,
      ),
      child: SingleChildScrollView(
        child: Center(
          child: SizedBox(
            width: width,
            child: GugaCardRenderer(
              raw: jsonEncode({
                'type': 'free_time',
                'data': {
                  'from': '2027-05-03',
                  'to': '2027-05-09',
                  'min_minutes': 120,
                  ...options,
                },
              }),
              term: term,
              state: state,
              workspaceId: term.id,
              sessionId: session,
              messageId: 'one',
              actions: actions,
              fallback: (_) => const Text('解析失败'),
            ),
          ),
        ),
      ),
    ),
  ),
);

// 每天 08:00 起都有 4 小时，周一和周五分别有 11 和 8 小时。
LocalTerm _week() {
  final term = LocalTerm.create('课表');
  for (var d = 3; d <= 9; d++) {
    term.saveExam(
      LocalExam(
        id: 'exam$d',
        name: '考试',
        date: '2027-05-0$d',
        start: switch (d) {
          3 => '19:00',
          7 => '16:00',
          _ => '12:00',
        },
        end: '22:00',
        location: '',
      ),
    );
  }
  return term;
}

Finder _day(int d) => find.byKey(ValueKey('availability-day-2027-05-0$d'));
final _timeline = find.byKey(const ValueKey('availability-timeline'));
final _hours = find.byKey(const ValueKey('availability-hours'));
final _minutes = find.byKey(const ValueKey('availability-minutes'));

void main() {
  test('空档协议只接受本轮真实范围和有限组合，纯文本、未查询及权限关闭均不出卡', () {
    final session = SessionAvailability();
    var permitted = true;
    ReplyProtocol answer(String request, {bool automatic = true}) =>
        ReplyProtocol(
          request,
          decision: TurnDecision.resolve(
            text: request,
            skill: AiSkill.freeTime,
            scene: const ConversationScene(),
          ),
          availability: AvailabilityBinding(
            session,
            request,
            automatic: automatic,
            allowed: () => permitted,
          ),
        );
    const suggested =
        '正文\n```guga-card\n{"type":"free_time","data":{"period":"morning","min_minutes":60,"view":"timeline","sections":["chart","send","filters"],"slots":["虚假"],"url":"外部","save":true}}\n```';
    const old =
        '正文\n```guga-card\n{"type":"free_time","data":{"from":"2099-01-01","to":"2099-01-31","title":"假标题","id":"假ID"}}\n```';
    final reply = answer('下午找一个半小时的空档');
    expect(reply.present(suggested, streaming: false), '正文');
    expect(reply.present(old, streaming: false), '正文');
    session.observe('{"error":"失败"}');
    expect(reply.present(suggested, streaming: false), '正文');
    session.observe('{"2027-06-16":[],"2027-06-17":["15:15–17:45"]}');
    final result = reply.present('$suggested\n$old', streaming: false);
    expect(RegExp('```guga-card').allMatches(result), hasLength(1));
    expect(result, contains('"from":"2027-06-16"'));
    expect(result, contains('"to":"2027-06-17"'));
    expect(result, contains('"min_minutes":90'));
    expect(result, contains('"period":"afternoon"'));
    expect(result, contains('"view":"timeline"'));
    expect(result, contains('"sections":["summary","chart","filters"]'));
    for (final rejected in ['虚假', '2099', '假标题', '假ID', '外部', 'send', 'save']) {
      expect(result, isNot(contains(rejected)));
    }
    expect(answer('查空档，只要文字').present(suggested, streaming: false), '正文');
    expect(answer('只要代码').present(old, streaming: false), '正文');
    expect(
      answer('没有图', automatic: false).present('正文', streaming: false),
      '正文',
    );
    expect(reply.present('正文', streaming: true), '正文');
    expect(reply.present('正文', streaming: false), contains('"min_minutes":90'));
    expect(reply.present(old, streaming: false), isNot(contains('2099')));
    expect(
      answer('找1小时30分钟的空档').present('正文', streaming: false),
      contains('"min_minutes":90'),
    );
    expect(answer('连续十五小时的空档').present('正文', streaming: false), '正文');
    final long = const FreeSlotEntry(
      date: '2027-07-16',
      start: '08:00',
      end: '22:00',
      minutes: 840,
    ).draft(840).items.single;
    expect(long.minutes, 720);
    expect(long.end, '20:00');
    permitted = false;
    expect(reply.present(suggested, streaming: false), '正文');
    expect(
      parseGugaCard(
        old.split('\n')[2],
        LocalTerm.create('课表'),
        allowFreeTime: false,
      ),
      isNull,
    );
  });

  test('起止时间与课表工具一致，对照独立的分钟占用表验证重叠与时段边界', () {
    final rng = Random(52081);
    final from = DateTime.utc(2027, 5, 3);
    for (var attempt = 0; attempt < 48; attempt++) {
      final term = LocalTerm.create('课表');
      final taken = List.filled(24 * 60, false);
      for (var i = 0; i < attempt % 9; i++) {
        final begin = rng.nextInt(1400);
        final end = min(begin + rng.nextInt(360) + 1, 1439);
        taken.fillRange(begin, end, true);
        term.saveExam(
          LocalExam(
            id: 'e$i',
            name: '考试',
            date: '2027-05-03',
            start: slotClock(begin),
            end: slotClock(end),
            location: '',
          ),
        );
      }
      final gaps = freeTimeByDay(events(term), from, from).values.single;
      expect(
        [
          for (final s in gaps)
            for (var i = s.start; i < s.end; i++) i,
        ],
        [
          for (var i = 480; i < 1320; i++)
            if (!taken[i]) i,
        ],
      );
      final card =
          parseGugaCard(
                '{"type":"free_time","data":{"from":"2027-05-03","to":"2027-05-03"}}',
                term,
              )
              as FreeTimeCardSpec;
      final result = jsonDecode(
        queryTerm(term, 'find_free_time', {'from': card.from, 'to': card.to}),
      );
      expect(result[card.from], [
        for (final s in card.matching(1, FreePeriod.all)) '${s.start}–${s.end}',
      ]);
      for (final period in FreePeriod.values) {
        final minutes = rng.nextInt(200) + 15;
        final expected = <int>[];
        for (var j = period.start; j < period.end;) {
          if (taken[j]) {
            j++;
            continue;
          }
          final start = j;
          while (j < period.end && !taken[j]) {
            j++;
          }
          if (j - start >= minutes) {
            expected.addAll(List.generate(j - start, (i) => start + i));
          }
        }
        expect([
          for (final s in card.matching(minutes, period))
            for (var i = 0; i < s.minutes; i++) s.startMinute + i,
        ], expected);
      }
    }
  });

  test('独立题名和指代追问分开处理，简答、纯代码不强求长推导', () {
    expect(TurnShape.startsTopic('斐波那契'), isTrue);
    for (final task in ['快速排序', '讲解傅里叶变换', '什么是协程？', '动态规划？']) {
      expect(TurnShape.startsTopic(task), isTrue, reason: task);
    }
    for (final task in [
      '讲解一下',
      '解释一下刚才的题',
      '二分查找这一步',
      '那如果换成负数',
      '讲讲第二种方法',
      '怎么来的？',
    ]) {
      expect(TurnShape.startsTopic(task), isFalse, reason: task);
    }
  });

  testWidgets('重叠考试切开空档，调整门槛恢复短时段，跨会话隔离，实时刷新课表', (tester) async {
    final state = CardStateStore.ephemeral();
    addTearDown(state.dispose);
    final term = LocalTerm.create('课表');
    void busy(String id, String begin, String end) => term.saveExam(
      LocalExam(
        id: id,
        name: id,
        date: '2027-05-03',
        start: begin,
        end: end,
        location: '',
      ),
    );
    busy('a', '09:00', '14:00');
    busy('b', '11:00', '17:00');
    busy('c', '18:00', '22:30');
    Widget build(String session) => _card(
      term,
      state,
      session: session,
      width: 286,
      scale: 1.65,
      brightness: Brightness.dark,
    );
    await tester.pumpWidget(build('a'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('availability-timeline')), findsOneWidget);
    expect(find.text('84 小时'), findsOneWidget);
    final slider = find.byKey(const ValueKey('availability-minutes'));
    tester.widget<Slider>(slider).onChanged!(60);
    await tester.pumpAndSettle();
    expect(find.text('86 小时'), findsOneWidget);
    final mon = find.byKey(const ValueKey('availability-day-2027-05-03'));
    await tester.ensureVisible(mon);
    await tester.tap(mon);
    await tester.pumpAndSettle();
    expect(find.text('08:00–09:00'), findsOneWidget);
    expect(find.text('17:00–18:00'), findsOneWidget);
    await tester.pumpWidget(build('b'));
    await tester.pumpAndSettle();
    expect(find.text('84 小时'), findsOneWidget);
    busy('d', '07:50', '09:05');
    await tester.pumpWidget(build('a'));
    await tester.pumpAndSettle();
    expect(find.text('85 小时'), findsOneWidget);
    expect(find.text('08:00–09:00'), findsNothing);
    expect(find.text('17:00–18:00'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('时间轴拖到剩两段、一段、零段再拖回，七行尺寸不变且只列选中日', (tester) async {
    final state = CardStateStore.ephemeral();
    addTearDown(state.dispose);
    final term = _week();
    await tester.pumpWidget(_card(term, state));
    await tester.pumpAndSettle();
    final size = tester.getSize(_timeline);
    await tester.ensureVisible(_minutes);
    final slider = tester.widget<Slider>(_minutes);
    final track = slider.padding!
        .resolve(TextDirection.ltr)
        .deflateRect(tester.getRect(_minutes));
    Offset point(double minutes) => Offset(
      track.left +
          track.width * (minutes - slider.min) / (slider.max - slider.min),
      track.center.dy,
    );
    final drag = await tester.startGesture(point(slider.value));
    await drag.moveTo(point(225));
    await tester.pump();
    Future<void> move(double minutes, int days) async {
      await drag.moveTo(point(minutes));
      await tester.pumpAndSettle();
      expect(find.text('$days 天'), findsOneWidget);
      expect(_timeline, findsOneWidget);
      expect(tester.getSize(_timeline), size);
      for (var d = 3; d <= 9; d++) {
        expect(_day(d), findsOneWidget);
        final semantics = find
            .ancestor(of: _day(d), matching: find.byType(Semantics))
            .first;
        expect(
          tester.widget<Semantics>(semantics).properties.selected,
          days > 0 && d == 3,
        );
        if (days == 0) expect(tester.widget<InkWell>(_day(d)).onTap, isNull);
      }
      expect(find.byIcon(Icons.check_circle_rounded), findsNothing);
      expect(
        find.text('08:00–19:00'),
        days == 0 ? findsNothing : findsOneWidget,
      );
      expect(find.text('08:00–16:00'), findsNothing);
    }

    await move(360, 2);
    await move(570, 1);
    await move(840, 0);
    expect(find.text('这段时间没有符合条件的空档'), findsOneWidget);
    expect(find.text('查看全部时段 · 15 分钟起'), findsOneWidget);
    await move(120, 7);
    await drag.up();
    await tester.pumpAndSettle();
    expect(find.text('5月3日 周一'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('筛掉选中日先向后找，再向前找，回放两段时保留时间轴和选中日', (tester) async {
    final state = CardStateStore.ephemeral();
    addTearDown(state.dispose);
    final term = _week();
    Widget build() => _card(term, state, options: {'min_minutes': 240});
    await tester.pumpWidget(build());
    await tester.pumpAndSettle();
    for (final date in [5, 9]) {
      await tester.tap(_day(date));
      await tester.pumpAndSettle();
      expect(find.text('08:00–12:00'), findsOneWidget);
      await tester.tap(find.byTooltip('增加 15 分钟'));
      await tester.pumpAndSettle();
      expect(find.text('5月7日 周五'), findsOneWidget);
      expect(find.text('5月3日 周一'), findsNothing);
      if (date == 5) {
        await tester.tap(find.byTooltip('减少 15 分钟'));
        await tester.pumpAndSettle();
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(build());
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(_minutes).value, 255);
    expect(_timeline, findsOneWidget);
    expect(find.text('5月7日 周五'), findsOneWidget);
    expect(find.text('5月3日 周一'), findsNothing);
  });

  group('筛掉选中日后选择最近的空档日', () {
    // 门槛从 120 提到 135 分钟后，只剩 3、6、7 日。
    const spec = FreeTimeCardSpec(
      title: '空闲时段',
      cardKey: 'nearest-day',
      from: '2027-05-03',
      to: '2027-05-09',
      minMinutes: 120,
      options: AvailabilityOptions(),
      gaps: {
        '2027-05-03': [(start: 480, end: 660)],
        '2027-05-04': [(start: 480, end: 600)],
        '2027-05-05': [],
        '2027-05-06': [(start: 480, end: 660)],
        '2027-05-07': [(start: 480, end: 660)],
        '2027-05-08': [],
        '2027-05-09': [(start: 480, end: 600)],
      },
    );

    Future<List<String?>> filterOut(WidgetTester tester, int day) async {
      final dates = <String?>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: FreeTimeCard(spec, onChange: (s) => dates.add(s.date)),
            ),
          ),
        ),
      );
      await tester.tap(_day(day));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('增加 15 分钟'));
      await tester.pumpAndSettle();
      expect(find.text('3 天'), findsOneWidget);
      return dates;
    }

    testWidgets('往后有两天可选，选中并上报最近的 6 日', (tester) async {
      final dates = await filterOut(tester, 4);
      expect(dates, ['2027-05-04', '2027-05-06']);
      expect(find.text('5月6日 周四'), findsOneWidget);
    });

    testWidgets('往后没有空档，往前三天可选，选中并上报最近的 7 日', (tester) async {
      final dates = await filterOut(tester, 9);
      expect(dates, ['2027-05-09', '2027-05-07']);
      expect(find.text('5月7日 周五'), findsOneWidget);
    });
  });

  testWidgets('切换时段从默认选中日向后找，回调只上报实际选中项或空值', (tester) async {
    const spec = FreeTimeCardSpec(
      title: '空闲时段',
      cardKey: 'week',
      from: '2027-05-03',
      to: '2027-05-07',
      minMinutes: 120,
      options: AvailabilityOptions(period: FreePeriod.morning),
      gaps: {
        '2027-05-03': [(start: 720, end: 960)],
        '2027-05-04': [(start: 480, end: 720)],
        '2027-05-05': [(start: 480, end: 900)],
        '2027-05-06': [(start: 480, end: 720)],
        '2027-05-07': [],
      },
    );
    final changes = <AvailabilitySelection>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: FreeTimeCard(spec, onChange: changes.add),
          ),
        ),
      ),
    );
    expect(changes, isEmpty);
    expect(find.text('5月4日 周二'), findsOneWidget);
    await tester.tap(find.text('下午'));
    await tester.pumpAndSettle();
    expect(find.text('5月5日 周三'), findsOneWidget);
    await tester.tap(find.text('晚上'));
    await tester.pumpAndSettle();
    expect(changes, [
      (
        minutes: 120,
        period: FreePeriod.afternoon,
        date: '2027-05-05',
        start: '12:00',
      ),
      (minutes: 120, period: FreePeriod.evening, date: null, start: null),
    ]);
  });

  testWidgets('初始上午为柱状图，切到全部、无结果、重置和回放仍为柱状图', (tester) async {
    final state = CardStateStore.ephemeral();
    addTearDown(state.dispose);
    final term = _week();
    Widget build() => _card(term, state, options: {'period': 'morning'});
    await tester.pumpWidget(build());
    await tester.pumpAndSettle();
    expect(_hours, findsOneWidget);
    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    expect(_hours, findsOneWidget);
    await tester.tap(find.text('晚上'));
    await tester.pumpAndSettle();
    expect(find.text('0 天'), findsOneWidget);
    expect(_hours, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(build());
    await tester.pumpAndSettle();
    expect(_hours, findsOneWidget);
    await tester.tap(find.text('查看全部时段 · 15 分钟起'));
    await tester.pumpAndSettle();
    expect(_hours, findsOneWidget);
    expect(find.text('08:00–19:00'), findsOneWidget);
    expect(find.text('08:00–16:00'), findsNothing);
  });

  testWidgets('初始两段的简表放宽到七段及回放时仍列全部空档', (tester) async {
    final state = CardStateStore.ephemeral();
    addTearDown(state.dispose);
    final term = _week();
    Widget build() => _card(term, state, options: {'min_minutes': 300});
    await tester.pumpWidget(build());
    await tester.pumpAndSettle();
    expect(find.text('2 天'), findsOneWidget);
    tester.widget<Slider>(_minutes).onChanged!(120);
    await tester.pumpAndSettle();
    expect(_timeline, findsNothing);
    expect(find.text('08:00–12:00'), findsNWidgets(5));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(build());
    await tester.pumpAndSettle();
    expect(_timeline, findsNothing);
    expect(_hours, findsNothing);
    expect(find.text('08:00–12:00'), findsNWidgets(5));
  });

  for (final reduce in [false, true]) {
    testWidgets(reduce ? '减少动画时色段和柱高一帧到位' : '色段和柱高的缩短、消失和重现均过渡 150 毫秒', (
      tester,
    ) async {
      final state = CardStateStore.ephemeral();
      addTearDown(state.dispose);
      final term = _week();
      for (final view in ['timeline', 'hours']) {
        await tester.pumpWidget(
          _card(
            term,
            state,
            session: view,
            options: {'view': view},
            disableAnimations: reduce,
          ),
        );
        await tester.pumpAndSettle();
        double length() {
          final bar = find
              .descendant(of: _day(3), matching: find.byType(DecoratedBox))
              .last;
          final size = tester.getSize(bar);
          return view == 'timeline' ? size.width : size.height;
        }

        final full = length();
        Future<void> transition(double target) async {
          final before = length();
          await tester.pump();
          if (!reduce) {
            await tester.pump(const Duration(milliseconds: 75));
            expect(
              length(),
              inExclusiveRange(min(before, target), max(before, target)),
            );
            await tester.pump(const Duration(milliseconds: 75));
          }
          expect(length(), closeTo(target, .01));
        }

        await tester.ensureVisible(find.text('上午'));
        await tester.tap(find.text('上午'));
        await transition(full * 240 / 660);
        tester.widget<Slider>(_minutes).onChanged!(300);
        await transition(0);
        tester.widget<Slider>(_minutes).onChanged!(120);
        await transition(full * 240 / 660);
      }
    });
  }

  testWidgets('仅有两段时用简表，没有匹配可放宽条件，预览按选中的起点和时长生成', (tester) async {
    final state = CardStateStore.ephemeral();
    addTearDown(state.dispose);
    final term = LocalTerm.create('两天课表');
    StudyPlanCardSpec? preview;
    await tester.pumpWidget(
      _card(
        term,
        state,
        options: {'to': '2027-05-04', 'min_minutes': 300},
        actions: GugaCardActions(
          onSaveStudyPlan: (spec) {
            preview = spec;
            return false;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('availability-hours')), findsNothing);
    expect(find.text('08:00–22:00'), findsNWidgets(2));
    await tester.tap(find.text('晚上'));
    await tester.pumpAndSettle();
    expect(find.text('安排复习计划'), findsNothing);
    await tester.tap(find.textContaining('查看全部时段'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('08:00–22:00').last);
    await tester.tap(find.text('安排复习计划'));
    await tester.pumpAndSettle();
    expect(preview?.items.single.date, '2027-05-04');
    expect(preview?.items.single.start, '08:00');
    expect(preview?.items.single.end, '08:15');
    expect(tester.takeException(), isNull);
  });

  testWidgets('一周相同空档只展示一次，切换时段即时复算总时长和选中的计划日期', (tester) async {
    final state = CardStateStore.ephemeral();
    addTearDown(state.dispose);
    final term = LocalTerm.create('空白课表');
    FreeSlotEntry? selection;
    await tester.pumpWidget(
      _card(
        term,
        state,
        actions: GugaCardActions(onPlanFreeSlot: (slot) => selection = slot),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('98 小时'), findsOneWidget);
    expect(find.text('7 天'), findsOneWidget);
    expect(find.byKey(const ValueKey('availability-hours')), findsOneWidget);
    expect(find.text('+ 复习计划'), findsOneWidget);
    await tester.tap(find.text('下午'));
    await tester.pumpAndSettle();
    expect(find.text('42 小时'), findsOneWidget);
    expect(find.textContaining('12:00–18:00'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('availability-day-2027-05-07')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('+ 复习计划'));
    expect(selection?.date, '2027-05-07');
    expect(selection?.start, '12:00');
    expect(selection?.end, '18:00');
    expect(tester.takeException(), isNull);
  });
}
