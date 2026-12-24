import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'features/workspaces/workspace.dart';
import 'glass_dock.dart';
import 'ios.dart';
import 'platform/projection.dart' show schedulePlatform;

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
