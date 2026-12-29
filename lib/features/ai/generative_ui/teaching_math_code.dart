part of 'teaching.dart';

// ───────────────────────── math ─────────────────────────

final _placeholder = RegExp(r'<<([A-Za-z][A-Za-z0-9_]*)(?::([a-z]+))?>>');

/// 把 `<<name>>` / `<<name:blue>>` 替换成当前数值；带颜色时用 \textcolor 着色。
String gugaTexSubstitute(
  String tex,
  Map<String, Object?> values, {
  required bool dark,
  Set<String> confirmed = const {},
  int digits = 2,
}) => tex.replaceAllMapped(_placeholder, (m) {
  final raw = gugaDisplay(
    values[m[1]],
    digits: digits,
  ).replaceAll(RegExp(r'[\\{}$%&#^_~]'), '');
  if (m[2] == null) return '{$raw}';
  final color = m[2] != 'red' && confirmed.contains(m[1]) ? 'green' : m[2];
  final hex = gugaTextColor(
    color,
    dark: dark,
  ).toARGB32().toRadixString(16).padLeft(8, '0').substring(2);
  return '{\\textcolor{#$hex}{$raw}}';
});

Widget buildGugaMath(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final dark = _dark(context);
  final p = node.props;
  final source = p['tex'] as String;
  final template = prepareGugaTex(source, v2: render.v2);
  if (template == null) return Text(source);
  final values = <String, Object?>{
    for (final e in ((p['vars'] as Map?) ?? const {}).entries)
      e.key as String: render.controller.evaluate(e.value),
  };
  final tex = gugaTexSubstitute(
    template,
    values,
    dark: dark,
    digits: render.v2 ? 4 : 2,
    confirmed: {
      for (final e in ((p['vars'] as Map?) ?? const {}).entries)
        if (render.isConfirmed(e.value)) e.key as String,
    },
  );
  final block = p['display'] != 'inline';
  final ink = Theme.of(context).colorScheme.onSurface;
  final formula = SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Math.tex(
      tex,
      mathStyle: block ? MathStyle.display : MathStyle.text,
      settings: const TexParserSettings(maxExpand: 128),
      textStyle: TextStyle(fontSize: block ? 17 : 16, color: ink),
      onErrorFallback: (_) => Text(
        tex.replaceAll(RegExp(r'\\textcolor\{[^}]*\}'), ''),
        style: TextStyle(fontSize: 15, color: ink),
      ),
    ),
  );
  return Semantics(
    excludeSemantics: true,
    label: '公式 $tex'.replaceAll(RegExp(r'\\textcolor\{[^}]*\}|[{}]'), ''),
    // 公式不加框，居中一行。
    child: block
        ? Center(child: formula)
        : Align(alignment: Alignment.centerLeft, child: formula),
  );
}

// ───────────────────────── code ─────────────────────────

String _langName(String lang) => switch (lang) {
  'python' || 'py' => 'Python',
  'cpp' || 'c++' => 'C++',
  'javascript' || 'js' => 'JavaScript',
  'typescript' || 'ts' => 'TypeScript',
  'java' => 'Java',
  'c' => 'C',
  'dart' => 'Dart',
  'go' => 'Go',
  'rust' => 'Rust',
  'sql' => 'SQL',
  _ => lang,
};

Widget buildGugaCode(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final dark = _dark(context);
  final ios = IosColors.of(context);
  final ink = Theme.of(context).colorScheme.onSurface;
  final lang = (node.props['lang'] as String).toLowerCase();
  final colors = codeBlockColors(dark);
  final source = (node.props['source'] as String).trimRight();
  final lines = source.split('\n');
  final marks = <int>{};
  for (final expression in (node.props['highlight'] as List?) ?? const []) {
    final line = render.controller.evaluate(expression);
    if (line is num &&
        line.isFinite &&
        line == line.truncate() &&
        line >= 1 &&
        line <= lines.length) {
      marks.add(line.toInt());
    }
  }
  const fontSize = 12.5, height = 1.6;
  final lineH = MediaQuery.textScalerOf(context).scale(fontSize) * height;
  final style = TextStyle(
    fontFamily: 'monospace',
    fontSize: fontSize,
    height: height,
    color: ink,
  );
  const strut = StrutStyle(
    fontFamily: 'monospace',
    fontSize: fontSize,
    height: height,
    forceStrutHeight: true,
  );
  final numberStyle = style.copyWith(
    color: ios.secondary.withValues(alpha: .7),
  );
  return Container(
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: colors.surface,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          color: colors.edge,
          padding: const EdgeInsets.only(left: 12),
          child: Row(
            children: [
              Icon(Icons.code_rounded, size: 15, color: ios.secondary),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  _langName(lang),
                  style: TextStyle(fontSize: 12.5, color: ios.secondary),
                ),
              ),
              IconButton(
                tooltip: '复制代码',
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: source));
                  showDockToast(context, '已复制');
                },
                icon: Icon(Icons.copy_rounded, size: 16, color: ios.secondary),
              ),
              const SizedBox(width: 2),
            ],
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Stack(
              children: [
                for (final n in marks)
                  if (n <= lines.length)
                    Positioned(
                      key: ValueKey('guga-code-highlight-$n'),
                      left: 0,
                      right: 0,
                      top: (n - 1) * lineH,
                      height: lineH,
                      child: ColoredBox(
                        color: gugaSeriesColor(
                          'green',
                          dark: dark,
                        ).withValues(alpha: .10),
                      ),
                    ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 22,
                        child: Text(
                          [
                            for (var i = 1; i <= lines.length; i++) '$i',
                          ].join('\n'),
                          textAlign: TextAlign.left,
                          style: numberStyle,
                          strutStyle: strut,
                        ),
                      ),
                      Text.rich(
                        codeSpan(source, lang, dark),
                        style: style,
                        strutStyle: strut,
                        softWrap: false,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
