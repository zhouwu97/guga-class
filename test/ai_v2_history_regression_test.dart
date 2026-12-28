import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart' show aiBuiltinEnabled;
import 'package:guga_schedule/ai_settings.dart';
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/ai/assistant.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';
import 'package:guga_schedule/features/ai/generative_ui/state.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/turn_history.dart';
import 'package:guga_schedule/features/ai/turn_input.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

const _source =
    '{@state n=3}<slider label="角度" bind:value={n} min={1} max={9}/><text>读数{n}</text>\n';
const _figure = '```guga\n$_source```';
const _initial = '〔图解初始数据，读数3，slider 角度(n) 1–9 初3〕';

class _Saved extends ChatStorage {
  ChatSession? session;

  @override
  Future<Data> prefs() async => {'memory_enabled': false, 'pet': 'off'};

  @override
  Future<List<ChatSession>> list(String? term) async => [
    if (session != null) session!,
  ];

  @override
  Future<void> save(ChatSession s, {bool delete = false}) async {
    session = delete
        ? null
        : ChatSession.read(jsonDecode(jsonEncode(s.toJson())));
  }
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  final stream = StreamController<List<int>>();
  @override
  int get statusCode => 200;

  void emit(String content) {
    final event = jsonEncode({
      'choices': [
        {
          'delta': {'content': content},
        },
      ],
    });
    stream.add(utf8.encode('data: $event\n\n'));
  }

  void finish() {
    stream.add(utf8.encode('data: [DONE]\n\n'));
    unawaited(stream.close());
  }

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => stream.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Headers extends Fake implements HttpHeaders {
  @override
  set contentType(ContentType? value) {}
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
}

class _Request extends Fake implements HttpClientRequest {
  final response = _Response();
  @override
  final headers = _Headers();
  @override
  bool followRedirects = false;
  @override
  void add(List<int> bytes) {}
  @override
  Future<HttpClientResponse> close() async => response;
}

class _Client extends Fake implements HttpClient {
  final request = _Request();
  @override
  Duration? connectionTimeout;
  @override
  Future<HttpClientRequest> postUrl(Uri url) async {
    expect(url.host, 'example.invalid');
    return request;
  }

