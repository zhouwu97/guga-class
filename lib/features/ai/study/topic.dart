import '../generative_ui/lang/reply_blocks.dart' show replyBlocks;

/// 由学习入口或换材料显式记录，历史重试沿用原标记。
enum StudyIntent { start, quote }

const _studyBlocks = {'guga-study', 'guga_study', 'trace'};

/// 只在有新附件时查找上一段学习记录。用户原文或粘贴的协议不参与判断。
bool hasStudyContext(List<Map<String, dynamic>> messages, int end) {
  for (var i = end - 1; i >= 0; i--) {
    final row = messages[i];
    if (row['failed'] == true) continue;
    if (row['studyIntent'] != null || row['studyProgress'] != null) return true;
    final content = row['content'];
    if (row['role'] == 'assistant' &&
        content is String &&
        (content.contains('```') || content.contains('~~~')) &&
        replyBlocks(content).any(
          (block) => !block.incomplete && _studyBlocks.contains(block.language),
        )) {
      return true;
    }
    if (row['switchesTopic'] == true) break;
  }
  return false;
}
