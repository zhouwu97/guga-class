import 'package:flutter/material.dart';

import '../../../ios.dart';

/// 她身前的话。从上到下：用户刚说的话、她说的这一句、内容和确认卡片。
/// 没有的部分不占位置，出现和收起时淡入淡出并让出高度。
class PetTalk extends StatelessWidget {
  const PetTalk({
    super.key,
    required this.grip,
    this.question = '',
    this.words = '',
    this.studyWait,
    this.doing = '',
    this.cards,
    this.onWords,
    this.onAgain,
  });

  /// 对话框顶上的横杠，由场景给出，上拉展开完整对话。
  final Widget grip;
  final String question, words;
  final String? studyWait;

  /// 正在做的事，写成一行小字。
  final String doing;
  final Widget? cards;
  final VoidCallback? onWords;

  /// 她说完收起以后，再看刚才那句。
  final VoidCallback? onAgain;

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    // 等待文字仍在原行显示，读屏只更新独立的状态标签。
    final wait = studyWait;
    final prose = wait == null
        ? null
        : words
              .substring(0, (words.length - wait.length).clamp(0, words.length))
              .trimRight();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PetSlot(
          child: question.isEmpty
              ? null
              : ExcludeSemantics(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Container(
                      constraints: const BoxConstraints(maxWidth: 290),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 15,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: Color.alphaBlend(
                          scheme.primary.withValues(
                            alpha: ios.dark ? .34 : .18,
                          ),
                          PetCard.colorOf(context),
                        ),
                        borderRadius: const BorderRadius.only(
                          topLeft: Radius.circular(20),
                          topRight: Radius.circular(20),
                          bottomLeft: Radius.circular(20),
                          bottomRight: Radius.circular(6),
                        ),
                      ),
                      child: Text(
                        question,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 15, height: 1.5),
                      ),
                    ),
                  ),
                ),
        ),
        PetSlot(
          child: words.isEmpty && doing.isEmpty
              ? null
              : PetCard(
                  child: Stack(
                    children: [
                      Semantics(
                        liveRegion: true,
                        label: wait,
                        explicitChildNodes: wait != null,
                        child: GestureDetector(
                          key: const ValueKey('guga-pet-words'),
                          behavior: HitTestBehavior.opaque,
                          onTap: onWords,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(20, 24, 20, 16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (words.isNotEmpty)
                                  ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxHeight: 190,
                                    ),
                                    child: SingleChildScrollView(
                                      primary: false,
                                      reverse: true,
                                      child: Text(
                                        words,
                                        semanticsLabel: prose,
                                        style: const TextStyle(
                                          fontSize: 17,
                                          height: 1.6,
                                        ),
                                      ),
                                    ),
                                  ),
                                if (doing.isNotEmpty && words.isNotEmpty)
                                  const SizedBox(height: 4),
                                if (doing.isNotEmpty) _Doing(doing),
                              ],
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        height: 30,
                        child: grip,
                      ),
                    ],
                  ),
                ),
        ),
        Flexible(
          child: PetSlot(
            child: cards == null
                ? null
                : SingleChildScrollView(
                    primary: false,
                    clipBehavior: Clip.none,
                    child: cards,
                  ),
          ),
        ),
        PetSlot(
          gap: 0,
          child: onAgain == null
              ? null
              : Center(
                  child: GestureDetector(
                    key: const ValueKey('guga-pet-again'),
                    behavior: HitTestBehavior.opaque,
                    onTap: onAgain,
                    child: Semantics(
                      button: true,
                      child: SizedBox(
                        height: 44,
                        child: Center(
                          widthFactor: 1,
                          child: DecoratedBox(
                            decoration: PetCard.decoration(context, 16),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 6,
                              ),
                              child: Text(
                                '再看刚才那句',
                                style: TextStyle(
                                  fontSize: 14,
                                  color: ios.secondary,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

/// 浮在她身前的卡片。她在动，底色不透明，不做毛玻璃。
class PetCard extends StatelessWidget {
  const PetCard({super.key, required this.child, this.onTap, this.padding});
  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsets? padding;

  static Color colorOf(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
      ? const Color(0xff25282f)
      : Colors.white;

  static BoxDecoration decoration(BuildContext context, double radius) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return BoxDecoration(
      color: colorOf(context),
      borderRadius: BorderRadius.circular(radius),
      boxShadow: [
        BoxShadow(
          color: (dark ? Colors.black : const Color(0xff1e2846)).withValues(
            alpha: dark ? .3 : .09,
          ),
          blurRadius: 18,
          offset: const Offset(0, 5),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final body = Padding(padding: padding ?? EdgeInsets.zero, child: child);
    return DecoratedBox(
      decoration: decoration(context, 24),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(24),
        clipBehavior: Clip.antiAlias,
        child: MediaQuery.disableAnimationsOf(context)
            ? _press(body)
            : AnimatedSize(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                alignment: Alignment.bottomCenter,
                child: _press(body),
              ),
      ),
    );
  }

  Widget _press(Widget child) => onTap == null
      ? child
      : Semantics(
          button: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: child,
          ),
        );
}

class _Doing extends StatefulWidget {
  const _Doing(this.text);
  final String text;

  @override
  State<_Doing> createState() => _DoingState();
}

class _DoingState extends State<_Doing> with SingleTickerProviderStateMixin {
  late final _beat = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    MediaQuery.disableAnimationsOf(context) ? _beat.stop() : _beat.repeat();
  }

  @override
  void dispose() {
    _beat.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Row(
    children: [
      RepaintBoundary(
        child: CustomPaint(
          size: const Size(26, 6),
          painter: _Dots(_beat, Theme.of(context).colorScheme.primary),
        ),
      ),
      const SizedBox(width: 9),
      Expanded(
        child: Text(
          widget.text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 15,
            height: 1.7,
            color: IosColors.of(context).secondary,
          ),
        ),
      ),
    ],
  );
}

class _Dots extends CustomPainter {
  _Dots(this.beat, this.color) : super(repaint: beat);
  final Animation<double> beat;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    for (var i = 0; i < 3; i++) {
      final t = (beat.value - i * .14) % 1;
      final glow = t < .6 ? 1 - (t - .3).abs() / .3 : 0.0;
      canvas.drawCircle(
        Offset(3 + 10.0 * i, size.height / 2),
        3,
        Paint()..color = color.withValues(alpha: .25 + .75 * glow),
      );
    }
  }

  @override
  bool shouldRepaint(_Dots old) => old.color != color || old.beat != beat;
}

/// 一格内容：出现时撑开并淡入，收起时先留着最后的样子淡出。
class PetSlot extends StatefulWidget {
  const PetSlot({super.key, required this.child, this.gap = 8});
  final Widget? child;

  /// 和下面一格的距离。
  final double gap;

  @override
  State<PetSlot> createState() => _PetSlotState();
}

class _PetSlotState extends State<PetSlot> with SingleTickerProviderStateMixin {
  late Widget? _shown = widget.child;
  late final _in = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
    value: widget.child == null ? 0 : 1,
  );
  late final _curve = CurvedAnimation(
    parent: _in,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );

  @override
  void didUpdateWidget(PetSlot old) {
    super.didUpdateWidget(old);
    final on = widget.child != null;
    if (on) _shown = widget.child;
    if (MediaQuery.disableAnimationsOf(context)) {
      _in.value = on ? 1 : 0;
    } else {
      on ? _in.forward() : _in.reverse();
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _in.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _in,
    child: Padding(
      padding: EdgeInsets.only(bottom: widget.gap),
      child: _shown,
    ),
    builder: (_, child) => _in.isDismissed
        ? const SizedBox(width: double.infinity)
        : IgnorePointer(
            ignoring: widget.child == null,
            child: ExcludeSemantics(
              excluding: widget.child == null,
              child: Align(
                alignment: Alignment.topCenter,
                heightFactor: _curve.value,
                child: Opacity(opacity: _in.value, child: child),
              ),
            ),
          ),
  );
}
