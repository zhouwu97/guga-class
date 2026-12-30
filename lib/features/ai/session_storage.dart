part of 'session.dart';

const _sessionVault = FlutterSecureStorage(
  aOptions: AndroidOptions(encryptedSharedPreferences: true),
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  ),
);
const _sessionKeyName = 'ai.session.key';

// 平台密钥只由宿主读取。大文件使用一次性 isolate，避免加解密与解析长时间占用界面。
// 纯函数只接收此刻的序列化快照和本次密钥，闭包不会捕获存储服务、授权或后续对话。
const _largeSession = 256 * 1024;

Future<Object?> _decodeEnvelope(String raw) =>
    Isolate.run(() => jsonDecode(raw));

Future<String> _sealSession(String id, List<int> payload, List<int> key) {
  Future<String> seal() async {
    final cipher = AesGcm.with256bits();
    final box = await cipher.encrypt(
      payload,
      secretKey: SecretKey(key),
      nonce: cipher.newNonce(),
      aad: utf8.encode('guga-session-v2:$id'),
    );
    return jsonEncode({
      'v': 2,
      'enc': 'aes-256-gcm',
      'id': id,
      'nonce': base64Encode(box.nonce),
      'ct': base64Encode(box.cipherText),
      'mac': base64Encode(box.mac.bytes),
    });
  }

  return payload.length >= _largeSession ? Isolate.run(seal) : seal();
}

Future<ChatSession?> _openSession(Data envelope, List<int> key, bool large) {
  Future<ChatSession?> open() async {
    final id = envelope['id'];
    final nonce = envelope['nonce'];
    final ct = envelope['ct'];
    final mac = envelope['mac'];
    if (id is! String || nonce is! String || ct is! String || mac is! String) {
      return null;
    }
    final box = SecretBox(
      base64Decode(ct),
      nonce: base64Decode(nonce),
      mac: Mac(base64Decode(mac)),
    );
    final bytes = await AesGcm.with256bits().decrypt(
      box,
      secretKey: SecretKey(key),
      aad: utf8.encode('guga-session-v2:$id'),
    );
    final data = jsonDecode(utf8.decode(bytes));
    if (data is! Map<String, dynamic> || data['id'] != id) return null;
    return ChatSession.read(data)
      .._readQueue(data['messageQueue'])
      .._readQuestions(data['turnQuestions']);
  }

  return large ? Isolate.run(open) : open();
}

// 图片密文布局：12 字节随机数 + 16 字节校验码 + 密文。附加数据绑定图片编号，文件不能被换名冒用。
Future<Uint8List> _sealImage(String id, Uint8List payload, List<int> key) =>
    Isolate.run(() async {
      final box = await AesGcm.with256bits().encrypt(
        payload,
        secretKey: SecretKey(key),
        aad: utf8.encode('guga-image-v1:$id'),
      );
      return Uint8List.fromList([
        ...box.nonce,
        ...box.mac.bytes,
        ...box.cipherText,
      ]);
    });

Future<Uint8List> _openImage(String id, Uint8List sealed, List<int> key) =>
    Isolate.run(() async {
      final bytes = await AesGcm.with256bits().decrypt(
        SecretBox(
          sealed.sublist(28),
          nonce: sealed.sublist(0, 12),
          mac: Mac(sealed.sublist(12, 28)),
        ),
        secretKey: SecretKey(key),
        aad: utf8.encode('guga-image-v1:$id'),
      );
      return Uint8List.fromList(bytes);
    });

final _imageId = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

class SessionMigrationReport {
  const SessionMigrationReport({
    required this.scanned,
    required this.migrated,
    required this.failed,
  });

  final int scanned;
  final int migrated;
  final int failed;
}

/// 单次历史扫描共用同一个计数器和单调时钟。同一时间戳的批次也逐文件扣减。
class ChatScan {
  ChatScan({required this.maxFiles, required this.timeout});
  final int maxFiles;
  final Duration timeout;
  final _clock = Stopwatch()..start();
  int _files = 0;
  bool _partial = false;
  int get files => _files;
  bool get partial => _partial;
  Duration get remaining => timeout - _clock.elapsed;
  bool _stopped = false;
  void stop() => _partial = _stopped = true;
  bool get expired {
    if (_stopped) return true;
    if (remaining > Duration.zero) return false;
    _partial = true;
    return true;
  }

