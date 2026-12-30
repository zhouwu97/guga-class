part of 'teaching.dart';

/// 目标在本机修改，只有再次提问才会将最新数值放入本会话的图解摘要。
Widget buildGugaLookup(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final props = node.props, controller = render.controller;
  final binary = props['method'] == 'binary';
  final values = lookupValues(props['items'], props['method']);
  final stepKey = props['bind'] as String;
  final targetKey = props['target']['ref'] as String;
  final target = (controller.get(targetKey) as num).toInt();
  final initial = (controller.document.header.state[targetKey]!.initial as num)
      .toInt();
  final indexFrom = lookupIndexFrom(props);
  final frames = lookupTrace(
    values,
    target,
    binary: binary,
    indexFrom: indexFrom,
  );
  final index = ((controller.get(stepKey) as num).toInt() - 1).clamp(
    0,
    frames.length - 1,
  );
  final frame = frames[index];
  final ios = IosColors.of(context);
  final dark = _dark(context);
  void change(int value) {
    if (!context.mounted) return;
    controller.set(stepKey, 1);
    controller.set(targetKey, value);
  }

  Future<void> edit() async {
    int? read(String text) {
      final n = int.tryParse(text);
      return n != null && n.abs() <= lookupLimit ? n : null;
    }

    final text = await showIosInput(
      context,
      title: '查找目标',
      value: '$target',
      placeholder: '整数',
      action: '重新查找',
      keyboardType: const TextInputType.numberWithOptions(signed: true),
      validator: (v) => read(v) == null ? '请输入不超过六位的整数' : null,
    );
    final next = text == null ? null : read(text);
    if (next != null && context.mounted) change(next);
  }

  final states = [
    for (var i = 0; i < values.length; i++)
      if (i < frame.left || i > frame.right)
        'skip'
      else if (i == frame.current)
        frame.hit
            ? 'pick'
            : binary
            ? 'mid'
            : 'cur'
      else if (binary && i == frame.left)
        'srcA'
      else if (binary && i == frame.right)
        'srcB'
      else
        'done',
  ];
  final cells = GugaUiNodeRecord(
    id: 'values',
    type: 'cells',
    props: {
      'items': values,
      'states': states,
      'indexFrom': indexFrom,
      'range': {'from': frame.left, 'to': frame.right},
      if (!frame.empty)
        'marks': [
          if (binary && frame.left == frame.right)
            {
              'at': frame.left,
              'label': 'L = R',
              'color': frame.hit ? 'green' : 'gray',
            }
          else if (binary) ...[
            {
              'at': frame.left,
              'label': 'L',
              'color': frame.hit && frame.current == frame.left
                  ? 'green'
                  : 'blue',
            },
            {
              'at': frame.right,
              'label': 'R',
              'color': frame.hit && frame.current == frame.right
                  ? 'green'
                  : 'purple',
            },
          ],
          {
            'at': frame.current,
            'label': binary ? 'mid' : 'i',
            'top': true,
            'color': frame.hit ? 'green' : 'orange',
          },
        ],
    },
  );
  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              '查找目标',
              style: TextStyle(fontSize: 14, color: ios.secondary),
            ),
          ),
          IconButton(
            tooltip: '减小目标',
            onPressed: target > -lookupLimit ? () => change(target - 1) : null,
            icon: const Icon(Icons.remove_rounded, size: 19),
          ),
          OutlinedButton(
            key: ValueKey('lookup-target-$targetKey'),
            onPressed: edit,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(62, 44),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              side: BorderSide(color: ios.separator),
            ),
            child: Text(
              '$target',
              semanticsLabel: '目标值 $target，轻点编辑',
              style: TextStyle(
                color: gugaTextColor('blue', dark: dark),
                fontWeight: FontWeight.w600,
                fontFeatures: _tabular,
              ),
            ),
          ),
          IconButton(
            tooltip: '增大目标',
            onPressed: target < lookupLimit ? () => change(target + 1) : null,
            icon: const Icon(Icons.add_rounded, size: 19),
          ),
        ],
      ),
      if (initial != target)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: ValueKey('lookup-reset-$targetKey'),
            onPressed: () => change(initial),
            icon: const Icon(Icons.restart_alt_rounded, size: 17),
            label: Text(
              '恢复原例中的目标 $initial',
              style: const TextStyle(fontSize: 13),
            ),
            style: TextButton.styleFrom(
              foregroundColor: ios.secondary,
              padding: const EdgeInsets.symmetric(horizontal: 4),
            ),
          ),
        ),
      const SizedBox(height: 10),
      buildGugaCells(context, cells, render),
      const SizedBox(height: 12),
      Text(
        frame.note,
        style: TextStyle(
          height: 1.5,
          fontSize: 15,
          color: frame.hit ? gugaTextColor('green', dark: dark) : null,
        ),
      ),
      if (frames.length > 1) ...[
        const SizedBox(height: 12),
        _StepperView(
          node: GugaUiNodeRecord(
            id: 'progress',
            type: 'stepper',
            props: {'bind': stepKey, 'label': '第', 'unit': '步'},
          ),
          render: render,
          count: frames.length,
          explanation: frame.note,
        ),
      ],
    ],
  );
}
