import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';
import 'package:guga_schedule/startup_page.dart';

void main() {
  test('开屏偏好保存后保留，旧数据默认开启', () {
    final data = Workbook.initial().toJson();
    data.remove('startupAnimation');
    expect(Workbook.read(data).startupAnimation, isTrue);
    final book = Workbook.read(data)..startupAnimation = false;
    expect(Workbook.read(book.toJson()).startupAnimation, isFalse);
  });

  for (final enabled in [true, false]) {
    testWidgets('开屏开关 $enabled，仅启动时展示', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: StartupGate(
            enabled: enabled,
            builder: (_) => const Scaffold(body: Text('课表首页')),
          ),
        ),
      );
      expect(find.byType(StartupPage), enabled ? findsOneWidget : findsNothing);
      expect(
        find.text('干翻沈理校园'),
        enabled && startupFullEdition ? findsOneWidget : findsNothing,
      );
      // 开屏先等头像解码（最多 0.5 秒）再开始计时。
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(find.text('课表首页'), findsOneWidget);
      expect(find.byType(StartupPage), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.byType(StartupPage), findsNothing);
    });
  }
}
