import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_settings.dart';
import 'package:guga_schedule/edition.dart';
import 'package:guga_schedule/features/ai/files/document.dart';
import 'package:guga_schedule/features/ai/files/picker.dart';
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
        return result;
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
      contains('{"image":3,"name":"b.pdf","page":1}'),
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
        contains(jsonEncode({'image': index, 'name': name, 'page': page})),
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
        'layer2',
        base64Encode(source),
        for (final n in [4, 1, 3]) base64Encode(_frame(n)),
      ]) {
        expect(record, isNot(contains(secret)));
      }
    }
  });
}
