import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/workspaces/archives.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';
import 'package:guga_schedule/nearby_page.dart';
import 'package:guga_schedule/platform/nearby_bluetooth.dart';

class _Radio implements NearbyBluetooth {
  final result = Completer<String>();
  bool cancelled = false;
  String? sent, received;
  @override
  void cancel([String? message]) {
    cancelled = true;
    if (!result.isCompleted && received != null) {
      result.completeError(FormatException(message ?? '已取消'));
    }
  }

  @override
  Future<void> send(LocalTerm term, String code, NearbyStatus status) async {
    sent = code;
    status(NearbyStage.sending, .25);
    await result.future;
  }

  @override
  Future<String> receive(String code, NearbyStatus status) {
    received = code;
    status(NearbyStage.waiting, null);
    return result.future;
  }
}

void main() {
  for (final dark in [false, true]) {
    testWidgets('窄屏大字${dark ? '深' : '浅'}色：发送需要接收码，收完先预览，返回停止广播', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 540);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final term = LocalTerm.create('2027 春季课程表' * 12);
      var radio = _Radio();
      ScheduleArchive? received;
      await tester.pumpWidget(
        MaterialApp(
          theme: dark ? ThemeData.dark() : ThemeData.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.6)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  for (final send in [true, false])
                    TextButton(
                      onPressed: () async {
                        received = await Navigator.push<ScheduleArchive>(
                          context,
                          MaterialPageRoute(
                            builder: (_) => NearbyPage(
                              term: send ? term : null,
                              createBluetooth: () => radio,
                            ),
                          ),
                        );
                      },
                      child: Text(send ? '发送' : '接收'),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      Future<void> tap(String name) async {
        if (find.text(name).evaluate().isEmpty) {
          await tester.scrollUntilVisible(
            find.text(name),
            140,
            scrollable: find.byType(Scrollable).first,
          );
        } else {
          await tester.ensureVisible(find.text(name));
        }
        await tester.pumpAndSettle();
        await tester.tap(find.text(name));
        await tester.pumpAndSettle();
      }

      await tap('发送');
      await tester.enterText(find.byType(EditableText), '007');
      await tester.pumpAndSettle();
      await tap('发送课表');
      expect(radio.sent, isNull);
      await tester.enterText(find.byType(EditableText), '0012 3456');
      await tester.pumpAndSettle();
      await tap('发送课表');
      expect(radio.sent, '00123456');
      expect(find.text('25%'), findsOneWidget);
      radio.result.complete('ok');
      await tester.pumpAndSettle();
      expect(find.text('对方已收到课表'), findsOneWidget);
      await tap('完成');
      radio = _Radio();
      await tap('接收');
      expect(radio.received, hasLength(8));
      expect(find.textContaining(RegExp(r'^\d{4} \d{4}$')), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(radio.cancelled, isTrue);
      expect(received, isNull);
      radio = _Radio();
      await tap('接收');
      radio.result.complete('预览数据');
      await tester.pumpAndSettle();
      expect(received?.text, '预览数据');
      expect(tester.takeException(), isNull);
    });
  }
}
