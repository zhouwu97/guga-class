import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/photo_editor.dart';

void main() {
  test('取景读写：缺省或格式不对时是铺满居中', () {
    expect(WallpaperCrop.of(null).isDefault, isTrue);
    expect(WallpaperCrop.of(['x', 1, 2]).isDefault, isTrue);
    final crop = WallpaperCrop.of(
      const WallpaperCrop(zoom: 2, cx: .3, cy: .7).toJson(),
    );
    expect((crop.zoom, crop.cx, crop.cy), (2, .3, .7));
    expect(crop.isDefault, isFalse);
  });

  testWidgets('按取景裁出一屏：对准左半边就只剩左边的颜色', (tester) async {
    final dir = Directory.systemTemp.createTempSync('guga-bake');
    addTearDown(() => dir.deleteSync(recursive: true));
    await tester.runAsync(() async {
      // 左红右蓝的横图，比屏幕宽很多。
      final recorder = ui.PictureRecorder();
      Canvas(recorder)
        ..drawRect(
          const Rect.fromLTWH(0, 0, 300, 100),
          Paint()..color = const Color(0xFFD03030),
        )
        ..drawRect(
          const Rect.fromLTWH(300, 0, 300, 100),
          Paint()..color = const Color(0xFF3040D0),
        );
      final image = await recorder.endRecording().toImage(600, 100);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('${dir.path}/wide.png')
        ..writeAsBytesSync(png!.buffer.asUint8List());

      Future<Color> centerOf(WallpaperCrop crop) async {
        final codec = await ui.instantiateImageCodec(
          await bakeWallpaper(file, crop),
        );
        final out = (await codec.getNextFrame()).image;
        final px = (await out.toByteData())!;
        final at = ((out.height ~/ 2) * out.width + out.width ~/ 2) * 4;
        expect(out.height, greaterThan(out.width));
        return Color.fromARGB(
          255,
          px.getUint8(at),
          px.getUint8(at + 1),
          px.getUint8(at + 2),
        );
      }

      expect((await centerOf(const WallpaperCrop(cx: .1))).r, greaterThan(.6));
      expect((await centerOf(const WallpaperCrop(cx: .9))).b, greaterThan(.6));
      // 中心点超出原图时贴边，不会裁出空白。
      final edge = await centerOf(const WallpaperCrop(cx: 2));
      expect(edge.b, greaterThan(.6));
    });
  });
}
