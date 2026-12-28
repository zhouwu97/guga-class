import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/accent.dart';
import 'package:guga_schedule/ios.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/assistant.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/user_skills.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import '../tool/lang_capture.dart' show loadFonts, savePreview;

const _shots = bool.fromEnvironment('M5A2_SHOTS');
const _out = 'build/m5a2-shots';

class _Picker extends FilePicker {
  PlatformFile? file;
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    expect(allowedExtensions, ['md', 'txt']);
    return file == null ? null : FilePickerResult([file!]);
  }
}

class _History extends ChatStorage {
  final sessions = <ChatSession>[];
  @override
  Future<List<ChatSession>> list(String? term) async => sessions;
  @override
  Future<Data> prefs() async => {'memory_enabled': false, 'pet': 'off'};
  @override
  Future<void> savePrefs(Data value) async {}
  @override
  Future<void> save(ChatSession s, {bool delete = false}) async {}
}

/// 读写在真实区域执行并计数。写入队列是全局的，留在组件测试时钟里的未完成写入
/// 会让后面的用例一直排队。
class _Store extends UserSkillStore {
  _Store({super.root});
  int busy = 0;

  Future<T> _run<T>(Future<T> Function() action) {
    final done = Completer<T>();
    busy++;
    Zone.root.run(() async {
      try {
        final value = await action();
        busy--;
        done.complete(value);
      } catch (e, stack) {
        busy--;
        done.completeError(e, stack);
      }
    });
    return done.future;
  }

  @override
  Future<List<UserSkill>> list() => _run(super.list);
  @override
  Future<UserSkill> create({
    required String name,
    required String description,
    required String body,
    required UserSkillSource source,
    bool enabled = true,
    bool auto = false,
  }) => _run(
    () => super.create(
      name: name,
      description: description,
      body: body,
      source: source,
      enabled: enabled,
      auto: auto,
    ),
  );
  @override
  Future<UserSkill> update(
    String id, {
    String? name,
    String? description,
    String? body,
    bool? enabled,
    bool? auto,
  }) => _run(
    () => super.update(
      id,
      name: name,
      description: description,
      body: body,
      enabled: enabled,
      auto: auto,
    ),
  );
  @override
  Future<void> delete(String id) => _run(() => super.delete(id));
}

class _Flow {
  _Flow(this.t) {
    addTearDown(t.view.reset);
    addTearDown(workspace.dispose);
    addTearDown(() => root.deleteSync(recursive: true));
  }

  final WidgetTester t;
  final root = Directory('build').createTempSync('skill-pages-');
  late final store = _Store(root: root);
  final workspace = WorkspaceStore(File('unused'))..book = Workbook.initial();
  final history = _History();
  final boundary = GlobalKey();

  Future<UserSkill> create(
    String name, {
    String description = '整理课堂要点',
    String body = '按主题列出要点。',
    bool auto = false,
    bool enabled = true,
    UserSkillSource source = UserSkillSource.user,
  }) async => (await t.runAsync(
    () => store.create(
      name: name,
      description: description,
      body: body,
      source: source,
      auto: auto,
      enabled: enabled,
    ),
  ))!;

