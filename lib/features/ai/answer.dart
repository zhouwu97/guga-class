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
import 'answer_format.dart';
import 'answer_table.dart';
import 'study/course.dart' show traceSummary;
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

/// [measure] 让页面报告自己的内容高度，供嵌在回答里时贴合内容。
/// 只通过外层标题传一个整数，不向页面开放任何接口。
String previewDocument(String html, {bool measure = false}) {
  const policy =
      """<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; base-uri 'none'; form-action 'none'; connect-src 'none'; object-src 'none'">""";
  final doc = const HtmlEscape().convert(
    '$policy<style>:root{color-scheme:light dark}body{font:16px system-ui;overflow-wrap:anywhere}</style>${measure ? _reportHeight : ''}$html',
  );
  return """<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; frame-src 'self' about:; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data: blob:; font-src data:; base-uri 'none'; form-action 'none'"><style>body{margin:0}iframe{border:0;width:100%;height:100dvh;position:fixed;inset:0;height:100%}</style><iframe sandbox="allow-scripts" srcdoc="$doc"></iframe>${measure ? _relayHeight : ''}""";
}

// 在页面脚本执行前交出测高端口，普通的 window.postMessage 不能冒充测量结果。
const _reportHeight = '''<script>(()=>{
  const {port1,port2}=new MessageChannel();
  const send=port1.postMessage.bind(port1);
  parent.postMessage("guga-measure","*",[port2]);
  const report=()=>{
    const b=document.body;
    if(!b)return;
    const bottom=b.getBoundingClientRect().bottom;
    const margin=parseFloat(getComputedStyle(b).marginBottom)||0;
    send(Math.ceil(bottom+margin));
  };
  addEventListener("DOMContentLoaded",()=>{
    if(typeof ResizeObserver!=="undefined"&&document.body){
      new ResizeObserver(report).observe(document.body);
    }
    report();
  },{once:true});
  addEventListener("load",report);
})()</script>''';

const _relayHeight = '''<script>(()=>{
  const frame=document.querySelector("iframe");
  let next, pending;
  const resize=({data:h})=>{
    if(!Number.isSafeInteger(h)||h<=0)return;
    next=Math.max(160,Math.min(520,h));
    if(!pending)pending=setTimeout(()=>{
      pending=null;
      const title="guga-height:"+next;
      if(document.title!==title)document.title=title;
    },80);
  };
  function connect(e){
    if(e.source!==frame.contentWindow||e.data!=="guga-measure"||e.ports.length!==1)return;
    removeEventListener("message",connect);
    e.ports[0].onmessage=resize;
  }
  addEventListener("message",connect);
})()</script>''';

final fences = RegExp(
  r'^```([^\n]*)\n([\s\S]*?)^```[ \t]*\r?$',
  multiLine: true,
);

String? changePayload(String text) {
  final blocks = fences
      .allMatches(text)
      .where((m) => ['json', ''].contains(m[1]!.trim().toLowerCase()))
      .map((m) => m[2]!.trim());
  for (final block in [...blocks, text.trim()]) {
    if (block.startsWith('{') &&
        RegExp(r'"(?:courses|exams)"\s*:').hasMatch(block)) {
      return block;
    }
  }
  return null;
}

/// 已转成变动卡的回复不再露出那段 JSON。
String withoutPayload(String text) {
  final raw = changePayload(text);
  if (raw == null) return text;
  if (text.trim() == raw) return '';
  for (final m in fences.allMatches(text)) {
    if (m[2]!.trim() == raw) {
      return (text.substring(0, m.start) + text.substring(m.end)).trim();
    }
  }
  return text;
}

final _rawUi = RegExp(
  r'^\s*(?:guga[-_]ui\s*)?(\{[^\n]*"kind"\s*:\s*"start"[\s\S]*)$',
);
final _openComponent = RegExp(
  r'^```guga[-_](ui|card)[ \t]*\r?\n([\s\S]*)$',
  multiLine: true,
  caseSensitive: false,
);

