import 'package:flutter/material.dart';

const startupFullEdition = String.fromEnvironment('GUGA_EDITION') == 'full';

/// 每次应用根组件创建时展示一次；前后台切换不会重新计时。
class StartupGate extends StatefulWidget {
  const StartupGate({super.key, required this.builder, required this.enabled});

  final WidgetBuilder builder;
  final bool enabled;

  @override
  State<StartupGate> createState() => _StartupGateState();
}

class _StartupGateState extends State<StartupGate>
    with SingleTickerProviderStateMixin {
  late final controller =
      AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 900),
      )..addStatusListener((status) {
        if (status == AnimationStatus.completed) setState(() {});
      });

  @override
  void initState() {
    super.initState();
    if (!widget.enabled) {
      controller.value = 1;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) controller.forward();
    });
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => controller.isCompleted
      ? widget.builder(context)
      : StartupPage(animation: controller);
}

class StartupPage extends StatelessWidget {
  const StartupPage({super.key, this.animation});

  final Animation<double>? animation;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mark = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipOval(
          child: Image.asset(
            'assets/branding/app-icon.jpg',
            width: 112,
            height: 112,
            excludeFromSemantics: true,
          ),
        ),
        const SizedBox(height: 24),
        Text(
          '咕嘎课程表',
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
    return Scaffold(
      body: SafeArea(
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child:
                  animation == null || MediaQuery.disableAnimationsOf(context)
                  ? mark
                  : FadeTransition(
                      opacity: animation!.drive(
                        CurveTween(
                          curve: const Interval(0, .5, curve: Curves.easeOut),
                        ),
                      ),
                      child: mark,
                    ),
            ),
            if (startupFullEdition)
              Positioned(
                left: 24,
                right: 24,
                bottom: 32,
                child: Text(
                  '干翻沈理校园',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
