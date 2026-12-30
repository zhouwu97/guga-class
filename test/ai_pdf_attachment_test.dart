import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart' show AiEndpointException;
import 'package:guga_schedule/ai_settings.dart';
import 'package:guga_schedule/edition.dart';
import 'package:guga_schedule/features/ai/files/document.dart';
import 'package:guga_schedule/features/ai/files/picker.dart';
import 'package:guga_schedule/features/ai/files/pdf_preview.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/turn_input.dart';

import 'ai_file_tools_test.dart' show call, pdf;

class _Files extends FilePicker {
  _Files(this.files);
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

Uint8List _frame(int id) => Uint8List.fromList([255, 216, 255, id, 255, 217]);

ChatAttachment _file(String name, SelectedDocument doc) =>
    (name: name, content: doc, view: null, image: null, mime: null);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('扫描件默认拒绝，主动选页仍需复制权限且不能空选', () async {
    final empty = pdf(['', '']);
    final refused = throwsA(isA<DocumentException>());
    await expectLater(extractSelection('pdf', empty, () => true), refused);
    final scan = (await extractSelection(
      'pdf',
      empty,
      () => true,
      allowImageOnly: true,
    ))!;
    expect(scan.imageOnly, isTrue);
    expect(() => scan.withPageImages({}), refused);
    for (final name in ['print_only', 'locked']) {
      final data = File('test/fixtures/pdf_access/$name.pdf').readAsBytesSync();
      await expectLater(
        extractSelection('pdf', data, () => true, allowImageOnly: true),
        refused,
      );
    }
  });

  test('非聊天入口、未支持平台和资料库不交付 PDF 原件，文字解析行为不变', () async {
    final dir = await Directory.systemTemp.createTemp('guga-pages-');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File(
      '${dir.path}/notes.pdf',
    ).writeAsBytes(pdf(['note']));
    FilePicker.platform = _Files([
      PlatformFile(name: 'notes.pdf', size: 1, path: file.path),
    ]);
    for (final (external, library, target) in [
      (true, false, TargetPlatform.android),
      (false, true, TargetPlatform.android),
      (false, false, TargetPlatform.iOS),
      if (!fullEdition) (false, false, TargetPlatform.android),
    ]) {
      debugDefaultTargetPlatformOverride = target;
      final accepted = <ChatAttachment>[];
      final errors = <String>[];
      await pickChatFiles(
        external: external,
        documentsOnly: library,
        remaining: 7,
        active: () => true,
        onFile: accepted.add,
        notice: errors.add,
        choosePdfPages: (_, _, _) async => fail('不应打开选页'),
      );
      if (fullEdition && !external) {
        expect(
          (accepted.single.content as SelectedDocument).pageImages,
          isEmpty,
        );
        expect(errors, isEmpty);
      } else {
        expect(accepted, isEmpty);
        expect(errors.single, contains('仅支持文本'));
      }
    }
  });

  if (!fullEdition) return;

  TurnInput prepareOrder(List<ChatAttachment> files) => TurnInput.prepare(
    session: ChatSession('term'),
    input: '比较文档 1、2',
    profiles: AiProfiles([]),
    files: files,
    disabled: {},
    notice: fail,
  )!;

