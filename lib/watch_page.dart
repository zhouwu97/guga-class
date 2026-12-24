import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'platform/watch_sync.dart';
import 'ui.dart';

/// 「手表」设置页：搜旁边手表上的咕嘎，手表点同意、手机输四位数字后就连上了，
/// 不需要系统蓝牙配对；之后课表改动自动送过去。
class WatchPage extends StatefulWidget {
  const WatchPage({super.key});

  @override
  State<WatchPage> createState() => _WatchPageState();
}

class _WatchPageState extends State<WatchPage> with WidgetsBindingObserver {
  Map<String, dynamic>? state;
  bool busy = false, searching = false;

  final ios = defaultTargetPlatform == TargetPlatform.iOS;

  String? get name => state?['name'] as String?;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// 从系统蓝牙设置回来时，开关和配对可能都变了。
  @override
  void didChangeAppLifecycleState(AppLifecycleState value) {
    if (value == AppLifecycleState.resumed) load();
  }

  Future<void> load() async {
    try {
      final value = await watchCall<Map<Object?, Object?>>('watchState');
      if (mounted) setState(() => state = value?.cast<String, dynamic>());
    } on PlatformException {
      if (mounted) showDockToast(context, '读取手表状态失败');
    }
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } on PlatformException catch (e) {
      if (mounted) showDockToast(context, e.message ?? '操作未完成');
    } finally {
      if (mounted) setState(() => busy = false);
      await load();
    }
  }

  Future<void> connect() => run(() async {
    final allowed = await watchCall<bool>('watchPermission');
    if (!mounted) return;
    if (allowed != true) {
      showDockToast(
        context,
        ios ? '没有蓝牙权限，请到系统设置里允许咕嘎使用蓝牙' : '需要「附近的设备」权限才能连接手表',
      );
      return;
    }
    setState(() => searching = true);
    final String? watch;
    try {
      watch = await watchCall<String>('watchFind');
    } finally {
      if (mounted) setState(() => searching = false);
    }
    var paired = false;
    try {
      String? wrong;
      while (true) {
        if (!mounted) return;
        final code = await _askCode(context, watch ?? '手表', wrong);
        if (code == null) return;
        try {
          await watchCall('watchPair', code);
          paired = true;
          break;
        } on PlatformException catch (e) {
          // 只有数字的问题能接着输，断开了要重新搜。
          if (e.code != 'watch_code') rethrow;
          wrong = e.message;
        }
      }
    } finally {
      if (!paired) await watchCall('watchCancel');
    }
    if (paired) await push();
  });

  Future<void> push() async {
    await watchCall('watchSync');
    if (mounted) showDockToast(context, '课表已送到手表');
  }

  String get synced {
    final at = state?['synced'] as int? ?? 0;
    if (at == 0) return '还没有同步过';
    final t = DateTime.fromMillisecondsSinceEpoch(at);
    final now = DateTime.now();
    final clock = '${t.hour}:${t.minute.toString().padLeft(2, '0')}';
    final today =
        t.year == now.year && t.month == now.month && t.day == now.day;
    return '上次同步 ${today ? '今天' : '${t.month}月${t.day}日'} $clock';
  }

  @override
  Widget build(BuildContext context) {
    final error = state?['error'] as String?;
    final supported = state?['supported'] != false;
    return IosGroupedPage(
      title: '手表',
      busy: busy,
      body: ListView(
        padding: const EdgeInsets.only(top: 8, bottom: 32),
        children: [
          IosGroup(
            footer: !supported
                ? '同步到手表需要 Android 12 或更高版本。'
                : name == null
                ? '手表上打开咕嘎，放在手机旁边。不用在系统蓝牙里配对，手表连着别的手机也可以。'
                : '${ios ? '打开咕嘎或改了课表时自动同步' : '课表改动后自动同步'}，手表离开手机也能看。\n课前提醒用手机通知：打开「课程提醒」，和这台手机绑定的手表会一起收到。',
            children: [
              IosRow(
                key: const ValueKey('guga-watch-connect'),
                icon: Icons.watch_rounded,
                tint: const Color(0xFF5856D6),
                title: searching ? '正在找手表' : name ?? '连接手表',
                subtitle: name == null || searching ? null : error ?? synced,
                value: name == null || searching ? null : '更换',
                chevron: !searching,
                enabled: !busy && state != null && supported,
                onTap: connect,
              ),
              if (name != null)
                IosRow(
                  key: const ValueKey('guga-watch-sync'),
                  icon: Icons.sync_rounded,
                  tint: const Color(0xFF30C15B),
                  title: busy ? '正在同步' : '立即同步',
                  enabled: !busy,
                  chevron: false,
                  onTap: () => run(push),
                ),
            ],
          ),
          if (name != null)
            IosGroup(
              children: [
                IosRow(
                  key: const ValueKey('guga-watch-forget'),
                  icon: Icons.link_off_rounded,
                  tint: const Color(0xFFFF453A),
                  title: '停止同步',
                  enabled: !busy,
                  chevron: false,
                  onTap: () => run(() => watchCall('watchForget')),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

/// 输入手表上的四位数字，输满自动提交；[wrong] 是上一次没成的原因。
Future<String?> _askCode(BuildContext context, String watch, String? wrong) {
  final controller = TextEditingController();
  return showIosDialog<String>(
    context: context,
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      return CupertinoAlertDialog(
        title: Text(watch),
        content: Column(
          children: [
            const SizedBox(height: 4),
            Text(
              wrong ?? '在手表上点「同意」，再输入手表显示的四位数字',
              style: wrong == null ? null : TextStyle(color: scheme.error),
            ),
            const SizedBox(height: 12),
            CupertinoTextField(
              key: const ValueKey('guga-watch-code'),
              controller: controller,
              autofocus: true,
              maxLength: 4,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              textAlign: TextAlign.center,
              style: TextStyle(
                color: scheme.onSurface,
                fontSize: 26,
                fontWeight: FontWeight.w600,
                letterSpacing: 10,
              ),
              onChanged: (v) {
                if (v.length == 4) Navigator.pop(ctx, v);
              },
            ),
          ],
        ),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
        ],
      );
    },
  );
}