  @override
  void close({bool force = false}) {}
}

class _Network extends HttpOverrides {
  final client = _Client();
  @override
  HttpClient createHttpClient(SecurityContext? context) => client;
}

Future<void> _pump(WidgetTester t, [int frames = 5]) async {
  for (var i = 0; i < frames; i++) {
    await t.pump(const Duration(milliseconds: 100));
    await t.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

Future<void> _open(WidgetTester t, WorkspaceStore store, _Saved saved) async {
  // 从前台打开，按正式入口的当前权限发出第一包。
  t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(393, 940);
  addTearDown(t.view.reset);
  FlutterSecureStorage.setMockInitialValues({
    'ai.profiles': jsonEncode([
      {'url': 'https://example.invalid/v1', 'key': 'mock', 'model': 'mock'},
    ]),
  });
  await t.pumpWidget(MaterialApp(home: AssistantPage(store, storage: saved)));
  await t.pumpAndSettle();
  if (saved.session != null) {
    await t.tap(find.byTooltip('对话列表'));
    await t.pumpAndSettle();
    await t.tap(find.text(saved.session!.title).last);
    await t.pumpAndSettle();
  }
}

Future<String?> _copy(WidgetTester t) async {
  final messenger = t.binding.defaultBinaryMessenger;
  String? copied;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
    return null;
  });
  try {
    final copy = find.byTooltip('复制回答');
    await t.ensureVisible(copy);
    await t.tap(copy);
    await t.pump();
    return copied;
  } finally {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  }
}

void main() {
  final store = WorkspaceStore(File('unused'));
  setUp(() => store.book = Workbook.initial());
  tearDownAll(store.dispose);

  if (aiBuiltinEnabled) {
    testWidgets('切换偏好不会把刚停止的图解改成源码', (t) async {
      final saved = _Saved();
      final previous = HttpOverrides.current;
      final network = _Network();
      HttpOverrides.global = network;
      addTearDown(() => HttpOverrides.global = previous);
      await _open(t, store, saved);
      await t.enterText(find.byType(TextField).first, '演示角度');
      await t.pump();
      await t.tap(find.byTooltip('发送'));
      await _pump(t);
      final response = network.client.request.response;
      response.emit('$_figure\n');
      await _pump(t);
      expect(find.text('读数3'), findsOneWidget);
      store.book.uiLanguage = UiLanguage.legacy;
      await t.tap(find.byTooltip('停止'));
      await _pump(t);
      response.finish();
      await _pump(t);
      expect(find.text('已停止'), findsOneWidget);
      expect(find.text('读数3'), findsOneWidget);
      expect(await _copy(t), '[互动图解]');
    });

    testWidgets('停止后从聊天页复制回答只带图解占位和图外文字', (t) async {
      final saved = _Saved();
      final previous = HttpOverrides.current;
      final network = _Network();
      HttpOverrides.global = network;
      addTearDown(() => HttpOverrides.global = previous);
      await _open(t, store, saved);
      await t.enterText(find.byType(TextField).first, '展示表格');
      await t.pump();
      await t.tap(find.byTooltip('发送'));
      await _pump(t);
      final response = network.client.request.response;
      response.emit(
        '本月汇总\n```guga\n{@const file_table=[183,"未公开"]}\n'
        '<text>共{file_table[0]}件</text>\n```\n',
      );
      await _pump(t);
      expect(find.text('共183件'), findsOneWidget);
      await t.tap(find.byTooltip('停止'));
      await _pump(t);
      response.finish();
      await _pump(t);
      expect(find.text('已停止'), findsOneWidget);
      expect((await _copy(t))?.trim(), '本月汇总\n[互动图解]');
    });

    testWidgets('默认 v2 围栏先闭合，流式中操作后保存仍保留读数，切旧版重开仍可操作', (t) async {
      final saved = _Saved();
      final previous = HttpOverrides.current;
      final network = _Network();
      HttpOverrides.global = network;
      addTearDown(() => HttpOverrides.global = previous);
      await _open(t, store, saved);
      await t.enterText(find.byType(TextField).first, '演示角度');
      await t.pump();
      await t.tap(find.byTooltip('发送'));
      await _pump(t);
      final response = network.client.request.response;
      expect(response.stream.hasListener, isTrue);
      response.emit('$_figure\n');
      await _pump(t);
      expect(find.byType(GugaLangView), findsOneWidget);
      final slider = find.byKey(const ValueKey('guga-slider-n'));
      t.widget<Slider>(slider).onChanged!(7);
      await _pump(t);
      expect(find.text('读数7'), findsOneWidget);
      response.emit('结束。');
      response.finish();
      for (var i = 0; i < 80 && saved.session == null; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await _pump(t);
      }
      expect(saved.session!.messages.last['content'], '$_figure\n结束。');
      expect(find.text('读数7'), findsOneWidget);
      expect(saved.session!.messages.last['uiLanguage'], 'v2');
      await t.pumpWidget(const SizedBox());
      await t.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('guga-v2-replay-');
        ChatStorage open() =>
            ChatStorage(root: dir, keyProvider: () async => List.filled(32, 5));
        try {
          await open().save(saved.session!);
          saved.session = (await open().list(store.book.active.id)).single;
        } finally {
          await dir.delete(recursive: true);
        }
      });
      store.book.uiLanguage = UiLanguage.legacy;
      await _open(t, store, saved);
      expect(find.text('读数3'), findsOneWidget);
      t.widget<Slider>(slider).onChanged!(6);
      await t.pumpAndSettle();
      expect(find.text('读数6'), findsOneWidget);
      expect(await _copy(t), '[互动图解]\n结束。');
    });

    testWidgets('旧版重开无标记历史，只识别独立闭合的 guga 围栏，普通代码和裸标签不执行', (t) async {
      store.book.uiLanguage = UiLanguage.legacy;
      final saved = _Saved()
        ..session = (ChatSession(store.book.active.id)
          ..record('user', '以前的会话')
          ..record(
            'assistant',
            '<card>不是图解</card>\n$_figure\n```dart\n<card>代码</card>\n```',
          ));
      await _open(t, store, saved);
      expect(find.byType(GugaLangView), findsOneWidget);
      expect(find.text('读数3'), findsOneWidget);
      expect(find.byType(CodeCard), findsOneWidget);
      expect(
        await _copy(t),
        '<card>不是图解</card>\n[互动图解]\n```dart\n<card>代码</card>\n```',
      );
    });

