import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart' show aiBuiltinEnabled;
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/ai/assistant.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';
import 'package:guga_schedule/features/ai/generative_ui/lesson_view.dart';
import 'package:guga_schedule/features/ai/generative_ui/renderer.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

class _OfflineChat extends ChatStorage {
  int saves = 0;

  @override
  Future<Data> prefs() async => {'memory_enabled': false, 'pet': 'off'};

  @override
  Future<void> save(ChatSession s, {bool delete = false}) async {
    saves++;
  }
}

/// 示例把关键数字拆成彩色片段，按阅读顺序拼接全部文字后再比对。
String _reading(WidgetTester t) => t
    .widgetList<RichText>(find.byType(RichText))
    .map((r) => r.text.toPlainText())
    .join()
    .replaceAll(' ', '');

void main() {
  test('复制 v2 围栏、可识别的裸图解与未完成的围栏时只保留占位和正文', () {
    const source = '''图一
~~~guga
<card>第一张</card>
~~~
图二
{@state x=2}
<card><text>{x}</text></card>
图三
```guga
<card>还在生成''';
    expect(copyableReply(source), '图一\n[互动图解]\n图二\n[互动图解]\n图三\n[互动图解]');
    expect(copyableReply('```guga\n<text>提示</text>\n```'), '[互动图解]');
  });

  test('复制混合回答保留普通代码与 HTML，旧版卡片继续转成占位', () {
    const code = '''```dart
<card>不是图解</card>
```
```html
<table><tr><td>内容</td></tr></table>
```''';
    expect(
      copyableReply('$code\n```guga-ui\n{}\n```\n```guga_card\n{}'),
      '$code\n[互动图解]\n[互动卡片]',
    );
    for (final text in [
      '<table><tr><td>内容</td></tr></table>',
      '<!doctype html>\n<html>\n<svg></svg>\n</html>',
      '```javascript\n<card>未结束的普通代码</card>',
    ]) {
      expect(copyableReply(text), text);
    }
  });

  for (final language in UiLanguage.values) {
    testWidgets('未配置接口的新对话不显示预设图解，独立预览保持 $language 的交互', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 690);
      addTearDown(tester.view.reset);
      FlutterSecureStorage.setMockInitialValues({});
      final store = WorkspaceStore(File('unused'))..book = Workbook.initial();
      if (language == UiLanguage.legacy) store.book.uiLanguage = language;
      addTearDown(store.dispose);
      final chat = _OfflineChat();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: Brightness.dark),
          home: AssistantPage(store, storage: chat),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('体验互动图解'), findsNothing);
      expect(find.text('复习'), aiBuiltinEnabled ? findsOneWidget : findsNothing);
      if (!aiBuiltinEnabled) return;
      expect(find.text('设置 AI 接口'), findsOneWidget);
      expect(find.byType(GugaLangView), findsNothing);
      unawaited(showLessonPreview(tester.element(find.byType(AssistantPage))));
      await tester.pumpAndSettle();
      final v2 = find.byType(GugaLangView);
      {
        expect(find.byType(GugaUiRenderer), findsNothing);
        expect(v2, findsOneWidget);
        expect(_reading(tester), contains('共5+3=8种走法'));
        tester.widget<Slider>(find.byType(Slider)).onChanged!(6);
        await tester.pumpAndSettle();
        expect(_reading(tester), contains('共8+5=13种走法'));

        await tester.tap(find.text('二分查找'));
        await tester.pumpAndSettle();
        expect(v2, findsOneWidget);
        expect(find.textContaining('9 小于 13'), findsOneWidget);
        await tester.ensureVisible(find.text('下一步'));
        await tester.tap(find.text('下一步'));
        await tester.pumpAndSettle();
        expect(find.textContaining('21 大于 13'), findsOneWidget);
        await tester.ensureVisible(find.byTooltip('增大目标'));
        await tester.tap(find.byTooltip('增大目标'));
        await tester.pumpAndSettle();
        expect(find.text('恢复原例中的目标 13'), findsOneWidget);

        await tester.tap(find.text('二次函数'));
        await tester.pumpAndSettle();
        expect(v2, findsOneWidget);
        tester.widget<Slider>(find.byType(Slider)).onChanged!(-3);
        await tester.pumpAndSettle();
        expect(_reading(tester), contains('x=-3与x=3时，y都等于9'));
      }
      await tester.tap(find.byTooltip('关闭图解'));
      await tester.pumpAndSettle();
      expect(find.text('互动图解'), findsNothing);
      expect(chat.saves, 0);
      expect(tester.takeException(), isNull);
    });
  }
}
