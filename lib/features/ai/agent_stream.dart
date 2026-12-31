part of 'agent.dart';

// 断点可能在 JSON 中间，不能等完整解码后才识别操作指令。
final _actionProtocol = RegExp(
  r'^[ \t]*\{\s*"(?:tool|tool_calls|courses|exams|memory|memory_candidates)"\s*:',
  multiLine: true,
);

void _meter(AgentBudget budget, Completion result) {
  if (result.chatInputTokens case final int i
      when result.chatOutputTokens != null) {
    budget.usage(i, result.chatOutputTokens!);
  } else {
    budget.totalUsage(result.contextUsage);
  }
}

bool _usableDraft(Completion draft) =>
    draft.calls.isEmpty &&
    draft.text.trim().isNotEmpty &&
    !replyBlocks(draft.text, streaming: true).any(
      (block) =>
          block.isPatch || block.language.replaceAll('_', '-') == 'guga-card',
    ) &&
    !_actionProtocol.hasMatch(draft.text) &&
    beforeToolProtocol(draft.text) == draft.text &&
    queryFromText(draft.text) == null &&
    changePayload(draft.text) == null &&
    withoutMemoryPayload(draft.text) == draft.text;

String _joinDraft(String body, String extra, {bool streaming = false}) {
  if (body.isEmpty) return extra;
  if (streaming && body.startsWith(extra)) return body;
  if (extra.startsWith(body)) extra = extra.substring(body.length);
  if (!body.endsWith('\n') &&
      RegExp(r'^(?:`{3,}|~{3,})[ \t]*(?:\r?\n|$)').hasMatch(extra)) {
    String? open;
    for (final line in const LineSplitter().convert(body)) {
      final mark = RegExp(r'^ {0,3}(`{3,}|~{3,})').firstMatch(line)?[1];
      if (mark == null) continue;
      if (open == null) {
        open = mark;
      } else if (mark.startsWith(open) && line.trim() == mark) {
        open = null;
      }
    }
    if (open != null && extra.startsWith(open)) return '$body\n$extra';
  }
  return body + extra;
}

/// 等待完整围栏再决定能否公开，避免逐字推送时先显示半条记忆协议。
String publicProgress(String text) {
  var clean = stripGugaUiDecisionMarker(
    beforeToolProtocol(text),
    streaming: true,
  );
  // 有的接口把草稿也放进公开思考。即使围栏已经闭合，题目仍须等正式交付。
  if (aiBuiltinEnabled && (clean.contains('```') || clean.contains('~~~'))) {
    for (final block in replyBlocks(clean, streaming: true)) {
      if (block.language.replaceAll('_', '-') == 'guga-study') {
        clean = clean.substring(0, block.start);
        break;
      }
    }
  }
  final fences = RegExp(r'^[ \t]*```', multiLine: true).allMatches(clean);
  final visible = fences.length.isOdd
      ? clean.substring(0, fences.last.start)
      : clean;
  return stripStreamingMemoryProtocol(
    visible.replaceFirst(RegExp(r'(?:^|\n)[ \t]*`{1,2}$'), ''),
  ).trimRight();
}
