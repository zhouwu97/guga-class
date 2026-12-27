import 'dart:io';
import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../error_log.dart';
import '../ios.dart';
import 'adapters.dart';
import 'checker.dart';
import 'transport.dart';
import 'badge.dart';
import 'lifecycle.dart';

class AdapterUpdatesPage extends StatefulWidget {
  const AdapterUpdatesPage({super.key, this.repository, this.checker});
  final AdapterRepository? repository;
  final UpdateChecker? checker;
  @override
  State<AdapterUpdatesPage> createState() => _AdapterUpdatesPageState();
}

class _AdapterUpdatesPageState extends State<AdapterUpdatesPage>
    with WidgetsBindingObserver {
  late final repository = widget.repository ?? adapterRepository;
  late final checker = widget.checker ?? updateChecker;
  DownloadCancel? cancel;
  bool working = false;
  String? message;
  late final Future<void> ready = repository.initialize();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    checker.markAdapterSeen().catchError((_) {});
  }

  @override
  void dispose() {
    cancel?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (updatesInBackground(state)) {
      cancel?.cancel();
    }
  }

  Future<void> run(Future<void> Function() task) async {
    setState(() {
      working = true;
      message = null;
    });
    try {
      await task();
    } on UpdateCancelled {
      message = '已取消，仍在使用原有适配';
    } on FileSystemException catch (e) {
      message = e.osError?.errorCode == 28
          ? '存储空间不足，仍在使用原有适配'
          : '无法保存资源，仍在使用原有适配';
    } on FormatException catch (e) {
      message = '${e.message}，仍在使用原有适配';
    } on SocketException {
      message = '下载源暂时无法连接，仍在使用原有适配';
    } on HttpException {
      message = '下载源暂时不可用，仍在使用原有适配';
    } on TimeoutException {
      message = '连接下载源超时，仍在使用原有适配';
    } catch (_) {
      message = '暂时无法更新，请稍后重试。仍在使用原有适配';
    } finally {
      cancel = null;
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> restore() async {
    final yes = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('恢复内置适配？'),
        content: const Text('学校列表会立即恢复，已导入的课程不受影响。自动更新将跳过此版本。'),
        actions: [
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('恢复'),
          ),
        ],
      ),
    );
    if (yes == true) await run(repository.restoreBundled);
  }

  void showLicenses(Map<String, String> licenses) => Navigator.push(
    context,
    MaterialPageRoute(
      builder: (context) => IosSubpage(
        title: '适配许可与来源',
        children: [
          for (final license in licenses.entries)
            Container(
              margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: IosColors.of(context).cell,
                borderRadius: BorderRadius.circular(iosCellRadius),
              ),
              child: SelectableText(
                '${license.key}\n\n${license.value.trim()}',
                style: const TextStyle(fontSize: 14, height: 1.6),
              ),
            ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    const red = Color(0xFFFF3B30);
    return FutureBuilder<void>(
      future: ready,
      builder: (context, state) {
        if (state.connectionState != ConnectionState.done) {
          return const IosSubpage(
            title: '学校适配',
            center: CupertinoActivityIndicator(radius: 12),
          );
        }
        if (state.hasError) {
          return IosSubpage(
            title: '学校适配',
            center: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 40),
              child: Text(
                '无法读取适配资源\n内置适配仍可使用',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 15,
                  height: 1.5,
                  color: ios.secondary,
                ),
              ),
            ),
          );
        }
        return AnimatedBuilder(
          animation: Listenable.merge([
            repository,
            checker,
            repository.progress,
          ]),
          builder: (context, _) {
            final current = repository.current;
            final candidate = repository.available;
            final last = checker.lastSuccess('adapter');
            final busy = working || repository.busy;
            final downloading = repository.downloading || cancel != null;
            final fraction = candidate == null || candidate.size <= 0
                ? null
                : (repository.progress.value / candidate.size)
                      .clamp(0.0, 1.0)
                      .toDouble();
            return IosSubpage(
              title: '学校适配',
              children: [
                IosGroup(
                  header: '当前适配',
                  footer: message ?? repository.recoveryNotice,
                  children: [
                    IosRow(
                      title: current.remote
                          ? '已更新 · ${current.sequence}'
                          : '内置适配 · ${current.sequence}',
                      subtitle: current.date.isEmpty
                          ? '随应用安装包提供'
                          : current.date,
                    ),
                    IosRow(
                      title: '${current.catalog.length} 个教务入口',
                      subtitle: current.notes.isEmpty ? null : current.notes,
                    ),
                    if (last != null)
                      IosRow(
                        title: '上次成功检查',
                        value: friendlyTime(last, DateTime.now()),
                      ),
                  ],
                ),
                if (candidate != null)
                  IosGroup(
                    header: '可更新 · ${candidate.sequence}',
                    children: [
                      IosRow(
                        title: candidate.notes,
                        subtitle:
                            '${(candidate.size / 1048576).toStringAsFixed(1)} MB · ${candidate.schools.length} 个学校入口变更',
                      ),
                      if (candidate.schools.isNotEmpty)
                        IosRow(
                          title: '涉及学校',
                          subtitle: candidate.schools
                              .map(
                                (id) =>
                                    current.catalog
                                        .where((row) => row['id'] == id)
                                        .map((row) => row['title'] as String)
                                        .firstOrNull ??
                                    id,
                              )
                              .join('、'),
                        ),
                      if (downloading)
                        IosRow(
                          title: fraction == null
                              ? '正在下载…'
                              : '正在下载 ${(fraction * 100).round()}%',
                          subtitleWidget: Padding(
                            padding: const EdgeInsets.only(top: 6, bottom: 2),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(2),
                              child: LinearProgressIndicator(
                                value: fraction,
                                minHeight: 4,
                                color: scheme.primary,
                                backgroundColor: ios.fill,
                              ),
                            ),
                          ),
                        )
                      else
                        IosRow(
                          title: '下载并应用',
                          titleColor: scheme.primary,
                          chevron: false,
                          enabled: !busy,
                          onTap: () => run(() async {
                            cancel = DownloadCancel();
                            try {
                              await repository.install(
                                candidate,
                                cancel: cancel,
                              );
                            } on UpdateCancelled {
                              rethrow;
                            } catch (error, stack) {
                              ErrorLog.instance.report(
                                ErrorKind.update,
                                error,
                                stack,
                                title: '更新学校适配没成功',
                              );
                              rethrow;
                            }
                            await checker.markAdapterSeen();
                            message = '学校适配已更新';
                          }),
                        ),
                      if (cancel != null)
                        IosRow(
                          title: '取消下载',
                          titleColor: red,
                          chevron: false,
                          onTap: () => cancel?.cancel(),
                        ),
                    ],
                  ),
                const SizedBox(height: 20),
                IosGroup(
                  children: [
                    IosRow(
                      title: busy ? '正在处理…' : '检查更新',
                      titleColor: scheme.primary,
                      chevron: false,
                      enabled: !busy,
                      trailing: busy && !downloading
                          ? const CupertinoActivityIndicator()
                          : null,
                      onTap: () => run(() async {
                        final result = await checker.checkAdapters();
                        await checker.markAdapterSeen();
                        message = result == null ? '已是最新兼容适配' : '发现可用更新';
                      }),
                    ),
                    if (current.licenses.isNotEmpty)
                      IosRow(
                        title: '当前适配的许可与来源',
                        chevron: true,
                        onTap: () => showLicenses(current.licenses),
                      ),
                  ],
                ),
                if (current.remote) ...[
                  const SizedBox(height: 20),
                  IosGroup(
                    footer: '恢复后自动更新会跳过此版本，你仍可手动下载。',
                    children: [
                      IosRow(
                        title: '恢复内置适配',
                        titleColor: red,
                        chevron: false,
                        enabled: !busy,
                        onTap: restore,
                      ),
                    ],
                  ),
                ],
              ],
            );
          },
        );
      },
    );
  }
}

