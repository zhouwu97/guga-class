import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'dart:math' as math;
import 'transport.dart';

/// 未读的 App 新版本，供设置行显示红点。
final newerVersion = ValueNotifier<String?>(null);

typedef Release = ({
  String version,
  String url,
  String notes,
  DateTime? date,
  int? size,

  /// 完整版 APK 的直接下载地址；Release 没有附带安装包时为空，改开 [url]。
  String? download,

  /// 同一个 Release 里 SHA256SUMS.txt 的下载地址，应用内安装前用它校验。
  String? sums,

  /// 发布源的名字（Gitee 或 GitHub），只用于界面说明安装包来自哪里。
  String source,
});

/// 国内访问更稳的 Gitee 镜像仓库，Release 由发布流程从 GitHub 同步过去。
const giteeRepo = 'chunhezi/guga-class';
const githubRepo = 'zhouwu97/guga-class';

/// 比较 1.2.0、v1.2、1.1.0-beta.1 这类版本号：数字段逐段比较，缺的段按 0；
/// 数字相同时带「-后缀」的预发布版低于正式版；「+」后的构建号不参与比较。
bool isNewerVersion(String tag, String current) =>
    _compareVersions(tag, current) > 0;

int _compareVersions(String a, String b) {
  (List<int>, String?) parse(String v) {
    final plain = v.trim().replaceFirst(RegExp('^[vV]'), '').split('+').first;
    final dash = plain.indexOf('-');
    final core = dash < 0 ? plain : plain.substring(0, dash);
    final pre = dash < 0 ? null : plain.substring(dash + 1);
    return (
      RegExp(r'\d+').allMatches(core).map((m) => int.parse(m[0]!)).toList(),
      pre == null || pre.isEmpty ? null : pre,
    );
  }

  final (x, xp) = parse(a);
  final (y, yp) = parse(b);
  for (var i = 0; i < math.max(x.length, y.length); i++) {
    final m = i < x.length ? x[i] : 0, n = i < y.length ? y[i] : 0;
    if (m != n) return m.compareTo(n);
  }
  if (xp == yp) return 0;
  if (xp == null) return 1;
  if (yp == null) return -1;
  return _comparePre(xp, yp);
}

/// 预发布后缀按点分段：数字段按数值比，其余按字符比，段少的较低。
int _comparePre(String a, String b) {
  final x = a.split('.'), y = b.split('.');
  for (var i = 0; i < math.min(x.length, y.length); i++) {
    final m = int.tryParse(x[i]), n = int.tryParse(y[i]);
    final c = m != null && n != null
        ? m.compareTo(n)
        : m != null
        ? -1
        : n != null
        ? 1
        : x[i].compareTo(y[i]);
    if (c != 0) return c;
  }
  return x.length.compareTo(y.length);
}

/// App 正式版的标签：v1.2.3 或 1.2.3。适配资源等其他 Release（如
/// adapter-stable-v1）即使没有标成预发布，也不会被当成 App 版本。
final _appTag = RegExp(r'^[vV]?\d+\.\d+\.\d+$');

/// 镜像先创建发布页再上传附件。未传齐时优先用同版或更新的 GitHub 安装包。
/// 请求合并与进入后台后的取消由调用者负责。
Future<Release?> fetchLatestRelease({DownloadCancel? cancel}) async {
  Release? gitee;
  try {
    gitee = await fetchGiteeRelease(cancel: cancel);
    if (gitee?.download != null && gitee?.sums != null) return gitee;
  } on UpdateCancelled {
    rethrow;
  } catch (_) {
    /* Gitee 不可用时退回 GitHub。 */
  }
  cancel?.check();
  try {
    final github = await fetchGithubRelease(cancel: cancel);
    if (gitee == null) return github;
    if (github == null || isNewerVersion(gitee.version, github.version)) {
      return gitee;
    }
    if (github.version == gitee.version && github.download == null) {
      return gitee;
    }
    return github;
  } on UpdateCancelled {
    rethrow;
  } catch (_) {
    cancel?.check();
    if (gitee == null) rethrow;
    return gitee;
  }
}

Future<List<Map<String, dynamic>>?> _releaseList(
  Uri uri, {
  DownloadCancel? cancel,
  String? accept,
}) async {
  try {
    final bytes = await downloadUpdate(
      uri,
      limit: 4 * 1048576,
      timeout: const Duration(seconds: 20),
      cancel: cancel,
      accept: accept,
    );
    return (jsonDecode(utf8.decode(bytes)) as List)
        .cast<Map<String, dynamic>>();
  } on UpdateHttpException catch (e) {
    if (e.statusCode == HttpStatus.notFound) return null;
    rethrow;
  }
}

