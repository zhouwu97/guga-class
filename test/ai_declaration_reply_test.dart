import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/ai/conversation_search.dart';
import 'package:guga_schedule/features/ai/generative_ui/figure_context.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';
import 'package:guga_schedule/features/ai/reply_protocol.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart'
    show UiLanguage;

const _bare = '@state hiddenField=27,ratio=6';
const _card = '''~~~guga
{@state total=5}
<card title="留存卡"><stepper bind:value={total} min={0} max={9}/><text>总量{total}</text></card>
~~~''';
const _reply = '段首\n\n```guga\n$_bare\n```\n\n$_card\n\n段末';

void main() {
  final protocol = ReplyProtocol('');
  test('独立声明不成为回复，保留有效图解和前后 Markdown，复制、回查和索引不读出隐藏值', () async {
    final text = protocol.present(_reply, streaming: false);
    expect(text, isNot(contains('hiddenField')));
    expect(text, contains(_card));
    expect(text, startsWith('段首'));
    expect(text, endsWith('段末'));
    expect(copyableReply(_reply).split('[互动图解]'), hasLength(2));
    expect(withoutDataFigures(_reply), isNot(contains('hiddenField')));
    final session = ChatSession('term')..record('user', '看看资料');
    final row = session.record('assistant', _reply)..['uiLanguage'] = 'v2';
    final figures = HistoryFigure.inMessage(row);
    final context = figureContext(
      _reply,
      figures: figures,
      originals: {for (final f in figures) f: f.index + 1},
    );
    expect(context, isNot(contains('hiddenField')));
    expect(context, contains('留存卡'));
    final index = await ConversationSearch.build([session]);
    expect(index.matches(session, 'hiddenfield'), isFalse);
    expect(index.matches(session, '留存卡'), isTrue);
  });

  test('流式前缀不闪现指令，只有声明时有明确反馈，普通代码、示例和正文保持原文', () {
    const open = '正文\n~~~guga\n';
    const fragment = '  @const delta=18,rate=2\n~~';
    for (var end = 0; end <= fragment.length; end++) {
      final text = protocol.present(
        '$open${fragment.substring(0, end)}',
        streaming: true,
      );
      expect(text, isNot(contains('@')), reason: '前缀 $end');
    }
    for (final source in [
      _bare,
      '@const a="secret"',
      '@state count=4\n@const threshold=5',
    ]) {
      final only = protocol.present('~~~guga\n$source\n~~~', streaming: false);
      expect(only.trim(), isNotEmpty);
      expect(only, isNot(contains('@')));
    }
    for (final original in [
      '$_bare\n正文',
      '正文 ``$_bare``',
      '```text\n$_bare\n```',
      '~~~dart\n$_bare\n~~~',
      '````markdown\n```guga\n$_bare\n```\n````',
      '```guga\n@state 在这里表示状态\n```',
      '~~~guga\n@state total=1\n<text>保留图解</text>\n~~~',
      '~~~guga\n<text>@state total=1</text>\n~~~',
      _card,
    ]) {
      expect(protocol.present(original, streaming: false), original);
      expect(protocol.present(original, streaming: true), original);
    }
  });

  testWidgets('单独声明的旧图解提供反馈，旧语言标注过的源码仍可展示和复制', (t) async {
    const fenced = '```guga\n@const amount=unresolved(23)\n```';
    final fallback = protocol.present(fenced, streaming: false);
    expect(fallback, isNot(contains('unresolved')));
    expect(copyableReply(fenced), fallback);
    expect(copyableReply(fenced, uiLanguage: UiLanguage.legacy), fenced);
    await t.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Answer(fenced, uiLanguage: UiLanguage.v2)),
      ),
    );
    expect(find.text(fallback), findsOneWidget);
    await t.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Answer(fenced, uiLanguage: UiLanguage.legacy)),
      ),
    );
    expect(find.byType(CodeCard), findsOneWidget);
  });

  testWidgets('流式、重放和没有版本的旧答复不露出声明，后续卡片能交互', (t) async {
    for (final (language, live) in [
      (UiLanguage.v2, true),
      (UiLanguage.v2, false),
      (null, false),
    ]) {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Answer(
                _reply,
                key: ValueKey((language, live)),
                uiLanguage: language,
                streaming: live,
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.byType(GugaLangView), findsOneWidget);
      expect(
        find.textContaining('hiddenField', findRichText: true),
        findsNothing,
      );
      expect(find.text('总量5'), findsOneWidget);
      if (!live && language == UiLanguage.v2) {
        await t.tap(find.byKey(const ValueKey('guga-step-next-total')));
        await t.pumpAndSettle();
        expect(find.text('总量6'), findsOneWidget);
      }
    }
  });
}
