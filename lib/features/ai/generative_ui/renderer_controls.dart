part of 'renderer.dart';

// ───────────────────────── 交互组件 ─────────────────────────

/// 业务卡和教学图解共用轨道、滑钮及按压反馈。
SliderThemeData gugaSliderTheme(BuildContext context) {
  final ios = IosColors.of(context);
  final secondary = Theme.of(context).colorScheme.onSurfaceVariant;
  return SliderTheme.of(context).copyWith(
    trackHeight: 6,
    activeTrackColor: ios.fill,
    inactiveTrackColor: ios.fill,
    thumbColor: Colors.white,
    overlayColor: secondary.withValues(alpha: .12),
    thumbShape: _GugaThumb(dark: ios.dark),
    trackShape: const RoundedRectSliderTrackShape(),
    tickMarkShape: SliderTickMarkShape.noTickMark,
    overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
  );
}

Widget _buildSlider(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final label = node.props['label'] as String;
  final bind = node.props['bind'] as String;
  final unit = node.props['unit'] as String?;
  final dark = Theme.of(context).brightness == Brightness.dark;
  final def = render.controller.document.header.state[bind]!;
  final minV = def.min!;
  final maxV = def.max!;
  final step = def.step!;
  final divisions = ((maxV - minV) / step).round();
  final current = (render.controller.get(bind) as num).toDouble();
  // Flutter 的离散滑轨会把滑块位置也吸到最近的刻度。仅在显示非刻度值时
  // 改用连续滑轨，拖动仍由 change 按声明的步长取值。
  final position = (current - minV) / step;
  final onTick = (position - position.round()).abs() <= 1e-7;

  final plain = node.props['plainTrack'] == true;
  String displayVal(double v) {
    if (plain) {
      // 消除刻度相加的尾差，不能把相邻的小量值截成同一个数。
      final display = double.parse(v.toStringAsPrecision(15));
      final rounded = (display - v).abs() <= step * 1e-7 ? display : v;
      final digits =
          rounded.abs() < 1e15 && rounded == rounded.truncateToDouble()
          ? rounded.toInt().toString()
          : rounded.toString();
      final suffix = unit?.trim() ?? '';
      return suffix.isEmpty ? digits : '$digits $suffix';
    }
    final s = gugaDisplay(v, digits: render.v2 ? 4 : 6);
    return unit != null && unit.isNotEmpty ? '$s $unit' : s;
  }

  void change(double raw) {
    final snapped = GugaStateDef.tickValue(
      minV,
      step,
      ((raw - minV) / step).round(),
    ).clamp(minV, maxV);
    if (snapped != current) {
      HapticFeedback.selectionClick();
      try {
        render.controller.set(bind, snapped);
      } catch (_) {}
    }
  }

  final secondary = Theme.of(context).colorScheme.onSurfaceVariant;
  // 离散参数提供无需拖动的 ± 调节（中性描边，不用主色）。
  final bounds = TextStyle(
    color: secondary,
    fontSize: 12,
    fontFeatures: _tabularFigures,
  );
  final discrete = !plain && divisions >= 2 && divisions <= 30;
  Widget stepButton(bool up) {
    final enabled = up ? current < maxV : current > minV;
    return IconButton(
      tooltip: up ? '下一步' : '上一步',
      style: IconButton.styleFrom(
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        disabledForegroundColor: secondary.withValues(alpha: .4),
        side: BorderSide(color: gugaCardLine(dark)),
        minimumSize: const Size(32, 32),
        fixedSize: const Size(32, 32),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.padded,
      ),
      icon: Icon(
        up ? Icons.chevron_right_rounded : Icons.chevron_left_rounded,
        size: 20,
      ),
      onPressed: enabled ? () => change(current + (up ? step : -step)) : null,
    );
  }

  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      if (!plain || label.isNotEmpty)
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          children: [
            Text(label, style: const TextStyle(fontSize: 14)),
            Text(
              displayVal(current),
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                fontFeatures: _tabularFigures,
              ),
            ),
          ],
        ),
      Semantics(
        slider: true,
        label: label,
        value: displayVal(current),
        child: SliderTheme(
          data: plain
              ? gugaSliderTheme(context).copyWith(
                  activeTrackColor: Theme.of(context).colorScheme.primary,
                )
              : gugaSliderTheme(context),
          child: Row(
            children: [
              if (discrete) stepButton(false),
              Expanded(
                child: SizedBox(
                  height: 34,
                  child: Slider(
                    key: ValueKey('guga-slider-$bind'),
                    semanticFormatterCallback: plain ? displayVal : null,
                    value: current.clamp(minV, maxV),
                    min: minV,
                    max: maxV,
                    divisions: onTick && divisions > 0 && divisions <= 500
                        ? divisions
                        : null,
                    onChanged: render.v2 && render.streaming ? null : change,
                  ),
                ),
              ),
              if (discrete) stepButton(true),
            ],
          ),
        ),
      ),
      // 无标题的纯滑轨由外层排版提供读数，显式刻度也由调用方绘制。
      if (plain &&
          label.trim().isNotEmpty &&
          (node.props['marks'] as List?)?.isNotEmpty != true)
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: Text(displayVal(minV), style: bounds)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                displayVal(maxV),
                style: bounds,
                textAlign: TextAlign.end,
              ),
            ),
          ],
        ),
    ],
  );
}

