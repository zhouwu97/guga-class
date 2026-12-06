import 'dart:io';

import 'package:flutter/material.dart';

import 'features/workspaces/archives.dart';
import 'features/workspaces/transfer.dart';
import 'features/workspaces/workspace.dart';
import 'ios.dart';

/// 「课表与存档」二级页：上半是 App 里的课表（切换、新建），
/// 下半是手机里的课表文件（存档、导入）。合并了原来的「课表存档」
/// 「导入课表文件」「新建课表」三个面板。
///
/// 每行左滑露出「分享」「删除」。删除不确认，底部给 5 秒撤销；
/// 撤销时间过了、离开本页或 App 退到后台时才真正删除。
///
/// 弹窗、导入预览、分享都要用课表页的状态，由课表页以回调传进来；
/// 每个回调都已套上课表页的出错提示。
class LibraryPage extends StatefulWidget {
  const LibraryPage({
    super.key,
    required this.store,
    required this.shareTerm,
    required this.shareFile,
    required this.openFile,
    required this.pickFile,
    required this.createTable,
    required this.saveArchive,
    required this.deleteTable,
    required this.deleteFile,
  });
  final WorkspaceStore store;

  /// 分享一张课表；[leave] 关掉本页（截课表图片要回到课表页）。
  final Future<void> Function(LocalTerm term, VoidCallback leave) shareTerm;
  final Future<void> Function(ScheduleArchive file) shareFile;

  /// 点一个文件：进导入预览。返回 true 表示已导入，本页随之关掉。
  final Future<bool> Function(ScheduleArchive file) openFile;
  final Future<bool> Function() pickFile;

  /// 「新建课表」或「为当前课表新建学期」。
  final Future<void> Function(String action) createTable;

  /// 存档当前课表；返回 true 表示写好了文件。
  final Future<bool> Function() saveArchive;
  final Future<void> Function(LocalTerm term) deleteTable;
  final Future<void> Function(ScheduleArchive file) deleteFile;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

/// 等撤销的一次删除：[key] 是课表 id 或文件 uri，列表里先藏起来。
typedef _Pending = ({String key, String label, Future<void> Function() commit});

class _LibraryPageState extends State<LibraryPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late Future<ArchiveFolder> files = listLocalFiles();
  final swipe = IosSwipeGroup();
  late final countdown =
      AnimationController(vsync: this, duration: const Duration(seconds: 5))
        ..addStatusListener((s) {
          if (s == AnimationStatus.completed) commit();
        });
  _Pending? pending;

  /// 撤销条收起时文字不跟着消失，免得滑出途中变空。
  String undoLabel = '';

