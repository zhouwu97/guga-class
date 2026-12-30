import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/edition.dart';
import 'package:guga_schedule/features/ai/files/document.dart';
import 'package:guga_schedule/features/ai/files/pdf_preview.dart';

import 'ai_file_tools_test.dart' show pdf;

Uint8List _sample(String name) =>
    File('test/fixtures/pdf_access/$name.pdf').readAsBytesSync();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('guga/pdf_preview');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  // 只模拟平台返回的边界字节，文档读取和复制权限走正式入口。
  Uint8List frame(int page) => Uint8List.fromList([255, 216, page, 255, 217]);

  setUp(() {
    calls.clear();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      final pages = call.arguments['pages'] as List;
      return [for (final n in pages) frame(n)];
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('预览只在 Android 完整版可用，未支持的平台不传原件', () async {
    expect(pdfPreviewAvailable, fullEdition);
    final bytes = _sample('copy');
    if (!fullEdition) expect(await renderPdfPreview(bytes, 1), isNull);
    for (final target in TargetPlatform.values.where(
      (p) => p != TargetPlatform.android,
    )) {
      debugDefaultTargetPlatformOverride = target;
      expect(pdfPreviewAvailable, isFalse);
      expect(await renderPdfPreview(bytes, 1), isNull);
    }
    expect(calls, isEmpty);
  });

  if (!fullEdition) return;
  test('预览使用已校验的同一份快照，页码从一开始，批量按请求顺序一次交付', () async {
    final data = _sample('copy');
    final pages = [2, 1];
    final batch = renderPdfPreviews(data, pages);
    data.fillRange(0, data.length, 0);
    pages.clear();
    expect(await batch, [frame(2), frame(1)]);
    expect(calls.single.method, 'render');
    expect(calls.single.arguments, {
      'bytes': _sample('copy'),
      'pageCount': 2,
      'pages': [2, 1],
      'maxEdge': 260,
    });
    final plain = pdf(['p1', 'p2']);
    expect(await renderPdfPreview(plain, 2), frame(2));
    expect(calls.last.arguments['maxEdge'], 1600);
    expect(calls.last.arguments['pages'], [2]);
    expect(await renderPdfPreview(plain, 1, maxEdge: 260), frame(1));
    expect(calls.last.arguments['maxEdge'], 260);

    final many = pdf(List.filled(13, 'ok'));
    final visible = List.generate(12, (i) => i + 1);
    expect(await renderPdfPreviews(many, visible), visible.map(frame));
    expect(calls, hasLength(4));
    expect(await renderPdfPreviews(many, [...visible, 13]), isNull);
    expect(calls, hasLength(4));
  });

  test('需密码、禁复制、文档损坏、超限、越界和异常尺寸均不向原生传递', () async {
    for (final bytes in [
      _sample('locked'),
      _sample('print_only'),
      Uint8List(0),
      Uint8List(9),
      Uint8List(maxDocumentBytes + 1),
      pdf(List.filled(201, 'x')),
    ]) {
      expect(await renderPdfPreview(bytes, 1), isNull);
    }
    final bytes = _sample('copy');
    for (final n in [-1, 0, 3, 201]) {
      expect(await renderPdfPreview(bytes, n), isNull);
    }
    for (final edge in [-2, 0, 1601]) {
      expect(await renderPdfPreview(bytes, 1, maxEdge: edge), isNull);
    }
    for (final pages in [
      <int>[],
      [2, 3],
      [1, 1],
    ]) {
      expect(await renderPdfPreviews(bytes, pages), isNull);
    }
    expect(await renderPdfPreviews(bytes, [1, 2], maxEdge: 1600), isNull);
    expect(calls, isEmpty);
  });

  test('平台不可用、报错、返回截断或额外图片均不交付', () async {
    final bytes = _sample('copy');
    messenger.setMockMethodCallHandler(channel, null);
    expect(await renderPdfPreview(bytes, 1), isNull);
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(code: 'render'),
    );
    expect(await renderPdfPreview(bytes, 1), isNull);
    final large = Uint8List(4 * 1024 * 1024 + 1);
    large.setRange(0, 2, [255, 216]);
    large.setRange(large.length - 2, large.length, [255, 217]);
    for (final invalid in [
      null,
      [],
      [frame(1), frame(2)],
      ['file:///outside'],
      [Uint8List(4)],
      [large],
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => invalid);
      expect(await renderPdfPreview(bytes, 1), isNull);
    }
  });
}
