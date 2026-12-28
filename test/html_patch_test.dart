import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/agent.dart';
import 'package:guga_schedule/features/ai/agent_reply.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/generative_ui/figure_notice.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/repair.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/reply_blocks.dart';
import 'package:guga_schedule/features/ai/generative_ui/state.dart';
import 'package:guga_schedule/features/ai/model_adapter.dart';
import 'package:guga_schedule/features/ai/research.dart';
import 'package:guga_schedule/features/ai/security/memory_policy.dart';
import 'package:guga_schedule/features/ai/security/repair_privacy.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/turn_access.dart';
import 'package:guga_schedule/features/ai/turn_history.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart';

import 'ai_loopback.dart';

void main() {
  const htmlSource =
      '<!doctype html><html><body><h1>动画演示标题</h1><div id="dot"></div></body></html>\n';
  const htmlFence = '```html\n$htmlSource```';
  const gugaSource = '<card><text>图解标题</text><metric value={2}/></card>\n';
  const gugaFence = '```guga\n$gugaSource```';
  String patchFence(Object pairs) => '```guga-patch\n${jsonEncode(pairs)}\n```';

  for (final responses in [false, true]) {
    group(responses ? 'Responses' : 'Chat', () {
      late ModelLoopback model;
      late HttpClient client;
      late LocalTerm term;
      late ModelAdapter adapter;

      setUp(() async {
        model = await ModelLoopback.start();
        model.responses = responses;
        client = HttpOverrides.runWithHttpOverrides(
          HttpClient.new,
          LoopbackHttp(),
        );
        addTearDown(() => client.close(force: true));
        term = LocalTerm.create('测试学期');
        adapter = ModelAdapter(model.endpoint);
        if (responses) adapter.confirmResponses();
      });

      TurnHistory prepareHistory(String previousAssistant) {
        final session = ChatSession(term.id)
          ..provider = normalizeApiOrigin(model.endpoint.url);
        session.record('user', '请画一个带动画的网页');
        session.record('assistant', previousAssistant);
        session.record('user', '在标题后加一行说明');
        return TurnHistory.prepare(
          session: session,
          term: term,
          question: '在标题后加一行说明',
          content: '在标题后加一行说明',
          decision: TurnAccess.resolve(text: '在标题后加一行说明'),
          figures: GugaUiStateRegistry(),
          cards: () => null,
          allowAvailability: false,
          contextualInput: false,
          memoryAllowed: (_) => true,
          credentials: const {},
          replayWindow: 32000,
        );
      }

      Future<({String body, GugaReplyAudit audit, AgentRun run})> runEdit(
        String replyText, {
        required TurnHistory history,
        String? rewriteReply,
        bool failRewrite = false,
      }) async {
        final run = AgentRun('test')..start();
        run.adapter = adapter;
        addTearDown(run.finish);
        final edit = history.edit!;
        final prompt = [
          ...history.messages.take(history.messages.length - 1),
          {'role': 'user', 'content': '在标题后加一行说明'},
        ];
        edit.sent = edit.included([
          {'role': 'system', 'content': 'sys'},
          ...prompt,
        ], 1);
        expect(edit.sent, isTrue);
        final audit = GugaReplyAudit();
        final reply = AgentReply(run: run, active: () => true, publish: (_) {})
          ..configure(question: '在标题后加一行说明')
          ..edit = edit;
        addTearDown(reply.close);

        model.reply(replyText);
        final completion = await runAgent(
          client,
          model.endpoint,
          term,
          history.messages,
          run: run,
          budget: 32000,
          figureEdit: () => edit,
          update: (_) {},
          onTool: (_) {},
        );
        reply.assemble(completion);

        if (failRewrite) {
          model.replies.add((r) {
            r.statusCode = 500;
            r.write('error');
          });
        } else if (rewriteReply != null) {
          model.reply(rewriteReply);
        }

        final policy = MemoryPolicy(
          memoryEnabled: false,
          activeWorkspaceId: term.id,
          activeSessionId: 's1',
          providerUrl: model.endpoint.url,
        );
        final body = await reply.finalize(
          completion,
          question: '在标题后加一行说明',
          budget: 32000,
          audit: audit,
          repair: (p) => repairUiCompletion(
            client,
            model.endpoint,
            p,
            () => true,
            privacy: RepairPrivacy(
              endpoint: model.endpoint,
              adapter: adapter,
              prompt: p,
              workspace: term.id,
              session: 's1',
              current: () => policy,
              protected: SearchPrivacy(),
              credentials: const {},
              sources: const {},
              recalled: const [],
              resent: ['在标题后加一行说明', ...edit.originals.values],
            ),
            budget: run.budget,
            singleRequest: true,
          ),
        );
        return (body: body, audit: audit, run: run);
      }

      test('网页原件补丁合并成功，输出完整 html 围栏', () async {
        final history = prepareHistory('已生成网页。\n$htmlFence');
        expect(history.edit, isNotNull);
        expect(history.edit!.isHtml, isTrue);
        final patch = patchFence([
          ['<h1>动画演示标题</h1>', '<h1>动画演示标题</h1><p>新增说明</p>'],
        ]);
        final result = await runEdit('已在原图中增加说明。\n$patch', history: history);
        final blocks = replyBlocks(result.body).toList();
        expect(blocks.where((b) => b.isPatch), isEmpty);
        final html = blocks.where((b) => b.language == 'html').single;
        expect(html.incomplete, isFalse);
        expect(html.source, contains('<h1>动画演示标题</h1><p>新增说明</p>'));
        expect(html.source, contains('<div id="dot"></div>'));
        expect(result.audit.notice, isNull);
        expect(result.run.budget.repairRequests, 0);
      });

      test('网页补丁找不到原文或重复时请求完整稿并交付', () async {
        final rewritten = htmlSource.replaceFirst(
          '</body>',
          '<p>完整稿说明</p></body>',
        );
        for (final bad in [
          [
            ['不存在的片段', '<p>x</p>'],
          ],
          [
            ['<', '<p>x</p>'],
          ],
        ]) {
          final history = prepareHistory(htmlFence);
          final result = await runEdit(
            '已修改。\n${patchFence(bad)}',
            history: history,
            rewriteReply: '```html\n$rewritten```',
          );
          final html = replyBlocks(
            result.body,
          ).where((b) => b.language == 'html').single;
          expect(html.source, contains('完整稿说明'));
          expect(result.audit.notice, isNull);
          expect(result.run.budget.repairRequests, 1);
          expect(result.run.repaired, 1);
        }
      });

      test('网页补丁失败且完整稿也失败时明确提示未改成且不冒充成功', () async {
        final history = prepareHistory(htmlFence);
        final result = await runEdit(
          '已在原图中增加说明。\n${patchFence([
            ['不存在的片段', '<p>x</p>'],
          ])}',
          history: history,
          failRewrite: true,
        );
        expect(result.body, isNot(contains('guga-patch')));
        expect(result.body, contains('```guga-failure'));
        expect(result.body, contains('这次没有改成'));
        expect(result.audit.notice, FigureNotice.editFailed.text);
        expect(result.audit.notice, contains('没有生效'));
      });

      test('网页补丁夹带业务卡及完整稿夹带业务卡均被拒绝', () async {
        final history = prepareHistory(htmlFence);
        final mixed = await runEdit(
          '已修改。\n${patchFence([
            ['<h1>动画演示标题</h1>', '<h1>改动</h1>'],
          ])}\n```guga-card\n{"type":"study_plan","data":{}}\n```',
          history: history,
        );
        expect(mixed.body, isNot(contains('guga-card')));
        expect(mixed.body, isNot(contains('<h1>改动</h1>')));
        expect(mixed.body, contains('```guga-failure'));
        expect(mixed.audit.notice, FigureNotice.editFailed.text);

        final badRewrite = await runEdit(
          '已修改。\n${patchFence([
            ['不存在的片段', '<p>x</p>'],
          ])}',
          history: history,
          rewriteReply:
              '```html\n$htmlSource```\n```guga-card\n{"type":"study_plan","data":{}}\n```',
        );
        expect(badRewrite.body, isNot(contains('guga-card')));
        expect(badRewrite.body, isNot(contains('```html')));
        expect(badRewrite.body, contains('```guga-failure'));
        expect(badRewrite.audit.notice, FigureNotice.editFailed.text);
      });

      test('同时存在图解与网页原件时按唯一匹配选择，歧义时拒绝应用', () async {
        final history = prepareHistory('$gugaFence\n$htmlFence');
        expect(history.edit!.originals, hasLength(2));
        expect(history.edit!.htmlKeys, {2});

        final onlyHtml = await runEdit(
          patchFence([
            ['动画演示标题', '动画新标题'],
          ]),
          history: history,
        );
        final html = replyBlocks(
          onlyHtml.body,
        ).where((b) => b.language == 'html').single;
        expect(html.source, contains('动画新标题'));

        final ambiguous = await runEdit(
          patchFence([
            ['标题', '新标题'],
          ]),
          history: history,
          rewriteReply: '无法确定',
        );
        expect(ambiguous.body, isNot(contains('guga-patch')));
        expect(ambiguous.audit.notice, FigureNotice.missing.text);
      });
    });
  }
}
