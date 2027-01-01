import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../ui.dart' show IosColors, showDockToast;
import 'answer_format.dart' show codeBlockColors, codeSpan;

/// 代码卡使用中性灰底，左上显示语言，右上提供复制，长代码可以展开。
class CodeCard extends StatefulWidget {
  const CodeCard(this.lang, this.body, {super.key, this.onCodeTap});
  final String lang, body;
  final VoidCallback? onCodeTap;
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
        // 可选择文本会接管轻触，嵌在选项里时仍要能点代码作答。
        onTap: widget.onCodeTap,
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