  bool _beginFile() {
    if (expired || _files >= maxFiles) {
      _partial = true;
      return false;
    }
    _files++;
    return true;
  }
}

/// 串行化会话持久化存储：所有新增与迁移后的普通 AI 会话均采用 AES-256-GCM 加密落盘，
/// 兼容读取旧版明文会话文件并在迁移时清理历史内部协议与记忆正文引用。
class ChatStorage {
  ChatStorage({this.root, this.keyProvider});

  final Directory? root;
  final Future<List<int>> Function()? keyProvider;
  Future<void> _preferenceWrites = Future.value();
  Future<void> _tail = Future.value();
  List<int>? _cachedKey;

  Future<Directory> directory() async =>
      root ??
      Directory('${(await getApplicationSupportDirectory()).path}/ai_sessions');

  Future<SecretKey> _key() async {
    if (_cachedKey != null) return SecretKey(_cachedKey!);
    if (keyProvider != null) {
      final provided = await keyProvider!();
      if (provided.length != 32) {
        throw StateError('Invalid session encryption key length');
      }
      _cachedKey = List<int>.from(provided);
      return SecretKey(_cachedKey!);
    }
    try {
      final existing = await _sessionVault.read(key: _sessionKeyName);
      if (existing != null && existing.isNotEmpty) {
        final bytes = base64Decode(existing);
        if (bytes.length == 32) {
          _cachedKey = bytes;
          return SecretKey(bytes);
        }
      }
      final rng = Random.secure();
      final fresh = List<int>.generate(32, (_) => rng.nextInt(256));
      await _sessionVault.write(
        key: _sessionKeyName,
        value: base64Encode(fresh),
      );
      _cachedKey = fresh;
      return SecretKey(fresh);
    } on MissingPluginException {
      // 仅允许在显式指定测试目录的宿主 VM 单元测试中使用内存测试密钥；生产目录绝不静默降级。
      if (root != null) {
        final rng = Random.secure();
        final fresh = List<int>.generate(32, (_) => rng.nextInt(256));
        _cachedKey = fresh;
        return SecretKey(fresh);
      }
      rethrow;
    }
  }

  Future<String> _encodeEncrypted(String id, List<int> payload) async {
    final bytes = await (await _key()).extractBytes();
    return _sealSession(id, payload, bytes);
  }

  int _invalidBoundaryReads = 0;

  /// 每次从磁盘读到异常边界计一次，不记录会话编号或正文。
  int get invalidBoundaryReads => _invalidBoundaryReads;

  // 删除和重置同步撤销其他轮已取得的证据。写入期间和失败后不再检索旧文件。
  int _historyRevision = 0;
  int get historyRevision => _historyRevision;
  // 当前对话的检查点频繁保存，不能因此让其他会话的原件失效。
  int _lastWrite = 0;
  int get lastWrite => _lastWrite;
  final _versions = <String, int>{};
  int versionOf(String id) => _versions[id] ?? 0;
  final _resetting = <String, int>{};
  void _onReset(String id) {
    _resetting[id] = ++_historyRevision;
    _forget('$id.json');
  }

  // 一轮可能连查几次历史，每次都重新解密最近 200 份会占满扫描时限。
  // 解开的会话只供检索读取，留在内存里不落盘，随写入、删除、重置失效。
  static const _openedLimit = 8 * 1024 * 1024;
  final _opened =
      <
        String,
        ({DateTime modified, int size, int writes, ChatSession session})
      >{};
  int _openedSize = 0;
  // 文件时间在部分系统上只精确到秒，另记本实例的写入次数。
  final _writes = <String, int>{};

  void _forget(String name) {
    final old = _opened.remove(name);
    if (old != null) _openedSize -= old.size;
  }

  void _wrote(String id) {
    final name = '$id.json';
    _writes[name] = (_writes[name] ?? 0) + 1;
    _forget(name);
  }

