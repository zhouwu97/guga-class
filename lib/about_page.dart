import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'edition.dart';
import 'error_log.dart';
import 'updates/adapters.dart';
import 'updates/app_install.dart';
import 'updates/app_release.dart';
import 'updates/transport.dart' show DownloadCancel, UpdateCancelled;
import 'updates/checker.dart';
import 'updates/notice.dart';
export 'updates/app_release.dart'
    show Release, newerVersion, isNewerVersion, fetchLatestRelease;
import 'ios.dart';
import 'platform/projection.dart' show schedulePlatform;
import 'settings_tab.dart' show appBuild, appName, appVersion;

const appAuthor = '纯合子';
const repoUrl = 'https://github.com/zhouwu97/guga-class';

/// 设置 →「关于咕嘎课程表」：版本、检查更新、作者与仓库、隐私说明、许可。
class AboutPage extends StatefulWidget {
  const AboutPage({super.key, required this.licenses});
  final Future<void> Function() licenses;
  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  bool checking = false;
  late Future<int> schools = adapterRepository.initialize().then(
    (_) => adapterRepository.current.catalog.length,
  );

  @override
  void initState() {
    super.initState();
    adapterRepository.addListener(refreshResources);
    if (fullEdition) {
      updateChecker.addListener(refreshUpdates);
      updateChecker.markAppSeen().catchError((_) {});
    }
  }

  void refreshResources() {
    if (mounted) {
      setState(
        () => schools = adapterRepository.initialize().then(
          (_) => adapterRepository.current.catalog.length,
        ),
      );
    }
  }

