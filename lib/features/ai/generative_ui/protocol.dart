import 'dart:convert';

/// Guga UI v1 协议资源上限（对齐 guga-ui-protocol.md）。
class GugaUiLimits {
  static const int maxPayloadBytes = 256 * 1024;
  static const int maxNodes = 128;
  static const int maxRecords = 130;
  static const int maxStateAndComputed = 64;
  static const int maxDepth = 24;
  static const int maxEvalSteps = 4096;
  static const int maxChildrenPerNode = 64;
  static const int maxStringLength = 500;
  static const int maxOpArgs = 32;
  static const int maxOptions = 32;
  static const int maxSeries = 16;
  static const int maxTableRows = 64;
  static const int maxTableColumns = 8;
}

final RegExp _validIdPattern = RegExp(r'^[A-Za-z][A-Za-z0-9_]{0,63}$');
const Set<String> _reservedIds = {
  'constructor',
  'prototype',
  '__proto__',
  'toString',
  'valueOf',
  'hasOwnProperty',
};

bool isSafeGugaId(Object? raw) =>
    raw is String &&
    _validIdPattern.hasMatch(raw) &&
    !_reservedIds.contains(raw);

bool isFiniteNumber(Object? value) =>
    value is num && value.isFinite && !value.isNaN;

bool isValidGugaScalar(Object? value) =>
    isFiniteNumber(value) ||
    value is bool ||
    (value is String && value.length <= GugaUiLimits.maxStringLength);

class GugaUiProtocolException implements Exception {
  const GugaUiProtocolException(
    this.message, {
    this.code = 'protocol',
    this.nodeId,
  });
  final String code;
  final String? nodeId;
  Map<String, Object> toJson() => {
    'code': code,
    if (nodeId != null) 'node': nodeId!,
    'message': message,
  };
  final String message;

  @override
  String toString() => message;
}

/// 严格检测单行 JSON 中是否存在重复键（Dart 默认 jsonDecode 会静默覆盖重复键）。
void assertNoDuplicateJsonKeys(String source) {
  var i = 0;
  final len = source.length;

  void skipWs() {
    while (i < len) {
      final c = source.codeUnitAt(i);
      if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D) {
        i++;
      } else {
        break;
      }
    }
  }

  String parseString() {
    if (i >= len || source.codeUnitAt(i) != 0x22) {
      throw const GugaUiProtocolException('JSON 字符串语法错误');
    }
    final start = i++;
    while (i < len) {
      final c = source.codeUnitAt(i++);
      if (c == 0x5C) {
        if (i >= len) throw const GugaUiProtocolException('JSON 转义不完整');
        i++;
      } else if (c == 0x22) {
        return jsonDecode(source.substring(start, i)) as String;
      }
    }
    throw const GugaUiProtocolException('JSON 字符串未闭合');
  }

  void parseValue(int depth) {
    if (depth > GugaUiLimits.maxDepth + 8) {
      throw const GugaUiProtocolException('JSON 嵌套深度超限');
    }
    skipWs();
    if (i >= len) throw const GugaUiProtocolException('JSON 意外结束');
    final c = source.codeUnitAt(i);
    if (c == 0x7B) {
      // '{'
      i++;
      final keys = <String>{};
      skipWs();
      if (i < len && source.codeUnitAt(i) == 0x7D) {
        i++;
        return;
      }
      while (true) {
        skipWs();
        final key = parseString();
        if (!keys.add(key)) {
          throw GugaUiProtocolException('检测到重复的 JSON 键：$key');
        }
        skipWs();
        if (i >= len || source.codeUnitAt(i) != 0x3A) {
          throw const GugaUiProtocolException('JSON 对象缺少冒号');
        }
        i++;
        parseValue(depth + 1);
        skipWs();
        if (i < len && source.codeUnitAt(i) == 0x2C) {
          i++;
          continue;
        }
        if (i < len && source.codeUnitAt(i) == 0x7D) {
          i++;
          return;
        }
        throw const GugaUiProtocolException('JSON 对象未正确闭合');
      }
    } else if (c == 0x5B) {
      // '['
      i++;
      skipWs();
      if (i < len && source.codeUnitAt(i) == 0x5D) {
        i++;
        return;
      }
      while (true) {
        parseValue(depth + 1);
        skipWs();
        if (i < len && source.codeUnitAt(i) == 0x2C) {
          i++;
          continue;
        }
        if (i < len && source.codeUnitAt(i) == 0x5D) {
          i++;
          return;
        }
        throw const GugaUiProtocolException('JSON 数组未正确闭合');
      }
    } else if (c == 0x22) {
      parseString();
    } else {
      // number / true / false / null
      while (i < len) {
        final ch = source.codeUnitAt(i);
        if (ch == 0x2C ||
            ch == 0x7D ||
            ch == 0x5D ||
            ch == 0x20 ||
            ch == 0x09 ||
            ch == 0x0A ||
            ch == 0x0D) {
          break;
        }
        i++;
      }
    }
  }

  parseValue(0);
}

