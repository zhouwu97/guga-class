import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../edition.dart';
import 'document.dart';

const _channel = MethodChannel('guga/pdf_preview');
const _longEdge = 1600;
const _maxPages = 12;
const _maxOutput = 4 * 1024 * 1024;

bool get pdfPreviewAvailable =>
    fullEdition && !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// 整份图文在确认发送后才逐页渲染。手选为空时只取文字，不授予整份图文权限。
final class PdfPageSelection {
  const PdfPageSelection.all() : whole = true, images = const {};
  const PdfPageSelection.manual(this.images) : whole = false;

  final bool whole;
  final Map<int, Uint8List> images;
}

/// 使用已获本轮授权的 PDF 原件。页码从 1 开始，成功返回白底 JPEG。
Future<Uint8List?> renderPdfPreview(
  Uint8List original,
  int pageNumber, {
  int maxEdge = _longEdge,
}) async =>
    (await renderPdfPreviews(original, [pageNumber], maxEdge: maxEdge))?.single;

int _pageCount(Uint8List bytes) => openReadablePdf(bytes).pageCount;

/// 同屏缩略图按需组批，保留请求顺序。每批只打开一次，不缓存原件或页面。
/// 调用方在展示或发送结果前仍须核对本轮授权是否有效。
Future<List<Uint8List>?> renderPdfPreviews(
  Uint8List original,
  List<int> pageNumbers, {
  int maxEdge = 260,
}) async {
  if (!pdfPreviewAvailable ||
      original.isEmpty ||
      original.length > maxDocumentBytes ||
      pageNumbers.isEmpty ||
      pageNumbers.length > _maxPages ||
      maxEdge < 1 ||
      maxEdge > _longEdge ||
      maxEdge * maxEdge * pageNumbers.length > _longEdge * _longEdge) {
    return null;
  }
  final pages = List<int>.unmodifiable(pageNumbers);
  if (pages.any((n) => n < 1 || n > 200) ||
      pages.toSet().length != pages.length) {
    return null;
  }
  // 复制后只校验、传递这同一份快照，避免异步检查期间调用方修改字节。
  final bytes = Uint8List.fromList(original);
  try {
    final count = await compute(
      _pageCount,
      bytes,
    ).timeout(const Duration(seconds: 12));
    if (pages.any((n) => n > count)) return null;
    final images = await _channel.invokeListMethod<Uint8List>('render', {
      'bytes': bytes,
      'pageCount': count,
      'pages': pages,
      'maxEdge': maxEdge,
    });
    if (images == null || images.length != pages.length) return null;
    var total = 0;
    for (final jpeg in images) {
      total += jpeg.length;
      if (total > _maxOutput ||
          jpeg.length < 4 ||
          jpeg[0] != 0xff ||
          jpeg[1] != 0xd8 ||
          jpeg[jpeg.length - 2] != 0xff ||
          jpeg.last != 0xd9) {
        return null;
      }
    }
    return images;
  } catch (_) {
    // 不回显系统阅读器报错或可能含正文的解析异常。
    return null;
  }
}
