import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:path_provider/path_provider.dart';

import 'app_info.dart';
import 'edition.dart';

enum ErrorKind {
  ai('AI', '对话没有完成'),
  app('程序', '程序出错'),
  watch('手表', '手表没有连上'),
  update('更新', '更新没成功');

  const ErrorKind(this.label, this.title);
  final String label;

  /// 没有写明是哪件事时用的标题。
  final String title;
}

/// 一条错误：[title] 是哪件事没成功，[message] 是原因，[detail] 给开发者看。
/// 连续出现的同一个错误合成一条，[count] 是次数，[at] 是最近一次，
/// [version] 是最近一次出错时的咕嘎版本。
class ErrorEntry {
  const ErrorEntry({
    required this.at,
    required this.kind,
    required this.message,
    String title = '',
    this.detail = '',
    this.version = '',
    this.count = 1,
  }) : _title = title;
  final DateTime at;
  final ErrorKind kind;
  final String message, detail, version, _title;
  final int count;

  String get title => _title.isEmpty ? kind.title : _title;

  Map<String, Object> toJson() => {
    'at': at.millisecondsSinceEpoch,
    'kind': kind.name,
    if (_title.isNotEmpty) 'title': _title,
    'message': message,
    if (version.isNotEmpty) 'version': version,
    if (detail.isNotEmpty) 'detail': detail,
    if (count > 1) 'count': count,
  };

  static ErrorEntry? read(Object? row) {
    if (row case {
      'at': final int at,
      'kind': final String name,
      'message': final String message,
    }) {
      final kind = ErrorKind.values.where((k) => k.name == name).firstOrNull;
      if (kind == null) return null;
      final detail = row['detail'], count = row['count'];
      final title = row['title'], version = row['version'];
      return ErrorEntry(
        at: DateTime.fromMillisecondsSinceEpoch(at),
        kind: kind,
        title: title is String ? title : '',
        message: message,
        version: version is String ? version : '',
        detail: detail is String ? detail : '',
        count: count is int && count > 0 ? count : 1,
      );
    }
    return null;
  }
}

/// 开发者模式里的错误日志。只存在本机，最多留 [limit] 条，不联网。
/// 不记密钥、聊天内容和图片：聊天相关的地方只交来本机写好的原因，
/// 异常里可能夹带的原文由 [describe] 去掉。
class ErrorLog extends ChangeNotifier {
  static final instance = ErrorLog();

  static const limit = 300;

  static const version = '$appVersion（$appBuild）${fullEdition ? '完整版' : '商店版'}';

  List<ErrorEntry> _entries = [];
  List<ErrorEntry> get entries => List.unmodifiable(_entries);

  /// 清空的时间。原生记着的旧错误早于它就不再收回来。
  int _cleared = 0;

  /// 没有调用 [open] 时只留在内存里，测试不碰磁盘。
  File? _file;
  bool _writing = false, _dirty = false, _telling = false;
  final _secrets = <String>{};

  /// 登记用户填过的密钥，写入前按原文抹掉。
  void hide(Iterable<String> secrets) =>
      _secrets.addAll(secrets.where((s) => s.length >= 6));

