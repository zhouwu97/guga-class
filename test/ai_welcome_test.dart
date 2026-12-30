import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart' show aiBuiltinEnabled;
import 'package:guga_schedule/features/ai/assistant.dart';
import 'package:guga_schedule/features/ai/files/composer_attachments.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'fake_photo_library.dart' show tinyPng;

void main() {
  final suggestions = find.byKey(const ValueKey('guga-welcome-suggestions'));
  Finder choices() =>
      find.descendant(of: suggestions, matching: find.byType(Text));

  testWidgets('欢迎页 · 输入或选择附件后隐藏建议，清空恢复且最多三项', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(400, 890);
    addTearDown(t.view.reset);
    FlutterSecureStorage.setMockInitialValues({
      'ai.profiles': jsonEncode([
        {'url': 'https://example.invalid/v1', 'key': 'local', 'model': 'test'},
      ]),
    });
    final store = WorkspaceStore(File('unused'))..book = Workbook.initial();
    addTearDown(store.dispose);
    await t.pumpWidget(MaterialApp(home: AssistantPage(store)));
    await t.pumpAndSettle();
    expect(choices(), findsNWidgets(3));
    final field = find.byType(TextField);
    await t.enterText(field, '请解释一段文字');
    await t.pumpAndSettle();
    expect(suggestions, findsNothing);
    await t.enterText(field, '');
    await t.pumpAndSettle();
    expect(choices(), findsNWidgets(3));
    const channel = MethodChannel('guga/images');
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'read'
          ? {'bytes': tinyPng, 'width': 1, 'height': 1}
          : null,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    t
        .widget<TextField>(field)
        .contentInsertionConfiguration!
        .onContentInserted(
          KeyboardInsertedContent(
            mimeType: 'image/png',
            uri: 'test://image',
            data: tinyPng,
          ),
        );
    await t.pumpAndSettle();
    expect(find.byType(ComposerAttachments), findsOneWidget);
    expect(suggestions, findsNothing);
    await t.pumpWidget(const SizedBox());
  }, skip: !aiBuiltinEnabled);
  testWidgets('键盘动画时欢迎页只移动建议项，剩余空间不足仍可滚动', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 890);
    addTearDown(tester.view.reset);
    FlutterSecureStorage.setMockInitialValues({});
    final store = WorkspaceStore(File('unused'))..book = Workbook.initial();
    addTearDown(store.dispose);
    await tester.pumpWidget(MaterialApp(home: AssistantPage(store)));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();

    final suggestion = find.text('复制课表提示词');
    expect(choices(), findsNWidgets(aiBuiltinEnabled ? 3 : 2));
    expect(find.text('粘贴 AI 回复…'), findsOneWidget);
    final initialY = tester.getTopLeft(suggestion).dy;
    final text = tester.widget<Text>(suggestion);
    for (final height in [40.0, 80.0, 120.0, 160.0, 200.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: height);
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.widget<Text>(suggestion), same(text));
      expect(tester.getTopLeft(suggestion).dy, closeTo(initialY - height, .01));
    }

    tester.view.viewInsets = const FakeViewPadding(bottom: 640);
    await tester.pumpAndSettle();
    final position = Scrollable.of(tester.element(suggestion)).position;
    expect(position.maxScrollExtent, greaterThan(0));
    await tester.ensureVisible(
      find.text(aiBuiltinEnabled ? '设置 AI 接口' : '粘贴外部 AI 的回复'),
    );
    expect(position.pixels, greaterThan(0));
    await tester.pumpWidget(const SizedBox());
  });
}