enum GugaStateKind { number, string, boolean }

class GugaStateDef {
  const GugaStateDef.number({
    required this.initial,
    required this.min,
    required this.max,
    required this.step,
  }) : kind = GugaStateKind.number,
       options = const [];

  const GugaStateDef.string({required this.initial, required this.options})
    : kind = GugaStateKind.string,
      min = null,
      max = null,
      step = null;

  const GugaStateDef.boolean({required this.initial})
    : kind = GugaStateKind.boolean,
      min = null,
      max = null,
      step = null,
      options = const [];

  final GugaStateKind kind;
  final Object initial;
  final double? min;
  final double? max;
  final double? step;
  final List<String> options;

  static GugaStateDef parse(String key, Object? raw) {
    if (!isSafeGugaId(key) || raw is! Map) {
      throw GugaUiProtocolException('非法状态声明：$key');
    }
    final type = raw['type'];
    if (type == 'number') {
      if (raw.keys.any(
        (k) => !const {'type', 'initial', 'min', 'max', 'step'}.contains(k),
      )) {
        throw GugaUiProtocolException('number 状态包含未知字段：$key');
      }
      final initial = raw['initial'];
      final min = raw['min'];
      final max = raw['max'];
      final step = raw['step'];
      if (!isFiniteNumber(initial) ||
          !isFiniteNumber(min) ||
          !isFiniteNumber(max) ||
          !isFiniteNumber(step)) {
        throw GugaUiProtocolException('number 状态参数非法：$key');
      }
      final dMin = (min as num).toDouble();
      final dMax = (max as num).toDouble();
      final dStep = (step as num).toDouble();
      final dInit = (initial as num).toDouble();
      if (dMin > dMax || dStep <= 0) {
        throw GugaUiProtocolException('number 状态边界非法：$key');
      }
      final def = GugaStateDef.number(
        initial: dInit,
        min: dMin,
        max: dMax,
        step: dStep,
      );
      def.validateValue(dInit);
      return def;
    }
    if (type == 'string') {
      if (raw.keys.any(
        (k) => !const {'type', 'initial', 'options'}.contains(k),
      )) {
        throw GugaUiProtocolException('string 状态包含未知字段：$key');
      }
      final initial = raw['initial'];
      final rawOptions = raw['options'];
      if (initial is! String ||
          initial.length > GugaUiLimits.maxStringLength ||
          rawOptions is! List ||
          rawOptions.isEmpty ||
          rawOptions.length > GugaUiLimits.maxOptions) {
        throw GugaUiProtocolException('string 状态参数非法：$key');
      }
      final options = <String>[];
      for (final opt in rawOptions) {
        if (opt is! String || opt.length > GugaUiLimits.maxStringLength) {
          throw GugaUiProtocolException('string 状态选项非法：$key');
        }
        options.add(opt);
      }
      final def = GugaStateDef.string(initial: initial, options: options);
      def.validateValue(initial);
      return def;
    }
    if (type == 'boolean') {
      if (raw.keys.any((k) => !const {'type', 'initial'}.contains(k))) {
        throw GugaUiProtocolException('boolean 状态包含未知字段：$key');
      }
      final initial = raw['initial'];
      if (initial is! bool) {
        throw GugaUiProtocolException('boolean 状态初值非法：$key');
      }
      return GugaStateDef.boolean(initial: initial);
    }
    throw GugaUiProtocolException('不支持的状态类型：$type');
  }