  /// 接管没有处理的程序错误，原有的处理照常进行。
  void capture() {
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      // 图片加载失败等由界面自己兜底的错误标成了 silent。
      if (!details.silent) {
        report(
          ErrorKind.app,
          details.exception,
          details.stack,
          title:
              const {
                'widgets library',
                'rendering library',
              }.contains(details.library)
              ? '界面显示出错'
              : '',
          where: details.context?.toDescription(),
        );
      }
      previous?.call(details);
    };
    final dispatcher = PlatformDispatcher.instance, before = dispatcher.onError;
    dispatcher.onError = (error, stack) {
      report(ErrorKind.app, error, stack);
      return before?.call(error, stack) ?? false;
    };
  }

  Future<void> open([File? file]) async {
    try {
      final target =
          file ??
          File(
            '${(await getApplicationSupportDirectory()).path}/error-log.json',
          );
      if (await target.exists()) {
        try {
          final saved = jsonDecode(await target.readAsString());
          if (saved case {'entries': final List rows}) {
            _entries = [
              ..._entries,
              for (final row in rows) ?ErrorEntry.read(row),
            ].take(limit).toList();
            if (saved['cleared'] case final int at) _cleared = at;
          }
        } on FormatException {
          // 上次没写完就从头记，不影响使用。
        }
      }
      _file = target;
      _tell();
      if (_dirty) unawaited(_save());
    } catch (_) {
      // 日志自己出错不能再报错。
    }
  }

  /// [at] 用于补记原生那边早先发生的错误，已经记过或已清空的不重复记。
  void add(
    ErrorKind kind,
    String message, {
    String title = '',
    String detail = '',
    DateTime? at,
  }) {
    final text = _clean(message, 300), more = _clean(detail, 3000);
    final entry = ErrorEntry(
      kind: kind,
      at: at ?? DateTime.now(),
      title: title,
      message: text,
    );
    if (text.isEmpty) return;
    if (at != null &&
        (at.millisecondsSinceEpoch <= _cleared ||
            _entries.any(
              (e) => e.kind == kind && e.message == text && !e.at.isBefore(at),
            ))) {
      return;
    }
    // 界面错误会每帧重复，几种错误也可能交替出现。
    final same = _entries
        .take(10)
        .toList()
        .indexWhere(
          (e) =>
              e.kind == kind &&
              e.title == entry.title &&
              e.message == text &&
              e.detail == more,
        );
    final old = same < 0 ? null : _entries.removeAt(same);
    _entries.insert(
      0,
      ErrorEntry(
        at: entry.at,
        kind: kind,
        title: title,
        message: text,
        detail: more,
        version: version,
        count: (old?.count ?? 0) + 1,
      ),
    );
    if (at != null) _entries.sort((a, b) => b.at.compareTo(a.at));
    if (_entries.length > limit) _entries.removeRange(limit, _entries.length);
    _changed();
  }

  /// 记一个异常。[message] 是给人看的原因，不写就按异常的种类写。
  void report(
    ErrorKind kind,
    Object error,
    StackTrace? stack, {
    String title = '',
    String? message,
    String? where,
  }) {
    final cause = describe(error), reason = message ?? _plain(error);
    add(
      kind,
      reason,
      title: title,
      detail: [
        if (reason != cause) cause,
        ?where,
        if (stack != null) _top(stack),
      ].join('\n'),
    );
  }

  void clear() {
    _entries = [];
    _cleared = DateTime.now().millisecondsSinceEpoch;
    _changed();
  }

  /// 异常的说明。解析失败会附上正在解析的原文，可能是聊天内容，只留原因。
  static String describe(Object error) => switch (error) {
    FormatException(:final message) => 'FormatException: $message',
    PlatformException(:final code, :final message) =>
      message == null ? code : '$message（$code）',
    JsonUnsupportedObjectError() => 'JsonUnsupportedObjectError',
    _ => '$error',
  };

  /// 常见的几种换成看得懂的话，其余用异常说明的第一行；原来的说明仍留在详情里。
  static String _plain(Object error) => switch (error) {
    HandshakeException() => '无法建立安全连接',
    SocketException() => '网络连不上',
    TimeoutException() => '等待超时',
    HttpException(:final message) => '服务器没有正常回应（$message）',
    FormatException() => '收到的内容无法解析',
    FileSystemException() => '文件读写失败',
    _ => describe(error).split('\n').first,
  };

  static String _top(StackTrace stack) =>
      '$stack'.trimRight().split('\n').take(14).join('\n');

  /// 不认识的密钥也常以这几种样子出现；网址里的参数一律不留。
  static final _tokens = [
    RegExp(r'\b(?:sk|tvly|pk|key)-[A-Za-z0-9_-]{6,}'),
    RegExp(r'(?<=\bBearer\s+)\S+', caseSensitive: false),
    RegExp(r'(?<=https?://[^\s?#]*)[?#][^\s,)]*'),
    RegExp(r'(?<=https?://)[^\s/@]+@'),
  ];

  String _clean(String value, int max) {
    var text = value.trim();
    // 先截到够用的长度，再逐个替换。
    if (text.length > max * 4) text = text.substring(0, max * 4);
    for (final secret in _secrets) {
      text = text.replaceAll(secret, '***');
    }
    for (final token in _tokens) {
      text = text.replaceAll(token, '***');
    }
    return text.length > max ? '${text.substring(0, max)}…' : text;
  }

  void _changed() {
    _tell();
    unawaited(_save());
  }

  /// 出错时可能正在构建界面，等这一段做完再通知。
  void _tell() {
    if (_telling) return;
    _telling = true;
    scheduleMicrotask(() {
      _telling = false;
      notifyListeners();
    });
  }

  /// 同时只有一次写入，期间的新错误合并到下一次。
  Future<void> _save() async {
    _dirty = true;
    final file = _file;
    if (file == null || _writing) return;
    _writing = true;
    try {
      while (_dirty) {
        _dirty = false;
        await file.parent.create(recursive: true);
        final temp = File('${file.path}.tmp');
        await temp.writeAsString(
          jsonEncode({
            'cleared': _cleared,
            'entries': [for (final e in _entries) e.toJson()],
          }),
          flush: true,
        );
        await temp.rename(file.path);
      }
    } catch (_) {
      // 存不下就只留在内存里。
    } finally {
      _writing = false;
    }
  }
}
