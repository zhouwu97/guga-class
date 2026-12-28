import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:timetable/campus_theme.dart';
import 'package:timetable/timetable.dart';

import 'ai_endpoint.dart' show aiBuiltinEnabled;
import 'features/ai/ai_theme.dart';
import 'features/ai/assistant.dart';
import 'features/ai/files/image_import.dart';
import 'appearance_page.dart';
import 'course_sheet.dart';
import 'exam_sheet.dart';
import 'features/school_import/preview.dart';
import 'features/school_import/import_page.dart';
import 'features/school_import/school_import.dart';
import 'features/workspaces/archives.dart';
import 'features/workspaces/transfer.dart';
import 'features/workspaces/workspace.dart';
import 'glass/scene.dart';
import 'glass_dock.dart';
import 'getting_started.dart';
import 'ios.dart';
import 'library_page.dart';
import 'nearby_page.dart';
import 'periods_page.dart';
import 'platform/calendar_sync.dart';
import 'platform/wear_schedule.dart';
import 'wear_share_page.dart';
import 'platform/projection.dart';
import 'settings_tab.dart';
import 'startup_page.dart';
import 'theme_reveal.dart';
import 'today_page.dart';
import 'week_exams.dart';

class SchedulePage extends StatefulWidget {
  const SchedulePage(this.store, {super.key});
  final WorkspaceStore store;
  @override
  State<SchedulePage> createState() => _SchedulePageState();
}

