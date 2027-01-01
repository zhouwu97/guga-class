import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart' show Math;
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart' show aiBuiltinEnabled;
import 'package:guga_schedule/ai_settings.dart' show AiProfiles;
import 'package:guga_schedule/ui.dart' show IosDisclosure;
import 'package:guga_schedule/feature_icons.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/guga_lang.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';
import 'package:guga_schedule/features/ai/glass.dart';
import 'package:guga_schedule/features/ai/memory/periodic_review.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/generative_ui/renderer.dart'
    show gugaTextColor;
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

const _paper = '''{"title":"纸艺分组","mode":"exam","questions":[
["折两次的纸片放哪组？",["云组","泉组","棠组"],1,"两道折痕对应泉组。"],
["标有星点的纸片放哪组？",["松组","雪组","镜组"],0,"星点标记对应松组。"]
]}''';

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f.last);
  await t.pumpAndSettle();
  await t.tap(f.last);
  await t.pumpAndSettle();
}

void main() {
  for (final exam in [false, true]) {
    final course = StudyCourse('纸艺', [
      StudyLesson(
        title: '分组',
        exam: exam,
        questions: [
          for (var i = 0; i < 3; i++)
            StudyQuestion('题$i', ['甲$i', '乙$i'], 0, '解析$i', topic: '考点$i'),
        ],
      ),
    ]);
    Future<void> render(WidgetTester t, StudyBook book) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: StudyReader(
                (book: book, origin: '对话', canAsk: false),
                inline: true,
                outline: () {},
              ),
            ),
          ),
        ),
      );
      await _tap(t, find.byTooltip('成绩操作'));
      await _tap(t, find.text('重新测试'));
    }

    Future<void> finish(WidgetTester t, List<String> choices) async {
      for (final choice in choices) {
        await _tap(t, find.text(choice));
        if (!exam) {
          await _tap(t, find.text(choice == choices.last ? '查看成绩' : '下一题'));
        }
      }
      if (exam) await _tap(t, find.text('交卷查看成绩'));
    }

    testWidgets('半轮回练 · 三题改对两题退出，重开后首轮不变，整卷 $exam', (t) async {
      Object? saved;
      final book = StudyBook(course, onSave: (data) => saved = data);
      for (var i = 0; i < 3; i++) {
        book.choose(0, i, 1);
      }
      if (exam) book.submit(0);
      final chapter = book.chapters.single;
      final first = chapter.picks;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: StudyQuiz(book: book, index: 0)),
          ),
        ),
      );
      Future<void> practice() async {
        await _tap(t, find.byTooltip('成绩操作'));
        await _tap(t, find.text('回练全部错题'));
      }

      await practice();
      await finish(t, ['乙0', '乙1', '乙2']);
      expect(find.text('本次回练答对 0 / 3'), findsOneWidget);
      final before = jsonEncode(saved);
      await practice();
      await _tap(t, find.text('甲0'));
      final afterOne = jsonEncode(saved);
      if (!exam) await _tap(t, find.text('下一题'));
      await _tap(t, find.text('甲1'));
      final afterTwo = jsonEncode(saved);
      if (!exam) await _tap(t, find.byTooltip('选择题目'));
      await _tap(t, find.text(exam ? '放弃本轮，返回成绩' : '返回成绩'));
      final pending = exam ? [0, 1, 2] : [2];
      expect(chapter.remainingMistakes, pending);
      expect(find.text('要再练'), findsNWidgets(pending.length));
      expect(chapter.score, 0);
      expect(chapter.picks, first);
      expect(jsonEncode(saved), afterTwo);
      LessonProgress reopen(String data) =>
          StudyBook(course, saved: jsonDecode(data)).chapters.single;
      expect(reopen(afterOne).remainingMistakes, exam ? [0, 1, 2] : [1, 2]);
      final restored = reopen(afterTwo);
      expect(restored.remainingMistakes, pending);
      expect(restored.score, 0);
      expect(restored.picks, first);
      if (exam) {
        expect(afterTwo, before);
        expect(restored.attemptResult, '本次回练答对 0 / 3');
      } else {
        expect(find.textContaining('本次回练答对'), findsNothing);
        expect(restored.attemptResult, isNull);
        expect(find.text('练考点2'), findsOneWidget);
        // 再练全部错题时，未答到的第二题仍保持已订正。
        await practice();
        await _tap(t, find.text('乙0'));
        expect(chapter.remainingMistakes, [0, 2]);
        expect(reopen(jsonEncode(saved)).remainingMistakes, [0, 2]);
      }
    });

    testWidgets('练习卡回归 · 首次和本次重测分别计分 $exam', (t) async {
      final book = StudyBook(course);
      for (var i = 0; i < 3; i++) {
        book.choose(0, i, i == 0 ? 0 : 1);
      }
      if (exam) book.submit(0);
      await render(t, book);
      await finish(t, ['甲0', '甲1', '甲2']);
      expect(find.text('首次答对 1 / 3'), findsOneWidget);
      expect(find.text('本次重测答对 3 / 3'), findsOneWidget);
      expect(find.text('全部答对'), findsOneWidget);
      expect(book.chapters.single.picks, {0: 0, 1: 1, 2: 1});
    });

    testWidgets('练习卡回归 · 重测新增错题、放弃、重开和定向改对 $exam', (t) async {
      Object? saved;
      final book = StudyBook(course, onSave: (data) => saved = data);
      for (var i = 0; i < 3; i++) {
        book.choose(0, i, 0);
      }
      if (exam) book.submit(0);
      await render(t, book);
      await finish(t, ['乙0', '甲1', '甲2']);
      final chapter = book.chapters.single;
      expect(chapter.remainingMistakes, [0]);
      if (exam) expect(find.text('第 1 题 · 选了 B，正确答案是 A'), findsOneWidget);
      expect(find.text('考点0还不稳，先补这个'), findsOneWidget);
      expect(find.text('要再练'), findsOneWidget);
      expect(find.text('已掌握'), findsNWidgets(2));
      expect(find.text('全部答对'), findsNothing);
      expect(chapter.score, 3);
      expect(chapter.mistakes, isEmpty);
      final before = jsonEncode(saved);
      await _tap(t, find.byTooltip('成绩操作'));
      await _tap(t, find.text('重新测试'));
      await _tap(t, find.text('甲0'));
      if (!exam) await _tap(t, find.byTooltip('选择题目'));
      await _tap(t, find.text(exam ? '放弃本轮，返回成绩' : '返回成绩'));
      expect(jsonEncode(saved), before);
      expect(chapter.remainingMistakes, [0]);
      expect(find.text('本次重测答对 2 / 3'), findsOneWidget);
      final restored = StudyBook(course, saved: jsonDecode(before));
      expect(restored.chapters.single.remainingMistakes, [0]);
      await _tap(t, find.text('练考点0'));
      await finish(t, ['甲0']);
      expect(find.text('本次回练答对 1 / 1'), findsOneWidget);
      expect(find.text('错题已改对'), findsOneWidget);
      expect(find.text('已掌握'), findsNWidgets(3));
      final corrected = StudyBook(course, saved: saved).chapters.single;
      expect(corrected.remainingMistakes, isEmpty);
      expect(corrected.attemptResult, '本次回练答对 1 / 1');
      expect(corrected.lastPicks, {0: 0});
      await _tap(t, find.byTooltip('成绩操作'));
      await _tap(t, find.text('重新测试'));
      await finish(t, ['乙0', '乙1', '甲2']);
      expect(chapter.remainingMistakes, [0, 1]);
      expect(find.text('本次重测答对 1 / 3'), findsOneWidget);
      expect(find.text('本次回练答对 1 / 1'), findsNothing);
      await _tap(t, find.byTooltip('成绩操作'));
      await _tap(t, find.text('回练全部错题'));
      expect(find.text(exam ? '0 / 2' : '1 / 2'), findsOneWidget);
    });
  }

  testWidgets('PDF 练习出处 · 320 大字保留看原页、读屏文字和授权边界', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 720);
    addTearDown(t.view.reset);
    final book = StudyBook(
      const StudyCourse('练习', [
        StudyLesson(
          title: '路线',
          questions: [
            StudyQuestion('怎么走？', ['水路', '旱路'], 0, '走水路。', file: 1, page: 2),
          ],
        ),
      ]),
    );
    var opened = 0;
    book.pageSource = (file, page) => (
      open: () {
        opened++;
      },
    );
    await t.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.6)),
          child: child!,
        ),
        home: Scaffold(
          body: StudyReader((
            book: book,
            origin: '对话',
            canAsk: false,
          ), outline: () {}),
        ),
      ),
    );
    await _tap(t, find.text('水路'));
    expect(find.text('看原页 · 第 2 页'), findsOneWidget);
    book.pageLabel = (file, page) {
      expect((file, page), (1, 2));
      return '文档 2 · 第 2 页';
    };
    book.refreshPages();
    await t.pumpAndSettle();
    const label = '文档 2 · 第 2 页';
    const button = '看原页 · $label';
    await _tap(t, find.text(button));
    expect(opened, 1);
    expect(find.bySemanticsLabel(button), findsOneWidget);
    expect(t.getRect(find.text(button)).right, lessThanOrEqualTo(320));
    expect(t.takeException(), isNull);
    book.pageSource = (file, page) => (open: null);
    book.refreshPages();
    await t.pumpAndSettle();
    expect(find.bySemanticsLabel(label), findsOneWidget);
    expect(find.textContaining('看原页'), findsNothing);
    book.pageSource = (file, page) => null;
    book.pageLabel = (file, page) => fail('未授权的出处不应生成标签');
    book.refreshPages();
    await t.pumpAndSettle();
    expect(find.textContaining('第 2 页'), findsNothing);
    expect(t.takeException(), isNull);
  });

  test('练习卡回归 · 旧改错记录、非法重测与未交卷存档', () {
    final course = StudyCourse.parse(_paper)!;
    LessonProgress read(Map extra) => StudyBook(
      course,
      saved: [
        {
          'picks': [0, 0],
          'submitted': true,
          ...extra,
        },
      ],
    ).chapters.single;
    final old = read({
      'corrected': [0, 1, -1, '1'],
    });
    expect(old.remainingMistakes, isEmpty);
    expect(old.attemptResult, isNull);
    expect(old.retried, isFalse);
    for (final invalid in [
      null,
      false,
      [0],
      [0, null],
      [0, '1'],
      [0, -1],
      [3, 0],
    ]) {
      final chapter = read({
        'retryPicks': invalid,
        'corrected': [0],
      });
      expect(chapter.attemptResult, isNull);
      expect(chapter.remainingMistakes, [0]);
      expect(chapter.picks, {0: 0, 1: 0});
    }
    for (final invalid in [
      [1, null],
      [null, 3],
      [null, 0],
      [null, null],
    ]) {
      final chapter = read({
        'retryPicks': [1, 2],
        'practicePicks': invalid,
      });
      expect(chapter.remainingMistakes, [1]);
      expect(chapter.lastPicks, {0: 1, 1: 2});
      expect(chapter.attemptResult, '本次重测答对 1 / 2');
    }
    final unfinished = read({
      'submitted': false,
      'retryPicks': [1, 2],
    });
    expect(unfinished.attemptResult, isNull);
    expect(unfinished.remainingMistakes, isEmpty);
    expect(unfinished.score, isNull);
  });

  for (final width in [320.0, 390.0]) {
    for (final dark in [false, true]) {
      testWidgets('练习卡 · $width 大字 $dark，提示、公式、错因、选项折叠与朗读', (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(width, 720);
        addTearDown(t.view.reset);
        const q = StudyQuestion(
          r'图中边长为 $x^2$ 的正方形面积是多少？',
          [r'$x^3$', r'$x^4$', r'$x^2$', r'$\frac{1}{x}$'],
          1,
          r'将边长相乘，得到 \(x^2 \times x^2 = x^4\)。',
          hint: r'想想乘积 $a^m a^n$ 的指数怎样变化。',
          miss: ['指数不是加一', '', '只算了一条边', '这是倒数'],
          topic: '同底数幂相乘',
        );
        const invalid = r'保留无法解析的式子 $\frac{1}{$';
        const broken = StudyQuestion(
          invalid,
          ['是', '否'],
          0,
          invalid,
          hint: invalid,
        );
        final book = StudyBook(
          const StudyCourse('练习', [
            StudyLesson(title: '公式', questions: [q, broken]),
          ]),
        );
        final drafts = <String>[];
        await t.pumpWidget(
          MaterialApp(
            theme: dark ? ThemeData.dark() : ThemeData.light(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.3)),
              child: child!,
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: StudyQuiz(book: book, index: 0, draft: drafts.add),
              ),
            ),
          ),
        );
        Future<void> tap(String label) => _tap(t, find.text(label));
        expect(find.text('练一练'), findsOneWidget);
        expect(find.text('1 / 2'), findsOneWidget);
        expect(find.textContaining('已答'), findsNothing);
        expect(find.byType(Math), findsNWidgets(5));
        await tap('看提示');
        expect(find.byType(Math), findsNWidgets(6));
        await tap('收起提示');
        expect(find.byType(Math), findsNWidgets(5));
        expect(drafts, isEmpty);
        await _tap(t, find.byKey(const ValueKey('study-option-2')));
        expect(find.byType(Math), findsNWidgets(4));
        expect(find.byKey(const ValueKey('study-option-0')), findsNothing);
        expect(find.text('只算了一条边'), findsOneWidget);
        expect(find.bySemanticsLabel('回答有误，正确答案是 B，只算了一条边'), findsOneWidget);
        await tap('其余 2 个选项');
        expect(find.byType(Math), findsNWidgets(6));
        await tap('收起其余选项');
        await tap('问这道题');
        expect(drafts.single, contains('正方形面积'));
        expect(drafts.single, isNot(contains('只算了一条边')));
        expect(drafts.single, isNot(contains('想想乘积')));
        expect(find.text('换一道类似题'), findsOneWidget);
        await tap('下一题');
        expect(find.text(invalid), findsOneWidget);
        await tap('看提示');
        expect(find.text(invalid), findsNWidgets(2));
        await tap('是');
        expect(find.text(invalid), findsNWidgets(2));
        expect(find.text('回答正确'), findsOneWidget);
        expect(find.bySemanticsLabel('回答正确，正确答案是 A'), findsOneWidget);
        expect(find.text('否'), findsNothing);
        expect(find.text('其余 1 个选项'), findsOneWidget);
        expect(find.text('换一道类似题'), findsNothing);
        expect(t.takeException(), isNull);
      });
    }
  }

  for (final exam in [false, true]) {
    testWidgets('练习代码 · 320 大字，题面、选项、判分与复习清单一致，整卷 $exam', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 720);
      addTearDown(t.view.reset);
      const literal = '**照录** [提示](https://example.invalid) ![图](x.png)';
      const stemCode = r'final tag = r"$x$"; int read() => tag.length;';
      const question = StudyQuestion(
        r'哪句能显示 `read()` 的值 $1+2$？'
            '\n```dart\n$stemCode\n```\n$literal',
        [r'调用 `show($x$)`', '```dart\nshow(3);\n```'],
        1,
        '用 `print` 验证。```dart\nprint(read());\n```',
      );
      final book = StudyBook(
        StudyCourse('代码阅读', [
          StudyLesson(title: '读取', questions: const [question], exam: exam),
          const StudyLesson(
            title: '回顾',
            questions: [
              StudyQuestion('还有疑问吗？', ['有', '没有'], 0, '回看上题。'),
            ],
          ),
        ]),
      );
      await t.pumpWidget(
        MaterialApp(
          theme: exam ? ThemeData.dark() : ThemeData.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.35)),
            child: child!,
          ),
          home: StudyOutline((book: book, origin: '对话生成', canAsk: false)),
        ),
      );
      Future<void> tap(String label) => _tap(t, find.text(label));
      void checkText({bool explained = false, bool options = true}) {
        final cards = t.widgetList<CodeCard>(find.byType(CodeCard));
        expect(cards.map((w) => (w.lang, w.body.trimRight())), [
          ('dart', stemCode),
          if (options) ('dart', 'show(3);'),
          if (explained) ('dart', 'print(read());'),
        ]);
        expect(find.byType(Math), findsOneWidget);
        expect(find.textContaining(literal), findsOneWidget);
        final code = Answer.sheet(t.element(find.byType(CodeCard).first)).code!;
        final inline = <String>[];
        for (final w in t.widgetList<RichText>(find.byType(RichText))) {
          w.text.visitChildren((span) {
            if (span is TextSpan &&
                span.style?.fontFamily == code.fontFamily &&
                span.style?.backgroundColor == code.backgroundColor) {
              inline.add(span.toPlainText());
            }
            return true;
          });
        }
        expect(inline, contains('read()'));
        if (options) expect(inline, contains(r'show($x$)'));
        if (explained) expect(inline, contains('print'));
        expect(find.bySemanticsLabel(RegExp('`')), findsNothing);
        expect(t.takeException(), isNull);
      }

      await tap('1. 读取');
      checkText();
      Finder option(int i) =>
          find.byKey(ValueKey(exam ? 'paper-0-$i' : 'study-option-$i'));
      for (final (i, text) in [r'show($x$)', 'show(3);'].indexed) {
        await t.ensureVisible(option(i));
        await t.pumpAndSettle();
        final label = t.getSemantics(option(i)).label;
        expect(label, contains(text));
        expect(label, isNot(contains('`')));
      }
      await _tap(t, option(0));
      if (exam) {
        await tap('交卷查看成绩');
        await tap('第 1 题 · 选了 A，正确答案是 B');
        checkText(explained: true);
      } else {
        checkText(explained: true);
        await tap('查看成绩');
      }
      await _tap(t, find.byTooltip('成绩操作'));
      await tap('复习解析');
      checkText(explained: true);
      await tap('返回成绩');
      await tap('继续下一课');
      await tap('上一课 · 1 个易错点');
      checkText(explained: true, options: false);
    });
  }

  testWidgets('练习代码 · 窄屏大字展开长选项不会误答，轻触代码可作答', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 730);
    addTearDown(t.view.reset);
    final lines = List.generate(15, (i) => 'print($i);').join('\n');
    final source = jsonEncode({
      'title': '输出',
      'questions': [
        [
          '选出完整的循环展开结果。',
          ['```python\n$lines\n```', 'print(0);'],
          0,
          '一共执行十五次。',
        ],
      ],
    });
    late StudyBook book;
    await t.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.35)),
          child: Scaffold(
            body: SingleChildScrollView(
              child: Answer(
                '```guga-study\n$source\n```',
                studyBuilder: (body, index) {
                  book = StudyBook(StudyCourse.parse(body)!);
                  return StudyQuiz(book: book, index: index);
                },
              ),
            ),
          ),
        ),
      ),
    );
    await _tap(t, find.byTooltip('复制代码'));
    expect(book.chapters.single.picks, isEmpty);
    await _tap(t, find.text('展开剩余 5 行'));
    expect(find.text('收起代码'), findsOneWidget);
    expect(book.chapters.single.picks, isEmpty);
    await _tap(
      t,
      find.descendant(
        of: find.byType(CodeCard),
        matching: find.byType(SelectableText),
      ),
    );
    expect(find.text('回答正确'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('练习代码 · 未闭合的行内标记和围栏按原文显示', (t) async {
    const stem = '保留 `unfinished';
    const option = '```dart\nprint(1);';
    const explanation = '检查输出\n```text\n1';
    final book = StudyBook(
      const StudyCourse('原文', [
        StudyLesson(
          title: '标记',
          questions: [
            StudyQuestion(stem, [option, '无输出'], 1, explanation),
          ],
        ),
      ]),
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: StudyQuiz(book: book, index: 0)),
        ),
      ),
    );
    expect(find.text(stem), findsOneWidget);
    expect(find.text(option), findsOneWidget);
    await _tap(t, find.text('无输出'));
    expect(find.text(explanation), findsOneWidget);
    expect(find.byType(CodeCard), findsNothing);
    expect(t.takeException(), isNull);
  });

  for (final canAsk in [false, true]) {
    testWidgets('整卷 · 初考和重测隐藏提示，回练和复习按权限提供提示 $canAsk', (t) async {
      const clue = '先数折痕。';
      final source = _paper.replaceFirst(
        '"两道折痕对应泉组。"]',
        '"两道折痕对应泉组。",{"hint":"$clue"}]',
      );
      final book = StudyBook(StudyCourse.parse(source)!);
      final drafts = <String>[];
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: StudyQuiz(
                book: book,
                index: 0,
                draft: canAsk ? drafts.add : null,
              ),
            ),
          ),
        ),
      );
      Future<void> tap(String label) => _tap(t, find.text(label));
      void hidden() {
        for (final label in ['看提示', '问提示', '收起提示', clue]) {
          expect(find.text(label), findsNothing);
        }
      }

      Future<void> checkDraft() async {
        expect(find.text('问提示'), canAsk ? findsOneWidget : findsNothing);
        if (!canAsk) return;
        await tap('问提示');
        final draft = drafts.removeLast();
        expect(draft, contains('不要泄露答案'));
        expect(draft, contains('标有星点的纸片放哪组？'));
        expect(draft, isNot(contains('星点标记对应松组')));
      }

      hidden();
      await tap('棠组');
      await tap('雪组');
      hidden();
      await tap('交卷查看成绩');
      await tap('回练错题');
      await tap('看提示');
      expect(find.text(clue), findsOneWidget);
      expect(drafts, isEmpty);
      await checkDraft();
      expect(find.textContaining('正确答案'), findsNothing);
      await tap('返回成绩');
      await _tap(t, find.byTooltip('成绩操作'));
      await tap('复习解析');
      await tap('看提示');
      expect(find.text(clue), findsOneWidget);
      await tap('下一题');
      expect(find.text(clue), findsNothing);
      await checkDraft();
      await tap('返回成绩');
      await _tap(t, find.byTooltip('成绩操作'));
      await tap('重新测试');
      hidden();
      await tap('泉组');
      await tap('松组');
      hidden();
      expect(drafts, isEmpty);
    });
  }

  for (final exam in [false, true]) {
    testWidgets('考点回练 · 定向改错、全部错题、重开与首轮成绩隔离 $exam', (t) async {
      final course = StudyCourse('电路', [
        StudyLesson(
          title: '章节',
          exam: exam,
          questions: [
            for (final (i, topic) in ['单位换算', '电流', '单位换算', '功率'].indexed)
              StudyQuestion(
                '题目$i',
                ['正确项$i', '干扰项$i'],
                0,
                '解析$i',
                topic: topic,
              ),
          ],
        ),
      ]);
      Object? saved;
      final book = StudyBook(course, onSave: (data) => saved = data);
      for (var i = 0; i < 4; i++) {
        book.choose(0, i, i == 3 ? 0 : 1);
      }
      if (exam) book.submit(0);
      final chapter = book.chapters.single;
      final first = chapter.picks;
      var advanced = false;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: StudyQuiz(
                book: book,
                index: 0,
                next: () => advanced = true,
                draft: (_) {},
              ),
            ),
          ),
        ),
      );
      Future<void> tap(String s) => _tap(t, find.text(s));
      Future<void> answer(String s, {bool last = false}) async {
        await tap(s);
        if (!exam) await tap(last ? '查看成绩' : '下一题');
        if (exam && last) await tap('交卷查看成绩');
      }

      String primary() => t
          .widgetList<StudyButton>(find.byType(StudyButton))
          .singleWhere((b) => b.primary)
          .label;
      expect(find.text('答对 1 / 4'), findsOneWidget);
      expect(find.text('单位换算还不稳，先补这个'), findsOneWidget);
      expect(find.text('单位换算'), findsOneWidget);
      expect(find.text('要再练'), findsNWidgets(2));
      expect(find.text('已掌握'), findsOneWidget);
      expect(primary(), '练单位换算');
      expect(find.text('复习解析'), findsNothing);
      await tap('练单位换算');
      expect(find.text('干扰项1'), findsNothing);
      await answer('正确项0');
      if (exam) expect(chapter.remainingMistakes, [0, 1, 2]);
      await answer('干扰项2', last: true);
      expect(find.text('本次回练答对 1 / 2'), findsOneWidget);
      expect(chapter.remainingMistakes, [1, 2]);
      expect(primary(), '练单位换算');
      await tap('练单位换算');
      expect(find.text('干扰项0'), findsNothing);
      await answer('正确项2', last: true);
      expect(find.text('电流还不稳，先补这个'), findsOneWidget);
      expect(find.text('已掌握'), findsNWidgets(2));
      expect(primary(), '练电流');
      await tap('练电流');
      await answer('正确项1', last: true);
      expect(primary(), '继续下一课');
      expect(find.text('已掌握'), findsNWidgets(3));
      expect(find.text('答对 1 / 4'), findsOneWidget);
      expect(chapter.picks, first);
      expect(chapter.score, 1);
      expect(chapter.mistakes, [0, 1, 2]);
      expect(chapter.remainingMistakes, isEmpty);
      final reopened = StudyBook(course, saved: saved).chapters.single;
      expect(reopened.remainingMistakes, isEmpty);
      expect(reopened.score, 1);
      expect(StudyBook(course).chapters.single.picks, isEmpty);
      await tap('继续下一课');
      expect(advanced, isTrue);
      await _tap(t, find.byTooltip('成绩操作'));
      for (final name in ['复习解析', '回练全部错题', '重新测试', '用成绩追问']) {
        expect(find.text(name), findsOneWidget);
      }
      await tap('回练全部错题');
      expect(find.text('正确项0'), findsOneWidget);
      expect(find.text('正确项3'), findsNothing);
      expect(find.text(exam ? '0 / 3' : '1 / 3'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  for (final exam in [false, true]) {
    testWidgets('错题反馈 · 仅在判分后对已答错题起草同类题，不带所选项、答案或解析 $exam', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 640);
      addTearDown(t.view.reset);
      final source = exam ? _paper : _paper.replaceFirst('"mode":"exam",', '');
      final book = StudyBook(StudyCourse.parse(source)!);
      final drafts = <String>[];
      Future<void> show(bool allow) async {
        await t.pumpWidget(
          MaterialApp(
            builder: (ctx, w) => MediaQuery(
              data: MediaQuery.of(
                ctx,
              ).copyWith(textScaler: const TextScaler.linear(1.4)),
              child: w!,
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                child: StudyQuiz(
                  book: book,
                  index: 0,
                  next: () {},
                  draft: allow ? drafts.add : null,
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
      }

      Future<void> tap(String text) => _tap(t, find.text(text));
      const similar = '换一道类似题';
      await show(true);
      expect(find.text(similar), findsNothing);
      if (!exam) {
        await tap('问提示');
        final hint = drafts.removeLast();
        expect(hint, contains('不要泄露答案'));
        expect(hint, isNot(contains('两道折痕对应泉组')));
        expect(hint, isNot(contains('星点标记')));
      }
      await tap('棠组');
      if (exam) {
        await tap('松组');
        expect(find.text(similar), findsNothing);
        expect(find.textContaining('引用原题'), findsNothing);
        expect(find.textContaining('两道折痕'), findsNothing);
        await tap('交卷查看成绩');
        await tap('第 1 题 · 选了 C，正确答案是 B');
        expect(find.textContaining('你选了棠组'), findsOneWidget);
      }
      expect(find.textContaining('两道折痕对应泉组'), findsOneWidget);
      expect(drafts, isEmpty);
      expect(find.text(similar), findsOneWidget);
      await tap(similar);
      final draft = drafts.single;
      expect(draft, contains('同一考点'));
      expect(draft, contains('不要提前'));
      expect(
        draft,
        contains(
          jsonEncode([
            '折两次的纸片放哪组？',
            ['云组', '泉组', '棠组'],
          ]),
        ),
      );
      for (final hidden in ['首次答对', '两道折痕对应泉组', '星点', '我选了', '正确答案是']) {
        expect(draft, isNot(contains(hidden)));
      }
      await show(false);
      expect(find.text(similar), findsNothing);
      expect(t.takeException(), isNull);
    });
  }
  test('引用重发不能借单次搜索取消来源', () {
    final session = ChatSession('term');
    const original = '首次答对 1 / 2 题';
    final edit = MessageEdit.fromMessage(session, {
      'role': 'user',
      'content': original,
      'studyIntent': 'quote',
    });
    final notices = <String>[];
    final input = TurnInput.prepare(
      session: session,
      input: '',
      profiles: AiProfiles([
        {
          'url': 'https://example.org/v1',
          'key': 'dummy',
          'model': 'fake',
          'web_mode': 'auto',
        },
      ]),
      files: const [],
      disabled: {},
      notice: notices.add,
      edit: edit.withText('/search $original'),
      webQuery: original,
    );
    expect(input, isNull);
    expect(notices.single, contains('单次搜索'));
    expect(session.messages, isEmpty);
  });

  test('引用只记录当前仍在的原文位置，读档和反复编辑沿用，替换后不再引用', () {
    const result = '首次答对 1 / 2 题';
    const question = '哪个是第一人称？';
    const text = '🧭 $result。我想重看“$question”';
    final s = ChatSession('term');
    MessageEdit save({MessageEdit? edit}) {
      final input = TurnInput.prepare(
        session: s,
        input: text,
        profiles: AiProfiles([]),
        files: const [],
        study: edit == null ? StudyIntent.quote : null,
        citation: edit == null ? StudyQuote(text, [question, result]) : null,
        disabled: {},
        edit: edit,
        notice: fail,
      )!;
      input.recordQuestion(reviewOrigin: null);
      final saved = ChatSession.read(
        jsonDecode(jsonEncode(input.session.toJson())),
      );
      return MessageEdit.fromMessage(s, saved.messages.last);
    }

    final original = save();
    final spans = s.messages.last['studySpans'] as List;
    expect(spans, hasLength(2));
    expect(spans.expand((s) => s as List).every((n) => n is int), isTrue);
    expect(original.withText('解释一下 $question').quotesStudy, isTrue);
    final retry = save(edit: original.withText('这个分数 $result 是什么意思？'));
    expect(s.messages.last['studySpans'], hasLength(1));
    expect(retry.withText('$result，请帮我练。').quotesStudy, isTrue);
    expect(retry.withText('解释一下 $question').quotesStudy, isFalse);
    final fresh = save(edit: retry.withText('分析诗句里的意象。'));
    expect(fresh.quotesStudy, isFalse);
    expect(s.messages.last, isNot(contains('studySpans')));
    expect(s.messages.last, isNot(contains('studyIntent')));
  });

  test('单字标题的独立行约束读档后仍有效，旧档损坏的位置不作入口', () {
    const title = '水';
    const text = '看这里\n水';
    final quote = StudyQuote('主题\n"水"', const [], const [title]);
    final row = {
      'role': 'user',
      'content': text,
      'studyIntent': 'quote',
      'studySpans': [
        ...quote.spans(text),
        [-1, 1],
        [2, 9999],
        [0, 1, 2],
      ],
    };
    final edit = MessageEdit.fromMessage(ChatSession('test'), row);
    expect(edit.quotesStudy, isTrue);
    expect(edit.withText('看水彩').quotesStudy, isFalse);
    expect(edit.withText('请讲“主题”\n水\n谢谢。').quotesStudy, isTrue);
    expect(edit.withText('请讲"水"。').quotesStudy, isTrue);
    expect(edit.withText('').quotesStudy, isFalse);
  });

  test('重复行只记录真实单行位置，异常跨度不会产生重复或超长原文副本', () {
    const text = '水彩练习\n水\n水';
    final title = StudyQuote('"水"', const [], const ['水']);
    expect(title.spans(text), [
      [5, 6, 1],
    ]);
    final long = '水' * 100000;
    final row = {
      'studyIntent': 'quote',
      'studySpans': [
        [5, 6, 1],
        [5, 6, 1],
        [0, long.length],
        List.filled(2000, 0),
        ...List.filled(300, [0, long.length]),
      ],
    };
    final restored = StudyQuote.restore(row, '$text\n$long')!;
    expect(restored.retained('水'), isTrue);
    expect(restored.retained('水彩练习'), isFalse);
    expect(restored.spans('$text\n$long'), [
      [5, 6, 1],
    ]);
  });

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
  for (final dark in [false, true]) {
    testWidgets('题块等待提示 · 窄屏大字位置不变，商店版只显示出题，深色 $dark', (t) async {
      final run = AgentRun('quiz')..start();
      addTearDown(run.finish);
      final text = '${"讲解内容。" * 12}\n$studyPreview';
      Future<void> render() => t.pumpWidget(
        MaterialApp(
          theme: dark ? ThemeData.dark() : ThemeData.light(),
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
              child: SizedBox(
                width: 320,
                child: SingleChildScrollView(
                  child: Answer(
                    text,
                    streaming: true,
                    studyPhase: run.view.studyPhase,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await render();
      final position = t.getTopLeft(find.text('正在出题…'));
      expect(find.text('正在核对练习…'), findsNothing);
      run.studyStep();
      await render();
      expect(
        find.text('正在出题…'),
        aiBuiltinEnabled ? findsNothing : findsOneWidget,
      );
      expect(
        find.text('正在核对练习…'),
        aiBuiltinEnabled ? findsOneWidget : findsNothing,
      );
      expect(
        t.getTopLeft(find.text(aiBuiltinEnabled ? '正在核对练习…' : '正在出题…')),
        position,
      );
      run.finish(stopped: true);
      await render();
      expect(find.text('正在出题…'), findsNothing);
      expect(find.text('正在核对练习…'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }

  test('流式片段、无效课程、复制与关闭可视化均不泄露答案，普通代码不触发', () {
    const start = '```guga-study\n';
    const full = '$start$_source\n```';
    final protocol = ReplyProtocol('出题');
    for (final block in ['$start$_source', full]) {
      expect(protocol.present('前文\n$block', streaming: true), '前文\n正在出题…');
    }
    expect(protocol.present(full, streaming: true, snapshot: true), full);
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
  test('整卷模式只接受协议值，未知模式不能提前给出正误', () {
    final paper = jsonDecode(_paper) as Map<String, dynamic>;
    final instant = {...paper}..remove('mode');
    final nested = {
      'title': '练习',
      'lessons': [instant],
    };
    StudyCourse? parse(Map<String, dynamic> row) =>
        StudyCourse.parse(jsonEncode(row));
    expect(parse(instant)!.lessons.single.exam, isFalse);
    expect(parse({...nested, 'mode': 'exam'})!.lessons.single.exam, isTrue);
    for (final invalid in ['Exam', 'immediate', '', false, null, 1]) {
      final lesson = {...paper, 'mode': invalid};
      expect(parse(lesson), isNull, reason: '单卷 $invalid');
      expect(
        parse({...nested, 'mode': invalid}),
        isNull,
        reason: '整课 $invalid',
      );
      expect(
        parse({
          ...nested,
          'lessons': [lesson],
        }),
        isNull,
        reason: '单课 $invalid',
      );
      expect(
        parse({
          ...nested,
          'mode': 'exam',
          'lessons': [lesson],
        }),
        isNull,
        reason: '整课不能掩盖单课的错误模式 $invalid',
      );
    }
  });

  test('整卷 · 暂存可改答，答满重开仍需交卷，清单和追问不提前判分', () {
    final shelf = StudyShelf();
    final message = <String, dynamic>{};
    StudyBook open(Map<String, dynamic> row) =>
        shelf.book(row, _paper, 0, () {})!;
    final book = open(message);
    book.choose(0, 0, 0);
    expect(book.chapters.single.mistakes, isEmpty);
    expect(book.outline(), isNot(contains('两道折痕')));
    book.choose(0, 0, 1);
    book.choose(0, 1, 2);
    final restored = open(jsonDecode(jsonEncode(message)));
    final chapter = restored.chapters.single;
    expect(chapter.picks, {0: 1, 1: 2});
    expect(chapter.finished, isFalse);
    expect(restored.completed, 0);
    expect(chapter.followUp('纸艺分组'), isEmpty);
    expect(chapter.quote('纸艺分组', 1, hint: false), isEmpty);
    expect(restored.outline(), isNot(contains('首次答对')));
    expect(restored.outline(), isNot(contains('星点标记')));
  });

  test('整卷 · 独立课次、残缺进度、手动勾选和旧版记录不改变交卷规则', () {
    final mixed = StudyCourse.parse(
      _source.replaceFirst('"叙述者",', '"叙述者","mode":"exam",'),
    )!;
    final book = StudyBook(
      mixed,
      saved: [
        {
          'checked': true,
          'picks': [0, 9],
          'submitted': true,
        },
        {
          'picks': [1],
        },
      ],
    );
    final paper = book.chapters.first;
    final regular = book.chapters.last;
    expect(paper.picks, {0: 0});
    expect(paper.checked, isTrue);
    expect(paper.finished, isFalse);
    expect(paper.score, isNull);
    expect(regular.finished, isTrue);
    expect(regular.mistakes, [0]);
    expect(regular.snapshot(), isNot(contains('submitted')));
    expect(book.outline(), contains('知道多个人的内心'));
    expect(book.outline(), isNot(contains('叙述者用我自称')));
    book.submit(0);
    expect(paper.graded, isFalse);
    book.choose(0, 1, -1);
    expect(paper.allAnswered, isFalse);
    book.choose(0, 1, 0);
    expect(paper.graded, isFalse);
    book.submit(0);
    expect(paper.score, 1);
    expect(book.outline(), contains('叙述者用我自称'));
    book.choose(1, 0, 0);
    expect(regular.mistakes, [0]);
  });

  testWidgets('整卷 · 恢复长卷与回练时漏答提示直达首个空题，并避开悬浮顶栏', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 640);
    addTearDown(t.view.reset);
    final course = StudyCourse.parse(
      jsonEncode({
        'title': '分类练习',
        'mode': 'exam',
        'questions': [
          for (var i = 1; i <= 12; i++)
            [
              '样品 $i 的分组？',
              ['青组 $i', '白组 $i'],
              0,
              '说明 $i',
            ],
        ],
      }),
    )!;
    Object? saved;
    final previous = StudyBook(course, onSave: (value) => saved = value);
    for (var n = 2; n <= 12; n++) {
      if (n != 6) previous.choose(0, n - 1, {3, 7, 11}.contains(n) ? 1 : 0);
    }
    final book = StudyBook(course, saved: saved);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await t.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(1.45),
            viewPadding: const EdgeInsets.only(top: 24),
          ),
          child: child!,
        ),
        home: Scaffold(
          body: Stack(
            children: [
              SingleChildScrollView(
                controller: scroll,
                child: StudyQuiz(book: book, index: 0, next: () {}),
              ),
              const Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: 80,
                child: ColoredBox(color: Colors.white),
              ),
            ],
          ),
        ),
      ),
    );

    Future<void> fill(int remaining, int number) async {
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await t.pumpAndSettle();
      final link = find.text('还剩 $remaining 题未作答');
      expect(link.hitTestable(), findsOneWidget);
      await t.tap(link);
      await t.pumpAndSettle();
      final heading = find.text('$number. 样品 $number 的分组？');
      expect(t.getTopLeft(heading).dy, greaterThanOrEqualTo(80));
      final option = find.text('青组 $number');
      expect(option.hitTestable(), findsOneWidget);
      expect(find.textContaining('正确答案'), findsNothing);
      expect(find.textContaining('说明 '), findsNothing);
      await t.tap(option);
      await t.pumpAndSettle();
    }

    await fill(2, 1);
    await fill(1, 6);
    expect(find.textContaining('题未作答'), findsNothing);
    expect(book.chapters.single.graded, isFalse);
    await _tap(t, find.text('交卷查看成绩'));
    expect(book.chapters.single.mistakes, [2, 6, 10]);
    await _tap(t, find.text('回练错题'));
    await fill(3, 3);
    await fill(2, 7);
    await fill(1, 11);
    await _tap(t, find.text('交卷查看成绩'));
    expect(find.text('错题已改对'), findsOneWidget);
    expect(book.chapters.single.score, 9);
    expect(t.takeException(), isNull);
  });

  for (final dark in [false, true]) {
    testWidgets('成绩续课 · 窄屏大字 $dark，首轮成绩、复盘与追问分开，仅安全可用时显示', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 650);
      addTearDown(t.view.reset);
      var next = 0, reviewed = 0;
      final drafts = <String>[];
      Future<void> show({
        bool canAsk = true,
        bool canDraft = true,
        bool valid = true,
        String title = '纸艺分组',
      }) async {
        final book = StudyBook(
          StudyCourse.parse(_paper.replaceFirst('纸艺分组', title))!,
        );
        book.choose(0, 0, 1);
        book.choose(0, 1, 1);
        expect(book.chapters.single.nextLessonDraft, isEmpty);
        book.submit(0);
        await t.pumpWidget(
          MaterialApp(
            theme: (dark ? ThemeData.dark() : ThemeData.light()).copyWith(
              extensions: const [FeatureIconTheme(FeatureIconStyle.duotone)],
            ),
            builder: (ctx, w) => MediaQuery(
              data: MediaQuery.of(
                ctx,
              ).copyWith(textScaler: const TextScaler.linear(1.35)),
              child: w!,
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                child: StudyReader(
                  (book: book, origin: '讲义.pdf', canAsk: canAsk),
                  inline: true,
                  draft: canDraft ? drafts.add : null,
                  outline: () => reviewed++,
                  continueLesson: valid ? () => next++ : null,
                  canQuoteTitle: (name) => !name.contains('讲义.pdf'),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
      }

      const label = '继续下一课';
      await show();
      Color mark(IconData icon) {
        final glyph = find.descendant(
          of: find.byType(IosDisclosure),
          matching: find.byWidgetPredicate(
            (w) => w is FeatureIcon && w.icon == icon,
          ),
        );
        expect(glyph, findsOneWidget);
        expect(
          find.descendant(of: glyph, matching: find.byType(CustomPaint)),
          findsOneWidget,
        );
        return t.widget<FeatureIcon>(glyph).color ??
            Theme.of(t.element(glyph)).colorScheme.primary;
      }

      final right = mark(Icons.check_rounded);
      final wrong = mark(Icons.close_rounded);
      expect(right, gugaTextColor('green', dark: dark));
      expect(wrong, gugaTextColor('red', dark: dark));
      expect(right, isNot(wrong));
      expect(
        t
            .widgetList<StudyButton>(find.byType(StudyButton))
            .where((b) => b.primary)
            .single
            .label,
        '回练错题',
      );
      await _tap(t, find.text('复习清单'));
      expect(reviewed, 1);
      await _tap(t, find.text(label));
      expect(next, 1);
      expect(drafts, isEmpty);
      await _tap(t, find.byTooltip('成绩操作'));
      await _tap(t, find.text('用成绩追问'));
      expect(drafts.single, contains('标有星点的纸片放哪组'));
      for (final scenario in [
        () => show(canAsk: false),
        () => show(canDraft: false),
        () => show(valid: false),
        () => show(title: '学号1234567890'),
        () => show(title: '讲义.pdf练习'),
      ]) {
        await scenario();
        expect(find.text(label), findsNothing);
        expect(find.text('复习清单'), findsOneWidget);
      }
      expect(t.takeException(), isNull);
    });

    testWidgets('整卷 · 窄屏大字 $dark，改答、清单、交卷、复盘和重测', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 650);
      addTearDown(t.view.reset);
      final source = _paper.replaceFirst('折两次的纸片', '${"很长的题干" * 16}折两次的纸片');
      final course = StudyCourse.parse(source)!;
      Object? saved;
      final book = StudyBook(course, onSave: (value) => saved = value);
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
      void concealed() {
        for (final text in [
          '答对',
          '回答有误',
          '正确答案',
          '引用原题',
          '星点标记',
          '两道折痕',
          '解析',
        ]) {
          expect(find.textContaining(text), findsNothing);
        }
        for (final option in t.widgetList<Semantics>(
          find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.selected != null,
          ),
        )) {
          expect(option.properties.label, isNot(contains('正确答案')));
          expect(option.properties.label, isNot(contains('回答有误')));
        }
      }

      await tap('1. 纸艺分组');
      expect(find.text('镜组'), findsOneWidget);
      await tap('棠组');
      concealed();
      await _tap(t, find.byTooltip('选择题目'));
      expect(find.text('第 1 题 · 已选'), findsOneWidget);
      expect(find.textContaining('答错'), findsNothing);
      await tap('第 2 题 · 待作答');
      await tap('交卷查看成绩');
      expect(book.chapters.single.finished, isFalse);
      expect(book.chapters.single.nextLessonDraft, isEmpty);
      await tap('镜组');
      await tap('泉组');
      expect(book.chapters.single.picks, {0: 1, 1: 2});
      concealed();
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      concealed();
      expect(find.textContaining('已答 2 / 2 题'), findsOneWidget);
      await tap('1. 纸艺分组');
      concealed();
      await tap('交卷查看成绩');
      expect(find.text('答对 1 / 2'), findsOneWidget);
      expect(find.text('继续下一课'), findsNothing);
      expect(find.byTooltip('成绩操作'), findsOneWidget);
      final details = t.widgetList<IosDisclosure>(find.byType(IosDisclosure));
      expect(details.map((d) => d.icon), [
        Icons.check_rounded,
        Icons.close_rounded,
      ]);
      expect(details.first.tint, isNot(details.last.tint));
      expect(find.text('第 1 题 · B 正确'), findsOneWidget);
      await tap('第 2 题 · 选了 C，正确答案是 A');
      expect(find.textContaining('星点标记对应松组'), findsOneWidget);
      final reopened = StudyBook(course, saved: saved);
      expect(reopened.completed, 1);
      reopened.choose(0, 1, 0);
      expect(reopened.chapters.single.mistakes, [1]);
      expect(reopened.outline(), contains('星点标记'));
      await _tap(t, find.byTooltip('成绩操作'));
      await tap('复习解析');
      await tap('下一题');
      expect(find.text('回答有误，正确答案是 A'), findsOneWidget);
      expect(find.text('星点标记对应松组。'), findsOneWidget);
      await tap('返回成绩');
      await tap('回练错题');
      final previous = find.textContaining('折两次的纸片放哪组？');
      expect(previous, findsNothing);
      await tap('查看前题题干');
      expect(previous, findsOneWidget);
      for (final hidden in ['云组', '泉组', '棠组']) {
        expect(find.text(hidden), findsNothing);
      }
      concealed();
      await tap('收起前题题干');
      expect(previous, findsNothing);
      await tap('返回成绩');
      expect(find.text('答对 1 / 2'), findsOneWidget);
      await tap('回练错题');
      await tap('雪组');
      await tap('放弃本轮，返回成绩');
      expect(find.text('答对 1 / 2'), findsOneWidget);
      expect(find.text('第 2 题 · 选了 C，正确答案是 A'), findsOneWidget);
      await tap('回练错题');
      expect(find.text('0 / 1'), findsOneWidget);
      expect(previous, findsNothing);
      await tap('松组');
      concealed();
      await tap('交卷查看成绩');
      expect(find.text('错题已改对'), findsOneWidget);
      expect(find.text('第 2 题 · A 正确'), findsOneWidget);
      await _tap(t, find.byTooltip('成绩操作'));
      await tap('重新测试');
      await tap('云组');
      await tap('松组');
      await tap('泉组');
      concealed();
      await tap('交卷查看成绩');
      expect(find.text('首次答对 1 / 2'), findsOneWidget);
      expect(find.text('本次重测答对 2 / 2'), findsOneWidget);
      expect(book.chapters.single.mistakes, [1]);
      expect(t.takeException(), isNull);
    });
  }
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
      expect(find.text('叙述者用我自称。'), findsOneWidget);
      expect(find.text('收起解析'), findsNothing);
      await tap('下一题');
      await tap('不一定');
      await tap('查看成绩');
      expect(find.text('答对 1 / 2'), findsOneWidget);
      await tap('回练错题');
      await tap('我看见了');
      await tap('查看成绩');
      expect(find.text('错题已改对'), findsOneWidget);
      await _tap(t, find.byTooltip('成绩操作'));
      await tap('复习解析');
      expect(find.text('回答有误，正确答案是 B'), findsOneWidget);
      await _tap(t, find.byTooltip('选择题目'));
      await tap('返回成绩');
      await _tap(t, find.byTooltip('成绩操作'));
      await tap('重新测试');
      await tap('我看见了');
      await tap('下一题');
      await tap('不一定');
      await tap('查看成绩');
      expect(find.text('首次答对 1 / 2'), findsOneWidget);
      expect(find.text('本次重测答对 2 / 2'), findsOneWidget);
      expect(book.chapters.first.mistakes, [0]);
      await tap('继续下一课');
      expect(find.text('上一课 · 1 个易错点'), findsOneWidget);
      await tap('可以');
      await tap('查看成绩');
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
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
            child: StudyQuiz(book: book, index: 0, next: () {}),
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
