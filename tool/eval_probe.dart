import 'dart:convert';
import 'dart:math';

import 'package:guga_schedule/features/ai/token_usage.dart';

typedef ProbeSend = Future<TokenUsage?> Function(List<Map<String, String>>);

TokenUsage? _validInput(TokenUsage? usage) =>
    (usage?.input ?? 0) > 0 ? usage : null;

Future<TokenUsage?> probeWithRetry(
  Map<String, dynamic> effort,
  Future<(int, TokenUsage?)> Function(Map<String, dynamic>) post,
) async {
  var (status, usage) = await post({...effort, 'max_tokens': 512});
  if (status != 200) (status, usage) = await post(const {});
  return status == 200 ? _validInput(usage) : null;
}

class EvalProbe {
  EvalProbe({
    this.baseline,
    this.previousWarning = false,
    this.previousUnstable = false,
  });

  final int? baseline;
  final bool previousWarning;
  final bool previousUnstable;
  int? before, after;
  final reads = <int?>[];
  final anomalies = <int>[];

  EvalProbe.fromJson(Map data)
    : baseline = data['baseline'],
      previousWarning = data['previousWarning'] == true,
      previousUnstable = data['previousUnstable'] == true,
      before = data['before'],
      after = data['after'] {
    reads.addAll((data['reads'] as List).cast<int?>());
    anomalies.addAll((data['anomalies'] as List).cast<int>());
  }

  Map<String, Object?> toJson() => {
    'baseline': baseline,
    'before': before,
    'after': after,
    'reads': reads,
    'anomalies': anomalies,
    'previousWarning': previousWarning,
    'previousUnstable': previousUnstable,
  };

  static Future<int?> _extra(ProbeSend send) async {
    final usage = await send(const [
      {'role': 'user', 'content': '1'},
    ]);
    if (usage == null || usage.abnormal) return null;
    final input = usage.input;
    return input == null || input < 1 ? null : input - 1;
  }

  Future<void> start(ProbeSend send, {bool check = false}) async {
    before = await _extra(send);
    if (!check) return;
    final random = Random.secure();
    final id = base64Url.encode(List.generate(16, (_) => random.nextInt(256)));
    final messages = [
      {'role': 'user', 'content': '$id ${'0123456789abcdef ' * 512}'},
    ];
    for (var i = 0; i < 4; i++) {
      final usage = _validInput(await send(List.unmodifiable(messages)));
      if (usage?.abnormal == true) anomalies.add(i);
      reads.add(usage?.read);
      messages.addAll([
        {'role': 'assistant', 'content': '1'},
        {'role': 'user', 'content': '${i + 2}'},
      ]);
    }
  }

  Future<void> finish(ProbeSend send) async => after = await _extra(send);

  bool get unstable {
    if (previousUnstable) return true;
    var previous = 0;
    for (var i = 1; i < reads.length; i++) {
      final read = reads[i];
      if (anomalies.contains(i) ||
          read == null ||
          read == 0 ||
          read < previous) {
        return true;
      }
      previous = read;
    }
    return false;
  }

  List<String> get _reasons => [
    if (before == null || after == null)
      '没有取得读数'
    else if (before != after)
      '前后读数不一致',
    if (baseline != null && before != null && baseline != before) '与对照读数不一致',
    if (previousWarning) '此前批次不可比',
  ];

  bool get incomparable => _reasons.isNotEmpty;

  String get _readings => [
    for (final (i, read) in reads.indexed)
      anomalies.contains(i) ? '异常' : read ?? '未知',
  ].join(' / ');

  String get report => [
    '实测（开始 / 结束）额外输入 ${before ?? "未知"} / ${after ?? "未知"} Token'
        '（单字符请求的上报输入减 1）'
        '${baseline == null ? "" : "，对照 $baseline Token"}。',
    if (incomparable) '**不可比**（${_reasons.join('，')}）',
    if (reads.isNotEmpty) '缓存自检各次读取量（首轮预热） $_readings Token。',
    if (unstable) '**本接口的缓存数据不可用于对比**',
    '额外输入可能包含消息封装。仅凭实测差值无法推断具体内容或扣费。',
  ].join('\n\n');
}
