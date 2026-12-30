import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:guga_schedule/edition.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/agent_context.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/message_time.dart';
import 'package:guga_schedule/features/ai/model_adapter.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_settings.dart';
import 'package:guga_schedule/features/ai/files/document.dart';
import 'package:guga_schedule/features/ai/files/pdf_reading.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/turn_input.dart';
import 'package:guga_schedule/features/ai/turn_history.dart';
import 'package:guga_schedule/features/ai/generative_ui/state.dart';

import 'ai_loopback.dart';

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
    expect(PdfReading.maxWholePages, 64);
    expect(PdfReading.minimumRequests(47), 7);
    expect(PdfReading.minimumRequests(64), original.remainingModels);
    expect(
      PdfReading.minimumRequests(65),
      greaterThan(original.remainingModels),
    );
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

    Future<Completion> send({
      int window = 32000,
      bool responses = false,
      AgentBudget? budget,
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
        previousPdfQuestion: previous,
        extraTools: input.fileTools(() => true),
      );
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
        r.write(model.encode(ModelLoopback.answer(description)));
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
      test('整份图文 47 张按原页码逐批提交，末次请求只保留阅读证据，纯扫描同样生效 $native', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        attachPages(scan: native);
        expect(rendered, isEmpty);
        for (var i = 0; i < 6; i++) {
          notes('read-$i');
        }
        model.reply('ok');
        final result = await send(responses: native);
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
    for (final requests in [2, 3]) {
      test('批内图片超限按实际字节重排，始终给最终回答留一次请求 $requests', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        attachPages(count: 3, bytes: 1500000);
        final budget = AgentBudget(requestLimit: requests);
        if (requests == 2) {
          await expectLater(
            send(budget: budget),
            throwsA(isA<AiEndpointException>()),
          );
          expect(model.bytes, isEmpty);
          expect(rendered, [1, 2, 3]);
          return;
        }
        notes('first-two');
        notes('last');
        model.reply('ok');
        final answer = await send(budget: budget);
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
    test('单张图超过限制只报失败，不发送残缺数据', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      attachPages(count: 2, bytes: (4 << 20) + 1);
      await expectLater(send(), throwsA(isA<AiEndpointException>()));
      expect(rendered, [1]);
      expect(model.bytes, isEmpty);
    }, skip: !fullEdition);
    test('页图生成中断不发半批，不产生最终回答', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      attachPages(failAt: 11);
      notes('first');
      await expectLater(send(), throwsA(isA<AiEndpointException>()));
      expect(model.bytes, hasLength(1));
      expect(rendered.last, 11);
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

    test('预读返回截断不能视为整本已读', () async {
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
      await expectLater(send(), throwsA(isA<AiEndpointException>()));
      expect(model.bytes, hasLength(1));
    });
    for (final reason in ['缺页', '错页', '重复', '未见图']) {
      test('预读返回$reason 时必须中止，不能把随意的文本当成全部读完', () async {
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
        await expectLater(send(), throwsA(isA<AiEndpointException>()));
        expect(model.bytes, hasLength(1));
      }, skip: !fullEdition);
    }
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
      await expectLater(send(), throwsA(isA<AiEndpointException>()));
      expect(model.bodies.length, 2);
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
