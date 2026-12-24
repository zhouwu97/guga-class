import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:timetable/timetable.dart' show CourseColorSlots;
import 'accent.dart';
import 'appearance_page.dart' show wallpaperCoursePalette;
import 'features/workspaces/workspace.dart';
import 'ios.dart' show IosScrollBehavior;
import 'platform/projection.dart' show scheduleDestination;
import 'schedule_page.dart';
import 'startup_page.dart';
import 'theme_reveal.dart';
import 'edition.dart';
import 'error_log.dart';
import 'features/ai/files/image_import.dart';
import 'features/ai/session.dart' show ChatStorage;
import 'updates/app_install.dart' show clearDownloadedUpdates;
import 'updates/checker.dart';
import 'about_page.dart' show showAnnouncement, showAppUpdateSheet;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  ErrorLog.instance.capture();
  unawaited(ErrorLog.instance.open());
  runApp(const GugaApp());
}

class GugaApp extends StatefulWidget {
  const GugaApp({super.key, this.store});
  final WorkspaceStore? store;
  @override
  State<GugaApp> createState() => _GugaAppState();
}

class _GugaAppState extends State<GugaApp> with WidgetsBindingObserver {
  Timer? updateTimer;
  final navigator = GlobalKey<NavigatorState>();
  static const links = OptionalMethodChannel('guga/navigation');
  @override
  void initState() {
    super.initState();
    if (fullEdition && !Platform.isIOS) {
      WidgetsBinding.instance.addObserver(this);
      updateChecker.addListener(promptUpdate);
      unawaited(clearDownloadedUpdates());
      WidgetsBinding.instance.addPostFrameCallback((_) {
        updateTimer = Timer(const Duration(seconds: 5), () {
          if (mounted) unawaited(updateChecker.checkDue().catchError((_) {}));
        });
      });
    }
    if (fullEdition) ImageImport.listen();
    links.setMethodCallHandler((call) async {
      if (call.method == 'timetable' || call.method == 'exams') {
        navigator.currentState?.popUntil((r) => r.isFirst);
        scheduleDestination.value = call.method;
      }
    });
    if (Platform.isAndroid || Platform.isIOS) {
      unawaited(openInitialDestination());
    }
  }

  Future<void> openInitialDestination() async {
    final target = await links.invokeMethod<String>('initialDestination');
    if (mounted && (target == 'timetable' || target == 'exams')) {
      scheduleDestination.value ??= target;
    }
  }

  @override
  void dispose() {
    updateTimer?.cancel();
    if (fullEdition && !Platform.isIOS) {
      WidgetsBinding.instance.removeObserver(this);
      updateChecker.removeListener(promptUpdate);
      updateChecker.setForeground(false);
    }
    store?.removeListener(restyle);
    links.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    unawaited(updateChecker.handleLifecycle(state).catchError((_) {}));
    if (state == AppLifecycleState.resumed) promptUpdate();
  }

  bool prompting = false;

  /// 自动检查发现没看过的新版本时弹一次更新面板。只在停在首页、没有打开
  /// 其他页面或弹层时弹，不打断正在进行的操作；没弹成的下次回到前台再试，
  /// 设置里的红点一直保留到进关于页查看。
  /// 没有新版本要提醒时，再弹一次没看过的维护者公告，一次只弹一条。
  void promptUpdate() {
    if (prompting || !mounted || !updateChecker.foreground) return;
    final announcement = updateChecker.pendingAnnouncement;
    if (!updateChecker.appPromptDue && announcement == null) return;
    final nav = navigator.currentState;
    final context = nav?.overlay?.context;
    if (nav == null || context == null || nav.canPop()) return;
    prompting = true;
    if (updateChecker.appPromptDue) {
      final release = updateChecker.appRelease!;
      unawaited(updateChecker.markAppPrompted().catchError((_) {}));
      showAppUpdateSheet(
        context,
        release,
      ).whenComplete(() => prompting = false);
    } else {
      unawaited(
        updateChecker.markAnnouncementSeen(announcement!.id).catchError((_) {}),
      );
      showAnnouncement(
        context,
        announcement,
      ).whenComplete(() => prompting = false);
    }
  }

  late Future<WorkspaceStore> load = opened();

  /// 读取失败时界面只给出提示，原因记进日志。
  Future<WorkspaceStore> opened() async {
    try {
      return await open();
    } catch (error, stack) {
      ErrorLog.instance.report(
        ErrorKind.app,
        error,
        stack,
        message: '本机课表读取失败',
      );
      rethrow;
    }
  }

  WorkspaceStore? store;

  Future<WorkspaceStore> open() async {
    if (fullEdition && widget.store == null) {
      await ChatStorage.initializeMemoryDefaults(
        await getApplicationSupportDirectory(),
      );
    }
    if (!fullEdition && widget.store == null) {
      await recordInstalledEdition().catchError((_) => "");
    }
    final value = widget.store ?? await WorkspaceStore.open();
    if (!identical(store, value)) {
      store?.removeListener(restyle);
      store = value..addListener(restyle);
      if (mounted) setState(() {});
    }
    return value;
  }

  void restyle() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final accent = GugaAccent.parse(store?.book.accent);
    return MaterialApp(
      navigatorKey: navigator,
      title: '咕嘎课程表',
      debugShowCheckedModeBanner: false,
      scrollBehavior: const IosScrollBehavior(),
      locale: const Locale('zh', 'CN'),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('zh', 'CN')],
      theme: accent.theme(
        Brightness.light,
        coursePalette: wallpaperCoursePalette(
          store?.book.active,
          Brightness.light,
        ),
      ),
      darkTheme: accent.theme(Brightness.dark),
      // 深浅色由 ThemeReveal 的揭开动画负责过渡；ThemeData 自己再插值 200ms
      // 会让整棵树逐帧重建，揭开的圆里还会看到半新半旧的颜色。
      themeAnimationDuration: Duration.zero,
      themeMode: switch (store?.book.theme) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      },
      // 课程详情等弹层在 Navigator 之上，颜色槽位要包在整个 App 外层。
      // 深浅色切换的揭开动画也盖在弹层之上。
      builder: (context, child) => ThemeReveal(
        child: CourseColorSlots(
          slots: store?.book.active.colors ?? const {},
          child: child!,
        ),
      ),
      home: FutureBuilder<WorkspaceStore>(
        future: load,
        builder: (context, snapshot) {
          if (snapshot.hasData) {
            return StartupGate(
              enabled:
                  startupFullEdition &&
                  snapshot.requireData.book.startupAnimation,
              builder: (context) => SchedulePage(snapshot.requireData),
            );
          }
          // 读本机课表的这一会儿停在和系统启动页一样的画面上（头像在正中），
          // 不另起一个转圈，开屏动画再从这里接着播。
          if (!snapshot.hasError) {
            return const StartupPage(animation: kAlwaysDismissedAnimation);
          }
          return Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('本机课表读取失败，原文件已保留'),
                  TextButton(
                    onPressed: () =>
                        setState(() => load = WorkspaceStore.open()),
                    child: const Text('重试'),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
