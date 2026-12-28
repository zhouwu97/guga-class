import 'dart:convert';

part 'trace_core_v1.dart';

/// 模型只描述有限的状态序列。渲染器不执行代码，也不根据标题猜学习意图。
class TraceLesson {
  const TraceLesson._(this.title, this.kind, this.parameter, this.cases);

  final String title, kind, parameter;
  final List<TraceCase> cases;

  static const guide = r'''
按材料和意图讲任意主题，概念直答，分步预测、参数对比用独立 trace 围栏。沿用用户数据，缺信息先问，揭晓前不泄题。
求通解须代回样例、验最小规模和边界，遇反例修正。区分可行与最优，说明证明局限。
```trace
{"title":"相邻两项求和","kind":"array","cases":[{"name":"示例","initial":["2","3","1"],"steps":[{"ask":"前两项之和？","choices":["4","5"],"answer":1,"values":["2","3","1"],"active":[0,1],"why":"2 + 3 = 5。"},{"values":["2","3","1"],"active":[1,2],"why":"向右移一格，3 + 1 = 4。"}]}]}
```
围栏只含 JSON，所有下标从 0 起。kind 按内容选 array 序列、table 表格或 graph 图。每个 case 有 name、initial 和 steps。initial 为一维短文本数组，可配等长 labels。table 另填 cols（1~8 列，按行铺满，最多 64 格）。graph 用 labels 标明不同顶点（最多 10 个），edges 如 [[0,1,"3"],[1,2,""]]，有向图加 directed:true。array 最多 24 格。
每步给完整等长 values 和解释 why，可用 active 标记格或点、links 标记边，均为下标数组。预测同时给 ask、2~6 个不同 choices 和正确下标 answer，并列可答任一项时用下标数组。调参用顶层 parameter 和至少两组 cases，name 写参数值，各推演 2~8 步。先验算，禁脚本、外链。
''';

  /// 旧记录不带版本号。宿主若尚不能画自环，整段回退到文字提示。
  static TraceLesson? parse(String source, {bool supportsSelfLoops = true}) =>
      _parseTrace(source, supportsSelfLoops: supportsSelfLoops);
}