/// 复制或降级展示前隔离数据图和交互推演。普通代码围栏仍是屏障。
String withoutDataFigures(String text) {
  if (!FigureData.startsBinding(text) &&
      !text.contains('```') &&
      !text.contains('~~~')) {
    return text;
  }
  const label = '[互动图解]';
  final out = StringBuffer();
  var start = 0;
  void prose(int end) {
    final part = text.substring(start, end);
    // 裸图若损坏到无法辨认根节点，至少遮住整行（含被截断的声明）。
    if (FigureData.startsBinding(part)) {
      out.write(
        part
            .split('\n')
            .map((line) => FigureData.startsBinding(line) ? label : line)
            .join('\n'),
      );
    } else {
      out.write(part);
    }
  }

  for (final block in replyBlocks(text, streaming: true)) {
    prose(block.start);
    out.write(switch (block.language) {
      'trace' => traceSummary(block),
      'guga' when FigureData.startsBinding(block.source) => label,
      _ => text.substring(block.start, block.end),
    });
    start = block.end;
  }
  prose(text.length);
  return out.toString();
}

/// 复制人能阅读的回答。常规代码、公式和 HTML 原样保留。
String copyableReply(
  String text, {
  UiLanguage? uiLanguage = UiLanguage.v2,
  List sources = const [],
  String? applicationNote,
}) {
  final body = _copyBody(text, uiLanguage: uiLanguage, sources: sources);
  return [
    if (body.isNotEmpty) body,
    if (applicationNote != null) '应用说明：$applicationNote',
  ].join('\n\n');
}

String _copyBody(
  String text, {
  UiLanguage? uiLanguage = UiLanguage.v2,
  List sources = const [],
}) {
  text = withoutDataFigures(text);
  if (RegExp(
    r'^\s*<(?:!doctype html|html)\b',
    caseSensitive: false,
  ).hasMatch(text)) {
    return text.trim();
  }
  if (_rawUi.hasMatch(text)) return '[互动图解]';
  final prose = withoutPayload(text);
  if (prose.isEmpty && text.isNotEmpty) return '[课表变更]';
  final out = StringBuffer();
  var start = 0;
  for (final block in replyBlocks(prose)) {
    final label = switch (block.language) {
      'guga' when isGugaFigure(block, uiLanguage) => '[互动图解]',
      'guga-failure' => block.source.trim(),
      'guga-ui' || 'guga_ui' => '[互动图解]',
      'guga-card' || 'guga_card' => '[互动卡片]',
      'guga-study' || 'guga_study' => '[互动复习]',
      'svg' when !block.incomplete && parseSafeSvg(block.source) != null =>
        '[示意图]',
      _ => null,
    };
    if (label == null) continue;
    // 裸标签可能只是普通 HTML。与正文渲染保持一致，复制前仅解析，不执行。
    if (block.raw) {
      try {
        GugaParser().parse(block.source);
      } on GugaLangException {
        continue;
      }
    }
    out
      ..write(prose.substring(start, block.start))
      ..write(label);
    start = block.end;
  }
  out.write(prose.substring(start));
  final refs = [
    for (final (i, row) in sources.take(16).indexed)
      if (SearchSource.read(row) case final source?)
        '[${i + 1}] ${source.title}\n${source.uri}',
  ];
  return [
    out.toString(),
    if (refs.isNotEmpty) '来源\n${refs.join('\n')}',
  ].join('\n\n');
}

/// HTML 里的标题：先找 <title>，再找第一个 <h1>。
String htmlTitle(String html) {
  for (final tag in ['title', 'h1']) {
    final m = RegExp(
      '<$tag[^>]*>([\\s\\S]*?)</$tag>',
      caseSensitive: false,
    ).firstMatch(html);
    final text = m?[1]?.replaceAll(RegExp(r'<[^>]+>'), '').trim();
    if (text != null && text.isNotEmpty) return text;
  }
  return '生成的页面';
}

/// 回复里所有 HTML 页面（整段 HTML 或 ```html 代码块）。
List<String> htmlPages(String text) => [
  if (RegExp(
    r'^\s*<(?:!doctype html|html)',
    caseSensitive: false,
  ).hasMatch(text))
    text
  else
    for (final m in fences.allMatches(text))
      if (m[1]!.trim().toLowerCase() == 'html') m[2]!,
];

/// HTML 全屏预览：从底部弹出，分段切换预览和源码，右上角导出。离线沙盒里运行，不联网、不读文件。
Future<void> showHtmlPreview(BuildContext context, String source) =>
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      clipBehavior: Clip.antiAlias,
      sheetAnimationStyle: iosSheetAnimation,
      backgroundColor: IosColors.of(context).page,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _HtmlSheet(source),
    );

