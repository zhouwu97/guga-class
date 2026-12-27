import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../edition.dart';
import '../app_info.dart';
import 'app_release.dart' show giteeRepo, githubRepo;
import 'strict_json.dart';
import 'transport.dart';

typedef AdapterJson = Map<String, dynamic>;

// 构建时配置维护者公钥，不信任测试密钥。
const adapterPublicKey = String.fromEnvironment('GUGA_ADAPTER_PUBLIC_KEY');
const adapterKeyId = String.fromEnvironment(
  'GUGA_ADAPTER_KEY_ID',
  defaultValue: 'release-1',
);
// 自动发布密钥仅用于学校适配，不能签发公告。
const adapterCiKeyId = 'adapter-ci-1';
const adapterCiPublicKey = String.fromEnvironment('GUGA_ADAPTER_CI_PUBLIC_KEY');
const adapterPrimarySource = 'https://gitee.com/$giteeRepo/raw/adapter-dist/';
const adapterGithubSource =
    'https://raw.githubusercontent.com/$githubRepo/adapter-dist/';
const adapterReleaseSource =
    'https://github.com/$githubRepo/releases/download/adapter-stable-v1/';
const adapterMirror = String.fromEnvironment('GUGA_ADAPTER_MIRROR');

class AdapterSnapshot {
  AdapterSnapshot({
    required List<AdapterJson> catalog,
    required this.loadScript,
    this.sequence = 0,
    this.date = '',
    this.notes = '',
    this.remote = false,
    Map<String, String> licenses = const {},
    Map<String, String> scripts = const {},
  }) : catalog = List.unmodifiable(
         catalog.map((e) => _freeze(e) as AdapterJson),
       ),
       licenses = Map.unmodifiable(licenses),
       _scripts = Map.unmodifiable(scripts);
  final List<AdapterJson> catalog;
  final Future<String> Function(String) loadScript;
  final int sequence;
  final String date, notes;
  final bool remote;
  final Map<String, String> licenses;
  final Map<String, String> _scripts;
}

dynamic _freeze(dynamic value) => value is Map<String, dynamic>
    ? Map<String, dynamic>.unmodifiable(
        value.map((k, v) => MapEntry(k, _freeze(v))),
      )
    : value is List
    ? List<dynamic>.unmodifiable(value.map(_freeze))
    : value;

class AdapterCandidate {
  AdapterCandidate(this.data, this.envelope, this.indexSequence, {this.source});
  final AdapterJson data;
  final Uint8List envelope;
  final int indexSequence;
  final Uri? source;
  int get sequence => data['sequence'] as int;
  int get size => data['bytes'] as int;
  String get digest => data['sha256'] as String;
  String get file => data['file'] as String;
  String get notes => data['notes'] as String;
  List<String> get schools => (data['schools'] as List).cast<String>();
}

class AdapterRepository extends ChangeNotifier {
  AdapterRepository({
    required this.bundle,
    required this.directory,
    required this.enabled,
    required this.targetPlatform,
    this.build = appBuild,
    this.download = downloadUpdate,
    this.keys = const {},
    this.sources = const [],
  });

  final AssetBundle bundle;
  final Future<Directory> Function() directory;
  final bool enabled;
  final String targetPlatform;
  final int build;
  final UpdateDownload download;
  final Map<String, String> keys;
  final List<Uri> sources;
  late AdapterJson policy;
  late AdapterSnapshot bundled;
  AdapterSnapshot? _active;
  AdapterSnapshot get current => _active ?? bundled;
  int highestIndex = 0, highestResource = 0;
  String? recoveryNotice;
  AdapterCandidate? available;
  bool get downloading => _downloading;
  bool _downloading = false;
  bool busy = false;
  final progress = ValueNotifier<int>(0);
  Future<void>? _initializing;
  Future<AdapterCandidate?>? _checking;
  AdapterJson _state = {};
  final Map<int, String> _digests = {};

  Future<void> initialize() => _initializing ??= _initialize();
  Future<void> _initialize() async {
    policy =
        jsonDecode(await bundle.loadString('assets/adapter-policy.json'))
            as AdapterJson;
    final catalog =
        (jsonDecode(await bundle.loadString('assets/schools.json')) as List)
            .cast<AdapterJson>();
    bundled = AdapterSnapshot(
      catalog: catalog,
      sequence: policy['bundledSequence'] as int,
      loadScript: (name) => bundle.loadString('assets/adapters/$name'),
    );
    if (!enabled) return;
    try {
      await _loadRemote();
    } catch (_) {
      recoveryNotice = '已切回内置适配';
      _active = null;
    }
  }

