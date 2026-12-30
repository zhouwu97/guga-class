import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary, OffsetLayer;
import '../tool/lang_capture.dart' show loadFonts;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/error_log.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/assistant.dart';
import 'package:guga_schedule/features/ai/ask_user.dart';
import 'package:guga_schedule/features/ai/question_card.dart';
import 'package:guga_schedule/features/ai/security/capabilities.dart';
import 'package:guga_schedule/features/ai/chat_timeline.dart';
import 'package:guga_schedule/features/ai/chat_turn.dart';
import 'package:guga_schedule/features/ai/companion.dart';
import 'package:guga_schedule/features/ai/figure_data.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/delivery_text.dart';
import 'package:guga_schedule/features/ai/glass.dart';
import 'package:guga_schedule/features/ai/limit_stop.dart';
import 'package:guga_schedule/features/ai/run_progress.dart';
import 'package:guga_schedule/features/ai/process_step.dart';
import 'package:guga_schedule/features/ai/host_message.dart';
import 'package:guga_schedule/features/ai/live2d/p2l.dart';
import 'package:guga_schedule/features/ai/live2d/scene.dart';
import 'package:guga_schedule/features/ai/live2d/stage.dart';
import 'package:guga_schedule/features/ai/memory/memory_model.dart';
import 'package:guga_schedule/features/ai/memory/memory_page.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/memory/periodic_review.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/model_adapter.dart';
import 'package:guga_schedule/features/ai/plans/study_plan_store.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/task_recovery.dart';
import 'package:guga_schedule/features/ai/user_skills.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';
import 'package:guga_schedule/ios.dart' show IosSwitch;

import 'ai_loopback.dart';
import 'fake_photo_library.dart';
import 'fixtures/ai_clock.dart';
import 'fixtures/ai_layers.dart';
import 'fixtures/responses.dart';

// 正式配置只接受 HTTPS。只把这个测试地址映射到本机回环服务。
const _origin = 'https://model.invalid';

class _LocalHttp extends LoopbackHttp {
  _LocalHttp(this.model);
  final ModelLoopback model;
  final clients = <_LocalClient>[];
  final requests = <Uri>[];
  String origin = _origin;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = _LocalClient(super.createHttpClient(context), this);
    clients.add(client);
    return client;
  }
}

class _LocalClient extends Fake implements HttpClient {
  _LocalClient(this.inner, this.http);
  final HttpClient inner;
  final _LocalHttp http;
  bool closed = false;
  @override
  Duration? connectionTimeout;
  @override
  Future<HttpClientRequest> postUrl(Uri url) {
    final model = http.model;
    final path = model.responses ? 'responses' : 'chat/completions';
    http.requests.add(url);
    expectSync(url, Uri.parse('${http.origin}/v1/$path'));
    return inner.postUrl(Uri.parse('${model.endpoint.url}/$path'));
  }

  @override
  void close({bool force = false}) {
    closed = true;
    inner.close(force: force);
  }
}

/// 不依赖原生库的立绘模型。
class _StillRig implements LiveRig {
  @override
  final params = {
    for (final (i, id)
        in (jsonDecode(
                  File('test/fixtures/live_pet_motion.json').readAsStringSync(),
                )['params']
                as List)
            .indexed)
      id as String: i,
  };
  @override
  void set(int index, double value) {}
  @override
  void update(double dt) {}
  @override
  void draw(Canvas canvas) {}
  @override
  void dispose() {}
}

// 仍用真实的加密写队列。仅检查最终文件会漏掉紧接着被删除的多余快照。
class _RecordingStorage extends ChatStorage {
  _RecordingStorage({required super.root, required super.keyProvider});

  final writes = <String>[];
  Completer<Directory>? nextDirectory;
  Completer<Directory>? nextGuardedSave;
  // 保持磁盘队列可读，只延迟将保存完成通知交还页面。
  Completer<void>? nextSaveNotification;

  @override
  Future<Directory> directory() {
    final result = nextDirectory;
    nextDirectory = null;
    return result?.future ?? super.directory();
  }

  @override
  Future<void> saveWithSanitizer(
    ChatSession s, {
    bool delete = false,
    String Function(String)? stripInternalProtocol,
    bool Function()? cancelBeforeCommit,
    ChatSession? Function()? replacementOnCancel,
  }) {
    if (!delete) writes.add(s.id);
    if (cancelBeforeCommit != null && nextGuardedSave != null) {
      nextDirectory = nextGuardedSave;
      nextGuardedSave = null;
    }
    final saved = super.saveWithSanitizer(
      s,
      delete: delete,
      stripInternalProtocol: stripInternalProtocol,
      cancelBeforeCommit: cancelBeforeCommit,
      replacementOnCancel: replacementOnCancel,
    );
    final notification = nextSaveNotification;
    if (notification == null || cancelBeforeCommit == null) return saved;
    nextSaveNotification = null;
    return saved.then((_) => notification.future);
  }
}

class _Flow {
  _Flow(this.t);
  static const _shots = String.fromEnvironment('QUEUE_SHOTS');
  final _boundary = GlobalKey();
  Future<void> capture(String name, int width) async {
    if (_shots.isEmpty) return;
    for (final brightness in Brightness.values) {
      await mount(brightness: brightness);
      await flush();
      final render =
          _boundary.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      await t.runAsync(() async {
        final layer = render.debugLayer! as OffsetLayer;
        final img = await layer.toImage(
          Offset.zero &
              Size(
                render.size.width,
                render.size.height - t.view.viewInsets.bottom,
              ),
          pixelRatio: 2,
        );
        final png = await img.toByteData(format: ui.ImageByteFormat.png);
        img.dispose();
        await Directory(_shots).create(recursive: true);
        await File(
          '$_shots/$name-$width-${brightness.name}.png',
        ).writeAsBytes(png!.buffer.asUint8List());
      });
    }
  }

  final WidgetTester t;
  late final Directory root;
  late final WorkspaceStore store;
  late final ModelLoopback model;
  late final _LocalHttp http;
  late final disk = _RecordingStorage(
    root: Directory('${root.path}/sessions'),
    keyProvider: _key,
  );
  late final plans = StudyPlanStore(root: Directory('${root.path}/plans'));
  Completer<List<int>>? nextMemoryKey;
  late final memory = MemoryStore(
    root: Directory('${root.path}/memory'),
    keyProvider: () {
      final pending = nextMemoryKey;
      nextMemoryKey = null;
      return pending?.future ?? _key();
    },
  );
  Future<List<int>> _key() async => List.filled(32, 31);
  ChatStorage reopen() => ChatStorage(root: disk.root, keyProvider: _key);
  late ChatSession history;
  final answers = <Completer<String>>[];

  Future<void> mount({
    bool active = true,
    bool reopenStores = false,
    Brightness brightness = Brightness.light,
  }) => t.pumpWidget(
    MaterialApp(
      builder: _shots.isEmpty
          ? null
          : (ctx, child) => RepaintBoundary(key: _boundary, child: child),
      theme: ThemeData(
        platform: TargetPlatform.iOS,
        brightness: brightness,
        fontFamily: _shots.isEmpty ? null : 'PreviewCJK',
      ),
      home: AssistantPage(
        store,
        storage: reopenStores ? reopen() : disk,
        userSkillStore: UserSkillStore(root: root),
        studyPlanStore: plans,
        memoryStore: reopenStores
            ? MemoryStore(root: memory.root, keyProvider: _key)
            : memory,
        active: active,
      ),
    ),
  );

  Future<void> start({
    bool responses = false,
    bool recovery = false,
    bool limited = false,
    bool auto = false,
    bool reviewSeen = true,
    bool manualOnly = false,
    bool referenceChats = false,
    bool prompt = false,
    String pet = 'off',
  }) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 900);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.runAsync(() async {
      if (_shots.isNotEmpty) await loadFonts();
      root = await Directory('build').createTemp('bg-turn-');
      addTearDown(() => root.delete(recursive: true));
      store = WorkspaceStore(File('${root.path}/book'))
        ..book = Workbook.initial()
        ..book.developer = pet == 'live';
      store.book.active.start = DateTime(2027, 5, 3);
      addTearDown(store.dispose);
      history = ChatSession(store.book.activeId)
        ..title = '已有对话'
        ..provider = _origin
        ..record('user', '历史问题')
        ..record('assistant', '历史回答');
      if (limited) {
        history.messages.last.addAll({
          'runId': 'prior',
          'taskSteps': [
            {'title': '列出三门', 'status': 'todo'},
          ],
          'limitStop': {
            'reason': 'time',
            'schedule': LimitStop.fingerprint(store.book.active),
            'queries': [],
          },
        });
      }
      if (referenceChats) history.messages.first['historyOrigin'] = _origin;
      await disk.save(history);
      await disk.savePrefs({
        'pet': pet,
        'memory_guide_seen': true,
        if (reviewSeen) 'memory_review_seen': true,
        'memory_enabled': auto || manualOnly,
        'auto_memory': auto,
        if (referenceChats) 'reference_chats': true,
        if (!prompt)
          'provider_consents': {
            'chatMemory': {_origin: 'allowAlways'},
          },
      });
      model = await ModelLoopback.start()
        ..responses = responses;
      for (var i = 0; i < 2; i++) {
        final answer = Completer<String>();
        answers.add(answer);
        model.replies.add((res) async {
          final text = await answer.future;
          if (text.isEmpty) {
            res.statusCode = 400;
          } else {
            res.write(model.encode(ModelLoopback.answer(text)));
          }
        });
      }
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
          'taskLimits': {
            'test': {'recovery': recovery},
          },
        },
      ]),
    });
    final previous = HttpOverrides.current;
    HttpOverrides.global = http = _LocalHttp(model);
    addTearDown(() => HttpOverrides.global = previous);
    await mount();
    await flush();
    // 立绘的设置读完以后输入框才换位置。
    if (pet == 'live') {
      await until(() => find.byType(LivePetScene).evaluate().isNotEmpty);
    }
  }

  Future<void> flush() async {
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 130));
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
    }
  }

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 80 && !done(); i++) {
      await flush();
    }
    expect(done(), isTrue);
  }

  Future<void> send(String text, {String? consent}) async {
    final n = model.bytes.length;
    await t.enterText(find.byType(TextField).first, text);
    await t.pump();
    await t.tap(find.byTooltip('发送'));
    if (consent != null) {
      await until(() => find.text(consent).evaluate().isNotEmpty);
      await tap(find.text(consent));
    }
    await until(() => model.bytes.length > n);
  }

  Future<void> tap(Finder finder) async {
    await t.tap(finder);
    await flush();
  }

  void pause() {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  }

  void resume() {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  Future<void> fresh() => tap(find.byTooltip('新对话'));
  Future<void> sidebar() async {
    await tap(find.byTooltip('对话列表'));
    await until(() => find.text('我的对话').evaluate().isNotEmpty);
    await flush();
  }

  Future<void> select(String title) async {
    await sidebar();
    await tap(find.text(title).last);
  }

  Future<List<ChatSession>> read() async {
    // 排空页面自己的写队列，再用全新的存储实例解密文件。
    var ready = false;
    unawaited(disk.list(null).then((_) => ready = true));
    await until(() => ready);
    return (await t.runAsync(() => reopen().list(null)))!;
  }

  // 模拟派发时进程退出。磁盘仅有已提交的消息和最新目标，尚无失败问答。
  Future<void> saveGoal(ChatSession session, String question) async {
    await t.runAsync(() async {
      // 模拟旧进程的客户端不能占用 finish() 等待的本轮客户端位置。
      final turn = HttpOverrides.runWithHttpOverrides(
        () => ChatTurn(
          target: session,
          budget: AgentBudget(policy: const TaskLimits(recovery: true)),
          isCurrent: () => true,
          publish: (_) {},
          onTimeout: () => fail('超时'),
        ),
        LoopbackHttp(),
      );
      TaskRecovery(
        reopen(),
        turn,
        (
          url: '$_origin/v1',
          key: model.endpoint.key,
          model: 'test',
          effort: null,
        ),
        question,
        store.book.active,
      ).install();
      try {
        turn.run.start();
        session.record('user', question);
        turn.run.budget.model();
        await turn.run.beforeDispatch();
      } finally {
        turn.stop();
        turn.finish(success: false);
      }
    });
  }

  Future<void> finish(int index, String text) async {
    answers[index].complete(text);
    await until(() => http.clients[index].closed);
    await flush();
  }

  // 客户端已关闭、回答已显示，但这一轮的加密写入还没完成。
  Future<Completer<Directory>> holdSave(
    String text, {
    bool guarded = false,
  }) async {
    final blocked = Completer<Directory>();
    if (guarded) {
      disk.nextGuardedSave = blocked;
    } else {
      disk.nextDirectory = blocked;
    }
    addTearDown(() {
      if (!blocked.isCompleted) blocked.complete(disk.root!);
    });
    await finish(0, text);
    await until(
      () => disk.nextGuardedSave == null && disk.nextDirectory == null,
    );
    return blocked;
  }

  Future<HttpResponse> openStream(String question, {String? consent}) async {
    final answer = answers[model.bytes.length];
    late HttpResponse response;
    model.replies.first = (res) async {
      res.headers.contentType = ContentType(
        'text',
        'event-stream',
        charset: 'utf-8',
      );
      res.bufferOutput = false;
      response = res;
      await answer.future;
      res.write('data: [DONE]\n\n');
    };
    await send(question, consent: consent);
    return response;
  }

  Future<void> delta(HttpResponse response, Data delta) async {
    await t.runAsync(() async {
      final chunk = {
        'choices': [
          {'delta': delta},
        ],
      };
      final bytes = utf8.encode('data: ${jsonEncode(chunk)}\n\n');
      response.add(model.responses ? responseChunk(bytes) : bytes);
      await response.flush();
    });
    await flush();
  }

  Future<void> stream(String partial, {String question = '谈谈星空'}) async {
    final response = await openStream(question);
    await delta(response, {'content': partial});
    await until(() => find.textContaining(partial).evaluate().isNotEmpty);
  }
}

