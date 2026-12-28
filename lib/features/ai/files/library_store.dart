import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'document.dart';
import 'library_text.dart';

const _vault = FlutterSecureStorage(
  aOptions: AndroidOptions(encryptedSharedPreferences: true),
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  ),
);
const _keyName = 'ai.library.key';

/// 只有这里给出的文字可以直接显示给用户。
class LibraryException implements Exception {
  const LibraryException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 资料库里一份文件的说明。正文另存，不进这里。
@immutable
class LibraryFile {
  const LibraryFile({
    required this.id,
    required this.name,
    required this.unit,
    required this.parts,
    required this.sheets,
    required this.chars,
    required this.digest,
    required this.version,
    required this.added,
    required this.updated,
    this.workspaceId,
    this.enabled = true,
  });

  final String id, name, unit, digest;
  final int parts, sheets, chars, version;

  /// 毫秒时间戳：首次存入和最近一次换版本。
  final int added, updated;

  /// 所属课表。null 为所有课表共用。
  final String? workspaceId;
  final bool enabled;

  String get extension {
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(dot + 1).toLowerCase() : '';
  }

  String get size => sheets > 0
      ? '$sheets 张表'
      : '$parts ${switch (unit) {
          '段落' => '段',
          '记录' => '行',
          _ => unit,
        }}';

  LibraryFile _copy({String? name, bool? enabled, ({String? id})? workspace}) =>
      LibraryFile(
        id: id,
        name: name ?? this.name,
        unit: unit,
        parts: parts,
        sheets: sheets,
        chars: chars,
        digest: digest,
        version: version,
        added: added,
        updated: updated,
        workspaceId: workspace == null ? workspaceId : workspace.id,
        enabled: enabled ?? this.enabled,
      );

  Map<String, dynamic> _json() => {
    'id': id,
    'name': name,
    'unit': unit,
    'parts': parts,
    'sheets': sheets,
    'chars': chars,
    'digest': digest,
    'version': version,
    'added': added,
    'updated': updated,
    'workspaceId': ?workspaceId,
    'enabled': enabled,
  };

  static LibraryFile _read(Map raw) => LibraryFile(
    id: raw['id'] as String,
    name: raw['name'] as String,
    unit: raw['unit'] as String,
    parts: raw['parts'] as int,
    sheets: raw['sheets'] as int,
    chars: raw['chars'] as int,
    digest: raw['digest'] as String,
    version: raw['version'] as int,
    added: raw['added'] as int,
    updated: raw['updated'] as int,
    workspaceId: raw['workspaceId'] as String?,
    enabled: raw['enabled'] as bool,
  );
}

/// 资料库：只存解析出的文字，用系统安全存储里的独立密钥加密，不进课表备份。
///
/// 正文按「编号 + 版本」单独成文件，目录最后写入。中途退出时目录仍指向旧版本，
/// 多出来的正文在下次读取时清掉。读不出目录时不写入，避免用空目录覆盖原有文件。
class LibraryStore extends ChangeNotifier {
  LibraryStore({this.root, this.keyProvider});

  static final shared = LibraryStore();

  static const maxFiles = 50;
  static const maxChars = 10 * 1000 * 1000;
  static const _cachedChars = 3 * 1000 * 1000;

  final Directory? root;
  final Future<List<int>> Function()? keyProvider;

  List<LibraryFile> _files = const [];
  final _origins = <String, bool>{};
  final _hidden = <String>{};
  final _opened = <String, LibraryText>{};
  Future<void> _tail = Future.value();
  Future<void>? _loading;
  List<int>? _key;
  bool _loaded = false, _failed = false;

  bool get loaded => _loaded;

  /// 目录存在但读不出来。此时不接受任何写入，只能重试或清空重建。
  bool get failed => _failed;

  /// 新加入的在前。等待撤销的删除不在其中。
  List<LibraryFile> get files => [
    for (final f in _files)
      if (!_hidden.contains(f.id)) f,
  ];

  LibraryFile? byId(Object? id) => files.where((f) => f.id == id).firstOrNull;