  test('文档顺序 · 整份扫描排在可查正文前，预读、正文、气泡和工具各有明确对应', () async {
    final scan = SelectedDocument.parse(
      'pdf',
      pdf(['', '']),
      allowImageOnly: true,
    ).withPageReader((n) async => _frame(n));
    final doc = SelectedDocument.parse('pdf', pdf(['second-note']));
    final input = prepareOrder([_file('a.pdf', scan), _file('b.pdf', doc)])
      ..approveFullPdfText();
    final body = input.content as String;
    final dir = jsonDecode(body.split('\n').last) as List;
    expect(dir.map((d) => (d['document'], d['file'], d['name'])), [
      (1, 2, 'a.pdf'),
      (2, 1, 'b.pdf'),
    ]);
    expect(dir.first['imagesOnly'], isTrue);
    final read = input.pdfReading!;
    final pre = read
        .batches(capacity: 32000, maxBatches: 8, question: input.question)
        .single;
    final rendered = await pre.render(() {}, null);
    final parts = rendered.messages.last['content'] as List;
    expect(parts.first['text'], contains('[[2,1],[2,2]]'));
    expect(parts.skip(1).map((p) => p['image_url']['url']), [
      for (final i in [1, 2])
        'data:image/jpeg;base64,${base64Encode(_frame(i))}',
    ]);
    for (final text in [read.direct(32000)!, parts.first['text'] as String]) {
      final pages = jsonDecode(text.split('\n').last) as List;
      expect(pages.map((p) => (p['document'], p['file'], p['page'])), [
        (2, 1, 1),
        (1, 2, 1),
        (1, 2, 2),
      ]);
      expect(
        text.split('\n').firstWhere((s) => s.contains('document')),
        contains('文档序号'),
      );
    }
    // 文档号来自本地映射，预读回包不能改写。缺图报错对用户显示原文档号。
    String reply({required bool seen}) => jsonEncode({
      'pages': [
        for (final pair in pre.pages)
          {
            'file': pair.first,
            'page': pair.last,
            'document': 99,
            'note': '记录',
            'imageRead': seen && pair.first == 2,
          },
      ],
    });
    final checked = pre.checkedNotes(reply(seen: true), '预读');
    final notes = jsonDecode(read.notes(checked).split('\n').last) as List;
    expect(notes.map((n) => (n['document'], n['file'], n['page'])), [
      (2, 1, 1),
      (1, 2, 1),
      (1, 2, 2),
    ]);
    final firstPage = throwsA(
      isA<AiEndpointException>().having(
        (e) => e.message,
        'message',
        contains('文件 1 第 1 页'),
      ),
    );
    expect(() => pre.checkedNotes(reply(seen: false), '预读'), firstPage);
    final unreadable = prepareOrder([
      _file('a.pdf', scan.withPageReader((_) async => null)),
      _file('b.pdf', doc),
    ])..approveFullPdfText();
    await expectLater(
      unreadable.pdfReading!
          .batches(
            capacity: 32000,
            maxBatches: 8,
            question: unreadable.question,
          )
          .single
          .render(() {}, null),
      firstPage,
    );
    final tools = input.fileTools(() => true);
    expect(
      (await call(tools, 'read_file', {'file': 1}))['items'].single['text'],
      contains('second-note'),
    );
    expect(await call(tools, 'read_file', {'file': 2}), contains('error'));
    input.recordQuestion(reviewOrigin: null);
    expect(
      pdfScopeLabel(input.session.messages.single),
      '文档 1 · 整份图文 · 全 2 页\n文档 2 · 全部正文 · 全 1 页',
    );
  });

