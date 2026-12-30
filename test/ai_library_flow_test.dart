import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/assistant.dart';
import 'package:guga_schedule/features/ai/files/document.dart';
import 'package:guga_schedule/features/ai/files/library_page.dart';
import 'package:guga_schedule/features/ai/files/library_store.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/model_adapter.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/user_skills.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';
import 'package:guga_schedule/ui.dart';

import '../tool/lang_capture.dart' show loadFonts, savePreview;
import 'ai_loopback.dart';

const _origin = 'https://model.invalid';
const _shots = bool.fromEnvironment('LIBRARY_SHOTS');
const _out = 'build/library-shots';

SelectedDocument _doc(String text, [String extension = 'md']) =>
    SelectedDocument.parse(extension, Uint8List.fromList(utf8.encode(text)));

final _pages = SelectedDocument.restore({
  'unit': '页',
  'parts': [
    [1, '第一章 半导体基础\nPN 结的单向导电性。'],
    [2, '第二章 放大电路\n共射放大电路的静态工作点。'],
    [3, '正弦波振荡电路\n起振条件是 |AF| 大于 1，稳定后 |AF| 等于 1，相位条件为 2nπ。'],
  ],
});

class _LocalHttp extends LoopbackHttp {
  _LocalHttp(this.model);
  final ModelLoopback model;
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _LocalClient(super.createHttpClient(context), model);
}

class _LocalClient extends Fake implements HttpClient {
  _LocalClient(this.inner, this.model);
  final HttpClient inner;
  final ModelLoopback model;
  @override
  Duration? connectionTimeout;
  @override
  Future<HttpClientRequest> postUrl(Uri url) {
    final path = model.responses ? 'responses' : 'chat/completions';
    expectSync(url.path, '/v1/$path');
    return inner.postUrl(Uri.parse('${model.endpoint.url}/$path'));
  }

  @override
  void close({bool force = false}) => inner.close(force: force);
}

class _Picker extends FilePicker {
  List<PlatformFile> files = const [];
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
  }) async => FilePickerResult(files);
}

class _FlowStorage extends ChatStorage {
  _FlowStorage({super.root, super.keyProvider});
  int pending = 0;

  @override
  Future<void> save(ChatSession s, {bool delete = false}) async {
    pending++;
    try {
      await super.save(s, delete: delete);
    } finally {
      pending--;
    }
  }
}

class _Flow {
  _Flow(this.t);
  final WidgetTester t;
  final boundary = GlobalKey();
  late final Directory root;
  Future<List<int>> _key() async => List.filled(32, 5);
  late final library = LibraryStore(
    root: Directory('${root.path}/library'),
    keyProvider: _key,
  );
  late final disk = _FlowStorage(
    root: Directory('${root.path}/sessions'),
    keyProvider: _key,
  );
  late final WorkspaceStore book;
  late final ModelLoopback model;
  String get term => book.book.activeId;

