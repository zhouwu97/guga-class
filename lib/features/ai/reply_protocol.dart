import 'dart:convert';

import 'components/availability_binding.dart';
import 'components/card_model.dart';
import 'generative_ui/lang/reply_blocks.dart';
import 'study/course.dart';
import 'study/trace_lesson.dart';
import 'turn_access.dart';

/// 同时约束流式、停止时的片段和最终入库的回答。只替换独立协议块，
/// 普通代码示例中的围栏不具有卡片、图解或审批语义。
class ReplyProtocol {
  ReplyProtocol(String question, {this.decision, this.availability});

  final TurnAccess? decision;
  final AvailabilityBinding? availability;

  bool _allowed(String source) {
    final access = decision;
    if (access == null || !access.schedule) return false;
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
    bool snapshot = false,
    bool preserveStudyBoundary = false,
    void Function()? onPatch,
  }) {
    final out = StringBuffer();
    int start = 0;
    var bound = false;
    var droppedDeclarations = false;
    String bind(Map request) {
      if (bound || decision?.schedule != true) return '';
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
      if (partialPatch || block.isPatch && streaming) {
        onPatch?.call();
        replacement = '';
      } else if (block.bareDeclarations) {
        droppedDeclarations = true;
        replacement = '';
      } else if (language == 'guga-ui') {
        replacement = '';
      } else if (language == 'trace') {
        if (streaming) {
          replacement = '正在整理推演…';
        } else if (block.incomplete) {
          replacement = '推演数据不完整，请重试。';
        } else {
          replacement = TraceLesson.read(block.source).error;
        }
      } else if (language == 'guga-study') {
        // 预览和语音都不能提前泄题。停止快照只保留能独立作答的完整卡片。
        if (streaming && !snapshot) {
          // 对话视图需要题块边界才能折叠后文，不能用模型也能写出的提示语定位。
          replacement = preserveStudyBoundary
              ? studyPreview
              : StudyPhase.drafting.label;
        } else if (block.incomplete) {
          replacement = '练习未生成完整，请重试。';
        } else if (StudyCourse.parse(block.source) == null) {
          replacement = '练习格式有误，请让助手重新生成题目和解析。';
        }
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
    final result = out.toString();
    return droppedDeclarations && !streaming && result.trim().isEmpty
        ? missingFigureContent
        : result;
  }
}