Widget _buildSegmented(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final ios = IosColors.of(context);
  final ink = Theme.of(context).colorScheme.onSurface;
  final label = node.props['label'] as String;
  final bind = node.props['bind'] as String;
  final options = node.props['options'] as List;
  final current = render.controller.get(bind) as String;

  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      if (label.trim().isNotEmpty) ...[
        Text(label, style: TextStyle(fontSize: 13.5, color: ios.secondary)),
        const SizedBox(height: 8),
      ],
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final raw in options)
            Builder(
              builder: (_) {
                final opt = raw as Map;
                final optLabel = opt['label'] as String;
                final optValue = opt['value'] as String;
                final selected = current == optValue;
                return Semantics(
                  button: true,
                  selected: selected,
                  label: '$label $optLabel',
                  child: InkWell(
                    key: ValueKey('guga-seg-$bind-$optValue'),
                    borderRadius: BorderRadius.circular(20),
                    onTap: render.v2 && render.streaming
                        ? null
                        : () {
                            if (!selected) {
                              HapticFeedback.selectionClick();
                              try {
                                render.controller.set(bind, optValue);
                              } catch (_) {}
                            }
                          },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: selected ? ios.fill : Colors.transparent,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        optLabel,
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: selected ? ink : ios.secondary,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    ],
  );
}

Widget _buildSelect(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final ios = IosColors.of(context);
  final label = node.props['label'] as String;
  final bind = node.props['bind'] as String;
  final options = node.props['options'] as List;
  final current = render.controller.get(bind) as String;

  return Row(
    children: [
      Expanded(
        child: Text(
          label,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
        ),
      ),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: ios.fill,
          borderRadius: BorderRadius.circular(14),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            key: ValueKey('guga-select-$bind'),
            value: current,
            borderRadius: BorderRadius.circular(14),
            items: [
              for (final raw in options)
                DropdownMenuItem<String>(
                  value: (raw as Map)['value'] as String,
                  child: Text(raw['label'] as String),
                ),
            ],
            onChanged: render.v2 && render.streaming
                ? null
                : (v) {
                    if (v != null) {
                      HapticFeedback.selectionClick();
                      try {
                        render.controller.set(bind, v);
                      } catch (_) {}
                    }
                  },
          ),
        ),
      ),
    ],
  );
}

Widget _buildCheckbox(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final ios = IosColors.of(context);
  final ink = Theme.of(context).colorScheme.onSurface;
  final dark = Theme.of(context).brightness == Brightness.dark;
  final label = node.props['label'] as String;
  final bind = node.props['bind'] as String;
  final checked = render.controller.get(bind) as bool;

  return Semantics(
    checked: checked,
    label: label,
    child: InkWell(
      key: ValueKey('guga-checkbox-$bind'),
      borderRadius: BorderRadius.circular(12),
      onTap: render.v2 && render.streaming
          ? null
          : () {
              HapticFeedback.selectionClick();
              try {
                render.controller.set(bind, !checked);
              } catch (_) {}
            },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: checked ? ink : Colors.transparent,
                border: Border.all(
                  color: checked ? ink : ios.secondary,
                  width: 1.6,
                ),
              ),
              child: checked
                  ? Icon(
                      Icons.check_rounded,
                      size: 15,
                      color: dark ? ios.page : Colors.white,
                    )
                  : null,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(label, style: const TextStyle(fontSize: 15.5)),
            ),
          ],
        ),
      ),
    ),
  );
}

// ───────────────────────── 动作按钮 ─────────────────────────

Widget _buildButton(
  BuildContext context,
  GugaUiNodeRecord node,
  GugaRenderContext render,
) {
  final ios = IosColors.of(context);
  final dark = Theme.of(context).brightness == Brightness.dark;
  final ink = Theme.of(context).colorScheme.onSurface;
  final label = node.props['label'] as String;
  final action = Map<String, dynamic>.from(node.props['action'] as Map);
  final isLocalOnly =
      action['type'] == 'set_state' || action['type'] == 'reset_state';
  final enabled = !render.streaming || isLocalOnly;

  if (action['type'] == 'draft_prompt') {
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton(
        key: ValueKey('guga-draft-${node.id}'),
        style: OutlinedButton.styleFrom(
          foregroundColor: ink,
          side: BorderSide(color: ios.separator),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          minimumSize: const Size(0, 44),
        ),
        onPressed: enabled && render.dispatcher.callbacks.onDraftPrompt != null
            ? () => render.dispatcher.dispatch(
                context: context,
                controller: render.controller,
                action: action,
              )
            : null,
        child: Row(
          children: [
            Expanded(child: Text(label)),
            const SizedBox(width: 8),
            Icon(Icons.north_west_rounded, size: 16, color: ios.secondary),
          ],
        ),
      ),
    );
  }

  return SizedBox(
    height: 46,
    child: FilledButton(
      key: ValueKey('guga-button-${node.id}'),
      style: FilledButton.styleFrom(
        backgroundColor: ink,
        foregroundColor: dark ? ios.page : Colors.white,
        disabledBackgroundColor: ios.fill,
        disabledForegroundColor: ios.secondary,
        shape: const StadiumBorder(),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
      onPressed: enabled
          ? () {
              HapticFeedback.lightImpact();
              render.dispatcher.dispatch(
                context: context,
                controller: render.controller,
                action: action,
                userTriggered: true,
              );
            }
          : null,
      child: Text(label),
    ),
  );
}