  void refreshUpdates() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    adapterRepository.removeListener(refreshResources);
    if (fullEdition) updateChecker.removeListener(refreshUpdates);
    super.dispose();
  }

  /// 只有 GitHub 发布的完整版（带内置 AI）检查 GitHub 上的新版；
  /// 应用商店版由商店负责更新，不引导到商店之外下载，只留 GitHub 链接。
  static const canUpdate = fullEdition;

  void toast(IconData icon, Color color, String text) =>
      showGugaToast(context, icon, color, text);

  Future<void> open(String url) => openExternalLink(context, url);

  Future<void> check() async {
    if (checking) return;
    setState(() => checking = true);
    Release? release;
    var failed = false;
    // 手动检查时顺带刷新公告，公告失败不影响版本检查的结果。
    unawaited(
      updateChecker.checkNotice().then<void>((_) {}).catchError((_) {}),
    );
    try {
      release = await updateChecker.checkApp();
      await updateChecker.markAppSeen();
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    setState(() => checking = false);
    if (failed) {
      toast(
        Icons.cloud_off_rounded,
        const Color(0xFFFF9F0A),
        '连不上 Gitee 和 GitHub，稍后再试',
      );
    } else if (release == null ||
        !isNewerVersion(release.version, appVersion)) {
      newerVersion.value = null;
      toast(
        Icons.check_circle_rounded,
        const Color(0xFF34C759),
        '已是最新版本 $appVersion',
      );
    } else {
      await showUpdate(release);
    }
  }

  Future<void> showUpdate(Release r) => showAppUpdateSheet(context, r);

  Future<void> sources() async {
    final text = await rootBundle.loadString(
      'assets/licenses/adapter-sources.txt',
    );
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) {
          final ios = IosColors.of(context);
          return Scaffold(
            backgroundColor: ios.page,
            appBar: const IosSettingsBar('导入脚本来源', actions: []),
            body: ListView(
              padding: EdgeInsets.fromLTRB(
                16,
                8,
                16,
                MediaQuery.paddingOf(context).bottom + 24,
              ),
              children: [
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: ios.cell,
                    borderRadius: BorderRadius.circular(iosCellRadius),
                  ),
                  child: SelectableText(
                    text.trim(),
                    style: const TextStyle(fontSize: 14, height: 1.6),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// 维护者下发的公告与常用链接；没有内容的分组不显示。
  List<Widget> _noticeGroups(RemoteNotice notice) => [
    if (notice.announcements.isNotEmpty)
      IosGroup(
        header: '公告',
        children: [
          for (final a in notice.announcements)
            IosRow(
              icon: Icons.campaign_rounded,
              tint: const Color(0xFFFF9500),
              title: a.title,
              subtitle: a.body.split('\n').first,
              chevron: true,
              onTap: () => showAnnouncement(context, a),
            ),
        ],
      ),
    if (notice.links.isNotEmpty)
      IosGroup(
        header: '常用链接',
        children: [
          for (final link in notice.links)
            IosRow(
              icon: Icons.link_rounded,
              tint: const Color(0xFF007AFF),
              title: link.title,
              subtitle: Uri.parse(link.url).host,
              chevron: true,
              onTap: () => openExternalLink(context, link.url),
            ),
        ],
      ),
  ];

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final onSurface = theme.colorScheme.onSurface;
    return Scaffold(
      backgroundColor: ios.page,
      appBar: const IosSettingsBar('关于咕嘎', actions: []),
      body: ListView(
        padding: EdgeInsets.only(
          bottom: MediaQuery.paddingOf(context).bottom + 24,
        ),
        children: [
          _hero(ios, dark, onSurface),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 22, 16, 4),
            child: FutureBuilder(
              future: schools,
              builder: (context, s) => Row(
                children: [
                  const _Feature(
                    Icons.phone_iphone_rounded,
                    Color(0xFF34C759),
                    '只存本机',
                    '不用注册账号',
                  ),
                  const SizedBox(width: 10),
                  _Feature(
                    Icons.school_rounded,
                    const Color(0xFFFF9F0A),
                    s.hasData ? '${s.data} 个入口' : '学校导入',
                    '教务一键导入',
                  ),
                  const SizedBox(width: 10),
                  const _Feature(
                    Icons.notifications_active_rounded,
                    Color(0xFFFF453A),
                    '课前提醒',
                    '通知栏与小组件',
                  ),
                ],
              ),
            ),
          ),
          if (fullEdition && updateChecker.notice != null)
            ..._noticeGroups(updateChecker.notice!),
          const IosGroup(
            header: '$appVersion 更新',
            children: [
              IosRow(title: '周课表显示考试', subtitle: '导入考试后可直接跳到考试所在周'),
              IosRow(title: '桌面小组件', subtitle: '今日课表和近期考试可分别添加'),
              IosRow(title: '滑动和输入', subtitle: '优化首页左右切换和 AI 输入框收展动画'),
            ],
          ),
          IosGroup(
            header: '软件信息',
            children: [
              const IosRow(
                icon: Icons.person_rounded,
                tint: Color(0xFFFF9500),
                title: '作者',
                value: appAuthor,
              ),
              IosRow(
                tile: IosTile(
                  null,
                  dark ? const Color(0xFF48484A) : const Color(0xFF24292F),
                  child: Center(
                    child: Image.asset(
                      'assets/branding/github-mark.png',
                      width: 18,
                      color: Colors.white,
                    ),
                  ),
                ),
                title: '源代码',
                subtitle: 'github.com/zhouwu97/guga-class',
                onTap: () => open(repoUrl),
              ),
              IosRow(
                icon: Icons.bug_report_rounded,
                tint: const Color(0xFFFF453A),
                title: '反馈问题',
                subtitle: '在 GitHub Issues 提交，附上学校和截图',
                onTap: () => open('$repoUrl/issues'),
              ),
              IosRow(
                icon: Icons.balance_rounded,
                tint: const Color(0xFF30B0C7),
                title: '开源协议',
                value: 'MITNC-1.0',
                chevron: true,
                onTap: () => open('$repoUrl/blob/main/LICENSE'),
              ),
            ],
          ),
          const IosGroup(
            header: '数据与隐私',
            footer: canUpdate
                ? '开启自动检查时，每天最多联网检查一次新版本；失败后 6 小时可重试。下载更新、打开 GitHub 只在你点按时进行。只请求 GitHub 及内置下载源，不附带任何课表或个人数据。'
                : '打开 GitHub 只在你点按时联网，不附带任何课表或个人数据。',
            children: [
              IosRow(
                icon: Icons.lock_rounded,
                tint: Color(0xFF34C759),
                title: '课表只存在这台手机',
                subtitle: '卸载前可在「课表与存档」分享咕嘎存档',
              ),
              IosRow(
                icon: Icons.key_rounded,
                tint: Color(0xFF3478F6),
                title: '不保存学校密码',
                subtitle: '登录由系统网页处理，咕嘎只留下课程',
              ),
              IosRow(
                icon: Icons.layers_rounded,
                tint: Color(0xFF5E5CE6),
                title: '每张课表独立登录',
                subtitle: '学校会话互不串用，可随时断开',
              ),
            ],
          ),
          IosGroup(
            header: '开源与致谢',
            children: [
              IosRow(
                icon: Icons.description_rounded,
                tint: const Color(0xFF8E8E93),
                title: '第三方许可',
                chevron: true,
                onTap: widget.licenses,
              ),
              IosRow(
                icon: Icons.code_rounded,
                tint: const Color(0xFF0A84FF),
                title: '导入脚本来源',
                chevron: true,
                onTap: sources,
              ),
            ],
          ),
          const SizedBox(height: 28),
          for (final line in [
            '$appName V$appVersion（$appBuild）· MITNC-1.0 License',
            '© 2026 SYLUlive',
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                line,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: ios.secondary),
              ),
            ),
        ],
      ),
    );
  }

  Widget _hero(IosColors ios, bool dark, Color onSurface) {
    final glow = dark ? .30 : .22;
    final pill = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(20),
    );
    const label = TextStyle(fontSize: 15, fontWeight: FontWeight.w600);
    return Stack(
      children: [
        // 图标配色的粉紫柔光，只铺在头图后面；上下两端渐隐，不在边上留硬边。
        Positioned.fill(
          child: ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (rect) => const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.transparent,
                Colors.white,
                Colors.white,
                Colors.transparent,
              ],
              stops: [0, .3, .7, 1],
            ).createShader(rect),
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0, -.35),
                  radius: .85,
                  colors: [
                    const Color(0xFFF3A6BF).withValues(alpha: glow),
                    const Color(0xFFB9A2E8).withValues(alpha: glow * .5),
                    const Color(0x00B9A2E8),
                  ],
                  stops: const [0, .55, 1],
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
          child: Column(
            children: [
              const _AppIcon(100, shadow: true),
              const SizedBox(height: 18),
              const Text(
                appName,
                style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                '版本 $appVersion（$appBuild）',
                style: TextStyle(fontSize: 14, color: ios.secondary),
              ),
              const SizedBox(height: 12),
              Text(
                '打开先看今天，课表只存在你的手机上',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 15,
                  color: onSurface.withValues(alpha: .78),
                ),
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (canUpdate) ...[
                    Flexible(
                      child: FilledButton.icon(
                        key: const ValueKey('guga-about-update'),
                        style: FilledButton.styleFrom(
                          fixedSize: const Size(148, 40),
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          shape: pill,
                          textStyle: label,
                        ),
                        onPressed: check,
                        icon: checking
                            ? const SizedBox.square(
                                dimension: 16,
                                child: CupertinoActivityIndicator(
                                  radius: 8,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.update_rounded, size: 21),
                        label: Text(
                          checking
                              ? '正在检查…'
                              : updateChecker.appRelease == null
                              ? '检查更新'
                              : '新版本 ${updateChecker.appRelease!.version}',
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Flexible(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        fixedSize: const Size(148, 40),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        shape: pill,
                        textStyle: label,
                        backgroundColor: ios.fill,
                        foregroundColor: onSurface,
                      ),
                      onPressed: () => open(repoUrl),
                      icon: Image.asset(
                        'assets/branding/github-mark.png',
                        width: 18,
                        color: onSurface,
                      ),
                      label: const Text('GitHub'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _AppIcon extends StatelessWidget {
  const _AppIcon(this.size, {this.shadow = false});
  final double size;
  final bool shadow;
  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(size / 4),
      boxShadow: shadow
          ? const [
              BoxShadow(
                color: Color(0x4D8A5A72),
                blurRadius: 24,
                offset: Offset(0, 10),
              ),
            ]
          : null,
    ),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(size / 4),
      child: Image.asset('assets/branding/app-icon.jpg', fit: BoxFit.cover),
    ),
  );
}

/// 设置页「关于」行用的 App 图标方块，与彩色小图标同尺寸。
class AppIconTile extends StatelessWidget {
  const AppIconTile({super.key});
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(8),
    child: Image.asset(
      'assets/branding/app-icon.jpg',
      width: 30,
      height: 30,
      fit: BoxFit.cover,
    ),
  );
}

class _Feature extends StatelessWidget {
  const _Feature(this.icon, this.color, this.title, this.subtitle);
  final IconData icon;
  final Color color;
  final String title, subtitle;
  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    return Expanded(
      child: Container(
        padding: const EdgeInsets.fromLTRB(13, 14, 8, 12),
        decoration: BoxDecoration(
          color: ios.cell,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            IosTile(icon, color),
            const SizedBox(height: 10),
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: ios.secondary),
            ),
          ],
        ),
      ),
    );
  }
}

/// 底部浮动的小提示条：图标 + 一行字，两秒后消失。
void showGugaToast(
  BuildContext context,
  IconData icon,
  Color color,
  String text,
) {
  ScaffoldMessenger.maybeOf(context)
    ?..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        shape: const StadiumBorder(),
        margin: const EdgeInsets.fromLTRB(32, 0, 32, 24),
        duration: const Duration(seconds: 2),
        content: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(width: 8),
            Flexible(child: Text(text)),
          ],
        ),
      ),
    );
}