  Future<void> mount({
    bool inject = true,
    Brightness brightness = Brightness.light,
    double width = 390,
    double scale = 1,
  }) async {
    FlutterSecureStorage.setMockInitialValues({});
    t.view.physicalSize = Size(width, 844);
    t.view.devicePixelRatio = 1;
    await t.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: GugaAccent.blue.theme(brightness),
          builder: (c, child) => MediaQuery(
            data: MediaQuery.of(
              c,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: AssistantPage(
            workspace,
            storage: history,
            userSkillStore: inject ? store : null,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> flush() async {
    // 至少推进 12 帧，再等到读写真正结束。慢机器上写盘可能远超几十毫秒。
    final clock = Stopwatch()..start();
    for (
      var i = 0;
      i < 12 ||
          clock.elapsed < const Duration(seconds: 20) &&
              (store.busy > 0 ||
                  find
                      .byType(CupertinoActivityIndicator)
                      .evaluate()
                      .isNotEmpty);
      i++
    ) {
      await t.pump(const Duration(milliseconds: 100));
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 3)),
      );
    }
    expect(store.busy, 0);
    await t.pumpAndSettle();
  }

  Future<void> tap(Finder finder) async {
    if (finder.hitTestable().evaluate().isEmpty) await t.ensureVisible(finder);
    await t.pumpAndSettle();
    await t.tap(finder);
    await flush();
  }

  Future<void> open() async {
    await tap(find.byTooltip('更多'));
    expect(find.text('8 个'), findsOneWidget);
    await tap(find.text('技能'));
  }

  Future<void> back() => tap(find.byTooltip('返回'));

  Future<void> capture(String name, Brightness brightness) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    // 同 release_screens，离屏引擎的系统字体没有中文字形回退。
    for (final paragraph in t.allRenderObjects.whereType<RenderParagraph>()) {
      final span = paragraph.text;
      if (span is TextSpan &&
          span.text != null &&
          span.children == null &&
          span.style?.fontFamily != 'MaterialIcons' &&
          span.style?.fontFamily != 'CupertinoIcons') {
        paragraph.text = TextSpan(
          text: span.text,
          style: (span.style ?? const TextStyle()).copyWith(
            fontFamily: 'PreviewCJK',
            fontFamilyFallback: const ['PreviewSymbols'],
          ),
        );
      }
    }
    await savePreview(t, boundary, File('$_out/$name-${brightness.name}.png'));
  }

  Future<List<UserSkill>> list() async {
    // 写入可能还要在组件测试的时钟中完成，等待磁盘时也要推进它。
    List<UserSkill>? result;
    unawaited(store.list().then((items) => result = items));
    for (var i = 0; result == null && i < 100; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await t.pump();
    }
    expect(result, isNotNull);
    return result!;
  }

  Future<void> fill(String name, String description, String body) async {
    for (final (key, value) in [
      ('name', name),
      ('description', description),
      ('body', body),
    ]) {
      await t.enterText(find.byKey(ValueKey('skill-$key')), value);
      await t.pumpAndSettle();
    }
  }

  Future<void> records() async {
    await tap(find.byKey(const ValueKey('guga-ai-sidebar')));
    await tap(find.text('复习笔记'));
  }

  Future<void> seedHistory() async {
    final named = await create('课堂提纲');
    final auto = await create('复习卡片', auto: true);
    final session = ChatSession(workspace.book.active.id)..title = '复习笔记';
    session.record('user', '归纳光的折射规律')
      ..['originalInput'] = '/课堂提纲 归纳光的折射规律'
      ..['userSkills'] = [named.reference];
    session.record('assistant', '光从空气斜射入水中，折射角小于入射角。')['skill'] = 'free';
    session.record('user', '给我一道自测题')
      ..['userSkills'] = [auto.reference]
      ..['userSkillsAuto'] = true;
    session.record('assistant', '如果光从水中斜射入空气，折射角会怎样变化？')
      ..['skill'] = 'free'
      ..['toolSteps'] = [
        {'at': 0, 'label': '查阅技能'},
      ];
    session.record('user', '折射角会变大。');
    session.record('assistant', '答对了。')['skill'] = 'free';
    history.sessions.add(session);
    await t.runAsync(() => store.update(named.id, name: '新名称'));
    await t.runAsync(() => store.delete(auto.id));
  }
}