  AdapterJson _workerInput({String root = ''}) => {
    'root': root,
    'policy': policy,
    'baseline': bundled.catalog,
    'activeCatalog': _active?.catalog,
    'keys': keys,
    'platform': targetPlatform,
    'build': build,
  };

  Future<void> _loadRemote() async {
    final input = _workerInput(root: (await directory()).path);
    final result = await Isolate.run(
      () => _readAdapterCache(input),
      debugName: 'adapter-cache',
    );
    _state = result['state'] as AdapterJson;
    highestIndex = result['highestIndex'] as int;
    highestResource = result['highestResource'] as int;
    _digests
      ..clear()
      ..addAll((result['digests'] as Map).cast<int, String>());
    recoveryNotice = result['notice'] as String?;
    _active = result['active'] == null
        ? null
        : _snapshotFromData(result['active'] as AdapterJson);
  }

  Future<void> _loadRemoteWorker() async {
    final root = await directory();
    try {
      _state =
          strictJson(await File('${root.path}/state.json').readAsBytes())
              as AdapterJson;
    } catch (_) {
      _state = {};
    }
    final savedDigests = _state['digests'];
    if (savedDigests is Map) {
      for (final item in savedDigests.entries) {
        final n = int.tryParse(item.key.toString());
        if (n != null && item.value is String) {
          _digests[n] = item.value as String;
        }
      }
    }
    highestIndex = _positive(_state['highestIndex']);
    highestResource = _positive(_state['highestResource']);
    final snapshots = Directory('${root.path}/snapshots');
    final recovered = <String, AdapterSnapshot>{};
    final evidence = <String, (int, int)>{};
    if (await snapshots.exists()) {
      await for (final dir in snapshots.list(followLinks: false)) {
        if (dir is! Directory) continue;
        try {
          final envelope = await _readLimited(
            File('${dir.path}/index.json'),
            policy['indexLimit'] as int,
          );
          final index = await verifyIndex(envelope, enforceWatermark: false);
          final raw = await _readLimited(
            File('${dir.path}/bundle.json'),
            policy['bundleLimit'] as int,
          );
          final digest = (await Sha256().hash(raw)).bytesAsHex;
          for (final data
              in (index['candidates'] as List).cast<AdapterJson>()) {
            if (digest != data['sha256']) {
              continue;
            }
            final candidate = AdapterCandidate(
              data,
              envelope,
              index['sequence'] as int,
            );
            if (raw.length != candidate.size) continue;
            highestIndex = highestIndex > candidate.indexSequence
                ? highestIndex
                : candidate.indexSequence;
            highestResource = highestResource > candidate.sequence
                ? highestResource
                : candidate.sequence;
            _recordDigest(candidate);
            final id = dir.path.split(Platform.pathSeparator).last;
            evidence[id] = (candidate.indexSequence, candidate.sequence);
            // 不支持的旧结构仍可提供已签名的最高序号证据。
            if (data['compatibility']['schemaVersion'] !=
                policy['schemaVersion']) {
              continue;
            }
            final snapshot = await _verifyBundle(
              raw,
              candidate,
              compatible: false,
              knownDigest: digest,
            );
            if (_compatible(data)) {
              recovered[dir.path.split(Platform.pathSeparator).last] = snapshot;
            }
          }
        } catch (_) {
          /* 不完整的快照不能执行。 */
        }
      }
    }
    final active = recovered[_state['active']];
    if (active != null && active.sequence > bundled.sequence) {
      _active = active;
    } else if (_state['active'] != null) {
      recoveryNotice = '已切回内置适配';
    }
    // 清理残留文件前先保存已校验的最高序号证据。
    await _saveState();
    // 采集页持有源码内存，不依赖磁盘快照继续存在。
    final keep = <String>{
      if (_state['active'] is String) _state['active'] as String,
    };
    for (var field = 0; field < 2; field++) {
      String? best;
      var maximum = -1;
      for (final item in evidence.entries) {
        final n = field == 0 ? item.value.$1 : item.value.$2;
        if (n > maximum) {
          best = item.key;
          maximum = n;
        }
      }
      if (best != null) keep.add(best);
    }
    if (await snapshots.exists()) {
      await for (final dir in snapshots.list(followLinks: false)) {
        if (dir is Directory &&
            !keep.contains(dir.path.split(Platform.pathSeparator).last)) {
          try {
            await dir.delete(recursive: true);
          } catch (_) {
            /* 下次启动时重试清理。 */
          }
        }
      }
    }
    final staging = Directory('${root.path}/staging');
    if (await staging.exists()) await staging.delete(recursive: true);
  }