  Future<ChatSession?> _openForSearch(File f, FileStat stat) async {
    final name = f.uri.pathSegments.last;
    final writes = _writes[name] ?? 0;
    final size = stat.size, modified = stat.modified;
    if (_opened[name] case final hit?) {
      if (hit.modified == modified &&
          hit.size == size &&
          hit.writes == writes) {
        return hit.session;
      }
      _forget(name);
    }
    final parsed = await _decodeFile(f);
    if (parsed == null ||
        parsed.wasLegacyPlaintext ||
        parsed.session._droppedTaskOnRead ||
        _resetting.containsKey(parsed.session.id) ||
        name != '${parsed.session.id}.json') {
      return null;
    }
    // 检索副本只提供原问答和来源，不缓存或返回任何协议的回放资料。
    for (final row in parsed.session.messages) {
      row.remove('replay');
    }
    // 从新到旧扫描，放不下时保留较新的，不为更旧的腾位置。
    if (writes == (_writes[name] ?? 0) &&
        !_opened.containsKey(name) &&
        _openedSize + size <= _openedLimit) {
      _opened[name] = (
        modified: modified,
        size: size,
        writes: writes,
        session: parsed.session,
      );
      _openedSize += size;
    }
    return parsed.session;
  }

  Future<({ChatSession session, bool wasLegacyPlaintext})?> _decodeFile(
    File f,
  ) async {
    final raw = await f.readAsString();
    final large = raw.length >= _largeSession;
    final decoded = large ? await _decodeEnvelope(raw) : jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) return null;
    final ChatSession session;
    final encrypted = decoded['enc'] == 'aes-256-gcm';
    if (encrypted) {
      final bytes = await (await _key()).extractBytes();
      final opened = await _openSession(decoded, bytes, large);
      if (opened == null) return null;
      session = opened;
    } else {
      if (decoded.containsKey('enc')) return null;
      // 旧明文档不具备应用更新的来源保证。
      decoded.remove('stateUpdates');
      session = ChatSession.read(decoded);
      for (final row in session.messages) {
        row.remove('limitStop');
      }
    }
    if (session._invalidBounds) _invalidBoundaryReads++;
    // 重置尚未写入或写入失败时，侧栏重新打开的仍可能是重置前的文件。
    if (_resetting.containsKey(session.id)) session.reset();
    session._onReset = _onReset;
    return (session: session, wasLegacyPlaintext: !encrypted);
  }

  Future<void> save(ChatSession s, {bool delete = false}) =>
      saveWithSanitizer(s, delete: delete);

  Future<void> saveWithSanitizer(
    ChatSession s, {
    bool delete = false,
    String Function(String)? stripInternalProtocol,
    bool Function()? cancelBeforeCommit,
    ChatSession? Function()? replacementOnCancel,
  }) {
    if (delete) _historyRevision++;
    _versions[s.id] = ++_lastWrite;
    s._onReset = _onReset;
    final reset = _resetting[s.id];
    s.updated = DateTime.now().millisecondsSinceEpoch;
    if (!delete) {
      s.sanitize(stripInternalProtocol: stripInternalProtocol);
    }
    // 加密和写盘会排队。队列只持有此刻的快照，后续未提交的轮次不能混进来。
    final id = s.id;
    _forget('$id.json');
    final payload = delete ? null : utf8.encode(jsonEncode(s._archive()));
    final task = _tail.then((_) async {
      final dir = await directory();
      await dir.create(recursive: true);
      final f = File('${dir.path}/$id.json');
      if (delete) {
        if (await f.exists()) await f.delete();
        s._queue = null;
      } else {
        final encoded = await _encodeEncrypted(id, payload!);
        final pending = File('${f.path}.tmp');
        await pending.writeAsString(encoded, flush: true);
        if (cancelBeforeCommit?.call() == true) {
          await pending.delete();
          // 旧恢复点必须在同一项写入中替换。排队的读取不能看到撤回之前的快照。
          final safe = replacementOnCancel?.call();
          if (safe == null) return;
          if (safe.id != id || safe.term != s.term) {
            throw StateError('替换内容不属于当前会话');
          }
          safe.updated = s.updated;
          safe.sanitize(stripInternalProtocol: stripInternalProtocol);
          final bytes = utf8.encode(jsonEncode(safe._archive()));
          await pending.writeAsString(
            await _encodeEncrypted(id, bytes),
            flush: true,
          );
          // 替换期间仍可能离开页面或删除会话，不能覆盖更新的操作。
          if (cancelBeforeCommit?.call() == true) {
            await pending.delete();
            return;
          }
        }
        await pending.rename(f.path);
      }
      _wrote(id);
      if (reset != null && _resetting[id] == reset) _resetting.remove(id);
    });
    _tail = task.catchError((_) {});
    return task;
  }

  /// 迁移旧版明文会话文件：剥离历史内部协议与记忆正文引用，并统一重写为 AES-256-GCM 加密文件。
  Future<SessionMigrationReport> migrateLegacySessions({
    String Function(String)? stripInternalProtocol,
  }) {
    final task = _tail.then((_) async {
      final dir = await directory();
      if (!await dir.exists()) {
        return const SessionMigrationReport(scanned: 0, migrated: 0, failed: 0);
      }
      var scanned = 0;
      var migrated = 0;
      var failed = 0;
      await for (final f in dir.list(followLinks: false)) {
        if (f is! File || !f.path.endsWith('.json')) continue;
        scanned++;
        try {
          final parsed = await _decodeFile(f);
          if (parsed == null) {
            failed++;
            continue;
          }
          final s = parsed.session;
          if (s._invalidBounds ||
              _resetting.containsKey(s.id) ||
              f.uri.pathSegments.last != '${s.id}.json' ||
              s.id.contains('/') ||
              s.id.contains('\\')) {
            failed++;
            continue;
          }
          final sanitized = s.sanitize(
            stripInternalProtocol: stripInternalProtocol,
          );
          if (parsed.wasLegacyPlaintext ||
              sanitized ||
              s._cleanedSourcesOnRead) {
            final encoded = await _encodeEncrypted(
              s.id,
              utf8.encode(jsonEncode(s._archive())),
            );
            final pending = File('${f.path}.tmp');
            await pending.writeAsString(encoded, flush: true);
            await pending.rename(f.path);
            _wrote(s.id);
            migrated++;
          }
        } catch (_) {
          failed++;
        }
      }
      return SessionMigrationReport(
        scanned: scanned,
        migrated: migrated,
        failed: failed,
      );
    });
    _tail = task.then((_) {}, onError: (_) {});
    return task;
  }

  Future<Directory> _media() async =>
      Directory('${(await directory()).path}/media');

  /// 保存发出的图片，和会话用同一把密钥加密。临时对话不调用。
  Future<void> saveImage(String id, Uint8List bytes) {
    if (!_imageId.hasMatch(id)) return Future.error(ArgumentError(id));
    final task = _tail.then((_) async {
      final dir = await _media();
      await dir.create(recursive: true);
      final key = await (await _key()).extractBytes();
      final sealed = await _sealImage(id, bytes, key);
      final pending = File('${dir.path}/$id.img.tmp');
      await pending.writeAsBytes(sealed, flush: true);
      await pending.rename('${dir.path}/$id.img');
    });
    _tail = task.catchError((_) {});
    return task;
  }

  /// 读取已保存的图片。不存在、被改动或密钥不符时返回 null。
  Future<Uint8List?> readImage(String id) async {
    if (!_imageId.hasMatch(id)) return null;
    await _tail;
    try {
      final sealed = await File(
        '${(await _media()).path}/$id.img',
      ).readAsBytes();
      if (sealed.length <= 28) return null;
      final key = await (await _key()).extractBytes();
      return await _openImage(id, sealed, key);
    } catch (_) {
      return null;
    }
  }

  /// 删除没有任何会话引用的图片。编辑分支会共用图片，所以按全部会话统计。
  Future<int> pruneImages({Set<String> keep = const {}}) async {
    final scan = await _scanSessions(null);
    // 密钥暂不可用或个别会话损坏时，无法证明哪些图片已无人引用。
    if (!scan.complete) return 0;
    final used = <String>{
      for (final s in scan.sessions)
        for (final m in s.messages)
          for (final item in (m['images'] as List? ?? const []))
            if (item is Map && item['id'] is String) item['id'] as String,
    };
    final dir = await _media();
    if (!await dir.exists()) return 0;
    var removed = 0;
    await for (final f in dir.list(followLinks: false)) {
      if (f is! File) continue;
      final name = f.uri.pathSegments.last;
      if (!name.endsWith('.img')) continue;
      final id = name.substring(0, name.length - 4);
      if (used.contains(id) || keep.contains(id)) continue;
      try {
        // 刚发出、会话还没落盘的图片不算孤儿。
        final age = DateTime.now().difference(await f.lastModified());
        if (age < const Duration(hours: 1)) continue;
        await f.delete();
        removed++;
      } catch (_) {}
    }
    return removed;
  }

  // 只解密登记过的来源，用实际目录项定位文件，不用存档中的编号拼路径。
  Future<Map<(String, int), bool Function()>> checkChatSources(
    Set<(String, int)> wanted,
    String term,
    String origin, {
    Set<(String, int)>? deleted,
    Map<String, bool Function()?>? titles,
  }) async {
    final checks = <(String, int), bool Function()>{};
    final conversations = {for (final (id, _) in wanted) id};
    final names = {
      for (final id in {...conversations, ...?titles?.keys}) '$id.json': id,
    };
    await _tail;
    final dir = await directory();
    if (!await dir.exists()) return checks;
    final revision = _lastWrite;
    await for (final file in dir.list(followLinks: false)) {
      if (names.isEmpty) break;
      final id = names.remove(file.uri.pathSegments.last);
      if (id == null || file is! File) continue;
      final version = versionOf(id);
      bool current() => !_resetting.containsKey(id) && versionOf(id) == version;
      try {
        final source = await _openForSearch(file, await file.stat());
        if (source == null ||
            !current() ||
            source.term != term ||
            source._invalidBounds) {
          continue;
        }
        final rows = source.messages;
        if (conversations.contains(id) &&
            deleted != null &&
            source.accessFrom > 0 &&
            !source._legacyTaskNeedsMatch) {
          final cleared = {
            for (final row in rows.take(source.accessFrom))
              if (row['role'] == 'user' && row['sentAt'] is int)
                (id, row['sentAt'] as int),
          };
          deleted.addAll(wanted.intersection(cleared));
        }
        if (source.provider != origin) continue;
        // 标题来自首问。清空后即使在同一会话重新对话，也不能再用旧标题。
        if (titles != null &&
            titles.containsKey(id) &&
            source.accessFrom == 0 &&
            !source.storySummary &&
            rows.length >= 2 &&
            rows.first['role'] == 'user' &&
            !rows.first.containsKey('continues') &&
            rows[1]['role'] == 'assistant' &&
            !ChatSession.privateInput(rows.first) &&
            (rows.first['historyOrigin'] ?? rows.first['reviewOrigin']) ==
                origin) {
          titles[id] = current;
        }
        if (!conversations.contains(id)) continue;
        for (var i = source.accessFrom; i + 1 < rows.length; i++) {
          final q = rows[i], stamp = q['sentAt'];
          if (q['role'] == 'user' &&
              !q.containsKey('continues') &&
              rows[i + 1]['role'] == 'assistant' &&
              (q['historyOrigin'] ?? q['reviewOrigin']) == origin &&
              stamp is int &&
              wanted.contains((id, stamp))) {
            checks[(id, stamp)] = current;
            deleted?.remove((id, stamp));
          }
        }
      } catch (_) {
        // 无法认证的存档不作依据。
      }
    }
    if (revision == _lastWrite) {
      deleted?.addAll(
        wanted.where(
          (r) =>
              names.containsKey('${r.$1}.json') &&
              !_resetting.containsKey(r.$1),
        ),
      );
    }
    return checks;
  }

  // 不把会话正文或课表归属另建明文索引。调用方取满合格会话后立即停止解密。
  Stream<ChatSession> newestEncrypted({ChatScan? scan}) async* {
    await _tail;
    if (scan?.expired == true) return;
    final dir = await directory();
    if (!await dir.exists()) return;
    final files = <({File file, FileStat stat})>[];
    await for (final f in dir.list(followLinks: false)) {
      if (scan?.expired == true) return;
      if (f is File && f.path.endsWith('.json')) {
        files.add((file: f, stat: await f.stat()));
      }
    }
    files.sort((a, b) => b.stat.modified.compareTo(a.stat.modified));
    // 文件系统可能把同一秒的多次写入记成相同时间。只解开当前这一组，
    // 以密文里的会话更新时间复排，避免目录枚举顺序决定最近 12 条的边界。
    var index = 0;
    while (index < files.length) {
      final modified = files[index].stat.modified;
      final batch = <ChatSession>[];
      while (index < files.length && files[index].stat.modified == modified) {
        if (scan?._beginFile() == false) break;
        final (:file, :stat) = files[index++];
        try {
          final session = await _openForSearch(file, stat);
          if (session != null) batch.add(session);
        } catch (_) {
          // 无法认证的文件没有检索资格。
        }
      }
      batch.sort(
        (a, b) => a.updated != b.updated
            ? b.updated.compareTo(a.updated)
            : a.id.compareTo(b.id),
      );
      yield* Stream.fromIterable(batch);
      if (scan?.partial == true) return;
    }
  }

  /// [term] 为空时列出所有课表的会话（侧栏按课表分组）。
  Future<List<ChatSession>> list(String? term) async {
    final scan = await _scanSessions(term);
    return scan.sessions..sort((a, b) => b.updated.compareTo(a.updated));
  }

  Future<({List<ChatSession> sessions, bool complete})> _scanSessions(
    String? term,
  ) async {
    await _tail;
    final dir = await directory();
    final items = <ChatSession>[];
    var complete = true;
    if (await dir.exists()) {
      await for (final f in dir.list(followLinks: false)) {
        if (f is! File || !f.path.endsWith('.json')) continue;
        try {
          final parsed = await _decodeFile(f);
          final s = parsed?.session;
          if (s == null ||
              f.uri.pathSegments.last != '${s.id}.json' ||
              s.id.contains('/') ||
              s.id.contains('\\')) {
            complete = false;
            continue;
          }
          if (term == null || s.term == term) items.add(s);
        } catch (_) {
          complete = false;
        }
      }
    }
    return (sessions: items, complete: complete);
  }

  /// 在创建首份课表之前调用。旧版关掉自动记忆时会省略该键，所以缺键不能表示新装。
  static Future<void> initializeMemoryDefaults(Directory support) async {
    try {
      if (await support.exists()) {
        await for (final entry in support.list(followLinks: false)) {
          // Android 在启动应用代码前写入的配置文件安装标记。
          if (entry.uri.pathSegments.last !=
              'profileinstaller_profileWrittenFor_lastUpdateTime.dat') {
            return;
          }
        }
      }
      if ((await _sessionVault.readAll()).isNotEmpty) return;
      final storage = ChatStorage(
        root: Directory('${support.path}/ai_sessions'),
      );
      await storage.savePrefs({'auto_memory': true, 'reference_chats': true});
    } catch (_) {
      // 无法确认是全新安装时，保留旧版默认值。
    }
  }

  /// AI 页自己的偏好（陪伴形象等），存在会话目录里，不进课表文件。
  Future<Data> prefs() async {
    await _preferenceWrites;
    try {
      final f = File('${(await directory()).path}/prefs.ai');
      return Data.from(jsonDecode(await f.readAsString()));
    } on PathNotFoundException {
      // 只在首次启动使用默认权限，其他错误交给页面按受限模式处理。
      return {};
    }
  }

  Future<void> savePrefs(Data value) {
    // 先冻结包含授权数组在内的完整偏好。慢磁盘上晚完成的写入不能恢复旧权限。
    final snapshot = jsonEncode(value);
    final task = _preferenceWrites.then((_) async {
      final dir = await directory();
      await dir.create(recursive: true);
      final pending = File('${dir.path}/prefs.ai.tmp');
      try {
        await pending.writeAsString(snapshot, flush: true);
        await pending.rename('${dir.path}/prefs.ai');
      } finally {
        if (await pending.exists()) await pending.delete();
      }
    });
    _preferenceWrites = task.catchError((_) {});
    return task;
  }
}
