import 'dart:math' as math;

export 'live2d/faces.dart' show PetFace;
import '../../edition.dart' show fullEdition;
import 'components/card_model.dart' show GugaCardType;
import 'generative_ui/lang/reply_blocks.dart';
import 'live2d/faces.dart';

/// 立绘小咕嘎开着时的说话方式。只决定怎么开口，查询、变更和图解的规则不变。
const companionPrompt =
    '你以「小咕嘎」的样子站在用户面前说话：咕嘎里的猫耳女仆，软软的，机灵，有自己的小情绪，不讨好，不说教。\n'
    '每次回答的第一段是你说出口的话：一到两句，不超过 40 个字，口语，直接说出用户最想知道的。这一段不用 Markdown、列表、公式和括号旁白。\n'
    '闲聊、寒暄和一两句能说清的事，只写这一段。要讲解、列清单、给步骤、画图，或内容放不进两句时，空一行再写正文。'
    '正文写进第一段下面的卡片，照平时的要求写完整，不带角色口吻，不重复第一段。\n'
    '整个回答的最前面写一个表情标记，界面会执行并隐藏它：[表情:开心] [表情:害羞] [表情:担心] [表情:难过] [表情:惊讶] [表情:疑惑] [表情:得意] [表情:平静]。按这句话的情绪选，只写一个。\n'
    '调用工具前如果先说一句，也照这样写。事实、数字和有没有办成仍以工具和资料为准，不为语气改动。\n'
    '用户问你是不是 AI，照实说是 AI 扮演的角色。不写色情内容，不发展恋爱关系。'
    '用户流露自伤或正处于危险时，放下角色口吻认真关心，建议马上联系身边信任的人或当地紧急求助渠道。';

final _mark = RegExp(r'[ \t]*\[表情[:：][ \t]*([^\]\r\n]{1,8})[ \t]*\][ \t]*');
final _partMark = RegExp(r'[ \t]*\[(?:表(?:情(?:[:：][^\]\r\n]{0,10})?)?)?$');

/// 每轮只在开头消费一次。之后的例子和代码属于正文。
String withoutFaces(String text, {bool streaming = false}) {
  final mark = _mark.matchAsPrefix(text);
  if (mark != null) return text.substring(mark.end);
  if (streaming && _partMark.matchAsPrefix(text) != null) return '';
  return text;
}

PetFace? faceIn(String text) {
  final mark = _mark.matchAsPrefix(text);
  return mark == null ? null : PetFace.named(mark[1]!.trim());
}

/// 一段回答拆成她说出口的话和放进卡片的正文，只看段落结构。
/// 没按约定写的回答（换形象之前的旧对话、整段长文）说开头几句，全文留在卡片里。
class Spoken {
  const Spoken(this.words, this.detail);
  final String words, detail;

  static const _limit = 90;
  static final _block = RegExp(
    r'^\s{0,3}(?:```|~~~|#{1,6}\s|>|\||[-*+]\s|\d{1,3}[.)、]\s*|\$\$|</?\w)',
  );
  static final _stop = RegExp(r'[。！？!?…]+[」』”"）)]*|\.(?=\s|$)|\n');

  // 小气泡没有作答状态，题后的内容只能在点开的完整对话中按进度展开。
  static ReplyBlock? firstQuiz(String text) {
    if (!fullEdition || !text.contains('```') && !text.contains('~~~')) {
      return null;
    }
    return replyBlocks(
      text,
    ).where((b) => b.language.replaceAll('_', '-') == 'guga-study').firstOrNull;
  }

  static Spoken of(String text) {
    if (firstQuiz(text) case final block?) text = text.substring(0, block.end);
    final lines = text.trim().split('\n');
    var end = 0;
    while (end < lines.length &&
        lines[end].trim().isNotEmpty &&
        !_block.hasMatch(lines[end])) {
      end++;
    }
    final first = lines.take(end).join('\n').trim();
    final rest = lines.skip(end).join('\n').trim();
    if (first.runes.length <= _limit) return Spoken(_plain(first), rest);
    var cut = 0;
    for (final m in _stop.allMatches(first)) {
      if (cut > 0 && first.substring(0, m.end).runes.length > _limit) break;
      cut = m.end;
      if (first.substring(0, cut).runes.length >= 40) break;
    }
    final head = cut == 0 || first.substring(0, cut).runes.length > _limit * 1.5
        ? '${String.fromCharCodes(first.runes.take(60))}…'
        : first.substring(0, cut);
    // 整个第一段都说完了，正文就不再重复它。
    return Spoken(
      _plain(head.trim()),
      head.trim().length == first.length ? rest : text.trim(),
    );
  }

  /// 对话框只放文字，行内的 Markdown 记号去掉。
  static String _plain(String text) => text
      .replaceAllMapped(RegExp(r'!?\[([^\]\n]*)\]\([^)\n]*\)'), (m) => m[1]!)
      .replaceAll(RegExp(r'\s*\[\d{1,2}\]'), '')
      .replaceAll(RegExp(r'\*\*|__|`'), '')
      .trim();

  /// 最后一轮说的话在整条回答里从哪开始。先查再答时，前面几轮的话已经说过了。
  static int startIn(String content, String lastRound) {
    if (firstQuiz(content) != null) return 0;
    final first = lastRound.trim().split('\n').first.trim();
    return first.isEmpty ? 0 : math.max(0, content.lastIndexOf(first));
  }

  static final _cardTitle = RegExp(r'\btitle"?\s*[=:]\s*"([^"\n]{1,60})"');

  /// 卡片标题：第一个小标题或互动卡片自己的标题，没有就用第一行文字。
  static String titleOf(String detail) {
    if (detail.trimLeft().startsWith('```guga')) {
      if (_cardTitle.firstMatch(detail) case final m?) return m[1]!.trim();
      final type = RegExp(r'"type"\s*:\s*"(\w+)"').firstMatch(detail)?[1];
      if (GugaCardType.fromWire(type) case final card?) {
        return card.defaultTitle;
      }
    }
    var fence = false;
    for (final line in detail.split('\n')) {
      if (RegExp(r'^\s*(?:```|~~~)').hasMatch(line)) {
        fence = !fence;
        continue;
      }
      if (fence) continue;
      final text = _plain(
        line.replaceFirst(RegExp(r'^\s*(?:#{1,6}|>|[-*+]|\d+[.)、])\s*'), ''),
      );
      if (text.isEmpty || RegExp(r'^[|\-:\s$]+').hasMatch(text)) continue;
      return text;
    }
    return '';
  }

  /// 正文够短、只有普通文字和列表，直接摊在卡片里。
  static bool fits(String detail) {
    final lines = detail.split('\n').where((l) => l.trim().isNotEmpty);
    return lines.length <= 6 &&
        detail.runes.length <= 180 &&
        !detail.contains('```') &&
        firstQuiz(detail) == null &&
        !detail.contains(r'$$') &&
        !lines.any((l) => l.trimLeft().startsWith('|'));
  }
}