  test('文档顺序 · 手选纯扫描和同名 PDF 的同一页不混淆，普通图片不占文档序号', () async {
    final scan = SelectedDocument.parse(
      'pdf',
      pdf(['', '', '']),
      allowImageOnly: true,
    ).withPageImages({2: _frame(1)});
    final doc = SelectedDocument.parse(
      'pdf',
      pdf(['private-first', 'private-last']),
    ).withPageImages({2: _frame(3)});
    final input = prepareOrder([
      _file('same.pdf', scan),
      (
        name: 'snapshot.jpg',
        content: null,
        image: _frame(2),
        mime: 'jpeg',
        view: null,
      ),
      _file(
        'other.txt',
        SelectedDocument.parse('txt', utf8.encode('private-plain')),
      ),
      _file('same.pdf', doc),
    ]);
    final content = input.content as List;
    final text = content.first['text'] as String;
    final rows = text
        .split('\n')
        .where((s) => s.startsWith('[{'))
        .map(jsonDecode)
        .toList();
    final directory = rows.first as List;
    expect(directory.map((d) => (d['document'], d['file'], d['name'])), [
      (1, null, 'same.pdf'),
      (2, 1, 'other.txt'),
      (3, 2, 'same.pdf'),
    ]);
    expect(directory.first, {
      'document': 1,
      'name': 'same.pdf',
      'imagesOnly': true,
    });
    expect(
      (rows.last as List).map((d) => (d['image'], d['document'], d['page'])),
      [(1, 1, 2), (2, null, null), (3, 3, 2)],
    );
    expect(text, isNot(contains('private-')));
    expect(content.skip(1).map((p) => p['image_url']['url']), [
      for (final n in [1, 2, 3])
        'data:image/jpeg;base64,${base64Encode(_frame(n))}',
    ]);
    final tools = input.fileTools(() => true);
    for (final (n, key) in [(1, 'private-plain'), (2, 'private-first')]) {
      expect(
        (await call(tools, 'read_file', {'file': n}))['items'].first['text'],
        contains(key),
      );
    }
    expect(await call(tools, 'read_file', {'file': 3}), contains('error'));
    input.approveFullPdfText();
    final pages =
        jsonDecode(input.pdfReading!.direct(32000)!.split('\n').last) as List;
    expect(pages.map((row) => (row['document'], row['file'])), [
      (3, 2),
      (3, 2),
    ]);
  });

  test('文档顺序 · 两份同名可读文档选同一页，图与各自文字分别对应', () async {
    final input = prepareOrder([
      for (final n in [1, 2])
        _file(
          'same.pdf',
          SelectedDocument.parse(
            'pdf',
            pdf(['text-$n']),
          ).withPageImages({1: _frame(n)}),
        ),
    ]);
    final parts = input.content as List;
    final text = parts.first['text'] as String;
    final sources = jsonDecode(text.split('\n').last) as List;
    expect(sources.map((p) => (p['document'], p['image'], p['page'])), [
      (1, 1, 1),
      (2, 2, 1),
    ]);
    final tools = input.fileTools(() => true);
    for (final n in [1, 2]) {
      final read = await call(tools, 'read_file', {'file': n});
      expect(read['items'].single['text'], contains('text-$n'));
      expect(parts[n]['image_url']['url'], endsWith(base64Encode(_frame(n))));
    }
  });

  test('文档顺序 · 仅手选扫描件无可查正文，目录不披露未选页', () {
    final input = prepareOrder([
      _file(
        'scan.pdf',
        SelectedDocument.parse(
          'pdf',
          pdf(['', '', '']),
          allowImageOnly: true,
        ).withPageImages({2: _frame(2)}),
      ),
    ])..approveFullPdfText();
    expect(input.pdfReading, isNull);
    expect(input.fileTools(() => true), isEmpty);
    final text = (input.content as List).first['text'] as String;
    expect(text, isNot(contains('read_file')));
    final rows = text
        .split('\n')
        .where((s) => s.startsWith('[{'))
        .map(jsonDecode);
    expect(rows, [
      [
        {'document': 1, 'name': 'scan.pdf', 'imagesOnly': true},
      ],
      [
        {'document': 1, 'name': 'scan.pdf', 'image': 1, 'page': 2},
      ],
    ]);
  });

  test('文档顺序 · 只有可查正文保持原目录与预读字段', () {
    final input = prepareOrder([
      _file('plain.txt', SelectedDocument.parse('txt', utf8.encode('other'))),
      _file('book.pdf', SelectedDocument.parse('pdf', pdf(['one']))),
    ])..approveFullPdfText();
    for (final text in [
      input.content as String,
      input.pdfReading!.direct(32000)!,
      input.pdfReading!
          .batches(capacity: 32000, maxBatches: 8, question: input.question)
          .single
          .text,
    ]) {
      expect(text, isNot(contains('document')));
      expect((jsonDecode(text.split('\n').last) as List).last['file'], 2);
    }
  });