class _HtmlSheet extends StatefulWidget {
  const _HtmlSheet(this.source);
  final String source;
  @override
  State<_HtmlSheet> createState() => _HtmlSheetState();
}

class _HtmlSheetState extends State<_HtmlSheet> {
  int mode = 0;
  late final document = previewDocument(widget.source);

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final preview = Platform.isAndroid
        ? AndroidView(
            viewType: 'guga/html_preview',
            creationParams: document,
            creationParamsCodec: const StandardMessageCodec(),
          )
        : Platform.isIOS
        ? UiKitView(
            viewType: 'guga/html_preview',
            creationParams: document,
            creationParamsCodec: const StandardMessageCodec(),
          )
        : Center(child: Text(htmlTitle(widget.source)));
    return FractionallySizedBox(
      heightFactor: 1,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
            child: Row(
              children: [
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
                Expanded(
                  child: Center(
                    child: CupertinoSlidingSegmentedControl<int>(
                      groupValue: mode,
                      onValueChanged: (v) => setState(() => mode = v ?? 0),
                      children: const {
                        0: Padding(
                          padding: EdgeInsets.symmetric(horizontal: 18),
                          child: Text('预览'),
                        ),
                        1: Padding(
                          padding: EdgeInsets.symmetric(horizontal: 18),
                          child: Text('源码'),
                        ),
                      },
                    ),
                  ),
                ),
                Builder(
                  builder: (ctx) => IconButton(
                    tooltip: '导出 HTML 源文件',
                    icon: const Icon(Icons.ios_share_rounded),
                    onPressed: () {
                      final box = ctx.findRenderObject() as RenderBox;
                      Share.shareXFiles(
                        [
                          XFile.fromData(
                            utf8.encode(widget.source),
                            mimeType: 'text/html',
                          ),
                        ],
                        fileNameOverrides: ['guga.html'],
                        sharePositionOrigin:
                            box.localToGlobal(Offset.zero) & box.size,
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 12),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: ios.cell,
                borderRadius: BorderRadius.circular(18),
              ),
              child: IndexedStack(
                index: mode,
                children: [
                  preview,
                  SingleChildScrollView(
                    padding: const EdgeInsets.all(14),
                    child: SelectableText(
                      widget.source,
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 13,
                        height: 1.45,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              10,
              16,
              10 + MediaQuery.paddingOf(context).bottom,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.lock_outline_rounded,
                  size: 14,
                  color: ios.secondary,
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    '离线沙盒运行 · 不联网、不读取文件',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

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
  final bool Function(String)? onDraftPrompt;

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
      code: TextStyle(
        fontFamily: 'monospace',
        fontSize: 14,
        backgroundColor: ios.fill,
        color: scheme.onSurface,
      ),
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
    void markdownBlock(String s) {
      // 无法按存档版本回放的裸图可能落入正文，不能让选择复制绕过隔离。
      s = prepareAnswerMath(withoutDataFigures(s), streaming: streaming);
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
        children.add(
          !visualization
              ? const Text('可视化已关闭，请参考文字说明。')
              : streaming || blockStreaming
              ? const Text('正在整理练习…')
              : studyBuilder?.call(body, studyIndex++) ??
                    const Text('互动复习暂不可用'),
        );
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
    final hasTrace =
        text.toLowerCase().contains('trace') &&
        blocks.any((block) => block.language == 'trace');
    final rawUi = uiBuilder == null || hasTrace
        ? null
        : _rawUi.firstMatch(text);
    if (rawUi != null) {
      code('guga-ui', rawUi[1]!, blockStreaming: streaming);
    } else if (!hasTrace &&
        RegExp(
          r'^\s*<(?:!doctype html|html)',
          caseSensitive: false,
        ).hasMatch(text)) {
      code('html', text);
    } else {
      var start = 0;
      if (hasTrace || !decodeJsonFences(uiLanguage)) {
        var figureIndex = 0;
        for (final block in blocks) {
          final figure = isGugaFigure(block, uiLanguage);
          if (block.raw && !figure) continue;
          if (block.incomplete && !figure && block.language != 'trace') break;
          markdown(text.substring(start, block.start), start);
          if (figure && !visualization) {
            children.add(const Text('可视化已关闭，请参考文字说明。'));
          } else if (figure) {
            final controls = figureControls;
            final scope = controls == null
                ? ''
                : '${controls.scope}/${figureIndex++}';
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
                onDraftPrompt: streaming ? null : onDraftPrompt,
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
    if (card != null) {
      if (questionAt == 0) {
        children.insert(0, card!);
      } else {
        children.add(card!);
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, c) in children.indexed) ...[
          if (i > 0) SizedBox(height: c is SourceDisclosure ? 6 : 16),
          c,
        ],
      ],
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
    super.inlineSyntaxes,
    super.builders,
    super.selectable,
    required super.styleSheet,
    super.sizedImageBuilder,
    super.onTapLink,
  });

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

/// 代码卡使用中性灰底，左上显示语言，右上提供复制，长代码可以展开。
class CodeCard extends StatefulWidget {
  const CodeCard(this.lang, this.body, {super.key});
  final String lang, body;
  @override
  State<CodeCard> createState() => _CodeCardState();
}

class _CodeCardState extends State<CodeCard> {
  bool open = false;
  TextSpan? cached;
  bool? cachedDark;
  @override
  void didUpdateWidget(CodeCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.body != widget.body || oldWidget.lang != widget.lang) {
      cached = null;
      open = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final colors = codeBlockColors(ios.dark);
    if (cachedDark != ios.dark) {
      cached = null;
      cachedDark = ios.dark;
    }
    final lines = widget.body.trimRight().split('\n');
    final long = lines.length > 12;
    final source = long && !open
        ? lines.take(10).join('\n')
        : widget.body.trimRight();
    final text = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 12),
      child: SelectableText.rich(
        cached ??= codeSpan(source, widget.lang, ios.dark),
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: 13,
          height: 1.45,
          color: scheme.onSurface,
        ),
      ),
    );
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border.all(color: colors.edge),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  widget.lang.isEmpty ? '代码' : widget.lang,
                  style: TextStyle(fontSize: 12.5, color: ios.secondary),
                ),
              ),
              IconButton(
                tooltip: '复制代码',
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: widget.body));
                  showDockToast(context, '已复制');
                },
                icon: Icon(Icons.copy_rounded, size: 16, color: ios.secondary),
              ),
              const SizedBox(width: 4),
            ],
          ),
          Divider(height: 1, thickness: .5, color: colors.edge),
          const SizedBox(height: 10),
          text,
          if (long)
            TextButton.icon(
              onPressed: () => setState(() {
                open = !open;
                cached = null;
              }),
              icon: Icon(
                open ? Icons.expand_less : Icons.expand_more,
                size: 18,
              ),
              label: Text(open ? '收起代码' : '展开剩余 ${lines.length - 10} 行'),
            ),
        ],
      ),
    );
  }
}

