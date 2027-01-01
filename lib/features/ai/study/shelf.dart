import 'dart:convert';
import 'dart:io';

import 'package:uuid/uuid.dart';

import 'course.dart';
import 'sample.dart';

/// 同名、同题也不能沿用其他轮次的回答。缓存随消息释放，首轮记录随会话加密保存。
class StudyShelf {
  final _books = Expando<Map<int, ({String source, StudyBook book})>>();

  final _active = Expando<String>();

  void refreshPages(Iterable<Map<String, dynamic>> messages) {
    for (final message in messages) {
      if (message['studyPages'] == null) continue;
      final books = _books[message];
      if (books == null) continue;
      for (final item in books.values) {
        item.book.refreshPages();
      }
    }
  }

  String? activeQuestion(Map<String, dynamic> message) {
    final selected = _active[message];
    if (selected != null) return selected;
    final books = _books[message];
    if (books == null) return null;
    StudyQuestion? visible;
    for (final item in books.values) {
      final current = item.book.visibleQuestion?.call();
      if (current == null) continue;
      // 并排有多道题时，没有唯一指向，等用户明确点选。
      if (visible != null) return null;
      visible = current;
    }
    return visible?.prompt;
  }

  StudyBook? book(
    Map<String, dynamic> message,
    String source,
    int index,
    void Function() save,
  ) {
    final items = _books[message] ??= {};
    final cached = items[index];
    if (cached != null && cached.source == source) return cached.book;
    final course = StudyCourse.parse(source);
    if (course == null) return null;
    final body = message['content'];
    final checked = body is String
        ? readStudyCheck(body, message['studyCheck'])?.elementAtOrNull(index)
        : null;
    if (message['interrupted'] == true && checked == null) return null;
    final key = const Uuid().v5(
      Namespace.url.value,
      'study/$index/${source.trim()}',
    );
    final progress = message['studyProgress'];
    final book = StudyBook(
      course,
      unchecked: checked == false,
      saved: progress is Map ? progress[key] : null,
      onQuestion: (q) {
        _active[message] = q?.prompt;
      },
      onSave: (value) {
        final old = message['studyProgress'];
        message['studyProgress'] = {if (old is Map) ...old, key: value};
        save();
      },
    );
    items[index] = (source: source, book: book);
    return book;
  }

  final _demos = <(String, bool), StudyBook>{};
  Future<void> _tail = Future.value();

  /// 离线示例不创建聊天记录，只保存题号对应的选项和勾选状态。
  Future<StudyBook> demo({
    required String workspace,
    required bool temporary,
    required Future<Directory> Function() directory,
    required void Function() failed,
  }) async {
    final scope = (workspace, temporary);
    if (_demos[scope] case final book?) return book;
    if (temporary) return _demos[scope] = StudyBook(sampleCourse);
    final root = await directory();
    final key = const Uuid().v5(Namespace.url.value, 'hf-course-v1/$workspace');
    final file = File('${root.path}/$key.study');
    Object? saved;
    if (await file.exists()) {
      saved = jsonDecode(await file.readAsString());
      if (saved is! List) throw const FormatException();
    }
    return _demos[scope] ??= StudyBook(
      sampleCourse,
      saved: saved,
      onSave: (value) {
        _tail = _tail
            .then<void>((_) async {
              await root.create(recursive: true);
              final pending = File('${file.path}.tmp');
              await pending.writeAsString(jsonEncode(value), flush: true);
              await pending.rename(file.path);
            })
            .catchError((Object _) => failed());
      },
    );
  }
}