  test('PDF 气泡 · 标注只跟原消息对象，同名文件、重开和重发不继承', () {
    final session = ChatSession('term')..provider = 'test';
    final scan = SelectedDocument.parse(
      'pdf',
      pdf(List.filled(47, '')),
      allowImageOnly: true,
    ).withPageReader((page) async => fail('生成标注不应读取图片'));
    const name = '资料.pdf';
    TurnInput prepare(SelectedDocument doc) => TurnInput.prepare(
      session: session,
      input: '说明材料',
      profiles: AiProfiles([]),
      files: [_file(name, doc)],
      disabled: {},
      notice: fail,
    )!;
    const label = '整份图文 · 全 47 页';
    prepare(scan)
      ..approveFullPdfText()
      ..recordQuestion(reviewOrigin: null);
    final first = session.messages.single;
    expect(pdfScopeLabel(first), label);
    expect(pdfScopeLabel({...first}), isNull);
    expect(originalInput(first), '说明材料\n[资料.pdf]');
    session.record('assistant', '回答');
    final text = SelectedDocument.parse('txt', utf8.encode('plain'));
    prepare(text).recordQuestion(reviewOrigin: null);
    expect(pdfScopeLabel(session.messages.last), isNull);
    expect(pdfScopeLabel(first), label);
    session.record('assistant', '新回答');
    final encoded = jsonEncode(session.toJson());
    expect(encoded, isNot(contains(label)));
    final restored = ChatSession.read(jsonDecode(encoded));
    expect(pdfScopeLabel(restored.messages.first), isNull);
  });

