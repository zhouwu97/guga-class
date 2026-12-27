import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import '../edition.dart';
import '../app_info.dart';
import '../error_log.dart';
import 'adapters.dart';
import 'app_release.dart';
import 'transport.dart';
import 'lifecycle.dart';
import 'notice.dart';

typedef AppReleaseCheck = Future<Release?> Function({DownloadCancel? cancel});
typedef NoticeFetch = Future<Uint8List> Function({DownloadCancel? cancel});

class UpdateChecker extends ChangeNotifier {
  UpdateChecker({
    required this.adapters,
    required this.stateFile,
    required this.enabled,
    this.installStamp = 'full-$appBuild',
    this.loadInstallStamp,
    DateTime Function()? now,
    this.fetchApp = fetchLatestRelease,
    this.fetchNotice = fetchNoticeEnvelope,
    this.build = appBuild,
  }) : now = now ?? DateTime.now;
  final AdapterRepository adapters;
  final Future<File> Function() stateFile;
  final bool enabled;
  final String installStamp;
  final Future<String> Function()? loadInstallStamp;
  final DateTime Function() now;
  final AppReleaseCheck fetchApp;
  final NoticeFetch fetchNotice;
  final int build;
  Future<RemoteNotice?>? _noticeTask;
  RemoteNotice? notice;

  /// 还没看过的第一条公告；首页据此弹一次。
  Announcement? get pendingAnnouncement {
    final seen = (_state['seenNotices'] as List? ?? const []).toSet();
    return notice?.announcements.where((a) => !seen.contains(a.id)).firstOrNull;
  }

  AdapterJson _state = {};
  Future<void>? _loading;
  Future<void> _writing = Future.value();
  Future<Release?>? _appTask;
  Future<AdapterCandidate?>? _adapterTask;
  final _tokens = <DownloadCancel>{};
  bool foreground = true;
  bool get automatic => _state['automatic'] != false;
  Release? appRelease;
  bool get appUnread =>
      appRelease != null &&
      isNewerVersion(appRelease!.version, _state['seenApp'] as String? ?? '0');

  /// 自动弹窗：每个新版本只弹一次；在关于页看过的也不再弹，红点照常由 [appUnread] 管。
  bool get appPromptDue =>
      appUnread &&
      isNewerVersion(
        appRelease!.version,
        _state['promptedApp'] as String? ?? '0',
      );
  bool get adapterUnread =>
      adapters.available != null &&
      adapters.available!.sequence > (_state['seenAdapter'] as int? ?? 0);
  DateTime? lastSuccess(String kind) =>
      DateTime.tryParse(_state['${kind}Success'] as String? ?? '');

  Future<void> initialize() => _loading ??= _load();
  Future<void> _load() async {
    if (!enabled) return;
    try {
      _state =
          jsonDecode(await (await stateFile()).readAsString()) as AdapterJson;
    } catch (_) {
      _state = {};
    }
    final stamp = await loadInstallStamp?.call() ?? installStamp;
    final changed = _state['install'] != stamp;
    if (changed) {
      _state['install'] = stamp;
      for (final kind in ['app', 'notice']) {
        _state['${kind}NotBefore'] = now()
            .add(const Duration(hours: 24))
            .toUtc()
            .toIso8601String();
        _state.remove('${kind}Attempt');
      }
    }
    // 升级后立即按新构建号选包，也兼容旧版留下的首日免检时间。
    if (changed || _state.containsKey('adapterNotBefore')) {
      _state.remove('adapterNotBefore');
      _state.remove('adapterAttempt');
      _state.remove('adapterSuccess');
      await _save();
    }
    try {
      final saved = _state['release'] as AdapterJson?;
      if (saved != null &&
          isNewerVersion(saved['version'] as String, appVersion)) {
        appRelease = (
          version: saved['version'] as String,
          url: saved['url'] as String,
          notes: saved['notes'] as String,
          date: DateTime.tryParse(saved['date'] as String? ?? ''),
          size: saved['size'] as int?,
          download: saved['download'] as String?,
          sums: saved['sums'] as String?,
          source: saved['source'] as String? ?? 'GitHub',
        );
      }
      final raw = _state['adapterIndex'] as String?;
      if (raw != null) {
        await adapters.initialize();
        final envelope = base64Decode(raw);
        final index = await adapters.verifyIndex(envelope);
        final matches =
            (index['candidates'] as List)
                .cast<AdapterJson>()
                .where(
                  (c) =>
                      adapters.isCompatible(c) &&
                      !adapters.skippedAfterRestore(c['sequence'] as int) &&
                      (c['sequence'] as int) > adapters.current.sequence &&
                      (c['sequence'] as int) >= adapters.highestResource,
                )
                .toList()
              ..sort(
                (a, b) =>
                    (b['sequence'] as int).compareTo(a['sequence'] as int),
              );
        if (matches.isNotEmpty) {
          adapters.available = AdapterCandidate(
            matches.first,
            envelope,
            index['sequence'] as int,
          );
        }
      }
    } catch (_) {
      /* 缓存只用于展示提示，安装时仍需完整校验。 */
    }
    try {
      final raw = _state['noticeEnvelope'] as String?;
      if (raw != null) notice = await _verifyNotice(base64Decode(raw));
    } catch (_) {
      /* 缓存的公告验不过就当没有，下次检查再取。 */
    }
    _publish();
  }