  /// 刚撤销回来的那一行，展开着出现。
  String? restored;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // 离开本页时还在等撤销的删除，立刻生效。
    pending?.commit();
    countdown.dispose();
    swipe.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) commit();
  }

  void reload() {
    setState(() {
      files = listLocalFiles();
    });
  }

  void remove(String key, String label, Future<void> Function() commit) {
    this.commit();
    setState(() {
      pending = (key: key, label: label, commit: commit);
      undoLabel = label;
      restored = null;
    });
    countdown.forward(from: 0);
  }

  void commit() {
    final p = pending;
    if (p == null) return;
    countdown.stop();
    if (mounted) setState(() => pending = null);
    p.commit();
  }

  void undo() {
    final p = pending;
    if (p == null) return;
    countdown.stop();
    setState(() {
      pending = null;
      restored = p.key;
    });
  }

  Future<void> open(ScheduleArchive a) async {
    if (await widget.openFile(a) && mounted) Navigator.pop(context);
  }

  Future<void> pick() async {
    if (await widget.pickFile() && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    final bottom = MediaQuery.paddingOf(context).bottom;
    Widget pill(String text, VoidCallback onTap, {Key? key}) => Expanded(
      child: IosPressable(
        key: key,
        onTap: onTap,
        child: Container(
          height: 46,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: ios.cell,
            borderRadius: BorderRadius.circular(iosCellRadius),
          ),
          child: Text(
            text,
            style: TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w500,
              color: primary,
            ),
          ),
        ),
      ),
    );
    Widget tag(String text) => Container(
      margin: const EdgeInsets.only(right: 6),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: ios.secondary.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: ios.secondary,
        ),
      ),
    );

    final list = ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        final book = widget.store.book;
        return ListView(
          padding: EdgeInsets.only(bottom: bottom + 88),
          children: [
            IosGroup(
              header: '课表',
              children: [
                for (final t in book.tables)
                  if (t.id != pending?.key)
                    IosSwipeRow(
                      key: ValueKey('guga-library-table-${t.id}'),
                      group: swipe,
                      appear: t.id == restored,
                      onShare: () =>
                          widget.shareTerm(t, () => Navigator.pop(context)),
                      onDelete: () => remove(
                        t.id,
                        '已删除课表「${t.name}」',
                        () => widget.deleteTable(t),
                      ),
                      child: IosRow(
                        leading: _TableIcon(current: t.id == book.activeId),
                        title: t.name,
                        subtitle:
                            '${t.fullTerm.replaceFirst(' 学年 ·', '')} · '
                            '${t.courses.length} 门课',
                        chevron: false,
                        trailing: t.id == book.activeId
                            ? Icon(Icons.check_rounded, color: primary)
                            : null,
                        onTap: t.id == book.activeId
                            ? null
                            : () =>
                                  widget.store.change((b) => b.activeId = t.id),
                      ),
                    ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Row(
                children: [
                  pill(
                    '＋ 新建课表',
                    () => widget.createTable('新建课表'),
                    key: const ValueKey('guga-new-blank'),
                  ),
                  const SizedBox(width: 10),
                  pill('＋ 新学期', () => widget.createTable('为当前课表新建学期')),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(36, 16, 20, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '手机里的文件',
                      style: TextStyle(fontSize: 13, color: ios.secondary),
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey('guga-archive-save'),
                    onPressed: () async {
                      if (await widget.saveArchive() && mounted) reload();
                    },
                    icon: const Icon(Icons.add_rounded, size: 17),
                    label: const Text('存档当前课表'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      backgroundColor: primary.withValues(alpha: .1),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      textStyle: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            FutureBuilder(
              future: files,
              builder: (context, snap) => IosGroup(
                footer:
                    '左滑可分享或删除。能导入咕嘎存档、WakeUp 课程表、CSV、日历 ICS、HTML 表格。'
                    '文件放在${Platform.isIOS ? '「文件」App › 我的 iPhone › 咕嘎课程表' : '「下载/咕嘎课程表」'}'
                    '里会自动列出来，卸载 App 也不会丢。',
                children: [
                  // 重新读取时沿用上一次的列表，不闪「正在读取」。
                  if (snap.hasData) ...[
                    for (final a in snap.data!.files)
                      if (a.uri != pending?.key)
                        IosSwipeRow(
                          key: ValueKey('guga-library-file-${a.uri}'),
                          group: swipe,
                          appear: a.uri == restored,
                          onShare: () => widget.shareFile(a),
                          onDelete: () =>
                              remove(a.uri, '已删除文件「${a.title}」', () async {
                                await widget.deleteFile(a);
                                if (mounted) reload();
                              }),
                          child: IosRow(
                            icon: Icons.description_rounded,
                            tint: a.summary != null
                                ? const Color(0xFFFF9F0A)
                                : const Color(0xFF8E8E93),
                            title: a.title,
                            subtitleWidget: Row(
                              children: [
                                tag(scheduleFileKind(a.file, a.text)),
                                Flexible(
                                  child: Text(
                                    [
                                      if (a.summary case final s?)
                                        '${s.courses} 门课',
                                      archiveTime(a.modified),
                                    ].join(' · '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                            onTap: () => open(a),
                          ),
                        ),
                    if (snap.data!.needsGrant)
                      IosRow(
                        key: const ValueKey('guga-archive-grant'),
                        icon: Icons.folder_open_rounded,
                        tint: const Color(0xFF3478F6),
                        title: '读取文件夹里的其它存档',
                        subtitle: '重装后或拷进来的存档，授权一次就能看到',
                        chevron: true,
                        onTap: () async {
                          if (await grantArchives() && mounted) reload();
                        },
                      ),
                  ] else if (snap.hasError)
                    const IosRow(title: '读不到本机文件夹')
                  else
                    const IosRow(title: '正在读取…'),
                  IosRow(
                    key: const ValueKey('guga-file-pick'),
                    icon: Icons.file_download_outlined,
                    tint: const Color(0xFF3478F6),
                    title: '从其他位置导入…',
                    chevron: true,
                    onTap: pick,
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );

    return Scaffold(
      backgroundColor: ios.page,
      appBar: AppBar(
        title: const Text('课表与存档'),
        backgroundColor: ios.page,
        scrolledUnderElevation: 0,
      ),
      body: Stack(
        children: [
          NotificationListener<ScrollStartNotification>(
            onNotification: (_) {
              swipe.close();
              return false;
            },
            child: list,
          ),
          Positioned(
            left: 16,
            right: 16,
            bottom: bottom + 16,
            child: AnimatedSlide(
              offset: pending == null ? const Offset(0, 2) : Offset.zero,
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              child: _UndoBar(
                label: undoLabel,
                countdown: countdown,
                onUndo: pending == null ? null : undo,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 删除后的撤销条：深色圆角条，底部细线倒数 5 秒。
class _UndoBar extends StatelessWidget {
  const _UndoBar({
    required this.label,
    required this.countdown,
    required this.onUndo,
  });
  final String label;
  final Animation<double> countdown;
  final VoidCallback? onUndo;

  @override
  Widget build(BuildContext context) => Material(
    color: const Color(0xF0242426),
    elevation: 6,
    shadowColor: Colors.black38,
    borderRadius: BorderRadius.circular(14),
    clipBehavior: Clip.antiAlias,
    child: SizedBox(
      height: 50,
      child: Stack(
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 16, right: 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 15),
                  ),
                ),
                TextButton(
                  key: const ValueKey('guga-undo'),
                  onPressed: onUndo,
                  style: TextButton.styleFrom(
                    foregroundColor: const Color(0xFF6EA8FF),
                    textStyle: const TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  child: const Text('撤销'),
                ),
              ],
            ),
          ),
          Positioned(
            left: 16,
            right: 16,
            bottom: 5,
            height: 2,
            child: AnimatedBuilder(
              animation: countdown,
              builder: (context, _) => ClipRRect(
                borderRadius: BorderRadius.circular(1),
                child: Stack(
                  children: [
                    const Positioned.fill(
                      child: ColoredBox(color: Color(0x2EFFFFFF)),
                    ),
                    FractionallySizedBox(
                      widthFactor: 1 - countdown.value,
                      heightFactor: 1,
                      child: const ColoredBox(color: Color(0x8CFFFFFF)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _TableIcon extends StatelessWidget {
  const _TableIcon({required this.current});
  final bool current;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: current
            ? primary.withValues(alpha: .12)
            : ios.secondary.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(
        Icons.calendar_view_week_rounded,
        size: 21,
        color: current ? primary : ios.secondary,
      ),
    );
  }
}
