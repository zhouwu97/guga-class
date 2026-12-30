import 'dart:convert';
import 'dart:io' show Directory, File;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/ai_settings.dart';
import 'package:guga_schedule/features/ai/agent_runtime.dart';
import 'package:guga_schedule/features/ai/files/document.dart';
import 'package:guga_schedule/features/ai/files/file_tools.dart';
import 'package:guga_schedule/features/ai/files/picker.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/turn_input.dart';

Uint8List pack(Map<String, String> entries) {
  final archive = Archive();
  entries.forEach(
    (name, content) =>
        archive.add(ArchiveFile.bytes(name, utf8.encode(content))),
  );
  return ZipEncoder().encodeBytes(archive);
}

Uint8List pdf(List<String> pages) {
  final data = StringBuffer('%PDF-1.4\n');
  final children = [
    for (final (i, _) in pages.indexed) '${4 + i * 2} 0 R',
  ].join(' ');
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Count ${pages.length} /Kids [$children] >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    for (final (i, text) in pages.indexed) ...[
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 300] /Resources << /Font << /F1 3 0 R >> >> /Contents ${5 + i * 2} 0 R >>',
      () {
        final ops = 'BT /F1 12 Tf 10 150 Td ($text) Tj ET';
        return '<< /Length ${ops.length} >>\nstream\n$ops\nendstream';
      }(),
    ],
  ];
  final offsets = <int>[];
  for (final (i, body) in objects.indexed) {
    offsets.add(data.length);
    data.writeln('${i + 1} 0 obj\n$body\nendobj');
  }
  final start = data.length;
  data.writeln('xref\n0 ${objects.length + 1}\n0000000000 65535 f ');
  for (final n in offsets) {
    data.writeln("${n.toString().padLeft(10, '0')} 00000 n ");
  }
  data.writeln(
    'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n$start\n%%EOF',
  );
  return utf8.encode(data.toString());
}

Future<Data> call(List<AgentTool> tools, String name, Data args) async =>
    jsonDecode(await tools.singleWhere((t) => t.name == name).execute(args));

class _Picker extends FilePicker {
  _Picker(this.files);
  final List<PlatformFile> files;
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async => FilePickerResult(files);
}