/// 维护者公告：标题、正文，附带链接时多一个按钮。首页自动弹和关于页查看共用。
Future<void> showAnnouncement(BuildContext context, Announcement a) {
  final outer = context;
  return showCupertinoDialog<void>(
    context: context,
    builder: (ctx) => CupertinoAlertDialog(
      title: Text(a.title),
      content: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(a.body, textAlign: TextAlign.left),
      ),
      actions: [
        if (a.link != null)
          CupertinoDialogAction(
            onPressed: () {
              Navigator.pop(ctx);
              openExternalLink(outer, a.link!.url);
            },
            child: Text(a.link!.title),
          ),
        CupertinoDialogAction(
          isDefaultAction: true,
          onPressed: () => Navigator.pop(ctx),
          child: const Text('知道了'),
        ),
      ],
    ),
  );
}

/// 用系统浏览器打开链接；没有可用浏览器时给出提示。
Future<void> openExternalLink(BuildContext context, String url) async {
  try {
    if (await schedulePlatform.invokeMethod<bool>('openUrl', url) == true) {
      return;
    }
  } on PlatformException {
    /* 落到下面的提示。 */
  }
  if (context.mounted) {
    showGugaToast(context, Icons.link_off_rounded, Colors.orange, '没有可用的浏览器');
  }
}

