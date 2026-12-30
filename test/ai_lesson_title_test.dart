import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/study/course.dart';
import 'package:guga_schedule/features/ai/study/pages.dart';
import 'package:guga_schedule/features/ai/study/topic.dart';

void main() {
  testWidgets('引用本课只起草当前可见标题，交卷前不附题目和作答信息', (t) async {
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(320, 680);
    addTearDown(t.view.reset);
    final drafts = <String>[];
    final topics = <String>[];
    Future<void> open({
      bool allowed = true,
      bool enabled = true,
      String title = '第二节「树的形态」',
    }) async {
      final book = StudyBook(
        StudyCourse('总课名', [
          for (final name in ['第一节', title])
            StudyLesson(
              title: name,
              exam: true,
              level: '难度',
              overview: '讲义内容',
              questions: const [
                StudyQuestion('题干', ['答案甲', '答案乙'], 1, '解答内容'),
              ],
            ),
        ]),
      );
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
              child: SingleChildScrollView(
                child: StudyReader(
                  (book: book, origin: '隐私文档.pdf', canAsk: allowed),
                  inline: true,
                  initial: 1,
                  outline: () {},
                  draft: enabled ? drafts.add : null,
                  startTopic: topics.add,
                  canQuoteTitle: (value) => !value.contains('隐私文档.pdf'),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
    }

    await open();
    expect(drafts, isEmpty);
    await t.tap(find.text('引用本课'));
    await t.pumpAndSettle();
    expect(drafts.single, '我想接着学这一课。标题仅供参考。\n"第二节「树的形态」"\n');
    expect(retainsStudyQuote(drafts.single, '${drafts.single}请继续解释'), isTrue);
    expect(retainsStudyQuote(drafts.single, '另一条独立问题'), isFalse);
    expect(find.text('复习清单'), findsOneWidget);
    final topic = find.byTooltip('按标题继续');
    expect(topic.hitTestable(), findsOneWidget);
    expect(t.getSize(topic).height, greaterThanOrEqualTo(44));
    await t.tap(topic);
    await t.pumpAndSettle();
    expect(topics, isEmpty);
    await t.tap(find.text('按标题起草'));
    await t.pumpAndSettle();
    expect(topics.single, '第二节「树的形态」');
    await open(allowed: false);
    expect(topic, findsNothing);
    expect(find.text('引用本课'), findsNothing);
    await open(enabled: false);
    expect(topic, findsNothing);
    expect(find.text('引用本课'), findsNothing);
    await open(title: '学号1234567890');
    expect(topic, findsNothing);
    expect(find.text('引用本课'), findsNothing);
    await open(title: '从隐私文档.pdf继续');
    expect(topic, findsNothing);
    expect(find.text('引用本课'), findsNothing);
    expect(drafts, hasLength(1));
  });
}