  Future<void> _save() {
    final bytes = jsonEncode(_state);
    final task = _writing.catchError((_) {}).then((_) async {
      final file = await stateFile();
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(bytes, flush: true);
      await temp.rename(file.path);
    });
    _writing = task;
    return task;
  }

  void _publish() {
    newerVersion.value = appUnread ? appRelease!.version : null;
    remoteNotice.value = notice;
    notifyListeners();
  }

  Future<void> setAutomatic(bool value) async {
    await initialize();
    _state['automatic'] = value;
    if (!value) {
      for (final token in _automaticTokens.toList()) {
        token.cancel();
      }
    }
    await _save();
    _publish();
    if (value) await syncSchoolAdapters();
  }

  Future<void> markAppSeen() async {
    await initialize();
    if (!enabled) return;
    if (appRelease != null) {
      _state['seenApp'] = appRelease!.version;
      _state['promptedApp'] = appRelease!.version;
    }
    await _save();
    _publish();
  }

  Future<void> markAppPrompted() async {
    await initialize();
    if (!enabled || appRelease == null) return;
    _state['promptedApp'] = appRelease!.version;
    await _save();
    _publish();
  }

  Future<void> markAnnouncementSeen(String id) async {
    await initialize();
    if (!enabled) return;
    final seen = [...(_state['seenNotices'] as List? ?? const []), id];
    // 只留最近 100 条，旧公告早已过期。
    _state['seenNotices'] = seen.length > 100
        ? seen.sublist(seen.length - 100)
        : seen;
    await _save();
    _publish();
  }

  Future<RemoteNotice> _verifyNotice(Uint8List raw) =>
      verifyNotice(raw, keys: adapters.keys, build: build, now: now());

  Future<RemoteNotice?> checkNotice({bool automatic = false}) {
    if (_noticeTask != null) return _noticeTask!;
    return _noticeTask = _checkNotice(
      automatic,
    ).whenComplete(() => _noticeTask = null);
  }

  Future<RemoteNotice?> _checkNotice(bool auto) async {
    await initialize();
    if (!enabled || !foreground || adapters.keys.isEmpty) return null;
    final token = DownloadCancel();
    _tokens.add(token);
    if (auto) _automaticTokens.add(token);
    _state['noticeAttempt'] = now().toUtc().toIso8601String();
    _state['noticeFailed'] = true;
    await _save();
    try {
      final raw = await fetchNotice(cancel: token);
      token.check();
      final fresh = await _verifyNotice(raw);
      // 下载源回退到旧文件时保留手上更新的那份。
      if (fresh.sequence >= (_state['noticeSequence'] as int? ?? 0)) {
        notice = fresh;
        _state['noticeSequence'] = fresh.sequence;
        _state['noticeEnvelope'] = base64Encode(raw);
      }
      _state['noticeSuccess'] = now().toUtc().toIso8601String();
      _state['noticeFailed'] = false;
      await _save();
      _publish();
      return notice;
    } catch (error, stack) {
      if (!token.cancelled) {
        ErrorLog.instance.report(
          ErrorKind.update,
          error,
          stack,
          title: '检查公告没成功',
        );
      }
      rethrow;
    } finally {
      _tokens.remove(token);
      _automaticTokens.remove(token);
    }
  }

  Future<void> markAdapterSeen() async {
    await initialize();
    if (!enabled) return;
    if (adapters.available != null) {
      _state['seenAdapter'] = adapters.available!.sequence;
    }
    await _save();
    _publish();
  }

  bool due(
    String kind, {
    Duration interval = const Duration(hours: 24),
    Duration retry = const Duration(hours: 6),
  }) {
    final notBefore = DateTime.tryParse(
      _state['${kind}NotBefore'] as String? ?? '',
    );
    if (notBefore != null && now().isBefore(notBefore)) return false;
    final success = lastSuccess(kind);
    final attempt = DateTime.tryParse(
      _state['${kind}Attempt'] as String? ?? '',
    );
    if (attempt != null &&
        (_state['${kind}Failed'] == true ||
            success == null ||
            attempt.isAfter(success))) {
      return now().difference(attempt) >= retry;
    }
    return success == null || now().difference(success) >= interval;
  }

  void setForeground(bool value) {
    foreground = value;
    if (!value) {
      for (final token in _tokens.toList()) {
        token.cancel();
      }
    }
  }