/// 直接在回答里运行的网页。沙盒与全屏预览相同，高度跟随内容，
/// 过高时只露出上半部分，其余到全屏里看。竖向滑动仍归聊天列表。
class HtmlInline extends StatefulWidget {
  const HtmlInline(this.html, {super.key});
  final String html;
  static const minHeight = 160.0, maxHeight = 520.0;

  @override
  State<HtmlInline> createState() => _HtmlInlineState();
}

class _HtmlInlineState extends State<HtmlInline> {
  double height = 320;
  MethodChannel? _channel;
  Timer? _idle;
  int _updates = 0;
  late final _document = previewDocument(widget.html, measure: true);
  ScrollNotificationObserverState? _observer;
  ScrollPosition? _position;
  bool _visible = false, _scheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 同一条消息里的网页在一个 Column 里。相邻网页报高也会改变可见范围。
    _observer?.removeListener(_onScroll);
    _position?.removeListener(_checkViewport);
    _observer = ScrollNotificationObserver.maybeOf(context);
    _observer?.addListener(_onScroll);
    _position = _observer == null
        ? Scrollable.maybeOf(context)?.position
        : null;
    _position?.addListener(_checkViewport);
    _checkViewport();
  }

  void _onScroll(ScrollNotification event) {
    if (event.metrics.axis == Axis.vertical) _checkViewport();
  }

  void _checkViewport() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.endOfFrame.then((_) {
      _scheduled = false;
      if (!mounted) return;
      final box = context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return;
      final viewport = RenderAbstractViewport.maybeOf(box);
      // 已打开的网页在视口边缘留一点余地，来回小幅滚动时不重置页面。
      final margin = _visible ? HtmlInline.minHeight : 0.0;
      final visible =
          viewport == null ||
          viewport.paintBounds
              .inflate(margin)
              .overlaps(
                box.localToGlobal(Offset.zero, ancestor: viewport) & box.size,
              );
      if (visible == _visible) return;
      if (!visible) _disconnect();
      setState(() => _visible = visible);
    });
  }

  void _disconnect() {
    _idle?.cancel();
    _updates = 0;
    _channel?.setMethodCallHandler(null);
    _channel = null;
  }

  void _created(int id) {
    if (!mounted || !_visible) return;
    _disconnect();
    _channel = MethodChannel('guga/html_preview/$id')
      ..setMethodCallHandler((call) async {
        final value = call.arguments;
        if (!mounted ||
            call.method != 'height' ||
            value is! int ||
            value <= 0) {
          return;
        }
        final next = value.toDouble().clamp(
          HtmlInline.minHeight,
          HtmlInline.maxHeight,
        );
        if ((next - height).abs() <= 1) return;
        // 页面可能按视口高度布局。连续反馈时固定较高一帧，稳定后再响应交互。
        _idle?.cancel();
        _idle = Timer(const Duration(milliseconds: 600), () => _updates = 0);
        if (++_updates > 3 && next < height) return;
        setState(() => height = next);
      });
  }

  @override
  void dispose() {
    _observer?.removeListener(_onScroll);
    _position?.removeListener(_checkViewport);
    _disconnect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return SizedBox(height: height, width: double.infinity);
    // 横向手势交给网页，页内滑杆才能拖动。
    final gestures = {
      const Factory<OneSequenceGestureRecognizer>(
        HorizontalDragGestureRecognizer.new,
      ),
    };
    return SizedBox(
      height: height,
      child: Platform.isAndroid
          ? AndroidView(
              viewType: 'guga/html_preview',
              creationParams: _document,
              creationParamsCodec: const StandardMessageCodec(),
              gestureRecognizers: gestures,
              onPlatformViewCreated: _created,
            )
          : UiKitView(
              viewType: 'guga/html_preview',
              creationParams: _document,
              creationParamsCodec: const StandardMessageCodec(),
              gestureRecognizers: gestures,
              onPlatformViewCreated: _created,
            ),
    );
  }
}