void main() {
  test('选中文档只进入本轮，截断不拆 UTF-16 字符，不能通过额外参数越权读取', () async {
    final source = '${'a' * 2999}🚉隐藏正文';
    final doc = SelectedDocument.parse('md', utf8.encode(source));
    final session = ChatSession('term');
    final input = TurnInput.prepare(
      session: session,
      input: '解释这份资料',
      profiles: AiProfiles([]),
      files: [
        (name: 'note.md', content: doc, image: null, mime: null, view: null),
      ],
      disabled: {},
      notice: fail,
    )!;
    input.recordQuestion(reviewOrigin: 'origin');
    expect(input.content, contains('note.md'));
    expect(input.content, isNot(contains('隐藏正文')));
    expect(jsonEncode(session.toJson()), isNot(contains('隐藏正文')));
    expect(input.canResearch, isFalse);
    expect(input.decision.memory, isFalse);
    expect(input.decision.schedule, isTrue);
    var active = true;
    final tools = input.fileTools(() => active);
    final first = await call(tools, 'read_file', {'file': 1});
    expect(first['items'].single['text'], 'a' * 2999);
    final next = await call(tools, 'read_file', {
      'file': 1,
      ...first['next'] as Data,
    });
    expect(next['items'].single['text'], '🚉隐藏正文');
    for (final args in <Data>[
      {'file': 1, 'offset': 3000},
      {'file': 1, 'part': 0},
      {'file': 1, 'part': 9},
      {'file': 1, 'path': '../other.txt'},
      {'file': 2},
      {'file': '1'},
    ]) {
      expect(await call(tools, 'read_file', args), contains('error'));
    }
    final pending = call(tools, 'search_file', {'file': 1, 'query': '隐藏'});
    active = false;
    expect(await pending, contains('error'));
    expect(await call(tools, 'read_file', {'file': 1}), contains('error'));
    final edited = TurnInput.prepare(
      session: session,
      input: '',
      profiles: AiProfiles([]),
      files: input.attachments,
      disabled: {},
      notice: fail,
      edit: MessageEdit.fromMessage(session, session.messages.last),
    )!;
    expect(edited.fileTools(() => true), isEmpty);
  });

  test('源代码只当文本，查找忽略大小写并按字面匹配、保留实际行号', () async {
    final doc = SelectedDocument.parse(
      'dart',
      utf8.encode('\n\nList<T> a = []; // .* \nother\n'),
    );
    final tools = selectedFileTools([doc], () => true);
    for (final q in ['list<T>', '.*']) {
      final matches = (await call(tools, 'search_file', {
        'file': 1,
        'query': q,
      }))['matches'];
      expect(matches.single['source'], 3);
    }
    expect(
      (await call(tools, 'search_file', {
        'file': 1,
        'query': 'other.*',
      }))['matches'],
      isEmpty,
    );
  });

  test('附件概览仅显示当前选择的有界片段和原始位置，撤权后不可访问', () async {
    final pages = List.generate(53, (i) => 'Field ${i + 1} ${'x' * 130}');
    pages[1] = '';
    final doc = SelectedDocument.parse('pdf', pdf(pages));
    final other = SelectedDocument.parse(
      'md',
      utf8.encode('other-not-requested'),
    );
    var active = true;
    final tools = selectedFileTools([other, doc], () => active);
    final first = await call(tools, 'read_file', {
      'file': 2,
      'view': 'overview',
    });
    expect(first['view'], 'overview');
    expect(first['unit'], '页');
    final items = first['items'] as List;
    expect(items.length, inInclusiveRange(3, 52));
    expect(items.first['source'], 1);
    expect(items[1]['source'], 2);
    expect(items[1]['excerpt'], '');
    expect(items[2]['excerpt'], contains('Field 3'));
    expect(items.first['chars'], greaterThan(items.first['excerpt'].length));
    expect(
      items.map((p) => p['excerpt']).join().length,
      lessThanOrEqualTo(3000),
    );
    expect(jsonEncode(first), isNot(contains('other-not-requested')));
    final last = await call(tools, 'read_file', {
      'file': 2,
      ...first['next'] as Data,
    });
    expect(last['items'].last['source'], 53);
    expect(last, isNot(contains('next')));
    final detail = await call(tools, 'read_file', {'file': 2, 'part': 3});
    expect(detail['items'].first['text'], doc[2].text);
    expect(detail['items'], hasLength(1), reason: 'PDF 只读请求的物理页，批内不要重复带出后续页');
    expect(detail['next'], {'part': 4, 'offset': 0});
    for (final extra in [
      {'view': 'overview', 'offset': 3},
      {'view': 'unknown'},
      {'view': 42},
    ]) {
      expect(
        await call(tools, 'read_file', {'file': 2, ...extra}),
        contains('error'),
      );
    }
    active = false;
    expect(
      await call(tools, 'read_file', {'file': 2, 'view': 'overview'}),
      contains('error'),
    );
  });

  test('PDF 在独立 isolate 按页取真实文字，失效或无文字层时不返回内容', () async {
    final bytes = pdf(['Trip 27', 'Route 37']);
    final doc = await extractSelection('pdf', bytes, () => true);
    expect(doc!.length, 2);
    final tools = selectedFileTools([doc], () => true);
    final result = await call(tools, 'read_file', {'file': 1, 'part': 2});
    expect(result['items'].single['source'], 2);
    expect(result['items'].single['text'], contains('Route 37'));
    expect(await extractSelection('pdf', bytes, () => false), isNull);
    expect(
      () => SelectedDocument.parse('pdf', pdf([''])),
      throwsA(isA<DocumentException>()),
    );
  });

  test('Word 保留段号和同段富文本，拒绝 ZIP 路径、DTD、超限和伪装格式', () {
    const path = 'word/document.xml';
    const body =
        '<w:document xmlns:w="urn:test"><w:body><w:p/><w:p><w:r><w:t>小</w:t></w:r><w:r><w:t>雪&amp;风</w:t></w:r></w:p></w:body></w:document>';
    final doc = SelectedDocument.parse('docx', pack({path: body}));
    expect(doc[0].text, '小雪&风');
    expect(doc[0].source, 2);
    for (final bytes in [
      pack({path: body, '../evil': 'bad'}),
      pack({
        path:
            '<!DOCTYPE foo [ <!ENTITY xxe SYSTEM "file:///etc/passwd"> ]>$body',
      }),
      Uint8List(maxDocumentBytes + 1),
      utf8.encode('bad'),
    ]) {
      expect(
        () => SelectedDocument.parse('docx', bytes),
        throwsA(isA<DocumentException>()),
      );
    }
    expect(
      () => SelectedDocument.parse('txt', Uint8List.fromList([255])),
      throwsA(isA<DocumentException>()),
    );
    expect(
      () => SelectedDocument.parse('exe', utf8.encode('anything')),
      throwsA(isA<DocumentException>()),
    );
  });

  test('Excel 按关系绑定工作表，保留稀疏行和列，仅返回可见数据及公式缓存', () async {
    final doc = SelectedDocument.parse(
      'xlsx',
      pack({
        'xl/_rels/workbook.xml.rels':
            '<Relationships><Relationship Id="ref" Target="/xl/worksheets/s3.xml"/></Relationships>',
        'xl/workbook.xml':
            '<workbook xmlns:r="urn:id"><sheets><sheet name="不可见" state="hidden" r:id="other"/><sheet name="记录" r:id="ref"/></sheets></workbook>',
        'xl/sharedStrings.xml': '<sst><si><t>地区</t></si></sst>',
        'xl/worksheets/s3.xml':
            '''<worksheet><cols><col min="4" max="4" hidden="1"/></cols>
        <sheetData>
          <row r="4"><c r="A4" t="s"><v>0</v></c><c r="C4" t="inlineStr"><is><t>重量</t></is></c></row>
          <row r="8"><c r="C8"><f>external()</f><v>6.2</v></c><c r="D8"><v>97</v></c></row>
          <row r="9" hidden="1"><c r="C9"><v>58</v></c></row>
        </sheetData></worksheet>''',
      }),
    );
    expect(doc.length, 2);
    expect(doc[0].cells, ['地区', '', '重量']);
    expect(doc[1].cells, ['', '', '6.2', '']);
    expect(doc[1].source, 8);
    final tools = selectedFileTools([doc], () => true);
    final stats = await call(tools, 'file_stats', {'file': 1, 'column': 3});
    expect(stats['sheet'], '记录');
    expect(stats['sum'], 6.2);
    expect(stats['nonNumeric'], 1);
  });

  test('CSV 引号换行和随机数值统计不混列，不执行公式', () async {
    final rows = List.generate(19, (i) => (i * 31 + 7) % 43 - 21);
    final doc = SelectedDocument.parse(
      'csv',
      utf8.encode(
        [
          'A,B',
          '"north,\nwest",12.5',
          for (final (i, n) in rows.indexed) 'r$i,$n',
          'end,=SUM(B2:B6)',
          'empty,',
        ].join('\r\n'),
      ),
    );
    expect(doc[1].cells, ['north,\nwest', '12.5']);
    final stats = await call(
      selectedFileTools([doc], () => true),
      'file_stats',
      {'file': 1, 'column': 2},
    );
    expect(stats['sum'], 12.5 + rows.reduce((a, b) => a + b));
    expect(stats['count'], rows.length + 1);
    expect(stats['missing'], 1);
    expect(stats['nonNumeric'], 2);
  });

  test('实际选择入口使用所选文件的真实长度，外部粘贴保留 64KB 上限', () async {
    final dir = await Directory.systemTemp.createTemp('guga-file-');
    addTearDown(() => dir.delete(recursive: true));
    final text = File('${dir.path}/rows.txt');
    await text.writeAsString('a' * 70000);
    FilePicker.platform = _Picker([
      PlatformFile(name: 'rows.txt', size: 1, path: text.path),
    ]);
    final accepted = <ChatAttachment>[], notices = <String>[];
    Future<void> select(bool external) => pickChatFiles(
      external: external,
      remaining: 1,
      active: () => true,
      onFile: accepted.add,
      notice: notices.add,
    );
    await select(true);
    expect(accepted, isEmpty);
    expect(notices.single, contains('64 KB'));
    await select(false);
    if (aiBuiltinEnabled) {
      expect(accepted.single.content, isA<SelectedDocument>());
    } else {
      expect(accepted, isEmpty);
    }
  });
}
