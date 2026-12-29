import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter_math_fork/flutter_math.dart';

import '../../../glass_dock.dart';
import '../../../ios.dart';
import '../answer_format.dart';
import 'expression.dart';
import 'formula.dart';
import 'lookup.dart';
import 'tree_layout.dart';
import 'protocol.dart';
import 'registry.dart';
import 'svg_diagram.dart' show parseSvgColor;
import 'renderer.dart' show gugaSeriesColor, gugaTextColor;

part 'tree_view.dart';
part 'teaching_cells.dart';
part 'teaching_lookup.dart';
part 'teaching_stepper.dart';
part 'teaching_math_code.dart';
part 'teaching_diagram.dart';

/// 讲解类组件：cells（数组格子）、stepper（步骤播放器）、math（公式）、code（代码）、diagram（台阶图）。
/// 视觉参数对应 output/design/guga-ui-components.html v1 设计稿。

const _tabular = [FontFeature.tabularFigures()];

/// 数据元素的浅底色（格子、图形），随深浅色主题切换；容器不使用。
Color gugaTint(String? token, {required bool dark}) => switch (token) {
  'blue' => dark ? const Color(0xFF1F2D44) : const Color(0xFFEAF1FD),
  'purple' => dark ? const Color(0xFF2C2640) : const Color(0xFFF0EBFC),
  'green' => dark ? const Color(0xFF17342E) : const Color(0xFFE3F4EE),
  'teal' => dark ? const Color(0xFF16332E) : const Color(0xFFDEF1ED),
  'orange' => dark ? const Color(0xFF3A2C1D) : const Color(0xFFFCEFE0),
  'red' => dark ? const Color(0xFF40201F) : const Color(0xFFFCE5E7),
  _ when token?.startsWith('#') == true =>
    (parseSvgColor(token) ?? Colors.grey).withValues(alpha: dark ? .24 : .12),
  _ => dark ? const Color(0xFF262A31) : const Color(0xFFF3F4F6),
};

/// 普通格子的描边。
Color gugaOutline(bool dark) =>
    dark ? const Color(0xFF5B616B) : const Color(0xFFA3ABB8);

/// 待算、已排除格子的浅描边。
Color gugaFaintLine(bool dark) =>
    dark ? const Color(0xFF353A43) : const Color(0xFFE3E5E9);

/// 卡片与图框的 1px 描边。
Color gugaCardLine(bool dark) =>
    dark ? const Color(0xFF2E333B) : const Color(0xFFE5E7EB);

/// 卡片纯色底。
Color gugaCellFill(bool dark) =>
    dark ? const Color(0xFF1E2126) : const Color(0xFFFFFFFF);

/// 数字保留指定精度内的有效小数，字符串原样。
String gugaDisplay(Object? v, {int digits = 2}) {
  if (v is num) {
    final d = v.toDouble();
    if ((d - d.roundToDouble()).abs() < 1e-9) return '${d.round()}';
    var s = formatGugaNumber(d, digits: digits);
    if (s.contains('.')) {
      s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
    }
    return s;
  }
  return '$v';
}

bool _dark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;