  Future<void> init({Size size = const Size(390, 844)}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      root = await Directory('build').createTemp('library-flow-');
      addTearDown(() async {
        // 发送后的保存可能还占着文件，稍等再删。
        for (var i = 0; ; i++) {
          try {
            return await root.delete(recursive: true);
          } on FileSystemException {
            if (i == 20) rethrow;
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
        }
      });
    });
  }

  Widget app(Widget home, {Brightness brightness = Brightness.light}) =>
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            platform: TargetPlatform.iOS,
            brightness: brightness,
            colorSchemeSeed: const Color(0xff3478f6),
          ),
          home: home,
        ),
      );

  Future<T> io<T>(Future<T> Function() action) async =>
      await t.runAsync(action) as T;

  Future<LibraryFile> add(
    String name, {
    SelectedDocument? document,
    String? workspaceId,
  }) =>
      io(() => library.add(name, document ?? _pages, workspaceId: workspaceId));

  Future<void> flush([int times = 5]) async {
    for (var i = 0; i < times; i++) {
      await t.pump(const Duration(milliseconds: 130));
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
    }
  }

  Future<void> until(bool Function() done, [String? reason]) async {
    for (var i = 0; i < 60 && !done(); i++) {
      await flush();
    }
    if (!done()) {
      final shown = [
        for (final w in t.widgetList<Text>(find.byType(Text)))
          w.data ?? w.textSpan!.toPlainText(),
        for (final w in t.widgetList<TextField>(find.byType(TextField)))
          '输入框：${w.controller?.text}',
      ].join(' | ');
      fail('没有等到：$reason\n当前文字：$shown');
    }
  }

  Future<void> see(String text) =>
      until(() => find.text(text).evaluate().isNotEmpty, text);

  Future<void> tap(Finder finder) async {
    await t.tap(finder);
    await flush();
  }

  Future<void> page({
    List<LibraryPick> Function()? pick,
    Brightness brightness = Brightness.light,
    String? origin = _origin,
    ValueChanged<LibraryFile>? onUse,
  }) async {
    await t.pumpWidget(
      app(
        brightness: brightness,
        AiLibraryPage(
          store: library,
          workspaceId: 't1',
          workspaceNames: const {'t1': '大二上学期', 't2': '大二下学期'},
          origin: origin,
          onUse: onUse ?? (_) {},
          pick:
              ({
                required multiple,
                required onStart,
                required notice,
                required active,
              }) async {
                final files = pick?.call() ?? const [];
                for (final f in files) {
                  onStart(f.name);
                }
                return files;
              },
        ),
      ),
    );
    await flush();
  }

  Future<void> assistant({
    bool? allow,
    Brightness brightness = Brightness.light,
  }) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.runAsync(() async {
      if (allow != null) await library.setAllowed(_origin, allow);
      await disk.savePrefs({
        'pet': 'off',
        'memory_guide_seen': true,
        'memory_enabled': false,
        'auto_memory': false,
      });
    });
    final previous = HttpOverrides.current;
    HttpOverrides.global = _LocalHttp(model);
    addTearDown(() => HttpOverrides.global = previous);
    await t.pumpWidget(
      app(
        brightness: brightness,
        AssistantPage(
          book,
          storage: disk,
          userSkillStore: UserSkillStore(root: root),
          memoryStore: MemoryStore(
            root: Directory('${root.path}/memory'),
            keyProvider: _key,
          ),
          libraryStore: library,
        ),
      ),
    );
    await flush();
  }

  Future<void> prepare({
    bool responses = false,
    Size size = const Size(390, 844),
  }) async {
    await init(size: size);
    await t.runAsync(() async {
      book = WorkspaceStore(File('${root.path}/book'))
        ..book = Workbook.initial();
      addTearDown(book.dispose);
      model = await ModelLoopback.start()
        ..responses = responses;
    });
    FlutterSecureStorage.setMockInitialValues({
      'ai.profiles': jsonEncode([
        {
          'url': '$_origin/v1',
          'key': model.endpoint.key,
          'model': 'test',
          if (responses)
            'observations': {
              ModelAdapter.identity((
                url: '$_origin/v1',
                key: model.endpoint.key,
                model: 'test',
                effort: null,
              )): {
                'responses': true,
              },
            },
        },
      ]),
    });
  }

  // 回答可见时会话可能仍在写盘，此时界面已切回发送按钮，但不能发下一问。
  Future<void> saved() => until(
    () => find.byTooltip('停止').evaluate().isEmpty && disk.pending == 0,
    '上一轮已结束并写盘',
  );

  Future<void> send(String text) async {
    await saved();
    await t.enterText(find.byType(TextField).first, text);
    await t.pump();
    await t.tap(find.byTooltip('发送'));
    await flush();
  }

  String body(int i) => utf8.decode(model.bytes[i]);

  Future<void> capture(
    String name,
    Brightness brightness, {
    bool settle = true,
  }) async {
    if (!_shots) return;
    FocusManager.instance.primaryFocus?.unfocus();
    await flush();
    // 离屏引擎没有中文字形回退。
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
    final file = File('$_out/$name-${brightness.name}.png');
    if (settle) return savePreview(t, boundary, file);
    await t.pump();
    final box =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await t.runAsync(() async {
      final image = await box.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ImageByteFormat.png);
      await file.writeAsBytes(data!.buffer.asUint8List());
    });
  }
}

