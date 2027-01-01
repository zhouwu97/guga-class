import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show Factory;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:share_plus/share_plus.dart';
import '../../about_page.dart';
import '../../ai_endpoint.dart' show aiBuiltinEnabled;
import 'security/capabilities.dart';
import '../../glass_dock.dart';
import '../../ios.dart';
import 'answer_code_card.dart';
export 'answer_code_card.dart' show CodeCard;
import 'answer_format.dart';
import 'answer_table.dart';
import 'glass.dart' show AiPressable;
import 'study/course.dart'
    show StudyBook, StudyPhase, hasStudyBlock, isStudyBlock, traceSummary;
import 'study/pages.dart' show StudyReader;
import 'search_view.dart';
import 'web_search.dart';
import 'components/availability_binding.dart';
import 'figure_data.dart';
import 'figure_images.dart';
import 'generative_ui/svg_diagram.dart';
import 'generative_ui/replay.dart';
export 'generative_ui/replay.dart' show isGugaFigure, savedUiLanguage;
import '../workspaces/workspace.dart' show UiLanguage, LocalTerm;
import 'generative_ui/lang/lang_view.dart';
import 'generative_ui/lang/guga_lang.dart'
    show GugaLangException, GugaParser, gugaIsEmpty;
import 'generative_ui/lang/reply_blocks.dart';
import 'generative_ui/state.dart' show GugaUiStateRegistry;

part 'answer_content.dart';
part 'answer_html.dart';

