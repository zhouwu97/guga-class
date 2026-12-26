import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/ask_user.dart';
import 'package:guga_schedule/features/ai/question_card.dart';
import 'package:guga_schedule/ios.dart';

import '../tool/lang_capture.dart' show loadFonts, savePreview;

const _shots = bool.fromEnvironment('GUGA_CARD_SHOTS');
const _topic = {
  'id': 'topic',
  'question': '想先复习哪一章？',
  'options': ['极限', '导数', '积分'],
};
const _method = {
  'id': 'method',
  'question': '想用哪些方式复习？',
  'options': ['梳理公式', '做例题', '模拟考试'],
  'multiple': true,
};
const _time = {
  'id': 'time',
  'question': '每天能留多少时间？',
  'options': ['半小时', '一小时'],
};
AskRequest _ask(List<Map<String, Object>> questions) =>
    AskRequest.parse({'questions': questions});

Widget _page(
  Widget child, {
  Brightness mode = Brightness.light,
  double scale = 1,
  GlobalKey? shot,
}) => MaterialApp(
  theme: ThemeData(brightness: mode, fontFamily: _shots ? 'PreviewCJK' : null),
  home: Scaffold(
    body: MediaQuery(
      data: MediaQueryData(
        textScaler: TextScaler.linear(scale),
        disableAnimations: scale > 1,
      ),
      child: SingleChildScrollView(
        child: RepaintBoundary(
          key: shot,
          child: Material(
            child: Padding(padding: const EdgeInsets.all(18), child: child),
          ),
        ),
      ),
    ),
  ),
);

