import 'dart:convert';

part 'trace_core_v1.dart';

typedef TraceRead = ({TraceLesson? lesson, String? error});

/// 模型只描述有限的状态序列。渲染器不执行代码，也不根据标题猜学习意图。
class TraceLesson {
  const TraceLesson._(this.title, this.kind, this.parameter, this.cases);

  final String title, kind, parameter;
  final List<TraceCase> cases;

  static const guide = r'''
用户要互动推演或带着逐步预测时，数据齐全就直接输出含全部步骤的 ```trace 围栏，由卡片逐步提问和揭晓，不改成文字来回问。缺数据才先问。通解用最终公式或代码回验样例，列中间值对照题面和推演，再验最小规模、边界，有误修正。分清可行与最优，说明证明局限。
独立 ```trace 围栏仅JSON {title,kind,cases}，下标从0起，禁额外字段、脚本、外链。cases数组每项含name、initial、steps，可加与initial等长的labels。调参用顶层parameter，至少两组，name写参数值。initial和每步完整values用一维短文本数组。
kind选array序列（0~24格，空帧[]，每组须有非空帧）、table表格（加cols，1~8列按行铺满≤64格）、graph图（labels、edges均在每个case内，顶点名各异≤10个，边数组项[起点下标,终点下标,边标签]，有向加directed:true）。仅无labels的array可变长，其余同initial长。
steps每步含values、解释why，可用active、links下标数组分别高亮格、边。预测在动作当步给ask及2~6个不同choices，先显示前帧（首步initial），揭晓才显示values、why。answer填验算后的正确下标，并列任选用下标数组。
''';

  /// 旧记录不带版本号。宿主若尚不能画自环，整段回退到文字提示。
  static TraceLesson? parse(String source, {bool supportsSelfLoops = true}) =>
      read(source, supportsSelfLoops: supportsSelfLoops).lesson;

  static TraceRead read(String source, {bool supportsSelfLoops = true}) {
    const invalid = (lesson: null, error: '推演数据不完整，请重试。');
    if (source.length > 32768) return invalid;
    // 仅用加引号的副本验证建议是否可行。下标等必须是整数，不能建议改成字符串。
    final checked = source.replaceAllMapped(_tokens, _quoteIfRounded);
    final lesson = _parseTrace(checked, supportsSelfLoops: supportsSelfLoops);
    if (lesson == null) return invalid;
    if (checked != source) {
      return (lesson: null, error: '推演中的数字超出显示精度，请让助手将这些数字写成带双引号的字符串后重试。');
    }
    return (lesson: lesson, error: null);
  }
}

// 只分辨 JSON 字符串和数字。跳过整个字符串，包括转义的引号和反斜线。
final _tokens = RegExp(
  r'"(?:[^"\\]|\\[\s\S])*"?|-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?',
);

String _quoteIfRounded(Match match) {
  final raw = match[0]!;
  if (raw.startsWith('"')) return raw;
  // 与内核的 jsonDecode 和 _cell 使用同一平台的实际显示值，保留原生 int。
  final value = jsonDecode(raw) as num;
  final displayed = value.toString();
  if (!value.isFinite ||
      raw != displayed && _decimal(raw) != _decimal(displayed)) {
    return '"$raw"';
  }
  return raw;
}

// 用有效数字和十进制位移比较 1.20e3 与 1200.0，避免再次舍入或展开大指数。
(String, int)? _decimal(String token) {
  final parts = token.toLowerCase().split('e');
  final mantissa = parts.first.split('.');
  final digits = mantissa.join().replaceFirst('-', '');
  var start = 0, end = digits.length;
  while (start < end && digits[start] == '0') {
    start++;
  }
  if (start == end) return ('0', 0);
  while (digits[end - 1] == '0') {
    end--;
  }
  final exponent = parts.length == 1 ? 0 : int.tryParse(parts.last);
  if (exponent == null) return null;
  final fraction = mantissa.length == 1 ? 0 : mantissa.last.length;
  final power = exponent - fraction + digits.length - end;
  final significant = digits.substring(start, end);
  return (token.startsWith('-') ? '-$significant' : significant, power);
}
