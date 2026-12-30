import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:csv/csv.dart';
import 'package:pdf_cos/pdf_cos.dart'
    show
        CosDictionary,
        CosInteger,
        CosName,
        CosPasswordException,
        UnsupportedEncryptionException;
import 'package:pdf_document/pdf_document.dart';
import 'package:pdf_graphics/pdf_graphics.dart' show PdfTextExtractor;
import 'package:xml/xml_events.dart';

part 'office.dart';

const maxDocumentBytes = 8 * 1024 * 1024;
const maxPdfPageImages = 3;
const _maxPageImageBytes = 4 * 1024 * 1024;
const _maxChars = 2 * 1024 * 1024;
const _maxParts = 50000;
const _maxColumns = 1024;

const textFormats = {
  'md',
  'markdown',
  'txt',
  'csv',
  'tsv',
  'ics',
  'json',
  'jsonl',
  'html',
  'css',
  'xml',
  'yaml',
  'yml',
  'sql',
  'dart',
  'py',
  'js',
  'ts',
  'jsx',
  'tsx',
  'java',
  'c',
  'h',
  'cpp',
  'hpp',
  'cc',
  'cs',
  'kt',
  'go',
  'rs',
  'swift',
  'rb',
  'sh',
  'php',
  'r',
  'tex',
  'log',
};
const documentFormats = {...textFormats, 'pdf', 'docx', 'xlsx'};

/// Only controlled messages from the parser may cross the isolate boundary.
/// FormatException from dependencies may include file contents.
class DocumentException implements Exception {
  const DocumentException(this.message);
  final String message;
}

/// 只使用阅读器的普通打开入口。文本导入和页面预览都必须先通过同一权限检查。
PdfDocument openReadablePdf(Uint8List bytes) {
  if (bytes.isEmpty || bytes.length > maxDocumentBytes) {
    throw const DocumentException('请选择非空且不超过 8 MB 的文件');
  }
  const unknown = DocumentException('无法确认 PDF 的复制权限，请使用允许复制的版本');
  const damaged = DocumentException('PDF 文件损坏或格式不支持，请检查后重试');
  try {
    final pdf = PdfDocument.open(bytes);
    final cos = pdf.cos;
    // 修复模式可能丢失原始权限信息。声明了保护但阅读器无法确认时也拒绝。
    if (cos.startXref <= 0) throw damaged;
    if (cos.isEncrypted || cos.trailer.containsKey('Encrypt')) {
      final policy = cos.resolve(cos.trailer['Encrypt']);
      if (!cos.isEncrypted ||
          policy is! CosDictionary ||
          policy['Filter'] != const CosName('Standard')) {
        throw unknown;
      }
      final revision = policy['R'];
      final permissions = policy['P'];
      if (revision is! CosInteger ||
          revision.value < 2 ||
          revision.value > 6 ||
          permissions is! CosInteger) {
        throw unknown;
      }
      // ISO 32000-1 表 22。权限字段的第 1、2 位保留为 0，其余保留位为 1。
      final defined = revision.value == 2 ? 0x003c : 0x0f3c;
      if ((permissions.value | defined) != -4) throw unknown;
      const copy = 1 << 4; // 第 5 位控制正文复制，与打印、辅助阅读权限无关。
      if ((permissions.value & copy) == 0) {
        throw const DocumentException('这份 PDF 禁止复制正文，请使用允许复制的版本');
      }
    }
    if (pdf.pageCount == 0) throw damaged;
    if (pdf.pageCount > 200) {
      throw const DocumentException('PDF 最多支持 200 页，请分拆后重试');
    }
    return pdf;
  } on DocumentException {
    rethrow;
  } on CosPasswordException {
    throw const DocumentException('这份 PDF 需要密码，请使用可直接打开且允许复制的版本');
  } on UnsupportedEncryptionException {
    throw unknown;
  } catch (_) {
    throw damaged;
  }
}

class DocumentPart {
  DocumentPart(this.source, this.text, {this.cells, this.sheet});

  /// Human-readable location, distinct from the dense tool cursor. For
  /// example, the first visible Excel row may actually be row 17.
  final int source;
  final String text;
  final List<String>? cells;
  final String? sheet;
}

class SelectedDocument {
  SelectedDocument._(this.unit, [this.pageImages = const {}, this.pageReader]);
  final String unit;

  /// 页图只属于当前附件，不进入目录、文字工具、资料库或聊天图片存储。
  final Map<int, Uint8List> pageImages;