Future<void> confirmAnswerLink(
  BuildContext context,
  String? url, {
  bool unknown = false,
}) async {
  if (url == null || Uri.tryParse(url)?.scheme != 'https') return;
  final open = await showIosDialog<bool>(
    context: context,
    builder: (ctx) => CupertinoAlertDialog(
      title: const Text('使用浏览器打开？'),
      content: Text(unknown ? '$url\n\n这个网址不在本次检索结果中，请核对后再打开' : url),
      actions: [
        CupertinoDialogAction(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
        CupertinoDialogAction(
          isDefaultAction: true,
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('打开'),
        ),
      ],
    ),
  );
  if (open == true && context.mounted) openExternalLink(context, url);
}

/// 一条回复：Markdown 正文、代码卡、原生业务卡、图解和 HTML 交付卡。
class Answer extends StatelessWidget {
  const Answer(
    this.text, {
    super.key,
    this.streaming = false,
    this.stopped = false,
    this.temporary = false,
    this.cardBuilder,
    this.studyBuilder,
    this.studyPhase = StudyPhase.drafting,
    this.studyTailRemoved = false,
    this.traceBuilder,
    this.uiBuilder,
    this.uiLanguage = storedJsonLanguage,
    this.visualization = true,
    this.figureControls,
    this.onDraftPrompt,
    this.images = const {},
    this.figureNumber,
    this.firstFigureKey,
    this.onRenderError,
    this.term,
    this.capabilities = AiCapabilityPolicy.allowAll,
    this.verifiedLinks,
    this.question,
    this.toolSteps = const [],
    this.sources = const [],
  });

  final UiLanguage? uiLanguage;
  final bool visualization;
  final Key? firstFigureKey;
  final bool Function(String question, int index, String source)? onDraftPrompt;

  /// 本条消息获准加载的配图地址，来自应用自己的取网页记录。
  final Set<String> images;
  final int? Function(String)? figureNumber;
  final ({GugaUiStateRegistry registry, String scope})? figureControls;
  final void Function(String source, String message)? onRenderError;
  final LocalTerm? term;
  final AiCapabilityPolicy capabilities;

  /// 联网综合回答只允许打开本轮检索返回的结构化来源。
  final Set<String>? verifiedLinks;
  final Widget? question;
  final List toolSteps, sources;
  final bool streaming, stopped, temporary;
  final String text;
  final Widget Function(String body, WidgetBuilder fallback)? cardBuilder;
  final Widget Function(String body, int index)? studyBuilder;
  final StudyPhase? studyPhase;
  final bool studyTailRemoved;
  final Widget Function(String body, int index)? traceBuilder;
  final Widget Function(
    String body,
    int blockIndex,
    bool blockStreaming,
    WidgetBuilder fallback,
  )?
  uiBuilder;

  static MarkdownStyleSheet sheet(BuildContext context) {
    final ios = IosColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final body = TextStyle(fontSize: 16, height: 1.55, color: scheme.onSurface);
    final line = BorderSide(color: ios.separator, width: .6);
    return MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
      p: body,
      listBullet: body,
      blockSpacing: 14,
      h1: body.copyWith(
        fontSize: 21,
        fontWeight: FontWeight.w700,
        height: 1.35,
      ),
      h2: body.copyWith(
        fontSize: 19,
        fontWeight: FontWeight.w700,
        height: 1.35,
      ),
      h3: body.copyWith(fontSize: 17, fontWeight: FontWeight.w700),
      strong: const TextStyle(fontWeight: FontWeight.w700),
      code: inlineCodeStyle(context),
      blockquoteDecoration: BoxDecoration(
        border: Border(left: BorderSide(color: ios.separator, width: 3)),
      ),
      blockquotePadding: const EdgeInsets.only(left: 12),
      tableHead: body.copyWith(fontSize: 14.5, fontWeight: FontWeight.w600),
      tableBody: body.copyWith(fontSize: 14.5, height: 1.4),
      tableBorder: TableBorder(top: line, bottom: line, horizontalInside: line),
      tableHeadAlign: TextAlign.left,
      tableVerticalAlignment: TableCellVerticalAlignment.top,
      tableCellsPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      horizontalRuleDecoration: BoxDecoration(border: Border(top: line)),
    );
  }

  static Widget markdown(
    BuildContext context,
    String s, {
    bool streaming = false,
    Set<String>? verifiedLinks,
  }) => _AnswerMarkdown(
    data: s.trim(),
    extensionSet:
        s.contains('|') &&
            (s.contains(r'$') || s.contains(r'\') || s.contains('`'))
        ? answerMarkdownSet
        : null,
    inlineSyntaxes: [FormulaSyntax(), CjkStrongSyntax()],
    builders: {'formula': FormulaBuilder(), 'table': _LeftAlignedTable()},
    selectable: !streaming,
    styleSheet: sheet(context),
    sizedImageBuilder: (config) => Text(config.alt ?? '图片已阻止'),
    onTapLink: (label, url, title) => confirmAnswerLink(
      context,
      url,
      unknown: verifiedLinks != null && !verifiedLinks.contains(url),
    ),
  );
  @override
  Widget build(BuildContext context) {
    final children = <Widget>[];
    var droppedDeclarations = false;
    void markdownBlock(String s) {
      // 无法按存档版本回放的裸图可能落入正文，不能让选择复制绕过隔离。
      s = prepareAnswerMath(
        withoutDataFigures(s, uiLanguage: uiLanguage),
        streaming: streaming,
      );
      if (s.trim().isEmpty) return;
      children.add(
        Answer.markdown(
          context,
          s,
          streaming: streaming,
          verifiedLinks: verifiedLinks,
        ),
      );
    }

    final steps = ReplyStep.read(toolSteps, sources);
    // 只在原生提问工具的边界插卡。等待时还没有完成步骤，卡片留在当前正文末尾。
    final questionAt = toolSteps
        .whereType<Map>()
        .where((s) => s['question'] == true)
        .firstOrNull?['at'];
    var card = question;
    final known = <int>{};
    var stepIndex = 0;
    void prose(String s) {
      if (known.isEmpty) {
        markdownBlock(s);
        return;
      }
      // 只清理显示副本，避免后面的围栏、步骤位置随着编号的消失而漂移。
      final buffer = StringBuffer();
      var start = 0;
      for (final boundary in RegExp(r'\n[ \t]*\n|$').allMatches(s)) {
        final part = s.substring(start, boundary.start);
        start = boundary.end;
        final refs = <int>{};
        var cursor = 0;
        for (final mark in citationsIn(part)) {
          if (!known.containsAll(mark.ids)) continue;
          if (mark.url != null &&
              !mark.ids.any((id) => sources[id - 1]['url'] == mark.url)) {
            continue;
          }
          if (mark.url == null && part.startsWith('(', mark.end)) continue;
          refs.addAll(mark.ids);
          var left = mark.start;
          var right = mark.end;
          if (left > cursor &&
              right < part.length &&
              ((part[left - 1] == '(' && part[right] == ')') ||
                  (part[left - 1] == '（' && part[right] == '）'))) {
            left--;
            right++;
          }
          while (left > cursor && part[left - 1] == ' ') {
            left--;
          }
          buffer.write(part.substring(cursor, left));
          cursor = right;
        }
        buffer.write(part.substring(cursor));
        if (part.contains('https://')) {
          for (final id in known) {
            if (part.contains('](${sources[id - 1]['url']})')) refs.add(id);
          }
        }
        if (refs.isNotEmpty) {
          markdownBlock(buffer.toString());
          buffer.clear();
          children.add(
            SourceDisclosure(
              sources,
              refs,
              key: ValueKey('cite-${children.length}-$refs'),
            ),
          );
        }
        buffer.write(boundary[0]);
      }
      markdownBlock(buffer.toString());
    }

    // 保留一条回答的图解序号与状态，只在围栏外分段。工具位置以清理后的正文为准。
    void markdown(String s, int start) {
      var cursor = 0;
      while (stepIndex < steps.length) {
        final step = steps[stepIndex];
        final at = step.at.clamp(0, text.length);
        if (at > start + s.length) break;
        final cut = (at - start).clamp(cursor, s.length);
        prose(s.substring(cursor, cut));
        cursor = cut;
        if (card != null && questionAt == step.at) {
          children.add(card!);
          card = null;
        }
        known.addAll(step.refs);
        stepIndex++;
      }
      prose(s.substring(cursor));
    }

    var uiBlockIndex = 0, studyIndex = 0, traceIndex = 0;
    int? afterStudy;
    StudyBook? tailBook;
    void code(String lang, String body, {bool blockStreaming = false}) {
      if (lang == 'trace') {
        children.add(
          !visualization
              ? const Text('可视化已关闭，请参考文字说明。')
              : streaming
              ? const Text('正在整理推演…')
              : stopped || blockStreaming
              ? const Text('推演数据不完整，请重试。')
              : traceBuilder?.call(body, traceIndex++) ?? const Text('[交互推演]'),
        );
        return;
      }
      if (lang == 'guga-study' || lang == 'guga_study') {
        final Widget reader;
        if (!visualization) {
          reader = const Text('可视化已关闭，请参考文字说明。');
        } else if (streaming) {
          reader = switch (studyPhase) {
            null => const SizedBox.shrink(),
            final phase => Semantics(
              container: true,
              liveRegion: true,
              child: Text(phase.label),
            ),
          };
        } else if (blockStreaming) {
          reader = const Text('练习未生成完整，请重试。');
        } else {
          reader =
              studyBuilder?.call(body, studyIndex++) ?? const Text('互动复习暂不可用');
        }
        children.add(reader);
        if (aiBuiltinEnabled && visualization && !studyTailRemoved) {
          // 只认最后一个题块。失效的末块不能把前一组题和它之间的讲解也收进去。
          tailBook = reader is StudyReader ? reader.item.book : null;
          afterStudy = streaming || tailBook != null ? children.length : null;
        }
        return;
      }
      if (!visualization &&
          const {'guga', 'guga-ui', 'guga_ui', 'svg', 'html'}.contains(lang)) {
        children.add(const Text('可视化已关闭，请参考文字说明。'));
        return;
      }
      if (lang == 'guga' && FigureData.startsBinding(body)) {
        // 旧语言将完整围栏当代码显示，代码卡自身也有复制入口。
        children.add(const Text('[互动图解]'));
        return;
      }
      if (lang == 'guga-failure') {
        children.add(
          Card(
            child: ListTile(
              leading: const Icon(Icons.broken_image_outlined),
              title: const Text('图解暂时无法显示'),
              subtitle: Text(body.split('\n').skip(1).join('\n').trim()),
            ),
          ),
        );
        return;
      }
      if ((lang == 'guga-ui' || lang == 'guga_ui') && uiBuilder != null) {
        final idx = uiBlockIndex++;
        children.add(
          uiBuilder!(
            body,
            idx,
            blockStreaming,
            (_) => const Text('图解暂时无法显示，请参考文字说明。'),
          ),
        );
        return;
      }
      if ((lang == 'guga-card' || lang == 'guga_card') &&
          (cardBuilder != null || uiBuilder != null)) {
        if (streaming &&
            (blockStreaming ||
                cardBuilder == null ||
                availabilityRequest('guga-card', body) == null)) {
          children.add(const Text('正在整理卡片…'));
        } else if (cardBuilder != null) {
          children.add(
            cardBuilder!(
              body,
              (_) => visualization
                  ? CodeCard(lang, body)
                  : const Text('卡片暂时无法显示，请参考文字说明。'),
            ),
          );
        } else {
          children.add(const Text('卡片暂时无法显示，请参考文字说明。'));
        }
        return;
      }
      if (lang == 'svg') {
        final svg = replaySvg(body);
        if (svg != null) {
          children.add(svg);
          return;
        }
      }
      children.add(
        lang == 'html' && verifiedLinks == null
            ? PageCard(body, streaming: streaming || blockStreaming)
            : CodeCard(lang, body),
      );
    }

    final blocks = replyBlocks(text, streaming: streaming);
    final hasStudy = hasStudyBlock(text);
    final rawUi = uiBuilder == null || hasStudy
        ? null
        : _rawUi.firstMatch(text);
    if (rawUi != null) {
      code('guga-ui', rawUi[1]!, blockStreaming: streaming);
    } else if (!hasStudy &&
        RegExp(
          r'^\s*<(?:!doctype html|html)',
          caseSensitive: false,
        ).hasMatch(text)) {
      code('html', text);
    } else {
      var start = 0;
      if (hasStudy || !decodeJsonFences(uiLanguage)) {
        var figureIndex = 0;
        // 每次重新组合回答时按图序分配。单图交互只释放并重领自己的追问位置。
        final suggestions = <int, int>{};
        int reserve(int index, int count) {
          suggestions.remove(index);
          final occupied = suggestions.values.fold<int>(0, (n, v) => n + v);
          final allowed = count.clamp(0, 3 - occupied);
          if (allowed > 0) suggestions[index] = allowed;
          return allowed;
        }

        for (final block in blocks) {
          final figure = isGugaFigure(block, uiLanguage);
          if (block.raw && !figure) continue;
          if (block.incomplete && !figure && !isStudyBlock(block)) break;
          markdown(text.substring(start, block.start), start);
          if (figure && block.bareDeclarations) {
            // 旧记录的控件按原图序号保存，隐藏声明后仍保留下张图的序号。
            figureIndex++;
            droppedDeclarations = true;
          } else if (figure && !visualization) {
            children.add(const Text('可视化已关闭，请参考文字说明。'));
          } else if (figure) {
            final controls = figureControls;
            final index = figureIndex++;
            final scope = controls == null ? '' : '${controls.scope}/$index';
            final ask = onDraftPrompt;
            if (!streaming && !block.incomplete && gugaIsEmpty(block.source)) {
              start = block.end;
              continue;
            }
            children.add(
              GugaLangView(
                block.source,
                key: figureIndex == 1 && firstFigureKey != null
                    ? firstFigureKey
                    : controls == null
                    ? null
                    : ValueKey(scope),
                onDraftPrompt: streaming || ask == null
                    ? null
                    : (value) => ask(value, index, block.source),
                reserveSuggestions: (count) => reserve(index, count),
                figureNumber: figureNumber,
                formScope: controls == null
                    ? null
                    : (registry: controls.registry, scope: scope),
                initialControls:
                    controls?.registry.controlState(scope, block.source) ??
                    const {},
                onControlFrame: controls == null
                    ? null
                    : (frame) => controls.registry.rememberFrame(
                        scope,
                        block.source,
                        frame,
                      ),
                term: term,
                capabilities: capabilities,
                streaming: streaming,
                stopped: stopped,
                tools: true,
                images: images,
                loadImage: aiBuiltinEnabled
                    ? (url) => FigureImages.load(
                        url,
                        approved: images,
                        temporary: temporary,
                        active: () => context.mounted,
                      )
                    : null,
                incomplete: block.incomplete,
                unfenced: block.raw,
                onRenderError: onRenderError,
              ),
            );
          } else {
            code(
              block.language,
              block.source,
              blockStreaming: block.incomplete,
            );
          }
          start = block.end;
        }
      } else {
        for (final match in fences.allMatches(text)) {
          markdown(text.substring(start, match.start), start);
          code(match[1]!.trim().toLowerCase(), match[2]!);
          start = match.end;
        }
      }
      final tail = text.substring(start);
      final open = uiBuilder != null || cardBuilder != null
          ? _openComponent.firstMatch(tail)
          : null;
      if (open != null) {
        markdown(tail.substring(0, open.start), start);
        code(
          'guga-${open[1]!.toLowerCase()}',
          open[2]!,
          blockStreaming: streaming,
        );
      } else {
        markdown(tail, start);
      }
    }
    Widget stack(Iterable<Widget> items) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, c) in items.indexed) ...[
          if (i > 0) SizedBox(height: c is SourceDisclosure ? 6 : 16),
          c,
        ],
      ],
    );

    if (afterStudy case final cut? when cut < children.length) {
      final tail = children.sublist(cut);
      children.removeRange(cut, children.length);
      children.add(
        StudyTail(
          key: tailBook == null
              ? ValueKey((figureControls?.scope, cut))
              : ValueKey(tailBook),
          book: tailBook,
          child: stack(tail),
        ),
      );
    }
    if (card != null) {
      if (questionAt == 0) {
        children.insert(0, card!);
      } else {
        children.add(card!);
      }
    }
    if (droppedDeclarations && !streaming && children.isEmpty) {
      children.add(const Text(missingFigureContent));
    }
    return stack(children);
  }
}

class StudyTail extends StatefulWidget {
  const StudyTail({super.key, required this.book, required this.child});
  final StudyBook? book;
  final Widget child;

  @override
  State<StudyTail> createState() => _StudyTailState();
}

class _StudyTailState extends State<StudyTail> {
  bool opened = false;
  Object? openedRetry;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final book = widget.book;
    final collapsed = AiPressable(
      scale: .985,
      onTap: () => setState(() {
        if (book?.activeRetry case final token?) {
          openedRetry = token;
        } else {
          opened = true;
        }
      }),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '后面还有内容，做完再看',
                style: TextStyle(
                  fontSize: 14,
                  height: 1.45,
                  color: ios.secondary,
                ),
              ),
            ),
            Icon(
              Icons.arrow_forward_ios_rounded,
              size: 15,
              color: ios.secondary,
            ),
          ],
        ),
      ),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: ios.separator, width: .6)),
      ),
      child: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: book == null
            ? (opened ? widget.child : collapsed)
            : ListenableBuilder(
                listenable: book,
                builder: (_, _) {
                  if (book.activeRetry case final token?) {
                    return token == openedRetry ? widget.child : collapsed;
                  }
                  // 勾选课程完成和整卷答满都不能代替交卷。
                  return opened || book.chapters.every((c) => c.finished)
                      ? widget.child
                      : collapsed;
                },
              ),
      ),
    );
  }
}

// 只清除表格解析出的对齐标记（如 ---:），不改可复制的原文。
class _LeftAlignedTable extends MarkdownElementBuilder {
  @override
  void visitElementBefore(md.Element element) {
    for (final child in element.children ?? const <md.Node>[]) {
      if (child is! md.Element) continue;
      if (child.tag == 'th' || child.tag == 'td') {
        child.attributes.remove('align');
      } else {
        visitElementBefore(child);
      }
    }
  }
}

// 沿用 Markdown 已构建的单元格，保留富文本、公式、链接和选择行为。
class _AnswerMarkdown extends MarkdownBody {
  const _AnswerMarkdown({
    required super.data,
    super.extensionSet,
    super.inlineSyntaxes,
    super.builders,
    super.selectable,
    required super.styleSheet,
    super.sizedImageBuilder,
    super.onTapLink,
  }) : super(softLineBreak: true);

  @override
  Widget build(BuildContext context, List<Widget>? children) =>
      super.build(context, [
        for (final child in children!)
          if (child is Table)
            AnswerTable(
              border: child.border,
              horizontalPadding: (_) =>
                  styleSheet!.tableCellsPadding!.horizontal,
              children: child.children,
            )
          else
            child,
      ]);
}
