import 'dart:convert';

import 'components/availability_binding.dart';
import 'components/card_model.dart';
import 'generative_ui/lang/reply_blocks.dart';
import 'reply_intent.dart';
import 'turn_decision.dart';

/// 同时约束流式、停止时的片段和最终入库的回答。只替换独立协议块，
/// 普通代码示例中的围栏不具有卡片、图解或审批语义。
class ReplyProtocol {
  ReplyProtocol(String question, {this.decision, this.availability})
    : plain = ReplyIntent.declined(question),
      svgSource = ReplyIntent.keepSvgCode(question);

  final TurnDecision? decision;
  final AvailabilityBinding? availability;
  final bool plain, svgSource;

  bool _allowed(String source) {
    final access = decision;
    if (access == null || !access.schedule || plain) return false;
    try {
      final data = jsonDecode(source);
      if (data is! Map) return false;
      final reads = access.readTools;
      return switch (GugaCardType.fromWire(data['type'])) {
        GugaCardType.examCountdown => reads.contains('get_exams'),
        GugaCardType.chart => reads.contains('get_statistics'),
        GugaCardType.studyPlan || GugaCardType.schedule =>
          reads.contains('get_schedule') && reads.contains('get_exams'),
        GugaCardType.checklist => true,
        _ => false,
      };
    } on FormatException {
      return false;
    }
  }

  String present(
    String text, {
    required bool streaming,
    void Function()? onPatch,
  }) {
    final out = StringBuffer();
    int start = 0;
    var bound = false;
    String bind(Map request) {
      if (bound || plain || decision?.schedule != true) return '';
      final card = availability?.card(request);
      if (card == null) return '';
      bound = true;
      return card;
    }

    for (final block in replyBlocks(text, streaming: streaming)) {
      final language = block.language.replaceAll('_', '-');
      String? replacement;
      final partialPatch =
          streaming &&
          block.incomplete &&
          block.sourceStart == text.length &&
          language.length > 4 &&
          'guga-patch'.startsWith(language);
      if (partialPatch || block.isPatch && (plain || streaming)) {
        if (!plain) onPatch?.call();
        replacement = '';
      } else if (language == 'guga' && plain) {
        replacement = '';
      } else if (language == 'guga-ui' || language == 'svg') {
        replacement = language == 'svg' && svgSource
            ? '```xml\n${block.source.trimRight()}\n```'
            : '';
      } else if (language == 'guga-card') {
        if (block.incomplete) {
          replacement = '';
        } else if (availabilityRequest(language, block.source)
            case final request?) {
          replacement = bind(request);
        } else if (!_allowed(block.source)) {
          replacement = '';
        }
      }
      if (replacement != null) {
        out.write(text.substring(start, block.start));
        out.write(replacement);
        start = block.end;
      }
    }
    out.write(text.substring(start));
    if (!streaming && !bound && availability?.automatic == true) {
      final card = bind(const {});
      if (card.isNotEmpty) out.write('\n\n$card');
    }
    return out.toString().trimRight();
  }
}