  /// 仅聊天用户选中整份图文时绑定的本地渲染入口。不得随正文副本传递。
  final Future<Uint8List?> Function(int page)? pageReader;

  SelectedDocument withPageReader(Future<Uint8List?> Function(int page) read) {
    if (unit != '页' || length == 0 || length > 200 || pageImages.isNotEmpty) {
      throw const DocumentException('请重新选择整份 PDF');
    }
    return _copyPages(const {}, read);
  }

  SelectedDocument _copyPages(
    Map<int, Uint8List> pages, [
    Future<Uint8List?> Function(int page)? read,
  ]) {
    final result = SelectedDocument._(unit, Map.unmodifiable(pages), read);
    for (final part in _parts) {
      if (part.source != result.length + 1) {
        throw const DocumentException('PDF 页码不连续，请重新选择');
      }
      result._add(part.source, part.text);
    }
    return result;
  }

  late final bool imageOnly =
      unit == '页' && _parts.every((p) => p.text.trim().isEmpty);

  SelectedDocument withPageImages(Map<int, Uint8List> images) {
    if (unit != '页' || images.length > maxPdfPageImages) {
      throw const DocumentException('每份 PDF 最多附 $maxPdfPageImages 张页图');
    }
    if (images.isEmpty) {
      if (imageOnly) throw const DocumentException('没有文字层，请至少选择一张页图');
      if (pageImages.isEmpty && pageReader == null) return this;
    }
    var size = 0;
    final pages = <int, Uint8List>{};
    for (final n in images.keys.toList()..sort()) {
      final bytes = images[n]!;
      if (n < 1 ||
          n > length ||
          this[n - 1].source != n ||
          bytes.length < 4 ||
          bytes[0] != 0xff ||
          bytes[1] != 0xd8 ||
          bytes[bytes.length - 2] != 0xff ||
          bytes.last != 0xd9) {
        throw const DocumentException('页码或页图格式无效，请重新选择');
      }
      size += bytes.length;
      if (size > _maxPageImageBytes) {
        throw const DocumentException('页图合计超过 4 MB，请减少页数');
      }
      pages[n] = Uint8List.fromList(bytes).asUnmodifiableView();
    }
    return _copyPages(pages);
  }

  SelectedDocument get textOnly => pageImages.isEmpty && pageReader == null
      ? this
      : withPageImages(const {});
  final _parts = <DocumentPart>[];
  final _sheets = <String>{};
  int _characters = 0, _maxWidth = 0, _cells = 0;

  int get length => _parts.length;
  DocumentPart operator [](int i) => _parts[i];
  int get width => _maxWidth;
  int get characters => _characters;
  Iterable<String> get sheets => _sheets;
  Map<String, Object> get metadata => {
    'unit': unit,
    'parts': length,
    'utf16': _characters,
    if (width > 0) 'columns': width,
    if (_sheets.isNotEmpty) 'sheets': _sheets.toList(),
  };

  /// 资料库只存解析出的文字。单元格保留原始数组，读回后统计与读取不变。
  Map<String, dynamic> encode() => {
    'unit': unit,
    'parts': [
      for (final p in _parts) [p.source, p.cells ?? p.text, ?p.sheet],
    ],
  };

  factory SelectedDocument.restore(Map<String, dynamic> raw) {
    final result = SelectedDocument._(raw['unit'] as String);
    for (final row in raw['parts'] as List) {
      final [source as int, value, ...rest] = row as List;
      final sheet = rest.firstOrNull as String?;
      if (value is List) {
        result._addRow(source, value.cast<String>(), sheet: sheet);
      } else {
        result._add(source, value as String, sheet: sheet);
      }
    }
    if (result.length == 0) throw const DocumentException('文件中没有可读取的正文');
    return result;
  }

  void _add(int source, String text, {List<String>? cells, String? sheet}) {
    _characters += text.length;
    _cells += cells?.length ?? 0;
    if (_parts.length >= _maxParts ||
        _characters > _maxChars ||
        _cells > 200000) {
      throw const DocumentException('文档内容过多，请分拆后重试');
    }
    if (sheet != null) _sheets.add(sheet);
    if (cells != null && cells.length > width) _maxWidth = cells.length;
    _parts.add(DocumentPart(source, text, cells: cells, sheet: sheet));
  }