  final _automaticTokens = <DownloadCancel>{};
  Future<void> handleLifecycle(AppLifecycleState state) async {
    if (updatesInBackground(state)) {
      setForeground(false);
    } else if (state == AppLifecycleState.resumed) {
      setForeground(true);
      await checkDue();
    }
  }

  Future<void> checkDue() async {
    if (!enabled || !adapters.enabled) return;
    await initialize();
    if (!foreground || !automatic) return;
    await Future.wait([
      if (due('app'))
        checkApp(automatic: true).then<void>((_) {}).catchError((_) {}),
      syncSchoolAdapters(),
      if (due('notice'))
        checkNotice(automatic: true).then<void>((_) {}).catchError((_) {}),
    ]);
  }

  /// 进入导入页时更及时地查一次。只请求公共索引，不发送搜索词。
  Future<void> syncSchoolAdapters({bool openingDirectory = false}) async {
    if (!enabled || !adapters.enabled || adapters.keys.isEmpty) return;
    await initialize();
    if (!foreground || !automatic || adapters.busy) return;
    if (!due(
      'adapter',
      interval: openingDirectory
          ? const Duration(minutes: 15)
          : const Duration(hours: 24),
      retry: openingDirectory
          ? const Duration(minutes: 5)
          : const Duration(hours: 6),
    )) {
      return;
    }
    try {
      await checkAdapters(automatic: true);
    } catch (_) {
      // 自动请求失败已记录，目录继续使用上次成功的快照。
    }
  }

  Future<Release?> checkApp({bool automatic = false}) {
    if (_appTask != null) return _appTask!;
    return _appTask = _checkApp(automatic).whenComplete(() => _appTask = null);
  }

  Future<Release?> _checkApp(bool auto) async {
    await initialize();
    if (!enabled || !foreground) return null;
    final token = DownloadCancel();
    _tokens.add(token);
    if (auto) _automaticTokens.add(token);
    _state['appAttempt'] = now().toUtc().toIso8601String();
    _state['appFailed'] = true;
    await _save();
    try {
      final release = await fetchApp(cancel: token);
      token.check();
      appRelease =
          release != null && isNewerVersion(release.version, appVersion)
          ? release
          : null;
      _state['release'] = appRelease == null
          ? null
          : {
              'version': release!.version,
              'url': release.url,
              'notes': release.notes,
              'date': release.date?.toUtc().toIso8601String(),
              'size': release.size,
              'download': release.download,
              'sums': release.sums,
              'source': release.source,
            };
      _state['appSuccess'] = now().toUtc().toIso8601String();
      _state['appFailed'] = false;
      await _save();
      _publish();
      return release;
    } catch (error, stack) {
      if (!token.cancelled) {
        ErrorLog.instance.report(
          ErrorKind.update,
          error,
          stack,
          title: '检查新版本没成功',
        );
      }
      rethrow;
    } finally {
      _tokens.remove(token);
      _automaticTokens.remove(token);
    }
  }

  Future<AdapterCandidate?> checkAdapters({bool automatic = false}) {
    if (_adapterTask != null) return _adapterTask!;
    return _adapterTask = _checkAdapters(
      automatic,
    ).whenComplete(() => _adapterTask = null);
  }

  Future<AdapterCandidate?> _checkAdapters(bool auto) async {
    await initialize();
    if (!enabled || !adapters.enabled || !foreground || (auto && !automatic)) {
      return null;
    }
    final token = DownloadCancel();
    _tokens.add(token);
    if (auto) _automaticTokens.add(token);
    _state['adapterAttempt'] = now().toUtc().toIso8601String();
    _state['adapterFailed'] = true;
    try {
      await _save();
      token.check();
      final candidate = await adapters.checkUpdate(
        automatic: auto,
        cancel: token,
      );
      token.check();
      _state['adapterIndex'] = candidate == null
          ? null
          : base64Encode(candidate.envelope);
      if (auto && candidate != null) {
        await adapters.install(candidate, cancel: token);
        _state.remove('adapterIndex');
      }
      _state['adapterSuccess'] = now().toUtc().toIso8601String();
      _state['adapterFailed'] = false;
      await _save();
      _publish();
      return adapters.available;
    } catch (error, stack) {
      if (token.cancelled) {
        // 切后台或关闭开关不算失败，回到前台可以继续同步。
        _state.remove('adapterAttempt');
      } else {
        ErrorLog.instance.report(
          ErrorKind.update,
          error,
          stack,
          title: auto ? '自动同步学校适配没成功' : '检查学校适配没成功',
        );
      }
      await _save();
      rethrow;
    } finally {
      _tokens.remove(token);
      _automaticTokens.remove(token);
    }
  }
}

UpdateChecker? _checker;
UpdateChecker get updateChecker => _checker ??= UpdateChecker(
  adapters: adapterRepository,
  stateFile: () async => File(
    '${(await getApplicationSupportDirectory()).path}/update-check.json',
  ),
  enabled: fullEdition,
  loadInstallStamp: recordInstalledEdition,
);