void main() {
  if (!aiBuiltinEnabled) return;
  if (_shots) {
    setUpAll(() async {
      await Directory(_out).create(recursive: true);
      await loadFonts();
      final data = ByteData.sublistView(
        await File('C:/Windows/Fonts/msyh.ttc').readAsBytes(),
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
  }

  group('资料库页', () {
    for (final mode in Brightness.values) {
      testWidgets('空列表添加文件，首次添加后问一次授权 ${mode.name}', (t) async {
        final f = _Flow(t);
        await f.init();
        await f.page(
          brightness: mode,
          pick: () => [(name: '模电课件 第8章.pdf', document: _pages)],
        );
        await f.see('还没有文件');
        await f.capture('empty', mode);
        await t.tap(find.byKey(const ValueKey('library-add')));
        await f.see('允许咕嘎查找资料库？');
        expect(find.textContaining('文件名发给 model.invalid'), findsNWidgets(2));
        await f.capture('consent', mode);
        await f.tap(find.text('允许'));
        await f.until(() => f.library.allows(_origin) == true);
        expect(f.library.files.single.workspaceId, 't1');
        expect(find.text('当前课表 · 大二上学期'), findsOneWidget);
        expect(find.textContaining('3 页 · '), findsOneWidget);
        // 已回答过，再添加不再问；内容相同也不重复保存。
        await f.tap(find.text('添加'));
        await f.see('内容相同的「模电课件 第8章.pdf」已在资料库');
        expect(f.library.files, hasLength(1));
        await t.pump(const Duration(seconds: 5));
      });

      testWidgets('分组、详情、内容页与窄屏大字 ${mode.name}', (t) async {
        final f = _Flow(t);
        await f.init();
        final target = await f.add(
          '模拟电子技术基础 第8章 波形的发生和信号的转换 课堂讲义（最终修订版）.pdf',
          workspaceId: 't1',
        );
        await f.add(
          '期末成绩.csv',
          document: _doc('姓名,成绩\n甲,90', 'csv'),
          workspaceId: 't1',
        );
        await f.add('复习提纲.md', document: _doc('# 提纲\n一阶电路'));
        await f.add(
          '电路实验报告.txt',
          document: _doc('谐振频率', 'txt'),
          workspaceId: 't2',
        );
        await f.add('旧学期笔记.md', document: _doc('极限'), workspaceId: 'gone');
        await f.io(() => f.library.update(target.id, enabled: false));
        await f.page(brightness: mode);
        for (final header in ['当前课表 · 大二上学期', '所有课表', '大二下学期', '原课表已删除']) {
          await f.see(header);
        }
        expect(find.textContaining('不供查找'), findsOneWidget);
        await f.capture('list', mode);

        await t.enterText(find.byType(CupertinoSearchTextField), '提纲');
        await f.flush();
        expect(find.text('复习提纲.md'), findsOneWidget);
        expect(find.text('期末成绩.csv'), findsNothing);
        await t.enterText(find.byType(CupertinoSearchTextField), '');
        await f.flush();

        await f.tap(find.textContaining('最终修订版'));
        await f.see('文件详情');
        await f.capture('detail', mode);
        await f.tap(find.byKey(const ValueKey('library-file-enabled')));
        await f.until(() => f.library.byId(target.id)!.enabled);
        await f.tap(find.text('所属课表'));
        await f.see('大二下学期');
        await f.tap(find.text('所有课表').last);
        await f.until(() => f.library.byId(target.id)!.workspaceId == null);
        await f.tap(find.text('查看内容'));
        await f.see('第 1 页');
        expect(find.textContaining('PN 结'), findsOneWidget);
        await f.capture('content', mode);
        expect(t.takeException(), isNull);

        // 最窄屏幕、两倍字号。换掉整棵树，从列表重新进。
        await t.pumpWidget(const SizedBox());
        t.view.physicalSize = const Size(320, 640);
        t.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        await f.page(brightness: mode);
        await f.see('当前课表 · 大二上学期');
        expect(t.takeException(), isNull);
        await f.capture('narrow', mode);
        await t.scrollUntilVisible(
          find.textContaining('最终修订版'),
          200,
          scrollable: find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await t.ensureVisible(find.textContaining('最终修订版'));
        await f.flush();
        await f.tap(find.textContaining('最终修订版'));
        await f.see('文件详情');
        expect(t.takeException(), isNull);
        await f.capture('narrow-detail', mode);
      });
    }

    testWidgets('滑到底直接删，可撤销；五秒后才真正删除', (t) async {
      final f = _Flow(t);
      await f.init();
      final a = await f.add('甲.pdf', workspaceId: 't1');
      await f.add('乙.md', document: _doc('乙'), workspaceId: 't1');
      await f.page();
      await f.see('甲.pdf');
      await t.drag(find.text('甲.pdf'), const Offset(-370, 0));
      await f.flush();
      await f.see('已删除「甲.pdf」');
      await f.flush();
      expect(f.library.byId(a.id), isNull);
      await f.capture('undo', Brightness.light, settle: false);
      await f.tap(find.text('撤销'));
      expect(f.library.byId(a.id), isNotNull);
      expect(find.text('甲.pdf'), findsOneWidget);

      // 从详情页删除，同样回到列表给撤销。
      await f.tap(find.text('甲.pdf'));
      await f.tap(find.text('删除文件'));
      await f.see('已删除「甲.pdf」');
      await f.flush();
      await t.pump(const Duration(seconds: 6));
      // 倒计时结束才发起删除。等索引写回后，另一个实例才能读最终目录。
      await f.until(() => f.library.versionGone(a.id, a.version), '删除已写盘');
      final again = LibraryStore(
        root: f.library.root,
        keyProvider: () async => List.filled(32, 5),
      );
      await f.io(again.load);
      expect(again.files.single.name, '乙.md');
    });

    testWidgets('同名不同内容时可替换，旧版本查不到', (t) async {
      final f = _Flow(t);
      await f.init();
      final old = await f.add('提纲.md', workspaceId: 't1');
      await f.io(() => f.library.setAllowed(_origin, true));
      await f.page(pick: () => [(name: '提纲.md', document: _doc('新的提纲'))]);
      await f.tap(find.text('添加'));
      await f.see('已有同名文件「提纲.md」');
      await f.tap(find.text('替换'));
      await f.until(() => f.library.files.single.version == 2);
      expect(f.library.files.single.id, old.id);
      expect(f.library.holds(old, 't1', _origin), isFalse);
      await t.pump(const Duration(seconds: 5));
    });

    testWidgets('打不开时不能添加，确认后清空', (t) async {
      final f = _Flow(t);
      await f.init();
      await t.runAsync(() async {
        await LibraryStore(
          root: Directory('${f.root.path}/library'),
          keyProvider: () async => List.filled(32, 6),
        ).add('旧.md', _doc('旧'));
      });
      await f.page();
      await f.see('资料库暂时打不开');
      await f.tap(find.text('添加'));
      expect(find.text('允许咕嘎查找资料库？'), findsNothing);
      await f.tap(find.text('清空并重新开始'));
      await f.tap(find.text('清空'));
      await f.see('还没有文件');
      expect(f.library.failed, isFalse);
    });

    testWidgets('从来源进入时停在目标页，并能往前翻', (t) async {
      final f = _Flow(t);
      await f.init();
      final long = SelectedDocument.restore({
        'unit': '页',
        'parts': [
          for (var i = 1; i <= 60; i++) [i, '第$i节\n${'内容' * 120}'],
        ],
      });
      final file = await f.add('长文.pdf', document: long);
      final text = await f.io(() => f.library.open(file));
      await t.pumpWidget(
        f.app(
          LibraryContentPage(
            store: f.library,
            file: file,
            at: text.sections[39].start,
          ),
        ),
      );
      await f.see('第 40 页');
      expect(find.text('第 1 页'), findsNothing);
      await t.drag(find.byType(CustomScrollView), const Offset(0, 500));
      await f.flush();
      expect(find.text('第 39 页'), findsOneWidget);
    });
  });

  group('对话', () {
    for (final mode in Brightness.values) {
      testWidgets('首次提问问授权，查到后显示来源，点开停在原页 ${mode.name}', (t) async {
        final f = _Flow(t);
        await f.prepare();
        final file = await f.add('模电课件.pdf', workspaceId: f.term);
        await f.assistant(brightness: mode);
        f.model.tool('search_context', {'query': '起振条件'});
        f.model.replies.add((res) {
          final sent = f.model.bodies.last['messages'] as List;
          final hit =
              (jsonDecode(sent.last['content'])['candidates'] as List).first;
          res.write(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'tool_calls': [
                      {
                        'id': 'call-2',
                        'type': 'function',
                        'function': {
                          'name': 'read_context',
                          'arguments': jsonEncode({'id': hit['id']}),
                        },
                      },
                    ],
                  },
                },
              ],
            }),
          );
        });
        f.model.reply('起振要求 |AF| 大于 1。（模电课件.pdf 第 3 页）');
        await f.send('课件里起振条件是怎么写的');
        await f.see('允许咕嘎查找资料库？');
        expect(f.model.bytes, isEmpty);
        await f.tap(find.text('允许'));
        await f.until(
          () => find
              .byKey(ValueKey('library-source-${file.id}-${_thirdPage(f)}'))
              .evaluate()
              .isNotEmpty,
          '来源',
        );
        expect(f.body(0), contains('模电课件.pdf'));
        expect(f.body(0), isNot(contains('相位条件')));
        expect(f.body(1), contains('第 3 页'));
        await f.flush();
        await f.capture('answer', mode);

        // 文件仍在时，上一条回答随追问发送。
        f.model.reply('补充。');
        await f.send('再说一遍相位');
        await f.until(() => f.model.bytes.length == 4);
        expect(f.body(3), contains('起振要求'));
        await f.see('补充。');

        await t.ensureVisible(
          find.byKey(ValueKey('library-source-${file.id}-${_thirdPage(f)}')),
        );
        await f.tap(
          find.byKey(ValueKey('library-source-${file.id}-${_thirdPage(f)}')),
        );
        await f.see('第 3 页');
        expect(find.textContaining('正弦波振荡电路'), findsOneWidget);
        await f.capture('source', mode);
        await t.tap(find.byTooltip('返回').last);
        await f.flush();

        // 删除后，旧回答不再发送，文件名也不再出现。
        // 写入队列此时归界面时钟，不能放进真实异步区等。
        unawaited(f.library.remove(file.id));
        await f.until(
          () => f.library.versionGone(file.id, file.version),
          '文件版本已删除',
        );
        f.model.reply('好的。');
        await f.send('那电容怎么选');
        await f.until(() => f.model.bytes.length == 5);
        expect(f.body(4), isNot(contains('起振要求')));
        expect(f.body(4), isNot(contains('模电课件.pdf')));
        await f.saved();
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('不允许后不再问，也不发文件名', (t) async {
      final f = _Flow(t);
      await f.prepare();
      await f.add('机密名单.md', document: _doc('名单'), workspaceId: f.term);
      await f.assistant();
      f.model
        ..reply('好。')
        ..reply('行。');
      await f.send('讲讲电感');
      await f.see('允许咕嘎查找资料库？');
      await f.tap(find.text('不允许'));
      await f.see('好。');
      await f.flush();
      await f.send('再讲讲电容');
      await f.see('行。');
      expect(f.library.allows(_origin), isFalse);
      for (var i = 0; i < 2; i++) {
        expect(f.body(i), isNot(contains('机密名单')));
      }
      await f.saved();
    });

    testWidgets('从资料库选文件整份带入，不再提示保存', (t) async {
      final f = _Flow(t);
      await f.prepare();
      await f.add('模电课件.pdf', workspaceId: f.term);
      await f.add('别的学期.md', document: _doc('别的'), workspaceId: 'other');
      await f.assistant(allow: true);
      await f.tap(find.byTooltip('添加附件'));
      await f.capture('menu', Brightness.light);
      await f.tap(find.text('资料库').last);
      await f.see('从资料库选择');
      expect(find.text('别的学期.md'), findsNothing);
      await f.flush();
      await f.tap(find.text('模电课件.pdf'));
      await f.capture('picker', Brightness.light);
      await f.tap(find.text('添加 1 个'));
      await f.until(() => find.text('从资料库选择').evaluate().isEmpty);
      expect(find.byKey(const ValueKey('library-save')), findsNothing);
      f.model.reply('全文讲三章。');
      await f.send('总结全文');
      await f.see('发送全部正文');
      expect(find.text('按需读取'), findsOneWidget);
      expect(f.model.bytes, isEmpty);
      await f.tap(find.text('发送全部正文'));
      await f.see('全文讲三章。');
      expect(f.body(0), contains('模电课件.pdf'));
      expect(f.body(0), contains('PN 结的单向导电性'));
      expect(f.body(0), contains('共射放大电路的静态工作点'));
      expect(f.body(0), contains('相位条件为 2nπ'));
      expect(f.body(0), isNot(contains('别的学期.md')));
      expect(f.library.files, hasLength(2));
      await f.flush(10);
    });

    testWidgets('从侧栏进资料库，把文件带进新对话', (t) async {
      final f = _Flow(t);
      await f.prepare();
      await f.add('模电课件.pdf', workspaceId: f.term);
      await f.assistant(allow: true);
      f.model.reply('先聊别的。');
      await f.send('讲讲电感');
      await f.see('先聊别的。');
      await f.flush();
      await f.tap(find.byTooltip('对话列表'));
      await f.see('我的对话');
      await f.flush();
      await f.tap(find.byTooltip('配置'));
      await f.see('AI 设置');
      final row = find.byKey(const ValueKey('config-library'));
      await t.scrollUntilVisible(
        row,
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await f.flush();
      expect(
        find.descendant(of: row, matching: find.text('1 个文件')),
        findsOneWidget,
      );
      await f.capture('settings', Brightness.light);
      await f.tap(find.byTooltip('返回').last);
      await f.flush();
      if (find.text('我的对话').evaluate().isEmpty) {
        await f.tap(find.byTooltip('对话列表'));
      }
      await f.see('资料库');
      await f.flush();
      await f.capture('sidebar', Brightness.light);
      await f.tap(find.text('资料库'));
      await f.see('允许咕嘎查找');
      await f.flush();
      await f.tap(find.text('模电课件.pdf'));
      await f.see('文件详情');
      await f.flush();
      await f.tap(find.text('在新对话中使用'));
      await f.until(() => find.text('文件详情').evaluate().isEmpty);
      await f.see('模电课件.pdf');
      await f.flush(10);
      // 新对话里只有这份附件，原对话留在列表。
      expect(find.text('讲讲电感'), findsNothing);
      expect(find.text('1/10'), findsOneWidget);
      expect(t.takeException(), isNull);
      await f.flush(10);
    });

    for (final responses in [false, true]) {
      testWidgets('打开「存入资料库」后发送，文件留在当前课表 responses=$responses', (t) async {
        final f = _Flow(t);
        await f.prepare(responses: responses);
        await f.assistant(allow: true);
        await t.runAsync(
          () => File('${f.root.path}/提纲.md').writeAsString('# 提纲\n一阶电路'),
        );
        final picker = _Picker()
          ..files = [
            PlatformFile(name: '提纲.md', size: 20, path: '${f.root.path}/提纲.md'),
          ];
        FilePicker.platform = picker;
        await f.tap(find.byTooltip('添加附件'));
        await f.tap(find.text('文件').last);
        final toggle = find.byKey(const ValueKey('library-save'));
        await f.until(() => toggle.evaluate().isNotEmpty, '保存开关');
        await f.capture('save', Brightness.light);
        expect(t.widget<IosSwitch>(toggle).value, isFalse);
        await f.tap(toggle);
        f.model.reply('收到。');
        await f.send('看看提纲');
        await f.see('继续');
        await f.tap(find.text('继续'));
        await f.see('收到。');
        await f.until(() => f.library.files.isNotEmpty);
        expect(f.library.files.single.name, '提纲.md');
        expect(f.library.files.single.workspaceId, f.term);
        // 可见正文早于最终入档。等聊天写队列结束再清理文件，虚拟时钟不能推进真实 I/O。
        await f.until(() => find.byTooltip('停止').evaluate().isEmpty, '交付');
        List<ChatSession>? saved;
        unawaited(f.disk.list(f.term).then((rows) => saved = rows));
        await f.until(() => saved != null, '等待对话入档');
        expect(saved!.single.messages.last['content'], '收到。');
      });
    }
  });
}

int _thirdPage(_Flow f) =>
    '第一章 半导体基础\nPN 结的单向导电性。\n'
            '第二章 放大电路\n共射放大电路的静态工作点。\n'
        .length;
