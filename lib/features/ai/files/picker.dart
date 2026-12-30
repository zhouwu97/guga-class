import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../../../ai_endpoint.dart' show aiBuiltinEnabled;
import '../turn_input.dart' show ChatAttachment;
import 'document.dart';
import 'pdf_preview.dart';

const _legacy = {'md', 'txt', 'csv', 'ics', 'json', 'html'};
const _images = {'png': 'png', 'jpg': 'jpeg', 'jpeg': 'jpeg', 'webp': 'webp'};

Future<void> pickChatFiles({
  required bool external,
  required int remaining,
  required bool Function() active,
  required FutureOr<void> Function(ChatAttachment) onFile,
  required void Function(String) notice,
  Future<PdfPageSelection?> Function(
    Uint8List original,
    SelectedDocument document,
    int limit,
  )?
  choosePdfPages,

  /// 资料库只收能读出文字的文档。
  bool documentsOnly = false,
  void Function(String name)? onStart,
}) async {
  if (remaining <= 0 || !active()) return;
  final localOnly = !aiBuiltinEnabled || external;
  final result = await FilePicker.platform.pickFiles(
    allowMultiple: remaining > 1,
    type: FileType.custom,
    allowedExtensions: localOnly
        ? _legacy.toList()
        : [if (!documentsOnly) ..._images.keys, ...documentFormats],
  );
  if (result == null) return;
  final files = result.files.take(remaining);
  // 已多选的文件各占一位，剩下的名额可分配给 PDF 页图。
  var pageRoom = remaining - files.length;
  for (final file in files) {
    if (!active()) return;
    try {
      final extension = file.extension?.toLowerCase() ?? '';
      final mime = documentsOnly ? null : _images[extension];
      onStart?.call(file.name);
      if (file.path == null ||
          (localOnly
              ? !_legacy.contains(extension)
              : mime == null && !documentFormats.contains(extension))) {
        throw DocumentException(
          localOnly
              ? '仅支持文本文件'
              : documentsOnly
              ? '不支持该文件，请选择文本、PDF、DOCX 或 XLSX'
              : '不支持该文件，请选择图片、文本、PDF、DOCX 或 XLSX',
        );
      }
      final limit = localOnly
          ? 65536
          : mime == null
          ? maxDocumentBytes
          : 4 * 1024 * 1024;
      final tooLarge = DocumentException(
        localOnly
            ? '单个文本文件不能超过 64 KB'
            : mime == null
            ? '单个文档不能超过 8 MB'
            : '单张图片不能超过 4 MB',
      );
      if (file.size > limit) throw tooLarge;
      // Picker sizes can be stale. Bound bytes read independent of metadata.
      final builder = BytesBuilder(copy: false);
      await for (final chunk in File(file.path!).openRead(0, limit + 1)) {
        if (!active()) return;
        if (builder.length + chunk.length > limit) throw tooLarge;
        builder.add(chunk);
      }
      if (!active()) return;
      final bytes = builder.takeBytes();
      if (bytes.isEmpty) throw const DocumentException('无法读取空文件');
      final name = file.name;
      if (name.length > 255 ||
          RegExp(r'[/\\\x00-\x1f\u202a-\u202e\u2066-\u2069]').hasMatch(name)) {
        throw const DocumentException('请先简化文件名');
      }
      if (mime != null && !_matches(mime, bytes)) {
        throw const DocumentException('图片格式和后缀不一致');
      }
      Object? content;
      if (localOnly) {
        content = utf8.decode(bytes);
      } else if (mime == null) {
        final choose =
            !documentsOnly && extension == 'pdf' && pdfPreviewAvailable
            ? choosePdfPages
            : null;
        final doc = await extractSelection(
          extension,
          bytes,
          active,
          allowImageOnly: choose != null,
        );
        if (doc == null || !active()) return;
        content = doc;
        if (choose != null) {
          final limit = pageRoom.clamp(0, maxPdfPageImages);
          // 文件只读一次。预览和后续渲染绑定已解析、已验证的同一份内存快照。
          final original = bytes.asUnmodifiableView();
          final selection = await choose(original, doc, limit);
          if (!active()) return;
          if (selection == null) {
            pageRoom++;
            continue;
          }
          if (selection.whole) {
            content = doc.withPageReader(
              (page) => renderPdfPreview(original, page, maxEdge: 1440),
            );
          } else {
            final pages = selection.images;
            if (pages.length > limit) {
              throw DocumentException('当前最多可选 $limit 张页图');
            }
            content = doc.withPageImages(pages);
            pageRoom -= pages.length;
          }
        }
      }
      await onFile((
        name: name,
        image: mime == null ? null : bytes,
        mime: mime,
        content: content,
        view: null,
      ));
    } on DocumentException catch (e) {
      pageRoom++;
      if (active()) notice(e.message);
    } catch (_) {
      pageRoom++;
      if (active()) notice('无法读取附件，请核对文件格式');
    }
  }
}

bool _matches(String mime, Uint8List data) => switch (mime) {
  'png' =>
    data.length >= 8 &&
        data.buffer.asByteData(data.offsetInBytes).getUint64(0) ==
            0x89504e470d0a1a0a,
  'jpeg' =>
    data.length >= 3 && data[0] == 0xff && data[1] == 0xd8 && data[2] == 0xff,
  'webp' =>
    data.length >= 12 &&
        latin1.decode(data.sublist(0, 4)) == 'RIFF' &&
        latin1.decode(data.sublist(8, 12)) == 'WEBP',
  _ => false,
};
