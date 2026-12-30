import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/study/dijkstra_view.dart';

void main() {
  for (final dark in [false, true]) {
    final screen = dark ? '暗色窄屏大字' : '浅色常规屏';
    testWidgets('Dijkstra · $screen，离线预测、回退、调权、重来与还原', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = dark ? const Size(320, 680) : const Size(405, 870);
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          theme: dark ? ThemeData.dark() : ThemeData.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(dark ? 1.3 : 1)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        const Scaffold(body: SafeArea(child: DijkstraView())),
                  ),
                ),
                child: const Text('Dijkstra 最短路径'),
              ),
            ),
          ),
        ),
      );

      Finder key(String name) => find.byKey(ValueKey(name));
      Finder text(String value) =>
          find.textContaining(value, findRichText: true);
      Future<void> tap(Finder target) async {
        expect(target, findsOneWidget);
        await t.ensureVisible(target);
        await t.pumpAndSettle();
        await t.tap(target);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }

      Future<void> press(String name) => tap(key(name));
      void expectPending() {
        expect(text('猜了 B'), findsNothing);
        expect(text('猜对了'), findsNothing);
        expect(
          find.textContaining(
            RegExp(r'(?:正确答案|下一(?:个点|步))\s*(?:是|选|确定|[：:])\s*[BC]'),
            findRichText: true,
          ),
          findsNothing,
        );
        expect(text('A → B → D → F'), findsNothing);
        expect(text('A → C → B → D → F'), findsNothing);
        expect(key('restart'), findsNothing);
      }

      final entry = find.text('Dijkstra 最短路径');
      await tap(entry);
      for (final id in ['A', 'B', 'C', 'D', 'E', 'F']) {
        expect(key('node-$id'), findsOneWidget);
      }
      expectPending();
      await press('node-B');
      expectPending();
      await press('step-next');
      expect(text('猜了 B'), findsWidgets);
      expect(text('猜对了'), findsNothing);
      await press('step-back');
      expectPending();
      await press('node-C');
      await press('step-next');
      expect(text('猜对了'), findsWidgets);

      // 改权后从 A 重新计算，原先猜错的 B 应成为正确选择。
      await press('edge-AB');
      final weight = key('weight-slider');
      await t.ensureVisible(weight);
      await t.pumpAndSettle();
      final slider = t.widget<Slider>(weight);
      expect(slider.value, 6);
      slider.onChanged!(1);
      await t.pumpAndSettle();
      expect(t.widget<Slider>(weight).value, 1);
      expectPending();
      await press('node-B');
      await press('step-next');
      expect(text('猜对了'), findsWidgets);
      for (var i = 0; i < 4; i++) {
        expect(key('restart'), findsNothing);
        await press('step-next');
      }
      expect(text('A → B → D → F'), findsWidgets);
      expect(key('restart'), findsOneWidget);
      await press('step-back');
      expect(key('restart'), findsNothing);
      await press('step-next');
      expect(text('A → B → D → F'), findsWidgets);

      // 重来保留调过的权重，还原则恢复原图和更长的路线。
      await press('restart');
      expectPending();
      await press('node-B');
      await press('step-next');
      expect(text('猜对了'), findsWidgets);
      await press('reset');
      expectPending();
      await press('edge-AB');
      expect(t.widget<Slider>(weight).value, 6);
      await press('node-C');
      await press('step-next');
      expect(text('猜对了'), findsWidgets);
      for (var i = 0; i < 4; i++) {
        await press('step-next');
      }
      expect(text('A → C → B → D → F'), findsWidgets);
      expect(text('A → B → D → F'), findsNothing);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.byType(DijkstraView), findsNothing);
      expect(entry, findsOneWidget);
      expect(key('node-B'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }
}