Future<Release?> fetchGithubRelease({DownloadCancel? cancel}) async {
  final releases = await _releaseList(
    Uri.parse('https://api.github.com/repos/$githubRepo/releases?per_page=30'),
    cancel: cancel,
    accept: 'application/vnd.github+json',
  );
  return releases == null
      ? null
      : pickRelease(
          releases,
          source: 'GitHub',
          page: (r) => r['html_url'] as String,
        );
}

/// Gitee 的接口与 GitHub 相似，但没有 html_url、附件不带大小，发布时间叫 created_at。
Future<Release?> fetchGiteeRelease({DownloadCancel? cancel}) async {
  final releases = await _releaseList(
    Uri.parse(
      'https://gitee.com/api/v5/repos/$giteeRepo/releases?page=1&per_page=30&direction=desc',
    ),
    cancel: cancel,
    accept: 'application/json',
  );
  return releases == null
      ? null
      : pickRelease(
          releases,
          source: 'Gitee',
          page: (r) =>
              'https://gitee.com/$giteeRepo/releases/tag/${Uri.encodeComponent(r['tag_name'] as String)}',
        );
}

/// 从 Release 列表里挑出版本号最高的 App 正式版；没有则返回 null。
Release? pickRelease(
  List<Map<String, dynamic>> releases, {
  required String source,
  required String Function(Map<String, dynamic>) page,
}) {
  Map<String, dynamic>? best;
  for (final r in releases) {
    final tag = r['tag_name'];
    if (r['draft'] == true || r['prerelease'] == true) continue;
    if (tag is! String || !_appTag.hasMatch(tag)) continue;
    if (best == null || isNewerVersion(tag, best['tag_name'] as String)) {
      best = r;
    }
  }
  if (best == null) return null;
  final assets = (best['assets'] as List? ?? const [])
      .cast<Map<String, dynamic>>();
  bool downloadable(Map<String, dynamic> asset) {
    final url = asset['browser_download_url'];
    if (url is! String) return false;
    final uri = Uri.tryParse(url);
    return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty;
  }

  // 同一发布页也有商店版和手表版，不能拿它们替代手机完整版。
  final files = assets.where(downloadable);
  Map<String, dynamic>? apkFor(String abi) => files
      .where((a) => (a['name'] as String? ?? '').endsWith('-full-$abi.apk'))
      .firstOrNull;
  final apk = apkFor('arm64') ?? apkFor('universal');
  final sums = files
      .where((a) => a['name'] == 'SHA256SUMS.txt')
      .firstOrNull?['browser_download_url'];
  return (
    version: (best['tag_name'] as String).replaceFirst(RegExp('^[vV]'), ''),
    url: page(best),
    notes: (best['body'] as String? ?? '').trim(),
    date: DateTime.tryParse(
      best['published_at'] as String? ?? best['created_at'] as String? ?? '',
    )?.toLocal(),
    size: apk?['size'] as int?,
    download: apk?['browser_download_url'] as String?,
    sums: sums is String ? sums : null,
    source: source,
  );
}

/// 从 SHA256SUMS.txt 里找出某个文件的摘要（小写十六进制）；没有这一行返回 null。
String? checksumFor(String sums, String fileName) {
  for (final line in const LineSplitter().convert(sums)) {
    final m = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+)$').firstMatch(line.trim());
    if (m != null && m[2]!.trim() == fileName) return m[1]!.toLowerCase();
  }
  return null;
}

/// 把 Release 的 Markdown 说明整理成弹窗里的纯文本：去掉标题井号、
/// 列表符号换成圆点、链接只留文字，删掉 GitHub 自动附加的对比链接行。
String releaseNotesText(String markdown) {
  final lines = <String>[];
  for (var line in markdown.replaceAll('\r\n', '\n').split('\n')) {
    line = line.trimRight();
    if (line.startsWith('**Full Changelog**')) continue;
    line = line
        .replaceFirst(RegExp(r'^#{1,6}\s*'), '')
        .replaceFirstMapped(RegExp(r'^(\s*)[-*+]\s+'), (m) => '${m[1]}• ')
        .replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]+\)'), (m) => m[1]!)
        .replaceAll(RegExp(r'\*\*|__|`'), '');
    lines.add(line);
  }
  return lines.join('\n').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
}