  test('整份图文 · 绑定原始快照，按需渲染，不挤占手选名额或写入文字副本', () async {
    const channel = MethodChannel('guga/pdf_preview');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final bytes = pdf(List.generate(47, (n) => 'sheet-$n'));
    final dir = await Directory.systemTemp.createTemp('guga-whole-');
    final file = await File('${dir.path}/notes.pdf').writeAsBytes(bytes);
    addTearDown(() async {
      await file.delete();
      await dir.delete();
    });
    final calls = <int>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.arguments['bytes'], bytes);
      expect(call.arguments['maxEdge'], 1440);
      final page = (call.arguments['pages'] as List).single as int;
      calls.add(page);
      return [_frame(page)];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    FilePicker.platform = _Files([
      PlatformFile(name: 'notes.pdf', size: bytes.length, path: file.path),
    ]);
    final accepted = <ChatAttachment>[];
    await pickChatFiles(
      external: false,
      remaining: 1,
      active: () => true,
      onFile: accepted.add,
      notice: fail,
      choosePdfPages: (raw, doc, limit) async {
        expect(limit, 0);
        expect(() => raw[0] = 0, throwsUnsupportedError);
        return const PdfPageSelection.all();
      },
    );
    final picked = accepted.single;
    expect(picked.pageCount, 0);
    expect(picked.fullPdfPageCount, 47);
    final doc = picked.wholePdf!;
    expect(doc.pageImages, isEmpty);
    expect(doc.textOnly.pageReader, isNull);
    expect(SelectedDocument.restore(doc.encode()).pageReader, isNull);
    expect(calls, isEmpty);
    await file.writeAsBytes(pdf(['changed']));
    expect(await doc.pageReader!(0), isNull);
    expect(await doc.pageReader!(48), isNull);
    expect(await doc.pageReader!(47), _frame(47));
    expect(calls, [47]);
  });

  test('选页随文件取消、过期或仅用文字，附件总数包含每张页图', () async {
    final dir = await Directory.systemTemp.createTemp('guga-pages-');
    addTearDown(() => dir.delete(recursive: true));
    final bytes = pdf(['', 'two', 'three']);
    final file = await File('${dir.path}/book.pdf').writeAsBytes(bytes);
    FilePicker.platform = _Files([
      PlatformFile(name: 'book.pdf', size: 1, path: file.path),
    ]);
    final accepted = <ChatAttachment>[];
    final errors = <String>[];
    var active = true;
    Future<void> choose(
      int remaining,
      Map<int, Uint8List>? result, {
      bool expire = false,
    }) => pickChatFiles(
      external: false,
      remaining: remaining,
      active: () => active,
      onFile: accepted.add,
      notice: errors.add,
      choosePdfPages: (original, doc, limit) async {
        expect(original, bytes);
        expect(doc[1].text, contains('two'));
        expect(limit, remaining > 3 ? 3 : remaining - 1);
        active = !expire;
        return result == null ? null : PdfPageSelection.manual(result);
      },
    );
    await choose(10, null);
    expect(accepted, isEmpty);
    await choose(2, {});
    expect(
      (accepted.removeLast().content as SelectedDocument).pageImages,
      isEmpty,
    );
    await choose(2, {1: _frame(1)});
    final attachment = accepted.removeLast();
    expect(attachment.image, isNull);
    expect(attachment.view, isNull);
    expect((attachment.content as SelectedDocument).pageImages, {1: _frame(1)});
    await choose(2, {1: _frame(1), 2: _frame(2)});
    expect(errors, hasLength(1));
    await choose(10, {2: _frame(2)}, expire: true);
    expect(accepted, isEmpty);
  });

  test('同一份原件最多三张且合计限 4 MiB，传入图和返回图均不可改写选页', () {
    final doc = SelectedDocument.parse('pdf', pdf(['a', 'b', 'c', 'd']));
    final supplied = {3: _frame(3), 1: _frame(1)};
    final grouped = doc.withPageImages(supplied);
    supplied[1]![3] = 99;
    supplied.clear();
    expect(grouped.pageImages.keys, [1, 3]);
    expect(grouped.pageImages[1], _frame(1));
    expect(() => grouped.pageImages[1]![0] = 0, throwsUnsupportedError);
    expect(() => grouped.pageImages.clear(), throwsUnsupportedError);
    expect(doc.pageImages, isEmpty);
    final large = Uint8List(4 * 1024 * 1024)
      ..setAll(0, [255, 216, 255])
      ..setAll(4 * 1024 * 1024 - 2, [255, 217]);
    for (final images in [
      {0: _frame(0)},
      {5: _frame(5)},
      {for (var i = 1; i <= 4; i++) i: _frame(i)},
      {1: large, 2: _frame(2)},
      {
        1: pdf(['raw']),
      },
    ]) {
      expect(
        () => doc.withPageImages(images),
        throwsA(isA<DocumentException>()),
      );
    }
  });

  test('混传图片时按附件位置编号，文件、每张页图和普通图片一起占用十个名额', () {
    final session = ChatSession('term')..provider = 'test';
    final doc = SelectedDocument.parse('pdf', pdf(['first', 'last']));
    final photo = (
      name: 'photo.jpg',
      content: null,
      image: _frame(9),
      mime: 'jpeg',
      view: (id: 'ordinary', width: 1, height: 1),
    );
    final files = <ChatAttachment>[
      _file('a.pdf', doc.withPageImages({2: _frame(2)})),
      photo,
      _file('b.pdf', doc.withPageImages({1: _frame(3), 2: _frame(4)})),
      for (var i = 0; i < 4; i++) _file('$i.pdf', doc),
    ];
    final notices = <String>[];
    TurnInput? prepare(List<ChatAttachment> selected) => TurnInput.prepare(
      session: session,
      input: '',
      profiles: AiProfiles([]),
      files: selected,
      disabled: {},
      notice: notices.add,
    );
    expect(prepare([...files, photo]), isNull);
    expect(notices, hasLength(1));
    final valid = prepare(files)!;
    final parts = valid.content as List;
    expect(parts.skip(1).map((part) => part['image_url']['url']), [
      for (final n in [2, 9, 3, 4])
        'data:image/jpeg;base64,${base64Encode(_frame(n))}',
    ]);
    expect(parts.first['text'], contains('{"image":2,"name":"photo.jpg"}'));
    expect(
      parts.first['text'],
      contains('{"image":3,"name":"b.pdf","page":1,"document":2}'),
    );
    valid.recordQuestion(reviewOrigin: 'test');
    expect(messageImages(session.messages.single), [photo.view]);
    expect(carriedImages(session, 'test'), [photo.view]);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(prepare(files), isNull);
  });

  test('发送按原页码对应选图，历史、跟问、重发、资料库均不含页图或原件', () async {
    final source = pdf(['layer1', 'layer2', 'layer3']);
    final original = SelectedDocument.parse('pdf', source);
    final grouped = original.withPageImages({3: _frame(3), 1: _frame(1)});
    final scan = SelectedDocument.parse(
      'pdf',
      pdf(['', '']),
      allowImageOnly: true,
    ).withPageImages({2: _frame(4)});
    final files = [_file('scan.pdf', scan), _file('book.pdf', grouped)];
    final session = ChatSession('term')..provider = 'test';
    TurnInput prepare(List<ChatAttachment> selected, {MessageEdit? edit}) =>
        TurnInput.prepare(
          session: session,
          input: '核对资料',
          profiles: AiProfiles([]),
          files: selected,
          disabled: {},
          notice: fail,
          edit: edit,
        )!;
    final input = prepare(files);
    expect(files.last.selectedPdfPages, [1, 3]);
    expect(() => files.last.selectedPdfPages.add(2), throwsUnsupportedError);
    final content = input.requestContent(visualization: false) as List;
    expect(content.skip(1).map((part) => part['image_url']['url']), [
      for (final n in [4, 1, 3])
        'data:image/jpeg;base64,${base64Encode(_frame(n))}',
    ]);
    final text = content.first['text'] as String;
    for (final (index, name, page) in [
      (1, 'scan.pdf', 2),
      (2, 'book.pdf', 1),
      (3, 'book.pdf', 3),
    ]) {
      expect(
        text,
        contains(
          jsonEncode({
            'image': index,
            'name': name,
            'page': page,
            'document': index == 1 ? 1 : 2,
          }),
        ),
      );
    }
    expect(text, isNot(contains('layer2')));
    expect(jsonEncode(content), isNot(contains(base64Encode(source))));
    final tools = input.fileTools(() => true);
    final read = await call(tools, 'read_file', {'file': 1, 'part': 2});
    expect(read['items'].single['text'], contains('layer2'));
    expect(await call(tools, 'read_file', {'file': 2}), contains('error'));
    expect(prepare([files.first]).fileTools(() => true), isEmpty);
    expect(grouped.encode(), original.encode());
    expect(SelectedDocument.restore(grouped.encode()).pageImages, isEmpty);
    input.recordQuestion(reviewOrigin: 'test');
    final saved = session.messages.last;
    expect(
      pdfScopeLabel(saved),
      '文档 1 · 仅页图 · 第 2 页\n文档 2 · 按需读取 · 共 3 页 · 页图第 1、3 页',
    );
    expect(saved['content'], '核对资料\n[scan.pdf]\n[book.pdf]');
    expect(saved['excludeFromReview'], isTrue);
    expect(saved['reviewTextLength'], '核对资料'.length);
    expect(messageImages(saved), isEmpty);
    expect(saved['hasImages'], isNull);
    expect(carriedImages(session, 'test'), isEmpty);
    final replay = prepare(
      files,
      edit: MessageEdit.fromMessage(session, saved),
    );
    expect(replay.fileTools(() => true), isEmpty);
    for (final item in [
      session.toJson(),
      replay.content,
      prepare([]).content,
    ]) {
      final record = jsonEncode(item);
      for (final secret in [
        'image_url',
        '页图第 1、3 页',
        'layer2',
        base64Encode(source),
        for (final n in [4, 1, 3]) base64Encode(_frame(n)),
      ]) {
        expect(record, isNot(contains(secret)));
      }
    }
    replay.recordQuestion(reviewOrigin: null);
    expect(pdfScopeLabel(session.messages.last), isNull);
  });
}
