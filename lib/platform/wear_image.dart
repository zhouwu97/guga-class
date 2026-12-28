import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../features/ai/mascot.dart';
import 'wear_devices.dart';
import 'wear_schedule.dart';

/// 手表端 Brush.pastel 的整数混色。考试沿用固定粉色。
Color wearAccent(WearEvent event) {
  if (event.exam) return const Color(0xffffb3c7);
  int mix(int value) => ((value & 255) + 255) ~/ 2;
  return Color.fromARGB(
    255,
    mix(event.rgb >> 16),
    mix(event.rgb >> 8),
    mix(event.rgb),
  );
}

const wearInk = Color(0xff231a20), wearSurface = Color(0xff26222b);

enum ClockSpace {
  top('顶部留空'),
  bottom('底部留空'),
  none('不留空');

  const ClockSpace(this.label);
  final String label;
}

/// 预览和 PNG 共用画布。留出系统时间位置，窄屏按较短的课表分页。
class WearImage extends CustomPainter {
  WearImage(this.model, this.lessons, this.clock, this.page);
  final BandModel model;
  final List<WearEvent> lessons;
  final ClockSpace clock;
  final int page;

  Size get size => Size(model.width.toDouble(), model.height.toDouble());
  double get unit => (model.width / 192).clamp(.77, 1.45);
  double get inset => model.capsule ? model.width * .23 : model.width * .07;
  double get reserved => clock == ClockSpace.none ? 0 : model.height * .22;
  double get available => model.height - 2 * inset - reserved - unit * 42;
  int get perPage => (available / (unit * 82)).floor().clamp(1, 5);
  int get pages => (lessons.length / perPage).ceil();

  @override
  void paint(Canvas canvas, Size size) {
    final w = model.width.toDouble(), h = model.height.toDouble();
    final scale = unit, pad = w * .07;
    final day = lessons.first.start;
    const white = Colors.white, soft = Color(0xffb9b3bd);
    canvas.save();
    canvas.scale(size.width / w, size.height / h);
    canvas.drawColor(Colors.black, BlendMode.src);
    void label(
      String value,
      double x,
      double top,
      double width,
      double font,
      Color color, {
      bool centered = false,
      bool bold = false,
    }) {
      final text = TextPainter(
        text: TextSpan(
          text: value,
          style: TextStyle(
            fontFamily: 'Roboto',
            color: color,
            fontSize: font,
            fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
            height: 1.12,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: width);
      text.paint(
        canvas,
        Offset(x + (centered ? (width - text.width) / 2 : 0), top),
      );
      text.dispose();
    }

    final y = inset + (clock == ClockSpace.top ? reserved : 0);
    final suffix = pages > 1
        ? '  ${page + 1}/$pages'
        : '  周${'一二三四五六日'[day.weekday - 1]}';
    label(
      '${day.month}/${day.day}$suffix',
      pad,
      y,
      w - 2 * pad - (w >= 152 ? 30 : 0),
      19 * scale,
      white,
      centered: true,
      bold: true,
    );
    final list = lessons.skip(page * perPage).take(perPage).toList();
    final stride = math.min(available / list.length, 138 * scale);
    final offset = y + 34 * scale + (available - stride * list.length) * .24;
    for (var i = 0; i < list.length; i++) {
      final event = list[i], top = offset + i * stride;
      final color = wearAccent(event);
      final first = i == 0;
      final height = stride - 7 * scale;
      final rect = Rect.fromLTWH(pad, top, w - 2 * pad, height);
      final card = RRect.fromRectAndRadius(rect, Radius.circular(16 * scale));
      canvas.drawRRect(card, Paint()..color = first ? color : wearSurface);
      if (first && w >= 152) {
        canvas.save();
        canvas.translate(rect.right - 36 * scale, top - 25);
        paintPetFrame(
          canvas,
          const Size(28, 25),
          event.exam ? PetMood.work : PetMood.listen,
        );
        canvas.restore();
      }
      if (!first) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              pad + 6 * scale,
              top + height * .18,
              4 * scale,
              height * .64,
            ),
            Radius.circular(2 * scale),
          ),
          Paint()..color = color,
        );
      }
      final x = pad + 16 * scale, width = rect.width - 22 * scale;
      final s = math.min(scale, height / 84);
      label(
        event.span,
        x,
        top + height * .08,
        width,
        (w < 140 ? 14 : 16) * s,
        first ? wearInk : color,
        bold: true,
      );
      label(
        event.title,
        x,
        top + height * .35,
        width,
        22 * s,
        first ? wearInk : white,
        bold: true,
      );
      label(
        event.room.isEmpty
            ? '地点待定'
            : wearLine(event.room, (width / (17 * s)).floor(), tail: true),
        x,
        top + height * .69,
        width,
        17 * s,
        first ? wearInk : soft,
      );
    }
    canvas.restore();
  }

  Future<Uint8List> png() async {
    final recorder = ui.PictureRecorder();
    paint(Canvas(recorder), size);
    final picture = recorder.endRecording();
    final image = await picture.toImage(model.width, model.height);
    picture.dispose();
    try {
      return Uint8List.sublistView(
        (await image.toByteData(format: ui.ImageByteFormat.png))!,
      );
    } finally {
      image.dispose();
    }
  }

  @override
  bool shouldRepaint(WearImage oldDelegate) =>
      oldDelegate.model != model ||
      oldDelegate.page != page ||
      oldDelegate.clock != clock ||
      oldDelegate.lessons != lessons;
}