  // 正负相抵时只消除起点量级的浮点尾差，保留独立的小量值。
  static double tickValue(double min, double step, num index) {
    final v = min + index * step;
    return v.abs() <= min.abs() * 1e-15 ? 0.0 : v;
  }

  Object validateValue(Object? value) {
    switch (kind) {
      case GugaStateKind.number:
        if (!isFiniteNumber(value)) {
          throw const GugaUiProtocolException('number 状态值必须为有限数字');
        }
        final v = (value as num).toDouble();
        final dMin = min!;
        final dMax = max!;
        final dStep = step!;
        if (v < dMin - 1e-9 || v > dMax + 1e-9) {
          throw const GugaUiProtocolException('number 状态值超出上下限');
        }
        final steps = (v - dMin) / dStep;
        // 大起点配微小步长时，相减会损失精度。直接由档位计算出的值仍精确合法。
        final tick = steps.roundToDouble();
        final snapped = tickValue(dMin, dStep, tick);
        if (!steps.isFinite || (steps - tick).abs() > 1e-7 && v != snapped) {
          throw const GugaUiProtocolException('number 状态值未对齐步长');
        }
        return snapped.clamp(dMin, dMax);
      case GugaStateKind.string:
        if (value is! String || !options.contains(value)) {
          throw const GugaUiProtocolException('string 状态值不在允许选项内');
        }
        return value;
      case GugaStateKind.boolean:
        if (value is! bool) {
          throw const GugaUiProtocolException('boolean 状态值必须为布尔型');
        }
        return value;
    }
  }

  bool isCompatibleWith(GugaStateDef other) {
    if (kind != other.kind) return false;
    return switch (kind) {
      GugaStateKind.number =>
        min == other.min && max == other.max && step == other.step,
      GugaStateKind.string =>
        options.length == other.options.length &&
            options.every(other.options.contains),
      GugaStateKind.boolean => true,
    };
  }
}

class GugaUiStartRecord {
  const GugaUiStartRecord({
    required this.version,
    required this.root,
    required this.state,
    required this.computed,
  });

  final int version;
  final String root;
  final Map<String, GugaStateDef> state;
  final Map<String, Object?> computed;
}

class GugaUiNodeRecord {
  const GugaUiNodeRecord({
    required this.id,
    required this.type,
    required this.props,
    this.children,
    this.degradedReason,
  });

  final String id;
  final String type;
  final Map<String, dynamic> props;
  final List<String>? children;
  final String? degradedReason;

  bool get isDegraded => degradedReason != null;
}

/// 增量 UI 编辑补丁记录（阶段四 5.9）。
class GugaUiPatchRecord {
  const GugaUiPatchRecord({
    this.root,
    this.upsertNodes = const [],
    this.removeNodeIds = const [],
    this.upsertState = const {},
    this.upsertComputed = const {},
  });

  final String? root;
  final List<GugaUiNodeRecord> upsertNodes;
  final List<String> removeNodeIds;
  final Map<String, GugaStateDef> upsertState;
  final Map<String, Object?> upsertComputed;
}

/// 完整的 Guga UI 文档模型（支持流式部分态 partial 与完成态 ended）。
class GugaUiDocument {
  const GugaUiDocument({
    required this.header,
    required this.nodes,
    required this.ended,
    this.warnings = const [],
  });

  final GugaUiStartRecord header;
  final Map<String, GugaUiNodeRecord> nodes;
  final bool ended;
  final List<String> warnings;

  bool get isComplete => ended && nodes.containsKey(header.root);
}
