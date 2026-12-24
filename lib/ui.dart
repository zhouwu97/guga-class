/// 咕嘎界面组件统一入口。分组页用法见 getting_started.dart 和
/// features/ai/generative_ui/lang/preview_page.dart。
library;

import 'package:flutter/material.dart';

import 'ios.dart';

export 'ios.dart';
export 'glass_dock.dart'
    show
        GlassSurface,
        GlassMenuEntry,
        showGlassMenu,
        showDockToast,
        GugaDock,
        DockAction,
        DockSwipe;

/// 设置类二级页。由调用方提供 ListView 或其他滚动容器，避免嵌套滚动。
class IosGroupedPage extends StatelessWidget {
  const IosGroupedPage({
    super.key,
    required this.title,
    required this.body,
    this.actions = const [],
    this.showBack = true,
    this.onBack,
    this.busy = false,
    this.maxWidth,
  });

  final String title;
  final Widget body;
  final List<Widget> actions;
  final bool showBack, busy;
  final VoidCallback? onBack;
  final double? maxWidth;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: IosColors.of(context).page,
    appBar: IosSettingsBar(
      title,
      actions: actions,
      showBack: showBack,
      onBack: onBack,
      busy: busy,
    ),
    body: SafeArea(
      child: maxWidth == null
          ? body
          : Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxWidth!),
                child: body,
              ),
            ),
    ),
  );
}

/// 无点击操作的多行说明。可点击的设置项使用 [IosRow]。
class IosInfoRow extends StatelessWidget {
  const IosInfoRow(this.icon, this.tint, this.title, this.detail, {super.key});
  final IconData icon;
  final Color tint;
  final String title, detail;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        IosTile(icon, tint),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 16.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                detail,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.45,
                  color: IosColors.of(context).secondary,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

/// 分组里的输入行：左边名称、右边右对齐的输入框，[error] 显示在下方。
class IosFieldRow extends StatelessWidget {
  const IosFieldRow({
    super.key,
    required this.label,
    required this.controller,
    this.hint,
    this.error,
    this.suffix,
    this.enabled = true,
    this.secret = false,
    this.keyboardType,
    this.onChanged,
    this.labelWidth = .3,
  });

  final String label;
  final TextEditingController controller;
  final String? hint, error;
  final Widget? suffix;
  final bool enabled, secret;
  final TextInputType? keyboardType;
  final ValueChanged<String>? onChanged;

  /// 名称最多占屏宽的比例，放不下时换行。
  final double labelWidth;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 50),
            child: Row(
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: MediaQuery.sizeOf(context).width * labelWidth,
                  ),
                  child: ExcludeSemantics(
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 16.5,
                        height: 1.25,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Semantics(
                    label: label,
                    child: TextField(
                      controller: controller,
                      enabled: enabled,
                      obscureText: secret,
                      autocorrect: false,
                      enableSuggestions: false,
                      keyboardType: keyboardType,
                      textInputAction: TextInputAction.done,
                      onTapOutside: (_) => FocusScope.of(context).unfocus(),
                      onChanged: onChanged,
                      textAlign: TextAlign.end,
                      style: TextStyle(
                        fontSize: 15.5,
                        color: enabled ? scheme.onSurface : ios.secondary,
                      ),
                      decoration: InputDecoration(
                        hintText: hint,
                        hintStyle: TextStyle(color: ios.chevron),
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        disabledBorder: InputBorder.none,
                        filled: false,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 14,
                        ),
                      ),
                    ),
                  ),
                ),
                ?suffix,
              ],
            ),
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                error!,
                textAlign: TextAlign.end,
                style: TextStyle(fontSize: 13, color: scheme.error),
              ),
            ),
        ],
      ),
    );
  }
}

/// 可折叠的分组行。长列表中提供页面内唯一的稳定 key，滚出视口后可恢复状态。
class IosDisclosure extends StatefulWidget {
  const IosDisclosure({
    super.key,
    required this.title,
    required this.child,
    this.expandedTitle,
    this.icon,
    this.tint,
  });

  final String title;
  final String? expandedTitle;
  final IconData? icon;
  final Color? tint;
  final Widget child;

  @override
  State<IosDisclosure> createState() => _IosDisclosureState();
}

class _IosDisclosureState extends State<IosDisclosure> {
  // 与正文中 SelectableText 等控件的滚动偏移分开存储。
  Object get storageId => (IosDisclosure, widget.key);
  late bool expanded =
      widget.key != null &&
      PageStorage.maybeOf(context)?.readState(context, identifier: storageId) ==
          true;

  void toggle() {
    setState(() => expanded = !expanded);
    if (widget.key != null) {
      PageStorage.maybeOf(
        context,
      )?.writeState(context, expanded, identifier: storageId);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Semantics(
        expanded: expanded,
        child: IosRow(
          icon: widget.icon,
          tint: widget.tint,
          title: expanded ? widget.expandedTitle ?? widget.title : widget.title,
          trailing: AnimatedRotation(
            turns: expanded ? .25 : 0,
            duration: const Duration(milliseconds: 180),
            child: const IosChevron(),
          ),
          onTap: toggle,
        ),
      ),
      if (expanded)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: widget.child,
        ),
    ],
  );
}