/// HTML 交付卡：「生成了 1 个页面」，页面标题，点「打开预览」全屏查看。
class PageCard extends StatelessWidget {
  const PageCard(this.html, {super.key, this.streaming = false});
  final String html;
  final bool streaming;
  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: ios.cell,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: ios.separator, width: .6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
            child: Text(
              streaming ? '正在生成页面…' : '生成了 1 个页面',
              style: TextStyle(fontSize: 12.5, color: ios.secondary),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 8, 6),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: const Color(0xFFFF9500).withValues(alpha: .14),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: const Icon(
                    Icons.web_rounded,
                    size: 20,
                    color: Color(0xFFFF9500),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        htmlTitle(html),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        'HTML · ${(utf8.encode(html).length / 1024).toStringAsFixed(1)} KB',
                        style: TextStyle(fontSize: 12.5, color: ios.secondary),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '复制源码',
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: html));
                    showDockToast(context, '已复制源码');
                  },
                  icon: Icon(
                    Icons.copy_rounded,
                    size: 18,
                    color: ios.secondary,
                  ),
                ),
              ],
            ),
          ),
          if (!streaming && (Platform.isAndroid || Platform.isIOS))
            HtmlInline(html, key: ValueKey(html)),
          Divider(height: .6, thickness: .6, color: ios.separator),
          IosPressable(
            onTap: streaming ? null : () => showHtmlPreview(context, html),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              child: Row(
                children: [
                  Text(
                    '打开预览',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: streaming ? ios.secondary : scheme.primary,
                    ),
                  ),
                  const Spacer(),
                  Icon(Icons.chevron_right_rounded, color: ios.chevron),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
