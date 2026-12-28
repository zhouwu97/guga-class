import 'dart:convert';

import 'package:flutter/widgets.dart';

import '../../workspaces/workspace.dart';
import '../components/card_state.dart';
import '../components/renderer.dart';
import '../security/capabilities.dart';
import 'actions.dart';
import 'lang/reply_blocks.dart';
import 'lesson.dart';
import 'lesson_view.dart';
import 'renderer.dart';
import 'replay_decoder.dart';
import 'replay_validation.dart';
import 'state.dart';
import 'svg_diagram.dart';
import 'svg_view.dart';

/// 版本只描述已保存的回答。无标记的早期消息只识别完整的独立 guga 围栏。
UiLanguage? savedUiLanguage(Object? version) => switch (version) {
  null => null,
  'v2' => UiLanguage.v2,
  _ => UiLanguage.legacy,
};

const storedJsonLanguage = UiLanguage.legacy;
bool decodeJsonFences(UiLanguage? language) => language == storedJsonLanguage;

bool isReadOnlyReplay(Map message) =>
    savedUiLanguage(message['uiLanguage']) != UiLanguage.v2;

bool isGugaFigure(ReplyBlock block, UiLanguage? language) =>
    block.language == 'guga' &&
    (language == UiLanguage.v2 ||
        language == null && !block.raw && !block.incomplete);

Widget? replaySvg(String source) {
  final svg = parseSafeSvg(source);
  return svg == null ? null : SvgDiagramCard(svg);
}

Widget replayLesson(
  LearningExample lesson,
  String scope,
  GugaUiStateRegistry registry,
) => GugaUiRenderer(
  raw: lesson.document,
  registry: lesson == LearningExample.paths ? pathLessonRegistry : null,
  scopeKey: scope,
  stateRegistry: registry,
  fallback: (_) => const Text('示例暂时无法显示'),
);

/// 筛选仅保存在内存。追问须由用户点击，交给宿主的正常发送流程。
Widget replayFigure({
  required String body,
  required String scope,
  required LocalTerm term,
  required AiCapabilityPolicy capabilities,
  required GugaUiStateRegistry registry,
  required CardStateStore cards,
  required WidgetBuilder fallback,
  required bool Function(String)? draft,
}) {
  Object? record;
  try {
    record = jsonDecode(body);
  } on FormatException {
    // 旧版标准文档是多行 JSONL。
  }
  if (record is Map && record['kind'] == 'availability') {
    return GugaCardRenderer(
      raw: jsonEncode({'type': 'free_time', 'data': record}),
      term: term,
      capabilities: capabilities,
      state: cards,
      messageId: scope,
      fallback: fallback,
    );
  }
  final source = record is Map
      ? uiBody(ReplayDecoder().present(wrapReplay(body), streaming: false))
      : body;
  if (source == null) return Builder(builder: fallback);
  return GugaUiRenderer(
    raw: source,
    scopeKey: scope,
    stateRegistry: registry,
    actionCallbacks: GugaActionCallbacks(onDraftPrompt: draft),
    fallback: fallback,
    term: term,
    capabilities: capabilities,
  );
}
