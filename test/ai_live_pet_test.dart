import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart' show aiBuiltinEnabled;
import 'package:guga_schedule/features/ai/agent_reply.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/completion.dart' show Completion;
import 'package:guga_schedule/features/ai/assistant.dart';
import 'package:guga_schedule/features/ai/chat_timeline.dart';
import 'package:guga_schedule/features/ai/glass.dart';
import 'package:guga_schedule/features/ai/companion.dart';
import 'package:guga_schedule/features/ai/live2d/actor.dart';
import 'package:guga_schedule/features/ai/live2d/body.dart';
import 'package:guga_schedule/features/ai/live2d/motion.dart';
import 'package:guga_schedule/features/ai/live2d/p2l.dart';
import 'package:guga_schedule/features/ai/live2d/scene.dart';
import 'package:guga_schedule/features/ai/live2d/stage.dart';
import 'package:guga_schedule/features/ai/live2d/talk.dart';
import 'package:guga_schedule/features/ai/mascot.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/glass/scene.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

final _fixture =
    jsonDecode(File('test/fixtures/live_pet_motion.json').readAsStringSync())
        as Map<String, dynamic>;

/// 不依赖原生库的模型：只记参数和画了几次。
class _FakeRig implements LiveRig {
  _FakeRig()
    : params = {
        for (final (i, id) in (_fixture['params'] as List).indexed)
          id as String: i,
      };
  @override
  final Map<String, int> params;
  late final values = List.filled(params.length, 0.0);
  int updates = 0;
  bool disposed = false;
  @override
  void set(int index, double value) => values[index] = value;
  @override
  void update(double dt) => updates++;
  @override
  void draw(Canvas canvas) {}
  @override
  void dispose() => disposed = true;
}

class _Chat extends ChatStorage {
  _Chat(this.pet, [this.sessions = const [], this.last]);

  /// 最后一条回答换成这份内容。
  final Map<String, dynamic>? last;
  final List<({String title, int rounds})> sessions;
  @override
  Future<List<ChatSession>> list(String? term) async => [
    for (final row in sessions)
      if (term != null)
        ChatSession(term)
          ..title = row.title
          ..messages.addAll([
            for (var i = 0; i < row.rounds; i++) ...[
              {'role': 'user', 'content': '问题 $i'},
              if (last != null && i == row.rounds - 1)
                {'role': 'assistant', ...last!}
              else
                {'role': 'assistant', 'content': '第 $i 次回答，写得稍微长一点。'},
            ],
          ]),
  ];
  final String pet;
  Map<String, dynamic>? saved;
  @override
  Future<Map<String, dynamic>> prefs() async => {
    'pet': pet,
    'memory_guide_seen': true,
    'memory_review_seen': true,
  };
  @override
  Future<void> savePrefs(Map<String, dynamic> value) async => saved = value;
  @override
  Future<void> save(
    ChatSession s, {
    bool delete = false,
    String Function(String)? stripInternalProtocol,
  }) async {}
}

class _Store extends WorkspaceStore {
  _Store({required bool developer}) : super(File('unused')) {
    book = Workbook.initial()..developer = developer;
  }
  void setDeveloper(bool value) {
    book.developer = value;
    notifyListeners();
  }
}

