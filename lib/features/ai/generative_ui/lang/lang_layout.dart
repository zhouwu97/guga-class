part of 'lang_view.dart';

bool _iconOnly(GugaNode n) =>
    n.children.length == 1 && n.children.single.type == 'icon';

Widget _button(
  BuildContext context,
  GugaNode n,
  List<Widget> children,
  VoidCallback? click,
) {
  final block = n.props['block'] == true;
  final solid = !const {'outline', 'ghost'}.contains(n.str('variant'));
  final square = _iconOnly(n);
  final color = Theme.of(context).colorScheme.onSurface;
  final question = n.draftQuestion;
  final child = question != null
      ? Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.arrow_upward_rounded, size: 16),
            const SizedBox(width: 6),
            Flexible(
              child: Text(question, style: const TextStyle(fontSize: 14)),
            ),
          ],
        )
      : children.isEmpty
      ? _rich(n.str('label', n.text), const TextStyle(fontSize: 14))
      : Wrap(
          spacing: 4,
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: children,
        );
  return Align(
    widthFactor: 1,
    heightFactor: 1,
    alignment: Alignment.centerLeft,
    child: SizedBox(
      width: square
          ? 40
          : block
          ? double.infinity
          : null,
      height: square ? 40 : null,
      child: TextButton(
        onPressed:
            n.props['disabled'] == true ||
                question == null && !n.events.containsKey('onClick')
            ? null
            : click,
        style: TextButton.styleFrom(
          minimumSize: const Size(40, 40),
          padding: square ? EdgeInsets.zero : null,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          foregroundColor: solid
              ? (color.computeLuminance() < .4 ? Colors.white : Colors.black)
              : color,
          backgroundColor: solid ? color : null,
          disabledBackgroundColor: question != null
              ? IosColors.of(context).fill
              : null,
          disabledForegroundColor: question != null
              ? IosColors.of(context).secondary
              : null,
          side: solid || n.str('variant') == 'ghost'
              ? null
              : BorderSide(
                  color: n.props.containsKey('color')
                      ? color
                      : IosColors.of(context).separator,
                ),
        ),
        child: square
            ? Semantics(
                label: n.str('label').trim().isEmpty
                    ? n.children.single.str('name')
                    : n.str('label'),
                child: child,
              )
            : child,
      ),
    ),
  );
}

Widget? _layout(
  BuildContext context,
  GugaNode n,
  List<Widget> children,
  VoidCallback? click,
) {
  if (n.text.isNotEmpty &&
      const {
        'box',
        'card',
        'column',
        'col',
        'row',
        'grid',
        'grid-item',
        'list',
        'list-item',
      }.contains(n.type)) {
    final small =
        _tile(n) ||
        n.type == 'list-item' &&
            (n.str('label').isNotEmpty || n.props.containsKey('tone')) &&
            n.str('icon').isEmpty;
    children = [
      _rich(
        n.text.trim(),
        TextStyle(
          fontSize: small ? 12.5 : 14,
          height: 1.5,
          color: small && n.str('title').isNotEmpty
              ? n.props.containsKey('tone')
                    ? gugaTextColor('gray', dark: IosColors.of(context).dark)
                    : IosColors.of(context).secondary
              : null,
        ),
        align: _tile(n) && n.str('title').isEmpty ? TextAlign.center : null,
      ),
    ];
  }
  switch (n.type) {
    case 'box':
    case 'card':
    case 'column':
    case 'col':
    case 'row':
    case 'grid':
    case 'grid-item':
      return _box(context, n, children);
    case 'title':
    case 'text':
    case 'caption':
    case '#text':
      return _text(context, n, children);
    case 'button':
      return _button(context, n, children, click);
    case 'spacer':
      return SizedBox.square(dimension: n.dim('size') ?? 0);
    case 'divider':
      return Divider(
        height: n.dim('height') ?? 1,
        thickness: .75,
        color:
            _color(context, n.props['color']) ??
            IosColors.of(context).separator,
      );
    case 'icon':
      return _icon(
        n.str('name'),
        _color(context, n.props['color'], foreground: true) ??
            IconTheme.of(context).color ??
            Theme.of(context).colorScheme.onSurface,
        n.number('size', 18).clamp(8, 96),
      );
    case 'list':
      return _list(context, n, children);
    case 'sequence':
      return _sequence(context, n);
    case 'list-item':
      return _listItem(context, n, children);
    default:
      return null;
  }
}
