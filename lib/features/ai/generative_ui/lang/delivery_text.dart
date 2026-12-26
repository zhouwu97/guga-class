import 'reply_blocks.dart';

const failedFigureHint = '与这张图相关的操作暂时不可用，请参考文字说明或请助手分步讲解。';

/// 不含可执行源码的最终占位。复制、存档和重开都能保留原因。
String failedFigure({String? alternative}) =>
    '```guga-failure\n图解暂时无法显示\n${alternative ?? failedFigureHint}\n```';

/// 只隔离中断的图解。普通围栏和未写完的语言名不能证明这里有图。
({String text, bool figure}) interruptedReply(String body) {
  final last = replyBlocks(body, streaming: true).lastOrNull;
  if (last == null || !last.incomplete || last.language != 'guga') {
    return (text: body, figure: false);
  }
  return (
    text: body.replaceRange(last.start, last.end, failedFigure()),
    figure: true,
  );
}
