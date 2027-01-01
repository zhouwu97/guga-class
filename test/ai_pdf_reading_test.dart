import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:guga_schedule/edition.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/agent_context.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/answer_sources.dart';
import 'package:guga_schedule/features/ai/chat_dispatch.dart';
import 'package:guga_schedule/features/ai/chat_turn.dart';
import 'package:guga_schedule/features/ai/memory/memory_service.dart';
import 'package:guga_schedule/features/ai/memory/memory_store.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/message_time.dart';
import 'package:guga_schedule/features/ai/model_adapter.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_settings.dart';
import 'package:guga_schedule/features/ai/files/document.dart';
import 'package:guga_schedule/features/ai/files/pdf_reading.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/study/topic.dart';
import 'package:guga_schedule/features/ai/turn_input.dart';
import 'package:guga_schedule/features/ai/turn_history.dart';
import 'package:guga_schedule/features/ai/generative_ui/state.dart';

import 'ai_loopback.dart';

class _LocalProfiles extends AiProfiles {
  _LocalProfiles(this.endpoint)
    : super([
        {'model': endpoint.model, 'web_mode': 'off'},
      ]);
  @override
  final AiEndpoint endpoint;
  @override
  Future<void> remember(AiEndpoint e, ModelAdapter adapter) async {}
}

ChatAttachment _file(String name, String unit, List<String> pages) => (
  name: name,
  content: SelectedDocument.restore({
    'unit': unit,
    'parts': [
      for (final (i, text) in pages.indexed) [i + 1, text],
    ],
  }),
  image: null,
  mime: null,
  view: null,
);

TurnInput _prepare(List<ChatAttachment> files) => TurnInput.prepare(
  session: ChatSession('term')..provider = 'test',
  input: '请完整读完文件',
  profiles: AiProfiles([]),
  files: files,
  disabled: {},
  notice: fail,
)!;