/// 发现新版本的底部面板：版本、日期、大小、更新说明。
/// 安卓完整版在面板里直接下载、校验并调起系统安装；其他情况用浏览器打开下载地址。
/// 关于页手动检查和启动后的自动提醒共用。
Future<void> showAppUpdateSheet(BuildContext context, Release r) {
  final outer = context;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (context) => _UpdateSheet(
      r,
      openBrowser: () {
        Navigator.pop(context);
        openExternalLink(outer, r.download ?? r.url);
      },
    ),
  );
}

/// 面板里的安装进度：空闲、下载中、等待安装授权、已交给系统安装器。
enum _InstallStage { idle, downloading, needsPermission, started }

class _UpdateSheet extends StatefulWidget {
  const _UpdateSheet(this.r, {required this.openBrowser});
  final Release r;
  final VoidCallback openBrowser;
  @override
  State<_UpdateSheet> createState() => _UpdateSheetState();
}

class _UpdateSheetState extends State<_UpdateSheet> {
  Release get r => widget.r;
  bool get inApp => Platform.isAndroid && r.download != null;
  var stage = _InstallStage.idle;
  int received = 0;
  int? total;
  String? error;
  File? apk;
  DownloadCancel? cancel;

  @override
  void dispose() {
    cancel?.cancel();
    super.dispose();
  }

