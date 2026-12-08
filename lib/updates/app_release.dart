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
});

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

/// 从仓库最近的 Release 里挑出版本号最高的 App 正式版；没有则返回 null。
/// 请求合并与进入后台后的取消由调用者负责。
Future<Release?> fetchLatestRelease({DownloadCancel? cancel}) async {
  final List<Map<String, dynamic>> releases;
  try {
    final bytes = await downloadUpdate(
      Uri.parse(
        'https://api.github.com/repos/zhouwu97/guga-class/releases?per_page=30',
      ),
      limit: 4 * 1048576,
      timeout: const Duration(seconds: 20),
      cancel: cancel,
      accept: 'application/vnd.github+json',
    );
    releases = (jsonDecode(utf8.decode(bytes)) as List)
        .cast<Map<String, dynamic>>();
  } on UpdateHttpException catch (e) {
    if (e.statusCode == HttpStatus.notFound) return null;
    rethrow;
  }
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
  final apks = (best['assets'] as List? ?? const [])
      .cast<Map<String, dynamic>>()
      .where((a) => (a['name'] as String? ?? '').endsWith('.apk'))
      .toList();
  // 完整版用户只该装完整版：优先 full-arm64，其次任意完整版，最后任意 APK。
  final apk =
      apks
          .where((a) => (a['name'] as String).contains('-full-arm64'))
          .firstOrNull ??
      apks.where((a) => (a['name'] as String).contains('-full-')).firstOrNull ??
      apks.firstOrNull;
  return (
    version: (best['tag_name'] as String).replaceFirst(RegExp('^[vV]'), ''),
    url: best['html_url'] as String,
    notes: (best['body'] as String? ?? '').trim(),
    date: DateTime.tryParse(best['published_at'] as String? ?? '')?.toLocal(),
    size: apk?['size'] as int?,
    download: apk?['browser_download_url'] as String?,
  );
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
