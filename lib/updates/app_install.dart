import 'dart:convert';
import 'dart:io';

import 'package:cryptography/dart.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../platform/projection.dart' show schedulePlatform;
import 'app_release.dart';
import 'transport.dart';

/// 安装包大小上限：完整版通用包目前几十 MB，留足余量又不至于被塞进无限大的响应。
const _apkLimit = 300 * 1048576;

/// 安装前的校验没通过；[message] 直接给用户看。
class InstallCheckFailed implements Exception {
  const InstallCheckFailed(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 取下载地址里的文件名；不像安装包文件名时退回固定名字，避免路径穿越。
String apkFileName(String url) {
  final segments = Uri.parse(url).pathSegments;
  final name = segments.isEmpty ? '' : segments.last;
  return RegExp(r'^[A-Za-z0-9._-]+\.apk$').hasMatch(name) ? name : 'update.apk';
}

/// 把 [release] 的完整版安装包下到缓存目录的 updates/ 下并校验 SHA-256。
/// Release 附了 SHA256SUMS.txt 时必须对得上；没附时只靠安装前的签名检查。
Future<File> downloadAppUpdate(
  Release release, {
  DownloadCancel? cancel,
  void Function(int received, int? total)? progress,
  Future<Directory> Function()? directory,
}) async {
  final url = release.download;
  if (url == null) throw const InstallCheckFailed('这个版本没有附带安装包');
  final name = apkFileName(url);
  String? expected;
  if (release.sums != null) {
    final sums = await downloadUpdate(
      Uri.parse(release.sums!),
      limit: 64 * 1024,
      timeout: const Duration(seconds: 20),
      cancel: cancel,
    );
    expected = checksumFor(utf8.decode(sums, allowMalformed: true), name);
    if (expected == null) {
      throw const InstallCheckFailed('校验清单里没有这个安装包');
    }
  }
  final base = await (directory ?? getTemporaryDirectory)();
  final dir = Directory('${base.path}/updates');
  // 只保留这一次的安装包，旧版本下载残留一并清掉。
  if (await dir.exists()) await dir.delete(recursive: true);
  final file = File('${dir.path}/$name');
  final hash = const DartSha256().newHashSink();
  await downloadUpdateToFile(
    Uri.parse(url),
    file,
    limit: _apkLimit,
    timeout: const Duration(minutes: 30),
    cancel: cancel,
    progress: progress,
    onChunk: hash.add,
  );
  hash.close();
  final actual = (await hash.hash()).bytes
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  if (expected != null && actual != expected) {
    await file.delete().catchError((_) => file);
    throw const InstallCheckFailed('安装包校验失败，可能下载不完整，请重试');
  }
  return file;
}

/// 安装结果：已打开系统安装界面，或用户没有允许安装未知应用。
enum InstallResult { started, needsPermission }

/// 交给系统安装器。原生端会先确认包名、签名一致且版本更新，不通过时抛 [InstallCheckFailed]。
Future<InstallResult> installAppUpdate(File apk) async {
  try {
    final result = await schedulePlatform.invokeMethod<String>(
      'installApk',
      apk.path,
    );
    return result == 'permission'
        ? InstallResult.needsPermission
        : InstallResult.started;
  } on PlatformException catch (e) {
    throw InstallCheckFailed(e.message ?? '无法打开系统安装界面');
  }
}

/// 安装界面关掉或者装完后，缓存里的安装包就没用了；启动时顺手清掉。
/// 一小时内下载的先留着：系统安装器可能正在读它。
Future<void> clearDownloadedUpdates() async {
  try {
    final dir = Directory('${(await getTemporaryDirectory()).path}/updates');
    if (!await dir.exists()) return;
    final fresh = DateTime.now().subtract(const Duration(hours: 1));
    await for (final entry in dir.list()) {
      if ((await entry.stat()).modified.isBefore(fresh)) {
        await entry.delete(recursive: true);
      }
    }
  } catch (_) {
    /* 缓存清理失败不影响使用。 */
  }
}