  Future<void> start() async {
    if (!inApp) return widget.openBrowser();
    setState(() {
      error = null;
      received = 0;
      total = r.size;
    });
    try {
      if (apk == null || !await apk!.exists()) {
        setState(() => stage = _InstallStage.downloading);
        final token = cancel = DownloadCancel();
        apk = await downloadAppUpdate(
          r,
          cancel: token,
          progress: (n, t) {
            if (mounted) {
              setState(() {
                received = n;
                total = t ?? r.size;
              });
            }
          },
        );
        cancel = null;
      }
      final result = await installAppUpdate(apk!);
      if (!mounted) return;
      setState(
        () => stage = result == InstallResult.started
            ? _InstallStage.started
            : _InstallStage.needsPermission,
      );
    } on UpdateCancelled {
      if (mounted) setState(() => stage = _InstallStage.idle);
    } catch (e, stack) {
      cancel = null;
      ErrorLog.instance.report(
        ErrorKind.update,
        e,
        stack,
        message: '下载或安装新版本失败',
      );
      if (!mounted) return;
      setState(() {
        stage = _InstallStage.idle;
        error = switch (e) {
          InstallCheckFailed(:final message) => message,
          SocketException() || HttpException() => '${r.source} 暂时连不上，可以改用浏览器下载',
          TimeoutException() => '下载超时，可以重试或改用浏览器下载',
          FileSystemException() => '存储空间不足或无法保存安装包',
          _ => '下载失败，可以重试或改用浏览器下载',
        };
      });
    }
  }

