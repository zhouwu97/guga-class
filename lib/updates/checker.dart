import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import '../edition.dart';
import '../app_info.dart';
import 'adapters.dart';
import 'app_release.dart';
import 'transport.dart';
import 'lifecycle.dart';

typedef AppReleaseCheck = Future<Release?> Function({DownloadCancel? cancel});

class UpdateChecker extends ChangeNotifier {
  UpdateChecker({
    required this.adapters,
    required this.stateFile,
    required this.enabled,
    this.installStamp = 'full-$appBuild',
    this.loadInstallStamp,
    DateTime Function()? now,
    this.fetchApp = fetchLatestRelease,
  }) : now = now ?? DateTime.now;
  final AdapterRepository adapters;
  final Future<File> Function() stateFile;
  final bool enabled;
  final String installStamp;
  final Future<String> Function()? loadInstallStamp;
  final DateTime Function() now;
  final AppReleaseCheck fetchApp;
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
    if (_state['install'] != stamp) {
      _state['install'] = stamp;
      for (final kind in ['app', 'adapter']) {
        _state['${kind}NotBefore'] = now()
            .add(const Duration(hours: 24))
            .toUtc()
            .toIso8601String();
        _state.remove('${kind}Attempt');
      }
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

  Future<void> markAdapterSeen() async {
    await initialize();
    if (!enabled) return;
    if (adapters.available != null) {
      _state['seenAdapter'] = adapters.available!.sequence;
    }
    await _save();
    _publish();
  }

  bool due(String kind) {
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
      return now().difference(attempt) >= const Duration(hours: 6);
    }
    return success == null ||
        now().difference(success) >= const Duration(hours: 24);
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
      if (due('adapter'))
        checkAdapters(automatic: true).then<void>((_) {}).catchError((_) {}),
    ]);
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
            };
      _state['appSuccess'] = now().toUtc().toIso8601String();
      _state['appFailed'] = false;
      await _save();
      _publish();
      return release;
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
    if (!enabled || !foreground) return null;
    final token = DownloadCancel();
    _tokens.add(token);
    if (auto) _automaticTokens.add(token);
    _state['adapterAttempt'] = now().toUtc().toIso8601String();
    _state['adapterFailed'] = true;
    await _save();
    try {
      final candidate = await adapters.checkUpdate(
        automatic: auto,
        cancel: token,
      );
      token.check();
      _state['adapterIndex'] = candidate == null
          ? null
          : base64Encode(candidate.envelope);
      _state['adapterSuccess'] = now().toUtc().toIso8601String();
      _state['adapterFailed'] = false;
      await _save();
      _publish();
      return candidate;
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