  void _addRow(int source, List<String> row, {String? sheet}) {
    if (row.length > _maxColumns) {
      throw const DocumentException('单表最多支持 1024 列');
    }
    // Keep strings as-is, including leading zeroes. Never evaluate formulas.
    _add(source, jsonEncode(row), cells: row, sheet: sheet);
  }

  /// No path or URI is accepted by the parsers.
  static SelectedDocument parse(
    String extension,
    Uint8List bytes, {
    bool allowImageOnly = false,
  }) {
    if (bytes.isEmpty || bytes.length > maxDocumentBytes) {
      throw const DocumentException('请选择非空且不超过 8 MB 的文件');
    }
    if (!documentFormats.contains(extension)) {
      throw const DocumentException('不支持该文件类型。请将旧版 Office 文件另存为 DOCX 或 XLSX');
    }
    try {
      final SelectedDocument result;
      switch (extension) {
        case 'pdf':
          final pdf = openReadablePdf(bytes);
          result = SelectedDocument._('页');
          for (var i = 0; i < pdf.pageCount; i++) {
            result._add(i + 1, PdfTextExtractor.extract(pdf, i).text);
          }
          if (result.imageOnly && !allowImageOnly) {
            throw const DocumentException('未找到 PDF 文字层，可改用页面截图');
          }
        case 'xlsx':
          result = _Office(bytes).spreadsheet();
        case 'docx':
          result = _Office(bytes).word();
        default:
          final text = utf8.decode(bytes);
          if (text.length > _maxChars || text.contains('\x00')) {
            throw const DocumentException('请使用不超过 200 万字的 UTF-8 文本');
          }
          if (extension == 'csv' || extension == 'tsv') {
            result = SelectedDocument._('记录');
            CsvDecoder(
                fieldDelimiter: extension == 'tsv' ? '\t' : null,
                skipEmptyLines: false,
                fieldTransform: (value, index, _) {
                  if (index >= _maxColumns) {
                    throw const DocumentException('单表最多支持 1024 列');
                  }
                  return value;
                },
              ).startChunkedConversion(_Rows(result))
              ..add(text)
              ..close();
          } else {
            result = SelectedDocument._('行');
            for (final line in const LineSplitter().convert(text)) {
              result._add(result.length + 1, line);
            }
          }
      }
      if (result.length == 0) throw const DocumentException('文件中没有可读取的正文');
      return result;
    } on DocumentException {
      rethrow;
    } catch (_) {
      throw const DocumentException('文件无法解析，请检查格式、编码或加密状态');
    }
  }
}

class _Rows implements Sink<List<dynamic>> {
  _Rows(this.result);
  final SelectedDocument result;

  @override
  void add(List<dynamic> data) =>
      result._addRow(result.length + 1, data.cast<String>());
  @override
  void close() {}
}

typedef _Job = ({
  SendPort port,
  String extension,
  Uint8List bytes,
  bool allowImageOnly,
});

void _decode(_Job job) {
  try {
    final doc = SelectedDocument.parse(
      job.extension,
      job.bytes,
      allowImageOnly: job.allowImageOnly,
    );
    Isolate.exit(job.port, doc);
  } on DocumentException catch (e) {
    job.port.send(e);
  }
}

/// Leave the UI responsive during extraction. Kill a stale worker instead of
/// retaining its document or allowing a delayed callback to switch sessions.
Future<SelectedDocument?> extractSelection(
  String extension,
  Uint8List bytes,
  bool Function() active, {
  bool allowImageOnly = false,
}) async {
  if (!active()) return null;
  final port = ReceivePort();
  Isolate? worker;
  Timer? watch;
  try {
    worker = await Isolate.spawn<_Job>(
      _decode,
      (
        port: port.sendPort,
        extension: extension,
        bytes: bytes,
        allowImageOnly: allowImageOnly,
      ),
      onError: port.sendPort,
      onExit: port.sendPort,
    );
    watch = Timer.periodic(const Duration(milliseconds: 150), (_) {
      if (!active()) worker?.kill(priority: Isolate.immediate);
    });
    final value = await port.first.timeout(
      const Duration(seconds: 12),
      onTimeout: () => const DocumentException('文档解析超时，请缩小文件'),
    );
    if (!active()) return null;
    if (value is DocumentException) throw value;
    if (value is SelectedDocument) return value;
    throw const DocumentException('无法解析该文件');
  } finally {
    watch?.cancel();
    worker?.kill(priority: Isolate.immediate);
    port.close();
  }
}