void main() {
  test('空白文字页只保留笔记位置，直发和分批都不能把它当作练习出处', () {
    final doc =
        _file('讲义.pdf', '页', ['有正文', '', '  ', '末页']).content
            as SelectedDocument;
    final reading = PdfReading([doc]);
    final batches = reading.batches(
      capacity: 16000,
      maxBatches: 3,
      question: '读讲义',
    );
    expect(batches.expand((b) => b.pages), hasLength(4));
    expect(batches.expand((b) => b.sourcePages), [(1, 1), (1, 4)]);
    expect(reading.sourcePages(images: false), [(1, 1), (1, 4)]);
  });

  for (final pictureFirst in [true, false]) {
    test('混传短页和整份图文，批次同时为图片与每段输出留空间 $pictureFirst', () {
      final page = (_file('图文.pdf', '页', ['图题']).content as SelectedDocument)
          .withPageReader(
            (_) async => Uint8List.fromList([255, 216, 255, 217]),
          );
      final text =
          _file('文字.pdf', '页', List.filled(200, '短句')).content
              as SelectedDocument;
      final reading = PdfReading(pictureFirst ? [page, text] : [text, page]);
      final batches = reading.batches(
        capacity: 258000,
        maxBatches: 8,
        question: '提炼共同点',
      );
      final images = pictureFirst ? 1 : 2;
      final rows = batches.expand((b) => b.pages);
      expect(rows.length, 201);
      expect(rows.where((row) => row.first == images), hasLength(1));
      expect(
        rows.where((row) => row.first != images).map((row) => row.last),
        orderedEquals(List.generate(200, (i) => i + 1)),
      );
      for (final batch in batches) {
        expect(
          batch.pages.length +
              batch.pages.where((p) => p.first == images).length * 2,
          lessThanOrEqualTo(28),
        );
      }
    });
  }
  test('单发文件只接续同接收方、已通过可见历史投影的上一句普通原话', () {
    final term = LocalTerm.create('本学期');
    final session = ChatSession(term.id)..provider = 'test';
    final old = session.record('user', '用图带我入门，先别公布答案')..['inputVersion'] = 2;
    session.record('assistant', '请把材料发来');
    final input = TurnInput.prepare(
      session: session,
      input: '',
      profiles: AiProfiles([]),
      files: [
        _file('自读.pdf', '页', ['阅读材料']),
      ],
      disabled: {},
      notice: fail,
    )!..approveFullPdfText();
    input.recordQuestion(reviewOrigin: null);
    final history = TurnHistory.prepare(
      session: session,
      decision: input.decision,
      term: term,
      content: input.content,
      question: input.question,
      contextualInput: true,
      figures: GugaUiStateRegistry(),
      cards: () => null,
      allowAvailability: false,
    );
    String? prior({String source = 'test', Set<String> sensitive = const {}}) =>
        history.previousPdfRequest(
          session,
          previousProvider: source,
          recipient: 'test',
          credentials: sensitive,
        );
    expect(prior(), '用图带我入门，先别公布答案');
    expect(prior(source: 'another'), isNull);
    expect(prior(sensitive: {'带我入门'}), isNull);
    for (final flag in [
      'hasAttachments',
      'hasImages',
      'fromCard',
      'studyIntent',
      'userSkills',
      'continues',
      'originalInput',
      'webQuery',
    ]) {
      old[flag] = true;
      expect(prior(), isNull, reason: flag);
      old.remove(flag);
    }
    old['content'] = '移动或替换了的历史';
    expect(prior(), isNull);
  });
  test('手选页图逐张计入正式窗口，不能仅按占位字数估算', () {
    int size(int count, int bytes) {
      final context = AgentContext('', 0, null, visualization: false);
      context.assemble([
        <String, dynamic>{
          'role': 'user',
          'content': [
            {'type': 'text', 'text': '请看材料'},
            for (var i = 0; i < count; i++)
              {
                'type': 'image_url',
                'image_url': {'url': 'data:image/jpeg;base64,${'A' * bytes}'},
              },
          ],
        },
      ], layer: '');
      return context.size([], 100000);
    }

    final one = size(1, 32);
    expect(one, size(1, 16000));
    expect(one - size(0, 0), greaterThanOrEqualTo(PdfBatch.imageCost));
    expect(size(3, 32) - one, greaterThanOrEqualTo(PdfBatch.imageCost * 2));
  });

  test('整份图文单独计算时限，普通文件、请求上限及原任务不变', () {
    final original = AgentBudget();
    expect(PdfReading.wholeDeadline(65), PdfReading.wholeDeadline(64));
    expect(PdfReading.wholeDeadline(0), original.deadline);
    expect(PdfReading.wholeDeadline(47), const Duration(minutes: 15));
    expect(PdfReading.wholeDeadline(200), const Duration(minutes: 19));
    final budget = AgentBudget(deadline: PdfReading.wholeDeadline(47));
    expect(budget.remainingModels, original.remainingModels);
    expect(original.deadline, const Duration(minutes: 3));
  });
  test('同样的提问不授予全文权限，选择只用于本轮 PDF，混合文件按目录编号', () {
    final files = [
      _file('a.pdf', '行', ['ordinary.txt']),
      _file('b.pdf', '页', ['p1-only', '', 'p3-only']),
      _file('b.pdf', '页', ['other-document']),
    ];
    final input = _prepare(files);
    expect(input.hasReadablePdf, isTrue);
    expect(input.pdfReading, isNull);
    expect(input.content, isNot(contains('p1-only')));
    input.approveFullPdfText();
    expect(input.pdfReading, isNotNull);
    expect(input.content, isNot(contains('p1-only')));
    expect(input.question, '请完整读完文件');
    input.recordQuestion(reviewOrigin: null);
    expect(jsonEncode(input.session.messages), isNot(contains('p1-only')));
    expect(_prepare(files).pdfReading, isNull);
    final noPdf = _prepare([files.first])..approveFullPdfText();
    expect(noPdf.hasReadablePdf, isFalse);
    expect(noPdf.pdfReading, isNull);
  });
  group('本轮端到端', () {
    late ModelLoopback model;
    late HttpClient client;
    late AgentRun run;
    late TurnInput input;
    final pages = [
      for (var i = 1; i <= 47; i++) '开头-$i\n${'投影📐文' * 200}\n结尾-$i',
    ];
    final all = [
      for (final (i, page) in pages.indexed)
        {'file': 2, 'page': i + 1, 'text': page},
    ];
    final stages = <String>[];
    setUp(() async {
      model = await ModelLoopback.start();
      client = LoopbackHttp().createHttpClient(null);
      addTearDown(() => client.close(force: true));
      stages.clear();
      input = _prepare([
        _file('notes.txt', '行', ['not-in-pdf']),
        _file('book.pdf', '页', pages),
      ])..approveFullPdfText();
    });

    const exercise =
        '```guga-study\n{"title":"练习","questions":[["选一项",["甲","乙"],0,"说明",{"file":1,"page":2}]]}\n```';

    Future<AnswerSources> dispatch(
      List<ChatAttachment> files, {
      bool compact = false,
    }) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final term = LocalTerm.create('本地测试');
      final chat = ChatSession(term.id);
      final settings = _LocalProfiles(model.endpoint);
      if (compact) {
        for (var i = 0; i < 4; i++) {
          chat.record('user', '问题 $i');
          chat.record('assistant', '第 $i 轮说明' * 100);
        }
      }
      input = TurnInput.prepare(
        session: chat,
        input: '按资料讲解',
        profiles: settings,
        files: files,
        disabled: const {},
        notice: fail,
      )!;
      final policy = MemoryPolicy(
        memoryEnabled: false,
        activeSessionId: chat.id,
        activeWorkspaceId: term.id,
        providerUrl: model.endpoint.url,
      );
      final turn = HttpOverrides.runWithHttpOverrides(
        () => ChatTurn(
          target: chat,
          budget: AgentBudget(policy: settings.taskLimits),
          isCurrent: () => true,
          publish: (_) {},
          onTimeout: () => fail('不应超时'),
        ),
        LoopbackHttp(),
      );
      turn.client.findProxy = (_) => 'DIRECT';
      addTearDown(turn.stop);
      final before = turn.sources;
      if (compact) before.pdfPages.add((1, 3));
      final request = ChatDispatch(
        turn: turn,
        input: input,
        settings: settings,
        endpoint: model.endpoint,
        term: term,
        policy: policy,
        service: MemoryService(store: MemoryStore()),
        figures: GugaUiStateRegistry(),
        cards: () => null,
      );
      if (compact) model.reply('旧记录摘要');
      model.tool('read_file', {'file': 1, 'part': 2});
      model.reply(exercise);
      model.reply('[{"id":0,"answers":[0]}]');
      final ok = await request.execute(
        allowTavily: false,
        autoCompact: compact,
        previousUsage: 40000,
        informRecipient: () async => false,
        approveContext: (_) async => false,
        onSent: turn.markSent,
        notice: fail,
        currentPolicy: () => turn.active() ? policy : null,
      );
      expect(turn.finish(success: ok), isTrue);
      expect(request.compressed, compact);
      if (compact) expect(turn.sources, isNot(same(before)));
      expect(
        jsonEncode(model.bodies[compact ? 2 : 1]['messages']),
        contains('第二页正文'),
      );
      expect(chat.messages.last['studyPages'], [
        [1, 2],
      ]);
      return turn.sources;
    }

    ChatAttachment manualPdf(bool scan) {
      final doc =
          _file('同名.pdf', '页', scan ? ['', ''] : ['首页', '第二页正文', '未读']).content
              as SelectedDocument;
      return (
        name: '同名.pdf',
        content: doc.withPageImages({
          1: Uint8List.fromList([255, 216, 1, 255, 217]),
        }),
        image: null,
        mime: null,
        view: null,
      );
    }

    test('自动压缩重建工具后保留手选和按需页，丢弃旧出处', () async {
      final sources = await dispatch([manualPdf(false)], compact: true);
      expect(sources.pdfPages, {(1, 1), (1, 2)});
      expect(sources.fields(exercise)['studyDocuments'], isNull);
      expect(studyPageLabel(sources.fields(exercise), 1, 2), '第 2 页');
    }, skip: !fullEdition);

    test('多文档出处按气泡顺序存取，只保留被引用的编号', () async {
      await dispatch([
        manualPdf(true),
        manualPdf(false),
        _file('附录.pdf', '页', ['附录正文']),
      ]);
      final chat = input.session;
      final row = chat.messages.last;
      expect(row['studyPages'], [
        [1, 2],
      ]);
      expect(row['studyDocuments'], [
        [1, 2],
      ]);
      expect(studyPageLabel(row, 1, 2), '文档 2 · 第 2 页');
      final saved = jsonEncode(chat.toJson());
      expect(saved, isNot(contains('第二页正文')));
      expect(saved, isNot(contains('data:image')));
      Data reopen() =>
          ChatSession.read(jsonDecode(jsonEncode(chat.toJson()))).messages.last;
      expect(reopen()['studyDocuments'], [
        [1, 2],
      ]);
      expect(studyPageLabel(reopen(), 1, 2), '文档 2 · 第 2 页');
      for (final bad in [
        null,
        [
          [1, 4],
        ],
        [
          [2, 2],
        ],
        [
          [1, '正文'],
        ],
        [
          [1, 1],
          [1, 2],
        ],
      ]) {
        row['studyDocuments'] = bad;
        final restored = reopen();
        expect(restored['studyDocuments'], isNull);
        expect(studyPageLabel(restored, 1, 2), '第 2 页');
        expect(restored['studyPages'], [
          [1, 2],
        ]);
      }
    }, skip: !fullEdition);

    Future<Completion> send({
      int window = 32000,
      bool responses = false,
      AgentBudget? budget,
      AnswerSources? sources,
      bool Function()? current,
      String? previous,
    }) {
      run = AgentRun('book', budget: budget)..start();
      if (responses) {
        run.adapter = ModelAdapter(model.endpoint)..confirmResponses();
      }
      model.responses = responses;
      addTearDown(run.finish);
      return runAgent(
        client,
        model.endpoint,
        LocalTerm.create('测试')..start = DateTime(2025, 1, 6),
        [
          {'role': 'user', 'content': previous ?? 'earlier-private-question'},
          {
            'role': 'assistant',
            'content': previous == null
                ? 'earlier-private-answer'
                : '不要回放的长回复' * 5200,
          },
          TimedUserMessage.attach({
            'role': 'user',
            'content': input.content,
          }, 1736254800000),
        ],
        budget: window,
        run: run,
        update: (_) {},
        onTool: (_) {},
        onStage: stages.add,
        stillActive: current,
        decision: input.decision,
        userText: input.question,
        hasAttachments: true,
        pdfReading: input.pdfReading,
        pdfReference: input.pdfReference,
        previousPdfQuestion: previous,
        answerSources: sources,
        extraTools: input.fileTools(() => true, pdfPages: sources?.pdfPages),
      );
    }

    void followUp(Future<Uint8List?> Function(int) render) {
      final doc =
          _file('材料.pdf', '页', [for (var n = 1; n <= 8; n++) '正文-$n']).content
              as SelectedDocument;
      input = TurnInput.prepare(
        session: ChatSession('term')..provider = 'test',
        input: '对照这些图再讲一次',
        profiles: AiProfiles([]),
        files: const [],
        disabled: {},
        notice: fail,
        study: StudyIntent.quote,
        citation: StudyQuote.explanation('前面讲到的材料'),
        pdfFollowUp: true,
        lessonPdf: doc.withPageReader(render),
      )!;
      expect(input.pdfReference, isNotNull);
    }

    List<String> urls(Data body) => [
      for (final row in body['messages'] as List)
        if (row['content'] is List)
          for (final part in row['content'])
            if (part['type'] == 'image_url') part['image_url']['url'] as String,
    ];

    Uint8List pageImage(int page) =>
        Uint8List.fromList([255, 216, page, 255, 217]);

    test('原页回看按窗口连续读取，短资料可超过三张，复查页不重复渲染', () async {
      final rendered = <int>[];
      followUp((page) async {
        rendered.add(page);
        return pageImage(page);
      });
      model
        ..batch('read_file', 4, (i) => {'file': 1, 'part': 4 - i})
        ..batch('read_file', 2, (i) => {'file': 1, 'part': 4 + i})
        ..reply('ok');
      await send();
      expect(model.bodies, hasLength(3));
      expect(urls(model.bodies.first), isEmpty);
      for (final count in [4, 5]) {
        final packet = model.bodies[count - 3];
        final pages = [for (var i = 1; i <= count; i++) i];
        expect(urls(packet), [
          for (final n in pages)
            'data:image/jpeg;base64,${base64Encode(pageImage(n))}',
        ]);
        expect(jsonEncode(packet), contains('物理页码排列：${jsonEncode(pages)}'));
      }
      expect(rendered, unorderedEquals([1, 2, 3, 4, 5]));
      expect(
        jsonEncode(model.bodies.first['tools']),
        isNot(contains('每轮最多 3 张图')),
      );
      expect(input.session.messages, isEmpty);
    });

    void askPages(int count) {
      model.batch('read_file', count, (i) => {'file': 1, 'part': i + 1});
    }

    for (final byWindow in [true, false]) {
      test('原页回看按${byWindow ? "窗口" : "输入预算"}取图，保留所有已读正文并告知缺页', () async {
        final rendered = <int>[];
        followUp((page) async {
          rendered.add(page);
          return pageImage(page);
        });
        askPages(6);
        model.reply('按已读材料作答');
        final result = await send(
          window: byWindow ? 16000 : 32000,
          budget: byWindow
              ? AgentBudget(requestLimit: 2)
              : AgentBudget(policy: const TaskLimits(input: 24000)),
        );
        expect(result.text, '按已读材料作答');
        expect(model.bytes, hasLength(2));
        final last = model.bodies.last;
        final images = urls(last);
        expect(images.length, inInclusiveRange(1, 5));
        expect(rendered.length, lessThan(6));
        final text = jsonEncode(last['messages']);
        expect(text, contains(byWindow ? '窗口不足' : '预算不足'));
        expect(text, contains('根据已读内容作答'));
        if (byWindow) expect(text, contains('用已取得的材料与结果直接回答'));
        for (var page = 1; page <= 6; page++) {
          expect(text, contains('正文-$page'));
        }
      });
    }

    test('原页回看含封装超出 32 MiB 时本地缩减，并保留一一对应的页码', () async {
      final rendered = <int>[];
      followUp((page) async {
        rendered.add(page);
        // 六张编码后恰好低于上限，加上问题、正文和工具描述后超限。
        final image = Uint8List(PdfBatch.maxBytes - 32);
        image.setAll(0, [255, 216, page]);
        image.setAll(image.length - 2, [255, 217]);
        return image;
      });
      askPages(6);
      model.reply('ok');
      await send();
      expect(rendered, unorderedEquals([1, 2, 3, 4, 5, 6]));
      expect(model.bytes, hasLength(2));
      expect(model.bytes.last.length, inInclusiveRange(25 << 20, 32 << 20));
      final text = utf8.decode(model.bytes.last);
      expect(text, contains('物理页码排列：[2,3,4,5,6]'));
      expect(text, contains('请求大小超限，本次未附页图：[1]'));
      expect(text, contains('正文-1'));
      expect(run.budget.counts['modelRequests'], 2);
    }, skip: !fullEdition);

    test('原页回看渲染失败不占名额，不把未读取的页当成已读', () async {
      followUp((page) async {
        if (page == 2) throw const FormatException('unreadable');
        return page == 3 ? Uint8List(2) : pageImage(page);
      });
      askPages(6);
      model.reply('ok');
      await send(responses: true);
      final packet = model.bodies.last;
      expect(urls(packet).length, 4);
      final text = jsonEncode(packet['messages']);
      expect(text, contains('物理页码排列：[1,4,5,6]'));
      expect(text, contains('页图读取失败，本次未附页图：[2,3]'));
      expect(text, contains('正文-2'));
    });

    test('原页回看渲染期间撤权，不发送正文和图像', () async {
      var active = true;
      followUp((page) async {
        active = false;
        return pageImage(page);
      });
      askPages(4);
      model.reply('unused');
      await expectLater(
        send(current: () => active),
        throwsA(isA<AiEndpointException>()),
      );
      expect(model.bytes.length, 1);
      expect(urls(model.bodies.single), isEmpty);
      expect(jsonEncode(model.bodies.single), isNot(contains('正文-')));
    });

    for (final status in [400, 413]) {
      test('原页回看收到接口 $status 时按实际窗口重排或保留正文，不重跑工具', () async {
        final rendered = <int>[];
        followUp((page) async {
          rendered.add(page);
          return pageImage(page);
        });
        askPages(6);
        model.replies.add((r) {
          r.statusCode = status;
          r.write(
            jsonEncode({
              'error': {
                'message': status == 400
                    ? 'maximum context length is 16000 tokens'
                    : 'request too large',
              },
            }),
          );
        });
        model.reply('用现有材料作答');
        expect((await send()).text, '用现有材料作答');
        expect(rendered, unorderedEquals([1, 2, 3, 4, 5, 6]));
        expect(model.bytes.length, 3);
        final packets = model.bodies;
        expect(urls(packets[1]), hasLength(6));
        final last = packets.last;
        expect(urls(last).length, status == 400 ? inInclusiveRange(1, 5) : 0);
        final text = jsonEncode(last['messages']);
        expect(text, contains(status == 400 ? '窗口不足' : '接口请求大小超限'));
        expect(text, contains('正文-6'));
        expect(run.budget.counts['modelRequests'], 3);
      });
    }

    String lastText(Data body) => body['messages'].last['content'] as String;
    List pieces(Data body) =>
        jsonDecode(lastText(body).split('\n').last) as List;

    void notes(
      String sample, {
      bool reportImage = true,
      bool skipLast = false,
      bool wrong = false,
      bool extra = false,
      bool fence = false,
    }) {
      model.replies.add((r) {
        final body = model.bodies.last['messages'].last['content'];
        final text = (body is String ? body : body.first['text']) as String;
        final pages = jsonDecode(text.split('\n').last) as List;
        final records = [
          for (final (i, page) in pages.indexed)
            if (!skipLast || i != pages.length - 1)
              {
                'file': page['file'],
                'page': wrong ? 99 : page['page'],
                'note': sample,
                'imageRead': body is List && reportImage,
              },
        ];
        final description = jsonEncode({
          'pages': [...records, if (extra) records.first],
        });
        r.write(
          model.encode(
            ModelLoopback.answer(
              fence ? '```json\r\n$description\r\n```' : description,
            ),
          ),
        );
      });
    }

    for (final responses in [false, true]) {
      final name = responses ? 'Responses' : 'Chat';
      test('$name 大窗口一次传完原页，排除其他文件，保留时间和用户问题', () async {
        model.reply('收到');
        await send(window: 128000, responses: responses);
        final packet = model.bodies.single;
        expect(pieces(packet), all);
        expect(lastText(packet), startsWith('〔2025-'));
        expect(lastText(packet), contains(input.question));
        expect(jsonEncode(packet), isNot(contains('not-in-pdf')));
        expect(input.content, isNot(contains('结尾-47')));
      });
      test('$name 小窗口无工具分批完整传递，原始页码连贯，不夹带历史，最终可回查原文', () async {
        notes('note-A');
        notes('note-B');
        model.reply('final');
        final reply = await send(responses: responses);
        expect(reply.text, 'final');
        final packets = model.bodies;
        expect(packets, hasLength(3));
        final batches = packets.take(2);
        expect(batches.expand(pieces), all);
        for (final batch in batches) {
          expect(batch['tools'] ?? [], isEmpty);
          expect(lastText(batch), contains(input.question));
          expect(jsonEncode(batch), isNot(contains('earlier-private')));
          expect(jsonEncode(batch), isNot(contains('not-in-pdf')));
        }
        expect(lastText(packets.last), contains('note-A'));
        expect(lastText(packets.last), contains('note-B'));
        expect(lastText(packets.last), isNot(contains('结尾-47')));
        expect(run.budget.counts['modelRequests'], 3);
      });
    }
    test('只发材料且旧回答过长时，分页与正式回答均保住上一句，不携带先前回答', () async {
      input = TurnInput.prepare(
        session: ChatSession('term')..provider = 'test',
        input: '',
        profiles: AiProfiles([]),
        files: [_file('新题.pdf', '页', pages)],
        disabled: {},
        notice: fail,
      )!..approveFullPdfText();
      const before = '上一句只需要线索与例子';
      notes('left');
      notes('right');
      model.reply('ok');
      await send(previous: before);
      expect(model.bodies, hasLength(3));
      for (final b in model.bodies) {
        final text = jsonEncode(b['messages']);
        expect(text, contains(before));
        expect(text, isNot(contains('不要回放的长回复')));
      }
      expect(input.content, isNot(contains(before)));
    }, skip: !fullEdition);
    final rendered = <int>[];
    void attachPages({
      int? failAt,
      bool scan = false,
      int count = 47,
      int bytes = 5,
    }) {
      rendered.clear();
      final file = _file(
        '整本.pdf',
        '页',
        scan ? List.filled(count, '') : pages.take(count).toList(),
      );
      final source = (file.content as SelectedDocument).withPageReader((
        n,
      ) async {
        rendered.add(n);
        if (failAt == n) return null;
        return Uint8List(bytes)
          ..setAll(0, [255, 216, n])
          ..setAll(bytes - 2, [255, 217]);
      });
      expect(source.encode().containsKey('pageReader'), isFalse);
      if (!scan) expect(source.textOnly.pageReader, isNull);
      input = _prepare([
        (name: file.name, content: source, image: null, mime: null, view: null),
      ])..approveFullPdfText();
    }

    for (final native in [true, false]) {
      test('整份图文大窗口直接随正式提问发送 47 张，工具往返不重绘 $native', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        attachPages(bytes: native ? 5 : 215000);
        if (native) model.tool('read_file', {'file': 1, 'part': 1});
        model.reply('根据原页回答');
        final result = await send(window: 258000, responses: native);
        expect(result.text, '根据原页回答');
        expect(model.bytes.length, native ? 2 : 1);
        for (final packet in model.bodies) {
          final messages = packet['messages'] as List;
          final fields =
              messages.singleWhere(
                    (m) => m['role'] == 'user' && m['content'] is List,
                  )['content']
                  as List;
          expect(fields.length, 48);
          final text = fields.first['text'] as String;
          expect(text, startsWith('〔2025-'));
          expect(text, contains(input.question));
          final rows = jsonDecode(text.split('\n').last) as List;
          expect(rows.length, 47);
          for (final (i, row) in rows.indexed) {
            final url = fields[i + 1]['image_url']['url'] as String;
            expect(base64Decode(url.split(',').last)[2], i + 1);
            expect(row, {'file': 1, 'page': i + 1, 'text': pages[i]});
          }
        }
        expect(rendered, List.generate(47, (i) => i + 1));
        expect(input.content, isNot(contains('data:image')));
        expect(input.session.messages, isEmpty);
      }, skip: !fullEdition);
      test('整份图文 47 张按原页码逐批提交，末次请求只保留阅读证据，纯扫描同样生效 $native', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        attachPages(scan: native);
        expect(rendered, isEmpty);
        for (var i = 0; i < 6; i++) {
          notes('read-$i');
        }
        model.reply('ok');
        final sources = AnswerSources();
        final result = await send(responses: native, sources: sources);
        expect(result.text, 'ok');
        final packets = model.bodies;
        expect(packets, hasLength(7));
        final received = <int>[];
        for (final packet in packets.take(6)) {
          expect(packet['tools'] ?? [], isEmpty);
          final fields = packet['messages'].last['content'] as List;
          final rows =
              jsonDecode((fields.first['text'] as String).split('\n').last)
                  as List;
          expect(fields.length - 1, rows.length);
          expect(rows.length, lessThanOrEqualTo(8));
          for (final (i, row) in rows.indexed) {
            final url = fields[i + 1]['image_url']['url'] as String;
            final page = base64Decode(url.split(',').last)[2];
            expect(row['page'], page);
            expect(row['text'], native ? '' : pages[page - 1]);
            received.add(page);
          }
        }
        final ids = List.generate(47, (i) => i + 1);
        expect(received, ids);
        expect(sources.pdfPages, {for (final page in ids) (1, page)});
        expect(rendered, ids);
        final finalPrompt = jsonEncode(packets.last['messages']);
        expect(finalPrompt, isNot(contains('第一周周一是 2025-01-06')));
        expect(finalPrompt, contains('按本轮目的选择讲法'));
        expect(lastText(packets.last), contains('read-5'));
        if (native) {
          expect(lastText(packets.last), contains('重新手选相关页'));
          expect(lastText(packets.last), isNot(contains('read_file')));
          expect(
            jsonEncode(packets.last['tools']),
            isNot(contains('read_file')),
          );
        }
        expect(lastText(packets.last), isNot(contains('data:image')));
        expect(input.content, isNot(contains('data:image')));
      }, skip: !fullEdition);
    }
    test('大窗直发可超过旧 64 页门槛，混入手选页图时按文件编号和实际顺序映射', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final scan =
          (_file('扫描.pdf', '页', List.filled(65, '')).content
                  as SelectedDocument)
              .withPageReader(
                (n) async => Uint8List.fromList([255, 216, n, 255, 217]),
              );
      final manual = (_file('其他.pdf', '页', ['文字层']).content as SelectedDocument)
          .withPageImages({
            1: Uint8List.fromList([255, 216, 92, 255, 217]),
          });
      input = _prepare([
        (name: '扫描.pdf', content: scan, image: null, mime: null, view: null),
        (name: '其他.pdf', content: manual, image: null, mime: null, view: null),
      ])..approveFullPdfText();
      model.reply('按图回答');
      await send(window: 258000);
      final parts = model.bodies.single['messages'].last['content'] as List;
      final text = parts.first['text'] as String;
      expect(text, contains('第 2 张附图起'));
      expect(text, contains('[[2,1],[2,2]'));
      final rows = jsonDecode(text.split('\n').last) as List;
      expect(rows.first, {'file': 1, 'document': 2, 'page': 1, 'text': '文字层'});
      expect(rows.last, {'file': 2, 'document': 1, 'page': 65, 'text': ''});
      expect(
        parts
            .skip(1)
            .map(
              (p) => base64Decode(
                (p['image_url']['url'] as String).split(',').last,
              )[2],
            ),
        [92, ...List.generate(65, (i) => i + 1)],
      );
      expect((input.content as List).length, 2);
    }, skip: !fullEdition);

    for (final status in [400, 413]) {
      test('服务端更小的请求限制 $status 按原图分批，保留已发生的调用和后续作答', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        attachPages();
        model.replies.add((r) {
          r.statusCode = status;
          r.write(
            jsonEncode({
              'error': {
                'message': status == 400
                    ? 'maximum context length is 32000 tokens'
                    : 'request too large',
              },
            }),
          );
        });
        for (var i = 0; i < 6; i++) {
          notes('证据$i');
        }
        model.reply('答复');
        final answer = await send(window: 258000);
        expect(answer.text, '答复');
        expect(rendered, List.generate(47, (i) => i + 1));
        final packets = model.bodies;
        expect(packets.length, 8);
        expect((packets.first['messages'].last['content'] as List).length, 48);
        expect(lastText(packets.last), contains('证据5'));
        expect(run.budget.counts['modelRequests'], 8);
      }, skip: !fullEdition);
    }
    test('整包超过 32 MiB 在发送前分批，已生成页图复用', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      attachPages(count: 7, bytes: 3600000);
      var sent = 0;
      for (var i = 1; i <= 7; i++) {
        model.replies.add((r) {
          // 逐包核对后释放回环记录，避免测试端同时保留数千万个装箱整数。
          final bytes = model.bytes.removeLast();
          expect(bytes.length, lessThan(32 << 20));
          final packet = jsonDecode(utf8.decode(bytes));
          final fields = packet['messages'].last['content'] as List;
          expect(fields.length, 2);
          final url = fields.last['image_url']['url'] as String;
          expect(base64Decode(url.split(',').last)[2], i);
          sent++;
          r.write(
            model.encode(
              ModelLoopback.answer(
                jsonEncode({
                  'pages': [
                    {'file': 1, 'page': i, 'note': '已见$i', 'imageRead': true},
                  ],
                }),
              ),
            ),
          );
        });
      }
      model.reply('整份');
      final answer = await send(window: 258000);
      expect(answer.text, '整份');
      expect(sent, 7);
      expect(rendered, List.generate(7, (i) => i + 1));
      expect(lastText(model.bodies.single), contains('已见7'));
    }, skip: !fullEdition);
    test('整份直发中途撤回，剩余页不再渲染，禁止发包', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      attachPages();
      await expectLater(
        send(window: 258000, current: () => rendered.length < 11),
        throwsA(isA<AiEndpointException>()),
      );
      expect(rendered, List.generate(11, (i) => i + 1));
      expect(model.bytes, isEmpty);
    }, skip: !fullEdition);

    for (final requests in [2, 3]) {
      test('批内图片超限按实际字节重排，始终给最终回答留一次请求 $requests', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        attachPages(count: 3, bytes: 1500000);
        final budget = AgentBudget(requestLimit: requests);
        if (requests == 2) {
          await expectLater(
            send(budget: budget, window: 14000),
            throwsA(isA<AiEndpointException>()),
          );
          expect(model.bytes, isEmpty);
          expect(rendered, [1, 2, 3]);
          return;
        }
        notes('first-two');
        notes('last');
        model.reply('ok');
        final answer = await send(budget: budget, window: 14000);
        expect(answer.text, 'ok');
        expect(rendered, [1, 2, 3]);
        expect(model.bytes, hasLength(3));
        final ids = <int>[];
        for (final (i, packet) in model.bodies.take(2).indexed) {
          final content = packet['messages'].last['content'] as List;
          final rows =
              jsonDecode((content.first['text'] as String).split('\n').last)
                  as List;
          expect(rows, hasLength(i == 0 ? 2 : 1));
          expect(content.length, rows.length + 1);
          for (final (j, row) in rows.indexed) {
            final jpeg = base64Decode(
              (content[j + 1]['image_url']['url'] as String).split(',').last,
            );
            expect(jpeg[2], row['page']);
            expect(row['text'], pages[jpeg[2] - 1]);
            ids.add(jpeg[2]);
          }
        }
        expect(ids, [1, 2, 3]);
        final resultRows = model.bodies.last['messages'] as List;
        final closing = resultRows.last['content'] as String;
        expect(closing, contains('请停止调用工具'));
        expect(closing, contains('直接回答'));
        expect(closing, isNot(contains('说明已完成什么、还剩什么以及下一步')));
        expect(model.bodies.last['tool_choice'], 'none');
        final delivered = resultRows
            .where(
              (m) =>
                  m['role'] == 'user' &&
                  m['content'] is String &&
                  (m['content'] as String).contains('first-two'),
            )
            .single;
        expect(delivered['content'], contains('"note":"last"'));
        expect(delivered['content'], contains('"page":3'));
        expect(delivered['content'], isNot(contains('data:image')));
      }, skip: !fullEdition);
    }
    test('单张图超过限制不发送图，保留已授权的文字且标明缺页', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      attachPages(count: 2, bytes: (4 << 20) + 1);
      model.reply('从文字可知');
      final result = await send();
      expect(result.text, contains('文件 1 第 1–2 页'));
      expect(result.text, contains('从文字可知'));
      expect(rendered, [1, 2]);
      final text = lastText(model.bodies.single);
      expect(text, contains('开头-1'));
      expect(text, contains('结尾-2'));
      expect(text, isNot(contains('data:image')));
    }, skip: !fullEdition);
    test('单张页图渲染失败只跳过该页，其他图文保持配对，正式回答标出缺页', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      attachPages(failAt: 11);
      for (var i = 0; i < 6; i++) {
        notes('批$i');
      }
      model.reply('根据其他页');
      final sources = AnswerSources();
      final result = await send(sources: sources);
      expect(result.text, contains('文件 1 第 11 页'));
      expect(result.text, contains('根据其他页'));
      expect(model.bytes.length, 7);
      final ids = List.generate(47, (i) => i + 1);
      expect(rendered, ids);
      final data = model.bodies;
      final delivered = <int>[];
      for (final packet in data.take(6)) {
        final fields = packet['messages'].last['content'] as List;
        final pages =
            jsonDecode((fields.first['text'] as String).split('\n').last)
                as List;
        for (final (i, row) in pages.indexed) {
          final url = fields[i + 1]['image_url']['url'] as String;
          expect(base64Decode(url.split(',').last)[2], row['page']);
          delivered.add(row['page']);
        }
      }
      expect(delivered, ids.where((i) => i != 11));
      expect(sources.pdfPages, {for (final page in delivered) (1, page)});
    }, skip: !fullEdition);

    test('服务端纠正窗口后改为分批，原始消息不重复，原有预留不重置', () async {
      model.replies.add((r) {
        r.statusCode = 400;
        r.write(
          jsonEncode({
            'error': {'message': 'maximum context length is 32000 tokens'},
          }),
        );
      });
      notes('a');
      notes('b');
      model.reply('ok');
      await send(window: 128000);
      expect(model.bodies, hasLength(4));
      expect(pieces(model.bodies.first), all);
      expect(model.bodies.skip(1).take(2).expand(pieces), all);
      expect(lastText(model.bodies.last), isNot(contains('结尾-47')));
      expect(run.budget.counts['modelRequests'], 4);
    });

    test('超长单页含转义和非 BMP 字符，分段无损还原，不写入旧历史', () async {
      final long = 'data:image/png;base64,${'字符📐\\\n' * 9200}尾';
      input = _prepare([
        _file('x.pdf', '页', [long]),
      ])..approveFullPdfText();
      for (var i = 0; i < 9; i++) {
        notes('answer');
      }
      await send();
      final results = model.bodies;
      expect(results.length, greaterThan(2));
      final restored = StringBuffer();
      for (final part in results.take(results.length - 1).expand(pieces)) {
        expect(part['page'], 1);
        expect(part['offset'] ?? 0, restored.length);
        final value = part['text'] as String;
        expect(utf8.decode(utf8.encode(value)), value);
        restored.write(value);
      }
      expect(restored.toString(), long);
      expect(input.session.messages, isEmpty);
    });

    test('工具往返后全文恰好出现一次，不重复渲染或插入到历史', () async {
      model
        ..tool('read_file', {'file': 2, 'part': 1})
        ..reply('ok');
      await send(window: 128000);
      expect(model.bodies, hasLength(2));
      for (final packet in model.bodies) {
        final rows = (packet['messages'] as List).where(
          (row) => row['role'] == 'user',
        );
        expect(
          rows.where((r) => (r['content'] as String).contains('结尾-47')).length,
          1,
        );
        expect(jsonEncode(rows.toList()).split('结尾-47'), hasLength(2));
      }
    });

    test('分批 HTTP 200 仅返回工具调用的页不登记出处', () async {
      model.tool('read_file', {'file': 2, 'part': 1});
      notes('后续有效');
      model.reply('答复');
      final sources = AnswerSources();
      await send(sources: sources);
      expect(model.bodies, hasLength(3));
      expect(sources.pdfPages, {
        for (final row in pieces(model.bodies[1])) (2, row['page'] as int),
      });
    });

    test('分批 HTTP 200 错误帧且补读失败，不登记失败批次', () async {
      model.replies.add((r) {
        r.headers.contentType = ContentType('text', 'event-stream');
        r.write('data: {"error":{"message":"rejected"}}\n\n');
      });
      model.reply('未取得笔记');
      notes('后续有效');
      model.reply('答复');
      final sources = AnswerSources();
      await send(sources: sources);
      expect(sources.pdfPages, isNot(contains((2, 1))));
      expect(sources.pdfPages, contains((2, 47)));
    });

    test('预读返回截断只重试该批，支持 JSON 围栏', () async {
      model.replies.add((res) {
        final partial = <String, dynamic>{
          'choices': [
            {
              'finish_reason': 'length',
              'message': {'content': 'partial'},
            },
          ],
        };
        res.write(model.encode(partial));
      });
      notes('补读', fence: true);
      notes('后续');
      model.reply('讲解');
      final answer = await send();
      expect(answer.text, '讲解');
      final packets = model.bodies;
      expect(packets.length, 4);
      expect(pieces(packets[0]), pieces(packets[1]));
      expect(lastText(packets.last), contains('补读'));
      expect(lastText(packets.last), contains('后续'));
    });
    for (final reason in ['缺页', '错页', '重复', '未见图']) {
      test('预读返回$reason 只重试该批，后续按原顺序继续', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        attachPages();
        notes(
          'result',
          reportImage: reason != '未见图',
          skipLast: reason == '缺页',
          wrong: reason == '错页',
          extra: reason == '重复',
        );
        notes('retry');
        for (var i = 1; i < 6; i++) {
          notes('later-$i');
        }
        model.reply('讲解');
        final answer = await send();
        expect(answer.text, '讲解');
        final packets = model.bodies;
        expect(packets.length, 8);
        expect(packets[0]['messages'], packets[1]['messages']);
        expect(lastText(packets.last), contains('later-5'));
        expect(rendered, List.generate(47, (i) => i + 1));
      }, skip: !fullEdition);
    }
    test('两次都缺页时保留可用记录，准确标注文件和物理页，后续批仍能回答', () async {
      notes('有效', skipLast: true, fence: true);
      model.reply('格式失败');
      notes('尾批');
      model.reply('可回答部分');
      final answer = await send();
      final packets = model.bodies;
      expect(packets.length, 4);
      final page = pieces(packets[0]).last['page'];
      final missing = '文件 2 第 $page 页';
      expect(answer.text, contains(missing));
      expect(answer.text, contains('可回答部分'));
      final prompt = lastText(packets.last);
      expect(prompt, contains(missing));
      expect(prompt, contains('有效'));
      expect(prompt, contains('尾批'));
      expect(prompt, isNot(contains('格式失败')));
    });
    test('两次截断保留实际返回的完整页，未结束的记录和伪造页码不作依据', () async {
      for (var i = 0; i < 2; i++) {
        model.replies.add((r) {
          final original = pieces(model.bodies.last);
          final records = [
            for (final page in original.take(original.length - 1))
              {'file': 2, 'page': page['page'], 'note': '完整前缀'},
            {'file': 99, 'page': 99, 'note': '无效编号'},
          ];
          final text =
              '```JSON\n{"pages":${jsonEncode(records).substring(0, jsonEncode(records).length - 1)},{"file":2,"note":"未完成';
          r.write(
            model.encode({
              'choices': [
                {
                  'finish_reason': 'length',
                  'message': {'content': text},
                },
              ],
            }),
          );
        });
      }
      notes('后续');
      model.reply('答复');
      final sources = AnswerSources();
      final result = await send(sources: sources);
      final packets = model.bodies;
      expect(packets.length, 4);
      final last = pieces(packets.first).last['page'];
      expect(sources.pdfPages, contains((2, 1)));
      expect(sources.pdfPages, isNot(contains((2, last))));
      expect(result.text, contains('文件 2 第 $last 页'));
      final prompt = lastText(packets.last);
      expect(prompt, contains('完整前缀'));
      expect(prompt, contains('后续'));
      expect(prompt, isNot(contains('无效编号')));
      expect(prompt, isNot(contains('未完成')));
    });

    test('余量不够重试时优先保住后续批和正式回答，不让模型自报覆盖', () async {
      model.reply('{"completed":true,"pages":[],"missing":[]}');
      notes('尾批可答');
      model.reply('答复');
      final result = await send(budget: AgentBudget(requestLimit: 3));
      expect(model.bytes.length, 3);
      final packets = model.bodies;
      expect(packets.take(2).expand(pieces), all);
      final last = pieces(packets.first).last['page'];
      expect(result.text, contains('文件 2 第 1–$last 页'));
      expect(result.text, contains('答复'));
      expect(jsonEncode(packets.last['messages']), contains('尾批可答'));
      expect(packets.last['tool_choice'], 'none');
    });
    for (final status in [400, 503]) {
      test('预读服务错误 $status 只重试瞬时故障，仍给出缺页和可用后续结果', () async {
        final attempts = status == 503 ? 2 : 1;
        for (var i = 0; i < attempts; i++) {
          model.replies.add((r) {
            r.statusCode = status;
            r.write('{"error":"failed"}');
          });
        }
        notes('尾批有效');
        model.reply('已答');
        final result = await send();
        final packets = model.bodies;
        expect(packets.length, attempts + 2);
        final last = pieces(packets.first).last['page'];
        expect(result.text, contains('文件 2 第 1–$last 页'));
        expect(result.text, contains('已答'));
        expect(lastText(packets.last), contains('尾批有效'));
      });
    }
    test('服务端明确拒绝授权时不续传后续材料', () async {
      model.replies.add((r) {
        r.statusCode = 403;
        r.write('{"error":"denied"}');
      });
      await expectLater(send(), throwsA(isA<AiEndpointException>()));
      expect(model.bytes.length, 1);
    });
    test('分批之前检查本轮总请求及输入预算，不够时不能拿片段冒充全文', () async {
      for (final budget in [
        AgentBudget(requestLimit: 2),
        AgentBudget(policy: const TaskLimits(input: 32000)),
      ]) {
        await expectLater(
          send(budget: budget),
          throwsA(isA<AiEndpointException>()),
        );
        expect(model.bytes, isEmpty);
      }
    });
    test('预读拒绝运行工具，已完成的片段不能当作全部结果', () async {
      notes('first');
      model
        ..tool('read_file', {'file': 1, 'part': 1})
        ..reply('unused');
      final answer = await send();
      expect(answer.text, contains('文件 2'));
      expect(model.bodies.length, 3);
      expect(lastText(model.bodies.last), contains('first'));
      expect(run.budget.remainingTools, AgentBudget.maxTools);
    });
    test('首批后撤回授权，不发第二批或未完成的笔记', () async {
      var active = true;
      model.replies.add((res) {
        active = false;
        res.write(model.encode(ModelLoopback.answer('stale')));
      });
      await expectLater(
        send(current: () => active),
        throwsA(isA<AiEndpointException>()),
      );
      expect(model.bytes, hasLength(1));
    });
  });
}
