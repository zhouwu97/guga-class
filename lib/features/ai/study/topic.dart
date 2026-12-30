import '../generative_ui/lang/reply_blocks.dart' show replyBlocks;

/// start 兼容旧课程记录，quote 标记主动引用，material 只限定附件轮次的历史范围。
enum StudyIntent { start, quote, material }

/// 只对来自题卡的草稿跟踪原始行。题干、选项和成绩分行生成，修改提问
/// 或补一句说明不能把仍保留的引用当成手输原话。全段替换后解除关联。
bool retainsStudyQuote(String source, String draft) =>
    source.split('\n').any((line) => line.isNotEmpty && draft.contains(line));

const _studyBlocks = {'guga-study', 'guga_study', 'trace'};

/// 新资料只隔离先前的练习及引用，保留其后连续的对话，例如刚提出的阅读要求。
/// 只看已记录的消息来源与助手协议，用户文字和粘贴的协议都不参与判断。
int? studyContextStart(
  List<Map<String, dynamic>> messages,
  int end, {
  int from = 0,
}) {
  var start = end;
  for (var i = end - 1; i >= from; i--) {
    final row = messages[i];
    if (row['failed'] == true) continue;
    if (row['studyIntent'] != null || row['studyProgress'] != null) {
      return start;
    }
    final content = row['content'];
    if (row['role'] == 'assistant' &&
        content is String &&
        (content.contains('```') || content.contains('~~~')) &&
        replyBlocks(content).any(
          (block) => !block.incomplete && _studyBlocks.contains(block.language),
        )) {
      return start;
    }
    if (row['switchesTopic'] == true) break;
    if (row['role'] == 'user') {
      if (row['hasAttachments'] == true ||
          row['hasImages'] == true ||
          row['fromCard'] == true ||
          row['continues'] != null) {
        break;
      }
      start = i;
    }
  }
  return null;
}