    testWidgets('明确旧版生成的组件代码切到新版后仍是代码', (t) async {
      final saved = _Saved()
        ..session = (ChatSession(store.book.active.id)
          ..record('user', '代码示例')
          ..record('assistant', _figure)['uiLanguage'] = 'legacy');
      await _open(t, store, saved);
      expect(find.byType(GugaLangView), findsNothing);
      expect(find.byType(CodeCard), findsOneWidget);
      expect(await _copy(t), _figure);
    });
  }

  test('无标记历史的未闭合围栏和普通代码片段不当作 v2 图解复制', () {
    for (final value in [
      '```guga\n$_source',
      '````markdown\n$_figure\n````',
      '普通正文\n<card>示例</card>',
    ]) {
      expect(copyableReply(value.trim(), uiLanguage: null), value.trim());
    }
  });

  group('追问只读取当前图解', () {
    late ChatSession session;
    late GugaUiStateRegistry figures;
    setUp(() {
      session = ChatSession(store.book.active.id)..record('user', '演示角度');
      session.record('assistant', _figure).addAll({
        'uiLanguage': 'v2',
        'runId': 'first',
      });
      final scope = GugaUiStateRegistry.scopeKey(
        workspaceId: session.term,
        sessionId: session.id,
        messageId: 'first',
        cardId: 'guga',
      );
      figures = GugaUiStateRegistry()
        ..rememberControls('$scope/0', _source, {'n': 7});
      addTearDown(figures.disposeAll);
    });

    String request(String question) {
      final input = TurnInput.prepare(
        session: session,
        input: question,
        files: [],
        profiles: AiProfiles([]),
        disabled: {},
        notice: fail,
      )!;
      input.recordQuestion(reviewOrigin: null);
      final history = TurnHistory.prepare(
        session: session,
        decision: input.decision,
        term: store.book.active,
        question: question,
        content: input.content,
        contextualInput: false,
        figures: figures,
        cards: () => null,
        allowAvailability: false,
      );
      // 明确换题后只剩本轮问题。
      if (history.messages.length == 1) return '';
      final answer = history.messages.firstWhere(
        (m) => m['role'] == 'assistant',
      );
      return answer['content'] as String;
    }

    test('紧邻图解带操作帧，隔轮保留初始摘要，措辞不改变范围', () {
      const value = '{"图1":{"n":7}}';
      expect(request('解释刚才的读数'), contains(value));
      session.record('assistant', '这是当前读数。')['uiLanguage'] = 'v2';
      expect(request('刚才的角度是怎么计算的？'), _initial);
      session.record('assistant', '计算过程。')['uiLanguage'] = 'v2';
      expect(request('介绍二分查找'), _initial);
      session.messages.removeLast();
      expect(request('换个话题，介绍二分查找'), _initial);
      expect(session.messages[1]['content'], _figure);
    });

    test('追问新图或销毁会话后不沿用老图的读数', () {
      session.record('user', '刚才的情况再画一张图');
      session.record('assistant', _figure).addAll({
        'uiLanguage': 'v2',
        'runId': 'second',
      });
      expect(request('解释刚才的角度'), isNot(contains('当前图解控件读数')));
      session.messages.removeRange(2, session.messages.length);
      final other = GugaUiStateRegistry.scopeKey(
        workspaceId: session.term,
        sessionId: 'other',
        messageId: 'first',
        cardId: 'guga',
      );
      figures.rememberControls('$other/0', _source, {'n': 5});
      figures.clearSession(session.id);
      // 会话读数已清空，仍可提供紧邻原件，不能附加本会话或其他会话的读数。
      expect(request('解释刚才的角度'), '〔图 1 原件〕\n$_figure');
      expect(session.context[1]['content'], _initial);
      expect(session.messages[1]['content'], _figure);
      expect(figures.controlValues('$other/0', _source), {'n': 5});
      figures.disposeAll();
      expect(figures.controlValues('$other/0', _source), isEmpty);
    });

    test('出现工具调用后不跨轮借用读数，存量配置不影响正常追问', () {
      session.record('user', '刚才那天有课吗？');
      session.record('assistant', '已经查过。').addAll({
        'uiLanguage': 'v2',
        'tools': ['schedule'],
      });
      expect(request('解释刚才的角度'), _initial);
      expect(session.messages[1]['content'], _figure);
      session.messages.removeRange(2, session.messages.length);
      store.book.uiLanguage = UiLanguage.legacy;
      expect(request('解释刚才的角度'), contains('当前图解控件读数'));
    });

    test('同条回答含旧图和新版图时不能重新拼入旧图原始协议', () {
      session.messages[1]['content'] =
          '$_figure\n```guga-ui\n{"kind":"start","secret":"old"}\n```';
      final previous = request('刚才角度变了吗？');
      expect(previous, contains('当前图解控件读数'));
      expect(previous, isNot(contains('secret')));
    });
  });
}