  // 等待撤销的文件仍在目录中。
  bool versionGone(String id, int version) =>
      _loaded &&
      !_failed &&
      !_files.any((f) => f.id == id && f.version == version);

  /// 对这个接口的选择。null 表示还没问过。
  bool? allows(String? origin) => origin == null ? null : _origins[origin];

  /// 当前课表和「所有课表」里允许查找的文件，不含接口授权。
  List<LibraryFile> candidates(String? workspaceId) => [
    for (final f in files)
      if (f.enabled && (f.workspaceId == null || f.workspaceId == workspaceId))
        f,
  ];

  /// 本轮能发给 [origin] 的文件。
  List<LibraryFile> available(String? workspaceId, String? origin) =>
      _loaded && !_failed && allows(origin) == true
      ? candidates(workspaceId)
      : const [];

  bool holds(LibraryFile file, String? workspaceId, String? origin) =>
      available(
        workspaceId,
        origin,
      ).any((f) => f.id == file.id && f.version == file.version);

  /// 引用过文件的旧回答能否继续发给模型：每份文件都还在、没换版本、仍允许查找。
  bool allowsRefs(Object? refs, String? workspaceId, String? origin) {
    if (refs is! List || refs.isEmpty) return false;
    final live = {
      for (final f in available(workspaceId, origin)) f.id: f.version,
    };
    return refs.every(
      (r) => r is Map && r['version'] is int && live[r['id']] == r['version'],
    );
  }

  Future<Directory> _dir() async =>
      root ??
      Directory('${(await getApplicationSupportDirectory()).path}/ai_library');

  Future<List<int>> _secret({required bool create}) async {
    if (_key case final key?) return key;
    if (keyProvider != null) return _key = await keyProvider!();
    try {
      final saved = await _vault.read(key: _keyName);
      if (saved != null && saved.isNotEmpty) {
        final bytes = base64Decode(saved);
        if (bytes.length == 32) return _key = bytes;
        throw const LibraryException('资料库密钥异常');
      }
      if (!create) throw const LibraryException('找不到资料库密钥');
      final fresh = _randomKey();
      await _vault.write(key: _keyName, value: base64Encode(fresh));
      return _key = fresh;
    } on MissingPluginException {
      // 只有指定了目录的测试可以用内存密钥，正式目录不降级。
      if (root == null) rethrow;
      return _key = _randomKey();
    }
  }