void main() {
  if (!aiBuiltinEnabled) {
    testWidgets('A2 商店版菜单无技能入口，旧消息不显示技能快照', (t) async {
      final f = _Flow(t);
      final session = ChatSession(f.workspace.book.active.id)..title = '复习笔记';
      session.record('user', '问题')['userSkills'] = [
        {'name': '提纲', 'id': 'u_12345678', 'revision': 1},
      ];
      session.record('assistant', '回答')['tools'] = ['本机计算'];
      f.history.sessions.add(session);
      await f.mount();
      await f.records();
      await f.tap(find.byTooltip('查看过程'));
      await f.tap(find.textContaining('详细信息 ›'));
      expect(find.textContaining('已用技能'), findsNothing);
      expect(find.textContaining('自动选用'), findsNothing);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await f.tap(find.byTooltip('更多'));
      expect(find.text('技能'), findsNothing);
      expect(find.text('我的技能'), findsNothing);
    });
    return;
  }

  testWidgets('A2 注入会话但未指定技能存储时只有内置技能', (t) async {
    final f = _Flow(t);
    await f.mount(inject: false);
    await f.open();
    expect(find.text('我的技能'), findsNothing);
    expect(find.text('添加技能'), findsNothing);
  });

  testWidgets('A2 同一注入存储、菜单只计内置、搜索和四种筛选', (t) async {
    final f = _Flow(t);
    await f.create('提纲', description: '复习重点');
    await f.create('单词卡', enabled: false);
    await f.mount();
    await f.open();
    final usage = find.text('在对话里输入「/名称 问题」使用。');
    expect(find.text('我的技能'), findsOneWidget);
    expect(usage, findsOneWidget);
    expect(find.text('提纲'), findsOneWidget);
    expect(find.text('添加技能'), findsOneWidget);
    await t.enterText(find.byType(CupertinoSearchTextField), '复习重点');
    await t.pumpAndSettle();
    expect(find.text('提纲'), findsOneWidget);
    expect(find.text('单词卡'), findsNothing);
    expect(usage, findsNothing);
    expect(find.textContaining('写下常用的做法'), findsNothing);
    await t.enterText(find.byType(CupertinoSearchTextField), '');
    await t.pumpAndSettle();
    for (final filter in ['readOnly', 'confirm', 'off', 'all']) {
      await f.tap(find.byKey(ValueKey('skill-filter-$filter')));
      expect(usage, filter == 'all' ? findsOneWidget : findsNothing);
      expect(find.textContaining('写下常用的做法'), findsNothing);
      expect(find.text('提纲'), filter == 'all' ? findsOneWidget : findsNothing);
      expect(
        find.text('单词卡'),
        ['off', 'all'].contains(filter) ? findsOneWidget : findsNothing,
      );
    }
  });

  testWidgets('A2 损坏时只显示读取失败与重试，恢复后允许新增', (t) async {
    final f = _Flow(t);
    final file = File('${f.root.path}/user_skills.json')
      ..writeAsStringSync('{');
    await f.mount();
    await f.open();
    expect(find.text('自定义技能读取失败'), findsOneWidget);
    expect(find.text('添加技能'), findsNothing);
    final emptyHint = find.text('写下常用的做法，对话时用「/名称」调用。');
    expect(emptyHint, findsNothing);
    expect(file.readAsStringSync(), '{');
    file.writeAsStringSync('[]');
    await f.tap(find.text('重试'));
    expect(emptyHint, findsOneWidget);
    expect(find.text('添加技能'), findsOneWidget);
    expect(find.text('自定义技能读取失败'), findsNothing);
  });
  for (final paste in [false, true]) {
    testWidgets('A2 ${paste ? '粘贴页' : '编辑页'}输入、占位与错误左边界一致', (t) async {
      final f = _Flow(t);
      await f.mount();
      await f.open();
      await f.tap(find.text('添加技能'));
      await f.tap(find.text(paste ? '粘贴导入' : '新建'));
      final fields = paste
          ? [('paste', '在这里粘贴', '格式不支持')]
          : [
              ('name', '例如，课堂提纲', '技能名称限'),
              ('description', '简短说明什么时候用它', '技能说明限'),
              ('body', '写下希望咕嘎遵循的步骤和回答格式', '技能正文不能为空'),
            ];
      Finder field(String id) => find.byKey(ValueKey('skill-$id'));
      final left = t.getTopLeft(field(fields.first.$1)).dx;
      for (final (_, hint, _) in fields) {
        expect(t.getTopLeft(find.text(hint)).dx, left);
      }
      if (paste) {
        await t.enterText(field('paste'), '---\nname: 未结束');
        await t.pump();
      }
      await f.tap(find.text(paste ? '继续' : '保存'));
      for (final (id, _, error) in fields) {
        expect(t.getTopLeft(find.textContaining(error)).dx, left);
        await t.enterText(field(id), '示例');
        await t.pumpAndSettle();
        final render = t
            .state<EditableTextState>(
              find.descendant(
                of: field(id),
                matching: find.byType(EditableText),
              ),
            )
            .renderEditable;
        final caret = render.getLocalRectForCaret(
          const TextPosition(offset: 0),
        );
        expect(render.localToGlobal(caret.topLeft).dx, closeTo(left, 1));
      }
    });
  }

  testWidgets('A2 新建与逐项校验，剩余字数及正文 KB 随输入变化', (t) async {
    final f = _Flow(t);
    await f.mount();
    await f.open();
    await f.tap(find.text('添加技能'));
    await f.tap(find.text('新建'));
    expect(find.text('新建技能'), findsOneWidget);
    expect(find.text('剩余 32 字'), findsOneWidget);
    expect(find.text('剩余 200 字'), findsOneWidget);
    await f.tap(find.text('保存'));
    expect(find.textContaining('技能名称限'), findsOneWidget);
    expect(find.textContaining('技能说明限'), findsOneWidget);
    expect(find.textContaining('技能正文不能为空'), findsOneWidget);
    await f.fill('查询日程', '按主题整理', '字' * 4097);
    expect(find.text('技能名称已存在').hitTestable(), findsNothing);
    await f.tap(find.text('保存'));
    expect(find.text('技能名称已存在').hitTestable(), findsOneWidget);
    expect(find.textContaining('最多 12 KB'), findsOneWidget);
    await f.fill('提纲', '按主题整理', 'a' * 1024);
    expect(find.text('剩余 30 字'), findsOneWidget);
    expect(find.textContaining('1.00 KB'), findsOneWidget);
    await f.tap(find.text('保存'));
    expect(find.text('提纲'), findsOneWidget);
    final s = (await f.list()).single;
    expect(s.source, UserSkillSource.user);
    expect(s.auto, isFalse);
  });

  testWidgets('A2 名称首尾空白在新建、查重和编辑时去除，中间空白仍报错', (t) async {
    final f = _Flow(t);
    await f.mount();
    await f.open();
    await f.tap(find.text('添加技能'));
    await f.tap(find.text('新建'));
    const description = '  按主题整理  ';
    const body = '\n  先给出摘要。  \n';
    final name = find.byKey(const ValueKey('skill-name'));
    await f.fill(' 课 堂 ', description, body);
    await f.tap(find.text('保存'));
    expect(find.textContaining('技能名称限'), findsOneWidget);
    await t.enterText(name, '　查询日程 ');
    await f.tap(find.text('保存'));
    expect(find.text('技能名称已存在'), findsOneWidget);
    await t.enterText(name, ' 课堂　');
    await t.pump();
    expect(find.text('剩余 30 字'), findsOneWidget);
    await f.tap(find.text('保存'));
    await f.tap(find.text('课堂'));
    await f.tap(find.text('编辑'));
    await t.enterText(name, ' 提纲 ');
    await f.tap(find.text('保存'));
    expect(find.text('提纲'), findsOneWidget);
    final item = (await f.list()).single;
    expect(item.name, '提纲');
    expect(item.description, description);
    expect(item.body, body);
  });

  testWidgets('A2 添加弹层取消，空白返回，未保存可继续编辑或放弃', (t) async {
    final f = _Flow(t);
    await f.mount();
    await f.open();
    await f.tap(find.text('添加技能'));
    await f.tap(find.text('取消'));
    await f.tap(find.text('添加技能'));
    await f.tap(find.text('新建'));
    await f.back();
    expect(find.text('添加技能'), findsOneWidget);
    await f.tap(find.text('添加技能'));
    await f.tap(find.text('新建'));
    await t.enterText(find.byKey(const ValueKey('skill-name')), '未完成');
    await t.pump();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await f.tap(find.text('继续编辑'));
    expect(find.text('未完成'), findsOneWidget);
    await f.back();
    await f.tap(find.text('放弃更改'));
    expect(await f.list(), isEmpty);
  });

  testWidgets('A2 详情与列表同步启停、自动开关、编辑、取消删除与确认删除', (t) async {
    final f = _Flow(t);
    final item = await f.create('提纲');
    await f.mount();
    await f.open();
    await f.tap(find.byKey(ValueKey('skill-switch-${item.id}')));
    expect((await f.list()).single.enabled, isFalse);
    await f.tap(find.text('提纲'));
    expect(find.text('自写'), findsOneWidget);
    expect(find.textContaining('更新时间'), findsOneWidget);
    expect(find.text(item.body), findsOneWidget);
    expect(find.text('自动选用会占用上下文，咕嘎选用时可能多等一次回复。'), findsOneWidget);
    expect(find.text('技能只提供做法，不会增加权限。使用时正文会发送给当前模型接口。'), findsOneWidget);
    await f.tap(find.byKey(const ValueKey('skill-enabled')));
    // 开关在上一次写入期间不接受下一次操作，逐次核对落盘结果。
    expect((await f.list()).single.enabled, isTrue);
    await f.tap(find.byKey(const ValueKey('skill-auto')));
    expect((await f.list()).single.auto, isTrue);
    await f.tap(find.text('编辑'));
    await f.fill('重点', '重点词', '列出三个重点。');
    await f.tap(find.text('保存'));
    expect(find.text('重点'), findsOneWidget);
    final updated = (await f.list()).single;
    expect(
      [updated.id, updated.enabled, updated.auto, updated.revision],
      [item.id, true, true, 2],
    );
    await f.back();
    expect(find.text('重点'), findsOneWidget);
    await f.tap(find.text('重点'));
    await f.tap(find.text('删除技能'));
    await f.tap(find.text('取消'));
    expect(await f.list(), hasLength(1));
    await f.tap(find.text('删除技能'));
    await f.tap(find.text('删除'));
    expect(await f.list(), isEmpty);
    expect(find.text('添加技能'), findsOneWidget);
  });

  testWidgets('A2 删除退出中间帧保留最新详情，结束后列表移除该项', (t) async {
    final f = _Flow(t);
    await f.create('课堂提纲');
    await f.mount();
    await f.open();
    await f.tap(find.text('课堂提纲'));
    await f.tap(find.text('编辑'));
    await f.fill('课程笔记', '复习重点', '列出三个重点。');
    await f.tap(find.text('保存'));
    final title = find.text('技能详情');
    final animation = ModalRoute.of(t.element(title))!.animation!;
    await f.tap(find.text('删除技能'));
    await t.tap(find.text('删除'));
    // 等落盘和弹窗返回，按详情路由的动画进度取帧。
    for (
      var i = 0;
      (i < 100 || f.store.busy > 0) &&
          animation.status != AnimationStatus.reverse;
      i++
    ) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await t.pump(const Duration(milliseconds: 10));
    }
    await t.pump(const Duration(milliseconds: 100));
    expect(animation.value, allOf(greaterThan(0), lessThan(1)));
    expect(title, findsOneWidget);
    expect(find.text('课程笔记'), findsOneWidget);
    expect(find.text('列出三个重点。'), findsOneWidget);
    await t.pumpAndSettle();
    expect(title, findsNothing);
    expect(find.text('课程笔记'), findsNothing);
    expect(find.text('添加技能'), findsOneWidget);
    expect(await f.list(), isEmpty);
  });

  testWidgets('A2 第九个自动选用被拒绝且开关不变', (t) async {
    final f = _Flow(t);
    await f.create('第九项');
    for (var i = 0; i < 8; i++) {
      await f.create('技能$i', auto: true);
    }
    await f.mount();
    await f.open();
    await f.tap(find.text('第九项'));
    await t.tap(find.byKey(const ValueKey('skill-auto')));
    for (
      var i = 0;
      (i < 35 || f.store.busy > 0) && find.byType(SnackBar).evaluate().isEmpty;
      i++
    ) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await t.pump(const Duration(milliseconds: 30));
    }
    expect(find.text('允许自动选用的技能最多 8 个'), findsOneWidget);
    await t.pumpAndSettle();
    expect(
      t.widget<IosSwitch>(find.byKey(const ValueKey('skill-auto'))).value,
      isFalse,
    );
    expect((await f.list()).first.auto, isFalse);
  });

  testWidgets('A2 在对话中使用只填入斜杠命令和空格，不发送', (t) async {
    final f = _Flow(t);
    await f.create('提纲');
    await f.mount();
    await f.open();
    await f.tap(find.text('提纲'));
    await f.tap(find.text('在对话中使用'));
    final input = t.widget<TextField>(find.byType(TextField).first).controller!;
    expect(input.text, '/提纲 ');
    expect(input.selection.baseOffset, input.text.length);
    expect(f.history.sessions, isEmpty);
  });

  testWidgets('A2 文件导入取消、后缀、实际字节上限和 UTF-8，预览未保存须确认', (t) async {
    final f = _Flow(t);
    await f.mount();
    await f.open();
    final picker = _Picker();
    FilePicker.platform = picker;
    Future<void> choose() async {
      await f.tap(find.text('添加技能'));
      await f.tap(find.text('从文件导入'));
    }

    await choose();
    expect(find.byType(SnackBar), findsNothing);
    final file = File('${f.root.path}/SKILL.md');
    picker.file = PlatformFile(name: 'note.zip', path: file.path, size: 1);
    await choose();
    expect(find.textContaining('仅支持'), findsOneWidget);
    picker.file = PlatformFile(name: 'SKILL.md', path: file.path, size: 1);
    file.writeAsStringSync('a' * 65537);
    await choose();
    expect(find.textContaining('64 KB'), findsOneWidget);
    file.writeAsBytesSync([0xff, 0x81]);
    await choose();
    expect(find.textContaining('UTF-8'), findsOneWidget);
    // 恰好到上限时，即便选择器报大也允许预览。
    picker.file = PlatformFile(name: 'SKILL.txt', path: file.path, size: 99999);
    const source = '---\nname: 文件提纲\ndescription: 复习\n---\n给出主题';
    file.writeAsStringSync(source);
    final padding = 65536 - file.lengthSync() - 2;
    file.writeAsStringSync(
      source.replaceFirst('name:', '#${'a' * padding}\nname:'),
    );
    expect(file.lengthSync(), 65536);
    await choose();
    expect(find.text('导入技能'), findsOneWidget);
    expect(find.text('文件提纲'), findsOneWidget);
    expect(await f.list(), isEmpty);
    await f.back();
    await f.tap(find.text('继续编辑'));
    await f.tap(find.text('保存'));
    expect((await f.list()).single.source, UserSkillSource.external);
  });

  testWidgets('A2 粘贴多行、空白禁用、请核对提示，编辑后保留导入来源', (t) async {
    final f = _Flow(t);
    await f.mount();
    await f.open();
    await f.tap(find.text('添加技能'));
    await f.tap(find.text('粘贴导入'));
    final paste = find.byKey(const ValueKey('skill-paste'));
    await t.enterText(paste, '   ');
    await t.pump();
    expect(
      t
          .widget<IosTextButton>(find.widgetWithText(IosTextButton, '继续'))
          .onPressed,
      isNull,
    );
    await t.enterText(
      paste,
      '---\nname: "　笔记摘要  "\ndescription: " 提取课堂要点 "\nallowed-tools: [Bash]\n---\n阅读 references/notes.md。\n参考 https://example.org',
    );
    await t.pump();
    await f.tap(find.text('继续'));
    expect(find.text('请核对'), findsOneWidget);
    expect(find.textContaining('已忽略 allowed-tools'), findsOneWidget);
    expect(find.textContaining('附属文件不会导入'), findsOneWidget);
    expect(find.textContaining('含网址'), findsOneWidget);
    expect(find.textContaining('已通过'), findsNothing);
    expect(find.textContaining('安全'), findsNothing);
    expect(find.textContaining('仅使用你信任的来源。'), findsOneWidget);
    await f.tap(find.text('保存'));
    expect(find.text('笔记摘要'), findsOneWidget);
    expect((await f.list()).single.description, ' 提取课堂要点 ');
    await f.tap(find.text('笔记摘要'));
    await f.tap(find.text('编辑'));
    await f.fill('笔记摘要', '提取课堂要点', '归纳要点');
    await f.tap(find.text('保存'));
    expect((await f.list()).single.external, isTrue);
  });

  testWidgets('A2 旧消息按快照显示点名与自动选用，未使用的回答不显示', (t) async {
    final f = _Flow(t);
    await f.seedHistory();
    await f.mount();
    await f.records();
    expect(find.text('已完成'), findsOneWidget);
    await f.tap(find.text('已完成'));
    expect(find.text('已选择：课堂提纲'), findsOneWidget);
    expect(find.text('技能 · 自由对话'), findsNothing);
    expect(find.textContaining('新名称'), findsNothing);
    await f.tap(find.byTooltip('查看过程'));
    await f.tap(find.textContaining('详细信息 ›'));
    expect(find.text('已加载：复习卡片'), findsOneWidget);
    expect(find.text('技能 · 自由对话'), findsNothing);
    expect(find.textContaining('已选择：复习卡片'), findsNothing);
  });

  testWidgets('A2 旧消息保留并用的专用技能，无自定义时仍显示自由对话', (t) async {
    final f = _Flow(t);
    await f.seedHistory();
    final messages = f.history.sessions.single.messages;
    messages[1]['skill'] = 'agenda';
    messages[2].remove('userSkills');
    messages[2].remove('userSkillsAuto');
    messages[3]['tools'] = ['本机计算'];
    await f.mount();
    await f.records();
    await f.tap(find.text('已完成'));
    expect(find.text('技能 · 查询日程'), findsOneWidget);
    expect(find.text('已选择：课堂提纲'), findsOneWidget);
    await f.tap(find.byTooltip('查看过程'));
    await f.tap(find.textContaining('详细信息 ›'));
    expect(find.text('技能 · 自由对话'), findsOneWidget);
    expect(find.textContaining('已加载：'), findsNothing);
  });

  testWidgets('A2 旧版无命令、无自动标志的技能快照仍显示自动选用', (t) async {
    final f = _Flow(t);
    await f.seedHistory();
    f.history.sessions.single.messages[2].remove('userSkillsAuto');
    await f.mount();
    await f.records();
    await f.tap(find.byTooltip('查看过程'));
    await f.tap(find.textContaining('详细信息 ›'));
    expect(find.text('已加载：复习卡片'), findsOneWidget);
    expect(find.text('技能 · 自由对话'), findsNothing);
    expect(find.text('已选择：复习卡片'), findsNothing);
  });

  for (final brightness in Brightness.values) {
    for (final width in [320.0, 390.0]) {
      for (final scale in [1.0, 1.6]) {
        testWidgets(
          'A2 外观 ${brightness.name} ${width.toInt()} × $scale 长名称、正文、键盘与返回',
          (t) async {
            final f = _Flow(t);
            final name = '课堂提纲' * 8;
            final body = '第一行\n${'我会举例说明。\n' * 440}';
            await f.create(name, description: '整理重点' * 50, body: body);
            await f.mount(brightness: brightness, width: width, scale: scale);
            await f.open();
            await f.tap(find.text(name));
            final label = find.text('更新时间');
            final stamp = find.textContaining(
              RegExp(r'^\d{4}-\d\d-\d\d \d\d:\d\d$'),
            );
            final source = find.text('自写');
            expect(t.getRect(stamp).left, greaterThan(t.getRect(label).right));
            expect(t.getRect(stamp).right, closeTo(t.getRect(source).right, 1));
            expect(t.widget<Text>(stamp).style, t.widget<Text>(source).style);
            expect(
              t.renderObject<RenderParagraph>(stamp).didExceedMaxLines,
              isFalse,
            );
            if (scale > 1) {
              expect(
                t.getSize(stamp).height,
                greaterThan(t.getSize(source).height),
              );
            }
            await t.fling(
              find.byType(ListView).first,
              const Offset(0, -500),
              1500,
            );
            await t.pumpAndSettle();
            await f.tap(find.text('编辑'));
            final field = find.byKey(const ValueKey('skill-body'));
            await t.enterText(field, '$body最后一行');
            await t.pumpAndSettle();
            t.view.viewInsets = const FakeViewPadding(bottom: 310);
            await t.pumpAndSettle();
            final state = t.state<EditableTextState>(
              find.descendant(of: field, matching: find.byType(EditableText)),
            );
            final render = state.renderEditable;
            final rect = render.getLocalRectForCaret(
              state.widget.controller.selection.extent,
            );
            final caret = render.localToGlobal(rect.bottomRight).dy;
            expect(caret, inInclusiveRange(56, 534));
            expect(find.text('保存').hitTestable(), findsOneWidget);
            expect(
              t.widget<TextField>(field).style?.fontFamily,
              isNot('monospace'),
            );
            t.view.resetViewInsets();
            await t.pumpAndSettle();
            await f.back();
            await f.tap(find.text('放弃更改'));
            await f.back();
            expect(find.text('我的技能'), findsOneWidget);
            expect(t.takeException(), isNull);
          },
        );
      }
    }
  }

  // flutter test --dart-define=GUGA_EDITION=full --dart-define=M5A2_SHOTS=true test/ai_user_skill_pages_test.dart --name 离屏
  if (_shots) {
    setUpAll(() async {
      await Directory(_out).create(recursive: true);
      await loadFonts();
      final data = ByteData.sublistView(
        await File(
          const String.fromEnvironment(
            'CJK_FONT',
            defaultValue: 'C:/Windows/Fonts/msyh.ttc',
          ),
        ).readAsBytes(),
      );
      for (final family in [
        'Roboto',
        '.SF Pro Text',
        '.SF Pro Display',
        'CupertinoSystemText',
        'CupertinoSystemDisplay',
      ]) {
        await (FontLoader(family)..addFont(Future.value(data))).load();
      }
    });
    for (final mode in Brightness.values) {
      testWidgets('A2 离屏技能管理 ${mode.name}', (t) async {
        final f = _Flow(t);
        await f.mount(brightness: mode);
        await f.open();
        await f.capture('skills-empty', mode);
        await f.tap(find.text('添加技能'));
        await f.capture('add', mode);
        await f.tap(find.text('新建'));
        await f.capture('new', mode);
        await t.enterText(find.byKey(const ValueKey('skill-name')), '课堂 提纲');
        await t.pumpAndSettle();
        await f.tap(find.text('保存'));
        await f.capture('errors', mode);
        await f.back();
        await f.tap(find.text('放弃更改'));
        await f.tap(find.text('添加技能'));
        await f.tap(find.text('粘贴导入'));
        await t.enterText(
          find.byKey(const ValueKey('skill-paste')),
          '---\nname: 课堂提纲\ndescription: 把课堂笔记整理成复习提纲\nallowed-tools: [Read]\n---\n先提取本节课的三个重点，再分别给出一个例子。\n\n参考 references/notes.md 的格式，在末尾列出两道自测题。',
        );
        await t.pumpAndSettle();
        await f.capture('paste', mode);
        await f.tap(find.text('继续'));
        await f.capture('review', mode);
        await f.tap(find.text('保存'));
        await f.back();
        await f.create('错题复盘', description: '从错题中找出容易混淆的概念');
        await f.create('英文润色', description: '保留原意并解释修改原因', enabled: false);
        await f.open();
        await f.capture('skills-three', mode);
        await f.tap(find.text('课堂提纲'));
        await f.capture('detail', mode);
      });
      testWidgets('A2 离屏过程记录 ${mode.name}', (t) async {
        final f = _Flow(t);
        await f.seedHistory();
        await f.mount(brightness: mode);
        await f.records();
        await f.tap(find.text('已完成'));
        await f.capture('named', mode);
        await f.tap(find.byTooltip('查看过程'));
        await f.tap(find.textContaining('详细信息 ›'));
        await f.capture('automatic', mode);
      });
    }
  }
}
