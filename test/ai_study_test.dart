import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_settings.dart' show AiProfiles;
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';
import 'package:guga_schedule/features/ai/glass.dart';
import 'package:guga_schedule/features/ai/memory/periodic_review.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/plain_reply.dart';
import 'package:guga_schedule/features/ai/reply_protocol.dart';
import 'package:guga_schedule/features/ai/session.dart' show ChatSession;
import 'package:guga_schedule/features/ai/study/course.dart';
import 'package:guga_schedule/features/ai/study/pages.dart';
import 'package:guga_schedule/features/ai/study/quiz.dart';
import 'package:guga_schedule/features/ai/study/sample.dart';
import 'package:guga_schedule/features/ai/study/shelf.dart';
import 'package:guga_schedule/features/ai/study/topic.dart';
import 'package:guga_schedule/features/ai/turn_input.dart'
    show MessageEdit, TurnInput;

const _source =
    '''{"title":"叙述视角","lessons":[{"title":"叙述者","minutes":5,"summary":"先看谁在讲。","example":"我看见故乡。","questions":[["第一人称是哪句？",["他看见了","我看见了"],1,"叙述者用我自称。"],["叙述者等于作者吗？",["不一定","一定"],0,"小说允许虚构。"]]},{"title":"视野","minutes":7,"questions":[["全知视角可跨人物吗？",["可以","不可以"],0,"知道多个人的内心。"]]}]}''';

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f.last);
  await t.pumpAndSettle();
  await t.tap(f.last);
  await t.pumpAndSettle();
}

