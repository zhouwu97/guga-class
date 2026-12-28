import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';

import 'features/ai/mascot.dart' show PetMood, paintPetFrame;
import 'features/workspaces/archives.dart';
import 'features/workspaces/workspace.dart';
import 'platform/mi_band_7.dart';
import 'platform/wear_devices.dart';
import 'platform/wear_image.dart';
import 'platform/wear_packages.dart';
import 'platform/wear_schedule.dart';
import 'sky_card.dart';
import 'ui.dart';

typedef WearFile =
    Future<void> Function(Uint8List data, String mime, String name);

enum WearAlerts {
  wrist('课程和考试'),
  courses('仅课程'),
  off('关闭提醒');

  const WearAlerts(this.label);
  final String label;
}

typedef WearLive = ({
  WearAlerts Function() mode,
  bool Function() calendarOn,
  Future<void> Function(WearAlerts) alerts,
  Future<void> Function() calendar,
  Future<void> Function() test,
  Future<void> Function(WearEvent) send,
});

class WearSharePage extends StatelessWidget {
  const WearSharePage({
    super.key,
    required this.term,
    required this.share,
    this.live,
    this.save,
    this.remember,
  });
  final LocalTerm term;
  final WearFile share;
  final WearLive? live;
  final Future<bool> Function(Uint8List data, String name)? save;
  final Future<void> Function(String name)? remember;

  Widget start(String? last) {
    if (last != null) {
      for (final family in bandFamilies) {
        for (final model in family.models) {
          if (model.name == last) {
            return _DevicePage(
              source: this,
              family: family,
              model: model,
              shortcut: true,
            );
          }
        }
      }
    }
    return this;
  }

  Future<void> deliver(
    BuildContext context,
    Uint8List data,
    String mime,
    String file,
  ) async {
    if (save != null) {
      final choice = await showIosActions(
        context,
        title: file,
        actions: const ['保存到手机', '分享文件'],
      );
      if (!context.mounted || choice == null) return;
      if (choice == '保存到手机') {
        try {
          final saved = await save!(data, file);
          if (saved && context.mounted) showDockToast(context, '已保存到所选位置');
        } catch (_) {
          if (context.mounted) showDockToast(context, '保存失败，请检查可用空间或选择其他目录');
        }
        return;
      }
    }
    await share(data, mime, file);
  }

