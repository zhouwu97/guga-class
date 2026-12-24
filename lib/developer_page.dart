import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/cupertino.dart'
    show
        CupertinoAlertDialog,
        CupertinoDialogAction,
        CupertinoSlidingSegmentedControl;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import 'app_info.dart';
import 'edition.dart';
import 'error_log.dart';
import 'features/workspaces/workspace.dart';
import 'glass_dock.dart';
import 'ios.dart';
import 'platform/projection.dart' show schedulePlatform;
import 'platform/watch_sync.dart' show watchCall;

/// 开发者模式里的「本机数据」：只读查看课表文件的 JSON，可整段复制。
class DeveloperDataPage extends StatelessWidget {
  const DeveloperDataPage(this.data, {super.key});
  final Json data;

  @override
  Widget build(BuildContext context) =>
      _TextPage('本机数据', const JsonEncoder.withIndent('  ').convert(data));
}

/// 一整页可选中、可复制的等宽文字。
class _TextPage extends StatelessWidget {
  const _TextPage(this.title, this.text);
  final String title, text;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    return Scaffold(
      backgroundColor: ios.page,
      appBar: IosSettingsBar(
        title,
        actions: [
          IconButton(
            tooltip: '复制',
            icon: const Icon(Icons.copy_rounded),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (context.mounted) showDockToast(context, '已复制');
            },
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          16,
          8,
          16,
          24 + MediaQuery.paddingOf(context).bottom,
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: ios.cell,
            borderRadius: BorderRadius.circular(iosCellRadius),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: SizedBox(
              width: double.infinity,
              child: SelectableText(
                text,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 开发者模式里的「错误日志」：最新的在上面，按类别筛选，点开看详情。
class ErrorLogPage extends StatefulWidget {
  const ErrorLogPage({super.key});

  @override
  State<ErrorLogPage> createState() => _ErrorLogPageState();
}

class _ErrorLogPageState extends State<ErrorLogPage> {
  final log = ErrorLog.instance;
  ErrorKind? kind;

  @override
  void initState() {
    super.initState();
    // 安卓在后台同步手表，失败先由原生记着，读一次状态就补进日志。
    unawaited(watchCall<Object>('watchState').then((_) {}, onError: (_) {}));
  }

  static String _two(int n) => '$n'.padLeft(2, '0');
  static String _day(DateTime t) => '${t.month}月${t.day}日';
  static String _clock(DateTime t) =>
      '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';

  static String _full(ErrorEntry e) => [
    '${e.at.year}-${_two(e.at.month)}-${_two(e.at.day)} ${_clock(e.at)}'
        ' · ${e.kind.label}${e.count > 1 ? ' · 共 ${e.count} 次' : ''}',
    e.message,
    if (e.detail.isNotEmpty) e.detail,
  ].join('\n');

  /// 发给开发者时要有版本和系统，否则看不出是哪一版的问题。
  static String _report(List<ErrorEntry> entries) => [
    '$appName $appVersion（$appBuild）${fullEdition ? '完整版' : '商店版'}'
        ' · ${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
    for (final e in entries) _full(e),
  ].join('\n\n');

  Future<bool> _ask(String title, String message, String action) async =>
      await showIosDialog<bool>(
        context: context,
        builder: (context) => CupertinoAlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            CupertinoDialogAction(
              isDestructiveAction: action == '清空',
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _copy(List<ErrorEntry> entries) async {
    await Clipboard.setData(ClipboardData(text: _report(entries)));
    if (mounted) showDockToast(context, '已复制 ${entries.length} 条');
  }

  Future<void> _share(List<ErrorEntry> entries) async {
    final ok = await _ask(
      '分享错误日志',
      '不含密钥、聊天内容和图片，但改课表失败的原因里可能有课程名、考试名或计划内容。',
      '分享',
    );
    if (!ok || !mounted) return;
    final now = DateTime.now();
    final box = context.findRenderObject()! as RenderBox;
    await Share.shareXFiles(
      [XFile.fromData(utf8.encode(_report(entries)), mimeType: 'text/plain')],
      fileNameOverrides: [
        'guga-log-${now.year}${_two(now.month)}${_two(now.day)}.txt',
      ],
      sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: log,
    builder: (context, _) {
      final ios = IosColors.of(context);
      final entries = [
        for (final e in log.entries)
          if (kind == null || e.kind == kind) e,
      ];
      final days = <String, List<ErrorEntry>>{};
      for (final e in entries) {
        (days[_day(e.at)] ??= []).add(e);
      }
      final groups = days.entries.toList();
      final some = entries.isNotEmpty;
      return Scaffold(
        backgroundColor: ios.page,
        appBar: IosSettingsBar(
          '错误日志',
          actions: [
            IconButton(
              tooltip: '复制',
              icon: const Icon(Icons.copy_rounded, size: 21),
              onPressed: some ? () => _copy(entries) : null,
            ),
            IconButton(
              tooltip: '分享',
              icon: const Icon(Icons.ios_share_rounded, size: 21),
              onPressed: some ? () => _share(entries) : null,
            ),
            IconButton(
              tooltip: '清空',
              icon: const Icon(Icons.delete_outline_rounded, size: 22),
              onPressed: log.entries.isEmpty
                  ? null
                  : () async {
                      if (await _ask('清空错误日志', '所有类别的记录都会删除，不能恢复。', '清空')) {
                        log.clear();
                      }
                    },
            ),
          ],
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: SizedBox(
                width: double.infinity,
                child: CupertinoSlidingSegmentedControl<int>(
                  groupValue: kind == null ? 0 : kind!.index + 1,
                  onValueChanged: (i) => setState(
                    () => kind = i == null || i == 0
                        ? null
                        : ErrorKind.values[i - 1],
                  ),
                  children: {
                    0: const Text('全部', style: TextStyle(fontSize: 13)),
                    for (final k in ErrorKind.values)
                      k.index + 1: Text(
                        k.label,
                        style: const TextStyle(fontSize: 13),
                      ),
                  },
                ),
              ),
            ),
            Expanded(
              child: !some
                  ? Center(
                      child: Text(
                        '没有错误记录',
                        style: TextStyle(fontSize: 15, color: ios.secondary),
                      ),
                    )
                  : ListView.builder(
                      padding: EdgeInsets.only(
                        bottom: MediaQuery.paddingOf(context).bottom + 24,
                      ),
                      itemCount: groups.length,
                      itemBuilder: (context, i) => IosGroup(
                        header: groups[i].key,
                        footer: i == groups.length - 1
                            ? '只存在本机，不会自动上传，最多留最近 ${ErrorLog.limit} 条。'
                            : null,
                        children: [
                          for (final e in groups[i].value)
                            IosRow(
                              title: e.message,
                              subtitle: [
                                e.kind.label,
                                _clock(e.at),
                                if (e.count > 1) '${e.count} 次',
                              ].join(' · '),
                              onTap: () => Navigator.push(
                                context,
                                MaterialPageRoute<void>(
                                  builder: (_) => _TextPage('错误详情', _full(e)),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      );
    },
  );
}

/// 开发者模式里的「通知预览」：不用等上课，把课前提醒和常驻卡片的各个状态直接发到通知栏看。
/// 课程取课表里最近的一节；预览用自己的通知 ID，不影响真实提醒和常驻卡片。
class NotificationPreviewPage extends StatelessWidget {
  const NotificationPreviewPage({super.key});

  static const _cards = [
    ('normal', Icons.event_note_rounded, '平时', '离上课还早，普通常驻卡片'),
    ('soon', Icons.timer_rounded, '课前 10 分钟', '实时更新：右侧圆环数几分钟后上课，胶囊写教室'),
    ('ongoing', Icons.timelapse_rounded, '上课中', '右侧圆环数还剩几分钟，胶囊显示几点下课'),
    ('break', Icons.directions_walk_rounded, '课间', '提示下一节去哪个教室'),
    ('done', Icons.nights_stay_rounded, '今天上完', '显示明天第一节'),
  ];

  Future<void> _show(BuildContext context, String kind, String toast) async {
    await schedulePlatform.invokeMethod('previewNotification', kind);
    if (context.mounted) showDockToast(context, toast);
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    return Scaffold(
      backgroundColor: ios.page,
      appBar: const IosSettingsBar('通知预览', actions: []),
      body: ListView(
        padding: EdgeInsets.only(
          bottom: MediaQuery.paddingOf(context).bottom + 24,
        ),
        children: [
          IosGroup(
            header: '课前提醒',
            footer: '马上弹出，10 分钟后上课：通知头倒计时，到点自动消失。横幅要在系统里打开「悬浮通知」。',
            children: [
              IosRow(
                key: const ValueKey('guga-preview-reminder'),
                icon: Icons.pets_rounded,
                tint: const Color(0xFF30C15B),
                title: '课前提醒横幅',
                chevron: true,
                onTap: () => _show(context, 'reminder', '已发出课前提醒'),
              ),
              IosRow(
                icon: Icons.tune_rounded,
                tint: const Color(0xFF3478F6),
                title: '课前提醒的系统设置',
                subtitle: '悬浮通知、声音、振动、锁屏显示',
                chevron: true,
                onTap: () =>
                    schedulePlatform.invokeMethod('notificationSettings'),
              ),
            ],
          ),
          IosGroup(
            header: '常驻卡片',
            footer: '同一张卡片切换状态，下拉通知栏查看；锁屏隐藏内容时显示不带课名的版本。',
            children: [
              for (final (kind, icon, title, subtitle) in _cards)
                IosRow(
                  key: ValueKey('guga-preview-$kind'),
                  icon: icon,
                  tint: const Color(0xFFFF453A),
                  title: title,
                  subtitle: subtitle,
                  chevron: true,
                  onTap: () => _show(context, kind, '常驻卡片：$title'),
                ),
            ],
          ),
          IosGroup(
            children: [
              IosRow(
                key: const ValueKey('guga-preview-clear'),
                icon: Icons.clear_all_rounded,
                tint: const Color(0xFF8E8E93),
                title: '清除预览通知',
                onTap: () => _show(context, 'clear', '预览通知已清除'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