void main() {
  test('普通输入不推断换科，已有学习记录后更换附件才隔离历史', () {
    final session = ChatSession('term');
    final rows = session.messages;
    const course = '```guga-study\n$_source\n```';
    const attachment = (
      name: '讲义.txt',
      image: null,
      mime: null,
      content: '新材料',
      view: null,
    );
    TurnInput prepare({bool file = false, StudyIntent? explicit}) =>
        TurnInput.prepare(
          session: session,
          input: '换个话题，带我学古诗',
          profiles: AiProfiles([]),
          files: [if (file) attachment],
          study: explicit,
          disabled: {},
          notice: fail,
        )!;

    rows.add({'role': 'user', 'content': course});
    rows.add({'role': 'assistant', 'content': '普通聊天'});
    expect(prepare(file: true).study, isNull);
    expect(prepare(explicit: StudyIntent.quote).study, StudyIntent.quote);

    rows.last['content'] = course;
    expect(studyContextStart(rows, 1), isNull);
    expect(prepare().study, isNull);
    expect(prepare(file: true).study, StudyIntent.material);
    expect(studyHistory(course, titles: true), contains('叙述视角'));
    expect(studyHistory(course, titles: true), isNot(contains('第一人称')));
    expect(studyHistory(course, titles: true), isNot(contains('我看见了')));

    rows.add({'role': 'user', 'content': '另起一段', 'switchesTopic': true});
    expect(prepare(file: true).study, isNull);
    rows.last['studyIntent'] = StudyIntent.start.name;
    expect(prepare(file: true).study, StudyIntent.material);
    rows.last.remove('studyIntent');
    rows.add({'role': 'assistant', 'content': '~~~trace\n{}\n~~~'});
    expect(prepare(file: true).study, StudyIntent.material);
  });
  test('重发已引用的题目时沿用来源，全选改为其他问题后恢复普通聊天', () {
    final session = ChatSession('term');
    final source = {
      'role': 'user',
      'content': '讲讲思路。\n原题里的重要条件。\n题目选项',
      'studyIntent': 'quote',
    };
    final edit = MessageEdit.fromMessage(session, source);
    StudyIntent? edited(MessageEdit value) => TurnInput.prepare(
      session: session,
      input: '',
      profiles: AiProfiles([]),
      files: const [],
      disabled: {},
      notice: fail,
      edit: value,
    )!.study;
    expect(edited(edit), StudyIntent.quote);
    expect(edited(edit.withText('提示一下。\n原题里的重要条件。\n题目选项')), StudyIntent.quote);
    expect(edited(edit.withText('讲讲别的思路。')), isNull);
  });

  test('引用成绩后加附件不登记手输段，周期整理也排除旧版误登记的引用', () {
    const policy = MemoryPolicy(
      builtinEnabled: true,
      providerUrl: 'https://example.org',
    );
    for (final study in [null, StudyIntent.quote]) {
      final session = ChatSession('term');
      const text = '这是引用的成绩与题干';
      final input = TurnInput.prepare(
        session: session,
        input: text,
        profiles: AiProfiles([]),
        files: const [
          (name: '附件.txt', image: null, mime: null, content: '补充', view: null),
        ],
        study: study,
        disabled: {},
        notice: fail,
      )!;
      input.recordQuestion(reviewOrigin: policy.providerOrigin);
      final row = session.messages.single;
      if (study == null) {
        expect(PeriodicMemoryReviewer.original(row, policy), text);
        continue;
      }
      expect(row, isNot(contains('typedReviewOrigin')));
      expect(row, isNot(contains('reviewTextLength')));
      expect(PeriodicMemoryReviewer.original(row, policy), isNull);
      row['typedReviewOrigin'] = policy.providerOrigin;
      row['reviewTextLength'] = text.length;
      expect(PeriodicMemoryReviewer.original(row, policy), isNull);
    }
  });

  test('课程完整校验、禁止重复选项、超限或越界答案，不允许生成内容指定实验', () {
    final course = StudyCourse.parse(_source)!;
    expect(course.lessons, hasLength(2));
    expect(course.lessons.first.steps.single, '我看见故乡。');
    for (final s in [
      '{}',
      '{"title":1}',
      '{',
      _source.replaceFirst('我看见了', ' 他看见了 '),
      _source.replaceFirst('],1,', '],2,'),
      _source.replaceFirst('],1,', '],0.5,'),
      _source.replaceFirst('叙述者用我自称。', '   '),
      _source.replaceFirst('叙述者用我自称。', '题' * 1001),
      _source.replaceFirst('"视野"', '"叙述者"'),
    ]) {
      expect(StudyCourse.parse(s), isNull);
    }
    final quiz = StudyCourse.parse(
      '{"title":"新主题","lab":"power","questions":[["考点",["甲","乙"],0,"分析"]]}',
    )!;
    expect(quiz.lessons.single.lab, isNull);
  });
  test('流式片段、无效课程、复制与关闭可视化均不泄露答案，普通代码不触发', () {
    const start = '```guga-study\n';
    const full = '$start$_source\n```';
    final protocol = ReplyProtocol('出题');
    expect(protocol.present('$start$_source', streaming: true), '正在整理练习…');
    expect(
      protocol.present('$start{}\n```', streaming: false),
      contains('格式有误'),
    );
    expect(protocol.present(full, streaming: false), full);
    expect(copyableReply(full), '[互动复习]');
    expect(plainReply(full), isNot(contains('我看见了')));
    const code = '````dart\n$full\n````';
    expect(protocol.present(code, streaming: false), code);
  });
  test('首轮与手动完成独立，重开恢复题号，换消息、换材料、换卡互不串分', () {
    final shelf = StudyShelf();
    final m = <String, dynamic>{};
    StudyBook open(Map<String, dynamic> row, String source, int index) =>
        shelf.book(row, source, index, () {})!;
    final a = open(m, _source, 0);
    a.toggle(1);
    a.choose(0, 0, 0);
    a.choose(0, 0, 1);
    expect(a.chapters.first.mistakes, [0]);
    final restored = open(jsonDecode(jsonEncode(m)), _source, 0);
    expect(restored.chapters[0].picks, {0: 0});
    expect(restored.chapters[1].checked, isTrue);
    restored.choose(0, 1, 0);
    expect(restored.completed, 2);
    restored.toggle(0);
    expect(restored.completed, 1);
    expect(restored.chapters[0].score, 1);
    expect(restored.outline(), contains('叙述者用我自称'));
    for (final other in [
      open({}, _source, 0),
      open(m, _source, 1),
      open(m, _source.replaceFirst('故乡', '春天'), 0),
    ]) {
      expect(other.completed, 0);
      expect(other.chapters[0].picks, isEmpty);
    }
  });
  test('离线示例48道练习，六课都有可渲染的实验，临时对话不读写目录', () async {
    expect(sampleCourse.lessons.expand((e) => e.questions), hasLength(48));
    for (final lesson in sampleCourse.lessons) {
      final lab = sampleLabs[lesson.lab]!;
      expect(
        GugaParser().parse(lab).evaluate().nodes,
        isNotEmpty,
        reason: lesson.title,
      );
      for (final q in lesson.questions) {
        expect(q.correct, inInclusiveRange(0, q.answers.length - 1));
      }
    }
    final shelf = StudyShelf();
    final demo = await shelf.demo(
      workspace: 't',
      temporary: true,
      directory: () => throw StateError('访问了磁盘'),
      failed: () => fail('保存失败'),
    );
    demo.choose(0, 0, 1);
    expect(demo.chapters.first.score, 1);
    final other = await shelf.demo(
      workspace: 'other',
      temporary: true,
      directory: () => throw StateError('访问了磁盘'),
      failed: () => fail('保存失败'),
    );
    expect(other.chapters.first.picks, isEmpty);
  });
  test('离线示例按课表保存，不产生模型聊天记录', () async {
    final root = await Directory.systemTemp.createTemp('guga-study-test');
    addTearDown(() => root.delete(recursive: true));
    Future<StudyBook> demo(String id) => StudyShelf().demo(
      workspace: id,
      temporary: false,
      directory: () async => root,
      failed: () => fail('保存失败'),
    );
    final book = await demo('term1');
    book.choose(0, 0, 1);
    for (
      var i = 0;
      i < 100 && !root.listSync().any((f) => f.path.endsWith('.study'));
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect((await demo('term1')).chapters.first.score, 1);
    expect((await demo('term2')).chapters.first.picks, isEmpty);
    expect(root.listSync().single.path, endsWith('.study'));
  });

  for (final dark in [false, true]) {
    testWidgets('窄屏大字 $dark，选错、跳题、计分、错题回练、复盘、重测及下一课', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 640);
      addTearDown(t.view.reset);
      final book = StudyBook(StudyCourse.parse(_source)!);
      final item = (book: book, origin: '对话生成', canAsk: true);
      await t.pumpWidget(
        MaterialApp(
          theme: dark ? ThemeData.dark() : ThemeData.light(),
          builder: (ctx, w) => MediaQuery(
            data: MediaQuery.of(
              ctx,
            ).copyWith(textScaler: const TextScaler.linear(1.35)),
            child: w!,
          ),
          home: StudyOutline(item),
        ),
      );
      Future<void> tap(String s) => _tap(t, find.text(s));
      await tap('1. 叙述者');
      expect(find.text('叙述者用我自称。'), findsNothing);
      await tap('他看见了');
      expect(find.text('回答有误，正确答案是 B'), findsOneWidget);
      await tap('收起解析');
      expect(find.text('叙述者用我自称。'), findsNothing);
      await tap('展开解析');
      await tap('下一题');
      await tap('不一定');
      await tap('查看成绩');
      expect(find.text('首次答对 1 / 2 题'), findsOneWidget);
      await tap('回练错题');
      await tap('我看见了');
      await tap('查看成绩');
      expect(find.text('本次回练答对 1 / 1 题'), findsOneWidget);
      await tap('复习解析');
      expect(find.text('首次答错，正确答案是 B'), findsOneWidget);
      await tap('返回成绩');
      await tap('重新测试');
      await tap('我看见了');
      await tap('下一题');
      await tap('不一定');
      await tap('查看成绩');
      expect(find.text('本次重测答对 2 / 2 题'), findsOneWidget);
      expect(book.chapters.first.mistakes, [0]);
      await tap('带成绩进入第 2 课');
      expect(find.text('上一课 · 1 个易错点'), findsOneWidget);
      await tap('可以');
      await tap('查看成绩');
      await tap('查看课程复盘');
      expect(find.text('已完成 2 / 2 课'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
  testWidgets('长题干、长选项和解析可滚动，选择题号并保留答题记录', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(300, 550);
    addTearDown(t.view.reset);
    final book = StudyBook(
      StudyCourse.parse(
        _source
            .replaceFirst('第一人称是哪句？', '长题干' * 120)
            .replaceFirst('他看见了', '长选项' * 80)
            .replaceFirst('叙述者用我自称。', '解释' * 250),
      )!,
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: StudyQuiz(
              book: book,
              index: 0,
              next: () {},
              nextLabel: '完成',
            ),
          ),
        ),
      ),
    );
    await _tap(t, find.byTooltip('选择题目'));
    await _tap(t, find.text('第 2 题 · 待作答'));
    await _tap(t, find.text('不一定'));
    await _tap(t, find.text('下一题'));
    await _tap(t, find.text('我看见了'));
    expect(find.text('回答正确').hitTestable(), findsOneWidget);
    await _tap(t, find.text('查看成绩'));
    expect(find.text('全部答对'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets('大字练习记录只列当前对话，清单和原卡片可逐级返回', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 680);
    addTearDown(t.view.reset);
    final book = StudyBook(StudyCourse.parse(_source)!);
    final item = (book: book, origin: '原对话', canAsk: true);
    await t.pumpWidget(
      MaterialApp(
        builder: (ctx, w) => MediaQuery(
          data: MediaQuery.of(
            ctx,
          ).copyWith(textScaler: const TextScaler.linear(1.35)),
          child: w!,
        ),
        home: StudyRecords([item], temporary: true),
      ),
    );
    expect(find.byType(AiGlass), findsNWidgets(2));
    expect(find.byType(TextField), findsNothing);
    expect(find.text('离线示例'), findsNothing);
    expect(find.text('高频电路'), findsNothing);
    expect(find.text('Dijkstra 最短路径'), findsNothing);
    expect(find.text('只出随堂测试'), findsNothing);
    expect(find.text('生成互动课程'), findsNothing);
    await _tap(t, find.text(book.course.title));
    await t.tap(find.byKey(const ValueKey('check-lesson-0')));
    await t.pumpAndSettle();
    expect(book.completed, 1);
    expect(find.text('已完成 1 / 2 课'), findsOneWidget);
    await _tap(t, find.text('1. 叙述者'));
    expect(find.text('先看谁在讲。'), findsOneWidget);
    await _tap(t, find.byTooltip('Back'));
    await t.drag(find.byType(ListView), const Offset(0, 500));
    await t.pumpAndSettle();
    expect(find.text('已完成 1 / 2 课'), findsOneWidget);
    await _tap(t, find.byTooltip('Back'));
    expect(find.byType(StudyRecords), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('六课实验可显示并返回清单', (t) async {
    final item = (book: StudyBook(sampleCourse), origin: '本机示例', canAsk: false);
    await t.pumpWidget(MaterialApp(home: StudyOutline(item)));
    for (final (i, l) in sampleCourse.lessons.indexed) {
      await _tap(t, find.text('${i + 1}. ${l.title}'));
      expect(find.byType(GugaLangView), findsOneWidget);
      expect(find.textContaining('暂时无法显示'), findsNothing);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    }
  });
}