void main() {
  late List<_FakeRig> rigs;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    rigs = [];
    LivePetController.debugLoad = () async {
      final rig = _FakeRig();
      rigs.add(rig);
      return rig;
    };
  });
  tearDown(() => LivePetController.debugLoad = null);

  Future<(_Store, _Chat)> open(
    WidgetTester tester, {
    bool developer = true,
    String pet = 'live',
    Size size = const Size(400, 890),
    double scale = 1,
    bool still = false,
    bool active = true,
    Brightness brightness = Brightness.light,
    List<({String title, int rounds})> sessions = const [],
    Map<String, dynamic>? last,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    final store = _Store(developer: developer),
        chat = _Chat(pet, sessions, last);
    final dock = AiDock();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      dock.dispose();
      store.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            disableAnimations: still,
          ),
          child: child!,
        ),
        home: Stack(
          children: [
            AssistantPage(
              store,
              storage: chat,
              dock: dock,
              active: active,
              bottomInset: 80,
            ),
            Positioned(
              left: 16,
              right: 16,
              bottom: 16,
              height: 64,
              child: ListenableBuilder(
                listenable: Listenable.merge([dock, dock.standing]),
                builder: (context, _) => dock.typing || dock.standing.value
                    ? const SizedBox.shrink()
                    : dock.bar(context),
              ),
            ),
          ],
        ),
      ),
    );
    // 动作数据从资源包读取，需要真实的异步。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await _run(tester, 30);
    return (store, chat);
  }

  /// 完整版从 AI 设置页进，默认版从右上角菜单进。
  Future<void> openPetChoice(WidgetTester tester) async {
    if (aiBuiltinEnabled) {
      final page = tester.widget<AssistantPage>(find.byType(AssistantPage));
      unawaited(page.dock!.openSettings());
      await _run(tester, 40);
      await tester.ensureVisible(find.text('陪伴形象'));
    } else {
      await tester.tap(find.byTooltip('更多'));
    }
    await _run(tester, 30);
    await tester.tap(find.text('陪伴形象'));
  }

  LivePetController controller(WidgetTester tester) =>
      tester.widget<LivePetScene>(find.byType(LivePetScene)).controller;

  test('动作引擎和网页样片一致', () {
    var seed = 20261222;
    double random() =>
        (seed = (seed * 1103515245 + 12345) & 0x7fffffff) / 0x80000000;
    final rig = _FakeRig();
    final clips = Clip.parse(
      jsonDecode(File('assets/live2d/motions.json').readAsStringSync()),
    );
    final actor = Actor(rig, clips, random)..start();
    final ops = _fixture['ops'] as List, labels = _fixture['labels'] as List;
    final samples = _fixture['samples'] as Map<String, dynamic>;
    var t = 0.0, last = 0.0, op = 0, label = 0;
    for (var i = 0; i < _fixture['frames']; i++) {
      while (op < ops.length && ops[op][0] == i) {
        final o = ops[op++] as List;
        double n(int k) => (o[k] as num).toDouble();
        switch (o[1]) {
          case 'mood':
            actor.setMood(o[2]);
          case 'btn':
            o[2] == 'talk' ? actor.speak() : actor.button(o[2]);
          case 'down':
            actor.press(n(2), n(3), n(2), n(3));
          case 'move':
            actor.drag(n(2), n(3), n(2), n(3));
          case 'up':
            actor
              ..release()
              ..leave();
          case 'type':
            actor.type(o[2]);
          case 'send':
            actor.send();
        }
      }
      t += i % 7 == 3 ? 33.3 : 16.6;
      final dt = (t - last) / 1000;
      last = t;
      actor.frame(t, dt < .05 ? dt : .05);
      if (label + 1 < labels.length && labels[label + 1][0] == i) label++;
      expect(actor.label, labels[label][1], reason: '第 $i 帧的状态');
      final want = samples['$i'] as List?;
      if (want == null) continue;
      // 镜头跟着胯走，和网页样片的算法不同，其余参数仍逐个比对。
      double body(String id) => (want[rig.params[id]! + 1] as num).toDouble();
      expect(
        actor.m.lean,
        closeTo(
          Motion.hipShift(body('ParamBodyAngleX'), body('ParamBodyAngleZ')),
          1e-4,
        ),
        reason: '第 $i 帧 lean',
      );
      for (final MapEntry(key: id, value: k) in rig.params.entries) {
        expect(rig.values[k], closeTo(want[k + 1], 1e-4), reason: '第 $i 帧 $id');
      }
    }
    expect(op, ops.length);
  });

  test('歪头时点耳朵也能点中', () {
    // 坐标是真实模型歪头 ±15 度时两只耳朵的中心。
    for (final (tilt, a, b) in const [
      (0.0, 728.0, 289.0),
      (0.0, 311.0, 271.0),
      (15.0, 817.0, 351.0),
      (15.0, 419.0, 226.0),
      (-15.0, 626.0, 252.0),
      (-15.0, 218.0, 342.0),
    ]) {
      final actor = Actor(
        _FakeRig(),
        Clip.parse(
          jsonDecode(File('assets/live2d/motions.json').readAsStringSync()),
        ),
        () => .5,
      )..start();
      actor.m
        ..lean = 0
        ..tilt = tilt * math.pi / 180;
      actor
        ..press(a, b, a, b)
        ..release();
      expect(actor.label, '耳朵好痒～', reason: '歪 $tilt 度，点 $a, $b');
    }
  });

  test('身体怎么动，衣服不拉长、手不离开裙子', () {
    // 点位取自真实模型：胸口两点、裙上手边一点、两只手各一点、头顶。
    final mesh = {
      'ArtMeshTopwear3': [360.0, 800.0, 700.0, 980.0, 530.0, 1420.0],
      'ArtMeshHandwearR4': [540.0, 1420.0],
      'ArtMeshHandwearL': [530.0, 1430.0],
      'ArtMeshFace': [530.0, 400.0],
    };
    final ids = [...mesh.keys],
        rest = [for (final p in mesh.values) Float32List.fromList(p)];
    final params = {for (final (i, id) in Body.controls.indexed) id: i};
    double far(Float32List p, int a, int b) => math.sqrt(
      math.pow(p[a * 2] - p[b * 2], 2) +
          math.pow(p[a * 2 + 1] - p[b * 2 + 1], 2),
    );
    for (var mask = 0; mask < 32; mask++) {
      final body = Body(params, ids, (i) => rest[i]);
      for (var i = 0; i < 5; i++) {
        final up = mask >> i & 1 == 1;
        expect(body.set(i, i == 4 ? (up ? 1 : 0) : (up ? 10 : -10)), isTrue);
      }
      body.update(1 / 60);
      final dress = body.points(0),
          right = body.points(1),
          left = body.points(2);
      expect(far(dress, 0, 1) / far(rest[0], 0, 1), closeTo(1, .025));
      for (final (hand, from) in [(right, rest[1]), (left, rest[2])]) {
        for (var k = 0; k < 2; k++) {
          expect(
            hand[k] - from[k],
            closeTo(dress[4 + k] - rest[0][4 + k], 1),
            reason: '组合 $mask',
          );
        }
      }
    }
    // 呼吸只带动头两三个像素。
    final body = Body(params, ids, (i) => rest[i])..update(0);
    final still = body.points(3)[1];
    body
      ..set(4, 1)
      ..update(0);
    expect(still - body.points(3)[1], inInclusiveRange(1, 5));
    expect(body.set(5, 1), isFalse);
  });

  test('猫耳怎么动都不拉长，转头时耳根不和发箍脱开', () {
    // 点位取自真实模型：耳尖、耳根上缘、耳根下缘；发箍两端和正中。
    final mesh = {
      'ArtMeshLayerL2': [808.0, 199.0, 645.0, 259.0, 739.0, 369.0],
      'ArtMeshLayerR2': [231.0, 179.0, 394.0, 261.0, 307.0, 375.0],
      'ArtMeshHeadwear2': [312.0, 400.0, 530.0, 180.0, 748.0, 420.0],
    };
    final ids = [...mesh.keys],
        rest = [for (final p in mesh.values) Float32List.fromList(p)];
    final params = {
      for (final (i, id) in [...Body.controls, ...Body.ears].indexed) id: i,
    };
    double far(Float32List p, int a, Float32List q, int b) => math.sqrt(
      math.pow(p[a * 2] - q[b * 2], 2) +
          math.pow(p[a * 2 + 1] - q[b * 2 + 1], 2),
    );
    var raw = rest;
    final body = Body(params, ids, (i) => raw[i])..update(0);
    final still = [
      for (var i = 0; i < 3; i++) Float32List.fromList(body.points(i)),
    ];
    for (final up in const [-1.0, -.5, 0.0, 1.0]) {
      for (final flick in const [0.0, 1.0]) {
        for (final id in Body.ears) {
          expect(
            body.set(params[id]!, id.contains('Flick') ? flick : up),
            isTrue,
          );
        }
        body.update(0);
        for (var e = 0; e < 2; e++) {
          final p = body.points(e), why = '耳朵 $e，竖 $up，抖 $flick';
          for (final (a, b) in const [(0, 1), (0, 2), (1, 2)]) {
            expect(
              far(p, a, p, b) / far(still[e], a, still[e], b),
              inInclusiveRange(.8, 1.05),
              reason: why,
            );
          }
          // 上缘藏在发箍底下，不能被拽出来。
          final out = (e == 0 ? 1 : -1) * (p[2] - still[e][2]);
          expect(out, lessThan(20), reason: why);
        }
      }
    }
    for (final id in Body.ears) {
      body.set(params[id]!, 0);
    }
    // 绑定转头到底时，发箍走 46、耳朵只走 11。
    for (final turn in const [-1.0, 1.0]) {
      raw = [
        for (final (i, p) in rest.indexed)
          Float32List.fromList([
            for (var k = 0; k < p.length; k += 2) ...[
              p[k] + turn * (i == 2 ? 46 : 11),
              p[k + 1],
            ],
          ]),
      ];
      body.update(0);
      final band = body.points(2);
      expect(band[2] - still[2][2], closeTo(turn * 46, 1.5));
      for (final (e, end) in const [(0, 2), (1, 0)]) {
        final slip =
            (band[end * 2] - still[2][end * 2]) -
            (body.points(e)[4] - still[e][4]);
        expect(slip.abs(), lessThan(12), reason: '耳朵 $e，转向 $turn');
      }
    }
  });

  testWidgets('没开开发者模式时仍是像素版，设置里也没有立绘选项', (tester) async {
    await open(tester, developer: false);
    expect(find.byType(LivePetScene), findsNothing);
    expect(find.byType(GugaPetRail), findsOneWidget);
    expect(find.text('咕嘎 AI'), findsOneWidget);
    expect(rigs, isEmpty);
    await openPetChoice(tester);
    await _run(tester, 30);
    expect(find.text('小咕嘎  ✓'), findsOneWidget);
    expect(find.text('立绘小咕嘎'), findsNothing);
    expect(find.text('像素小咕嘎'), findsNothing);
  });

  testWidgets('开了开发者模式能在陪伴形象里选立绘，退出后自动换回像素版', (tester) async {
    final (store, chat) = await open(tester, pet: 'guga');
    expect(find.byType(LivePetScene), findsNothing);
    await openPetChoice(tester);
    await _run(tester, 30);
    await tester.tap(find.text('立绘小咕嘎'));
    await _run(tester, 30);
    expect(chat.saved!['pet'], 'live');
    if (aiBuiltinEnabled) {
      await tester.tap(find.byTooltip('返回').last);
      await _run(tester, 40);
    }
    expect(find.byType(LivePetScene), findsOneWidget);

    store.setDeveloper(false);
    await _run(tester, 5);
    expect(find.byType(LivePetScene), findsNothing);
    expect(find.byType(GugaPetRail), findsOneWidget);
    expect(rigs.single.disposed, isTrue);
    await _run(tester, 20);
  });

  testWidgets('立绘在场时浮起的控件不再每帧重算模糊，换回像素版后恢复', (tester) async {
    bool? blurred() => tester
        .widget<BackdropFilter>(
          find
              .descendant(
                of: find.ancestor(
                  of: find.byTooltip('更多'),
                  matching: find.byType(AiGlass),
                ),
                matching: find.byType(BackdropFilter),
              )
              .first,
        )
        .enabled;
    final (store, _) = await open(tester);
    expect(blurred(), isFalse);
    store.setDeveloper(false);
    await _run(tester, 20);
    expect(blurred(), isTrue);
  });

  test('只有立绘在动时，底栏玻璃隔一会儿才重取背景', () {
    final glass = LiquidGlassSceneSource();
    addTearDown(glass.dispose);
    var samples = 0, calm = true;
    glass.addListener(() => samples++);
    void frames(int from, int to) {
      for (var i = from; i < to; i++) {
        glass.frameChanged(Duration(milliseconds: 40 * i));
      }
    }

    frames(0, 50);
    expect(samples, 50, reason: '没有接立绘的页面照旧逐帧取');
    glass.calm = () => calm;
    samples = 0;
    frames(50, 95);
    expect(samples, 4);
    expect(glass.holdCapture, isTrue);
    calm = false;
    samples = 0;
    frames(95, 105);
    expect(samples, 10);
    expect(glass.holdCapture, isFalse);
  });

  testWidgets('加载失败换回像素版并说明', (tester) async {
    LivePetController.debugLoad = () async => throw StateError('坏了');
    await open(tester);
    expect(find.byType(LivePetScene), findsNothing);
    expect(find.byType(GugaPetRail), findsOneWidget);
    expect(find.text('立绘小咕嘎没能加载，先换回像素版'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  });

  if (aiBuiltinEnabled) {
    testWidgets('立绘输入框可直接调强度，滑杆避开多行草稿并保持键盘焦点', (tester) async {
      FlutterSecureStorage.setMockInitialValues({
        'ai.profiles': jsonEncode([
          {
            'key': 'local',
            'url': 'https://example.invalid/v1',
            'model': 'gpt-6.1-sol',
            'effort': 'medium',
          },
        ]),
      });
      await open(
        tester,
        size: const Size(320, 680),
        brightness: Brightness.dark,
      );
      final chip = find.byTooltip('模型与思考强度');
      final slider = find.bySemanticsLabel('思考强度');
      final field = find.byType(TextField);
      final card = find.byKey(const ValueKey('guga-composer-region'));
      expect(chip.hitTestable(), findsOneWidget);
      expect(find.textContaining('对话、附件和查询结果将发送到'), findsNothing);
      await tester.tap(chip);
      await _run(tester, 10);
      expect(slider.hitTestable(), findsOneWidget);
      await tester.tap(chip);
      await _run(tester, 10);
      expect(slider, findsNothing);
      await tester.tap(field);
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await _run(tester, 30);
      expect(
        tester.testTextInput.setClientArgs?['inputAction'],
        'TextInputAction.newline',
      );
      const draft = '零基础教我 Go 语言\n请给我一个例子';
      await tester.enterText(field, draft);
      await _run(tester, 5);
      expect(
        tester.getBottomLeft(field).dy,
        lessThan(tester.getTopLeft(chip).dy),
      );
      await tester.tap(chip);
      await _run(tester, 10);
      expect(
        tester.getBottomLeft(slider).dy,
        lessThan(tester.getTopLeft(card).dy),
      );
      expect(
        find.byKey(const ValueKey('guga-ai-config')).hitTestable(),
        findsOneWidget,
      );
      await tester.tapAt(tester.getTopRight(slider) + const Offset(-12, 22));
      await _run(tester, 20);
      expect(find.text('Ultra'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await _run(tester, 10);
      expect(slider, findsNothing);
      expect(find.textContaining('Ultra'), findsOneWidget);
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      expect(tester.widget<TextField>(field).controller!.text, draft);
    });
  }

  testWidgets('打字时看着写，点她不收输入框，点空白才收', (tester) async {
    await open(tester);
    final pet = controller(tester);
    expect(find.text('在等你'), findsOneWidget);
    expect(find.text('找出下周的空闲时间').hitTestable(), findsNothing);

    await tester.tap(find.byKey(const ValueKey('guga-ai-input')));
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await _run(tester, 40);
    await tester.enterText(find.byType(TextField), '下周哪天有空');
    await _run(tester, 3);
    expect(find.text('在看你写'), findsOneWidget);
    await _run(tester, 100);
    expect(find.text('在听你输入'), findsOneWidget);

    // 输入框贴住键盘，她站的位置不动。
    final stage = tester.getRect(find.byType(LivePetStage));
    final composer = tester.getRect(
      find.byKey(const ValueKey('guga-composer-region')),
    );
    expect(composer.bottom, closeTo(890 - 300 - 8, 1));
    expect(stage, const Rect.fromLTWH(0, 0, 400, 890));

    await tester.tapAt(const Offset(200, 330));
    await _run(tester, 20);
    expect(
      tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
      isTrue,
    );
    expect(pet.actor.act, isNotNull);

    await tester.tapAt(const Offset(12, 180));
    tester.view.viewInsets = FakeViewPadding.zero;
    await _run(tester, 40);
    // 输入框常驻，收起键盘后停回标签栏上方，草稿还在。
    expect(
      tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
      isFalse,
    );
    expect(find.text('下周哪天有空'), findsOneWidget);
    expect(
      tester.getRect(find.byKey(const ValueKey('guga-composer-region'))).bottom,
      closeTo(890 - 80 - 8, 1),
    );
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('看不见就停，减弱动态效果时不排帧', (tester) async {
    await open(tester, active: false);
    final idle = rigs.single.updates;
    await _run(tester, 60);
    expect(rigs.single.updates, idle);

    await open(tester, still: true);
    final still = rigs.last.updates;
    await _run(tester, 60);
    expect(rigs.last.updates, still);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('没人理一分钟后打瞌睡，点一下醒来', (tester) async {
    await open(tester);
    final pet = controller(tester);
    for (var i = 0; i < 700; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(pet.actor.mood, 'sleep');
    final stage = tester.getRect(find.byType(LivePetStage));
    await tester.tapAt(Offset(200, stage.top + 330));
    await _run(tester, 3);
    expect(pet.label.value, '睡醒啦');
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('一轮回答的状态：翻课表、说话、停字后接着翻、回答完', (tester) async {
    final pet = LivePetController();
    await tester.runAsync(pet.load);
    addTearDown(pet.dispose);
    pet.show(pet, visible: true, still: false);
    addTearDown(() => pet.show(pet, visible: false, still: false));
    Future<void> wait(int ms) async {
      for (var t = 0; t < ms; t += 16) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    await wait(100);
    pet.say();
    expect(pet.label.value, '在等你', reason: '没在回答时不动嘴');
    pet.sync(PetMood.work);
    await wait(500);
    expect(pet.label.value, '在翻课表');
    for (var i = 0; i < 10; i++) {
      pet.say();
      await wait(100);
    }
    expect(pet.label.value, '在回答你');
    await wait(1500);
    expect(pet.label.value, '在翻课表');
    pet
      ..say()
      ..sync(PetMood.done);
    await wait(200);
    expect(pet.label.value, '回答完了');
    pet.sync(PetMood.sleep);
    await wait(5200);
    expect(pet.label.value, '在等你');
    pet.show(pet, visible: false, still: false);
    await wait(100);
  });

  final grip = find.byKey(const ValueKey('guga-pet-grip'));
  final logGrip = find.byKey(const ValueKey('guga-pet-log-grip'));
  final again = find.byKey(const ValueKey('guga-pet-again'));
  final log = find.byType(ChatTimeline);

  Future<void> openChat(
    WidgetTester tester,
    String title, {
    int rounds = 1,
    Map<String, dynamic>? last,
  }) async {
    await open(tester, sessions: [(title: title, rounds: rounds)], last: last);
    await tester.tap(find.byTooltip('对话列表'));
    await _run(tester, 40);
    await tester.tap(find.text(title).last);
    await _run(tester, 60);
  }

  testWidgets('面对面：只显示她正在说的这一句，从头到裙摆都站在画面里', (tester) async {
    await openChat(tester, '长对话', rounds: 20);
    expect(log, findsNothing);
    expect(find.textContaining('第 19 次回答'), findsOneWidget);
    expect(find.textContaining('第 18 次回答'), findsNothing);
    expect(find.text('问题 19'), findsNothing, reason: '她开口后气泡收起');
    expect(find.text('在等你'), findsOneWidget);

    final field = tester.getRect(
      find.byKey(const ValueKey('guga-composer-region')),
    );
    final (s, x, y) = LivePetStage.place(const Size(400, 890), 0, 56, 148);
    expect(y + Actor.crown * s, greaterThan(56));
    expect(
      y + Actor.bottom * s,
      inInclusiveRange(field.top - 20, field.bottom),
    );
    expect(x + 530 * s, closeTo(204, 1));
    // 脸在对话框上面。
    expect(y + 700 * s, lessThan(tester.getRect(grip).top));
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('说完停一会儿收起，点「再看刚才那句」又出来', (tester) async {
    await openChat(tester, '闲聊');
    final words = find.textContaining('第 0 次回答');
    expect(words.hitTestable(), findsOneWidget);
    expect(again, findsNothing);
    for (var i = 0; i < 120; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await _run(tester, 30);
    expect(words.hitTestable(), findsNothing);
    await tester.tap(again);
    await _run(tester, 30);
    expect(words.hitTestable(), findsOneWidget);
    expect(again.hitTestable(), findsNothing);

    // 看完整对话时不计时，收起后重新停一会儿。
    await tester.tap(grip);
    for (var i = 0; i < 120; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(logGrip);
    await _run(tester, 90);
    expect(words.hitTestable(), findsOneWidget);
  });

  testWidgets('长回答只说第一段，其余进卡片，点开停在这条回答', (tester) async {
    await openChat(
      tester,
      '讲题',
      rounds: 9,
      last: {
        'content':
            '链式法则就是一层一层剥开。\n\n## 链式法则\n\n'
            '${[for (var i = 0; i < 40; i++) '第 $i 步，先对外层求导，再乘内层的导数。'].join('\n\n')}',
      },
    );
    expect(find.text('链式法则就是一层一层剥开。'), findsOneWidget);
    expect(find.text('链式法则'), findsOneWidget);
    expect(find.textContaining('第 3 步'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('guga-pet-detail')));
    await _run(tester, 60);
    expect(log, findsOneWidget);
    final first = find.textContaining('链式法则就是一层一层剥开');
    const top = 56 + LivePetScene.head;
    expect(tester.getRect(first.last).top, inInclusiveRange(top, top + 90));
    expect(tester.takeException(), isNull);
  });

  testWidgets('没答完时不自动收起，能重试', (tester) async {
    await openChat(
      tester,
      '断网',
      last: {'content': '无法连接到 AI 服务，请检查网络和接口地址', 'failed': true},
    );
    for (var i = 0; i < 200; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('无法连接到 AI 服务').hitTestable(), findsOneWidget);
    expect(again, findsNothing);
  });

  testWidgets('点展开看完整对话，往下拖收回；拖动跟手', (tester) async {
    await openChat(tester, '长对话', rounds: 20);
    await tester.tap(grip);
    await _run(tester, 60);
    expect(log, findsOneWidget);
    expect(find.textContaining('第 18 次回答'), findsOneWidget);
    expect(tester.getTopLeft(log).dy, closeTo(56 + LivePetScene.head, 1));
    expect(controller(tester).onStage.value, isTrue);
    // 标题在抽屉上，从最新的地方看起。
    expect(find.text('长对话').hitTestable(), findsOneWidget);
    final list = tester
        .state<ScrollableState>(
          find.descendant(of: log, matching: find.byType(Scrollable)).first,
        )
        .position;
    expect(list.extentAfter, lessThan(2));

    await tester.drag(logGrip, const Offset(0, 420));
    await _run(tester, 60);
    expect(log, findsNothing);

    // 上拉一小段松手会弹回，拉过一半才展开。
    await tester.drag(grip, const Offset(0, -60));
    await _run(tester, 60);
    expect(log, findsNothing);
    await tester.drag(grip, const Offset(0, -320));
    await _run(tester, 60);
    expect(log, findsOneWidget);

    // 真手指逐帧拖：拖动中重建不能丢掉松手，抽屉不会停在半路。
    for (var i = 0; i < 3; i++) {
      await tester.timedDrag(
        logGrip,
        const Offset(0, 500),
        const Duration(milliseconds: 250),
      );
      await _run(tester, 60);
      expect(log, findsNothing);
      await tester.timedDrag(
        grip,
        const Offset(0, -380),
        const Duration(milliseconds: 250),
      );
      await _run(tester, 60);
      expect(tester.getTopLeft(log).dy, closeTo(56 + LivePetScene.head, 1));
    }

    // 系统返回先收起完整对话，不离开页面。
    await tester.binding.handlePopRoute();
    await _run(tester, 60);
    expect(log, findsNothing);
    expect(find.byType(LivePetScene), findsOneWidget);
  });

  testWidgets('打字时收起说过的话；抽屉展开时不收并贴住末尾', (tester) async {
    await openChat(tester, '长对话', rounds: 20);
    await tester.tap(find.byKey(const ValueKey('guga-ai-input')));
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await _run(tester, 60);
    expect(find.textContaining('第 19 次回答').hitTestable(), findsNothing);
    expect(again, findsNothing);
    await tester.enterText(find.byType(TextField), '那周四呢');
    await _run(tester, 4);
    expect(find.text('在看你写'), findsOneWidget);
    await tester.tapAt(const Offset(12, 180));
    tester.view.viewInsets = FakeViewPadding.zero;
    await _run(tester, 60);
    await tester.tap(again);
    await _run(tester, 60);
    expect(find.textContaining('第 19 次回答').hitTestable(), findsOneWidget);

    await tester.tap(grip);
    await _run(tester, 60);
    await tester.tap(find.byKey(const ValueKey('guga-ai-input')));
    await tester.pump();
    for (var h = 60.0; h <= 300; h += 60) {
      tester.view.viewInsets = FakeViewPadding(bottom: h);
      await _run(tester, 2);
    }
    await _run(tester, 60);
    expect(find.textContaining('第 19 次回答').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('表情写到模型上，换下一个能接着走', (tester) async {
    final pet = LivePetController();
    await tester.runAsync(pet.load);
    addTearDown(pet.dispose);
    final rig = rigs.last;
    double at(String id) => rig.values[rig.params[id]!];
    var t = 0.0;
    void run(double seconds) {
      for (final end = t + seconds; t < end; t += 1 / 60) {
        pet.actor.frame(t, 1 / 60);
      }
    }

    run(1);
    for (final face in PetFace.values.skip(1)) {
      pet.actor.face = face;
      run(1.6);
      expect(
        at('ParamMouthForm'),
        closeTo(face.pose['ParamMouthForm']!, .15),
        reason: face.label,
      );
    }
    pet.actor.face = PetFace.calm;
    run(2);
    expect(pet.actor.m.live.values.every((v) => v.isFinite), isTrue);
  });

  if (aiBuiltinEnabled) {
    test('题后正文 · 立绘小气泡和工具后的新段不提前说出答案，点开对话仍有全文', () {
      const intro = '先看封印的颜色。';
      const quiz =
          '~~~guga_study\n{"title":"路线","questions":[["走哪边？",["左","右"],0,"蓝封向左。"]]}\n~~~';
      const tail = '正确答案在左边。';
      final run = AgentRun('companion')..start();
      final reply = AgentReply(run: run, active: () => true, publish: (_) {})
        ..companion = true
        ..configure(question: '出一题');
      addTearDown(run.finish);
      addTearDown(reply.close);
      final answer = Completion()..text = '$intro\n$quiz\n$tail';
      reply.update(answer);
      expect(reply.saying, contains(intro));
      expect(reply.saying, '$intro\n正在出题…');
      expect(reply.saying, isNot(contains(tail)));
      expect(reply.visible, contains(tail));
      answer.calls[0] = {'id': 'tool'};
      reply.nextRound(answer);
      reply.update(Completion()..text = tail);
      expect(reply.saying, isNot(contains(tail)));
      expect(reply.saying, '$intro\n正在出题…');
      run.studyStep();
      expect(reply.saying, '$intro\n正在核对练习…');
      run.studyStep(completed: false);
      expect(reply.saying, intro);
      expect(Spoken.startIn(answer.text, tail), 0);
      final said = Spoken.of(answer.text);
      expect(said.words, intro);
      expect(said.detail, contains(quiz));
      expect(said.detail, isNot(contains(tail)));
      expect(Spoken.fits(said.detail), isFalse);
      expect(Spoken.titleOf(said.detail), isNot(contains(tail)));
      const code = '~~~dart\n```guga-study\n~~~\n$tail';
      expect(Spoken.of(code).detail, contains(tail));
    });

    testWidgets('立绘气泡 · 出题转核对时只播报等待文字', (t) async {
      const intro = '先看封印的颜色。';
      for (final wait in ['正在出题…', '正在核对练习…']) {
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: PetTalk(
                grip: const SizedBox.shrink(),
                words: '$intro\n$wait',
                studyWait: wait,
                doing: wait == '正在出题…' ? '' : '在核对练习',
                onWords: () {},
              ),
            ),
          ),
        );
        expect(find.text('$intro\n$wait'), findsOneWidget);
        expect(find.bySemanticsLabel(intro), findsOneWidget);
        final node = t.getSemantics(find.bySemanticsLabel(wait));
        expect(node.flagsCollection.isLiveRegion, isTrue);
      }
    });
  }

  test('第一段是她说的话，后面是卡片正文', () {
    final chat = Spoken.of('在呢，**今天**过得怎么样？');
    expect(chat.words, '在呢，今天过得怎么样？');
    expect(chat.detail, '');
    final both = Spoken.of('先看外层。\n\n1. 对外层求导\n2. 乘内层');
    expect((both.words, both.detail), ('先看外层。', '1. 对外层求导\n2. 乘内层'));
    final figure = Spoken.of('```guga-ui\n{}\n```');
    expect(figure.words, '');
    expect(figure.detail, startsWith('```'));
    // 没按约定写的长文，说开头几句，全文留在卡片里。
    final long = '第一句话在这里。' * 30;
    final cut = Spoken.of(long);
    expect(cut.words.length, inInclusiveRange(8, 90));
    expect(cut.detail, long);
    // 第一段稍长但说完整了，正文不再重复它。
    final whole = '${'很长的一句' * 19}。';
    final said = Spoken.of('$whole\n\n正文');
    expect((said.words, said.detail), (whole, '正文'));
    expect(Spoken.titleOf('## 链式法则\n正文'), '链式法则');
    expect(Spoken.titleOf('```guga-ui\n{}\n```\n看图'), '看图');
    expect(
      Spoken.titleOf('```guga\n<card title="从一般式开始" subtitle="第 1 步">\n```'),
      '从一般式开始',
    );
    expect(
      Spoken.titleOf('```guga-card\n{"type":"free_time","data":{}}\n```'),
      '空闲时段',
    );
    // 先查再答：只说查完以后的那一轮。
    const content = '我查一下。\n\n明早第一节是大学物理。';
    expect(Spoken.startIn(content, '明早第一节是大学物理。'), content.indexOf('明早'));
    expect(Spoken.startIn(content, ''), 0);
  });

  test('表情标记不外露，流式写到一半也不露', () {
    const text = '[表情:开心]好呀，走吧。';
    for (var i = 0; i <= text.length; i++) {
      final shown = withoutFaces(text.substring(0, i), streaming: true);
      expect('好呀，走吧。'.startsWith(shown), isTrue, reason: shown);
    }
    expect(faceIn(text), PetFace.happy);
    expect(faceIn('[表情:困]嗯'), isNull);
    expect(withoutFaces('[表情：困]嗯'), '嗯');
    expect(withoutFaces('见 [1] 和 [链接](a)'), '见 [1] 和 [链接](a)');
  });

  for (final (name, size, scale) in [
    ('小屏', const Size(320, 568), 1.0),
    ('大字体', const Size(360, 780), 1.6),
    ('手机横屏', const Size(890, 400), 1.0),
    ('平板横屏', const Size(1280, 800), 1.0),
  ]) {
    testWidgets('$name 首页不溢出，卡片不挡脸', (tester) async {
      await open(tester, size: size, scale: scale, brightness: Brightness.dark);
      expect(tester.takeException(), isNull);
      final stage = tester.getRect(find.byType(LivePetStage));
      final field = tester.getRect(
        find.byKey(const ValueKey('guga-composer-region')),
      );
      final card = tester.getRect(find.byType(PetTalk));
      final (s, x, y) = LivePetStage.place(
        stage.size,
        0,
        56,
        size.height - field.top + 8,
      );
      final face = Rect.fromLTRB(
        stage.left + x + 340 * s,
        stage.top + y + 330 * s,
        stage.left + x + 720 * s,
        stage.top + y + 700 * s,
      );
      expect(face.overlaps(card), isFalse, reason: '$face $card');
      expect(face.top, greaterThan(50));
      expect(face.left, greaterThan(0));
      expect(face.right, lessThan(size.width));
    });
  }
}

/// 她一直在动，不能用 pumpAndSettle。
Future<void> _run(WidgetTester tester, int frames) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}
