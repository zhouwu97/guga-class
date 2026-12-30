import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/files/document.dart';

import 'ai_file_tools_test.dart' show pdf;

// 由 PyMuPDF 新建。允许复制的样例只含两行自制文字，另两份仅含空白页。
// 仅保留文件，不保存生成时随机设置的密码。
Uint8List _sample(String name) =>
    File('test/fixtures/pdf_access/$name.pdf').readAsBytesSync();

Matcher _refused(String message) => throwsA(
  isA<DocumentException>().having((e) => e.message, '提示', contains(message)),
);

void main() {
  test('免密且允许复制的 PDF 逐页读出中文，打印权限与复制权限互不替代', () async {
    final contents = _sample('copy');
    final doc = (await extractSelection('pdf', contents, () => true))!;
    expect(doc.length, 2);
    expect(doc[0].source, 1);
    expect(doc[0].text.trim(), '第一页示例');
    expect(doc[1].source, 2);
    expect(doc[1].text.trim(), '第二页说明');
    expect(await extractSelection('pdf', contents, () => false), isNull);
  });

  test('仅允许打印或需要密码的 PDF 在提取正文前拒绝，给出不同提示', () async {
    for (final (name, reason) in [('print_only', '禁止复制'), ('locked', '需要密码')]) {
      final bytes = _sample(name);
      expect(() => SelectedDocument.parse('pdf', bytes), _refused(reason));
      await expectLater(
        extractSelection('pdf', bytes, () => true),
        _refused(reason),
      );
    }
  });

  test('无法验证权限、损坏或超限的 PDF 不交付内容', () {
    final invalid = latin1.encode(
      latin1
          .decode(pdf(['test']))
          .replaceFirst('/Root 1 0 R >>', '/Root 1 0 R /Encrypt 999 0 R >>'),
    );
    expect(() => SelectedDocument.parse('pdf', invalid), _refused('无法确认'));
    expect(
      () => SelectedDocument.parse('pdf', utf8.encode('invalid')),
      _refused('损坏'),
    );
    expect(
      () => SelectedDocument.parse('pdf', pdf(List.filled(201, 'p'))),
      _refused('200 页'),
    );
    expect(
      () => SelectedDocument.parse('pdf', Uint8List(maxDocumentBytes + 1)),
      _refused('8 MB'),
    );
    expect(
      SelectedDocument.parse('pdf', pdf(List.filled(200, 'p'))).length,
      200,
    );
  });
}