class _SchedulePageState extends State<SchedulePage>
    with WidgetsBindingObserver {
  LocalTerm get term => widget.store.book.active;
  int get revision => widget.store.revision;
  int get currentWeek => ((termDayIndex(term, schoolToday()) / 7).floor() + 1)
      .clamp(1, term.weeks);

  late int week = currentWeek;
  late final pages = PageController(initialPage: week - 1);
  // 必须在 initState 里取值：带初始值的 late 字段要到第一次读取才求值，
  // 那时已是改后的值，首次改开学日期或导入就不会重新定位到本周。
  late String selected;
  late DateTime firstDay;
  final picture = GlobalKey();
  int reminderCount = 0;

  /// 底栏标签：0 今天、1 课表、2 AI（关掉「底部 AI 入口」时是导入）、3 设置。打开先停在今天。
  int tab = 0;
  late String dockEntry;

  /// 第三个标签是导入页，AI 改从设置或「＋」打开。
  bool get importTab => dockEntry == 'import';

  /// 导入标签的底部搜索：搜索词交给学校目录筛选，底栏收成小圆托着搜索框。
  final importQuery = TextEditingController();
  final importFocus = FocusNode();
  bool importSearching = false;
  bool importVisited = false;

  /// AI、设置首次切到时才构建，之后保留滚动位置。
  final visited = {0, 1};

  /// 今天页选中的日期；课表页点星期栏也改它。
  final selectedDay = ValueNotifier(schoolToday());

  /// AI 页把一行输入框交给底栏画；打字时底栏让位。
  final ai = AiDock();
  // 同一个页面在底栏和独立路由之间移动，保留会话、草稿和图解状态。
  final _assistantKey = GlobalKey();
  MaterialPageRoute<void>? _assistantRoute;

  /// AI 页点了底栏左边小圆：标签胶囊展开，输入框收回圆钮。
  bool aiTabs = false;

  /// 往下滚时底栏收起，往上滚、点小圆或换标签时展开。
  bool dockCollapsed = false;
  Future<void> platformWrite = Future.value();
  bool calendarBusy = false;
  Timer? clock;

  @override
  void initState() {
    super.initState();
    dockEntry = widget.store.book.dockEntry;
    ai.standing.addListener(() {
      if (mounted) setState(() {});
    });
    importFocus.addListener(() {
      if (mounted) setState(() {});
    });
    selected = term.id;
    firstDay = term.start;
    WidgetsBinding.instance.addObserver(this);
    widget.store.addListener(changed);
    scheduleDestination.addListener(openDestination);
    if (scheduleDestination.value != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => openDestination());
    }
    ImageImport.shared.addListener(showShared);
    if (widget.store.guidePending) {
      widget.store.guidePending = false;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await StartupGate.ready(context);
        if (mounted &&
            tab == 0 &&
            !ImageImport.hasPending &&
            scheduleDestination.value == null &&
            ModalRoute.of(context)?.isCurrent == true) {
          unawaited(guarded(() => showGuide(firstLaunch: true)));
        }
      });
    }
    // 冷启动的分享可能在加载课表期间已送达，此时还没有页面监听通知。
    if (aiBuiltinEnabled && ImageImport.hasPending) {
      if (dockEntry == 'import') {
        WidgetsBinding.instance.addPostFrameCallback((_) => showShared());
      } else {
        visited.add(tab = 2);
      }
    }
    sync();
    // 取色上线前选的壁纸补算一次；图片损坏时保持原样显示。
    ensureWallpaperTint(widget.store).ignore();
    // 表头“今天还有几节课”随时间变化。
    clock = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.store.removeListener(changed);
    scheduleDestination.removeListener(openDestination);
    ImageImport.shared.removeListener(showShared);
    clock?.cancel();
    pages.dispose();
    selectedDay.dispose();
    ai.dispose();
    importQuery.dispose();
    importFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) sync();
  }

  void sync() {
    final stamp = revision;
    platformWrite = platformWrite.then((_) async {
      if (!mounted || stamp != revision) return;
      try {
        final count = await projectSchedule(
          term,
          keepAlive: widget.store.book.keepAlive,
        );
        if (mounted && stamp == revision) reminderCount = count;
      } on PlatformException {
        if (mounted) message('系统提醒或小组件更新失败，返回课表可重试');
      } on MissingPluginException {
        /* Widget 测试无原生引擎。 */
      }
      if (mounted && stamp == revision && widget.store.book.calendarEnabled) {
        await guarded(() => syncCalendar(stamp));
      }
    });
  }

  Future<void> syncCalendar(int stamp) async {
    final book = widget.store.book;
    try {
      final id = await syncSystemCalendar(
        book.calendarId,
        book.active,
        () => mounted && stamp == revision,
      );
      if (id == null || id == book.calendarId) return;
      var recorded = false;
      try {
        if (!mounted || stamp != revision) return;
        await widget.store.change((b) => b.calendarId = id, expected: stamp);
        recorded = true;
      } finally {
        if (!recorded) await removeSystemCalendar(id);
      }
    } on PlatformException catch (error) {
      if (!mounted || stamp != revision) return;
      if (error.code == 'calendar_permission') {
        await widget.store.change(
          (b) => b.calendarEnabled = false,
          expected: stamp,
        );
        if (mounted) message('系统日历权限已关闭，已停止同步');
      } else {
        message(error.message ?? '系统日历同步失败，返回课表可重试');
      }
    }
  }

  Future<void> toggleCalendar(bool enabled) async {
    if (calendarBusy) return;
    setState(() => calendarBusy = true);
    try {
      if (enabled && !await requestCalendarPermission()) {
        if (mounted) message('未获得系统日历权限');
        return;
      }
      if (!mounted) return;
      final pending = platformWrite.then((_) async {
        if (!mounted) return;
        final id = widget.store.book.calendarId;
        var removed = false;
        if (!enabled && id != null) {
          try {
            await removeSystemCalendar(id);
            removed = true;
          } on PlatformException catch (error) {
            if (error.code != 'calendar_permission') rethrow;
            if (mounted) message('请恢复日历权限后重新开关同步，以删除旧日历');
          }
        }
        await widget.store.change((book) {
          book.calendarEnabled = enabled;
          if (removed) book.calendarId = null;
        });
      });
      platformWrite = pending.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {},
      );
      await pending;
    } finally {
      if (mounted) setState(() => calendarBusy = false);
    }
  }

  void changed() {
    final entry = widget.store.book.dockEntry;
    if (entry != dockEntry) {
      dockEntry = entry;
      endImportSearch(rebuild: false);
      if (tab == 2) {
        tab = 0;
        aiTabs = false;
        dockCollapsed = false;
      }
    }
    if (selected != term.id || firstDay != term.start || week > term.weeks) {
      // 换到另一张课表（含刚从备份恢复的）：图丢了回到默认背景，没取过色的补算。
      if (selected != term.id) ensureWallpaperTint(widget.store).ignore();
      selected = term.id;
      firstDay = term.start;
      week = currentWeek;
    }
    // 空表不画翻页视图，控制器这时没有挂上，跳页会落空；等导入后视图重新挂上，
    // 它会按创建时的 initialPage 停在旧课表那一周。所以每次变更后都按 [week] 再对齐一次。
    WidgetsBinding.instance.addPostFrameCallback((_) => alignPage());
    setState(() {});
    sync();
  }

  /// 翻页位置与标题周次 [week] 不一致时跳过去；用户正在拖动或动画进行中不打断。
  void alignPage() {
    if (!mounted || !pages.hasClients) return;
    final position = pages.position;
    if (position.isScrollingNotifier.value || !position.hasContentDimensions) {
      return;
    }
    if ((pages.page ?? -1).round() != week - 1) pages.jumpToPage(week - 1);
  }

  void message(String value) => showDockToast(context, value);

  Future<void> _openAiSettings() async {
    if (!aiBuiltinEnabled) return;
    if (!visited.contains(2)) {
      setState(() => visited.add(2));
      await WidgetsBinding.instance.endOfFrame;
    }
    if (mounted && tab == 3) await ai.openSettings();
  }

  Future<void> guarded(Future<void> Function() action) async {
    try {
      await action();
    } on FormatException catch (e) {
      if (mounted) message(e.message);
    } catch (_) {
      if (mounted) message('操作未完成，原课表已保留，请重试');
    }
  }

  Future<void> edit(void Function(LocalTerm) change, {int? expected}) =>
      widget.store.change((book) => change(book.active), expected: expected);
  Future<String?> choose(String title, List<String> choices) => showIosActions(
    context,
    title: title,
    actions: choices.where((c) => c != '取消').toList(),
    destructive: const {'确认删除'},
  );
  Future<String?> input(String label, {String value = ''}) =>
      showIosInput(context, title: label, value: value);

  Future<void> startDate() async {
    final stamp = revision;
    final date = await showIosDatePicker(
      context,
      initial: term.start,
      title: '开学第一周',
    );
    if (date != null) await edit((t) => t.start = date, expected: stamp);
  }

  /// [day] 来自今天页的「＋」：预选那天的星期和所在教学周。
  Future<void> editor([CourseBlock? course, DateTime? day]) {
    final stamp = revision, target = term.id, d = day ?? DateTime.now();
    final dayWeek = day == null ? null : teachingWeekOf(term, day);
    return showCourseSheet(
      context,
      course: course,
      currentWeek: week,
      maxWeek: term.weeks,
      starts: term.periodsOn(d).starts,
      ends: term.periodsOn(d).ends,
      weekday: day?.weekday,
      weeks: dayWeek == null ? null : {dayWeek},
      isCurrent: () => mounted && target == term.id,
      onAiImport: course == null ? aiImport : null,
      overlaps: (d) => term.overlaps(d, self: course),
      onSave: (d) => edit(
        (t) => t.saveManual(
          d,
          courseKey: course?.courseKey,
          meetingKey: course?.meetingKey,
        ),
        expected: stamp,
      ),
    );
  }

  Future<void> examEditor({LocalExam? exam, DateTime? day}) async {
    final stamp = revision;
    final names = <String>{
      for (final b in term.blocks)
        if (b.name.trim().isNotEmpty) b.name.trim(),
    }.toList();
    await showExamSheet(
      context,
      exam: exam,
      initialDay: day,
      courseNames: names,
      onAiImport: exam == null ? () => guarded(aiImport) : null,
      onSave: (saved) => edit((t) => t.saveExam(saved), expected: stamp),
      onDelete: exam == null
          ? null
          : (id) => edit((t) => t.removeExam(id), expected: stamp),
    );
  }

  Future<void> examHistory() => showExamHistorySheet(
    context,
    store: widget.store,
    onEdit: (e) => guarded(() => examEditor(exam: e)),
    onAiImport: () => guarded(aiImport),
  );

  Future<void> aiImport() async {
    if (dockEntry == 'import') return _pushAssistant(autofocus: true);
    select(2, expandInput: true);
  }

  Future<void> _pushAssistant({required bool autofocus}) async {
    if (_assistantRoute != null) return;
    final route = MaterialPageRoute<void>(
      builder: (_) => AiTheme(
        widget.store,
        child: AssistantPage(
          widget.store,
          key: _assistantKey,
          showBack: true,
          autofocus: autofocus,
          fieldShown: autofocus,
          onOpenExam: (e) => guarded(() => examEditor(exam: e)),
          onOpenSchedule: (day) {
            Navigator.of(context).pop();
            _showSchedule(day);
          },
        ),
      ),
    );
    setState(() {
      _assistantRoute = route;
      visited.add(2);
    });
    final popped = Navigator.of(context).push(route);
    // 退场动画结束时与路由移除同帧挂回 IndexedStack。
    route.animation!.addStatusListener((status) {
      if (status == AnimationStatus.dismissed && mounted) {
        setState(() => _assistantRoute = null);
      }
    });
    await popped;
  }

  void _showSchedule(DateTime? day) {
    if (day != null) selectedDay.value = day;
    final w = day == null ? null : teachingWeekOf(term, day);
    select(1);
    if (w != null && w >= 1 && w <= term.weeks) {
      setState(() => week = w);
      if (pages.hasClients) pages.jumpToPage(w - 1);
    }
  }

  Future<void> showGuide({bool firstLaunch = false}) async {
    final action = await Navigator.push<GuideAction>(
      context,
      MaterialPageRoute(
        builder: (_) => GettingStarted(firstLaunch: firstLaunch),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case GuideAction.importSchedule:
        await openImport();
      case GuideAction.addCourse:
        await editor();
    }
  }

  /// 课表页右上角圆钮和今天页「去导入」：底栏是导入入口时直接切到导入标签；
  /// 否则推进单独的导入页，导入后回到课表。
  Future<void> openImport() async {
    if (importTab) return select(2);
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            ImportPage(widget.store, onImportFile: () => guarded(importFile)),
      ),
    );
    if (mounted && saved == true) select(1);
  }

  /// 「从文件导入」：打开「课表与存档」，本机文件直接列出来，其他位置走系统选择器。
  Future<void> importFile() => manage();

  /// 点本机列表里的一个文件：咕嘎存档在预览里默认恢复为新课表，其他文件默认导入当前课表。
  Future<bool> importLocal(ScheduleArchive a) async {
    final stamp = revision;
    final text = a.text ?? await readArchive(a.uri);
    final name =
        RegExp(r'\.(json|csv|ics)$', caseSensitive: false).hasMatch(a.file)
        ? a.file
        : '${a.file}.json';
    final draft = parseScheduleFile(name, text, term);
    if (!mounted || stamp != revision) return false;
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ImportPreview(draft, widget.store, stamp),
      ),
    );
    if (mounted && saved == true) select(1);
    return saved == true;
  }

  /// 系统文件选择器：iCloud、微信、下载等 App 外的位置。
  Future<bool> pickFile() async {
    final stamp = revision;
    final pick = await FilePicker.platform.pickFiles(withData: false);
    if (!mounted || pick == null || stamp != revision) return false;
    final p = pick.files.single;
    if (p.size > 8 * 1024 * 1024 || p.path == null) {
      throw const FormatException('请选择 8 MB 以内的课表文件');
    }
    final draft = parseScheduleFile(
      p.name,
      await File(p.path!).readAsString(),
      term,
    );
    if (!mounted || stamp != revision) return false;
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ImportPreview(draft, widget.store, stamp),
      ),
    );
    if (mounted && saved == true) select(1);
    return saved == true;
  }

  Future<void> periods() => Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => PeriodsPage(store: widget.store)),
  );

  /// 「课表与存档」二级页：切换、新建、存档、导入和分享都在这里。
  Future<void> manage() => Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => LibraryPage(
        store: widget.store,
        shareTerm: (t, leave) => guarded(() => share(t, leave: leave)),
        shareFile: (a) => guarded(() => shareFile(a)),
        openFile: (a) async {
          var done = false;
          await guarded(() async => done = await importLocal(a));
          return done;
        },
        pickFile: () async {
          var done = false;
          await guarded(() async => done = await pickFile());
          return done;
        },
        createTable: (action) => guarded(() => createTable(action)),
        saveArchive: () async {
          var done = false;
          await guarded(() async => done = await saveArchive());
          return done;
        },
        deleteTable: (t) => guarded(() => deleteTable(t)),
        deleteFile: (a) => guarded(() => deleteArchive(a.uri)),
      ),
    ),
  );

  Future<bool> saveArchive() async {
    final name = await input('存档当前课表', value: '${term.name} 存档');
    if (name == null) return false;
    await writeArchive(term, name);
    if (!mounted) return false;
    message(Platform.isIOS ? '已存到「文件」App 的咕嘎课程表文件夹' : '已存到「下载/咕嘎课程表」');
    return true;
  }

  /// 「课表与存档」左滑删除、撤销时间过了以后才调用：删掉这张课表和它的学校会话、
  /// 本地提醒；删的是当前课表就切到剩下的第一张，一张不剩时补一张空课表。
  Future<void> deleteTable(LocalTerm t) async {
    await forgetSchool(t);
    await widget.store.change((b) {
      b.tables.removeWhere((x) => x.id == t.id);
      if (b.tables.isEmpty) b.tables.add(LocalTerm.create('我的课表'));
      if (!b.tables.any((x) => x.id == b.activeId)) {
        b.activeId = b.tables.first.id;
      }
    });
  }

  /// 「新建课表」或「为当前课表新建学期」：先起名，再切过去。
  Future<void> createTable(String action) async {
    final stamp = revision;
    final name = await input(action);
    if (name == null) return;
    await widget.store.change((b) {
      final t = action == '新建课表'
          ? LocalTerm.create(name)
          : LocalTerm.create(
              b.active.name,
              workspace: b.active.workspace,
              term: name,
            );
      b.tables.add(t);
      b.activeId = t.id;
    }, expected: stamp);
  }

  /// 今天页点右下圆钮弹出的菜单：给当天加课、添加考试、AI 识别。
  Future<void> todayAddMenu(DateTime day) async {
    final action = await showGlassMenu<String>(
      context,
      entries: const [
        GlassMenuEntry('add', '添加课程', Icons.add_rounded),
        GlassMenuEntry('exam', '添加考试', Icons.event_note_outlined),
        GlassMenuEntry('ai', '咕嘎 AI', Icons.auto_awesome_outlined),
      ],
    );
    if (!mounted || action == null) return;
    await switch (action) {
      'add' => editor(null, day),
      'exam' => examEditor(day: day),
      _ => aiImport(),
    };
  }

  /// 课表页点右下圆钮弹出的菜单：加课、加考试、AI 识别，和「课表与存档」。
  Future<void> addMenu() async {
    final action = await showGlassMenu<String>(
      context,
      entries: const [
        GlassMenuEntry('add', '添加课程', Icons.add_rounded),
        GlassMenuEntry('exam', '添加考试', Icons.event_note_outlined),
        GlassMenuEntry('ai', '咕嘎 AI', Icons.auto_awesome_outlined),
        null,
        GlassMenuEntry('library', '课表与存档', Icons.inventory_2_outlined),
      ],
    );
    if (!mounted || action == null) return;
    await switch (action) {
      'add' => editor(),
      'exam' => examEditor(),
      'ai' => aiImport(),
      _ => manage(),
    };
  }

  /// 右下圆钮跟着标签换事做；今天页的「＋」可添加课程、考试或咕嘎 AI，AI 页展开标签后点它回到输入框，
  /// 设置页是深浅色开关（还没解锁时按住 1.3 秒打开开发者模式）。
  DockAction dockAction(DateTime day) => switch (tab) {
    0 => DockAction(
      icon: Icons.add_rounded,
      label: '添加课程、考试或咕嘎 AI',
      onTap: () => guarded(() => todayAddMenu(day)),
    ),
    1 => DockAction(
      icon: Icons.add_rounded,
      label: '添加课程、考试、咕嘎 AI、课表与存档',
      onTap: () => guarded(addMenu),
    ),
    2 when importTab => DockAction(
      icon: Icons.search_rounded,
      label: '搜索学校或教务系统',
      onTap: () => setState(() => importSearching = true),
    ),
    2 => DockAction(
      icon: Icons.edit_outlined,
      label: '输入消息',
      onTap: () => setState(() => aiTabs = false),
    ),
    _ => DockAction(
      icon: Theme.of(context).brightness == Brightness.dark
          ? Icons.light_mode_rounded
          : Icons.dark_mode_rounded,
      label: Theme.of(context).brightness == Brightness.dark
          ? '切换到浅色'
          : '切换到深色',
      onTap: () => guarded(toggleTheme),
      // 已解锁时照样蓄满一圈，只提示入口在哪，免得长按毫无反应像是功能没了。
      onHold: () => guarded(unlockDeveloper),
      charge: true,
    ),
  };

  /// 切到和眼前相反的深浅色（顺带关掉「跟随手机」），从右下圆钮处揭开。
  Future<void> toggleTheme() {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final size = MediaQuery.sizeOf(context);
    const r = GugaDock.height / 2;
    final center = Offset(
      size.width - 16 - r,
      size.height - MediaQuery.paddingOf(context).bottom - 12 - r,
    );
    return ThemeReveal.run(
      context,
      center,
      () => widget.store.change((b) => b.theme = dark ? 'light' : 'dark'),
    );
  }

  Future<void> unlockDeveloper() async {
    if (widget.store.book.developer) {
      message('开发者模式已经打开，在设置最下面');
      return;
    }
    await widget.store.change((b) => b.developer = true);
    message('咕咕嘎嘎！开发者模式已打开，设置最下面多了一组');
  }

  Future<void> disconnect() async {
    final stamp = revision;
    await forgetSchool(term);
    await edit((t) => t.school = null, expected: stamp);
    if (mounted) message('本课表的学校会话已清除');
  }

  Future<void> licenses() async {
    final texts = await Future.wait(
      [
        'warehouse-MIT.txt',
        'nju-Apache-2.0.txt',
        'AndroidLiquidGlass-Apache-2.0.txt',
        'design-systems-MIT.txt',
        'fonts-OFL-1.1.txt',
        'p2l-runtime-MIT.txt',
      ].map((p) => rootBundle.loadString('assets/licenses/$p')),
    );
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) {
          final ios = IosColors.of(context);
          return Scaffold(
            backgroundColor: ios.page,
            appBar: const IosSettingsBar('第三方许可', actions: []),
            body: ListView(
              padding: EdgeInsets.fromLTRB(
                16,
                8,
                16,
                MediaQuery.paddingOf(context).bottom + 24,
              ),
              children: [
                for (final text in texts)
                  Container(
                    margin: const EdgeInsets.only(bottom: 16),
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: ios.cell,
                      borderRadius: BorderRadius.circular(iosCellRadius),
                    ),
                    child: SelectableText(
                      // 英文许可证按 80 列硬换行，在手机上会断得参差不齐；
                      // 只合并段内换行，缩进行、列表和中文保持原样。
                      text.trim().replaceAll(
                        RegExp(r'(?<=[\x21-\x7E])\n(?=[A-Za-z0-9"(])'),
                        ' ',
                      ),
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.5,
                        color: ios.secondary,
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> appearance() => Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => AppearancePage(
        store: widget.store,
        guard: guarded,
        timetable: (controller, opacity, {textOpacity, rows}) => timetable(
          controller,
          opacity: opacity,
          textOpacity: textOpacity,
          preview: true,
          rows: rows,
        ),
        today: (_) => TodayPage(
          store: widget.store,
          day: selectedDay,
          bottomInset: 100,
          onImport: () {},
          onCourseTap: (_, _) {},
        ),
      ),
    ),
  );

  Future<void> openWearables(
    LocalTerm t, {
    required bool current,
    bool shortcut = false,
  }) async {
    void checkActive() {
      if (!mounted || term.id != t.id) {
        throw const FormatException('当前课表已切换，请重新选择');
      }
    }

    final WearLive? live = current && (Platform.isAndroid || Platform.isIOS)
        ? (
            mode: () => !term.reminders
                ? WearAlerts.off
                : term.wristMode
                ? WearAlerts.wrist
                : WearAlerts.courses,
            calendarOn: () => widget.store.book.calendarEnabled,
            alerts: (mode) async {
              checkActive();
              if (mode != WearAlerts.off && !await notificationsAllowed()) {
                return;
              }
              checkActive();
              await edit((t) {
                t.reminders = mode != WearAlerts.off;
                t.wristMode = mode == WearAlerts.wrist;
              }, expected: revision);
            },
            calendar: () async {
              checkActive();
              await toggleCalendar(true);
            },
            test: () async {
              checkActive();
              await testReminder();
            },
            send: (event) async {
              checkActive();
              if (!await notificationsAllowed()) return;
              checkActive();
              final sent = await schedulePlatform.invokeMethod<bool>(
                'sendToWrist',
                wristMessage(event),
              );
              if (mounted) {
                message(
                  sent == true
                      ? (Platform.isIOS ? '5 秒后发出通知，可以先锁屏' : '已发到手机通知栏，请在手环上查看')
                      : '通知未发出，请检查课前提醒权限和课程时间',
                );
              }
            },
          )
        : null;

    final page = WearSharePage(
      term: t,
      share: shareBytes,
      live: live,
      save: Platform.isAndroid || Platform.isIOS
          ? (data, name) async =>
                await FilePicker.platform.saveFile(
                  dialogTitle: '保存到手机',
                  fileName: name,
                  bytes: data,
                ) !=
                null
          : null,
      remember: current
          ? (name) async {
              checkActive();
              if (widget.store.book.favoriteBand != name) {
                await widget.store.change(
                  (book) => book.favoriteBand = name,
                  expected: revision,
                );
              }
            }
          : null,
    );
    final saved = shortcut ? widget.store.book.favoriteBand : null;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => page.start(saved)),
    );
  }

  /// 分享一张课表。WakeUp 能导入的 CSV 排第一，咕嘎存档放最后；
  /// 课表图片只有当前课表才有，要先 [leave] 回到课表页再截。
  Future<void> share(
    LocalTerm t, {
    VoidCallback? leave,
    bool archived = false,
  }) async {
    final current = !archived && t.id == term.id;
    final kinds = {
      'WakeUp 课程表 CSV': 'WakeUp 可直接导入，Excel、WPS 能打开',
      '日历 ICS': '手机日历、Google、Outlook、飞书、钉钉',
      '蓝牙发送': '直接发给附近打开咕嘎「蓝牙接收」的同学',
      '分享至手环': '小米、华为、荣耀、三星、Amazfit 等',
      if (current) '本周课表图片': '发给同学或存到相册',
      '咕嘎存档': '作息、调课、颜色全保留，用咕嘎打开',
    };
    final kind = await showIosActions(
      context,
      title: '分享「${t.name}」',
      actions: kinds.keys.toList(),
      subtitles: kinds,
    );
    if (!mounted || kind == null) return;
    if (kind == '蓝牙发送') {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => NearbyPage(term: t)),
      );
      return;
    }
    final name = archiveFileName(t.name);
    if (kind == '分享至手环') return openWearables(t, current: current);
    if (kind == '本周课表图片') {
      leave?.call();
      return shareBytes(await captureWeek(), 'image/png', '$name.png');
    }
    final (content, mime, file) = switch (kind) {
      '咕嘎存档' => (backupSchedule(t), 'application/json', '$name.guga.json'),
      '日历 ICS' => (icsSchedule(t), 'text/calendar', '$name.ics'),
      _ => (csvSchedule(t), 'text/csv', '$name.csv'),
    };
    await shareBytes(Uint8List.fromList(utf8.encode(content)), mime, file);
  }

  /// 「课表与存档」里的文件：咕嘎存档可以换格式分享，其他文件原样发出去。
  Future<void> shareFile(ScheduleArchive a) async {
    final text = a.text ?? await readArchive(a.uri);
    if (!mounted) return;
    if (a.summary != null) {
      final data = jsonDecode(text) as Map<String, dynamic>;
      return share(LocalTerm.read(data['table']), archived: true);
    }
    final mime = switch (a.file.split('.').last.toLowerCase()) {
      'csv' => 'text/csv',
      'ics' => 'text/calendar',
      'json' => 'application/json',
      _ => 'application/octet-stream',
    };
    await shareBytes(Uint8List.fromList(utf8.encode(text)), mime, a.file);
  }

  /// 截当前课表这一周的图；截图要求课表标签正在绘制，截完回到原来的标签。
  Future<Uint8List> captureWeek() async {
    final back = tab;
    if (tab != 1) setState(() => tab = 1);
    try {
      // 刚从二级页返回时，课表页要等一帧才重新绘制。
      await WidgetsBinding.instance.endOfFrame;
      await WidgetsBinding.instance.endOfFrame;
      final render =
          picture.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await render.toImage(pixelRatio: 2);
      try {
        return (await image.toByteData(
          format: ui.ImageByteFormat.png,
        ))!.buffer.asUint8List();
      } finally {
        image.dispose();
      }
    } finally {
      if (mounted && back != tab) setState(() => tab = back);
    }
  }

  Future<void> shareBytes(Uint8List bytes, String mime, String file) async {
    if (!mounted) return;
    final box = context.findRenderObject() as RenderBox;
    await Share.shareXFiles(
      [XFile.fromData(bytes, mimeType: mime)],
      fileNameOverrides: [file],
      sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
    );
  }

  Future<void> removed() async {
    final rules = term.overrides
        .where(
          (o) =>
              o.type == ScheduleOverrideType.cancel ||
              o.status == ScheduleOverrideStatus.orphaned ||
              o.status == ScheduleOverrideStatus.needsReview,
        )
        .toList();
    if (rules.isEmpty) {
      message('没有已删除或待核对的课程');
      return;
    }
    final stamp = revision;
    String name(ScheduleOverride o) =>
        term.courses
            .where((c) => c.courseKey == o.courseKey)
            .firstOrNull
            ?.name ??
        '来源已移除';
    final id = await showModalBottomSheet<String>(
      context: context,
      sheetAnimationStyle: iosSheetAnimation,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: IosColors.of(context).page,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      ),
      builder: (ctx) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(ctx).height * .75,
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            const IosLargeTitle('已删除的课程'),
            IosGroup(
              footer: '恢复后，这门课会重新出现在原来的周次里。',
              children: [
                for (final o in rules)
                  IosRow(
                    title: name(o),
                    subtitle:
                        '第 ${(o.affectedWeeks.toList()..sort()).join('、')} 周',
                    trailing: Text(
                      o.type == ScheduleOverrideType.cancel ? '恢复' : '移除调整',
                      style: TextStyle(
                        fontSize: 16,
                        color: Theme.of(ctx).colorScheme.primary,
                      ),
                    ),
                    onTap: () => Navigator.pop(ctx, o.id),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
    if (id != null) {
      await edit(
        (t) => t.overrides.removeWhere((o) => o.id == id),
        expected: stamp,
      );
    }
  }

  Future<void> editCourseInfo(
    CourseBlock c,
    Meeting base,
    int stamp,
    int shownWeek,
  ) async {
    const restore = '恢复教务原值';
    final field = await choose('修改课程信息', [
      '课程名',
      '教师',
      '教室',
      if (term.hasCourseInfoEdits(c)) restore,
    ]);
    if (!mounted || field == null) return;
    if (field == restore) {
      await restoreCourseInfo(c, stamp);
      return;
    }
    final original = switch (field) {
      '课程名' => c.name,
      '教师' => c.teacher ?? '',
      _ => c.location ?? '',
    };
    final value = await showIosInput(context, title: field, value: original);
    if (!mounted || value == null || value == original) return;
    if (field == '课程名') {
      await edit((t) => t.renameCourse(c.courseKey!, value), expected: stamp);
      return;
    }
    final rule = term.overrides
        .where((rule) => rule.id == c.overrideId)
        .firstOrNull;
    final sourceWeek = shownWeek - (rule?.weekOffset ?? 0);
    final available = base.weeks.isEmpty
        ? {for (var w = 1; w <= term.weeks; w++) w}
        : base.weeks;
    final scope = await choose('应用周次', [
      '全部周次',
      if (available.contains(sourceWeek)) '仅本周',
      '指定周次',
    ]);
    if (!mounted || scope == null) return;
    final selected = switch (scope) {
      '全部周次' => available,
      '仅本周' => {sourceWeek},
      _ => await SelectWeeksSheet.show(
        context,
        course: c,
        currentAcademicWeek: sourceWeek,
        sourceWeeks: available,
        totalTeachingWeeks: term.weeks,
      ),
    };
    if (!mounted || selected == null) return;
    await edit((t) {
      t.adjust(
        c,
        field == '教师'
            ? ScheduleOverrideType.changeTeacher
            : ScheduleOverrideType.changeRoom,
        selected,
        teacher: field == '教师' ? value : null,
        target: field == '教室'
            ? (
                weekday: base.weekday,
                startSection: base.startSection,
                endSection: base.endSection,
                newRoom: value,
              )
            : null,
      );
    }, expected: stamp);
  }

  Future<void> restoreCourseInfo(CourseBlock c, int stamp) async {
    final action = await showIosActions(
      context,
      title: '恢复教务原值',
      message: '恢复课程名和这条排课的教师、教室。',
      actions: ['恢复'],
    );
    if (mounted && action != null) {
      await edit((t) => t.restoreCourseInfo(c), expected: stamp);
    }
  }

  Future<void> detail(CourseBlock c, {int? shownWeek}) async {
    final academicWeek = shownWeek ?? week;
    final stamp = revision,
        base = term.meeting(c.meetingKey!),
        target = term.id;
    Future<bool?> cancel(BuildContext ctx, ScheduleOverride? old) =>
        CourseCancellationSheet.show(
          ctx,
          course: c,
          baseMeeting: base,
          totalTeachingWeeks: term.weeks,
          currentAcademicWeek: academicWeek,
          isCurrent: () => mounted && target == term.id,
          onDelete: (weeks) => edit(
            (t) => t.adjust(
              c,
              ScheduleOverrideType.cancel,
              weeks,
              editing: old?.type.affectsTime == true ? old?.id : null,
            ),
            expected: stamp,
          ),
        );
    await CourseDetailSheet.show(
      context,
      course: c,
      currentAcademicWeek: academicWeek,
      overrides: term.overrides,
      onEditInfo: c.source == CourseSource.edu.name
          ? () => guarded(() => editCourseInfo(c, base, stamp, academicWeek))
          : null,
      hasInfoEdits: term.hasCourseInfoEdits(c),
      onEditCustomCourse: () => guarded(() => editor(c)),
      onDeleteCustomCourse: () => guarded(() async {
        await cancel(context, null);
      }),
      onCancel: cancel,
      onRestoreOverride: (id) => edit(
        (t) => t.overrides.removeWhere((o) => o.id == id),
        expected: stamp,
      ),
      onAdjust: (ctx, old) => CourseAdjustmentSheet.show(
        ctx,
        course: c,
        baseMeeting: term.adjustable(c.meetingKey!),
        totalTeachingWeeks: term.weeks,
        isCurrent: () => mounted && target == term.id,
        currentAcademicWeek: academicWeek,
        existingOverride: old?.type == ScheduleOverrideType.changeTeacher
            ? null
            : old,
        preview: (d) => const ScheduleConflictService().check(
          currentResolved: term.resolved,
          targetCourseKey: c.courseKey!,
          targetMeetingKey: c.meetingKey!,
          targetWeekday: d.target.weekday,
          targetStartSection: d.target.startSection,
          targetEndSection: d.target.endSection,
          targetWeeks: d.affectedWeeks.map((w) => w + d.weekOffset).toSet(),
          sourceWeeks: d.affectedWeeks,
          editingOverrideId: old?.id,
        ),
        onSave: (d, time, room, replace, allow) => edit(
          (t) => t.adjust(
            c,
            time
                ? ScheduleOverrideType.reschedule
                : ScheduleOverrideType.changeRoom,
            d.affectedWeeks,
            target: d.target,
            offset: d.weekOffset,
            editing: old?.type == ScheduleOverrideType.changeTeacher
                ? null
                : old?.id,
            replace: replace,
          ),
          expected: stamp,
        ),
      ),
    );
  }

  double value(String key, double fallback) =>
      (term.appearance[key] as num?)?.toDouble() ?? fallback;
  ScheduleColorOption color(String key) =>
      ScheduleColorOption.fromStorage(term.appearance[key] as String?);

  /// 申请通知权限；被拒时提示去系统设置打开。
  Future<bool> notificationsAllowed() async {
    if (await schedulePlatform.invokeMethod<bool>('requestPermission') ==
        true) {
      return true;
    }
    if (!mounted) return false;
    final action = await choose('系统通知权限已关闭', ['返回课表', '打开系统设置']);
    if (action == '打开系统设置') {
      await schedulePlatform.invokeMethod('notificationSettings');
    }
    return false;
  }

  Future<void> toggle(bool enabled) async {
    if (enabled && !await notificationsAllowed()) return;
    // 直接用系统通知提醒；只有通知权限被关时才在上面提示去开。
    await edit((t) => t.reminders = enabled);
  }

  /// 走真实提醒同一条路（系统闹钟 → 广播 → 通知），退到桌面也能验证横幅。
  Future<void> testReminder() async {
    if (!await notificationsAllowed()) return;
    final sent = await schedulePlatform.invokeMethod<bool>('testReminder');
    if (!mounted) return;
    if (sent == false) {
      final action = await choose('课前提醒未能发送，请检查通知设置', ['返回', '打开系统设置']);
      if (action == '打开系统设置') {
        await schedulePlatform.invokeMethod('notificationSettings');
      }
      return;
    }
    message('已安排 5 秒后提醒，可以先回到桌面或锁屏');
  }

  /// 常驻通知栏：卡片本身就是通知，先要通知权限；改完由 sync() 交给原生起停前台服务。
  /// iOS 上是锁屏实时活动，不需要通知权限，但用户可以在系统设置里单独关掉。
  Future<void> toggleKeepAlive(bool enabled) async {
    if (enabled) {
      if (Platform.isIOS) {
        if (await schedulePlatform.invokeMethod<bool>('liveActivity') != true) {
          if (!mounted) return;
          final action = await choose('实时活动需要 iOS 16.2 以上，并在系统设置里允许', [
            '返回',
            '打开系统设置',
          ]);
          if (action == '打开系统设置') {
            await schedulePlatform.invokeMethod('notificationSettings');
          }
          return;
        }
      } else if (!await notificationsAllowed()) {
        return;
      }
    }
    await widget.store.change((b) => b.keepAlive = enabled);
    if (enabled && mounted) {
      message(Platform.isIOS ? '锁屏和灵动岛会显示正在上或下一节课' : '已在通知栏常驻课程卡片；国产手机还要允许自启动');
    }
  }

  /// 横幅、后台运行、精确闹钟：哪项没开就给哪项的入口。
  Future<void> reminderSetup() async {
    final health =
        await schedulePlatform.invokeMapMethod<String, bool>(
          'reminderHealth',
        ) ??
        const {};
    if (!mounted) return;
    final exact = health['exact'] ?? true, battery = health['battery'] ?? true;
    const alarm = '开启闹钟和提醒',
        background = '允许后台运行',
        autostart = '允许自启动',
        banner = '打开横幅通知';
    final action = await showIosActions(
      context,
      title: '让提醒准时弹出',
      message: [
        if (!exact) '「闹钟和提醒」未开启，提醒可能晚到',
        battery ? '后台运行：已允许' : '后台运行：未允许，省电时提醒可能被拦',
        '没有横幅时，在通知设置里打开「悬浮通知 / 横幅」',
        '小米、OPPO、vivo、华为等还要允许「自启动」，不要从最近任务里强行清掉',
      ].join('\n'),
      actions: [if (!exact) alarm, if (!battery) background, autostart, banner],
    );
    if (action == autostart) {
      // 系统读不到自启动是否已开；找不到厂商页时打开的是 App 详情。
      if (await schedulePlatform.invokeMethod<bool>('autostartSettings') !=
              true &&
          mounted) {
        message('在「应用信息 → 电池 / 耗电管理」里允许自启动和后台运行');
      }
      return;
    }
    final method = switch (action) {
      alarm => 'exactAlarmSettings',
      background => 'allowBackground',
      banner => 'notificationSettings',
      _ => null,
    };
    if (method != null) await schedulePlatform.invokeMethod(method);
  }

  Future<void> widgets() async {
    if (Platform.isAndroid) {
      const sizes = {
        '今日课表 4×2': 'large',
        '今日课表 2×2': 'small',
        '近期考试 4×2': 'examLarge',
        '近期考试 2×2': 'examSmall',
      };
      final size = await choose('选择桌面小组件', sizes.keys.toList());
      if (size == null) return;
      if (await schedulePlatform.invokeMethod<bool>('pinWidget', sizes[size]) ==
          true) {
        return;
      }
    }
    if (mounted) message('长按主屏幕，在小组件列表中选择咕嘎课程表');
  }

  void select(int index, {bool expandInput = false}) {
    if (index == 0 && tab == 0) {
      selectedDay.value = schoolToday();
    } else if (index == 1 && tab == 1) {
      backToCurrentWeek();
    } else if (index == 2 && tab == 2) {
      if (!importTab) setState(() => aiTabs = false);
    } else if (index != tab) {
      userScrolling = false;
      scrollTravel = 0;
      endImportSearch(rebuild: false);
      setState(() {
        // 导入标签单独记首次打开：visited 里的 2 只表示 AI 页已构建。
        if (index == 2 && importTab) {
          importVisited = true;
          tab = index;
        } else {
          visited.add(tab = index);
        }
        dockCollapsed = false;
        aiTabs = index == 2 && !expandInput;
      });
    }
  }

  /// 收起导入标签的搜索：清空搜索词、收键盘，底栏展开回四个标签。
  void endImportSearch({bool rebuild = true}) {
    if (!importSearching) return;
    importQuery.clear();
    importFocus.unfocus();
    importSearching = false;
    if (rebuild) setState(() {});
  }

  /// 竖向列表正被手指拖着，或拖完的惯性还在走；程序滚动（定位到某一行等）不收展底栏。
  bool userScrolling = false;

  /// 同一方向连续滚过的距离，往下为正，换向清零。
  double scrollTravel = 0;

  /// 往下连续滚过 48 才收起，往回 28 就展开：手指轻抖、小幅来回都不动底栏，想找标签时又来得快。
  static const collapseTravel = 48.0, expandTravel = 28.0;

  void foldDock(bool collapse) {
    scrollTravel = 0;
    if (collapse != dockCollapsed) setState(() => dockCollapsed = collapse);
  }

  /// 手指往上推（内容往下走）一段收起，往回拉一段展开；回到顶部附近总是展开。
  bool dockScroll(ScrollNotification n) {
    if (tab == 2) return false;
    final m = n.metrics;
    if (m.axis != Axis.vertical) return false;
    if (n is UserScrollNotification) {
      userScrolling = n.direction != ScrollDirection.idle;
      if (!userScrolling) scrollTravel = 0;
      return false;
    }
    final delta = n is ScrollUpdateNotification ? n.scrollDelta ?? 0 : 0.0;
    // 顶部、底部的橡皮筋不算：滚到底回弹时内容往回走，不能因此把底栏拉出来。
    if (!userScrolling || delta == 0 || m.outOfRange) return false;
    if (m.pixels <= m.minScrollExtent + 8) {
      foldDock(false);
      return false;
    }
    if (scrollTravel != 0 && (delta > 0) != (scrollTravel > 0)) {
      scrollTravel = 0;
    }
    scrollTravel += delta;
    if (scrollTravel >= collapseTravel) {
      foldDock(true);
    } else if (scrollTravel <= -expandTravel) {
      foldDock(false);
    }
    return false;
  }

  void openDestination() {
    final target = scheduleDestination.value;
    if (!mounted || target == null) return;
    scheduleDestination.value = null;
    if (target == 'exams') {
      select(0);
      unawaited(guarded(examHistory));
      return;
    }
    select(1);
    // 切标签后课表这一帧才挂上 PageController，等它画出来再翻页。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) backToCurrentWeek();
    });
  }

  /// 从别的应用分享图片进来：切到 AI 页，图片由 AI 页放进输入框。
  void showShared() {
    if (!mounted || !aiBuiltinEnabled) return;
    Navigator.of(context).popUntil((r) => r.isFirst || r == _assistantRoute);
    if (dockEntry == 'import') {
      unawaited(_pushAssistant(autofocus: false));
    } else {
      unawaited(aiImport());
    }
  }

  void backToCurrentWeek() {
    if (week == currentWeek) return;
    if (pages.hasClients) {
      pages.animateToPage(
        currentWeek - 1,
        duration: IosSpring.smooth.settle,
        curve: IosSpring.smooth.curve,
      );
    } else {
      setState(() => week = currentWeek);
    }
  }

  /// 点周课表的星期栏：切到今天页并选中那一天。
  void openDay(DateTime day) {
    selectedDay.value = day;
    if (tab != 0) {
      setState(() {
        tab = 0;
        dockCollapsed = false;
      });
    }
  }

  Future<void> termMenu() async {
    final list = widget.store.book.tables, stamp = revision;
    final action = await showGlassMenu<String>(
      context,
      top: MediaQuery.paddingOf(context).top + 52,
      entries: [
        for (final t in list)
          GlassMenuEntry(
            'table:${t.id}',
            list.where((o) => o.headerTerm == t.headerTerm).length > 1
                ? '${t.name} · ${t.headerTerm}'
                : t.headerTerm,
            t.id == term.id ? Icons.check_rounded : Icons.outlined_flag_rounded,
            current: t.id == term.id,
          ),
        null,
        const GlassMenuEntry('start', '设置开学日期', Icons.event_outlined),
        const GlassMenuEntry('manage', '课表与存档', Icons.inventory_2_outlined),
        const GlassMenuEntry('removed', '已删除的课程', Icons.restore_rounded),
      ],
    );
    if (!mounted || action == null) return;
    if (action.startsWith('table:')) {
      final id = action.substring(6);
      if (id != term.id) {
        await widget.store.change((b) => b.activeId = id, expected: stamp);
      }
    } else if (action == 'start') {
      await startDate();
    } else if (action == 'manage') {
      await manage();
    } else {
      await removed();
    }
  }

  String weekSubtitle(DateTime start, int examCount) {
    if (examCount > 0) {
      final end = DateTime(start.year, start.month, start.day + 6);
      return '$examCount 场考试 · ${start.month}/${start.day}–${end.month}/${end.day}';
    }
    final today = schoolToday();
    var status = todayStatus();
    // 翻到别的周时，副标题改为提示本周是第几周，和「回到本周」配对。
    if (status.isNotEmpty && week != currentWeek) {
      status = '本周是第 $currentWeek 周';
    }
    const names = ['一', '二', '三', '四', '五', '六', '日'];
    final head = '周${names[today.weekday - 1]} ${today.month}/${today.day}';
    return status.isEmpty ? head : '$head · $status';
  }

  /// 「今天还有 N 节课」等；不在学期内时为空。
  String todayStatus() => todayScheduleStatus(term, DateTime.now());

  /// 标题行里两个胶囊（回到本周、学期）同高同字号，竖直中线对齐「第 N 周」这行字。
  static const titleLine = 26 * 1.2, pillHeight = 30.0;

  /// 只在离开本周时出现；点按区域撑满标题行高。
  /// 放不下完整胶囊（学期名长、屏幕窄）时退成同高的圆形图标钮，再放不下就不显示，
  /// 此时仍可再点一次底栏「课表」回到本周。
  Widget backToWeekPill(TimetableColors tokens) => LayoutBuilder(
    builder: (context, box) {
      const compact = 46.0;
      final full = 58 + 4 * MediaQuery.textScalerOf(context).scale(14);
      if (box.maxWidth < compact) return const SizedBox.shrink();
      final icon = Icon(Icons.replay_rounded, size: 16, color: tokens.tagText);
      return Semantics(
        button: true,
        label: '回到本周',
        excludeSemantics: true,
        child: GestureDetector(
          key: const ValueKey('guga-back-to-week'),
          behavior: HitTestBehavior.opaque,
          onTap: backToCurrentWeek,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: 8,
              vertical: (titleLine - pillHeight) / 2,
            ),
            child: box.maxWidth < full
                ? Container(
                    width: pillHeight,
                    height: pillHeight,
                    decoration: ShapeDecoration(
                      color: tokens.tagBackground,
                      shape: const CircleBorder(),
                    ),
                    child: icon,
                  )
                : Container(
                    height: pillHeight,
                    padding: const EdgeInsets.only(left: 10, right: 12),
                    decoration: ShapeDecoration(
                      color: tokens.tagBackground,
                      shape: const StadiumBorder(),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        icon,
                        const SizedBox(width: 4),
                        Text(
                          '回到本周',
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: tokens.tagText,
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      );
    },
  );

  Widget titleBar(BuildContext context, String subtitle) {
    final tokens = TimetableColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 16, 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => guarded(startDate),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LayoutBuilder(
                    builder: (context, space) => Row(
                      children: [
                        ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: space.maxWidth),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              '第 $week 周',
                              style: TextStyle(
                                color: tokens.textPrimary,
                                fontSize: 26,
                                fontWeight: FontWeight.w800,
                                height: 1.2,
                              ),
                            ),
                          ),
                        ),
                        Flexible(
                          child: AnimatedSwitcher(
                            duration: IosSpring.snappy.settle,
                            transitionBuilder: (child, a) => FadeTransition(
                              opacity: CurvedAnimation(
                                parent: a,
                                curve: const Interval(0, .5),
                              ),
                              child: ScaleTransition(
                                scale: Tween(begin: .85, end: 1.0).animate(
                                  CurvedAnimation(
                                    parent: a,
                                    curve: IosSpring.snappy.curve,
                                  ),
                                ),
                                child: child,
                              ),
                            ),
                            child: week == currentWeek
                                ? const SizedBox.shrink()
                                : backToWeekPill(tokens),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: tokens.contentSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Container(
            height: titleLine,
            alignment: Alignment.center,
            constraints: BoxConstraints(
              // 保留原来的学期按钮位置。窄屏下为周次、导入按钮和两侧边距留宽。
              maxWidth: (MediaQuery.sizeOf(context).width - 36 - 38 - 110)
                  .clamp(80.0, 180.0)
                  .toDouble(),
            ),
            child: TextButton(
              key: const ValueKey('guga-term-chip'),
              onPressed: () => guarded(termMenu),
              style: TextButton.styleFrom(
                backgroundColor: tokens.tagBackground,
                foregroundColor: tokens.tagText,
                minimumSize: const Size(0, pillHeight),
                fixedSize: const Size.fromHeight(pillHeight),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: const EdgeInsets.only(left: 12, right: 8),
                shape: const StadiumBorder(),
                textStyle: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      term.headerTerm,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const Icon(Icons.expand_more_rounded, size: 18),
                ],
              ),
            ),
          ),
          // 导入从底栏挪到这里：和今天页右上角的日历钮同一种白底圆钮。
          Container(
            height: titleLine,
            alignment: Alignment.center,
            padding: const EdgeInsets.only(left: 8),
            child: Material(
              color: IosColors.of(context).cell,
              shape: const CircleBorder(),
              elevation: 2,
              shadowColor: const Color(0x33305298),
              child: InkResponse(
                key: const ValueKey('guga-import'),
                onTap: () => guarded(openImport),
                radius: 20,
                child: Tooltip(
                  message: '导入课表',
                  child: SizedBox.square(
                    dimension: pillHeight,
                    child: Icon(
                      Icons.download_rounded,
                      size: 18,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 课表本体（不含背景）。背景页的实时预览用自己的翻页控制器、不响应点按。
  /// 给了 [rows] 时是外观页颜色行里的小预览：不要标题栏，只截控制器那一周
  /// 课最集中的连续 [rows] 节，节次栏和课程块从那节排起。
  Widget timetable(
    PageController controller, {
    double? opacity,
    double? textOpacity,
    bool preview = false,
    int? rows,
  }) {
    final d = timetableWeekStartForPage(term.start, week - 1),
        blocks = term.blocks;
    final slots = blocks.fold(
      term.starts.length,
      (v, c) => v > c.endSection ? v : c.endSection,
    );
    var shown = blocks, first = 1, count = slots;
    if (rows != null && blocks.isNotEmpty) {
      final shownWeek = controller.initialPage + 1;
      final active = [
        for (final c in blocks)
          if (c.isActiveInWeek(shownWeek)) c,
      ];
      final pool = active.isEmpty ? blocks : active;
      var best = -1;
      for (var s = 1; s <= math.max(1, slots - rows + 1); s++) {
        // 先比整块放得下的课数，再比露出开头的课数，免得最下面的课被截半。
        var n = 0;
        for (final c in pool) {
          if (c.startSection < s || c.startSection >= s + rows) continue;
          n += c.endSection < s + rows ? 100 : 1;
        }
        if (n > best) (best, first) = (n, s);
      }
      count = math.min(rows, slots - first + 1);
      shown = [
        for (final c in blocks)
          if (c.startSection >= first && c.startSection < first + count) c,
      ];
    }
    final exams = rows == null
        ? weekExamEvents(
            term,
            blocks,
            fontScale: value('font', 1),
            onTap: preview ? null : (e) => guarded(() => examEditor(exam: e)),
          )
        : const <TimetableWeekEvent>[];
    final header = titleBar(
      context,
      weekSubtitle(d, exams.where((e) => e.week == week).length),
    );
    final text = scheduleText(term, Theme.of(context).brightness);
    if (blocks.isEmpty && term.courses.isEmpty && exams.isEmpty) {
      return Column(
        children: [
          header,
          TimetableWeekdayHeader(
            d,
            withTimeGutter: true,
            onDayTap: preview ? null : openDay,
            today: schoolToday(),
          ),
          Expanded(
            child: CampusStateCard(
              icon: Icons.calendar_view_week_rounded,
              title: '暂无课表',
              message: '导入或添加课程后，即可按周查看。',
              actions: [
                FilledButton(
                  onPressed: () => guarded(openImport),
                  child: const Text('从学校导入'),
                ),
                OutlinedButton(
                  onPressed: () => guarded(importFile),
                  child: const Text('从文件导入'),
                ),
                TextButton(
                  onPressed: () => guarded(editor),
                  child: const Text('手动添加课程'),
                ),
              ],
            ),
          ),
          if (!preview) const SizedBox(height: GugaDock.height + 24),
        ],
      );
    }
    return TimetableWeekView(
      header: rows == null ? header : const SizedBox.shrink(),
      courses: shown,
      events: exams,
      firstSlot: first,
      weekStart: d,
      academicWeek: week,
      semesterStart: term.start,
      maxWeek: term.weeks,
      slotCount: count,
      controller: controller,
      onWeekSettled: () {
        if (!preview && pages.hasClients) {
          final page = (pages.page ?? 0).round() + 1;
          if (week != page) setState(() => week = page);
        }
      },
      canDragWeek: !preview,
      onDayTap: preview ? null : openDay,
      today: schoolToday(),
      onCourseTap: (c) => guarded(() => detail(c)),
      starts: term.periodsOn(d).starts,
      ends: term.periodsOn(d).ends,
      fontScale: value('font', 1),
      cardOpacity: opacity ?? value('opacity', .55),
      slotHeight: value('height', defaultSlotHeight),
      textColor: text.color,
      textOpacity: textOpacity ?? value('textOpacity', 1),
      tintedText: text.tinted,
      readableText: text.readable,
      uniformInactive: true,
      locationPrefix: '@',
      courseColor: courseColorSetting(term.appearance),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    // 键盘弹起时底栏留在键盘下面不跟着上移，列表底部改为让出键盘高度。
    // AI 页底栏收成小圆 + 一行输入框；打字时底栏让位，输入框由 AI 页贴在键盘上方。
    // 今天页、AI 页之外，底栏上方再托一条「下一节」，列表底部一并让出。
    final standing = tab == 2 && !importTab && ai.standing.value,
        compose = tab == 2 && !importTab && !aiTabs && !standing,
        searchOpen = tab == 2 && importTab && importSearching,
        next = tab == 0 || tab == 2 ? null : nextClassOf(term, DateTime.now()),
        pad = MediaQuery.viewPaddingOf(context).bottom,
        lift = pad + 12,
        dock =
            lift +
            GugaDock.height +
            (next == null
                ? 0
                : GugaDock.accessoryHeight + GugaDock.accessoryGap),
            // 收起时小条挪进底栏中间；列表底部仍按展开时让出，收展时内容不跳。
            collapsed =
            dockCollapsed && tab != 2;

    // 只有当前列表需要让出键盘高度。不要让动画每一帧都重建整个 IndexedStack。
    Widget insetPage(int index, Widget Function(double) page) {
      final inactive = tab != index ? page(dock) : null;
      return Builder(
        builder: (context) =>
            inactive ??
            page(math.max(dock, MediaQuery.viewInsetsOf(context).bottom)),
      );
    }

    final assistant = visited.contains(2) && _assistantRoute == null
        ? AiTheme(
            widget.store,
            child: AssistantPage(
              widget.store,
              key: _assistantKey,
              dock: ai,
              active: tab == 2 && !importTab,
              fieldShown: compose,
              bottomInset: lift + GugaDock.height,
              onOpenExam: (e) => guarded(() => examEditor(exam: e)),
              onOpenSchedule: _showSchedule,
            ),
          )
        : const SizedBox.shrink();

    // 关掉「底部 AI 入口」时第三个标签：学校目录，搜索交给底栏。系统返回先退出搜索。
    final importPage = PopScope(
      canPop: !searchOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) endImportSearch();
      },
      child: ColoredBox(
        color: ios.page,
        child: SafeArea(
          bottom: false,
          child: Stack(
            fit: StackFit.expand,
            children: [
              insetPage(
                2,
                (inset) => SchoolDirectory(
                  widget.store,
                  query: importQuery,
                  bottomInset: inset,
                  onImported: () => select(1),
                  onImportFile: () => guarded(importFile),
                ),
              ),
              // 搜索框弹着键盘时盖一层透明遮罩：点上方只收起键盘，不点到后面的学校。
              if (searchOpen && importFocus.hasFocus)
                Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (_) => importFocus.unfocus(),
                ),
            ],
          ),
        ),
      ),
    );

    // AI 页开侧栏、弹配置时，整页（含底栏）被推开或缩小；其他页面不受影响。
    final aiIos = IosColors.ofTheme(
      aiThemeOf(Theme.of(context), widget.store.book),
    );
    final aiPaper = aiIos.dark ? aiIos.page : Colors.white;
    // AI 主题会改状态栏图标深浅，离开 AI 页时由这里换回 App 的。
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: ios.dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: AiBackdrop(
        dock: ai,
        paper: aiPaper,
        child: Scaffold(
          resizeToAvoidBottomInset: false,
          backgroundColor: ios.page,
          body: LiquidGlassScene(
            background: NotificationListener<ScrollNotification>(
              onNotification: dockScroll,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _TabSwitcher(
                    tab: tab,
                    canvas: [
                      todayPageTone(context, term).color,
                      scheduleCanvas(context, term),
                      importTab ? ios.page : aiPaper,
                      ios.page,
                    ],
                    children: [
                      TodayBackdrop(
                        store: widget.store,
                        term: term,
                        child: SafeArea(
                          bottom: false,
                          child: insetPage(
                            0,
                            (inset) => TodayPage(
                              store: widget.store,
                              day: selectedDay,
                              bottomInset: inset,
                              onImport: () => guarded(openImport),
                              onCourseTap: (c, w) =>
                                  guarded(() => detail(c, shownWeek: w)),
                              onExamTap: (e) =>
                                  guarded(() => examEditor(exam: e)),
                              onAddExam: (d) =>
                                  guarded(() => examEditor(day: d)),
                              onExamHistory: () => guarded(examHistory),
                            ),
                          ),
                        ),
                      ),
                      RepaintBoundary(
                        key: picture,
                        child: ScheduleBackdrop(
                          store: widget.store,
                          term: term,
                          child: SafeArea(child: timetable(pages)),
                        ),
                      ),
                      if (importTab)
                        importVisited ? importPage : const SizedBox.shrink()
                      else
                        assistant,
                      if (visited.contains(3))
                        ColoredBox(
                          color: ios.page,
                          child: SafeArea(
                            bottom: false,
                            child: insetPage(
                              3,
                              (inset) => SettingsTab(
                                store: widget.store,
                                currentWeek: currentWeek,
                                today: todayStatus(),
                                guard: guarded,
                                bottomInset: inset,
                                actions: SettingsActions(
                                  guide: showGuide,
                                  aiSettings: aiBuiltinEnabled
                                      ? _openAiSettings
                                      : null,
                                  openAi: () =>
                                      _pushAssistant(autofocus: false),
                                  manage: manage,
                                  wearables: () => openWearables(
                                    term,
                                    current: true,
                                    shortcut: true,
                                  ),
                                  startDate: startDate,
                                  removed: removed,
                                  toggleReminder: toggle,
                                  toggleCalendar: calendarBusy
                                      ? null
                                      : toggleCalendar,
                                  testReminder: testReminder,
                                  reminderSetup: reminderSetup,
                                  toggleKeepAlive: toggleKeepAlive,
                                  widgets: widgets,
                                  periods: periods,
                                  appearance: appearance,
                                  disconnect: disconnect,
                                  licenses: licenses,
                                ),
                              ),
                            ),
                          ),
                        )
                      else
                        const SizedBox.shrink(),
                      // 导入模式下 AI 页从「＋」推成独立页面；收回时停在这个永不显示的位置，
                      // 会话和草稿不丢，下次推出来还是同一个页面。
                      if (importTab) assistant else const SizedBox.shrink(),
                    ],
                  ),
                ],
              ),
            ),
            overlay: Positioned(
              left: 16,
              right: 16,
              bottom: lift,
              // 输入卡在右侧胶囊的位置展开，两者同步交接，不再各自动画。
              // 底栏始终用 App 主题，不跟 AI 主题变。
              child: ListenableBuilder(
                listenable: ai,
                builder: (context, child) => AnimatedBuilder(
                  animation: ai.expansion,
                  child: child,
                  builder: (_, child) {
                    final t = tab == 2 && !importTab ? ai.expansion.value : 0.0;
                    final fade = AiDock.handoff.transform(t);
                    return IgnorePointer(
                      ignoring:
                          tab == 2 && !importTab && (ai.typing || fade == 1),
                      child: Opacity(
                        opacity: 1 - fade,
                        child: _KeyboardLift(
                          active: searchOpen && importFocus.hasFocus,
                          pad: pad,
                          child: child!,
                        ),
                      ),
                    );
                  },
                ),
                child: ValueListenableBuilder(
                  valueListenable: selectedDay,
                  builder: (_, day, _) => DockSwipe(
                    collapsed: collapsed,
                    enabled: !compose && !standing && !searchOpen,
                    onChanged: foldDock,
                    // 「下一节」交给底栏摆放：展开时托在上方，收起时同一块玻璃连贯地落进底栏中间。
                    child: GugaDock(
                      tab: tab,
                      importEntry: dockEntry == 'import',
                      tabsOnly: standing,
                      onTab: select,
                      action: dockAction(day),
                      field: compose
                          ? ListenableBuilder(
                              listenable: ai,
                              builder: (context, _) => ai.bar(context),
                            )
                          : searchOpen
                          ? SchoolSearchField(importQuery, importFocus)
                          : null,
                      onFieldEnd: searchOpen
                          ? endImportSearch
                          : () => setState(() => aiTabs = true),
                      collapsed: collapsed,
                      onExpand: () => foldDock(false),
                      onFold: foldDock,
                      accessory: next == null
                          ? null
                          : (fold) => NextClassBar(
                              term,
                              next,
                              fold: fold,
                              onTap: () => openDay(schoolToday()),
                            ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 导入标签搜索时，底栏托着搜索框停在键盘上方：弹键盘时紧跟系统高度，
/// 失焦就自己滑下去，不等系统晚到的键盘高度，免得搜索框悬空后再跳回。
/// 只有这一小块读键盘高度，键盘动画时不重建整页。
class _KeyboardLift extends StatelessWidget {
  const _KeyboardLift({
    required this.active,
    required this.pad,
    required this.child,
  });
  final bool active;
  final double pad;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return AnimatedPadding(
      duration: active || MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 250),
      curve: Curves.easeOutCubic,
      padding: EdgeInsets.only(
        bottom: active ? math.max(0.0, keyboard - pad) : 0,
      ),
      child: child,
    );
  }
}

/// 保留 IndexedStack 里的滚动位置、表单和课表截图边界，只在换标签时移动内容。
/// 底栏切换：底色连续、内容交接。旧页 0–110ms 淡出，新页 70–290ms 淡入并上移 6px；
/// 两页底下垫一层纯色，从旧页底色过渡到新页底色，任何一帧都不透出后面的底，不会闪。
/// 不切换时和 IndexedStack 一样，只画当前页，其余页保留状态、停掉动画。
class _TabSwitcher extends StatefulWidget {
  const _TabSwitcher({
    required this.tab,
    required this.canvas,
    required this.children,
  });
  final int tab;

  /// 每个标签页看起来的底色，按下标对应 [children]。
  final List<Color> canvas;
  final List<Widget> children;
  @override
  State<_TabSwitcher> createState() => _TabSwitcherState();
}

class _TabSwitcherState extends State<_TabSwitcher>
    with SingleTickerProviderStateMixin {
  static const _quint = Cubic(.22, 1, .36, 1);
  static const _out = Interval(0, 110 / 290);
  static const _in = Interval(70 / 290, 1, curve: _quint);
  static const _tint = Interval(0, 260 / 290, curve: _quint);

  /// 切换进度 0–1。不用 AnimationController 按真实时间走：新页第一次画出来那一帧
  /// 常卡一两百毫秒（debug 包、首次编译着色器），按真实时间算会把动画直接跳过大半，
  /// 看着像没有动效。这里每帧最多推进 [_maxStep]，卡顿时只是稍慢，每一段都播得到。
  final animation = ValueNotifier(1.0);
  late final Ticker _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick);
  }

  Duration _last = Duration.zero;
  static const _duration = 290000; // 微秒
  static const _maxStep = 33000;

  /// 正在淡出的旧页；没在切换时为空。
  int? previous;

  void _tick(Duration elapsed) {
    final step = math.min((elapsed - _last).inMicroseconds, _maxStep);
    _last = elapsed;
    final t = math.min(1.0, animation.value + step / _duration);
    if (t < 1) {
      animation.value = t;
      return;
    }
    _ticker.stop();
    animation.value = 1;
    setState(() => previous = null);
  }

  @override
  void didUpdateWidget(_TabSwitcher old) {
    super.didUpdateWidget(old);
    if (old.tab == widget.tab) return;
    _ticker.stop();
    if (MediaQuery.disableAnimationsOf(context)) {
      previous = null;
      animation.value = 1;
      return;
    }
    previous = old.tab;
    animation.value = 0;
    _last = Duration.zero;
    _ticker.start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: animation,
    builder: (context, _) {
      final t = animation.value, from = previous, tab = widget.tab;
      // 透明度不落到 0：为 0 时新页不绘制，最重的首次绘制会拖到它刚露出来的那一帧。
      // 1/255 肉眼看不见，让这一帧发生在旧页还完整显示的时候。
      final shown = from == null ? 1.0 : math.max(_in.transform(t), 1 / 255);
      return Stack(
        key: const ValueKey('guga-tab-pages'),
        fit: StackFit.expand,
        children: [
          // 层数固定，切换前后各页在 Stack 里的位置不变，状态不丢。
          from == null
              ? const SizedBox.shrink()
              : ColoredBox(
                  color: Color.lerp(
                    widget.canvas[from],
                    widget.canvas[tab],
                    _tint.transform(t),
                  )!,
                ),
          for (final (i, child) in widget.children.indexed)
            Offstage(
              offstage: i != tab && i != from,
              child: TickerMode(
                enabled: i == tab,
                child: IgnorePointer(
                  ignoring: i != tab,
                  child: Opacity(
                    opacity: i == tab ? shown : 1 - _out.transform(t),
                    child: Transform.translate(
                      offset: Offset(0, i == tab ? 6 * (1 - shown) : 0),
                      child: child,
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}