Future<void> _tap(WidgetTester t, String text) async {
  final target = find.text(text);
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

void main() {
  if (_shots) {
    setUpAll(() async {
      await loadFonts();
      await Directory('build/ask-queue').create(recursive: true);
    });
  }
  late List<AskResult> results;
  setUp(() => results = []);
  QuestionCard live(WidgetTester t, AskRequest request) => QuestionCard(
    request: request,
    expiresAt: t.binding.clock.now().add(QuestionCard.lifetime),
    now: t.binding.clock.now,
    onResult: results.add,
    containsCredential: (s) => s.contains('私密值'),
  );
  testWidgets('单选即交，结果原位显示，不能再次操作', (t) async {
    await t.pumpWidget(_page(live(t, _ask([_topic]))));
    expect(find.text('提交回答'), findsNothing);
    expect(find.text('自己填写'), findsOneWidget);
    await t.tap(find.text('极限'));
    await t.tap(find.text('导数'));
    await t.pumpAndSettle();
    expect(results.single.answers.single.selected, ['极限']);
    expect(find.text('已回答'), findsOneWidget);
    expect(find.text('自己填写'), findsNothing);
    expect(find.text('导数'), findsNothing);
  });
  testWidgets('多选和自填可同时提交，敏感、超长的内容留在卡内修改', (t) async {
    await t.pumpWidget(_page(live(t, _ask([_method]))));
    await _tap(t, '做例题');
    await _tap(t, '梳理公式');
    await _tap(t, '自己填写');
    final field = find.byType(TextField);
    for (final bad in ['私密值', '字' * 301]) {
      await t.enterText(field, bad);
      await _tap(t, '提交回答');
      expect(results, isEmpty);
      expect(t.widget<TextField>(field).controller!.text, bad);
    }
    await t.enterText(field, '先做基础题');
    await _tap(t, '提交回答');
    final answer = results.single.answers.single;
    expect(answer.selected, ['梳理公式', '做例题']);
    expect(answer.custom, '先做基础题');
  });
  testWidgets('三题逐页前进，返回改第一题，保留后续草稿，最后一次提交', (t) async {
    await t.pumpWidget(_page(live(t, _ask([_topic, _method, _time]))));
    expect(find.text('1/3'), findsOneWidget);
    expect(find.text('半小时'), findsNothing);
    await _tap(t, '极限');
    expect(find.text('2/3'), findsOneWidget);
    await _tap(t, '做例题');
    await _tap(t, '下一题');
    await _tap(t, '自己填写');
    await t.enterText(find.byType(TextField), '四十分钟');
    await _tap(t, '上一题');
    await _tap(t, '上一题');
    await _tap(t, '导数');
    await _tap(t, '下一题');
    expect(find.text('3/3'), findsOneWidget);
    expect(find.text('四十分钟'), findsOneWidget);
    await _tap(t, '半小时');
    expect(results, isEmpty);
    await _tap(t, '提交回答');
    final answers = results.single.answers;
    expect(answers.map((a) => a.selected.single), ['导数', '做例题', '半小时']);
    expect(answers.last.custom, isNull);
  });
  testWidgets('跳过单题立即继续，末题跳过等确认，返回也可改选', (t) async {
    await t.pumpWidget(_page(live(t, _ask([_topic]))));
    await _tap(t, '跳过');
    expect(results.single.status, AskStatus.skipped);
    await t.pumpWidget(_page(live(t, _ask([_time, _topic]))));
    await _tap(t, '跳过');
    await _tap(t, '跳过');
    expect(results, hasLength(1));
    await _tap(t, '提交回答');
    expect(results.last.status, AskStatus.skipped);
    expect(find.text('已跳过'), findsWidgets);
  });
  testWidgets('无选项直接填写，关闭前可以返回，放弃不交半份草稿', (t) async {
    await t.pumpWidget(
      _page(
        live(
          t,
          _ask([
            {'id': 't', 'question': '哪天？'},
          ]),
        ),
      ),
    );
    await t.enterText(find.byType(TextField), '周三');
    await t.tap(find.byTooltip('关闭问题'));
    await t.pumpAndSettle();
    await _tap(t, '返回填写');
    expect(find.text('周三'), findsOneWidget);
    await t.tap(find.byTooltip('关闭问题'));
    await t.pumpAndSettle();
    await _tap(t, '放弃回答');
    expect(results.single.status, AskStatus.dismissed);
    expect(results.single.answers, isEmpty);
    expect(find.text('周三'), findsNothing);
  });
  testWidgets('翻页不续时，前四分钟无提示，最后一分钟倒数，五分钟封存', (t) async {
    await t.pumpWidget(_page(live(t, _ask([_topic, _time]))));
    await _tap(t, '积分');
    await t.pump(const Duration(minutes: 3, seconds: 58));
    expect(find.textContaining('还剩'), findsNothing);
    await t.pump(const Duration(seconds: 2));
    expect(find.text('还剩 60 秒'), findsOneWidget);
    await t.pump(const Duration(seconds: 18));
    expect(find.text('还剩 42 秒'), findsOneWidget);
    await t.pump(const Duration(seconds: 42));
    await t.pumpAndSettle();
    expect(results.single.status, AskStatus.expired);
    expect(results.single.answers, isEmpty);
    expect(find.text('已过期'), findsOneWidget);
    expect(find.text('提交回答'), findsNothing);
  });
  testWidgets('系统休眠跨过截止点，定时器未唤醒时点选也不能迟交', (t) async {
    var now = DateTime.utc(2026);
    await t.pumpWidget(
      _page(
        QuestionCard(
          request: _ask([_topic]),
          expiresAt: now.add(QuestionCard.lifetime),
          now: () => now,
          onResult: results.add,
        ),
      ),
    );
    now = now.add(QuestionCard.lifetime);
    await _tap(t, '极限');
    expect(results.single.status, AskStatus.expired);
  });
  for (final mode in Brightness.values) {
    testWidgets('${mode.name} · 320 宽大字长题长选项、滚动、只读换行和减弱动效', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 520);
      addTearDown(t.view.reset);
      final title = '哪一天方便复习课程？' * 5;
      final custom = '周三可以先复习极限，周五下午再做积分练习。' * 5;
      final request = _ask([
        {
          'id': 'q',
          'question': title,
          'options': ['本周三上午高等数学课程结束以后', '本周五下午'],
        },
      ]);
      final key = GlobalKey();
      await t.pumpWidget(
        _page(live(t, request), mode: mode, scale: 1.6, shot: key),
      );
      await _tap(t, '自己填写');
      await t.enterText(find.byType(TextField), custom);
      // 等多行输入框完成增高和光标滚动后，再把下方的提交按钮滚到屏内。
      await t.pumpAndSettle();
      await _tap(t, '提交回答');
      final answer = results.single;
      await t.pumpWidget(
        _page(QuestionCard.history(answer), mode: mode, scale: 1.6, shot: key),
      );
      await t.pumpAndSettle();
      final q = find.text(title), a = find.text(custom);
      expect(t.getTopLeft(a).dy, greaterThanOrEqualTo(t.getBottomLeft(q).dy));
      expect(t.getSize(a).height, greaterThan(60));
      final context = t.element(q);
      expect(t.widget<Text>(q).style!.color, IosColors.of(context).secondary);
      expect(
        t.widget<Text>(a).style!.color,
        Theme.of(context).colorScheme.onSurface,
      );
      expect(
        t.widget<Text>(a).style!.fontWeight!.value,
        greaterThanOrEqualTo(FontWeight.w600.value),
      );
      expect(find.byType(TextField), findsNothing);
      if (_shots) {
        await savePreview(
          t,
          key,
          File('build/ask-queue/answer-${mode.name}.png'),
        );
      }
      for (final closed in [
        request.end(AskStatus.expired),
        request.submit([const AskAnswer.skip('q')]),
      ]) {
        await t.pumpWidget(
          _page(QuestionCard.history(closed), mode: mode, scale: 1.6),
        );
        await t.pumpAndSettle();
        expect(find.text('自己填写'), findsNothing);
      }
      expect(t.takeException(), isNull);
    });
    testWidgets('${mode.name} · 多选题回退和整组只读', (t) async {
      final key = GlobalKey();
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 740);
      addTearDown(t.view.reset);
      await t.pumpWidget(
        _page(live(t, _ask([_topic, _method, _time])), mode: mode, shot: key),
      );
      await _tap(t, '极限');
      await _tap(t, '梳理公式');
      await _tap(t, '做例题');
      if (_shots) {
        await savePreview(
          t,
          key,
          File('build/ask-queue/question-${mode.name}.png'),
        );
      }
      await _tap(t, '下一题');
      await _tap(t, '跳过');
      await _tap(t, '提交回答');
      expect(results.single.answers.last.skipped, isTrue);
      expect(find.text('已跳过'), findsOneWidget);
    });
  }
}