void main() {
  if (!aiBuiltinEnabled) return;
  testWidgets('限额卡片在窄屏、大字与深浅两色都能操作', (t) async {
    for (final width in [390.0, 320.0]) {
      for (final brightness in Brightness.values) {
        var tapped = false;
        await t.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(2)),
                child: SizedBox(
                  width: width - 36,
                  child: SingleChildScrollView(
                    child: LimitProgress(
                      tasks: const [
                        TaskStep('已核对时间', TaskStatus.done),
                        TaskStep('继续逐项整理其余三门考试的复习范围和计划', TaskStatus.doing),
                      ],
                      changed: true,
                      onContinue: () => tapped = true,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        expect(find.text('已完成 1 / 2'), findsOneWidget);
        expect(
          find.text('课表在这之后改过，继续时会重新核对。继续会再发送请求，按你的接口计费。'),
          findsOneWidget,
        );
        await t.ensureVisible(find.text('继续'));
        await t.tap(find.text('继续'));
        await t.pumpAndSettle();
        expect(tapped, isTrue);
        expect(t.takeException(), isNull);
      }
    }
  });
  for (final other in [false, true]) {
    testWidgets('限额卡片从加密存档恢复，发新问题=$other', (t) async {
      final f = _Flow(t);
      await f.start(limited: true);
      await f.select('已有对话');
      if (!other) await f.capture('limit', 390);
      expect(find.text('先做到这里'), findsOneWidget);
      if (other) {
        await f.send('新的问题');
        expect(find.text('继续中'), findsNothing);
      } else {
        await f.tap(find.text('继续'));
        await f.until(() => f.model.bytes.isNotEmpty);
        expect(find.text('继续中'), findsOneWidget);
        expect(find.textContaining('按你的接口计费'), findsNothing);
        await f.capture('continuing', 390);
        expect(find.text(LimitStop.prompt), findsNothing);
        expect(jsonEncode(f.model.bodies.single), contains(LimitStop.prompt));
      }
      expect(find.text('继续'), findsNothing);
      await f.finish(0, '第二段');
      expect(find.text('继续中'), findsNothing);
      expect(find.text('继续'), findsNothing);
      expect(find.text(LimitStop.prompt), findsNothing);
      final rows = (await f.read()).single.messages;
      expect(rows, hasLength(4));
      expect(rows[1]['content'], '历史回答');
      expect(rows[2]['continues'], other ? null : 'prior');
      expect(rows.last['content'], '第二段');
    });
  }
  testWidgets('限额时临时对话只显示简版，退出丢弃', (t) async {
    final f = _Flow(t);
    await f.start(manualOnly: true, referenceChats: true);
    t.view.physicalSize = const Size(320, 720);
    await f.tap(find.byTooltip('临时对话'));
    await f.capture('temporary', 320);
    await f.tap(find.text('个性化：开'));
    await f.capture('personalization', 320);
    await f.tap(find.text('不使用'));
    final exam = LocalExam(
      id: 'temporary-exam',
      name: '图论期末',
      date: calendarDate(schoolToday()),
      start: '09:17',
      end: '11:30',
    );
    f.store.book.active.exams.add(exam);
    f.model.replies.clear();
    f.model.tool('get_exams', {});
    for (var i = 1; i < AgentBudget.maxModels; i++) {
      f.model.tool('calculate', {
        'expr': {
          'op': 'add',
          'args': [1, i],
        },
      });
    }
    await f.send('帮我逐项核算');
    await f.until(() => find.text('先做到这里').evaluate().isNotEmpty);
    expect(find.text('继续'), findsOneWidget);
    expect(find.text('继续会再发送请求，按你的接口计费。'), findsOneWidget);
    expect(f.model.bodies, hasLength(AgentBudget.maxModels));
    expect(jsonEncode(f.model.bodies.first), isNot(contains('plan_steps')));
    expect(find.byTooltip('复制回答'), findsNothing);
    await f.capture('temporary-limit', 320);
    exam.start = '10:27';
    f.model.reply('核算完成');
    await f.tap(find.text('继续'));
    await f.until(() => find.textContaining('核算完成').evaluate().isNotEmpty);
    final next = jsonEncode(f.model.bodies.last);
    expect(next, contains(LimitStop.prompt));
    expect(next, contains('图论期末'));
    final messages = (f.model.bodies.last['messages'] as List)
        .map((r) => r['content'])
        .join();
    expect(messages, contains('"start":"10:27"'));
    expect(messages, isNot(contains('"start":"09:17"')));
    expect(next, isNot(contains(f.history.title)));
    // 固定图解手册提及回查工具名，实际权限看本轮声明。
    final declarations = jsonEncode(f.model.bodies.last['tools']);
    expect(declarations, isNot(contains('search_context')));
    expect(declarations, isNot(contains('read_context')));
    expect(declarations, isNot(contains('update_memory')));
    expect(next, isNot(contains('plan_steps')));
    expect(find.text(LimitStop.prompt), findsNothing);
    await f.fresh();
    expect(find.text('继续'), findsNothing);
    expect((await f.read()).single.id, f.history.id);
  });
  const intro = '先定下复习时间，再安排练习。';
  void scheduleQuestion(_Flow f, {Completer<void>? gate}) {
    f.model.replies.clear();
    f.model.replies.add((response) async {
      if (gate != null) await gate.future;
      response.write(
        f.model.encode({
          'choices': [
            {
              'message': {
                'content': intro,
                'tool_calls': [
                  {
                    'id': 'day',
                    'type': 'function',
                    'function': {
                      'name': 'ask_user',
                      'arguments': jsonEncode({
                        'questions': [
                          {
                            'id': 'when',
                            'question': '哪天复习更方便？',
                            'options': ['周三晚上', '周四下午'],
                          },
                        ],
                      }),
                    },
                  },
                ],
              },
            },
          ],
        }),
      );
    });
  }

  group('排队接线', () {
    Finder input() => find
        .descendant(
          of: find.byType(AssistantPage),
          matching: find.byType(TextField),
        )
        .last;
    Future<void> enqueue(_Flow f, String text, {bool keyboard = false}) async {
      await f.t.enterText(input(), text);
      await f.t.pump();
      if (keyboard) {
        await f.t.testTextInput.receiveAction(TextInputAction.send);
        await f.flush();
      } else {
        await f.tap(find.text('排队'));
      }
      await f.until(
        () => f.t.widget<TextField>(input()).controller!.text.isEmpty,
      );
    }

    List<String> asked(_Flow f) => [
      for (final packet in f.model.bodies)
        ((packet['messages'] as List).lastWhere(
                  (m) => m['role'] == 'user',
                )['content']
                as String)
            .trim(),
    ];
    Future<void> done(_Flow f, int n) async {
      await f.until(
        () =>
            f.model.bytes.length >= n &&
            find.byTooltip('停止').evaluate().isEmpty,
      );
      await f.read();
    }

    testWidgets('中断历史：停止后手打继续，保留原问和可见片段，压缩可读但不能引用原件', (t) async {
      final f = _Flow(t);
      await f.start();
      await f.stream('先看行列式。', question: '线代复习计划');
      await f.tap(find.byTooltip('停止'));
      f.answers.first.complete('迟到');
      await f.send('继续');
      final body = jsonEncode(f.model.bodies.last['messages']);
      expect(
        body,
        allOf(
          contains('线代复习计划'),
          contains('先看行列式。'),
          contains('这一轮被用户中途停止，内容未写完'),
          isNot(contains('迟到')),
        ),
      );
      await f.finish(1, '再看矩阵。');
      await done(f, 2);
      final s = (await f.read()).firstWhere((s) => s.id != f.history.id);
      expect(s.inHistory(1), isFalse);
      expect(s.canRecallPair(0), isFalse);
      expect(
        s.originalHistory().historyRows().elementAt(1).row['content'],
        contains('内容未写完'),
      );
    });
    for (final reopen in [true, false]) {
      testWidgets('中断历史：${reopen ? "重开恢复输入" : "当场重发"}替换旧轮，问题只出现一次', (t) async {
        final f = _Flow(t);
        await f.start();
        await f.send('复习线代');
        await f.tap(find.byTooltip('停止'));
        f.answers.first.complete('迟到');
        await f.read();
        if (reopen) {
          await f.fresh();
          await f.select('复习线代');
          await f.tap(find.text('恢复输入'));
          expect(t.widget<TextField>(input()).controller!.text, '复习线代');
          await f.tap(find.byTooltip('发送'));
        } else {
          await f.tap(find.text('重新发送'));
        }
        await f.until(() => f.model.bytes.length == 2);
        final rows = f.model.bodies.last['messages'] as List;
        expect(
          rows.where(
            (m) =>
                m['role'] == 'user' && m['content'].toString().contains('复习线代'),
          ),
          hasLength(1),
        );
        expect(jsonEncode(rows), isNot(contains('内容未写完')));
        await f.finish(1, '好的');
        await done(f, 2);
        expect(
          (await f.read()).firstWhere((s) => s.id != f.history.id).messages,
          hasLength(2),
        );
      });
    }
    test('中断历史：保留写入数量，联网未审片段、私密资料和工具参数不能发出', () {
      final s = ChatSession('学期');
      s.record('user', '帮我调整')['failed'] = true;
      final a = s.record('assistant', '未审内容')
        ..addAll({
          'failed': true,
          'interrupted': true,
          'stopped': true,
          'committedChanges': 2,
          'committedPlans': 1,
          'unverifiedWeb': true,
          'webSources': [
            {'url': 'https://example.org/', 'title': '源标题'},
          ],
          'toolSteps': [
            {'args': '原始参数'},
          ],
        });
      final rows = s.historyRows().toList();
      expect(rows.first.row['content'], '帮我调整');
      expect(
        rows.last.row['content'],
        allOf(
          contains('已写入课表'),
          contains('已保存'),
          contains('内容未写完'),
          isNot(contains('未审内容')),
          isNot(contains('源标题')),
          isNot(contains('原始参数')),
        ),
      );
      a
        ..remove('unverifiedWeb')
        ..remove('webSources')
        ..['exposedMemories'] = {'private': 1};
      expect(
        s.historyRows(memoryAllowed: (_) => false).last.row['content'],
        unavailableAnswer,
      );
      a.remove('interrupted');
      expect(s.historyRows(memoryAllowed: (_) => true), isEmpty);
    });
    testWidgets('首轮真正写盘，编辑中的队首等保存，逐条发送不动后来的草稿', (t) async {
      final f = _Flow(t);
      await f.start();
      await f.send('本周的课');
      await enqueue(f, '明天呢', keyboard: true);
      final reopened = (await f.read()).firstWhere((s) => s.id != f.history.id);
      final queue = reopened.queueFor(incognito: false);
      expect(queue.paused, isTrue);
      expect(queue.items.single.text, '明天呢');
      await enqueue(f, '后天呢');
      await f.tap(find.text('明天呢'));
      await f.tap(find.text('修改'));
      await t.enterText(find.byType(TextFormField), '周三呢');
      await f.finish(0, '有两节课。');
      expect(f.model.bytes, hasLength(1));
      f.model.reply('没有课。');
      await t.ensureVisible(find.text('保存修改'));
      await f.tap(find.text('保存修改'));
      await f.until(() => f.model.bytes.length == 2);
      await t.enterText(input(), '新草稿');
      await f.finish(1, '有一节课。');
      await done(f, 3);
      expect(asked(f)[1], endsWith('周三呢'));
      expect(asked(f)[2], endsWith('后天呢'));
      expect(t.widget<TextField>(input()).controller!.text, '新草稿');
      final saved = (await f.read()).firstWhere((s) => s.id == reopened.id);
      expect(saved.queueFor(incognito: false).items, isEmpty);
      expect(saved.messages.where((m) => m['queueId'] != null), hasLength(2));
    });
    testWidgets('回答保存中，队首先发，后来点击的草稿保留在输入框', (t) async {
      final f = _Flow(t);
      await f.start();
      await f.send('本周的课');
      await enqueue(f, '明天呢');
      final blocked = await f.holdSave('有两节课。');
      await t.enterText(input(), '后来写的');
      await t.pump();
      await f.tap(find.byTooltip('发送'));
      expect(find.text('正在保存，排队的消息会先发送'), findsOneWidget);
      expect(f.model.bytes, hasLength(1));
      blocked.complete(f.disk.root!);
      await f.until(() => f.model.bytes.length == 2);
      expect(asked(f)[1], endsWith('明天呢'));
      await f.finish(1, '有一节课。');
      await done(f, 2);
      expect(f.model.bytes, hasLength(2));
      expect(t.widget<TextField>(input()).controller!.text, '后来写的');
    });

    testWidgets('立即发送第二条，保留中断片段，只发 2、1、3', (t) async {
      final f = _Flow(t);
      await f.start();
      await f.stream('先从月球说起。');
      for (final text in ['看金星', '看木星', '看火星']) {
        await enqueue(f, text);
      }
      f.model
        ..reply('金星。')
        ..reply('火星。');
      await f.tap(find.text('看木星'));
      await t.ensureVisible(find.text('立即发送'));
      await f.tap(find.text('立即发送'));
      await f.until(() => f.model.bytes.length == 2);
      expect(find.textContaining('先从月球说起'), findsWidgets);
      final history = f.model.bodies[1]['messages'] as List;
      expect(
        history.where(
          (m) =>
              m['role'] == 'user' && m['content'].toString().contains('谈谈星空'),
        ),
        hasLength(1),
      );
      expect(
        history.where((m) => m['role'] == 'assistant').single['content'],
        allOf(contains('先从月球说起。'), contains('这一轮被用户中途停止，内容未写完')),
      );
      f.answers[0].complete('迟到');
      await f.finish(1, '木星。');
      await done(f, 4);
      expect(asked(f).skip(1).map((s) => s.substring(s.length - 3)), [
        '看木星',
        '看金星',
        '看火星',
      ]);
      final saved = (await f.read()).firstWhere((s) => s.id != f.history.id);
      expect(saved.messages[1]['stopped'], isTrue);
      expect(saved.messages[1]['content'], contains('先从月球说起'));
    });
    testWidgets('停止时已发消息不丢，剩余的暂停，撤回能落盘', (t) async {
      final f = _Flow(t);
      await f.start();
      await f.send('原来的问题');
      await enqueue(f, '下一条');
      await enqueue(f, '最后一条');
      await f.finish(0, '答完了。');
      await f.until(() => f.model.bytes.length == 2);
      await f.tap(find.byTooltip('停止'));
      expect(find.text('继续排队'), findsOneWidget);
      expect(find.text('立即发送'), findsNothing);
      final saved = (await f.read()).firstWhere((s) => s.id != f.history.id);
      expect(saved.messages.any((m) => m['content'] == '下一条'), isTrue);
      expect(saved.queueFor(incognito: false).items.single.text, '最后一条');
      await f.tap(find.text('撤回'));
      expect(t.widget<TextField>(input()).controller!.text, '最后一条');
      expect(
        (await f.read())
            .firstWhere((s) => s.id == saved.id)
            .queueFor(incognito: false)
            .items,
        isEmpty,
      );
      expect(f.model.bytes, hasLength(2));
      f.answers[1].complete('迟到');
    });
    testWidgets('等提问时可以立即发，不会用排队的文字回答问题', (t) async {
      final f = _Flow(t);
      await f.start();
      f.model.replies.clear();
      f.model
        ..tool('ask_user', {
          'questions': [
            {
              'id': 'x',
              'question': '选哪天？',
              'options': ['今天', '明天'],
            },
          ],
        })
        ..reply('收到。');
      await f.send('请排个计划');
      await f.until(() => find.text('选哪天？').evaluate().isNotEmpty);
      await enqueue(f, '改问别的');
      await f.tap(find.text('立即发送'));
      await done(f, 2);
      expect(asked(f).last, endsWith('改问别的'));
      expect(jsonEncode(f.model.bodies.last), isNot(contains('tool_call_id')));
    });
    testWidgets('限额到时撤下安全恢复点并暂停排队，点击继续才发送', (t) async {
      final f = _Flow(t);
      await f.start(recovery: true);
      final dynamic page = t.state(find.byType(AssistantPage));
      final budget = AgentBudget(policy: const TaskLimits(recovery: true));
      await t.enterText(find.byType(TextField).first, '核对课表');
      var returned = false;
      final request = page.request(continued: budget) as Future<bool>;
      final sent = request.whenComplete(() => returned = true);
      await f.until(() => f.model.bytes.isNotEmpty);
      await enqueue(f, '等一等');
      budget.expire();
      await f.until(() => find.text('先做到这里').evaluate().isNotEmpty);
      f.answers.first.complete('迟到的回答');
      await f.flush();
      // 限额卡片会先于写盘完成。等待请求返回时继续 pump，让文件回调能执行。
      await f.until(() => returned);
      expect(await sent, isFalse);
      final old = (await f.read()).singleWhere((s) => s.id != f.history.id);
      expect(old.pendingTask, isNull);
      expect(old.messages.last['limitStop']['reason'], 'time');
      expect(old.queueFor(incognito: false).paused, isTrue);
      expect(find.text('重试回答'), findsNothing);
      expect(f.model.bodies, hasLength(1));
      await f.tap(find.text('继续'));
      await f.until(() => f.model.bytes.length == 2);
      await f.finish(1, '核对完毕');
      await done(f, 2);
      expect(f.model.bodies, hasLength(2));
    });
    testWidgets('本轮失败，待发消息暂停并保留', (t) async {
      final f = _Flow(t);
      await f.start();
      await f.send('一条失败的问题');
      await enqueue(f, '希望保留的消息');
      await f.finish(0, '');
      await f.until(() => find.text('继续排队').evaluate().isNotEmpty);
      expect(f.model.bytes, hasLength(1));
      final saved = (await f.read()).firstWhere((s) => s.id != f.history.id);
      expect(saved.queueFor(incognito: false).items.single.text, '希望保留的消息');
    });
    for (final personal in [false, true]) {
      testWidgets('临时个性化 $personal 保留输入、锁定选择且不落盘', (t) async {
        final f = _Flow(t);
        await f.start(manualOnly: true, referenceChats: true);
        const fact = '我喜欢看星座图册';
        await t.runAsync(
          () => f.memory.upsert(
            const MemoryDraft(
              category: MemoryCategory.profile,
              scope: MemoryScope.global,
              source: MemorySource.manual,
              text: fact,
            ),
          ),
        );
        t.view.physicalSize = const Size(320, 720);
        await t.enterText(find.byType(TextField).first, '草稿');
        await f.tap(find.byTooltip('临时对话'));
        await f.tap(find.byTooltip('退出临时对话'));
        expect(find.text('草稿'), findsOneWidget);
        await f.tap(find.byTooltip('临时对话'));
        await f.tap(find.text('个性化：开'));
        await f.tap(find.text(personal ? '使用个性化' : '不使用'));
        await f.send('临时测试');
        final tools = jsonEncode(f.model.bodies.first['tools']);
        final packet = jsonEncode(f.model.bodies.first);
        expect(packet.contains(fact), personal);
        expect(packet.contains(f.history.title), personal);
        expect(tools.contains('search_context'), personal);
        expect(tools, isNot(contains('update_memory')));
        expect(tools, isNot(contains('change_schedule')));
        await f.finish(0, '答复');
        await f.tap(find.text(personal ? '个性化：开' : '个性化：关'));
        expect(find.text('不使用'), findsNothing);
        await f.fresh();
        await f.tap(find.byTooltip('临时对话'));
        expect(find.text('个性化：开'), findsOneWidget);
        expect((await f.read()).single.id, f.history.id);
      });
    }
    testWidgets('临时对话不存队列，切后台暂停，回来手动继续', (t) async {
      final f = _Flow(t);
      await f.start();
      await f.tap(find.byTooltip('更多'));
      await f.tap(find.text('临时对话'));
      await f.send('临时问题');
      await enqueue(f, '临时待发');
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        t.binding.handleAppLifecycleStateChanged(state);
        await t.pump();
      }
      await f.finish(0, '第一条。');
      expect(f.model.bytes, hasLength(1));
      await f.tap(find.text('继续排队'));
      await f.until(() => f.model.bytes.length == 2);
      await f.finish(1, '第二条。');
      expect((await f.read()).single.id, f.history.id);
    });
    for (final width in [390, 320]) {
      testWidgets('$width 宽键盘打开，等待提问时排满也留出对话', (t) async {
        final f = _Flow(t);
        await f.start();
        scheduleQuestion(f);
        t.view.physicalSize = Size(width.toDouble(), width == 320 ? 720 : 844);
        addTearDown(t.view.resetViewInsets);
        await f.send('帮我安排复习时间');
        await f.until(() => find.text('周三晚上').evaluate().isNotEmpty);
        await f.capture('ask', width);
        t.view.viewInsets = FakeViewPadding(bottom: width == 320 ? 260 : 300);
        await enqueue(f, '先给我列一张复习清单');
        expect(find.text('等你先处理上面的卡片'), findsOneWidget);
        await f.capture('waiting', width);
        await enqueue(f, '每天最多学两个小时，晚饭之后记得给我留点时间休息');
        await enqueue(f, '把重点和例题放在一起，最好按章节分开写，方便以后复习');
        await t.enterText(input(), '最后再帮我出几道题');
        await f.flush();
        await f.tap(find.text('排队'));
        expect(t.widget<TextField>(input()).controller!.text, '最后再帮我出几道题');
        expect(t.getSize(find.byType(ChatTimeline)).height, greaterThan(85));
        expect(
          t.getBottomRight(find.byTooltip('停止')).dy,
          lessThan(t.view.physicalSize.height - t.view.viewInsets.bottom),
        );
        await f.capture('full', width);
        await f.tap(find.byTooltip('停止'));
        await f.read();
        expect(f.model.bytes, hasLength(1));
        await f.capture('paused', width);
        expect(find.text('继续排队').hitTestable(), findsOneWidget);
      });
    }
  });
  group('问答接线', () {
    test('仅正文的联网回答保留卡片问答，整行受限时不带', () {
      final s = ChatSession('term')..record('user', '查一下开放时间');
      final a = s.record('assistant', '网上公布了开放时间。')
        ..['runId'] = 'q'
        ..['webSources'] = [
          {'url': 'https://example.org/', 'title': '开放时间', 'snippet': '隐去的原文'},
        ];
      s.recordQuestion(
        'q',
        AskRequest.parse({
          'questions': [
            {
              'id': 'place',
              'question': '哪所学校？',
              'options': ['甲大学', '乙大学'],
            },
          ],
        }).submit([
          const AskAnswer('place', selected: ['甲大学']),
        ]),
      );
      expect(s.inHistory(1), isFalse);
      for (final session in [s, s.originalHistory()]) {
        final content = session.historyRows().last.row['content'];
        expect(content, contains('哪所学校？'));
        expect(content, contains('甲大学'));
        expect(content, isNot(contains('乙大学')));
        expect(content, isNot(contains('隐去的原文')));
      }
      a['externalTool'] = true;
      expect(
        s.historyRows(memoryAllowed: (_) => false).last.row['content'],
        isNot(contains('甲大学')),
      );
    });
    for (final otherChat in [false, true]) {
      testWidgets('位置：${otherChat ? "切到其他会话" : "应用后台"}收到提问，回来可答，重开后正文分列两侧', (
        t,
      ) async {
        final f = _Flow(t);
        await f.start();
        final gate = Completer<void>();
        scheduleQuestion(f, gate: gate);
        f.model.reply('那就从例题开始。');
        await f.send('复习安排');
        if (otherChat) {
          await f.fresh();
        } else {
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        }
        gate.complete();
        await f.flush();
        if (otherChat) {
          expect(find.byType(QuestionCard), findsNothing);
          await f.select('复习安排');
        } else {
          await f.until(() => find.byType(QuestionCard).evaluate().isNotEmpty);
          final card = t.widget<QuestionCard>(find.byType(QuestionCard));
          expect(card.canSubmit!(), isFalse);
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        }
        await f.until(() => find.text('周三晚上').evaluate().isNotEmpty);
        final question = find.byType(QuestionCard);
        final before = find.textContaining(intro);
        expect(
          t.getBottomLeft(before).dy,
          lessThanOrEqualTo(t.getTopLeft(question).dy),
        );
        await f.tap(find.text('周三晚上'));
        await f.until(() => find.byTooltip('停止').evaluate().isEmpty);
        await f.read();
        for (final reopen in [false, true]) {
          if (reopen) {
            await f.fresh();
            await f.select('复习安排');
          }
          await f.flush();
          expect(find.text('已回答'), findsOneWidget);
          expect(
            t.getBottomLeft(before).dy,
            lessThanOrEqualTo(t.getTopLeft(question).dy),
          );
          expect(
            t.getBottomLeft(question).dy,
            lessThanOrEqualTo(t.getTopLeft(find.textContaining('那就从例题开始')).dy),
          );
        }
      });
    }
    for (final width in [320, 390]) {
      testWidgets('位置：$width 停止只关闭等待，不把提问记成失败', (t) async {
        final f = _Flow(t);
        await f.start();
        t.view.physicalSize = Size(width.toDouble(), width == 320 ? 720 : 844);
        scheduleQuestion(f);
        await f.send('帮我安排复习时间');
        await f.until(() => find.text('周三晚上').evaluate().isNotEmpty);
        expect(find.text('等你回答'), findsOneWidget);
        await f.capture('ask', width);
        await f.tap(find.byTooltip('停止'));
        expect(find.text('已停止 · 向你提问'), findsOneWidget);
        expect(find.text(' · '), findsNothing);
        expect(find.text('已关闭'), findsWidgets);
        expect(find.text('已过期'), findsNothing);
        final saved = (await f.read()).firstWhere((s) => s.id != f.history.id);
        expect(
          saved.questionOf(saved.messages.last['runId'])?.status,
          AskStatus.dismissed,
        );
        expect(
          (saved.messages.last['processSteps'] as List).any(
            (s) => s['status'] == 'failed',
          ),
          isFalse,
        );
        await f.capture('closed', width);
      });
    }
    testWidgets('归属：压缩输入有可读问答，整理证据只有原问题', (t) async {
      final f = _Flow(t);
      await f.start(auto: true);
      const original = '我习惯早上背单词，帮我排一下';
      f.model.replies.clear();
      f.model
        ..tool('ask_user', {
          'questions': [
            {
              'id': 'day',
              'question': '周几？',
              'options': ['周三', '周五'],
            },
          ],
        })
        ..reply('好的。');
      await f.send(original);
      await f.until(() => find.text('周三').evaluate().isNotEmpty);
      await f.tap(find.text('周三'));
      await f.until(() => find.byTooltip('停止').evaluate().isEmpty);
      final saved = (await f.read()).firstWhere((s) => s.id != f.history.id);
      final rows = saved
          .originalHistory()
          .historyRows()
          .map((e) => e.row)
          .toList();
      expect(rows.last['content'], contains('周几？'));
      expect(rows.last['content'], contains('周三'));
      expect(jsonEncode(rows), isNot(contains('周五')));
      final policy = MemoryPolicy(
        builtinEnabled: true,
        incognito: false,
        memoryEnabled: true,
        activeWorkspaceId: saved.term,
        activeSessionId: saved.id,
        providerUrl: _origin,
        consents: ProviderConsentStore(),
      );
      expect(
        saved.messages
            .map((m) => PeriodicMemoryReviewer.original(m, policy))
            .whereType<String>(),
        [original],
      );
    });
    Future<_Flow> waiting(WidgetTester t) async {
      final f = _Flow(t);
      await f.start();
      f.model.replies.clear();
      f.model.tool('ask_user', {
        'questions': [
          {
            'id': 'plan',
            'question': '想先复习什么？',
            'options': ['高等数学', '大学物理'],
          },
        ],
      });
      await f.send('排个复习计划');
      await f.until(() => find.text('高等数学').evaluate().isNotEmpty);
      return f;
    }

    testWidgets('切走再回来仍可答，等待时存过期，回答后仅可见说明跨轮', (t) async {
      final f = await waiting(t);
      await t.pump(const Duration(seconds: 31));
      await f.tap(find.text('自己填写'));
      await t.enterText(find.byType(TextFormField), '未交草稿');
      await f.fresh();
      expect(find.byType(QuestionCard), findsNothing);
      final first = (await f.read()).firstWhere((s) => s.title == '排个复习计划');
      expect(
        first.questionOf(first.messages.last['runId'])?.status,
        AskStatus.expired,
      );
      expect(jsonEncode(first.toJson()), isNot(contains('未交草稿')));
      await f.select('排个复习计划');
      await f.until(() => find.text('未交草稿').evaluate().isNotEmpty);
      f.model.reply('先做两题。');
      await t.ensureVisible(find.text('高等数学'));
      await f.tap(find.text('高等数学'));
      await f.until(
        () =>
            find.text('已回答').evaluate().isNotEmpty &&
            find.byTooltip('停止').evaluate().isEmpty,
      );
      final done = (await f.read()).firstWhere((s) => s.id == first.id);
      expect(
        done.questionOf(done.messages.last['runId'])?.status,
        AskStatus.answered,
      );
      expect(jsonEncode(done.toJson()), isNot(contains('高等数学')));
      f.model.reply('继续。');
      await f.send('接着呢');
      final packet = jsonEncode(f.model.bodies.last['messages']);
      expect(packet, contains('高等数学'));
      expect(packet, isNot(contains('未交草稿')));
      expect(packet, isNot(contains('大学物理')));
      expect(packet, isNot(contains('tool_call_id')));
      await f.until(() => find.byTooltip('停止').evaluate().isEmpty);
      await f.read();
    });
    testWidgets('停止后立即终止等待，过期和旧控件都不能再交', (t) async {
      final f = await waiting(t);
      final card = t.widget<QuestionCard>(find.byType(QuestionCard));
      await f.tap(find.byTooltip('停止'));
      expect(find.byTooltip('停止'), findsNothing);
      card.onResult!(card.request.end(AskStatus.dismissed));
      await t.pump(const Duration(minutes: 6));
      await f.flush();
      expect(f.model.bytes, hasLength(1));
      expect(find.text('高等数学'), findsNothing);
      await f.read();
    });
  });
  testWidgets('U02 聊天输入框点名，气泡保留原输入，再次点名读取当前版本', (t) async {
    final f = _Flow(t);
    await f.start();
    final skills = UserSkillStore(root: f.root);
    final item = (await t.runAsync(
      () => skills.create(
        name: '归纳',
        description: '概括',
        body: 'CANARY_SKILL_FIRST',
        source: UserSkillSource.user,
      ),
    ))!;
    const q = '/归纳 请说明原因';
    await f.send(q);
    expect(jsonEncode(f.model.bodies.single), contains(item.body));
    await f.finish(0, '答复');
    expect(find.text(q), findsOneWidget);
    final disk = (await f.read()).singleWhere((s) => s.id != f.history.id);
    expect(disk.title, '请说明原因');
    expect(jsonEncode(disk.toJson()), isNot(contains(item.body)));
    await t.runAsync(() => skills.update(item.id, body: 'CANARY_SKILL_SECOND'));
    await f.send(q);
    expect(jsonEncode(f.model.bodies.last), contains('CANARY_SKILL_SECOND'));
    expect(jsonEncode(f.model.bodies.last), isNot(contains(item.body)));
    await f.finish(1, '新答复');
  });
  Future<void> insertPhoto(_Flow f, {bool failRead = false}) async {
    final t = f.t;
    const images = MethodChannel('guga/images');
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      images,
      (call) async => call.method == 'read' && !failRead
          ? {'bytes': tinyPng, 'width': 1, 'height': 1}
          : null,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(images, null));
    t
        .widget<TextField>(find.byType(TextField).first)
        .contentInsertionConfiguration!
        .onContentInserted(
          KeyboardInsertedContent(
            mimeType: 'image/png',
            uri: 'content://test/photo',
            data: tinyPng,
          ),
        );
    await f.flush();
  }

  for (final switched in [false, true]) {
    testWidgets('会话归属 · 剪贴板取图等待期间切换对话=$switched', (t) async {
      final f = _Flow(t);
      await f.start();
      await f.select('已有对话');
      final token = Completer<String>();
      var requested = false, reads = 0;
      const channel = MethodChannel('guga/images');
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'clipboardHasImage':
            return true;
          case 'clipboardImage':
            requested = true;
            return token.future;
          case 'read':
            reads++;
            return {'bytes': tinyPng, 'width': 1, 'height': 1};
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await t.longPress(find.byType(TextField).first);
      await f.until(() => find.text('粘贴图片').evaluate().isNotEmpty);
      await f.tap(find.text('粘贴图片'));
      expect(requested, isTrue);
      if (switched) await f.fresh();
      token.complete('first-chat-image');
      await f.flush();
      expect(reads, switched ? 0 : 1);
      expect(find.text('1/10'), switched ? findsNothing : findsOneWidget);
      await f.send('只回答当前问题', consent: switched ? null : '继续');
      final image = base64Encode(tinyPng);
      expect(utf8.decode(f.model.bytes.single).contains(image), !switched);
      await f.finish(0, '收到。');
      final rows = await f.read();
      final target = rows.singleWhere(
        (s) => (s.id != f.history.id) == switched,
      );
      expect(
        target.messages[target.messages.length - 2]['images'] != null,
        !switched,
      );
    });
  }

  testWidgets('临时个性化 双向切换保留未发的图，授权后只发送一次', (t) async {
    final f = _Flow(t);
    await f.start();
    await insertPhoto(f);
    await f.tap(find.byTooltip('临时对话'));
    await f.tap(find.byTooltip('退出临时对话'));
    await f.send('请看图', consent: '继续');
    expect(jsonEncode(f.model.bodies.single), contains(base64Encode(tinyPng)));
    await f.finish(0, '答复');
    await f.read();
  });
  for (final immediate in [true, false]) {
    testWidgets('带图中断：${immediate ? "立即发送" : "停止后手打"}沿用原图一次', (t) async {
      final f = _Flow(t);
      await f.start();
      await insertPhoto(f);
      await f.send('请看这道题', consent: '继续');
      const follow = '只讲第二小题';
      if (immediate) {
        final composer = find.byType(TextField).last;
        await t.enterText(composer, follow);
        await t.pump();
        await f.tap(find.text('排队'));
        // 加密写入完成、草稿清空后，这一条才可领取。
        await f.until(
          () => t.widget<TextField>(composer).controller!.text.isEmpty,
        );
        await f.tap(find.text('立即发送'));
      } else {
        await f.tap(find.byTooltip('停止'));
        await f.send(follow);
      }
      await f.until(() => f.model.bytes.length == 2);
      final messages = f.model.bodies.last['messages'] as List;
      final image = base64Encode(tinyPng);
      expect(
        jsonEncode(messages.last),
        allOf(contains(follow), contains(image)),
      );
      expect(image.allMatches(jsonEncode(messages)), hasLength(1));
      expect(jsonEncode(messages), contains('这一轮被用户中途停止，内容未写完'));
      f.answers.first.complete('迟到');
      await f.finish(1, '先看已知条件。');
      final saved = (await f.read()).singleWhere((s) => s.id != f.history.id);
      expect(saved.messages.last['content'], '先看已知条件。');
    });
  }
  testWidgets('排队接线 追问与手动发送一样沿用授权的上一轮原图', (t) async {
    final f = _Flow(t);
    await f.start();
    await insertPhoto(f);
    await f.send('请看这道题', consent: '继续');
    await t.enterText(find.byType(TextField).last, '第二小题呢');
    await t.pump();
    await f.tap(find.text('排队'));
    await f.finish(0, '第一题很简单。');
    await f.until(() => f.model.bytes.length == 2);
    expect(
      jsonEncode((f.model.bodies.last['messages'] as List).last),
      allOf(contains('第二小题呢'), contains(base64Encode(tinyPng))),
    );
    await f.finish(1, '先看已知条件。');
  });
  for (final pet in ['off', 'live']) {
    testWidgets('上一轮带图，接着追问能发出去并带上原图 · $pet', (t) async {
      LivePetController.debugLoad = () async => _StillRig();
      addTearDown(() => LivePetController.debugLoad = null);
      final f = _Flow(t);
      await f.start(pet: pet);
      await insertPhoto(f);
      await f.send('这个发型怎么样', consent: '继续');
      f.answers[0].complete('看起来很自然。');
      await f.until(() => find.textContaining('很自然').evaluate().isNotEmpty);
      // 等这一轮存完。
      for (var i = 0; i < 6; i++) {
        await f.flush();
      }
      await f.send('正面看刘海还是塌的怎么办');
      expect(
        jsonEncode((f.model.bodies.last['messages'] as List).last),
        allOf(contains('刘海'), contains(base64Encode(tinyPng))),
      );
      f.answers[1].complete('可以先吹发根。');
      await f.until(() => find.textContaining('吹发根').evaluate().isNotEmpty);
      for (var i = 0; i < 6; i++) {
        await f.flush();
      }
    });
  }
  testWidgets('立绘的状态跟着真实的一轮走：在想、回答完、没答完可以点她重试', (t) async {
    LivePetController.debugLoad = () async => _StillRig();
    addTearDown(() => LivePetController.debugLoad = null);
    final f = _Flow(t);
    await f.start(pet: 'live');
    // 面对面时状态写在顶上，和首页一样。
    Finder said(String text) => find.descendant(
      of: find.byWidgetPredicate((w) => w is AiGlass),
      matching: find.text(text),
    );
    await f.send('讲个故事');
    await f.until(() => said('在想').evaluate().isNotEmpty);
    // 没有查课表就不说在翻课表。
    expect(find.text('在翻课表'), findsNothing);
    expect(find.text('讲个故事'), findsOneWidget);
    expect(jsonEncode(f.model.bodies.last), contains('表情标记'));
    f.answers[0].complete(
      '[表情:开心]从前有一只猫。\n\n## 猫的故事\n\n${'它住在图书馆里。\n\n' * 12}',
    );
    await f.until(() => find.textContaining('从前有一只猫').evaluate().isNotEmpty);
    await f.until(() => said('回答完了').evaluate().isNotEmpty);
    await f.until(() => said('在等你').evaluate().isNotEmpty);
    // 只看得到这一句，长的部分收成卡片，历史和问题在抽屉里。
    expect(find.text('从前有一只猫。'), findsOneWidget);
    expect(find.text('猫的故事'), findsOneWidget);
    expect(find.textContaining('它住在图书馆里'), findsNothing);
    expect(find.text('讲个故事'), findsNothing);
    expect(find.textContaining('表情'), findsNothing);
    expect(find.byType(ChatTimeline), findsNothing);

    await t.tap(find.byKey(const ValueKey('guga-pet-grip')));
    await f.flush();
    await f.flush();
    expect(find.byType(ChatTimeline), findsOneWidget);
    expect(find.textContaining('表情'), findsNothing);
    for (final s in await f.read()) {
      expect(jsonEncode(s.messages), isNot(contains('表情')));
    }
    await f.send('再讲一个');
    f.answers[1].complete('');
    final bubble = find.byKey(const ValueKey('guga-pet-status'));
    await f.until(() => find.text('没答完').evaluate().isNotEmpty);
    expect(find.text('点我重试'), findsOneWidget);
    final sent = f.model.bytes.length;
    f.model.replies.add(
      (res) async => res.write(jsonEncode(ModelLoopback.answer('第二个故事。'))),
    );
    // 失败记录存完才能再发。
    for (var i = 0; i < 8; i++) {
      await f.flush();
    }
    await f.tap(bubble);
    await f.until(() => f.model.bytes.length > sent);
    await f.until(() => find.textContaining('第二个故事').evaluate().isNotEmpty);
    // 等对话存完再收尾，避免删临时目录时文件还开着。
    for (var i = 0; i < 6; i++) {
      await f.flush();
    }
  });

  group('回答保存中', () {
    testWidgets('发送后又粘贴了未读出的图片，保留文字与图片并取消发送', (t) async {
      final f = _Flow(t);
      await f.start();
      await f.send('原问题');
      final blocked = await f.holdSave('原回答');
      final field = find.byType(TextField).first;
      await t.enterText(field, '看这张图片');
      await t.pump();
      await f.tap(find.byTooltip('发送'));
      await insertPhoto(f, failRead: true);
      expect(find.text('重试'), findsOneWidget);
      blocked.complete(f.disk.root!);
      await f.until(() => find.text('草稿已修改，请重新发送').evaluate().isNotEmpty);
      await f.read();
      expect(t.widget<TextField>(field).controller!.text, '看这张图片');
      expect(find.text('重试'), findsOneWidget);
      expect(f.model.bytes, hasLength(1));
    });

    for (final action in [
      '正常完成',
      '修改草稿',
      '切换对话',
      '撤销授权',
      '短暂失焦',
      '隐藏再返回',
      '切后台再返回',
      '写入失败',
    ]) {
      testWidgets('点击发送后$action，只有原稿仍有效才发送', (t) async {
        final f = _Flow(t);
        await f.start(manualOnly: action == '撤销授权');
        late final MemoryPage memory;
        if (action == '撤销授权') {
          // 侧栏读取也会等写队列，先取得实际设置页的授权变更回调。
          await f.select('记忆');
          memory = t.widget<MemoryPage>(find.byType(MemoryPage));
          await t.binding.handlePopRoute();
          await f.flush();
        }
        await f.send('第一个问题');
        final blocked = await f.holdSave('第一个回答');
        final field = find.byType(TextField).first;
        await t.enterText(field, '等待发送的草稿');
        await t.pump();
        await f.tap(find.byTooltip('发送'));
        expect(find.text('正在保存，完成后继续'), findsOneWidget);
        expect(f.model.bytes, hasLength(1));
        switch (action) {
          case '修改草稿':
            await t.enterText(field, '改过的草稿');
          case '切换对话':
            await f.fresh();
          case '撤销授权':
            memory.consents!.revokeAll();
            memory.onConsentsChanged!();
          case '短暂失焦':
          case '隐藏再返回':
          case '切后台再返回':
            for (final state in [
              AppLifecycleState.inactive,
              if (action != '短暂失焦') ...[
                AppLifecycleState.hidden,
                if (action == '切后台再返回') ...[
                  AppLifecycleState.paused,
                  AppLifecycleState.hidden,
                ],
                AppLifecycleState.inactive,
              ],
              AppLifecycleState.resumed,
            ]) {
              t.binding.handleAppLifecycleStateChanged(state);
            }
          case '写入失败':
            blocked.completeError(const FileSystemException('模拟保存失败'));
        }
        if (!blocked.isCompleted) blocked.complete(f.disk.root!);
        if (action == '正常完成' || action == '短暂失焦') {
          await f.until(() => f.model.bytes.length == 2);
          expect(utf8.decode(f.model.bytes.last), contains('等待发送的草稿'));
        } else {
          if (action == '写入失败') {
            await f.until(
              () => find.text('会话保存失败，请检查可用空间').evaluate().isNotEmpty,
            );
          }
          await f.read();
          expect(f.model.bytes, hasLength(1));
          if (action != '切换对话') {
            expect(
              t.widget<TextField>(field).controller!.text,
              action == '修改草稿' ? '改过的草稿' : '等待发送的草稿',
            );
          }
          await f.send('重新确认的问题');
          expect(utf8.decode(f.model.bytes.last), contains('重新确认的问题'));
        }
        await f.finish(1, '第二个回答');
        await f.read();
        expect(f.model.bytes, hasLength(2));
      });
    }

    testWidgets('带图重发遇到保存失败，不继续读图发送，手动重试仍要确认', (t) async {
      final f = _Flow(t);
      await f.start();
      await insertPhoto(f);
      await f.send('看看这张图', consent: '继续');
      await f.read();
      final blocked = await f.holdSave('第一版回答');
      await f.tap(find.byTooltip('重新发送'));
      blocked.completeError(const FileSystemException('模拟保存失败'));
      await f.until(() => find.text('会话保存失败，请检查可用空间').evaluate().isNotEmpty);
      await f.read();
      expect(find.text('发送本轮附件？'), findsNothing);
      expect(f.model.bytes, hasLength(1));
      await f.tap(find.byTooltip('重新发送'));
      await f.until(() => find.text('发送本轮附件？').evaluate().isNotEmpty);
      await f.tap(find.text('继续'));
      await f.until(() => f.model.bytes.length == 2);
      await f.finish(1, '已收到图片');
      await f.read();
      expect(f.model.bytes, hasLength(2));
    });

    testWidgets('重新发送等写入完成，原地替换这一轮', (t) async {
      final f = _Flow(t);
      await f.start();
      await f.send('原问题');
      final blocked = await f.holdSave('第一版回答');
      await f.tap(find.byTooltip('重新发送'));
      expect(f.model.bytes, hasLength(1));
      blocked.complete(f.disk.root!);
      await f.until(() => f.model.bytes.length == 2);
      await f.finish(1, '重发后的回答');
      final saved = (await f.read()).singleWhere((s) => s.id != f.history.id);
      expect(saved.messages.map((m) => m['content']), ['原问题', '重发后的回答']);
      expect(f.model.bytes, hasLength(2));
    });

    testWidgets('立绘重试连点只发一次，沿用原问题并保留新草稿', (t) async {
      LivePetController.debugLoad = () async => _StillRig();
      addTearDown(() => LivePetController.debugLoad = null);
      final f = _Flow(t);
      await f.start(pet: 'live');
      await f.send('讲一个故事');
      await f.tap(find.byKey(const ValueKey('guga-pet-grip')));
      final blocked = await f.holdSave('');
      final bubble = find.byKey(const ValueKey('guga-pet-status'));
      await f.until(() => find.text('点我重试').evaluate().isNotEmpty);
      expect(t.widget<GestureDetector>(bubble).onTap, isNotNull);
      await t.tap(bubble);
      await t.tap(bubble);
      await f.flush();
      await t.enterText(find.byType(TextField).first, '下一条草稿');
      expect(f.model.bytes, hasLength(1));
      blocked.complete(f.disk.root!);
      await f.until(() => f.model.bytes.length == 2);
      final request = utf8.decode(f.model.bytes.last);
      expect(request, contains('讲一个故事'));
      expect(request, isNot(contains('下一条草稿')));
      await f.finish(1, '这是重试后的故事。');
      final saved = (await f.read()).singleWhere((s) => s.id != f.history.id);
      expect(saved.messages.last['content'], '这是重试后的故事。');
      expect(find.text('下一条草稿'), findsOneWidget);
      expect(f.model.bytes, hasLength(2));
    });

    testWidgets('手动压缩等写入完成，压缩一次且原文不变', (t) async {
      final f = _Flow(t);
      await f.start();
      // 首轮足够长，压缩后确实能节省空间。
      f.history.messages.last['content'] = '这是第一轮的详细回答。' * 12;
      f.history
        ..record('user', '第二个问题')
        ..record('assistant', '第二个答案');
      var ready = false;
      unawaited(f.disk.save(f.history).then((_) => ready = true));
      await f.until(() => ready);
      await f.select('已有对话');
      await f.send('第三个问题');
      final blocked = await f.holdSave('第三个答案');
      await f.tap(find.byTooltip('更多'));
      await f.tap(find.text('上下文'));
      await f.tap(find.text('压缩上下文'));
      expect(find.text('正在保存，完成后继续'), findsOneWidget);
      expect(f.model.bytes, hasLength(1));
      blocked.complete(f.disk.root!);
      await f.until(() => f.model.bytes.length == 2);
      final request = utf8.decode(f.model.bytes.last);
      expect(request, contains('按时间顺序压缩'));
      expect(request, contains('历史问题'));
      expect(request, isNot(contains('第三个问题')));
      await f.finish(1, '首轮摘要');
      final saved = (await f.read()).singleWhere((s) => s.id == f.history.id);
      expect(saved.compactedTo, 2);
      expect(saved.messages, hasLength(6));
      expect(saved.messages.last['content'], '第三个答案');
      expect(f.model.bytes, hasLength(2));
    });
  });

  group('act 在回答里动手', () {
    /// 等对话存完再收尾，避免删临时目录时文件还开着。
    Future<void> settle(_Flow f) async {
      for (var i = 0; i < 6; i++) {
        await f.flush();
      }
    }

    /// 学期覆盖今天，第一节课在周一。
    void seed(_Flow f) {
      final today = schoolToday();
      f.store.book.active
        ..start = DateTime(
          today.year,
          today.month,
          today.day - today.weekday - 6,
        )
        ..weeks = 20
        ..saveManual((
          name: '线性代数',
          weekday: 1,
          startSection: 1,
          endSection: 2,
          weeks: [for (var i = 1; i <= 18; i++) i],
          teacher: null,
          location: '一教101',
          note: null,
        ));
      f.model.replies.clear();
    }

    const change = {
      'courses': [
        {
          'op': 'cancel',
          'name': '线性代数',
          'weekday': 1,
          'weeks': [5],
        },
        {
          'op': 'move',
          'name': '线性代数',
          'weekday': 1,
          'weeks': [6],
          'to_weekday': 2,
          'to_start_section': 3,
        },
      ],
    };

    /// 写入时会顺带配色，只比课程和调整。
    String courses(_Flow f) => jsonEncode([
      f.store.book.active.toJson()['courses'],
      f.store.book.active.toJson()['overrides'],
    ]);
    Data last(_Flow f) =>
        jsonDecode((f.model.bodies.last['messages'] as List).last['content']);

    Future<_Flow> ask(
      WidgetTester t,
      void Function(_Flow) script, {
      String pet = 'off',
    }) async {
      final f = _Flow(t);
      await f.start(pet: pet);
      seed(f);
      script(f);
      await f.send('第五周线代停课，第六周调到周二');
      return f;
    }

    testWidgets('不点不写，取消勾选的不写，结果交还模型，整轮可以撤销', (t) async {
      final f = await ask(t, (f) {
        f.model
          ..tool('change_schedule', change)
          ..reply('第六周已经调好，第五周按你说的先不停。');
      });
      await f.until(() => find.text('确认修改 2 项').evaluate().isNotEmpty);
      expect(f.store.book.active.overrides, isEmpty);
      expect(f.model.bytes, hasLength(1));
      expect(find.textContaining('等待你确认'), findsWidgets);
      final before = courses(f);

      await t.ensureVisible(find.textContaining('停课').last);
      await f.tap(find.text('停课'));
      await t.ensureVisible(find.text('确认修改 1 项'));
      await f.tap(find.text('确认修改 1 项'));
      await f.until(() => find.textContaining('已经调好').evaluate().isNotEmpty);
      expect(f.store.book.active.overrides, hasLength(1));
      expect(last(f)['status'], 'applied');
      expect(last(f)['applied'], hasLength(1));
      expect(last(f)['not_applied'].single, contains('停课'));
      expect(find.text('已应用 1 项'), findsOneWidget);

      await t.ensureVisible(find.text('撤销'));
      await f.tap(find.text('撤销'));
      await f.until(() => find.text('已撤销').evaluate().isNotEmpty);
      expect(courses(f), before);
      expect(t.takeException(), isNull);
      await settle(f);
    });

    testWidgets('立绘面对面时确认卡单独一张，改完能直接撤销', (t) async {
      LivePetController.debugLoad = () async => _StillRig();
      addTearDown(() => LivePetController.debugLoad = null);
      final f = await ask(t, pet: 'live', (f) {
        f.model
          ..replies.add(
            (res) => res.write(
              jsonEncode({
                'choices': [
                  {
                    'message': {
                      'content': '[表情:平静]我先看看课表。',
                      'tool_calls': [
                        {
                          'id': 'call-1',
                          'type': 'function',
                          'function': {
                            'name': 'change_schedule',
                            'arguments': jsonEncode(change),
                          },
                        },
                      ],
                    },
                  },
                ],
              }),
            ),
          )
          ..reply('[表情:得意]都改好啦。');
      });
      await f.until(() => find.text('确认修改 2 项').evaluate().isNotEmpty);
      // 回复来得慢时，卡片从零高度开始展开，等它停下来再点。
      await f.flush();
      expect(find.byType(ChatTimeline), findsNothing);
      expect(f.store.book.active.overrides, isEmpty);
      final before = courses(f);
      await t.ensureVisible(find.text('确认修改 2 项'));
      await f.tap(find.text('确认修改 2 项'));
      await f.until(() => find.text('都改好啦。').evaluate().isNotEmpty);
      expect(f.store.book.active.overrides, hasLength(2));
      expect(find.text('已应用 2 项'), findsOneWidget);
      expect(find.textContaining('我先看看课表'), findsNothing);
      expect(
        t.widget<LivePetScene>(find.byType(LivePetScene)).controller.face,
        PetFace.smug,
      );
      await f.flush();
      await f.tap(find.text('撤销'));
      await f.until(() => find.text('已撤销').evaluate().isNotEmpty);
      expect(courses(f), before);
      expect(t.takeException(), isNull);
      await settle(f);
    });

    testWidgets('先不改就原样不动，模型知道没有改', (t) async {
      final f = await ask(t, (f) {
        f.model
          ..tool('change_schedule', change)
          ..reply('好的，先不动。');
      });
      await f.until(() => find.text('先不改').evaluate().isNotEmpty);
      await t.ensureVisible(find.text('先不改'));
      await f.tap(find.text('先不改'));
      await f.until(() => find.textContaining('先不动').evaluate().isNotEmpty);
      expect(last(f)['status'], 'declined');
      expect(f.store.book.active.overrides, isEmpty);
      expect(find.textContaining('已应用'), findsNothing);
      expect(find.textContaining('步失败'), findsNothing);
      expect(find.text(' · 你没有同意'), findsOneWidget);
      await settle(f);
    });

    testWidgets('两次修改一起撤销', (t) async {
      final f = await ask(t, (f) {
        f.model
          ..tool('change_schedule', {
            'courses': [(change['courses']! as List).first],
          })
          ..tool('change_schedule', {
            'courses': [(change['courses']! as List).last],
          })
          ..reply('都办好了。');
      });
      final before = courses(f);
      for (var i = 0; i < 2; i++) {
        await f.until(() => find.text('确认修改 1 项').evaluate().isNotEmpty);
        await t.ensureVisible(find.text('确认修改 1 项'));
        await f.tap(find.text('确认修改 1 项'));
        await f.until(() => f.store.book.active.overrides.length == i + 1);
      }
      await f.until(() => find.text('已应用 2 项').evaluate().isNotEmpty);
      await t.ensureVisible(find.text('撤销'));
      await f.tap(find.text('撤销'));
      await f.until(() => find.text('已撤销').evaluate().isNotEmpty);
      expect(courses(f), before);
      await settle(f);
    });

    testWidgets('确认卡出现后撤销课表变更能力，即使确认也不落盘', (t) async {
      final f = await ask(t, (f) {
        f.model
          ..tool('change_schedule', change)
          ..reply('未执行');
      });
      final button = find.text('确认修改 2 项');
      await f.until(() => button.evaluate().isNotEmpty);
      final before = courses(f);
      final dynamic page = t.state(find.byType(AssistantPage));
      page.capabilityPolicy = const AiCapabilityPolicy(
        disabled: {AiCapability.proposeChanges},
      );
      await t.ensureVisible(button);
      await f.tap(button);
      await f.until(() => f.http.clients.first.closed);
      expect(courses(f), before);
      expect(f.store.book.active.overrides, isEmpty);
      await settle(f);
    });

    testWidgets('等确认时停止，不写入也不再请求', (t) async {
      final f = await ask(t, (f) => f.model.tool('change_schedule', change));
      await f.until(() => find.text('确认修改 2 项').evaluate().isNotEmpty);
      await f.tap(find.byTooltip('停止'));
      await f.until(() => find.text('确认修改 2 项').evaluate().isEmpty);
      expect(f.store.book.active.overrides, isEmpty);
      expect(f.model.bytes, hasLength(1));
      await settle(f);
    });

    for (final otherChat in [false, true]) {
      testWidgets('在${otherChat ? '其他对话' : '应用后台'}收到变更请求，回来仍可确认', (t) async {
        final gate = Completer<void>();
        final f = await ask(t, (f) {
          f.model.tool('change_schedule', change);
          final tool = f.model.replies.removeLast();
          f.model.replies.add((res) async {
            await gate.future;
            await tool(res);
          });
          f.model.reply('两项都改好了。');
        });
        final card = find.text('确认修改 2 项');
        if (otherChat) {
          await f.fresh();
        } else {
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        }
        gate.complete();
        if (otherChat) {
          await f.flush();
          expect(card, findsNothing);
          await f.select('第五周线代停课，第六周调到周二');
        } else {
          await f.until(() => card.evaluate().isNotEmpty);
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        }
        await f.until(() => card.evaluate().isNotEmpty);
        expect(f.store.book.active.overrides, isEmpty);
        await t.ensureVisible(card);
        await f.tap(card);
        await f.until(() => find.textContaining('都改好了').evaluate().isNotEmpty);
        expect(f.store.book.active.overrides, hasLength(2));
        await settle(f);
      });
    }

    testWidgets('等确认时切走再回来，确认卡还在并且能用', (t) async {
      final f = await ask(t, (f) {
        f.model
          ..tool('change_schedule', change)
          ..reply('两项都改好了。');
      });
      await f.until(() => find.text('确认修改 2 项').evaluate().isNotEmpty);
      await f.fresh();
      expect(find.text('确认修改 2 项'), findsNothing);
      expect(f.store.book.active.overrides, isEmpty);
      await f.select('第五周线代停课，第六周调到周二');
      await f.until(() => find.text('确认修改 2 项').evaluate().isNotEmpty);
      await t.ensureVisible(find.text('确认修改 2 项'));
      await f.tap(find.text('确认修改 2 项'));
      await f.until(() => find.textContaining('都改好了').evaluate().isNotEmpty);
      expect(f.store.book.active.overrides, hasLength(2));
      await settle(f);
    });

    testWidgets('等确认时课表在别处变了，不覆盖，告诉模型重新查', (t) async {
      final f = await ask(t, (f) {
        f.model
          ..tool('change_schedule', change)
          ..reply('课表刚变过，我重新看看。');
      });
      await f.until(() => find.text('确认修改 2 项').evaluate().isNotEmpty);
      await t.runAsync(() => f.store.change((b) => b.active.name = '改过名字'));
      await f.flush();
      // 卡片按过期处理，只能放弃。
      expect(find.text('课表已变化，请重新生成'), findsOneWidget);
      await t.ensureVisible(find.text('先不改'));
      await f.tap(find.text('先不改'));
      await f.until(() => find.textContaining('重新看看').evaluate().isNotEmpty);
      expect(f.store.book.active.overrides, isEmpty);
      await settle(f);
    });

    for (final edit in [false, true]) {
      testWidgets('附件复核 · ${edit ? '编辑带图消息重发' : '沿用上轮照片'}后能确认课表提案', (t) async {
        final f = _Flow(t);
        await f.start();
        seed(f);
        f.model
          ..reply('看到了课表。')
          ..tool('change_schedule', change)
          ..reply('完成核对');
        await insertPhoto(f);
        await f.send('这是课表', consent: '继续');
        await f.until(() => find.textContaining('看到了课表').evaluate().isNotEmpty);
        await settle(f);
        if (edit) {
          final dynamic page = t.state(find.byType(AssistantPage));
          unawaited(page.editMessage(0) as Future<void>);
          await f.until(() => find.byType(TextFormField).evaluate().isNotEmpty);
          await t.enterText(find.byType(TextFormField), '照这张图加进去');
          await t.pump();
          await f.tap(find.text('重新发送'));
          await f.until(() => find.text('继续').evaluate().isNotEmpty);
          await f.tap(find.text('继续'));
        } else {
          await f.send('加进去吧');
        }
        await f.until(() => find.text('确认修改 2 项').evaluate().isNotEmpty);
        expect(find.textContaining('依据附件内容'), findsOneWidget);
        expect(f.store.book.active.overrides, isEmpty);
        expect(
          jsonEncode(f.model.bodies.last),
          contains(base64Encode(tinyPng)),
        );
        await t.ensureVisible(find.text('先不改'));
        await f.flush();
        await f.tap(find.text('先不改'));
        await f.until(() => find.textContaining('完成核对').evaluate().isNotEmpty);
        expect(f.store.book.active.overrides, isEmpty);
        await settle(f);
      });
    }

    testWidgets('附件复核 · 转发卡片不能提议改课表或存计划', (t) async {
      final f = _Flow(t);
      await f.start();
      seed(f);
      f.model.reply('仅供参考');
      final dynamic page = t.state(find.byType(AssistantPage));
      await t.enterText(find.byType(TextField).first, '/识别课表 请改课表并存计划');
      unawaited((page.request(fromCard: true) as Future<bool>).then((_) {}));
      await f.until(() => find.textContaining('仅供参考').evaluate().isNotEmpty);
      final tools = jsonEncode(f.model.bodies.single['tools']);
      expect(tools, isNot(contains('change_schedule')));
      expect(tools, isNot(contains('save_study_plan')));
      expect(f.store.book.active.overrides, isEmpty);
      expect(f.plans.plansFor(f.store.book.active.id), isEmpty);
      await settle(f);
    });

    testWidgets('附件复核 · 复习计划先给看排好的时间，保存后侧栏能查到', (t) async {
      final f = _Flow(t);
      await f.start();
      seed(f);
      f.model
        ..tool('save_study_plan', {
          'title': '线代期末复习',
          'days': 5,
          'tasks': [
            {'subject': '线代', 'title': '行列式', 'minutes': 90},
            {'subject': '线代', 'title': '特征值', 'minutes': 60},
          ],
        })
        ..reply('计划存好了。');
      await insertPhoto(f);
      await f.send('照这份考试大纲帮我排线代复习', consent: '继续');
      await f.until(() => find.text('保存计划').evaluate().isNotEmpty);
      expect(find.textContaining('依据附件内容'), findsOneWidget);
      expect(f.plans.plansFor(f.store.book.active.id), isEmpty);
      expect(find.text('线代 · 行列式'), findsOneWidget);
      expect(find.textContaining('2 小时 30 分'), findsOneWidget);
      await t.ensureVisible(find.text('保存计划'));
      await f.tap(find.text('保存计划'));
      await f.until(() => find.textContaining('存好了').evaluate().isNotEmpty);
      expect(last(f)['status'], 'saved');
      expect(last(f)['tasks'], hasLength(2));
      expect(f.plans.plansFor(f.store.book.active.id), hasLength(1));
      expect(t.takeException(), isNull);
      await settle(f);
    });
  }, skip: !aiBuiltinEnabled);

  testWidgets('首轮切走立即落盘并可搜索，后台完成只写回原对话', (t) async {
    final f = _Flow(t);
    await f.start();
    const q = '讲一下月相变化';
    await f.send(q);
    await f.select('已有对话');
    expect(find.text('历史回答'), findsOneWidget);
    final saved = (await f.read()).singleWhere((s) => s.id != f.history.id);
    expect(saved.messages.first['content'], q);
    expect(saved.messages.first['failed'], isTrue);
    await f.sidebar();
    expect(find.text(q), findsOneWidget);
    await f.tap(find.byTooltip('搜索对话'));
    await t.enterText(find.byType(CupertinoSearchTextField), '月相');
    await t.pump();
    expect(find.text(q), findsOneWidget);
    expect(
      find.descendant(of: find.byType(ListView), matching: find.text('已有对话')),
      findsNothing,
    );
    await f.finish(0, '太阳照亮月球的一半。');
    final rows = await f.read();
    final original = rows.singleWhere((s) => s.id == saved.id);
    expect(original.messages.map((m) => m['content']), [q, '太阳照亮月球的一半。']);
    expect(
      rows.singleWhere((s) => s.id == f.history.id).messages,
      f.history.messages,
    );
    await f.tap(find.text(q));
    expect(find.textContaining('太阳照亮月球的一半'), findsWidgets);
  });

  testWidgets('旧对话点新对话后保留历史与问题，切回读取完整回答', (t) async {
    final f = _Flow(t);
    await f.start();
    await f.select('已有对话');
    await f.send('继续讲讲海浪');
    await f.fresh();
    final interrupted = (await f.read()).single;
    expect(interrupted.messages[2]['content'], '继续讲讲海浪');
    await f.finish(0, '海浪由风引起。');
    expect(find.textContaining('海浪由风引起'), findsNothing);
    await f.select('已有对话');
    expect(find.textContaining('海浪由风引起'), findsWidgets);
    expect((await f.read()).single.messages.map((m) => m['content']), [
      '历史问题',
      '历史回答',
      '继续讲讲海浪',
      '海浪由风引起。',
    ]);
  });

  testWidgets('深色窄屏长问题切走后暂停并置顶，恢复点和最终回答都保留', (t) async {
    final f = _Flow(t);
    await f.start(recovery: true);
    t.view.physicalSize = const Size(340, 800);
    await f.mount(brightness: Brightness.dark);
    final q = '请讲讲月亮的变化。' * 10;
    final title = q.substring(0, 24);
    await f.send(q);
    await f.fresh();
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      t.binding.handleAppLifecycleStateChanged(state);
    }
    await f.sidebar();
    await t.longPress(find.text(title));
    await f.flush();
    await f.tap(find.text('置顶'));
    final copy = (await f.read()).singleWhere((s) => s.id != f.history.id);
    expect(copy.pinned, isTrue);
    expect(copy.pendingTask?['text'], q);
    expect(copy.messages.first['content'], q);
    await f.finish(0, '从新月到满月。');
    await f.tap(find.text(title));
    expect(find.textContaining('从新月到满月'), findsWidgets);
    final done = (await f.read()).singleWhere((s) => s.id == copy.id);
    expect(done.pinned, isTrue);
    expect(done.pendingTask, isNull);
    expect(done.messages.map((m) => m['content']), [q, '从新月到满月。']);
  });

  testWidgets('后台和前台各计一次预算，允许互切，第三个对话等待', (t) async {
    final f = _Flow(t);
    await f.start();
    await f.send('甲的问题');
    await f.select('已有对话');
    await f.send('乙的问题');
    expect(f.http.clients, hasLength(2));
    expect(f.http.clients.every((c) => !c.closed), isTrue);
    expect(jsonEncode(f.model.bodies[1]), isNot(contains('甲的问题')));
    await f.fresh();
    expect(find.text('乙的问题'), findsOneWidget);
    expect(find.byTooltip('停止'), findsOneWidget);
    await f.select('甲的问题');
    expect(find.byTooltip('停止'), findsOneWidget);
    await f.finish(1, '乙的回答');
    expect(find.textContaining('乙的回答'), findsNothing);
    expect(find.byTooltip('停止'), findsOneWidget);
    await f.finish(0, '甲的回答');
    final rows = await f.read();
    expect(rows, hasLength(2));
    for (final row in rows) {
      final who = row.id == f.history.id ? '乙' : '甲';
      expect(row.messages.last['runMetrics']['modelRequests'], 1);
      expect(row.messages.last['content'], '$who的回答');
      expect(row.messages[row.messages.length - 2]['content'], '$who的问题');
    }
  });

  testWidgets('后台流式正文和推理不串入当前页，切回才显示进度', (t) async {
    final f = _Flow(t);
    await f.start();
    const q = '讲讲月食';
    const reasoning = '先判断三个天体的位置';
    const intro = '月食出现时，';
    const body = '月球进入地球的影子';
    const foreground = '海风吹向陆地';
    final progress = find.byKey(const ValueKey('agent-progress'));
    final background = await f.openStream(q);
    await f.select('已有对话');
    await f.delta(background, {'reasoning_content': reasoning});
    expect(find.text('历史回答'), findsOneWidget);
    expect(find.textContaining(reasoning), findsNothing);
    expect(progress, findsNothing);
    expect(find.byTooltip('停止'), findsNothing);
    await f.delta(background, {'content': intro});
    expect(find.textContaining(intro), findsNothing);
    expect(progress, findsNothing);
    expect(find.byTooltip('停止'), findsNothing);

    // 空闲页不构建流式区域。让前台也开始回复，才能看到进度被覆盖的问题。
    await f.stream(foreground, question: '讲讲海风');
    // 前台只有正文，没有可展开的步骤。
    expect(t.getSemantics(progress).flagsCollection.isButton, isFalse);
    await f.delta(background, {'content': body});
    expect(find.textContaining(body), findsNothing);
    expect(find.textContaining(reasoning), findsNothing);
    expect(find.textContaining(foreground), findsWidgets);
    await f.finish(1, '结束前台回复');
    expect(progress, findsNothing);
    expect(find.byTooltip('停止'), findsNothing);
    expect(find.textContaining(body), findsNothing);

    await f.select(q);
    expect(find.textContaining('$intro$body'), findsWidgets);
    expect(find.textContaining(foreground), findsNothing);
    expect(find.byTooltip('停止'), findsOneWidget);
    await f.tap(progress);
    expect(find.textContaining(reasoning), findsOneWidget);
    await f.finish(0, '结束后台回复');
  });

  for (final stop in [true, false]) {
    testWidgets('A5 只列清单后${stop ? "主动停止" : "回复失败并重开"}，未完项不再转圈', (t) async {
      final f = _Flow(t);
      await f.start();
      const q = '讲讲植物的分类';
      const title = '归纳每一种植物的典型特征并列出容易混淆的地方';
      final answer = f.model.replies.first;
      f.model.replies.clear();
      f.model
        ..tool('plan_steps', {
          'steps': [
            {'title': '选择类别', 'status': 'done'},
            {'title': title, 'status': 'doing'},
            {'title': '补充例子', 'status': 'todo'},
          ],
        })
        ..replies.add(answer);
      await f.send(q);
      await f.until(() => f.model.bytes.length == 2);
      await f.until(() => find.text(title).evaluate().isNotEmpty);
      expect(find.textContaining('停止时未完成'), findsNothing);
      if (stop) await f.tap(find.byTooltip('停止'));
      await f.finish(0, stop ? '不应显示迟到的回答' : '');
      if (!stop) {
        final saved = (await f.read()).singleWhere((s) => s.id != f.history.id);
        expect(saved.messages.last['failed'], isTrue);
        await f.fresh();
        await f.select(saved.title);
      }

      expect(find.text('先做到这里'), findsNothing);
      final header = find.byKey(const ValueKey('saved-progress'));
      expect(header, findsOneWidget);
      await f.tap(header);
      expect(find.textContaining(title), findsOneWidget);
      expect(find.textContaining('停止时未完成'), findsOneWidget);
      expect(find.text('选择类别'), findsOneWidget);
      expect(find.text('补充例子'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.textContaining('迟到的回答'), findsNothing);
      expect(f.model.bytes, hasLength(2));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('切走重读保留已接收的正文，切回能继续显示和停止', (t) async {
    final f = _Flow(t);
    await f.start();
    await f.stream('已接收的星光');
    await f.fresh();
    final saved = (await f.read()).singleWhere((s) => s.id != f.history.id);
    expect(saved.messages.first['content'], '谈谈星空');
    expect(saved.messages.last['content'], contains('已接收的星光'));
    await f.select('谈谈星空');
    expect(find.textContaining('已接收的星光'), findsWidgets);
    ErrorLog.instance.clear();
    await f.tap(find.byTooltip('停止'));
    expect(f.http.clients.single.closed, isTrue);
    expect(find.text('已停止'), findsOneWidget);
    final question = find.text('谈谈星空');
    expect(question, findsNWidgets(2));
    expect(
      find.descendant(of: find.byType(ChatTimeline), matching: question),
      findsOneWidget,
    );
    expect(
      find.descendant(of: find.byType(AiGlass), matching: question),
      findsOneWidget,
    );
    await f.finish(0, '忽略迟到回答');
    expect(ErrorLog.instance.entries, isEmpty, reason: '自己停的不是错误');
    expect(find.textContaining('忽略迟到回答'), findsNothing);
    // 网络关闭时停止副本可能还在写。等写队列排空，重开核对后才清理目录。
    final stopped = (await f.read()).singleWhere((s) => s.id == saved.id);
    expect(stopped.messages.last['content'], contains('已接收的星光'));
    expect(jsonEncode(stopped.toJson()), isNot(contains('忽略迟到回答')));
  });

  for (final responses in [false, true]) {
    for (final resuming in [false, true]) {
      testWidgets('后台流式超时保存问题和已接收的正文 responses=$responses 续写中=$resuming', (
        t,
      ) async {
        final f = _Flow(t);
        await f.start(responses: responses);
        await f.stream('收到的正文');
        await f.fresh();
        ErrorLog.instance.clear();
        if (resuming) {
          await t.pump(const Duration(seconds: 61));
          await f.until(() => f.model.bytes.length == 2);
          await t.pump(const Duration(seconds: 120));
        } else {
          await t.pump(const Duration(seconds: 181));
        }
        await f.until(() => f.http.clients.single.closed);
        await f.flush();
        expect(ErrorLog.instance.entries, isEmpty);
        expect(f.http.clients.single.closed, isTrue);
        final row = (await f.read()).singleWhere((s) => s.id != f.history.id);
        expect(row.messages.first['content'], '谈谈星空');
        expect(row.messages.last['content'], '收到的正文');
        expect(
          row.originalHistory().historyRows().last.row['content'],
          allOf(contains('收到的正文'), contains('这一轮中断，内容未写完')),
        );
        expect(row.inHistory(1), isFalse);
        expect(row.messages.last['activities'], contains('回复中断，已保留收到的正文'));
        expect(row.messages.last['failed'], isNot(isTrue));
        expect(find.textContaining('超时'), findsNothing);
        expect(find.textContaining('已保留收到的正文'), findsNothing);
        for (final answer in f.answers) {
          answer.complete('迟到片段');
        }
        await f.flush();
        expect(f.model.bytes, hasLength(resuming ? 2 : 1));
        expect(
          (await f.read()).singleWhere((s) => s.id == row.id).messages,
          row.messages,
        );
      });
    }
  }

  testWidgets('合流 后台图解停滞续写到期，公式尾文只写回原对话且迟到补写无效', (t) async {
    final f = _Flow(t);
    await f.start();
    const question = '解释图中读数';
    const intro = '图 1，点击按钮。';
    const tail = '若 x < 3，则 y = {a + b}。';
    const draft = '$intro\n```guga\n<metric label="读数" value={2}/>\n$tail';
    final response = await f.openStream(question);
    await f.delta(response, {'content': draft});
    await f.fresh();
    await t.pump(const Duration(seconds: 61));
    await f.until(() => f.model.bytes.length == 2);
    final rows = f.model.bodies.last['messages'] as List;
    expect(
      rows.where((row) => row['role'] == 'assistant').single['content'],
      draft,
    );
    await t.pump(const Duration(seconds: 120));
    await f.until(() => f.http.clients.single.closed);
    await f.flush();
    final row = (await f.read()).singleWhere((s) => s.id != f.history.id);
    expect(row.messages.first['content'], question);
    expect(row.messages.last['content'], '$intro\n${failedFigure()}\n$tail');
    expect(row.messages.last['activities'], contains('回复中断，已保留收到的正文'));
    expect(row.messages.last['failed'], isNot(isTrue));
    expect(find.textContaining(tail), findsNothing);
    expect(find.text('图解暂时无法显示'), findsNothing);
    for (final answer in f.answers) {
      answer.complete('```\n迟到正文');
    }
    await f.flush();
    expect(f.model.bytes, hasLength(2));
    expect(
      (await f.read()).singleWhere((s) => s.id == row.id).messages,
      row.messages,
    );
  });

  testWidgets('后台课表提案不进入待应用列表，切回点按过期提示不改课表', (t) async {
    final f = _Flow(t);
    await f.start();
    final before = jsonEncode(f.store.book.active.toJson());
    final revision = f.store.revision;
    const q = '识别课表和考试通知，新增语言实践课程';
    await f.send(q);
    await f.select('已有对话');
    await f.finish(
      0,
      '请确认。\n```json\n{"courses":[{"name":"语言实践","date":"2027-05-03","start_section":1,"end_section":2}]}\n```',
    );
    expect(find.textContaining('课表变动'), findsNothing);
    expect(find.textContaining('原提案已过期'), findsNothing);
    final saved = (await f.read()).singleWhere((s) => s.id != f.history.id);
    expect(
      saved.messages.last['status'],
      '待确认',
      reason: saved.messages.last.toString(),
    );
    // 切换对话会清空这三张表，切回前就要检查后台回复没有注册提案。
    final dynamic page = t.state(find.byType(AssistantPage));
    expect(page.pending, isEmpty);
    expect(page.checked, isEmpty);
    expect(page.stamps, isEmpty);
    await f.select(q);
    expect(page.pending, isEmpty);
    final expired = find.textContaining('原提案已过期');
    expect(expired, findsOneWidget);
    expect(find.textContaining(RegExp(r'^应用')), findsNothing);
    await f.tap(expired);
    expect(expired, findsOneWidget);
    expect(f.store.revision, revision);
    expect(jsonEncode(f.store.book.active.toJson()), before);
  });

  testWidgets('后台工具提出记忆变更，当前对话不弹卡，原对话只留过期提示', (t) async {
    final f = _Flow(t);
    await f.start(manualOnly: true);
    const q = '记住，我喜欢简洁回答。';
    f.model.tool('update_memory', {
      'operations': [
        {
          'op': 'add',
          'category': 'preference',
          'text': '我喜欢简洁回答',
          'evidence': '我喜欢简洁回答',
        },
      ],
    });
    final tool = f.model.replies.removeLast();
    f.model.replies[0] = (res) async {
      await f.answers.first.future;
      await tool(res);
    };
    await f.send(q);
    await f.fresh();
    f.answers.first.complete('放行工具调用');
    await f.until(() => f.model.bytes.length == 2);
    f.answers.last.complete('请确认。');
    await f.until(() => f.http.clients.first.closed);
    expect(find.text('确认变更'), findsNothing);
    await f.select(q);
    expect(find.textContaining('原提案已过期'), findsOneWidget);
    expect(find.textContaining('等待你确认'), findsNothing);
    expect(find.text('确认变更'), findsNothing);
    expect(
      await t.runAsync(
        () => MemoryStore(
          root: f.memory.root,
          keyProvider: f.memory.keyProvider,
        ).load(),
      ),
      isEmpty,
    );
  });

  for (final leave in [false, true]) {
    testWidgets('会话归属 · 记忆确认写入期间切换会话=$leave，同一按钮重复点击不重放', (t) async {
      final f = _Flow(t);
      await f.start(manualOnly: true);
      const preference = '我喜欢简洁回答';
      f.model.tool('update_memory', {
        'operations': [
          {
            'op': 'add',
            'category': 'preference',
            'text': preference,
            'evidence': preference,
          },
        ],
      });
      f.model.replies.insert(0, f.model.replies.removeLast());
      await f.send('记住，$preference。');
      await f.until(() => f.model.bytes.length == 2);
      await f.finish(0, '请确认。');
      await f.read();
      final button = find.widgetWithText(TextButton, '确认变更');
      final stale = t.widget<TextButton>(button).onPressed!;
      final blocked = f.nextMemoryKey = Completer<List<int>>();
      addTearDown(() {
        if (!blocked.isCompleted) blocked.complete(f._key());
      });
      await f.tap(button);
      await f.until(() => f.nextMemoryKey == null);
      if (leave) await f.fresh();
      stale();
      blocked.complete(f._key());
      var drained = false;
      unawaited(f.memory.load().then((_) => drained = true));
      await f.until(() => drained);
      final records = await t.runAsync(
        () => MemoryStore(root: f.memory.root, keyProvider: f._key).load(),
      );
      expect(records!.map((m) => m.text), leave ? isEmpty : [preference]);
      final saved = (await f.read()).singleWhere((s) => s.id != f.history.id);
      expect(saved.messages.last['pendingMemory'], leave ? isTrue : isNull);
      expect(find.text('确认变更'), findsNothing);
      expect(f.model.bytes, hasLength(2));
    });
  }

  testWidgets('会话归属 · 收回读取能力时已展开与重新打开的记忆引用都要失效', (t) async {
    final f = _Flow(t);
    await f.start(manualOnly: true);
    const marker = '只在本机保存的柠檬书签';
    final item = MemoryItem.create(
      category: MemoryCategory.preference,
      text: marker,
      pinned: true,
      source: MemorySource.manual,
    );
    f.history.messages.last['memories'] = [
      {'id': item.id, 'category': item.category.title},
    ];
    var ready = false;
    unawaited(
      f.memory
          .update(item)
          .then((_) => f.disk.save(f.history))
          .then((_) => ready = true),
    );
    await f.until(() => ready);
    await f.select('记忆');
    await f.until(() => find.text(marker).evaluate().isNotEmpty);
    await t.binding.handlePopRoute();
    await f.flush();
    await f.select(f.history.title);
    final summary = find.text('已完成 · 引用了 1 条记忆');
    await f.tap(summary);
    expect(find.textContaining(marker), findsOneWidget);
    await f.sidebar();
    await f.tap(find.byTooltip('配置'));
    await t.ensureVisible(find.text('能力权限'));
    await f.tap(find.text('能力权限'));
    final toggle = find.byType(IosSwitch).at(AiCapability.readMemory.index);
    await t.ensureVisible(toggle);
    await f.tap(toggle);
    await f.until(() => !t.widget<IosSwitch>(toggle).value);
    for (var i = 0; i < 2; i++) {
      await t.binding.handlePopRoute();
      await f.flush();
    }
    expect(find.textContaining(marker), findsNothing);
    expect(find.textContaining('已删除或不可访问的记忆'), findsOneWidget);
    await f.fresh();
    await f.select(f.history.title);
    await f.tap(summary);
    expect(find.textContaining(marker), findsNothing);
    f.model.tool('search_context', {
      'query': '柠檬',
      'sources': ['memory'],
    });
    f.model.replies.insert(0, f.model.replies.removeLast());
    await f.send('只看这条消息');
    await f.until(() => f.model.bytes.length == 2);
    for (final bytes in f.model.bytes) {
      expect(utf8.decode(bytes), isNot(contains(marker)));
    }
    final tools = f.model.bodies.first['tools'] as List;
    final functions = tools.map((tool) => tool['function']);
    final offered = functions.map((tool) => tool['name']);
    expect(offered, isNot(contains('get_memory')));
    expect(offered, isNot(contains('read_memory_path')));
    final lookup = functions.singleWhere(
      (tool) => tool['name'] == 'search_context',
    );
    final sources =
        lookup['parameters']['properties']['sources']['items']['enum'];
    expect(sources, contains('history'));
    expect(sources, isNot(contains('memory')));
    final messages = f.model.bodies.last['messages'] as List;
    final reply = messages.singleWhere((row) => row['role'] == 'tool');
    expect(jsonDecode(reply['content'])['error'], isNotEmpty);
    await f.finish(0, '收到');
    final saved = (await f.read()).singleWhere((s) => s.id == f.history.id);
    expect(jsonEncode(saved.messages), isNot(contains(marker)));
  });

  testWidgets('会话归属 · 切回原对话再关闭记忆，下一轮不覆盖中断问题或误报人工停止', (t) async {
    final f = _Flow(t);
    await f.start(manualOnly: true, recovery: true);
    await f.select(f.history.title);
    const question = '给我想两个练习。';
    final response = await f.openStream(question);
    await f.fresh();
    await f.select(f.history.title);
    const partial = '尚未完成的练习说明';
    await f.delta(response, {'content': partial});
    expect(find.textContaining(partial), findsWidgets);
    await f.select('记忆');
    final memory = t.widget<MemoryPage>(find.byType(MemoryPage));
    memory.onMemoryEnabledChanged!(false);
    await t.binding.handlePopRoute();
    await f.finish(0, '');
    final interrupted = (await f.read()).single;
    expect(interrupted.pendingTask, isNull);
    expect(interrupted.messages[2]['content'], question);
    expect(interrupted.messages.last['stopped'], isNot(isTrue));
    expect(jsonEncode(interrupted.toJson()), isNot(contains(partial)));
    await f.send('接着聊。');
    final packet = utf8.decode(f.model.bytes.last);
    await f.finish(1, '收到。');
    final saved = (await f.read()).single;
    expect(saved.messages.take(4), interrupted.messages);
    expect(saved.messages.last['content'], '收到。');
    expect(packet, contains(question));
    expect(packet, contains('这一轮中断，内容未写完'));
    expect(packet, isNot(contains(partial)));
  });

  for (final revoke in [false, true]) {
    testWidgets('会话归属 · 保持原会话，应用暂停时完成，恢复后提交前关闭记忆=$revoke', (t) async {
      final f = _Flow(t);
      await f.start(manualOnly: true);
      await insertPhoto(f);
      const question = '这幅图画了什么';
      const tail = '应用暂停期间才收到的图像描述';
      final response = await f.openStream(question, consent: '继续');
      await f.select('记忆');
      final memory = t.widget<MemoryPage>(find.byType(MemoryPage));
      f.pause();
      await f.read();
      await f.delta(response, {'content': tail});
      final blocked = await f.holdSave('');
      f.resume();
      if (revoke) memory.onMemoryEnabledChanged!(false);
      blocked.complete(f.disk.root!);
      final saved = (await f.read()).singleWhere((s) => s.id != f.history.id);
      await t.binding.handlePopRoute();
      await f.flush();
      expect(saved.messages.first['content'], question);
      expect(
        {
          '磁盘': jsonEncode(saved.toJson()).contains(tail),
          '页面': find.textContaining(tail).evaluate().isNotEmpty,
          '中断': saved.messages.last['failed'] == true,
        },
        {'磁盘': !revoke, '页面': !revoke, '中断': revoke},
      );
    });
  }

  for (final displayed in [false, true]) {
    testWidgets('会话归属 · 应用恢复后再次暂停，图片回复只保存已展示的进度，已绘制=$displayed', (t) async {
      final f = _Flow(t);
      await f.start();
      await insertPhoto(f);
      const question = '说说图片中的布局';
      const intro = '先从画面左侧看。';
      const tail = '仅在暂停期间收到的右侧细节';
      final response = await f.openStream(question, consent: '继续');
      await f.delta(response, {'content': intro});
      expect(find.textContaining(intro), findsWidgets);
      f.pause();
      await f.read();
      await f.delta(response, {'content': tail});
      f.resume();
      if (displayed) {
        await f.until(() => find.textContaining(tail).evaluate().isNotEmpty);
      }
      f.pause();
      f.resume();
      final snapshot = (await f.read()).singleWhere(
        (s) => s.id != f.history.id,
      );
      await f.until(() => find.textContaining(tail).evaluate().isNotEmpty);
      await f.tap(find.byTooltip('停止'));
      await f.finish(0, '');
      final stopped = (await f.read()).singleWhere((s) => s.id == snapshot.id);
      expect(stopped.messages.last['stopped'], isTrue);
      expect(stopped.messages.last['content'], '$intro$tail');
      expect(snapshot.messages.first['content'], question);
      expect(
        snapshot.messages.last['content'],
        displayed ? '$intro$tail' : intro,
      );
    });
  }

  for (final bound in [true, false]) {
    testWidgets('会话归属 · 缺少隐私标记的旧图追问，后台暂停时按数据绑定保护正文=$bound', (t) async {
      final f = _Flow(t);
      await f.start(recovery: true);
      final data = FigureData()..add('file_table', [4729, '隐藏的表格列']);
      final chart = bound
          ? '<text>读数{file_table[0]}</text>'
          : '<text>读数4729</text>';
      f.history.messages.last.addAll({
        'uiLanguage': 'v2',
        'content': data.bind('```guga\n$chart\n```'),
      });
      var saved = false;
      unawaited(f.disk.save(f.history).then((_) => saved = true));
      await f.until(() => saved);
      await f.select(f.history.title);
      const question = '说说上图的读数。';
      final response = await f.openStream(question);
      final packet = utf8.decode(f.model.bytes.single);
      expect(packet, contains('读数4729'));
      expect(packet, isNot(contains('隐藏的表格列')));
      await f.fresh();
      const partial = '切走以后收到的读数说明';
      await f.delta(response, {'content': partial});
      expect(find.textContaining(partial), findsNothing);
      f.pause();
      f.resume();
      final snapshot = (await f.read()).single;
      expect(
        snapshot.messages[1]['content'],
        f.history.messages.last['content'],
      );
      expect(snapshot.messages[2]['content'], question);
      expect(snapshot.pendingTask?['text'], question);
      await f.finish(0, '');
      final completed = (await f.read()).single;
      expect(completed.messages.last['content'], partial);
      expect(completed.pendingTask, isNull);
      expect(jsonEncode(snapshot.toJson()).contains(partial), !bound);
    });
  }

  testWidgets('会话归属 · 后台图片回答写入期间撤权，重开只保留原问题与中断记录', (t) async {
    final f = _Flow(t);
    await f.start(manualOnly: true);
    await f.select('记忆');
    final memory = t.widget<MemoryPage>(find.byType(MemoryPage));
    await t.binding.handlePopRoute();
    await f.flush();
    await insertPhoto(f);
    await f.send('看这张图片', consent: '继续');
    expect(utf8.decode(f.model.bytes.single), contains(base64Encode(tinyPng)));
    await f.fresh();
    final before = (await f.read()).singleWhere((s) => s.id != f.history.id);
    const late = '旧回答不应提交到原会话';
    final blocked = await f.holdSave(late);
    memory.consents!.revokeAll();
    memory.onConsentsChanged!();
    blocked.complete(f.disk.root!);
    final after = (await f.read()).singleWhere((s) => s.id == before.id);
    expect(jsonEncode(after.messages), isNot(contains(late)));
    expect(after.messages, before.messages);
    expect(f.model.bytes, hasLength(1));
  });

  for (final action in ['保留授权', '撤销服务商授权', '关闭记忆']) {
    testWidgets('会话归属 · 暂停保存流式进度、恢复后最终写盘时$action，重开与复制只见有效记录', (t) async {
      final f = _Flow(t);
      await f.start(manualOnly: true);
      final revoked = action != '保留授权';
      const marker = '偏好银杉书签与浅绿纸张';
      final item = MemoryItem.create(
        category: MemoryCategory.preference,
        text: marker,
        pinned: true,
        source: MemorySource.manual,
      );
      var ready = false;
      unawaited(f.memory.update(item).then((_) => ready = true));
      await f.until(() => ready);
      // 取真实授权变更回调，最终写入被阻塞期间不再通过侧栏排队读盘。
      await f.select('记忆');
      await f.until(() => find.text(marker).evaluate().isNotEmpty);
      final memory = t.widget<MemoryPage>(find.byType(MemoryPage));
      await t.binding.handlePopRoute();
      await f.flush();
      await f.select(f.history.title);
      const question = '按我的阅读偏好推荐一种装帧。';
      const intro = '这里有个建议。';
      const tail = '这是最终稿。';
      final stream = await f.openStream(question);
      expect(utf8.decode(f.model.bytes.single), contains(marker));
      await f.delta(stream, {'content': intro});
      await f.until(() => find.textContaining(intro).evaluate().isNotEmpty);
      await f.fresh();
      await f.read();
      await f.delta(stream, {'content': marker});
      expect(find.textContaining(marker), findsNothing);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        t.binding.handleAppLifecycleStateChanged(state);
      }
      final interrupted = (await f.read()).single;
      expect(interrupted.messages.last['failed'], isTrue);
      expect(jsonEncode(interrupted.toJson()), isNot(contains(marker)));
      expect(interrupted.messages.take(2), f.history.messages);
      expect(interrupted.messages[2]['content'], question);
      await f.delta(stream, {'content': tail});
      final blocked = await f.holdSave('');
      if (action == '关闭记忆') {
        memory.onMemoryEnabledChanged!(false);
      } else if (action == '撤销服务商授权') {
        memory.consents!.revokeAll();
        memory.onConsentsChanged!();
      }
      blocked.complete(f.disk.root!);
      final committed = (await f.read()).single;
      expect(committed.id, f.history.id);
      expect(committed.messages.take(2), f.history.messages);
      expect(committed.messages[2]['content'], question);
      expect(committed.messages.last['failed'] == true, revoked);
      expect(jsonEncode(committed.toJson()).contains(tail), !revoked);
      await t.pumpWidget(const SizedBox.shrink());
      await f.flush();
      await f.mount(reopenStores: true);
      await f.flush();
      await f.select(f.history.title);
      expect(find.text('历史回答'), findsOneWidget);
      final visible = find.textContaining(marker).evaluate().isNotEmpty;
      final messenger = t.binding.defaultBinaryMessenger;
      String? copied;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final copies = find.byTooltip('复制回答');
      await t.ensureVisible(copies.first);
      await f.tap(copies.first);
      expect(copied, '历史回答');
      copied = null;
      final copy = copies.last;
      await t.ensureVisible(copy);
      await f.tap(copy);
      expect(copied, isNotNull);
      await f.send(
        '只看仍可用的对话记录',
        consent: action == '撤销服务商授权' ? '不允许，继续无记忆对话' : null,
      );
      expect(f.model.bytes, hasLength(2));
      final packet = utf8.decode(f.model.bytes.last);
      await f.finish(1, '收到。');
      final dynamic page = t.state(find.byType(AssistantPage));
      final storage = page.storage as ChatStorage;
      var written = false;
      unawaited(storage.list(null).then((_) => written = true));
      await f.until(() => written);
      expect(
        {
          '历史': jsonEncode(committed.toJson()).contains(marker),
          '重开': visible,
          '复制': copied!.contains(marker),
          '后续请求': packet.contains(marker),
        },
        {'历史': !revoked, '重开': !revoked, '复制': !revoked, '后续请求': !revoked},
      );
    });
  }

  Future<void> revokeProvider(_Flow f) async {
    final t = f.t;
    await f.select('记忆');
    final options = find.byKey(const ValueKey('memory-options')).hitTestable();
    await f.until(
      () =>
          options.evaluate().isNotEmpty &&
          t.widget<IconButton>(options).onPressed != null,
    );
    await f.tap(options);
    await t.ensureVisible(find.text('重置服务商记忆授权'));
    await f.tap(find.text('重置服务商记忆授权'));
    await f.tap(find.text('重置授权'));
  }

  testWidgets('会话归属 · 后台流式图片回答撤权后不再保存未展示的正文、思考或回执', (t) async {
    final f = _Flow(t);
    await f.start(manualOnly: true, recovery: true);
    await insertPhoto(f);
    const question = '描述这张小图';
    final response = await f.openStream(question, consent: '继续');
    expect(utf8.decode(f.model.bytes.single), contains(base64Encode(tinyPng)));
    await f.fresh();
    final before = (await f.read()).singleWhere((s) => s.id != f.history.id);
    const marker = '只在后台收到的图片材料';
    await f.delta(response, {'reasoning_content': '推理$marker'});
    await f.delta(response, {'content': '正文$marker'});
    expect(find.textContaining(marker), findsNothing);
    await revokeProvider(f);
    await f.until(() => f.http.clients.single.closed);
    await f.finish(0, '');
    final after = (await f.read()).singleWhere((s) => s.id == before.id);
    expect(after.messages.first['content'], question);
    expect(after.messages.last['failed'], isTrue);
    expect(after.pendingTask, isNull);
    expect(jsonEncode(after.toJson()), isNot(contains(marker)));
    expect(after.messages.last['stopped'], isNot(isTrue));
    expect(after.context.last['content'], contains('这一轮中断，内容未写完'));
    expect(f.model.bytes, hasLength(1));
  });

  for (final revoke in [true, false]) {
    testWidgets('会话归属 · 图片切会话、撤权=$revoke、换服务商、删除后重启，迟到工具调用失效', (t) async {
      final f = _Flow(t);
      await f.start(manualOnly: true, referenceChats: true, recovery: true);
      const old = '旧会话专属的琥珀色小图';
      const next = 'https://other-model.invalid';
      const question = '沚环每转半周落一格。只说怎样判断方向，不要计算。';
      const answer = '先选定观察面，再记录每半周落格的方向。';
      f.model.tool('calculate', {
        'expr': {
          'op': 'add',
          'args': [112233, 7],
        },
      });
      final late = f.model.replies.removeLast();
      var delivered = false;
      f.model.replies[0] = (res) async {
        await f.answers.first.future;
        await late(res);
        delivered = true;
      };
      await insertPhoto(f);
      await f.send(old, consent: '继续');
      final encoded = base64Encode(tinyPng);
      expect(
        utf8.decode(f.model.bytes.single),
        allOf(contains(old), contains(encoded)),
      );
      await f.fresh();
      final prior = (await f.read()).singleWhere((s) => s.id != f.history.id);
      final imageId = prior.messages.first['images'].single['id'] as String;
      expect(await t.runAsync(() => f.reopen().readImage(imageId)), tinyPng);
      if (revoke) {
        await revokeProvider(f);
        await f.until(() => f.http.clients.single.closed);
        for (var i = 0; i < 2; i++) {
          if (find.byType(MemoryPage).evaluate().isEmpty) break;
          await t.binding.handlePopRoute();
          await f.flush();
        }
        expect(find.byType(MemoryPage), findsNothing);
      }
      FlutterSecureStorage.setMockInitialValues({
        'ai.profiles': jsonEncode([
          {'url': '$next/v1', 'key': f.model.endpoint.key, 'model': 'test'},
        ]),
      });
      final dynamic page = t.state(find.byType(AssistantPage));
      await page.loadSettings();
      await f.flush();
      expect(f.http.clients.single.closed, isTrue);
      f.http.origin = next;
      await f.sidebar();
      await t.longPress(find.text(old));
      await f.flush();
      f.disk.writes.clear();
      await f.tap(find.text('删除'));
      await f.until(() => find.textContaining(old).evaluate().isEmpty);
      await f.tap(find.text('新对话').last);
      await f.send(question, consent: '不允许，继续无记忆对话');
      await f.finish(0, '');
      await f.until(() => delivered);
      await f.finish(1, answer);
      final remaining = await f.read();
      expect(remaining, hasLength(2));
      expect(f.disk.writes, isNot(contains(prior.id)));
      final current = remaining.singleWhere((s) => s.id != f.history.id);
      expect(current.provider, next);
      expect(current.messages.last['skill'], 'free');
      expect(current.messages.last['content'], answer);
      expect(current.messages.last['tools'], isEmpty);
      expect(current.messages.last['runMetrics']['modelRequests'], 1);
      // 刚写完的图片有一小时保护期，供尚未落盘的编辑分支使用。
      // 先在原件仍存在时检查新会话和重启后的各个出口。
      expect(await t.runAsync(() => f.reopen().readImage(imageId)), tinyPng);
      final wire = utf8.decode(f.model.bytes.last);
      expect(wire, contains(question));
      for (final blocked in [old, encoded, imageId, '112233']) {
        expect(wire, isNot(contains(blocked)));
        expect(jsonEncode(current.toJson()), isNot(contains(blocked)));
      }
      await t.pumpWidget(const SizedBox.shrink());
      await f.flush();
      await f.mount(reopenStores: true, brightness: Brightness.dark);
      await f.flush();
      await f.select(current.title);
      expect(find.textContaining(old), findsNothing);
      expect(find.textContaining(answer), findsOneWidget);
      final messenger = t.binding.defaultBinaryMessenger;
      String? copied;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await f.tap(find.byTooltip('复制回答'));
      expect(copied, answer);
      expect(f.model.bytes, hasLength(2));
      expect(f.http.requests.map((uri) => uri.origin), [_origin, next]);
      await t.runAsync(() async {
        final storage = f.reopen();
        await File(
          '${storage.root!.path}/media/$imageId.img',
        ).setLastModified(DateTime.now().subtract(const Duration(hours: 2)));
        expect(await storage.pruneImages(), 1);
        expect(await storage.readImage(imageId), isNull);
      });
    });
  }

  for (final action in ['保持授权', '关闭记忆', '撤销授权']) {
    testWidgets('后台自动记忆 · $action', (t) async {
      final f = _Flow(t);
      await f.start(auto: true);
      const fact = '讲化学时多画结构图';
      await f.send(fact);
      await f.fresh();
      expect(f.http.clients.single.closed, isFalse);
      if (action != '保持授权') {
        await f.select('记忆');
        await f.flush();
        await f.tap(find.byKey(const ValueKey('memory-options')));
        if (action == '关闭记忆') {
          await f.tap(find.byKey(const ValueKey('memory-master-switch')));
        } else {
          await t.ensureVisible(find.text('重置服务商记忆授权'));
          await f.tap(find.text('重置服务商记忆授权'));
          await f.tap(find.text('重置授权'));
        }
      }
      await f.finish(
        0,
        '收到。\n```json\n{"memory_candidates":[{"category":"preference","text":"$fact"}]}\n```',
      );
      if (action == '保持授权') {
        await f.until(() => f.model.bodies.length == 2);
        expect(
          f.model.bodies.last['messages'].single['content'],
          contains(fact),
        );
        await f.finish(
          1,
          jsonEncode([
            {
              'op': 'add',
              'text': fact,
              'category': 'preference',
              'scope': 'workspace',
              'targets': [],
              'important': false,
              'expires': null,
              'evidence': [
                {'message': 0, 'quote': fact},
              ],
            },
          ]),
        );
        await f.flush();
      } else {
        expect(f.model.bodies, hasLength(1));
      }
      final records = await t.runAsync(
        () => MemoryStore(
          root: f.memory.root,
          keyProvider: f.memory.keyProvider,
        ).load(),
      );
      if (action == '保持授权') {
        final s = (await f.read()).singleWhere((s) => s.id != f.history.id);
        expect(records!.single.text, fact);
        expect(records.single.evidence?.sessionId, s.id);
      } else {
        expect(records, isEmpty);
        // 设置页异步保存授权和记忆开关。等偏好写入队列排空后再清理临时目录。
        var settled = false;
        unawaited(f.disk.prefs().then((_) => settled = true));
        await f.until(() => settled);
      }
      expect(find.text('确认变更'), findsNothing);
    });
  }

  testWidgets('切页前删除记忆，返回后只重发原问，不恢复已经显示的记忆正文', (t) async {
    final f = _Flow(t);
    await f.start(manualOnly: true, recovery: true);
    const marker = '喜欢靛蓝色硬壳纸';
    final item = MemoryItem.create(
      category: MemoryCategory.preference,
      text: marker,
      pinned: true,
      source: MemorySource.manual,
    );
    var ready = false;
    unawaited(f.memory.update(item).then((_) => ready = true));
    await f.until(() => ready);
    const question = '按喜好推荐纸张。';
    final stream = await f.openStream(question);
    expect(utf8.decode(f.model.bytes.single), contains(marker));
    await f.delta(stream, {'content': '你$marker。'});
    expect(find.textContaining(marker), findsWidgets);
    var removed = false;
    unawaited(f.memory.remove(item.id).then((_) => removed = true));
    await f.until(() => removed);
    await f.mount(active: false);
    await f.mount();
    await f.finish(0, '');
    expect(find.text(question), findsOneWidget);
    expect(find.text('已停止'), findsOneWidget);
    expect(find.textContaining(marker), findsNothing);
    expect(find.byTooltip('复制回答'), findsNothing);
    await f.tap(find.text('重新发送'));
    await f.until(() => f.model.bytes.length == 2);
    final request = utf8.decode(f.model.bytes.last);
    expect(request, contains(question));
    expect(request, isNot(contains(marker)));
    await f.finish(1, '试试哑光纸。');
    final saved = (await f.read()).singleWhere((s) => s.id != f.history.id);
    expect(saved.messages.map((row) => row['content']), [question, '试试哑光纸。']);
    expect(jsonEncode(saved.toJson()), isNot(contains(marker)));
    expect(saved.pendingTask, isNull);
  });

  for (final mode in ['对话中', '写入中', '返回前台', '未删除']) {
    testWidgets('返回时重新检查记忆来源 · $mode', (t) async {
      final f = _Flow(t);
      await f.start(manualOnly: true, recovery: true);
      const marker = '喜欢灰蓝色厚纸';
      final item = MemoryItem.create(
        category: MemoryCategory.preference,
        text: marker,
        pinned: true,
        source: MemorySource.manual,
      );
      var ready = false;
      unawaited(f.memory.update(item).then((_) => ready = true));
      await f.until(() => ready);
      const question = '能按我的喜好选纸张吗？';
      final stream = await f.openStream(question);
      expect(utf8.decode(f.model.bytes.single), contains(marker));
      final modal = mode == '对话中' || mode == '写入中';
      final kept = mode == '未删除';
      if (modal) {
        await f.select('记忆');
        await f.until(() => find.text(marker).evaluate().isNotEmpty);
      } else {
        f.pause();
        await f.read();
      }
      const body = '刚收到的建议：$marker';
      await f.delta(stream, {'content': body});
      final block = mode == '对话中' ? null : await f.holdSave('', guarded: true);
      if (modal) {
        final row = find.byKey(ValueKey('memory-row-${item.id}'));
        await t.ensureVisible(row);
        await f.flush();
        await t.drag(row, const Offset(-370, 0));
        await f.flush();
        await t.pump(const Duration(seconds: 6));
        await f.flush();
      } else if (!kept) {
        var removed = false;
        unawaited(f.memory.remove(item.id).then((_) => removed = true));
        await f.until(() => removed);
      }
      List<MemoryItem>? present;
      unawaited(f.memory.load().then((entries) => present = entries));
      await f.until(() => present != null);
      expect(present!.isNotEmpty, kept);
      if (modal) {
        await t.binding.handlePopRoute();
      } else {
        f.resume();
      }
      await f.flush();
      expect(find.byType(MemoryPage), findsNothing);
      bool visible() =>
          find.textContaining(body, findRichText: true).evaluate().isNotEmpty;
      final shown = visible();
      String? copied;
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final copies = find.byTooltip('复制回答');
      if (copies.evaluate().isNotEmpty) {
        await t.ensureVisible(copies.last);
        await f.tap(copies.last);
      }
      if (block == null) {
        final stop = find.byTooltip('停止');
        if (stop.evaluate().isNotEmpty) await f.tap(stop);
        await f.finish(0, '');
      } else {
        block.complete(f.disk.root!);
      }
      final saved = (await f.read()).singleWhere((s) => s.id != f.history.id);
      expect(saved.messages.first['content'], question);
      expect(saved.pendingTask, isNull);
      expect(visible(), kept);
      expect(jsonEncode(saved.toJson()).contains(marker), kept);
      if (!kept) {
        expect(shown, isFalse);
        expect(copied?.contains(marker), isNot(true));
        await f.send('换个角度说。');
        expect(utf8.decode(f.model.bytes.last), isNot(contains(marker)));
        await f.finish(1, '先看厚度。');
        await f.read();
      }
    });
  }

  void interruptedStream(
    String scenario, {
    bool memory = true,
    bool once = false,
    bool paused = false,
    bool remove = false,
  }) {
    for (final timeout in [false, true]) {
      final ending = timeout ? '工具片段超时' : '服务端错误帧';
      testWidgets('会话归属 · 后台流异常 · $ending · $scenario', (t) async {
        final f = _Flow(t);
        await f.start(manualOnly: memory, prompt: memory, recovery: true);
        const marker = '偏爱雾蓝色的方格纸';
        late String memoryId;
        if (memory) {
          final item = MemoryItem.create(
            category: MemoryCategory.preference,
            text: marker,
            pinned: true,
            source: MemorySource.manual,
          );
          memoryId = item.id;
          var ready = false;
          unawaited(f.memory.update(item).then((_) => ready = true));
          await f.until(() => ready);
        }
        const question = '给我推荐一款笔记本。';
        const intro = '先说纸张。';
        const tail = '你$marker。';
        final stream = await f.openStream(
          question,
          consent: !memory
              ? null
              : once
              ? '本次允许'
              : '始终允许此服务商',
        );
        expect(utf8.decode(f.model.bytes.single).contains(marker), memory);
        await f.delta(stream, {'content': intro});
        expect(find.textContaining(intro), findsWidgets);
        if (paused) {
          f.pause();
        } else {
          await f.fresh();
        }
        final before = (await f.read()).singleWhere(
          (s) => s.id != f.history.id,
        );
        expect(before.pendingTask?['text'], question);
        await f.delta(stream, {'content': tail});
        expect(find.textContaining(marker), findsNothing);
        final barrier = remove ? Completer<void>() : null;
        if (barrier != null) {
          f.disk.nextSaveNotification = barrier;
          addTearDown(() {
            if (!barrier.isCompleted) barrier.complete();
          });
          var deleted = false;
          unawaited(f.memory.remove(memoryId).then((_) => deleted = true));
          await f.until(() => deleted);
        }
        if (timeout) {
          // 未完成的调用不可续写，走空闲超时的中断副本路径。
          await f.delta(stream, {
            'tool_calls': [
              {
                'index': 0,
                'id': 'partial_call',
                'function': {
                  'name': 'calculate',
                  'arguments': '{"expression":"',
                },
              },
            ],
          });
          await t.pump(const Duration(seconds: 61));
        } else {
          await t.runAsync(() async {
            stream.write('data: {"error":{"type":"server_error"}}\n\n');
            await stream.flush();
          });
        }
        await f.until(() => f.http.clients.single.closed);
        await f.finish(0, '');
        if (barrier != null) {
          await f.until(() => f.disk.nextSaveNotification == null);
          final queued = (await f.read()).singleWhere((s) => s.id == before.id);
          barrier.complete();
          await f.flush();
          expect(
            {
              '排队读取的正文': queued.messages.last['content'],
              '排队读取的恢复点': queued.pendingTask != null,
            },
            {'排队读取的正文': '', '排队读取的恢复点': false},
          );
        }
        final saved = (await f.read()).singleWhere((s) => s.id == before.id);
        expect(saved.messages.first['content'], question);
        final last = saved.messages.last;
        if (paused) {
          f.resume();
          await f.flush();
        }
        final denied = once || remove;
        expect(last['failed'], isTrue);
        expect(last['stopped'], isNot(isTrue));
        expect(
          {
            if (paused)
              '页面尾段': find.textContaining(marker).evaluate().isNotEmpty,
            '正文': last['content'],
            '尾段': jsonEncode(saved.toJson()).contains(marker),
            '恢复点': saved.pendingTask != null,
          },
          {
            if (paused) '页面尾段': false,
            '正文': denied
                ? ''
                : memory
                ? intro
                : '$intro$tail',
            '尾段': !memory,
            '恢复点': !denied,
          },
        );
        expect(f.model.bytes, hasLength(1));
        if (denied) {
          expect(jsonEncode(saved.toJson()), isNot(contains(memoryId)));
          if (!paused) await f.select(question);
          expect(find.textContaining(marker), findsNothing);
          expect(find.textContaining(intro), findsNothing);
          await f.send('再推荐一次。', consent: once ? '不允许，继续无记忆对话' : null);
          final packet = utf8.decode(f.model.bytes.last);
          expect(packet, isNot(contains(marker)));
          expect(packet, isNot(contains(intro)));
          await f.finish(1, '可以选纯色封面。');
          await f.read();
        } else {
          expect(saved.pendingTask, before.pendingTask);
          if (paused) await f.fresh();
          await f.select('待继续 · $question');
          await f.until(() => find.text('继续未完成的任务？').evaluate().isNotEmpty);
          await f.tap(find.text('继续'));
          await f.until(() => f.model.bytes.length == 2);
          expect(utf8.decode(f.model.bytes.last), isNot(contains(tail)));
          await f.finish(1, '已接着回答。');
          final resumed = (await f.read()).singleWhere(
            (s) => s.id == before.id,
          );
          expect(resumed.pendingTask, isNull);
          expect(resumed.messages.last['content'], '已接着回答。');
        }
      });
    }
  }

  interruptedStream('普通回答', memory: false);
  interruptedStream('始终允许');
  interruptedStream('本次允许失效', once: true);
  interruptedStream('原会话暂停', paused: true);
  interruptedStream('暂停期间删除记忆', paused: true, remove: true);

  void memoryReply(
    String action, {
    bool once = false,
    bool remove = false,
    bool returnEarly = false,
    bool pause = false,
    bool saving = false,
  }) {
    testWidgets('会话归属 · 带记忆的回复切走后到达，重开按原服务商授权处理 · $action', (t) async {
      final valid = !once && !remove;
      final f = _Flow(t);
      await f.start(manualOnly: true, prompt: true, recovery: true);
      const marker = '偏爱蓝色硬壳手账';
      final item = MemoryItem.create(
        category: MemoryCategory.preference,
        text: marker,
        pinned: true,
        source: MemorySource.manual,
      );
      var ready = false;
      unawaited(f.memory.update(item).then((_) => ready = true));
      await f.until(() => ready);
      const question = '按偏好给我推荐一本手账。';
      final response = await f.openStream(
        question,
        consent: once ? '本次允许' : '始终允许此服务商',
      );
      expect(utf8.decode(f.model.bytes.single), contains(marker));
      if (pause) {
        f.pause();
        await f.read();
      } else {
        await f.fresh();
      }
      await f.delta(response, {'content': '你$marker。'});
      expect(find.textContaining(marker), findsNothing);
      if (saving) await f.read();
      final blocked = saving ? await f.holdSave('', guarded: true) : null;
      if (remove) {
        var removed = false;
        unawaited(f.memory.remove(item.id).then((_) => removed = true));
        await f.until(() => removed);
      }
      if (returnEarly) {
        if (pause) {
          f.resume();
          await f.flush();
        } else {
          await f.select(question);
        }
        expect(find.textContaining(marker), findsNothing);
        await f.fresh();
      }
      if (blocked != null) {
        blocked.complete(f.disk.root!);
      } else {
        await f.finish(0, '');
      }
      final saved = (await f.read()).singleWhere((s) => s.id != f.history.id);
      expect(saved.messages.first['content'], question);
      expect(
        {
          '中断': saved.messages.last['failed'] == true,
          '正文': jsonEncode(saved.toJson()).contains(marker),
          '恢复点': saved.pendingTask,
        },
        {'中断': !valid, '正文': valid, '恢复点': null},
      );
      await f.select(question);
      expect(find.textContaining(marker).evaluate().isNotEmpty, valid);
      expect(f.model.bytes, hasLength(1));
    });
  }

  memoryReply('本次允许', once: true);
  memoryReply('本次允许后切回', once: true, returnEarly: true);
  memoryReply('始终允许');
  memoryReply('删除记忆', remove: true);
  memoryReply('删除记忆后切回', remove: true, returnEarly: true);
  memoryReply('应用恢复前删除记忆', remove: true, returnEarly: true, pause: true);
  memoryReply('提交前删除记忆', remove: true, saving: true);
  memoryReply('提交前保留记忆', saving: true);

  testWidgets('切走消耗本次记忆授权，后台不能借用新对话的始终授权', (t) async {
    final f = _Flow(t);
    await f.start(auto: true, prompt: true);
    const fact = '讲化学时多画结构图';
    await f.send(fact, consent: '本次允许');
    await f.fresh();
    await f.send('讲讲数学', consent: '始终允许此服务商');
    await f.finish(
      0,
      '收到。\n```json\n{"memory_candidates":[{"category":"preference","text":"$fact"}]}\n```',
    );
    expect(find.byTooltip('停止'), findsOneWidget);
    await f.finish(1, '数学的基础。');
    final saved = (await f.read()).singleWhere((s) => s.title == fact);
    expect(saved.messages.last['content'], '收到。');
    expect(
      await t.runAsync(
        () => MemoryStore(
          root: f.memory.root,
          keyProvider: f.memory.keyProvider,
        ).load(),
      ),
      isEmpty,
    );
  });

  testWidgets('删除已落盘的后台对话不再写快照，迟到回复不会让它重现', (t) async {
    final f = _Flow(t);
    await f.start(recovery: true);
    const q = '讲一下光合作用';
    const lateAnswer = '迟到的叶绿素说明';
    final respond = f.model.replies.first;
    var replied = false;
    f.model.replies.first = (res) async {
      await respond(res);
      unawaited(res.done.then((_) => replied = true));
    };
    await f.send(q);
    await f.fresh();
    final snapshot = (await f.read()).singleWhere((s) => s.title == q);
    expect(snapshot.messages.first['failed'], isTrue);
    expect(snapshot.pendingTask?['text'], q);
    final file = File('${f.disk.root!.path}/${snapshot.id}.json');
    expect(file.existsSync(), isTrue);
    expect(f.disk.writes, contains(snapshot.id));
    expect(f.http.clients.single.closed, isFalse);

    await f.sidebar();
    await t.longPress(find.text(q));
    await f.flush();
    f.disk.writes.clear();
    await f.tap(find.text('删除'));
    await f.until(() => find.textContaining(q).evaluate().isEmpty);
    expect(f.http.clients.single.closed, isTrue);
    expect((await f.read()).single.id, f.history.id);
    expect(file.existsSync(), isFalse);
    await f.tap(find.text('已有对话'));

    await f.finish(0, lateAnswer);
    await f.until(() => replied);
    final remaining = (await f.read()).single;
    expect(remaining.id, f.history.id);
    expect(remaining.messages, f.history.messages);
    expect(file.existsSync(), isFalse);
    await f.sidebar();
    expect(find.text('已有对话'), findsWidgets);
    expect(find.textContaining(q), findsNothing);
    await f.tap(find.byTooltip('搜索对话'));
    for (final query in ['光合作用', '叶绿素']) {
      await t.enterText(find.byType(CupertinoSearchTextField), query);
      await t.pump();
      expect(find.text('没有找到'), findsOneWidget);
    }
    expect(f.disk.writes, isNot(contains(snapshot.id)));
  });

  for (final temporary in [false, true]) {
    testWidgets('工具执行前${temporary ? "切入临时对话" : "应用转入后台"}，原对话仍能完成', (t) async {
      final f = _Flow(t);
      await f.start();
      f.model.tool('calculate', {
        'expr': {
          'op': 'add',
          'args': [2, 3],
        },
      });
      final tool = f.model.replies.removeLast();
      f.model.replies[0] = (res) async {
        await f.answers.first.future;
        await tool(res);
      };
      await f.send('计算 2+3');
      if (temporary) {
        await f.fresh();
        await f.tap(find.byTooltip('更多'));
        await f.tap(find.text('临时对话'));
      } else {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await t.pump();
      }
      f.answers.first.complete('放行');
      await f.until(() => f.model.bytes.length == 2);
      if (!temporary) {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      }
      final observation = (f.model.bodies.last['messages'] as List).last;
      expect(observation['role'], 'tool');
      expect(observation['content'], contains('5'));
      f.answers.last.complete('计算结果是五');
      await f.until(() => f.http.clients.first.closed);
      await f.flush();
      final rows = (await f.read()).singleWhere((s) => s.id != f.history.id);
      expect(rows.messages.first['content'], '计算 2+3');
      expect(rows.messages.last['content'], contains('计算结果是五'));
      if (temporary) expect(find.textContaining('计算结果是五'), findsNothing);
    });
  }

  for (final action in ['切换学期', '退出页面']) {
    testWidgets('后台中止 · $action', (t) async {
      final f = _Flow(t);
      await f.start(recovery: true);
      const q = '讲一下光合作用';
      await f.send(q);
      await f.fresh();
      expect(f.http.clients.single.closed, isFalse);
      switch (action) {
        case '切换学期':
          await t.runAsync(
            () => f.store.change((book) {
              final next = LocalTerm.create('新学期');
              book.tables.add(next);
              book.activeId = next.id;
            }),
          );
        case '退出页面':
          await f.mount(active: false);
      }
      await f.flush();
      expect(f.http.clients.single.closed, isTrue);
      await f.finish(0, '不应保存的迟到消息');
      final rows = await f.read();
      expect(
        jsonEncode(rows.map((s) => s.toJson()).toList()),
        isNot(contains('不应保存')),
      );
      expect(
        rows.singleWhere((s) => s.id != f.history.id).messages.first['content'],
        q,
      );
    });
  }

  for (final brightness in Brightness.values) {
    testWidgets('CTX4 上下文面板窄屏 ${brightness.name}，自动压缩默认开启，说明与时机可滚动查看', (
      t,
    ) async {
      final f = _Flow(t);
      await f.start();
      await f.select('已有对话');
      t.view.physicalSize = const Size(340, 560);
      await f.mount(brightness: brightness);
      await f.flush();
      await f.tap(find.byTooltip('更多'));
      await t.ensureVisible(find.text('上下文'));
      await f.tap(find.text('上下文'));
      final toggle = find.byType(IosSwitch);
      final note = find.text(
        '达到 40K Token 或设定比例时自动压缩，窗口余量不足时会提前压缩。接近上限时会在后台提前整理，额外调用当前接口，即使摘要没用上也会产生费用。保留近期原文和早期短问答，本地历史不变。窗口不超过 8,192 Token 时只节选。',
      );
      expect(find.text('自动压缩'), findsOneWidget);
      expect(t.widget<IosSwitch>(toggle).value, isTrue);
      expect(find.text('压缩时机'), findsOneWidget);
      expect(Theme.of(t.element(note)).brightness, brightness);
      expect(t.getSize(note).height, greaterThan(40));
      await t.ensureVisible(toggle);
      await f.tap(toggle);
      expect(t.widget<IosSwitch>(toggle).value, isFalse);
      expect(find.text('压缩时机'), findsNothing);
      await f.tap(toggle);
      expect(t.widget<IosSwitch>(toggle).value, isTrue);
      expect(find.text('压缩时机'), findsOneWidget);
      final slider = find.byType(Slider);
      expect(t.widget<Slider>(slider).value, 75);
      await t.ensureVisible(slider);
      await t.drag(slider, const Offset(-50, 0));
      await f.flush();
      final threshold = t.widget<Slider>(slider).value;
      expect(threshold, lessThan(75));
      final bottom = find.text('清空上下文，保留历史');
      await t.ensureVisible(bottom);
      await f.flush();
      expect(bottom.hitTestable(), findsOneWidget);
      expect(note.hitTestable(), findsOneWidget);
      await t.ensureVisible(toggle);
      await f.tap(toggle);
      expect(t.widget<IosSwitch>(toggle).value, isFalse);
      expect(slider, findsNothing);
      await t.binding.handlePopRoute();
      await f.flush();
      expect(find.text('参与对话'), findsNothing);
      expect(find.byTooltip('更多'), findsOneWidget);
      await t.pumpWidget(const SizedBox.shrink());
      await f.flush();
      // 新实例看不到原实例的偏好写队列。先等最后一次开关变动落盘，再复核重启结果。
      var settled = false;
      unawaited(f.disk.prefs().then((_) => settled = true));
      await f.until(() => settled);
      final saved = await t.runAsync(() => f.reopen().prefs());
      expect(saved!['auto_compact'], isFalse);
      expect(saved['auto_compact_threshold'], threshold);
      expect(saved['auto_memory'], isFalse);
      await f.mount(brightness: brightness);
      await f.flush();
      await f.tap(find.byTooltip('更多'));
      await t.ensureVisible(find.text('上下文'));
      await f.tap(find.text('上下文'));
      expect(t.widget<IosSwitch>(toggle).value, isFalse);
      expect(slider, findsNothing);
      await t.ensureVisible(toggle);
      await f.tap(toggle);
      expect(t.widget<Slider>(slider).value, threshold);
      await t.binding.handlePopRoute();
      await f.flush();
      expect(f.model.bytes, isEmpty);
      expect(t.takeException(), isNull);
    });
  }

  Future<void> startPrecompute(
    _Flow f, {
    bool triggerNext = false,
    bool memory = false,
    bool reviewSeen = true,
    bool withFigures = false,
    bool responses = false,
  }) async {
    await f.start(
      auto: memory,
      reviewSeen: reviewSeen,
      prompt: !reviewSeen,
      responses: responses,
    );
    final s = ChatSession(f.store.book.activeId)
      ..title = '长对话预整理'
      ..provider = _origin;
    for (var i = 0; i < 12; i++) {
      s.record('user', '材料编号$i');
      final body = '第$i份资料${'甲' * 540}';
      if (withFigures && i < 2) {
        final title = i == 0 ? '样本甲图' : '受限乙图';
        s
            .record(
              'assistant',
              '$body\n```guga\n<card title="$title"><metric label="读数" value={7}/></card>\n```',
            )
            .addAll({'uiLanguage': 'v2', if (i == 1) 'privateFigures': true});
      } else {
        s.record('assistant', body);
      }
    }
    var ready = false;
    unawaited(f.disk.save(s).then((_) => ready = true));
    await f.until(() => ready);
    await f.select(s.title);
    if (triggerNext) {
      f.model.replies.first = (res) async => res.write(
        f.model.encode(
          ModelLoopback.answer(
            await f.answers.first.future,
            usage: {'total_tokens': 40000},
          ),
        ),
      );
    }
    if (memory) {
      f.model.replies[1] = (res) async => res.write(
        f.model.encode(
          ModelLoopback.answer(
            await f.answers[1].future,
            usage: {'prompt_tokens': 800, 'completion_tokens': 12},
          ),
        ),
      );
    }
    await f.send('继续整理。');
    expect(f.model.bytes, hasLength(1));
    await f.finish(0, '已保存原文。');
    await f.until(() => f.model.bytes.length == 2);
    expect(
      f.model.bodies.last['messages'].last['content'],
      contains('按时间顺序压缩'),
    );
  }

  testWidgets('合流 历史回放和后台预整理投影相同，受限图只留占位', (t) async {
    final f = _Flow(t);
    await startPrecompute(f, triggerNext: true, withFigures: true);
    List<String> figures(Data packet) => [
      for (final row in packet['messages'] as List)
        if (row['role'] == 'assistant' &&
            (row['content'] as String).contains('份资料'))
          row['content'] as String,
    ];
    final front = figures(f.model.bodies.first).take(2).toList();
    final background = figures(f.model.bodies.last).take(2).toList();
    expect(front, hasLength(2));
    expect(background, front);
    expect(front.first, contains('〔图解初始数据'));
    expect(front.first, contains('样本甲图'));
    expect(front.last, endsWith('〔图解〕'));
    for (final packet in f.model.bodies) {
      expect(jsonEncode(packet), isNot(contains('受限乙图')));
      expect(jsonEncode(packet), isNot(contains('<card title=')));
    }
    const candidate = '两份样本已整理。';
    await f.finish(1, candidate);
    await f.flush();
    f.model.reply('沿用前文。');
    await f.send('继续。');
    await f.until(() => f.http.clients.last.closed);
    await f.flush();
    expect(f.model.bytes, hasLength(3));
    expect(jsonEncode(f.model.bodies.last), contains(candidate));
    expect(jsonEncode(f.model.bodies.last), isNot(contains('受限乙图')));
  });

  for (final responses in [false, true]) {
    testWidgets('补审队列 同轮预写完成再整理，下一轮直接复用预写 responses=$responses', (t) async {
      final f = _Flow(t);
      await startPrecompute(
        f,
        triggerNext: true,
        memory: true,
        responses: responses,
      );
      f.model.reply(
        '[]',
        usage: {'prompt_tokens': 540, 'completion_tokens': 2},
      );
      // 系统短暂失焦会触发整理，不让假时钟同时跑过预写的三分钟截止时间。
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await f.flush();
      expect(f.model.bodies, hasLength(2));
      const summary = '花瓣结构材料汇总';
      expect(f.http.clients[1].closed, isFalse);
      await f.finish(1, summary);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await f.until(() => f.model.bodies.length == 3);
      expect(f.model.bodies[2]['messages'].single['content'], contains('原话='));
      await f.until(() => f.http.clients.last.closed);
      await f.flush();
      f.model.reply('已用摘要。');
      f.model.reply('重算。');
      await f.send('继续。');
      await f.until(() => f.http.clients.last.closed);
      await f.flush();
      final saved = (await f.read()).singleWhere((s) => s.title == '长对话预整理');
      expect(saved.summary, summary);
      expect(saved.messages.last['content'], '已用摘要。');
      expect(saved.messages[25]['runMetrics']['modelRequests'], 3);
      expect(saved.messages[25]['runMetrics']['reviewRequests'], 1);
      expect(saved.messages[25]['runMetrics']['reviewInputTokens'], 540);
      expect(saved.messages[25]['runMetrics']['reviewOutputTokens'], 2);
      expect(saved.messages[25]['runMetrics']['inputTokens'], 1340);
      expect(saved.messages[25]['runMetrics']['outputTokens'], 14);
      expect(f.model.bytes, hasLength(4));
      expect(jsonEncode(f.model.bodies.last), contains(summary));
    });
  }

  for (final mode in [
    '记忆关闭且从未授权',
    '写好后切后台',
    '写时失焦',
    '写时切课表',
    '写好后查看接口',
    '写好后查看记忆',
  ]) {
    testWidgets('后台预计算 · $mode，下一轮直接采用', (t) async {
      final f = _Flow(t);
      await startPrecompute(
        f,
        triggerNext: true,
        reviewSeen: mode != '记忆关闭且从未授权',
      );
      const candidate = '材料提要J837';
      if (mode.startsWith('写好')) await f.finish(1, candidate);
      switch (mode) {
        case '记忆关闭且从未授权':
          await f.finish(1, candidate);
        case '写好后切后台':
          for (final state in [
            AppLifecycleState.inactive,
            AppLifecycleState.hidden,
            AppLifecycleState.paused,
            AppLifecycleState.hidden,
            AppLifecycleState.inactive,
            AppLifecycleState.resumed,
          ]) {
            t.binding.handleAppLifecycleStateChanged(state);
            await t.pump();
          }
        case '写时失焦':
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          await f.flush();
          expect(f.http.clients[1].closed, isFalse);
          await f.finish(1, candidate);
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        case '写时切课表':
          await f.mount(active: false);
          await f.flush();
          expect(f.http.clients[1].closed, isFalse);
          await f.finish(1, candidate);
          await f.mount();
        case '写好后查看接口':
        case '写好后查看记忆':
          await f.sidebar();
          await f.tap(find.text(mode == '写好后查看接口' ? 'AI 接口' : '记忆').last);
          await f.flush();
          await t.binding.handlePopRoute();
          await f.flush();
      }
      await f.flush();
      f.model.reply('收到材料。');
      f.model.reply('发生重算。');
      await f.send('继续。');
      await f.until(() => f.http.clients.last.closed);
      await f.flush();
      final saved = (await f.read()).singleWhere((s) => s.title == '长对话预整理');
      expect(saved.summary, candidate);
      expect(saved.messages.last['content'], '收到材料。');
      expect(f.model.bytes, hasLength(3));
      expect(jsonEncode(f.model.bodies.last), contains(candidate));
    });
  }

  for (final mode in ['关闭', '关闭记忆', '重置记忆授权', '切后台', '停止回答']) {
    testWidgets('后台预计算 · 回答落盘后启动，$mode 断开请求且不写回', (t) async {
      final f = _Flow(t);
      await startPrecompute(f, memory: mode == '关闭记忆' || mode == '重置记忆授权');
      final sent = (await f.read()).singleWhere(
        (item) => item.title == '长对话预整理',
      );
      expect(sent.messages.last['content'], '已保存原文。');
      expect(sent.messages.last['runMetrics']['modelRequests'], 2);
      expect(sent.summary, isEmpty);
      switch (mode) {
        case '关闭':
          await f.tap(find.byTooltip('更多'));
          await f.tap(find.text('上下文'));
          await f.tap(find.byType(IosSwitch));
        case '关闭记忆':
        case '重置记忆授权':
          await f.select('记忆');
          await f.flush();
          await f.tap(find.byKey(const ValueKey('memory-options')));
          expect(f.http.clients[1].closed, isFalse);
          if (mode == '关闭记忆') {
            await f.tap(find.byKey(const ValueKey('memory-master-switch')));
          } else {
            await t.ensureVisible(find.text('重置服务商记忆授权'));
            await f.tap(find.text('重置服务商记忆授权'));
            await f.tap(find.text('重置授权'));
          }
        case '切后台':
          for (final state in [
            AppLifecycleState.inactive,
            AppLifecycleState.hidden,
            AppLifecycleState.paused,
            AppLifecycleState.hidden,
            AppLifecycleState.inactive,
            AppLifecycleState.resumed,
          ]) {
            t.binding.handleAppLifecycleStateChanged(state);
          }
        case '停止回答':
          final during = Completer<String>();
          f.model.replies.add(
            (r) async =>
                r.write(jsonEncode(ModelLoopback.answer(await during.future))),
          );
          await f.send('再看一遍。');
          await f.tap(find.byTooltip('停止'));
          during.complete('取消的回答');
      }
      await f.until(() => f.http.clients[1].closed);
      await f.flush();
      await f.read();
      final count = f.disk.writes.length;
      f.answers[1].complete('不该写回的摘要');
      await f.flush();
      final after = (await f.read()).singleWhere((item) => item.id == sent.id);
      expect(after.summary, isEmpty);
      expect(f.disk.writes, hasLength(count));
    });
  }

  testWidgets('CTX4 热身后压缩只复用历史正文，排除系统、工具、当轮说明和最近两轮', (t) async {
    final f = _Flow(t);
    await f.start();
    final s = ChatSession(f.store.book.activeId)
      ..title = '手工笔记'
      ..provider = _origin;
    for (var i = 0; i < 3; i++) {
      s.record('user', '第$i号器皿的表面有什么纹路？');
      s.record('assistant', '第$i号器皿边缘有一圈浅色的波纹，中间是连贯的折线。')['reasoning'] =
          '不可回传的思考过程$i';
    }
    var ready = false;
    unawaited(f.disk.save(s).then((_) => ready = true));
    await f.until(() => ready);
    await f.select(s.title);
    await f.send('继续描述最右侧的纹路');
    final first = f.model.bodies.single['messages'] as List;
    expect(first.first['role'], 'system');
    expect(turnInstructions(first), contains('本轮开放的格式与操作'));
    await f.finish(0, '折线外有细密的斜纹。');
    await f.tap(find.byTooltip('更多'));
    await f.tap(find.text('上下文'));
    await f.tap(find.text('压缩上下文'));
    await f.until(() => f.model.bytes.length == 2);
    final summary = f.model.bodies.last;
    expect(summary, isNot(contains('tools')));
    expect(summary, isNot(contains('max_tokens')));
    final rows = summary['messages'] as List;
    expect(rows, hasLength(5));
    final history = first.getRange(1, 5);
    expect(rows.take(4), history);
    expect(rows.last, {
      'role': 'user',
      'content': startsWith('$hostMarker\n按时间顺序压缩以上历史。'),
    });
    final raw = utf8.decode(f.model.bytes.last);
    final encoded = history.map(jsonEncode).join(',');
    expect(utf8.decode(f.model.bytes.first), contains(',$encoded,'));
    expect(raw, contains('"messages":[$encoded,'));
    for (final text in ['不可回传的思考过程', '本轮开放的格式与操作', '第2号器皿', '最右侧的纹路']) {
      expect(raw, isNot(contains(text)));
    }
    await f.finish(1, '前两件器皿都有波纹和折线。');
    final saved = (await f.read()).singleWhere((v) => v.id == s.id);
    expect(saved.compactedTo, 4);
    expect(saved.messages, hasLength(8));
    expect(saved.messages.last['content'], '折线外有细密的斜纹。');
  });

  for (final compact in [false, true]) {
    testWidgets('CTX1d-r1 常驻记忆的面板条数与实际历史一致，压缩=$compact', (t) async {
      final f = _Flow(t);
      await f.start(auto: true);
      final item = MemoryItem.create(
        category: MemoryCategory.preference,
        text: '我喜欢先看例子再看解释',
        pinned: true,
        source: MemorySource.manual,
      );
      final s = ChatSession(f.store.book.activeId)
        ..title = '陶片样册'
        ..provider = _origin;
      for (var i = 0; i < 4; i++) {
        s.record('user', '看看第$i号陶片');
        s.record('assistant', '第$i号陶片的边缘有云形刻纹，中央是浅色水波。')
          ..['reasoning'] = '仅供本机显示的思考$i'
          ..['exposedMemories'] = {item.id: item.revision}
          ..['usedMemories'] = {item.id: item.revision};
      }
      var ready = false;
      unawaited(
        f.memory
            .update(item)
            .then((_) => f.disk.save(s))
            .then((_) => ready = true),
      );
      await f.until(() => ready);
      await f.select(s.title);
      Future<void> panel() async {
        await f.tap(find.byTooltip('更多'));
        await f.tap(find.text('上下文'));
        await f.until(() => find.text('参与对话').evaluate().isNotEmpty);
      }

      if (compact) {
        await panel();
        await f.tap(find.text('压缩上下文'));
        await f.until(() => f.model.bytes.isNotEmpty);
        final summary = f.model.bodies.single;
        expect(summary, isNot(contains('tools')));
        expect(summary, isNot(contains('max_tokens')));
        expect(summary['messages'], [
          for (var i = 0; i < 2; i++) ...[
            {'role': 'user', 'content': sentText('看看第$i号陶片')},
            {'role': 'assistant', 'content': '第$i号陶片的边缘有云形刻纹，中央是浅色水波。'},
          ],
          {'role': 'user', 'content': startsWith('$hostMarker\n按时间顺序压缩以上历史。')},
        ]);
        final raw = utf8.decode(f.model.bytes.single);
        expect(raw, contains('第0号陶片'));
        expect(raw, isNot(contains(item.text)));
        expect(raw, isNot(contains('仅供本机显示的思考')));
        await f.finish(0, '陶片边缘有云纹');
        final saved = (await f.read()).singleWhere((v) => v.id == s.id);
        expect(saved.summarySources['usedMemories'], {item.id: item.revision});
      }
      await panel();
      final label = t.widget<Text>(find.textContaining('条（含摘要）')).data;
      await t.tapAt(const Offset(10, 30));
      await f.flush();
      await f.send('再看看纹路');
      final rows = f.model.bodies.last['messages'] as List;
      expect(rows.first['role'], 'system');
      expect(turnInstructions(rows), contains(item.text));
      expect(rows.first['content'], isNot(contains(item.text)));
      expect(rows.last['content'], endsWith('再看看纹路'));
      if (compact) {
        expect(rows[1]['content'], contains('陶片边缘有云纹'));
        expect(jsonEncode(rows), isNot(contains('第0号陶片')));
      }
      final visible = conversationRows(rows).length - 2;
      expect(visible, compact ? 5 : 8);
      await f.finish(compact ? 1 : 0, '好的。');
      // 客户端关闭早于加密文件替换，排空写队列后再清理临时目录。
      final saved = (await f.read()).singleWhere((v) => v.id == s.id);
      expect(saved.messages.last['content'], '好的。');
      expect(label, '$visible 条（含摘要）');
    });
  }

  testWidgets('T13 新格式压缩会话确认继续纯目标，保留可见问答且不重发隐藏原文', (t) async {
    final f = _Flow(t);
    await f.start(recovery: true);
    final s = ChatSession(f.store.book.activeId)
      ..title = '压缩会话'
      ..record('user', '重置前原文')
      ..record('assistant', '重置前回答')
      ..reset()
      ..record('user', '压缩前原文')
      ..record('assistant', '压缩前回答')
      ..compact(4, '已经讨论过植物')
      ..provider = _origin
      ..record('user', '可见问题')
      ..record('assistant', '可见回答');
    const q = '继续讲植物的分类';
    await f.saveGoal(s, q);
    final before = (await f.read()).singleWhere((row) => row.id == s.id);
    expect(before.pendingTask?['text'], q);
    expect(before.hasInterruptedTask, isFalse);
    await f.select('待继续 · ${s.title}');
    await f.until(() => find.text('继续未完成的任务？').evaluate().isNotEmpty);
    expect(f.model.bytes, isEmpty);
    await f.tap(find.text('继续'));
    await f.until(() => f.model.bytes.isNotEmpty);
    expect(f.http.clients, hasLength(1));
    final sent = utf8.decode(f.model.bytes.single);
    expect(sent, contains(q));
    expect(sent, contains('可见问题'));
    expect(sent, isNot(contains('重置前')));
    expect(sent, isNot(contains('压缩前')));
    await f.finish(0, '恢复完成');
    final saved = (await f.read()).singleWhere((row) => row.id == s.id);
    expect(saved.pendingTask, isNull);
    expect([saved.accessFrom, saved.compactedTo], [2, 4]);
    expect(saved.messages.skip(4).map((m) => m['content']), [
      '可见问题',
      '可见回答',
      q,
      '恢复完成',
    ]);
    expect(saved.messages.last['runMetrics']['modelRequests'], 2);
  });

  for (final empty in [true, false]) {
    final scenario = empty ? '空会话取消继续' : '清除断点写盘迟到失败后置顶';
    testWidgets('T13 $scenario，重置后恢复点不能重现', (t) async {
      final f = _Flow(t);
      await f.start(recovery: true);
      final s = ChatSession(f.store.book.activeId)..title = '恢复测试';
      if (!empty) {
        s.record('user', '历史问题');
        s.record('assistant', '历史回答');
      }
      const q = '重置前的任务目标';
      await f.saveGoal(s, q);
      Future<ChatSession> read() async =>
          (await f.read()).singleWhere((row) => row.id == s.id);
      final original = await read();
      expect(original.pendingTask?['text'], q);
      expect(original.messages, hasLength(empty ? 0 : 2));
      await f.select('待继续 · ${s.title}');
      await f.until(() => find.text('继续未完成的任务？').evaluate().isNotEmpty);
      final blocked = Completer<Directory>();
      if (!empty) f.disk.nextDirectory = blocked;
      await f.tap(find.text(empty ? '取消' : '继续'));
      expect(f.disk.nextDirectory, isNull);
      await f.tap(find.byTooltip('更多'));
      await f.tap(find.text('上下文'));
      await f.tap(find.text('清空上下文，保留历史'));
      if (!empty) {
        // 重置已入队后才让旧保存失败，下一次元数据写入也不能带回旧目标。
        blocked.completeError(const FileSystemException('清除恢复点失败'));
        await f.flush();
        expect((await read()).pendingTask, isNull);
        await f.tap(find.byTooltip('更多'));
        await f.tap(find.text('置顶'));
      }
      final saved = await read();
      expect(saved.toJson()['boundary'], empty ? 0 : 2);
      expect(saved.pinned, !empty);
      expect(saved.pendingTask, isNull);
      await f.sidebar();
      expect(find.text('待继续 · ${s.title}'), findsNothing);
      expect(f.model.bytes, isEmpty);
    });
  }

  ChatSession recoveryHistory(_Flow f) => ChatSession(f.store.book.activeId)
    ..title = '另一条历史'
    ..provider = _origin
    ..record('user', '历史问题')
    ..record('assistant', '历史回答');

  for (final interrupted in [false, true]) {
    final kind = interrupted ? '中断问答' : '纯目标';
    testWidgets('A7 $kind：确认继续后写盘太慢，切走不发包且保留断点', (t) async {
      final f = _Flow(t);
      await f.start(recovery: true);
      const q = '继续讲植物的分类';
      final target = interrupted ? f.history : recoveryHistory(f);
      if (interrupted) {
        await f.select('已有对话');
        await f.send(q);
        await f.fresh();
        await f.finish(0, '');
      } else {
        await f.saveGoal(target, q);
      }
      final original = (await f.read()).singleWhere((s) => s.id == target.id);
      expect(original.pendingTask?['text'], q);
      expect(original.pendingTask?['budget']['modelRequests'], 1);
      expect(original.hasInterruptedTask, interrupted);
      final sent = f.model.bytes.length;
      Future<void> openTask() async {
        await f.select('待继续 · ${original.title}');
        await f.until(() => find.text('继续未完成的任务？').evaluate().isNotEmpty);
        expect(f.model.bytes, hasLength(sent));
      }

      await openTask();
      final blocked = Completer<Directory>();
      f.disk.nextDirectory = blocked;
      try {
        await f.tap(find.text('继续'));
        await f.until(() => f.disk.nextDirectory == null);
        expect(find.text('历史回答'), findsOneWidget);
        // 侧栏读取会等写队列，直接点顶栏的新对话才能在落盘前切走。
        await f.fresh();
        expect(find.text('历史回答'), findsNothing);
        expect(f.model.bytes, hasLength(sent));
      } finally {
        blocked.complete(f.disk.root!);
      }
      await f.flush();
      final saved = (await f.read()).singleWhere((s) => s.id == target.id);
      expect(f.model.bytes, hasLength(sent));
      expect(saved.id, original.id);
      expect(saved.messages, original.messages);
      expect(saved.pendingTask, original.pendingTask);
      expect(saved.canResumeTask, isTrue);

      // 切回仍须确认，沿用原预算，完成时只留一对有效问答。
      await openTask();
      await f.tap(find.text('继续'));
      await f.until(() => f.model.bytes.length == sent + 1);
      expect(utf8.decode(f.model.bytes.last), contains(q));
      await f.finish(sent, '恢复后的回答。');
      final resumed = (await f.read()).singleWhere((s) => s.id == target.id);
      expect(resumed.pendingTask, isNull);
      expect(resumed.messages.map((m) => m['content']), [
        '历史问题',
        '历史回答',
        q,
        '恢复后的回答。',
      ]);
      expect(resumed.messages.last['runMetrics']['modelRequests'], 2);
      expect(f.model.bytes, hasLength(sent + 1));
    });
  }

  testWidgets('A7 确认继续的写盘未结束，先重置再切走不能恢复旧任务', (t) async {
    final f = _Flow(t);
    await f.start(recovery: true);
    final target = recoveryHistory(f);
    await f.saveGoal(target, '继续讲植物的分类');
    final original = (await f.read()).singleWhere((s) => s.id == target.id);
    expect(original.canResumeTask, isTrue);
    await f.select('待继续 · ${original.title}');
    await f.until(() => find.text('继续未完成的任务？').evaluate().isNotEmpty);

    final blocked = Completer<Directory>();
    f.disk.nextDirectory = blocked;
    try {
      await f.tap(find.text('继续'));
      await f.until(() => f.disk.nextDirectory == null);
      await f.tap(find.byTooltip('更多'));
      await f.tap(find.text('上下文'));
      await f.tap(find.text('清空上下文，保留历史'));
      await f.fresh();
      expect(find.text('历史回答'), findsNothing);
    } finally {
      blocked.complete(f.disk.root!);
    }
    await f.flush();
    final saved = (await f.read()).singleWhere((s) => s.id == target.id);
    expect(saved.id, original.id);
    expect(saved.accessFrom, original.messages.length);
    expect(saved.pendingTask, isNull);
    expect(f.model.bytes, isEmpty);
  });

  for (final success in [true, false]) {
    testWidgets('后台任务恢复 · ${success ? "完成后清除" : "失败后保留"}', (t) async {
      final f = _Flow(t);
      await f.start(recovery: true);
      const q = '讲一下植物的分类';
      await f.send(q);
      await f.select('已有对话');
      final row = (await f.read()).singleWhere((s) => s.id != f.history.id);
      expect(row.pendingTask?['session'], row.id);
      expect(row.pendingTask?['text'], q);
      expect(row.messages.first['content'], q);
      await f.finish(0, success ? '分为种子植物等。' : '');
      final rows = await f.read();
      expect(rows.singleWhere((s) => s.id == f.history.id).pendingTask, isNull);
      final saved = rows.singleWhere((s) => s.id == row.id);
      expect(saved.messages, hasLength(2));
      if (success) {
        expect(saved.pendingTask, isNull);
        expect(saved.messages.last['content'], '分为种子植物等。');
      } else {
        expect(saved.pendingTask, row.pendingTask);
        expect(saved.messages.last['failed'], isTrue);
        await f.select('待继续 · $q');
        await f.until(() => find.text('继续未完成的任务？').evaluate().isNotEmpty);
        await f.tap(find.text('继续'));
        await f.until(() => f.model.bytes.length == 2);
        await f.finish(1, '恢复后的回答。');
        final resumed = (await f.read()).singleWhere((s) => s.id == row.id);
        expect(resumed.pendingTask, isNull);
        expect(resumed.messages.map((m) => m['content']), [q, '恢复后的回答。']);
        expect(resumed.messages.last['runMetrics']['modelRequests'], 2);
      }
    });
  }
}