  static List<int> _randomKey() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(256));
  }

  Future<T> _queue<T>(Future<T> Function() action) {
    final task = _tail.then((_) => action());
    _tail = task.then((_) {}, onError: (_) {});
    return task;
  }

  /// 首次使用时读取目录。读取失败可再次调用重试。
  Future<void> load() => _loaded && !_failed
      ? Future.value()
      : _loading ??= _queue(_load).whenComplete(() => _loading = null);

  Future<void> _load() async {
    try {
      final dir = await _dir();
      final index = File('${dir.path}/index');
      if (await index.exists()) {
        final raw = await _unseal(
          await index.readAsBytes(),
          await _secret(create: false),
          'index',
        );
        _files = List.unmodifiable([
          for (final row in raw['files'] as List) LibraryFile._read(row as Map),
        ]);
        _origins
          ..clear()
          ..addAll((raw['origins'] as Map).cast<String, bool>());
        await _sweep(dir);
      }
      _failed = false;
    } catch (_) {
      _failed = true;
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> _sweep(Directory dir) async {
    final keep = {'index', for (final f in _files) _blob(f)};
    try {
      await for (final entry in dir.list(followLinks: false)) {
        if (entry is File && !keep.contains(entry.uri.pathSegments.last)) {
          await entry.delete();
        }
      }
    } on FileSystemException {
      // 清理失败只多占空间，下次读取再试。
    }
  }

  static String _blob(LibraryFile f) => '${f.id}.${f.version}';

  Future<void> _write(File target, Uint8List bytes) async {
    await target.parent.create(recursive: true);
    final pending = File('${target.path}.tmp');
    await pending.writeAsBytes(bytes, flush: true);
    await pending.rename(target.path);
  }

  Future<T> _change<T>(
    Future<T> Function(List<LibraryFile> files, Map<String, bool> origins)
    action,
  ) async {
    await load();
    return _queue(() async {
      if (_failed) throw const LibraryException('资料库暂时打不开，请先重试');
      final files = [..._files];
      final origins = {..._origins};
      final result = await action(files, origins);
      final dir = await _dir();
      await _write(
        File('${dir.path}/index'),
        await _seal(
          {
            'files': [for (final f in files) f._json()],
            'origins': origins,
          },
          await _secret(create: true),
          'index',
        ),
      );
      final before = {for (final f in _files) _blob(f)};
      _files = List.unmodifiable(files);
      _origins
        ..clear()
        ..addAll(origins);
      final after = {for (final f in files) _blob(f)};
      for (final name in before.difference(after)) {
        _opened.remove(name);
        try {
          await File('${dir.path}/$name').delete();
        } on FileSystemException {
          // 目录里已经没有它，下次读取时再清。
        }
      }
      notifyListeners();
      return result;
    });
  }

  Future<LibraryFile> _store(
    SelectedDocument document,
    LibraryFile Function(int chars, String digest) describe,
  ) async {
    final raw = document.encode();
    final file = describe(document.characters, await _digest(raw));
    final dir = await _dir();
    await _write(
      File('${dir.path}/${_blob(file)}'),
      await _seal(raw, await _secret(create: true), _blob(file)),
    );
    return file;
  }

  static void _room(Iterable<LibraryFile> files, int chars) {
    if (files.fold(chars, (n, f) => n + f.chars) > maxChars) {
      throw const LibraryException('资料库已满，请先删除一些文件');
    }
  }

  /// 内容完全相同的文件。用于提示重复，不看文件名。
  Future<LibraryFile?> duplicate(SelectedDocument document) async {
    await load();
    final digest = await _digest(document.encode());
    return files.where((f) => f.digest == digest).firstOrNull;
  }

  /// 同一课表范围内的同名文件。
  LibraryFile? named(String name, String? workspaceId) => files
      .where((f) => f.name == name && f.workspaceId == workspaceId)
      .firstOrNull;

  /// 存入一份文件。同名时自动改成「名称 (2)」，要替换请用 [replace]。
  Future<LibraryFile> add(
    String name,
    SelectedDocument document, {
    String? workspaceId,
  }) => _change((files, _) async {
    if (files.length >= maxFiles) {
      throw const LibraryException('资料库最多 $maxFiles 个文件，请先删除一些');
    }
    _room(files, document.characters);
    final taken = {
      for (final f in files)
        if (f.workspaceId == workspaceId) f.name,
    };
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final tail = dot > 0 ? name.substring(dot) : '';
    var title = name;
    for (var i = 2; taken.contains(title); i++) {
      title = '$stem ($i)$tail';
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final file = await _store(
      document,
      (chars, digest) => LibraryFile(
        id: const Uuid().v4(),
        name: title,
        unit: document.unit,
        parts: document.length,
        sheets: document.sheets.length,
        chars: chars,
        digest: digest,
        version: 1,
        added: now,
        updated: now,
        workspaceId: workspaceId,
      ),
    );
    files.insert(0, file);
    return file;
  });

  Future<LibraryFile> replace(
    String id,
    String name,
    SelectedDocument document,
  ) => _change((files, _) async {
    final i = files.indexWhere((f) => f.id == id);
    if (i < 0) throw const LibraryException('这个文件已不在资料库');
    final old = files[i];
    _room(files.where((f) => f.id != id), document.characters);
    return files[i] = await _store(
      document,
      (chars, digest) => LibraryFile(
        id: id,
        name: name,
        unit: document.unit,
        parts: document.length,
        sheets: document.sheets.length,
        chars: chars,
        digest: digest,
        version: old.version + 1,
        added: old.added,
        updated: DateTime.now().millisecondsSinceEpoch,
        workspaceId: old.workspaceId,
        enabled: old.enabled,
      ),
    );
  });

  Future<void> update(String id, {bool? enabled, ({String? id})? workspace}) =>
      _change((files, _) async {
        final i = files.indexWhere((f) => f.id == id);
        if (i < 0) throw const LibraryException('这个文件已不在资料库');
        files[i] = files[i]._copy(enabled: enabled, workspace: workspace);
      });

  /// 等待撤销的 5 秒里文件已经查不到，撤销后恢复。
  void hide(String id) {
    if (_hidden.add(id)) notifyListeners();
  }

  void unhide(String id) {
    if (_hidden.remove(id)) notifyListeners();
  }

  Future<void> remove(String id) async {
    hide(id);
    try {
      await _change((files, _) async => files.removeWhere((f) => f.id == id));
    } finally {
      unhide(id);
    }
  }

  Future<void> setAllowed(String origin, bool value) =>
      _change((_, origins) async => origins[origin] = value);

  /// 目录损坏或密钥丢失后重新开始。原有内容已经无法读取。
  Future<void> reset() => _queue(() async {
    final dir = await _dir();
    if (await dir.exists()) await dir.delete(recursive: true);
    if (keyProvider == null) {
      _key = null;
      try {
        await _vault.delete(key: _keyName);
      } on MissingPluginException {
        if (root == null) rethrow;
      }
    }
    _files = const [];
    _origins.clear();
    _opened.clear();
    _failed = false;
    _loaded = true;
    notifyListeners();
  });

  /// 读出正文。解开的内容只留在内存，随替换和删除失效。
  Future<LibraryText> open(LibraryFile file) async {
    final name = _blob(file);
    if (_opened.remove(name) case final hit?) return _opened[name] = hit;
    final dir = await _dir();
    try {
      final sealed = await File('${dir.path}/$name').readAsBytes();
      final key = await _secret(create: false);
      final text = await _read(sealed, key, name);
      if (_files.any((f) => _blob(f) == name)) {
        _opened[name] = text;
        var size = _opened.values.fold(0, (n, t) => n + t.text.length);
        while (size > _cachedChars && _opened.length > 1) {
          size -= _opened.remove(_opened.keys.first)!.text.length;
        }
      }
      return text;
    } catch (_) {
      throw const LibraryException('这个文件读不出来，请替换或删除后重新添加');
    }
  }
}

Future<LibraryText> _read(Uint8List sealed, List<int> key, String name) =>
    Isolate.run(
      () async =>
          LibraryText(SelectedDocument.restore(await _open(sealed, key, name))),
    );

Future<String> _digest(Map<String, dynamic> raw) => Isolate.run(
  () async =>
      base64Encode((await Sha256().hash(utf8.encode(jsonEncode(raw)))).bytes),
);

// 密文布局：12 字节随机数 + 16 字节校验码 + 压缩后的密文。附加数据绑定文件名，不能互相冒用。
Future<Uint8List> _seal(Map<String, dynamic> raw, List<int> key, String name) =>
    Isolate.run(() async {
      final box = await AesGcm.with256bits().encrypt(
        gzip.encode(utf8.encode(jsonEncode(raw))),
        secretKey: SecretKey(key),
        aad: utf8.encode('guga-library-v1:$name'),
      );
      return Uint8List.fromList([
        ...box.nonce,
        ...box.mac.bytes,
        ...box.cipherText,
      ]);
    });

Future<Map<String, dynamic>> _unseal(
  Uint8List sealed,
  List<int> key,
  String name,
) => Isolate.run(() => _open(sealed, key, name));

Future<Map<String, dynamic>> _open(
  Uint8List sealed,
  List<int> key,
  String name,
) async {
  final bytes = await AesGcm.with256bits().decrypt(
    SecretBox(
      sealed.sublist(28),
      nonce: sealed.sublist(0, 12),
      mac: Mac(sealed.sublist(12, 28)),
    ),
    secretKey: SecretKey(key),
    aad: utf8.encode('guga-library-v1:$name'),
  );
  return jsonDecode(utf8.decode(gzip.decode(bytes))) as Map<String, dynamic>;
}