  Widget primaryButton(BuildContext context, IosColors ios) {
    final scheme = Theme.of(context).colorScheme;
    if (stage == _InstallStage.downloading) {
      final fraction = total == null || total! <= 0
          ? null
          : (received / total!).clamp(0.0, 1.0).toDouble();
      return Column(
        children: [
          Text(
            fraction == null
                ? '正在下载 ${(received / 1048576).toStringAsFixed(1)} MB'
                : '正在下载 ${(fraction * 100).round()}%',
            style: TextStyle(fontSize: 15, color: ios.secondary),
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: fraction,
              minHeight: 6,
              color: scheme.primary,
              backgroundColor: ios.fill,
            ),
          ),
        ],
      );
    }
    final (icon, label) = switch (stage) {
      _ when !inApp => (
        r.download == null ? Icons.open_in_new_rounded : Icons.download_rounded,
        r.download == null ? '前往下载' : '下载安装包',
      ),
      _InstallStage.needsPermission => (
        Icons.install_mobile_rounded,
        '允许后再点一次安装',
      ),
      _InstallStage.started => (Icons.install_mobile_rounded, '重新打开安装界面'),
      _ => (Icons.download_rounded, error == null ? '下载并安装' : '重试'),
    };
    return SizedBox(
      height: 52,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          shape: const StadiumBorder(),
          textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
        onPressed: start,
        icon: Icon(icon, size: 21),
        label: Text(label),
      ),
    );
  }

  /// 按钮下方的一行状态说明，出错时给出原因。
  String? get status =>
      error ??
      switch (stage) {
        _InstallStage.needsPermission => '需要在系统设置里允许咕嘎课程表安装应用',
        _InstallStage.started => '已打开系统安装界面，按提示完成更新',
        _ => null,
      };

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final text = releaseNotesText(r.notes);
    // 列表项逐条打勾；没写成列表的说明原样显示成段落。
    final items = [
      for (final line in text.split('\n'))
        if (line.startsWith('• ')) line.substring(2),
    ];
    final d = r.date;
    final meta = [
      if (d != null) '${d.month}月${d.day}日发布',
      if (r.size != null) '${(r.size! / 1048576).toStringAsFixed(1)} MB',
    ].join(' · ');
    return SafeArea(
      child: Container(
        margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: ios.cell,
          borderRadius: BorderRadius.circular(34),
        ),
        child: Stack(
          children: [
            // 顶部很淡的主题色光晕，有「新」的感觉又不抢内容。
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: 220,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      scheme.primary.withValues(alpha: dark ? .22 : .12),
                      scheme.primary.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 10, 22, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 5,
                      decoration: BoxDecoration(
                        color: ios.chevron,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                  const SizedBox(height: 22),
                  Center(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(19),
                        boxShadow: [
                          BoxShadow(
                            color: scheme.primary.withValues(alpha: .22),
                            blurRadius: 24,
                            offset: const Offset(0, 8),
                          ),
                        ],
                      ),
                      child: const _AppIcon(76),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    '$appName有新版本',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _VersionPill(appVersion, ios.fill, ios.secondary),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Icon(
                          Icons.arrow_forward_rounded,
                          size: 16,
                          color: ios.secondary,
                        ),
                      ),
                      _VersionPill(
                        r.version,
                        scheme.primary.withValues(alpha: dark ? .24 : .12),
                        scheme.primary,
                        bold: true,
                      ),
                    ],
                  ),
                  if (meta.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      meta,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: ios.secondary),
                    ),
                  ],
                  const SizedBox(height: 20),
                  Container(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(context).height * .32,
                    ),
                    decoration: BoxDecoration(
                      color: ios.page,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                      child: items.isEmpty
                          ? Text(
                              text.isEmpty ? '这个版本没有写更新说明。' : text,
                              style: const TextStyle(fontSize: 15, height: 1.5),
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                for (final (i, item) in items.indexed) ...[
                                  if (i > 0) const SizedBox(height: 12),
                                  Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Container(
                                        width: 22,
                                        height: 22,
                                        margin: const EdgeInsets.only(top: 1),
                                        decoration: BoxDecoration(
                                          color: scheme.primary,
                                          shape: BoxShape.circle,
                                        ),
                                        child: Icon(
                                          Icons.check_rounded,
                                          size: 15,
                                          color: scheme.onPrimary,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Text(
                                          item,
                                          style: const TextStyle(
                                            fontSize: 15,
                                            height: 1.45,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  primaryButton(context, ios),
                  if (status != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      status!,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        color: error != null
                            ? const Color(0xFFFF3B30)
                            : ios.secondary,
                      ),
                    ),
                  ],
                  const SizedBox(height: 4),
                  if (inApp && error != null)
                    TextButton(
                      onPressed: widget.openBrowser,
                      style: TextButton.styleFrom(
                        minimumSize: const Size.fromHeight(46),
                        textStyle: const TextStyle(fontSize: 16),
                      ),
                      child: const Text('改用浏览器下载'),
                    ),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    style: TextButton.styleFrom(
                      minimumSize: const Size.fromHeight(46),
                      foregroundColor: ios.secondary,
                      textStyle: const TextStyle(fontSize: 16),
                    ),
                    child: Text(
                      stage == _InstallStage.downloading ? '取消下载' : '以后再说',
                    ),
                  ),
                  Text(
                    '安装包来自 ${r.source}，安装后课表和设置都会保留',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 11.5, color: ios.secondary),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VersionPill extends StatelessWidget {
  const _VersionPill(
    this.version,
    this.background,
    this.color, {
    this.bold = false,
  });
  final String version;
  final Color background, color;
  final bool bold;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(20),
    ),
    child: Text(
      'V$version',
      style: TextStyle(
        fontSize: 13.5,
        color: color,
        fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
      ),
    ),
  );
}
