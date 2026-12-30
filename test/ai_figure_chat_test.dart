import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoSearchTextField;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart' show aiBuiltinEnabled;
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/ai/assistant.dart';
import 'package:guga_schedule/features/ai/chat_timeline.dart';
import 'package:guga_schedule/features/ai/conversation_search.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

class _Storage extends ChatStorage {
  _Storage(this.saved);
  final ChatSession saved;

  @override
  Future<Data> prefs() async => {'pet': 'off', 'memory_enabled': false};

  @override
  Future<List<ChatSession>> list(String? term) async => [saved];

  @override
  Future<void> save(ChatSession s, {bool delete = false}) async {}
}

const _title = '表格实测';

Future<void> _open(
  WidgetTester t,
  String answer, {
  String? version = 'v2',
  bool queued = false,
  bool search = false,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(320, 660);
  addTearDown(t.view.reset);
  FlutterSecureStorage.setMockInitialValues({
    'ai.profiles': jsonEncode([
      {'url': 'https://example.invalid/v1', 'key': 'mock', 'model': 'mock'},
    ]),
  });
  final store = WorkspaceStore(File('unused'))..book = Workbook.initial();
  final dock = AiDock();
  addTearDown(store.dispose);
  addTearDown(dock.dispose);
  final saved = ChatSession(store.book.active.id)
    ..record('user', '原始提问')
    ..title = _title;
  final row = saved.record('assistant', answer);
  if (version != null) row['uiLanguage'] = version;
  if (queued) {
    saved.queueFor(incognito: false)
      ..enqueue('稍后发送')
      ..pause();
  }
  await t.pumpWidget(
    MaterialApp(
      home: Stack(
        children: [
          AssistantPage(
            store,
            storage: _Storage(saved),
            dock: dock,
            bottomInset: 80,
          ),
          Positioned(
            left: 88,
            right: 16,
            bottom: 16,
            height: 64,
            child: ListenableBuilder(
              listenable: dock,
              builder: (ctx, _) =>
                  dock.typing ? const SizedBox.shrink() : dock.bar(ctx),
            ),
          ),
        ],
      ),
    ),
  );
  await t.pumpAndSettle();
  await t.tap(find.byTooltip('对话列表'));
  await t.pumpAndSettle();
  await t.tap(search ? find.byTooltip('搜索对话') : find.text(_title));
  await t.pumpAndSettle();
}

const _data = '{@const file_table_2=[{"月份":"九月","件数":795,"备注":"未展出"}]}';
const _chart = '<chart type="bar" data={file_table_2} x="月份" series={["件数"]}/>';
const _form =
    '```guga\n{@state q=""}<spacer size={215}/>'
    '<input label="科目" bind:value={q}/><text>{q}</text>\n```';

void main() {
  testWidgets('跳到最新回复不遮挡图内数字输入，编辑时可见焦点和读数', (t) async {
    const form = '''
```guga
{@state n=3}
<spacer size={330}/><input type="number" label="位移" bind:value={n}/>
<text>偏移值 {n??"—"}</text>
<spacer size={320}/><spacer size={320}/>
```''';
    await _open(t, form);
    final timeline = find.byType(ChatTimeline);
    final controller = t.widget<ChatTimeline>(timeline).controller;
    final field = find.descendant(
      of: find.byType(GugaLangView),
      matching: find.byType(TextField),
    );
    final arrow = find.byTooltip('跳到最新回复');
    // 让输入框中心正好经过旧浮钮的位置。
    final y = t.getBottomLeft(timeline).dy - 80 - 8 - 4 - 24;
    controller.jumpTo(controller.offset + t.getCenter(field).dy - y);
    await t.pumpAndSettle();
    expect(t.getCenter(field).dy, closeTo(y, 3));
    expect(arrow.hitTestable(), findsOneWidget);
    expect(field.hitTestable(), findsOneWidget);
    expect(t.getRect(arrow).overlaps(t.getRect(timeline)), isFalse);
    await t.tap(field);
    await t.pump();
    t.view.viewInsets = const FakeViewPadding(bottom: 300);
    await t.pumpAndSettle();
    expect(t.testTextInput.isVisible, isTrue);
    expect(arrow, findsNothing);
    expect(t.getBottomLeft(field).dy, lessThanOrEqualTo(360));
    await t.enterText(field, '-3.5');
    await t.pumpAndSettle();
    expect(find.text('偏移值 -3.5'), findsOneWidget);
    expect(
      t
          .widget<EditableText>(find.byType(EditableText).first)
          .focusNode
          .hasFocus,
      isTrue,
    );
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    await t.tap(arrow);
    await t.pumpAndSettle();
    expect(controller.position.extentAfter, 0);
    expect(arrow, findsNothing);
    expect(t.takeException(), isNull);
  });

  for (final queued in [false, if (aiBuiltinEnabled) true]) {
    testWidgets('320 宽底栏收起${queued ? "且有待发消息" : ""}，最后一条图内输入随键盘露出', (t) async {
      await _open(t, _form, queued: queued);
      final field = find.descendant(
        of: find.byType(GugaLangView),
        matching: find.byType(TextField),
      );
      final timeline = find.byType(ChatTimeline);
      expect(find.byKey(const ValueKey('guga-composer-region')), findsNothing);
      if (queued) expect(find.text('继续排队'), findsOneWidget);
      // 打开存档时自动定位到回答末尾。把待填表单移到待发栏上沿附近。
      final controller = t.widget<ChatTimeline>(timeline).controller;
      if (queued) {
        final target =
            controller.offset +
            t.getBottomLeft(field).dy -
            t.getBottomLeft(timeline).dy +
            20;
        controller.jumpTo(target.clamp(0, controller.position.maxScrollExtent));
        await t.pumpAndSettle();
      }
      final initialEdge = t.getBottomLeft(timeline).dy;
      expect(field.hitTestable(), findsOneWidget);
      expect(t.getBottomLeft(field).dy, greaterThan(360));
      await t.tap(field);
      await t.pump();
      for (final h in [80.0, 190.0, 300.0]) {
        t.view.viewInsets = FakeViewPadding(bottom: h);
        await t.pump(const Duration(milliseconds: 16));
      }
      await t.pumpAndSettle();
      final edge = t.getBottomLeft(timeline).dy;
      if (queued) {
        expect(t.getBottomLeft(find.text('继续排队')).dy, lessThanOrEqualTo(360));
        expect(edge, greaterThan(220));
      } else {
        expect(edge, closeTo(360, 1));
      }
      expect(t.getBottomLeft(field).dy, lessThanOrEqualTo(edge));
      expect(
        t.getTopLeft(field).dy,
        greaterThanOrEqualTo(t.getTopLeft(timeline).dy),
      );
      await t.enterText(field, '数学');
      await t.pumpAndSettle();
      expect(find.text('数学'), findsNWidgets(2));
      t.view.resetViewInsets();
      await t.pumpAndSettle();
      expect(t.getBottomLeft(timeline).dy, closeTo(initialEdge, 1));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('320 宽展开底栏并聚焦，消息视口紧接输入卡，键盘高度只扣一次', (t) async {
    await _open(t, _form);
    await t.tap(find.byKey(const ValueKey('guga-ai-input')));
    await t.pumpAndSettle();
    final card = find.byKey(const ValueKey('guga-composer-region'));
    final input = find.descendant(of: card, matching: find.byType(TextField));
    for (final h in [180.0, 285.0]) {
      t.view.viewInsets = FakeViewPadding(bottom: h);
      await t.pumpAndSettle();
      expect(t.widget<TextField>(input).focusNode!.hasFocus, isTrue);
      final bottom = t.getBottomLeft(find.byType(ChatTimeline)).dy;
      expect(bottom, closeTo(t.getTopLeft(card).dy, 1));
      expect(t.getBottomLeft(card).dy, closeTo(660 - h - 8, 1));
    }
    final field = find.descendant(
      of: find.byType(GugaLangView),
      matching: find.byType(TextField),
    );
    await t.ensureVisible(field);
    await t.pumpAndSettle();
    await t.tap(field);
    await t.pump(const Duration(milliseconds: 650));
    await t.pumpAndSettle();
    expect(card, findsNothing);
    expect(t.getBottomLeft(find.byType(ChatTimeline)).dy, closeTo(375, 1));
    expect(t.getBottomLeft(field).dy, lessThanOrEqualTo(375));
    expect(t.testTextInput.isVisible, isTrue);
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  test('旧版、缺版本和截断回答先隔离注入图，正文和普通代码仍可复制', () {
    for (final version in [null, UiLanguage.legacy, UiLanguage.v2]) {
      for (final source in [
        '$_data\n$_chart',
        '```guga\n$_data\n$_chart\n```',
        '```guga\n$_data\n<chart type="b',
        '$_data\n<chart type="b',
        _data.substring(0, _data.length - 3),
      ]) {
        expect(
          copyableReply('图外文字\n$source', uiLanguage: version),
          '图外文字\n[互动图解]',
        );
      }
      const snippet = '```dart\n$_data\n```';
      expect(
        copyableReply('   $_data\n$_chart\n后文\n$snippet', uiLanguage: version),
        '   [互动图解]\n后文\n$snippet',
      );
    }
  });

  testWidgets('从聊天页复制没有版本的裸图不带注入行', (t) async {
    await _open(t, '摘要\n$_data\n$_chart\n尾注', version: null);
    String? copied;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await t.ensureVisible(find.byTooltip('复制回答'));
    await t.tap(find.byTooltip('复制回答'));
    await t.pump();
    expect(copied, '摘要\n[互动图解]\n尾注');
  });

  testWidgets('明确旧版不把注入图变成带单独复制按钮的源码卡', (t) async {
    await _open(t, '开头\n```guga\n$_data\n$_chart\n```\n后文', version: 'legacy');
    expect(find.byType(CodeCard), findsNothing);
    expect(find.text('[互动图解]'), findsOneWidget);
    expect(find.byTooltip('复制回答'), findsOneWidget);
  });

  test('本机查找按图上精度搜索到末行，未选列、裁掉的行、截断旧图和失效条目不命中', () async {
    final table = [
      for (var i = 0; i < 71; i++) {'日': '第$i天', '销售': 52.65432, '私密': '备注$i'},
    ];
    final session = ChatSession('term')..record('user', '按日画图');
    final saved = session.record(
      'assistant',
      '前文\n```guga\n'
          '{@const file_table=${jsonEncode(table)}}\n'
          '<chart type="line" data={file_table.slice(0,70)} x="日" series={["销售"]} digits={2}/>'
          '<metric label="增量" digits={1} value={3.169}/>'
          '<table columns={["小组"]} rows={[["第一组"]]}/>\n```',
    );
    saved['uiLanguage'] = 'v2';
    final broken = ChatSession('term')..record('user', '问');
    broken.record('assistant', '序言\n$_data\n<chart type="bar"');
    final result = await ConversationSearch.build([session, broken]);
    for (final q in ['第69天', '52.65', '3.2', '小组', '第一组']) {
      expect(result.matches(session, q), isTrue, reason: q);
    }
    for (final q in ['第70天', '备注', '私密', '3.169', '52.65432', 'file_table']) {
      expect(result.matches(session, q), isFalse, reason: q);
    }
    expect(result.matches(broken, '序言'), isTrue);
    expect(result.matches(broken, '未展出'), isFalse);
    saved['content'] = '已更换';
    expect(result.matches(session, '第69天'), isFalse);
  });

  testWidgets('搜索对话只命中正文、图内可见文字和读数，未使用的列、属性和声明均不匹配', (t) async {
    await _open(
      t,
      '正文说明\n```guga\n$_data\n$_chart\n'
      '<text>不含数字的图注</text><metric label="读数" value={621}>'
      '{file_table_2[0].备注}</metric>\n```\n结论',
      search: true,
    );
    final box = find.byType(CupertinoSearchTextField);
    for (final word in [
      '未展出',
      '备注',
      'file_table',
      'type="bar"',
      'metric',
      '@const',
    ]) {
      await t.enterText(box, word);
      await t.pumpAndSettle();
      for (
        var i = 0;
        i < 100 && find.text('正在搜索…').evaluate().isNotEmpty;
        i++
      ) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await t.pump();
      }
      expect(find.text('没有找到'), findsOneWidget, reason: word);
    }
    for (final word in ['原始提问', '正文说明', '结论', '图注', '九月', '件数', '795', '621']) {
      await t.enterText(box, word);
      await t.pumpAndSettle();
      expect(find.text(_title), findsOneWidget, reason: word);
    }
  });
}