  int _positive(dynamic value) => value is int && value >= 0 ? value : 0;
  bool _compatible(AdapterJson data) {
    final c = data['compatibility'] as AdapterJson;
    return (c['platforms'] as List).contains(targetPlatform) &&
        build >= (c['minBuild'] as int) &&
        build <= (c['maxBuild'] as int) &&
        c['schemaVersion'] == policy['schemaVersion'] &&
        c['bridgeApi'] == policy['bridgeApi'];
  }

  bool isCompatible(AdapterJson data) => _compatible(data);

  // 恢复内置后允许手动重装，但自动同步要等到下一个资源版本。
  bool skippedAfterRestore(int sequence) =>
      sequence <= _positive(_state['restoredSequence']);

  Future<AdapterJson> verifyIndex(
    Uint8List raw, {
    bool enforceWatermark = true,
  }) async {
    if (raw.length > (policy['indexLimit'] as int)) {
      throw const FormatException('索引过大');
    }
    final envelope = strictJson(raw) as AdapterJson;
    final encodedKey =
        envelope['keyId'] == adapterCiKeyId && adapterCiPublicKey.isNotEmpty
        ? adapterCiPublicKey
        : keys[envelope['keyId']];
    if (encodedKey == null) throw const FormatException('未知的适配签名密钥');
    final payload = base64Decode(envelope['payload'] as String);
    final signature = Signature(
      base64Decode(envelope['signature'] as String),
      publicKey: SimplePublicKey(
        base64Decode(encodedKey),
        type: KeyPairType.ed25519,
      ),
    );
    if (!await Ed25519().verify(payload, signature: signature)) {
      throw const FormatException('适配索引签名不正确');
    }
    final index = strictJson(payload) as AdapterJson;
    if (index['channel'] != policy['channel'] ||
        index['sequence'] is! int ||
        (index['sequence'] as int) < 1 ||
        index['publishedAt'] is! String ||
        DateTime.tryParse(index['publishedAt'] as String) == null) {
      throw const FormatException('适配索引格式无效');
    }
    if (enforceWatermark && (index['sequence'] as int) < highestIndex) {
      throw const FormatException('下载源返回了旧索引');
    }
    final candidates = index['candidates'] as List;
    if (candidates.isEmpty || candidates.length > 100) {
      throw const FormatException('候选列表无效');
    }
    final sequences = <int>{};
    for (final item in candidates) {
      final c = item as AdapterJson;
      final sequence = c['sequence'];
      if (sequence is! int ||
          sequence < 1 ||
          !sequences.add(sequence) ||
          c['bytes'] is! int ||
          (c['bytes'] as int) < 1 ||
          (c['bytes'] as int) > (policy['bundleLimit'] as int) ||
          c['sha256'] is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(c['sha256'] as String) ||
          c['file'] !=
              'adapters-$sequence-${(c['sha256'] as String).substring(0, 12)}.json' ||
          c['notes'] is! String ||
          (c['notes'] as String).length > 20000 ||
          c['schools'] is! List ||
          (c['schools'] as List).any((id) => id is! String)) {
        throw const FormatException('资源候选格式无效');
      }
      final compatibility = c['compatibility'] as AdapterJson;
      if (compatibility['platforms'] is! List ||
          (compatibility['platforms'] as List).isEmpty ||
          (compatibility['platforms'] as List).any(
            (p) => !['android', 'ios'].contains(p),
          ) ||
          compatibility['minBuild'] is! int ||
          compatibility['maxBuild'] is! int ||
          (compatibility['minBuild'] as int) < 1 ||
          (compatibility['maxBuild'] as int) <
              (compatibility['minBuild'] as int) ||
          compatibility['schemaVersion'] is! int ||
          compatibility['bridgeApi'] is! int) {
        throw const FormatException('适配兼容范围无效');
      }
    }
    return index;
  }

