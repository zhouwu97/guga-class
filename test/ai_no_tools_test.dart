import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_settings.dart';
import 'package:guga_schedule/features/ai/files/document.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/reply_protocol.dart';
import 'package:guga_schedule/features/ai/skills.dart';
import 'package:guga_schedule/features/ai/turn_decision.dart';
import 'package:guga_schedule/features/ai/turn_input.dart';
import 'package:guga_schedule/features/ai/web_search.dart';

void main() {
  test('单次搜索命令与私有资料、密钥检查分开', () {
    final base = ChatSession('test');
    bool direct(String q) =>
        TurnInput.directSearch(base, q, WebSearchMode.auto);
    expect(direct('/search 天气预报'), isTrue);
    for (final q in [
      '不要用工具联网查天气预报',
      '联网查我的课表',
      '联网查学号12345678',
      '联网查天气预报并分析降雨量',
      '不要联网查天气',
      '联网查附件',
    ]) {
      expect(direct(q), isFalse, reason: q);
    }
    expect(TurnInput.directSearch(base, '联网查新闻', WebSearchMode.off), isFalse);
    final settings = AiProfiles([
      {'url': 'https://example.org', 'model': 'demo', 'key': 'private-value'},
    ]);
    for (final query in ['联网查private-value', '联网查学号12345678']) {
      expect(
        TurnInput.prepare(
          session: base,
          input: query,
          profiles: settings,
          files: [],
          disabled: {},
          webQuery: query,
          notice: fail,
        ),
        isNull,
      );
    }
    base.record('user', '我们来角色扮演，你扮演向导');
    expect(direct('联网查天气预报'), isFalse);
  });

  test('S4 只用文字同时约束流式与落盘，正常回答保留图和卡，新回答丢弃旧围栏', () {
    const reply =
        '解释。\n```guga\n<text>数据</text>\n```\n```guga-card\n{"type":"checklist","data":{"items":[{"id":"1","text":"一"}]}}\n```';
    for (final streaming in [true, false]) {
      for (final plain in [true, false]) {
        final q = plain ? '只用文字讲解' : '给我图示和清单';
        final protocol = ReplyProtocol(
          q,
          decision: TurnDecision.resolve(
            text: q,
            skill: AiSkill.free,
            scene: const ConversationScene(),
          ),
        );
        expect(
          protocol.present(reply, streaming: streaming),
          plain ? '解释。' : reply,
        );
        for (final kind in ['availability', 'compose', 'start']) {
          expect(
            protocol.present(
              '正文\n```guga-ui\n{"kind":"$kind"}\n```',
              streaming: streaming,
            ),
            '正文',
          );
        }
      }
    }
  });

  test('附件仍按本轮授权提供文档读取，不会因措辞转发到公网', () {
    final session = ChatSession('scope');
    final settings = AiProfiles([
      {
        'url': 'https://example.org/v1',
        'web_mode': 'auto',
        'model': 'example',
        'key': 'local',
      },
    ]);
    const request = '不用任何工具，直接推导一般公式';
    final turn = TurnInput.prepare(
      session: session,
      input: request,
      profiles: settings,
      files: [
        (
          name: 'notes.txt',
          image: null,
          mime: null,
          content: SelectedDocument.parse('txt', utf8.encode('私有文件正文')),
          view: null,
        ),
      ],
      disabled: const {},
      notice: fail,
    )!;
    expect(turn.canResearch, isFalse);
    expect(turn.fileTools(() => true), isNotEmpty);
    expect(turn.content, contains('一般公式'));
    expect(turn.content, contains('read_file'));
    expect(turn.content, isNot(contains('私有文件正文')));
    turn.recordQuestion(reviewOrigin: 'https://example.org');
    expect(session.messages.single['excludeFromReview'], isTrue);
    expect(session.messages.single, isNot(contains('reviewOrigin')));
  });
}
