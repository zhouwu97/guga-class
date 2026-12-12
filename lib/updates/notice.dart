import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

import 'app_release.dart' show giteeRepo, githubRepo;
import 'strict_json.dart';
import 'transport.dart';

/// 维护者通过仓库 runtime/notice.json 下发的公告、学校故障提示与常用链接。
/// 文件是用学校适配同一把 Ed25519 密钥签名的信封，App 只认验签通过的内容。
/// 编辑 runtime/notice.src.json 后用 tool/build_adapter_bundle.py sign 生成。
const noticeType = 'guga-notice';
const _noticeLimit = 256 * 1024;

/// 已验签的最新公告，供首页弹窗、关于页和导入页使用；没有时为空。
final remoteNotice = ValueNotifier<RemoteNotice?>(null);

/// 链接只允许 HTTPS，并且只能指向这些域名（含子域名）。
const noticeLinkHosts = [
  'gitee.com',
  'github.com',
  'qq.com',
  'wjx.cn',
  'wjx.top',
  'feishu.cn',
];

typedef NoticeLink = ({String title, String url});
typedef Announcement = ({
  String id,
  String title,
  String body,
  NoticeLink? link,
});

class RemoteNotice {
  const RemoteNotice({
    required this.sequence,
    this.announcements = const [],
    this.schoolIssues = const {},
    this.links = const [],
  });
  final int sequence;
  final List<Announcement> announcements;

  /// 学校 id → 提示文字，例如「教务系统维护中，预计 12 月 15 日恢复」。
  final Map<String, String> schoolIssues;
  final List<NoticeLink> links;
}

bool allowedNoticeUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'https' || uri.userInfo.isNotEmpty) {
    return false;
  }
  final host = uri.host.toLowerCase();
  return noticeLinkHosts.any((h) => host == h || host.endsWith('.$h'));
}

/// 验签并解析信封。签名、类型或必填字段不对时抛 [FormatException]；
/// 单条内容格式不对、已过期、不适用于当前构建号或链接不合规时只丢弃那一条。
Future<RemoteNotice> verifyNotice(
  Uint8List raw, {
  required Map<String, String> keys,
  required int build,
  required DateTime now,
}) async {
  if (raw.length > _noticeLimit) throw const FormatException('公告过大');
  final envelope = strictJson(raw);
  if (envelope is! Map<String, dynamic>) {
    throw const FormatException('公告格式无效');
  }
  final key = keys[envelope['keyId']];
  if (key == null) throw const FormatException('未知的公告签名密钥');
  final payload = base64Decode(envelope['payload'] as String);
  final ok = await Ed25519().verify(
    payload,
    signature: Signature(
      base64Decode(envelope['signature'] as String),
      publicKey: SimplePublicKey(base64Decode(key), type: KeyPairType.ed25519),
    ),
  );
  if (!ok) throw const FormatException('公告签名不正确');
  final data = strictJson(payload);
  // 类型字段把公告和适配索引区分开，同一把密钥签的两种文件不能互相冒充。
  if (data is! Map<String, dynamic> ||
      data['type'] != noticeType ||
      data['sequence'] is! int ||
      (data['sequence'] as int) < 1) {
    throw const FormatException('公告格式无效');
  }

  bool applies(Map item) {
    final until = DateTime.tryParse(item['until'] as String? ?? '');
    final min = item['minBuild'], max = item['maxBuild'];
    return (until == null || now.isBefore(until)) &&
        (min is! int || build >= min) &&
        (max is! int || build <= max);
  }

  NoticeLink? link(Object? value) {
    if (value is! Map) return null;
    final title = value['title'], url = value['url'];
    if (title is! String || title.trim().isEmpty || url is! String) return null;
    return allowedNoticeUrl(url) ? (title: title.trim(), url: url) : null;
  }

  List<Map> items(String field) =>
      (data[field] is List ? data[field] as List : const [])
          .whereType<Map>()
          .where(applies)
          .take(50)
          .toList();

  final announcements = <Announcement>[
    for (final item in items('announcements'))
      if (item['id'] is String &&
          item['title'] is String &&
          item['body'] is String &&
          (item['title'] as String).trim().isNotEmpty)
        (
          id: item['id'] as String,
          title: (item['title'] as String).trim(),
          body: (item['body'] as String).trim(),
          link: link(item['link']),
        ),
  ];
  final issues = <String, String>{
    for (final item in items('schools'))
      if (item['id'] is String &&
          item['message'] is String &&
          (item['message'] as String).trim().isNotEmpty)
        item['id'] as String: (item['message'] as String).trim(),
  };
  final links = [for (final item in items('links')) ?link(item)];
  return RemoteNotice(
    sequence: data['sequence'] as int,
    announcements: announcements,
    schoolIssues: issues,
    links: links,
  );
}

/// 先读 Gitee，失败再读 GitHub。返回未验签的原始信封。
Future<Uint8List> fetchNoticeEnvelope({DownloadCancel? cancel}) async {
  final sources = [
    'https://gitee.com/$giteeRepo/raw/main/runtime/notice.json',
    'https://raw.githubusercontent.com/$githubRepo/main/runtime/notice.json',
  ];
  Object? failure;
  for (final url in sources) {
    try {
      return await downloadUpdate(
        Uri.parse(url),
        limit: _noticeLimit,
        timeout: const Duration(seconds: 20),
        cancel: cancel,
      );
    } on UpdateCancelled {
      rethrow;
    } catch (e) {
      failure = e;
    }
  }
  throw failure!;
}