  Future<AdapterSnapshot> verifyBundle(
    Uint8List raw,
    AdapterCandidate candidate, {
    bool compatible = true,
  }) async {
    final input = _workerInput();
    final result = await Isolate.run(() async {
      final worker = _adapterWorker(input);
      return _snapshotData(
        await worker._verifyBundle(raw, candidate, compatible: compatible),
      );
    }, debugName: 'adapter-validation');
    return _snapshotFromData(result);
  }

  Future<AdapterSnapshot> _verifyBundle(
    Uint8List raw,
    AdapterCandidate candidate, {
    bool compatible = true,
    String? knownDigest,
  }) async {
    if (raw.length != candidate.size ||
        raw.length > (policy['bundleLimit'] as int) ||
        (knownDigest ?? (await Sha256().hash(raw)).bytesAsHex) !=
            candidate.digest) {
      throw const FormatException('适配资源摘要或长度不正确');
    }
    final data = strictJson(raw) as AdapterJson;
    final actual = data['compatibility'] as AdapterJson;
    final expected = candidate.data['compatibility'] as AdapterJson;
    if (data['sequence'] != candidate.sequence ||
        data['schemaVersion'] != policy['schemaVersion'] ||
        actual.length != expected.length ||
        expected.keys.any(
          (k) => k == 'platforms'
              ? !listEquals(actual[k] as List?, expected[k] as List?)
              : actual[k] != expected[k],
        )) {
      throw const FormatException('适配包与索引不一致');
    }
    if (compatible && !_compatible(candidate.data)) {
      throw const FormatException('此适配需要更新 App');
    }
    final catalog = (data['catalog'] as List).cast<AdapterJson>();
    final scripts = (data['scripts'] as AdapterJson).cast<String, String>();
    final licenses = (data['licenses'] as AdapterJson).cast<String, String>();
    if (catalog.isEmpty ||
        catalog.length > (policy['maxEntries'] as int) ||
        scripts.isEmpty ||
        scripts.length > (policy['maxEntries'] as int)) {
      throw const FormatException('适配数量超限');
    }
    final names = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]*\.js$');
    for (final e in scripts.entries) {
      if (!names.hasMatch(e.key) ||
          e.key == 'bridge.js' ||
          e.value.isEmpty ||
          utf8.encode(e.value).length > (policy['scriptLimit'] as int)) {
        throw const FormatException('适配脚本无效');
      }
    }
    for (final name in policy['requiredLicenses'] as List) {
      if (licenses[name]?.trim().isNotEmpty != true) {
        throw const FormatException('资源包缺少许可');
      }
    }
    final ids = <String>{};
    final httpOrigins = bundled.catalog
        .expand((e) => (e['origins'] as List).cast<String>())
        .where((o) => o.startsWith('http://'))
        .toSet();
    for (final row in catalog) {
      for (final key in [
        'id',
        'school',
        'title',
        'url',
        'script',
        'source',
        'status',
      ]) {
        if (row[key] is! String ||
            (row[key] as String).isEmpty ||
            (row[key] as String).length > 2048) {
          throw const FormatException('学校目录字段无效');
        }
      }
      for (final key in [
        'aliases',
        'category',
        'family',
        'accessNote',
        'reason',
        'path',
        'targetUrl',
        'redirectUrl',
        'prepareUrl',
        'semesterStart',
      ]) {
        if (row.containsKey(key) &&
            (row[key] is! String || (row[key] as String).length > 10000)) {
          throw const FormatException('学校目录可选字段无效');
        }
      }
      for (final key in ['prepareSelection', 'useDefaultPeriods']) {
        if (row.containsKey(key) && row[key] is! bool) {
          throw const FormatException('学校采集选项无效');
        }
      }
      for (final key in ['delayMs', 'weekCount']) {
        if (row.containsKey(key) &&
            (row[key] is! int ||
                (row[key] as int) < 0 ||
                (row[key] as int) > (key == 'delayMs' ? 30000 : 100))) {
          throw const FormatException('学校采集参数超限');
        }
      }
      if (row.containsKey('periods')) {
        final periods = row['periods'];
        final clock = RegExp(r'^(?:[01]\d|2[0-3]):[0-5]\d$');
        if (periods is! List ||
            periods.length > 100 ||
            periods.any(
              (p) =>
                  p is! List ||
                  p.length != 2 ||
                  p.any((t) => t is! String || !clock.hasMatch(t)),
            )) {
          throw const FormatException('学校作息格式无效');
        }
      }
      final id = row['id'] as String;
      if (id.startsWith('custom') ||
          !ids.add(id) ||
          !scripts.containsKey(row['script']) ||
          !['synthetic', 'script', 'unsupported'].contains(row['status']) ||
          (row['status'] == 'unsupported' &&
              (row['reason'] is! String ||
                  (row['reason'] as String).isEmpty))) {
        throw const FormatException('学校 ID、脚本引用或状态无效');
      }
      final origins = (row['origins'] as List).cast<String>();
      final capture = (row['captureOrigins'] as List).cast<String>();
      if (origins.isEmpty ||
          capture.isEmpty ||
          origins.length > 100 ||
          capture.length > 100) {
        throw const FormatException('学校域无效');
      }
      for (final origin in origins) {
        final uri = Uri.parse(origin);
        if (!['http', 'https'].contains(uri.scheme) ||
            uri.host.isEmpty ||
            uri.host.contains('*') ||
            uri.userInfo.isNotEmpty ||
            uri.origin != origin ||
            (uri.scheme == 'http' && !httpOrigins.contains(origin))) {
          throw const FormatException('学校域不在允许范围');
        }
      }
      final entry = Uri.parse(row['url'] as String);
      if (entry.userInfo.isNotEmpty ||
          !origins.contains(entry.origin) ||
          capture.any((o) => !origins.contains(o))) {
        throw const FormatException('学校入口或采集域无效');
      }
      for (final key in ['targetUrl', 'redirectUrl', 'prepareUrl']) {
        if (!row.containsKey(key)) continue;
        final uri = Uri.parse(row[key] as String);
        if (uri.userInfo.isNotEmpty || !origins.contains(uri.origin)) {
          throw const FormatException('学校跳转地址无效');
        }
      }
      if (row.containsKey('path') &&
          row['path'] != 'assets/adapters/${row['script']}') {
        throw const FormatException('脚本路径无效');
      }
    }
    final requiredIds = {
      ...bundled.catalog.map((e) => e['id']),
      if (_active != null) ..._active!.catalog.map((e) => e['id']),
    };
    if (!ids.containsAll(requiredIds)) {
      throw const FormatException('资源包删除了已有学校');
    }
    if (data['publishedAt'] is! String ||
        DateTime.tryParse(data['publishedAt'] as String) == null ||
        data['notes'] != candidate.notes) {
      throw const FormatException('资源说明无效');
    }
    return AdapterSnapshot(
      catalog: catalog,
      sequence: candidate.sequence,
      date: data['publishedAt'] as String,
      notes: candidate.notes,
      remote: true,
      licenses: licenses,
      scripts: scripts,
      loadScript: (name) async =>
          scripts[name] ?? (throw const FormatException('资源包缺少脚本')),
    );
  }

  void _recordDigest(AdapterCandidate c) {
    final old = _digests[c.sequence];
    if (old != null && old != c.digest) {
      throw const FormatException('同一资源序号对应不同摘要');
    }
    _digests[c.sequence] = c.digest;
  }

  Future<AdapterCandidate?> checkUpdate({
    bool automatic = false,
    DownloadCancel? cancel,
  }) {
    if (_checking != null) return _checking!;
    return _checking = _check(
      automatic,
      cancel,
    ).whenComplete(() => _checking = null);
  }

  Future<AdapterCandidate?> _check(
    bool automatic,
    DownloadCancel? cancel,
  ) async {
    await initialize();
    if (!enabled) return null;
    if (busy) throw StateError('正在下载适配');
    if (keys.isEmpty) throw const FormatException('尚未配置适配发布公钥');
    busy = true;
    notifyListeners();
    try {
      AdapterCandidate? selected;
      var valid = false;
      Object? failure;
      for (final source in sources) {
        cancel?.check();
        try {
          final raw = await download(
            source.resolve('index.json'),
            limit: policy['indexLimit'] as int,
            timeout: const Duration(seconds: 20),
            cancel: cancel,
          );
          final index = await verifyIndex(raw);
          if ((index['sequence'] as int) > highestIndex) selected = null;
          highestIndex = index['sequence'] as int;
          for (final data
              in (index['candidates'] as List).cast<AdapterJson>()) {
            final c = AdapterCandidate(data, raw, highestIndex, source: source);
            _recordDigest(c);
            if (_compatible(data) &&
                (!automatic || !skippedAfterRestore(c.sequence)) &&
                c.sequence >= highestResource &&
                c.sequence > current.sequence &&
                (selected == null || c.sequence > selected.sequence)) {
              selected = c;
            }
          }
          await _saveState();
          valid = true;
          if (automatic) break;
        } catch (e) {
          failure = e;
        }
      }
      cancel?.check();
      if (!valid) throw failure ?? const HttpException('没有可用的下载源');
      available = selected;
      return selected;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> install(
    AdapterCandidate candidate, {
    DownloadCancel? cancel,
  }) async {
    await initialize();
    if (!enabled || busy) throw StateError('当前无法更新适配');
    if (candidate.indexSequence < highestIndex ||
        candidate.sequence < highestResource) {
      throw const FormatException('适配版本已经过期，请重新检查');
    }
    busy = true;
    _downloading = true;
    progress.value = 0;
    notifyListeners();
    Directory? staging;
    try {
      // 页面可能持有较早的候选，应用前仍需重新验签。
      final index = await verifyIndex(candidate.envelope);
      if (!(index['candidates'] as List).any(
        (c) => jsonEncode(c) == jsonEncode(candidate.data),
      )) {
        throw const FormatException('未经验证的资源候选');
      }
      final root = await directory();
      staging = Directory('${root.path}/staging/download');
      Object? failure;
      Uint8List? bytes;
      AdapterSnapshot? snapshot;
      // 主源不可用时，优先从刚刚成功返回索引的镜像取包，避免重复超时。
      final preferred = candidate.source;
      for (final source in {
        if (preferred != null && sources.contains(preferred)) preferred,
        ...sources,
      }) {
        cancel?.check();
        try {
          final raw = await download(
            source.resolve(candidate.file),
            limit: candidate.size,
            timeout: const Duration(seconds: 120),
            cancel: cancel,
            progress: (count) => progress.value = count,
          );
          snapshot = await verifyBundle(raw, candidate);
          bytes = raw;
          break;
        } catch (e) {
          failure = e;
        }
      }
      cancel?.check();
      if (snapshot == null || bytes == null) {
        throw failure ?? const HttpException('所有下载源都失败');
      }
      await staging.create(recursive: true);
      await _atomic(File('${staging.path}/bundle.json'), bytes);
      await _atomic(File('${staging.path}/index.json'), candidate.envelope);
      cancel?.check();
      final id = '${candidate.sequence}-${candidate.digest}';
      final destination = Directory('${root.path}/snapshots/$id');
      await destination.parent.create(recursive: true);
      if (!await destination.exists()) {
        await staging.rename(destination.path);
      } else {
        // 同名磁盘目录可能已经损坏，提交指针前以已验证字节修复。
        await _atomic(File('${destination.path}/bundle.json'), bytes);
        await _atomic(
          File('${destination.path}/index.json'),
          candidate.envelope,
        );
      }
      cancel?.check();
      final nextState = <String, dynamic>{..._state, 'active': id}
        ..remove('restoredSequence');
      final previous = _state;
      final previousHighest = highestResource;
      _state = nextState;
      highestResource = candidate.sequence;
      _recordDigest(candidate);
      try {
        await _saveState();
      } catch (_) {
        _state = previous;
        highestResource = previousHighest;
        rethrow;
      }
      _active = snapshot;
      available = null;
      recoveryNotice = null;
    } finally {
      try {
        if (staging != null && await staging.exists()) {
          await staging.delete(recursive: true);
        }
      } catch (_) {
        /* 下次启动清理残留下载。 */
      }
      _downloading = false;
      busy = false;
      notifyListeners();
    }
  }

  Future<void> restoreBundled() async {
    await initialize();
    if (!enabled || busy) return;
    final old = _state;
    _state = {..._state, 'restoredSequence': highestResource}..remove('active');
    try {
      await _saveState();
    } catch (_) {
      _state = old;
      rethrow;
    }
    _active = null;
    available = null;
    notifyListeners();
  }

  Future<void> _saveState() async {
    final root = await directory();
    _state = {
      ..._state,
      'highestIndex': highestIndex,
      'highestResource': highestResource,
      'digests': {
        for (final item in _digests.entries) item.key.toString(): item.value,
      },
    };
    await _atomic(
      File('${root.path}/state.json'),
      utf8.encode(jsonEncode(_state)),
    );
  }
}

// 后台 isolate 只接收普通数据，不携带 AssetBundle、通知器或平台通道。
AdapterRepository _adapterWorker(AdapterJson input) {
  final baseline = (input['baseline'] as List).cast<AdapterJson>();
  final worker = AdapterRepository(
    bundle: rootBundle,
    directory: () async => Directory(input['root'] as String),
    enabled: true,
    targetPlatform: input['platform'] as String,
    build: input['build'] as int,
    keys: (input['keys'] as Map).cast<String, String>(),
  );
  worker.policy = input['policy'] as AdapterJson;
  worker.bundled = AdapterSnapshot(
    catalog: baseline,
    sequence: worker.policy['bundledSequence'] as int,
    loadScript: (_) async => throw UnsupportedError('后台校验不读取随包脚本'),
  );
  if (input['activeCatalog'] != null) {
    worker._active = AdapterSnapshot(
      catalog: (input['activeCatalog'] as List).cast<AdapterJson>(),
      loadScript: (_) async => throw UnsupportedError('后台校验不执行脚本'),
    );
  }
  return worker;
}

Future<AdapterJson> _readAdapterCache(AdapterJson input) async {
  final worker = _adapterWorker(input);
  try {
    await worker._loadRemoteWorker();
  } catch (_) {
    // 状态写入失败时也要带回已验证的最高序号，不能因切换 isolate 丢失证据。
    worker._active = null;
    worker.recoveryNotice = '已切回内置适配';
  }
  return {
    'state': worker._state,
    'highestIndex': worker.highestIndex,
    'highestResource': worker.highestResource,
    'digests': worker._digests,
    'notice': worker.recoveryNotice,
    'active': worker._active == null ? null : _snapshotData(worker._active!),
  };
}

AdapterJson _snapshotData(AdapterSnapshot snapshot) => {
  'catalog': snapshot.catalog,
  'scripts': snapshot._scripts,
  'licenses': snapshot.licenses,
  'sequence': snapshot.sequence,
  'date': snapshot.date,
  'notes': snapshot.notes,
};

AdapterSnapshot _snapshotFromData(AdapterJson data) {
  final scripts = Map<String, String>.unmodifiable(
    (data['scripts'] as Map).cast<String, String>(),
  );
  return AdapterSnapshot(
    catalog: (data['catalog'] as List).cast<AdapterJson>(),
    remote: true,
    sequence: data['sequence'] as int,
    date: data['date'] as String,
    notes: data['notes'] as String,
    licenses: (data['licenses'] as Map).cast<String, String>(),
    scripts: scripts,
    loadScript: (name) async =>
        scripts[name] ?? (throw const FormatException('资源包缺少脚本')),
  );
}

Future<Uint8List> _readLimited(File file, int limit) async {
  if (await file.length() > limit) throw const FormatException('资源文件过大');
  return file.readAsBytes();
}

Future<void> _atomic(File file, List<int> bytes) async {
  await file.parent.create(recursive: true);
  final temp = File('${file.path}.tmp');
  await temp.writeAsBytes(bytes, flush: true);
  await temp.rename(file.path);
}

extension _HashHex on Hash {
  String get bytesAsHex =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

AdapterRepository? _repository;
AdapterRepository get adapterRepository => _repository ??= AdapterRepository(
  bundle: rootBundle,
  directory: () async => Directory(
    '${(await getApplicationSupportDirectory()).path}/adapter-resources',
  ),
  enabled: remoteUpdatesEnabled && !Platform.isIOS,
  targetPlatform: Platform.isIOS ? 'ios' : 'android',
  keys: adapterPublicKey.isEmpty ? const {} : {adapterKeyId: adapterPublicKey},
  sources: fullEdition
      ? {
          Uri.parse(adapterPrimarySource),
          Uri.parse(adapterGithubSource),
          if (adapterMirror.isNotEmpty) Uri.parse(adapterMirror),
          Uri.parse(adapterReleaseSource),
        }.toList()
      : const [],
);