  Future<void> choose(BuildContext context, BandFamily family) async {
    final model = family.models.length == 1
        ? family.models.first
        : await Navigator.push<BandModel>(
            context,
            MaterialPageRoute(
              builder: (context) => IosGroupedPage(
                title: family.name,
                maxWidth: 560,
                body: ListView(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  children: [
                    IosGroup(
                      header: '选择型号',
                      children: [
                        for (final m in family.models)
                          IosRow(
                            title: m.name,
                            subtitle: switch (m.app) {
                              WristApp.mi7 => '离线应用 BIN · 通知 · 日历 · 图片',
                              WristApp.vela => '离线快应用 RPK · 通知 · 日历 · 图片',
                              WristApp.zepp => 'Zepp OS · 通知 · 日历 · 图片',
                              null =>
                                m.supportsImage
                                    ? '通知 · 日历 · 图片 ${m.size}'
                                    : '通知 · 日历',
                            },
                            onTap: () => Navigator.pop(context, m),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
    if (model == null || !context.mounted) return;
    if (remember != null) {
      try {
        await remember!(model.name);
      } on FormatException catch (e) {
        if (context.mounted) showDockToast(context, e.message);
        return;
      } catch (_) {
        if (context.mounted) showDockToast(context, '未能记住手环型号，仍可继续使用');
      }
      if (!context.mounted) return;
    }
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => _DevicePage(source: this, family: family, model: model),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => IosGroupedPage(
    title: '分享至手环',
    maxWidth: 560,
    body: ListView(
      padding: const EdgeInsets.symmetric(vertical: 16),
      children: [
        IosGroup(
          header: '选择品牌',
          footer:
              '正在分享「${term.name}」。使用手机通知时，需在配套应用中允许转发咕嘎的消息。离线应用只在支持安装的型号上提供。',
          children: [
            for (final f in bandFamilies)
              IosRow(
                title: f.name,
                icon: Icons.watch_rounded,
                tint: switch (f.name) {
                  '小米 / REDMI' => const Color(0xffff792f),
                  '华为' => const Color(0xffed4545),
                  'OPPO / 一加' => const Color(0xff27ae70),
                  '三星' => const Color(0xff4861ce),
                  '其他品牌' => const Color(0xff83858e),
                  _ => Theme.of(context).colorScheme.primary,
                },
                subtitle: f.models.length == 1 ? f.models.first.name : null,
                onTap: () => choose(context, f),
              ),
          ],
        ),
      ],
    ),
  );
}

class _DevicePage extends StatefulWidget {
  const _DevicePage({
    required this.source,
    required this.family,
    this.shortcut = false,
    required this.model,
  });
  final WearSharePage source;
  final BandFamily family;
  final bool shortcut;
  final BandModel model;
  @override
  State<_DevicePage> createState() => _DeviceState();
}

class _DeviceState extends State<_DevicePage> {
  LocalTerm get term => widget.source.term;
  WearLive? get live => widget.source.live;
  BandModel get model => widget.model;
  String get name => archiveFileName(wearLine(term.name, 40));
  bool busy = false;
  bool includeSeats = false;
  late final List<WearEvent> lessons = wearEvents(term);

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } on FormatException catch (e) {
      if (mounted) showDockToast(context, e.message);
    } catch (_) {
      if (mounted) showDockToast(context, '操作未完成，请检查系统权限或文件分享设置');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> exportApp() async {
    final (data, suffix) = switch (model.app!) {
      WristApp.mi7 => (
        await miBand7Package(term, includeSeats: includeSeats),
        'band7-2.0.1.bin',
      ),
      WristApp.vela => await velaExport(
        term,
        model,
        includeSeats: includeSeats,
      ),
      WristApp.zepp => await zeppExport(term, includeSeats: includeSeats),
    };
    if (mounted) {
      if (includeSeats) setState(() => includeSeats = false);
      await widget.source.deliver(
        context,
        data,
        suffix.endsWith('.zip')
            ? 'application/zip'
            : 'application/octet-stream',
        '$name-$suffix',
      );
    }
  }

  Future<void> exportCalendar() async {
    final events = lessons;
    final today = calendarDate(schoolToday());
    final week = calendarDate(schoolToday().add(const Duration(days: 7)));
    final group = await showIosActions(
      context,
      title: '包含课程和考试',
      actions: const ['未来 7 天', '整张课表'],
    );
    if (group == null || !mounted) return;
    final all = group == '整张课表';
    final selected = all
        ? events
        : events
              .where(
                (e) =>
                    e.date.compareTo(today) >= 0 && e.date.compareTo(week) < 0,
              )
              .toList();
    if (selected.isEmpty) throw const FormatException('未来 7 天没有课程或考试');
    final data = wearCalendar(selected, term.advance);
    await widget.source.deliver(
      context,
      utf8.encode(data),
      'text/calendar',
      '$name-${all ? "全部" : "七天"}-提醒.ics',
    );
  }

  Future<void> image() async {
    final events = lessons;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => _PicturePage(
          model: model,
          events: events,
          source: widget.source,
          name: name,
        ),
      ),
    );
  }

  Future<void> sendNext() async {
    final event = wristNext(lessons, DateTime.now());
    if (event == null) throw const FormatException('这张课表已没有后续安排');
    await live!.send(event);
  }

  Future<void> chooseAlerts() async {
    final choice = await showIosActions(
      context,
      title: '当前课表的手机提醒',
      actions: [for (final mode in WearAlerts.values) mode.label],
      subtitles: const {
        '课程和考试': '手环短通知，优先显示时间、课名和教室',
        '仅课程': '使用咕嘎原有的手机课前提醒',
        '关闭提醒': '同时关闭手机与手环的自动提醒',
      },
    );
    if (choice == null || !mounted) return;
    await live!.alerts(WearAlerts.values.firstWhere((m) => m.label == choice));
  }

  @override
  Widget build(BuildContext context) {
    final app = model.app;
    final tint = Theme.of(context).colorScheme.primary;
    final phone = live;
    final lead = term.advance == 0 ? '上课时' : '提前 ${term.advance} 分钟';
    return IosGroupedPage(
      title: model.name,
      actions: [
        if (widget.shortcut)
          IosTextButton(
            '换设备',
            onPressed: busy
                ? null
                : () => Navigator.pushReplacement<void, void>(
                    context,
                    MaterialPageRoute(builder: (_) => widget.source),
                  ),
          ),
      ],
      maxWidth: 560,
      busy: busy,
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 16),
        children: [
          _WristPreview(read: () => lessons),
          if (app != null)
            IosGroup(
              header: '离线课表与考试',
              children: [
                if (app == WristApp.mi7)
                  const IosInfoRow(
                    Icons.info_outline_rounded,
                    Color(0xFFFF9500),
                    '小米手环 7 离线应用仍在测试',
                    '旧版 1.3.0 有手环重启反馈，请停用。新版尚未在反馈设备上复测。只需振动提醒时，可为当前课表开启自动提醒。',
                  ),
                IosRow(
                  icon: Icons.watch_rounded,
                  tint: tint,
                  title: switch (app) {
                    WristApp.mi7 => '导出手环应用 BIN',
                    WristApp.vela =>
                      Platform.isAndroid ? '导出快应用 RPK' : '导出 Vela 工程 ZIP',
                    WristApp.zepp => '导出 Zepp 工程 ZIP',
                  },
                  subtitle: '${model.size} · ${term.name}',
                  onTap: () => run(exportApp),
                ),
                if (term.exams.any((e) => e.seat.trim().isNotEmpty))
                  IosRow(
                    icon: Icons.event_seat_rounded,
                    title: '包含考试座位号',
                    subtitle: '仅写入本次导出的手环应用',
                    trailing: IosSwitch(
                      value: includeSeats,
                      onChanged: busy
                          ? null
                          : (v) => setState(() => includeSeats = v),
                    ),
                  ),
                IosDisclosure(
                  title: '安装与手势',
                  icon: Icons.swap_vert_rounded,
                  tint: tint,
                  child: Column(
                    children: [
                      IosInfoRow(
                        Icons.install_mobile_rounded,
                        tint,
                        '安装手环应用',
                        switch (app) {
                          WristApp.mi7 => '用兼容的安装工具发送到小米手环 7。课表变动后需重新导出。',
                          WristApp.vela =>
                            '需设备固件和安装工具支持 Vela 快应用。课表变动后重新导出。${Platform.isAndroid ? '' : '请在电脑上用小米工具编译工程。'}',
                          WristApp.zepp => '使用 Zepp 开发者工具安装。课表变动后需重新导出。',
                        },
                      ),
                      IosInfoRow(
                        Icons.arrow_upward_rounded,
                        tint,
                        '上滑看今天和考试',
                        '今天的课上完后，上滑直接看考试。',
                      ),
                      IosInfoRow(
                        Icons.arrow_downward_rounded,
                        tint,
                        '下滑看未来七天',
                        '从倒计时页下滑，按日期查看课表。反向滑动逐页返回。',
                      ),
                    ],
                  ),
                ),
              ],
            ),
          if (phone != null)
            IosGroup(
              header: '通过手机提醒',

              children: [
                IosRow(
                  icon: Icons.notifications_active_rounded,
                  tint: const Color(0xffff9f0a),
                  title: '自动提醒',
                  subtitle: phone.mode() == WearAlerts.off
                      ? '已关闭 · 可选课程和考试'
                      : '${phone.mode().label} · $lead',
                  onTap: () => run(chooseAlerts),
                ),
                IosRow(
                  icon: Icons.send_rounded,
                  title: '发送当前或下一项',
                  subtitle: '将课名、地点和时间发到手机通知栏',
                  onTap: () => run(sendNext),
                ),
                IosRow(
                  icon: Icons.vibration_rounded,
                  title: '测试手环通知',
                  subtitle: '5 秒后发送一条测试提醒',
                  onTap: () => run(phone.test),
                ),
                IosDisclosure(
                  title: '手环没收到提醒？',
                  icon: Icons.help_outline_rounded,
                  tint: tint,
                  child: Column(
                    children: [
                      IosInfoRow(
                        Icons.bluetooth_connected_rounded,
                        tint,
                        '允许转发咕嘎通知',
                        '${widget.family.notificationPath(model)}，打开咕嘎的通知开关。',
                      ),
                      IosInfoRow(
                        Icons.lock_outline_rounded,
                        tint,
                        '锁屏测试',
                        '保持蓝牙连接，关闭手环勿扰。点「测试手环通知」后锁屏。手机能收到但手环没收到时，请检查配套应用的后台运行权限。',
                      ),
                    ],
                  ),
                ),
              ],
            ),
          IosGroup(
            header: '课表与日历',
            footer:
                '${phone == null ? "存档或非当前课表只导出文件，不改变手机设置。" : ""}将 ICS 导入手机日历，再在${widget.family.companion}开启日历通知或日程同步。重复导入或同时开启课前提醒可能收到多次通知。',
            children: [
              if (phone != null)
                IosRow(
                  icon: Icons.sync_rounded,
                  title: phone.calendarOn() ? '系统日历同步已开启' : '同步到系统日历',
                  subtitle: '同步当前课表的课程和考试，不设闹钟',
                  onTap: phone.calendarOn() ? null : () => run(phone.calendar),
                ),
              IosRow(
                icon: Icons.event_rounded,
                tint: const Color(0xffff453a),
                title: '导出提醒日历 ICS',
                subtitle: '课程与考试 · $lead · 可选 7 天或全部',
                onTap: () => run(exportCalendar),
              ),
              if (model.supportsImage)
                IosRow(
                  icon: Icons.image_rounded,
                  tint: const Color(0xff34c759),
                  title: '生成课表图片',
                  subtitle: '${model.size} · 适用于支持相册表盘的型号',
                  onTap: () => run(image),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 在设备页复用「今天」的航班卡。锁屏、离开页面后停止刷新。
class _WristPreview extends StatefulWidget {
  const _WristPreview({required this.read});
  final List<WearEvent> Function() read;
  @override
  State<_WristPreview> createState() => _WristPreviewState();
}

class _WristPreviewState extends State<_WristPreview> {
  List<WearEvent> events = const [];
  String? error;
  Timer? timer;
  late final AppLifecycleListener lifecycle;
  bool visible = true;

  @override
  void initState() {
    super.initState();
    try {
      events = widget.read();
    } on FormatException catch (e) {
      error = e.message;
    }
    lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        visible = state == AppLifecycleState.resumed;
        if (visible && mounted) setState(() {});
        schedule();
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    schedule();
  }

  void schedule() {
    timer?.cancel();
    if (!mounted ||
        !visible ||
        events.isEmpty ||
        !TickerMode.valuesOf(context).enabled) {
      return;
    }
    final now = DateTime.now();
    if (!events.last.end.isAfter(now.toUtc().add(schoolOffset)) &&
        wristNext(events, now) == null) {
      return;
    }
    timer = Timer(
      Duration(milliseconds: 60020 - now.millisecondsSinceEpoch % 60000),
      () {
        if (!mounted) return;
        setState(() {});
        schedule();
      },
    );
  }

  @override
  void dispose() {
    timer?.cancel();
    lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final event = wristNext(events, now);
    if (event == null) {
      return SkyCard(
        label: const Text('课表预览'),
        title: error ?? '暂无后续安排',
        details: Text(error == null ? '可以导出往期课表和图片' : '请先在课表中添加或修改安排'),
      );
    }
    final wall = now.toUtc().add(schoolOffset);
    final active = !event.start.isAfter(wall);
    final remaining = (active ? event.end : event.start).difference(wall);
    final minutes = (remaining.inMilliseconds / 60000).ceil();
    final span = active ? event.end.difference(event.start).inMinutes : 15;
    final fraction = (1 - minutes / span).clamp(0.0, 1.0);
    final accent = wearAccent(event);
    final today = DateTime.utc(wall.year, wall.month, wall.day);
    final days = event.start.difference(today).inDays;
    final day = days == 0
        ? '今天'
        : days == 1
        ? '明天'
        : '${event.start.month} 月 ${event.start.day} 日';
    final target = event.exam ? (active ? '交卷' : '开考') : (active ? '下课' : '上课');
    final countdown = minutes >= 2880
        ? '$days 天'
        : minutes > 180
        ? '${minutes ~/ 60} 小时${minutes % 60 == 0 ? "" : " ${minutes % 60} 分"}'
        : '$minutes 分钟';
    final mood = active
        ? PetMood.work
        : minutes <= span
        ? PetMood.wait
        : days > 0
        ? PetMood.done
        : PetMood.listen;
    final theme = Theme.of(context);
    final room = event.room.isEmpty
        ? '地点待定'
        : wearLine(event.room, 18, tail: true);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
      decoration: BoxDecoration(
        color: theme.brightness == Brightness.dark ? Colors.black : wearSurface,
        borderRadius: BorderRadius.circular(25),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              const SizedBox(width: 10),
              CustomPaint(size: const Size(56, 50), painter: _WristPet(mood)),
              const SizedBox(width: 14),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 12, top: 6),
                  child: Text(
                    '距$target $countdown',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: accent,
                    ),
                  ),
                ),
              ),
            ],
          ),
          Container(
            decoration: BoxDecoration(
              color: accent,
              borderRadius: BorderRadius.circular(19),
            ),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  wearLine(event.title, 18),
                  style: theme.textTheme.titleLarge?.copyWith(
                    color: wearInk,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '$day  ${event.span}\n$room',
                  style: theme.textTheme.bodyLarge?.copyWith(color: wearInk),
                ),
                if (active || minutes <= span) ...[
                  const SizedBox(height: 10),
                  LinearProgressIndicator(
                    color: wearInk,
                    backgroundColor: Colors.white.withValues(alpha: .55),
                    borderRadius: BorderRadius.circular(6),
                    minHeight: 8,
                    value: fraction,
                    semanticsLabel: active ? '课程或考试进度' : '开始前 15 分钟',
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _WristPet extends CustomPainter {
  const _WristPet(this.mood);
  final PetMood mood;
  @override
  void paint(Canvas canvas, Size size) => paintPetFrame(canvas, size, mood);
  @override
  bool shouldRepaint(_WristPet oldDelegate) => mood != oldDelegate.mood;
}

int firstWearDay(List<String> dates, DateTime today) {
  final date = calendarDate(today);
  final next = dates.indexWhere((d) => d.compareTo(date) >= 0);
  return next < 0 ? dates.length - 1 : next;
}

class _PicturePage extends StatefulWidget {
  const _PicturePage({
    required this.model,
    required this.events,
    required this.source,
    required this.name,
  });
  final BandModel model;
  final List<WearEvent> events;
  final WearSharePage source;
  final String name;
  @override
  State<_PicturePage> createState() => _PictureState();
}

class _PictureState extends State<_PicturePage> {
  late final dates = widget.events.map((e) => e.date).toSet().toList();
  late int selected = firstWearDay(dates, schoolToday());
  ClockSpace clock = ClockSpace.top;
  int page = 0;
  bool busy = false;

  void select(int day) => setState(() {
    selected = day;
    page = 0;
  });

  Future<void> pickDay() async {
    final day = await showIosDatePicker(
      context,
      initial: DateTime.parse(dates[selected]),
      title: '选择有课或考试的日期',
    );
    if (day == null || !mounted) return;
    final index = dates.indexOf(calendarDate(day));
    if (index < 0) {
      showDockToast(context, '这天没有课程或考试');
      return;
    }
    select(index);
  }

  Future<void> changeClock() async {
    final choice = await showIosActions(
      context,
      title: '给表盘时间留出位置',
      actions: ClockSpace.values.map((c) => c.label).toList(),
    );
    if (choice != null && mounted) {
      setState(() {
        clock = ClockSpace.values.firstWhere((c) => c.label == choice);
        page = 0;
      });
    }
  }

  Future<void> send(WearImage painter, {bool all = false}) async {
    if (busy) return;
    setState(() => busy = true);
    final base = '${widget.name}-${dates[selected]}';
    try {
      if (all) {
        final archive = Archive();
        for (var i = 0; i < painter.pages; i++) {
          final bytes = await WearImage(
            painter.model,
            painter.lessons,
            painter.clock,
            i,
          ).png();
          if (!mounted) return;
          archive.addFile(ArchiveFile.bytes('$base-${i + 1}.png', bytes));
        }
        await widget.source.deliver(
          context,
          ZipEncoder().encodeBytes(archive),
          'application/zip',
          '$base.zip',
        );
      } else {
        final data = await painter.png();
        if (mounted) {
          await widget.source.deliver(
            context,
            data,
            'image/png',
            '$base-${painter.page + 1}.png',
          );
        }
      }
    } catch (_) {
      if (mounted) showDockToast(context, '图片分享未完成，请重试');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    final day = dates[selected];
    final lessons = widget.events.where((e) => e.date == day).toList();
    final painter = WearImage(model, lessons, clock, page);
    final height = MediaQuery.sizeOf(context).height.clamp(480, 900) * .4;
    final width = height * model.width / model.height;
    return IosGroupedPage(
      title: '课表图片',
      maxWidth: 560,
      busy: busy,
      actions: [
        IosTextButton(
          widget.source.save == null ? '分享' : '导出',
          bold: true,
          onPressed: busy ? null : () => send(painter),
        ),
      ],
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 16),
        children: [
          Center(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(
                model.capsule ? width / 2 : width * .14,
              ),
              child: CustomPaint(size: Size(width, height), painter: painter),
            ),
          ),
          if (painter.pages > 1)
            Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                IosTextButton(
                  '上一页',
                  onPressed: page > 0 ? () => setState(() => page--) : null,
                ),
                Text('${page + 1} / ${painter.pages}'),
                IosTextButton(
                  '下一页',
                  onPressed: page + 1 < painter.pages
                      ? () => setState(() => page++)
                      : null,
                ),
              ],
            ),
          IosGroup(
            header: '${model.name} · ${model.size}',
            footer: '右上角导出当前页 PNG。在配套应用中选择相册表盘，图片不会自动换日。',
            children: [
              IosRow(
                icon: Icons.event_rounded,
                title: day,
                subtitle: '${lessons.length} 项安排',
                onTap: pickDay,
              ),
              if (dates.length > 1)
                Wrap(
                  alignment: WrapAlignment.spaceEvenly,
                  children: [
                    IosTextButton(
                      '上个课日',
                      onPressed: selected == 0
                          ? null
                          : () => select(selected - 1),
                    ),
                    IosTextButton(
                      '下个课日',
                      onPressed: selected + 1 == dates.length
                          ? null
                          : () => select(selected + 1),
                    ),
                  ],
                ),
              IosRow(
                icon: Icons.schedule_rounded,
                title: '时钟位置',
                value: clock.label,
                onTap: changeClock,
              ),
              if (painter.pages > 1)
                IosRow(
                  icon: Icons.collections_rounded,
                  title: '打包当天全部图片',
                  subtitle: '${painter.pages} 张 PNG · ZIP',
                  onTap: busy ? null : () => send(painter, all: true),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