/// 「上次成功检查」的时间：今天 13:05、昨天 09:12、12月3日、2025年12月3日。
String friendlyTime(DateTime time, DateTime now) {
  final t = time.toLocal(), n = now.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  final days = DateTime(
    n.year,
    n.month,
    n.day,
  ).difference(DateTime(t.year, t.month, t.day)).inDays;
  if (days == 0) return '今天 ${two(t.hour)}:${two(t.minute)}';
  if (days == 1) return '昨天 ${two(t.hour)}:${two(t.minute)}';
  if (t.year == n.year) return '${t.month}月${t.day}日';
  return '${t.year}年${t.month}月${t.day}日';
}

/// iOS 设置式二级页：灰底、顶栏同色且滚动不变色、内容留出底部安全区。
class IosSubpage extends StatelessWidget {
  const IosSubpage({
    super.key,
    required this.title,
    this.children = const [],
    this.center,
  });
  final String title;
  final List<Widget> children;
  final Widget? center;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    return Scaffold(
      backgroundColor: ios.page,
      appBar: IosSettingsBar(title, actions: const []),
      body: center != null
          ? Center(child: center)
          : ListView(
              padding: EdgeInsets.only(
                bottom: MediaQuery.paddingOf(context).bottom + 24,
              ),
              children: children,
            ),
    );
  }
}

class UpdateSettingsGroup extends StatefulWidget {
  const UpdateSettingsGroup({super.key, required this.children});
  final List<Widget> children;
  @override
  State<UpdateSettingsGroup> createState() => _UpdateSettingsGroupState();
}

class _UpdateSettingsGroupState extends State<UpdateSettingsGroup> {
  bool ready = false;
  @override
  void initState() {
    super.initState();
    updateChecker.initialize().catchError((_) {});
    adapterRepository
        .initialize()
        .then((_) {
          if (mounted) setState(() => ready = true);
        })
        .catchError((_) {});
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([updateChecker, adapterRepository]),
    builder: (context, _) => IosGroup(
      header: '关于',
      children: [
        IosRow(
          icon: Icons.school_rounded,
          tint: const Color(0xFF3478F6),
          title: '学校适配',
          chevron: true,
          value: updateChecker.adapterUnread
              ? null
              : ready
              ? '${adapterRepository.current.sequence}'
              : '读取中',
          trailing: updateChecker.adapterUnread
              ? const UpdateBadge('可更新')
              : null,
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const AdapterUpdatesPage()),
          ),
        ),
        IosRow(
          title: '自动检查更新',
          subtitle: 'App 新版仅提醒。学校适配会自动下载，校验通过后更新学校列表。',
          trailing: IosSwitch(
            value: updateChecker.automatic,
            onChanged: (v) => updateChecker.setAutomatic(v),
          ),
        ),
        ...widget.children,
      ],
    ),
  );
}
