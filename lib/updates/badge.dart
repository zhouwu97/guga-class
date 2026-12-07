import 'package:flutter/material.dart';

/// 关于页与学校适配共用的未读更新提示。
class UpdateBadge extends StatelessWidget {
  const UpdateBadge(this.label, {super.key});
  final String label;
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const DecoratedBox(
        decoration: BoxDecoration(
          color: Color(0xFFFF3B30),
          shape: BoxShape.circle,
        ),
        child: SizedBox.square(dimension: 8),
      ),
      const SizedBox(width: 6),
      Text(
        label,
        style: const TextStyle(fontSize: 16, color: Color(0xFFFF3B30)),
      ),
    ],
  );
}
