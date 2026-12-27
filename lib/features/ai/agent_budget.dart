import 'dart:async';
import 'dart:math' as math;
import '../../ai_endpoint.dart';
import 'token_usage.dart';

/// 费用使用用户填写的同一货币，每百万 Token 单价。只估计模型部分。
class TaskLimits {
  const TaskLimits({
    this.input = 0,
    this.output = 0,
    this.inputPrice = 0,
    this.outputPrice = 0,
    this.cost = 0,
    this.window = 0,
    this.recovery = false,
  });
  final int input, output, window;
  final double inputPrice, outputPrice, cost;
  final bool recovery;
  bool get capped => cost > 0 || output > 0;
  factory TaskLimits.read(Object? raw) {
    if (raw is! Map) return const TaskLimits();
    num number(String k) {
      final n = raw[k];
      return n is num && n.isFinite && n >= 0 && n <= 100000000 ? n : 0;
    }

    return TaskLimits(
      input: number('input').toInt(),
      output: number('output').toInt(),
      inputPrice: number('inputPrice').toDouble(),
      outputPrice: number('outputPrice').toDouble(),
      cost: number('cost').toDouble(),
      window: number('window').toInt(),
      recovery: raw['recovery'] == true,
    );
  }
  Map<String, dynamic> toJson() => {
    'input': input,
    'output': output,
    'window': window,
    'cost': cost,
    'inputPrice': inputPrice,
    'outputPrice': outputPrice,
    'recovery': recovery,
  };
}

/// 每次发送创建一个预算。兼容重试、辅助请求及从安全断点继续时沿用同一账本。
enum ContinuationReason { truncated, empty }

class AgentBudget {
  AgentBudget({
    this.observeUsage = observeTokenUsage,
    this.requestLimit = maxModels,
    this.deadline = const Duration(minutes: 3),
    this.policy = const TaskLimits(),
  });
  static const maxModels = 9, maxSearches = 3, maxPages = 2, maxTools = 24;
  final Duration deadline;
  final TaskLimits policy;
  final bool observeUsage;
  final int requestLimit;
  // counts 会随消息写盘，snapshot 会进恢复点。观测仅覆盖本次进程实际发出的请求。
  final _requests = <Map<String, int>>[];
  List<Map<String, int>> get requestUsage => [
    for (final row in _requests) Map.unmodifiable(row),
  ];
  Map<String, int> get usageCounts =>
      observeUsage ? TokenUsage.summarize(_requests) : const {};

  final _elapsed = Stopwatch()..start();
  int _spentMs = 0, _models = 0, _searches = 0, _pages = 0, _mcp = 0;
  int _repairs = 0, _compatibility = 0, _truncated = 0, _empty = 0;
  int get repairRequests => _repairs;
  bool canContinue(ContinuationReason reason) =>
      remainingModels > 0 &&
      (reason == ContinuationReason.truncated ? _truncated : _empty) < 2;
  int _input = 0,
      _output = 0,
      _reportedIn = 0,
      _reportedOut = 0,
      _reportedTotal = 0;
  int? _reservedInput, _reservedOutput;
  final _tools = <String, int>{};
  // 校验失败只占用修正机会，不算已向用户提过问，也不扣工具总数。
  int _questionErrors = 0;
  int get questionErrors => _questionErrors;
  bool get questionsClosed => _questionErrors >= 2;
  void invalidQuestion() {
    if (!questionsClosed) _questionErrors++;
  }

  final _stopped = Completer<void>();
  Future<void> get whenCancelled => _stopped.future;
  bool get _cancelled => _stopped.isCompleted;
  Duration get elapsed => _elapsed.elapsed + Duration(milliseconds: _spentMs);
  bool _deliveryOnly = false;
  bool get expired => _deliveryOnly || elapsed >= deadline;
  // 只允许交付已收到的正文。active、check 和所有额度入口仍拒绝新请求与操作。
  bool get canDeliver => !_cancelled && (_deliveryOnly || !expired);

  /// 只在等待模型时登记。两个截止计时器可能同时触发，用户取消始终优先。
  bool Function()? interruptDraft;
  bool deadlineHit = false;
  void expire() {
    if (_cancelled || _deliveryOnly) return;
    deadlineHit = true;
    if (interruptDraft?.call() == true) {
      _deliveryOnly = true;
    } else {
      cancel(reason: timeoutMessage);
    }
  }

  Duration get remaining => expired ? Duration.zero : deadline - elapsed;
  bool get active => !_cancelled && !expired;
  String? stopReason;
  void cancel({String? reason}) {
    if (_cancelled) return;
    stopReason = reason;
    _stopped.complete();
  }

  int _holds = 0, _heldTimes = 0;

  /// 等用户确认时不计时，免得犹豫一会儿整轮就超时。取消仍然立即生效。
  Future<T> hold<T>(Future<T> Function() work) async {
    if (_holds++ == 0) _elapsed.stop();
    _heldTimes++;
    try {
      return await work();
    } finally {
      // 停表期间定下的等待时间也作废，按剩余时间重新等。
      _heldTimes++;
      if (--_holds == 0) _elapsed.start();
    }
  }

  /// 到截止点调用 [fire]。中间停过表就按剩余时间接着等。
  DeadlineWatch watch(void Function() fire) => DeadlineWatch._(this, fire);

  /// 停止只终止本地等待。供应商仍可能处理已经发出的请求。
  Future<T> wait<T>(Future<T> work) => Future.any([
    work,
    whenCancelled.then<T>(
      (_) => throw AiEndpointException(
        stopReason ?? '已停止',
        kind: AiErrorKind.interrupted,
      ),
    ),
  ]);

  String get timeoutMessage => '任务超时（${deadline.inSeconds} 秒），已停止后续请求';

  /// 独立调用者也有整轮截止点。整个工具循环共用，重试时不重新开始。
  Future<T> withinDeadline<T>(Future<T> Function() work) async {
    check();
    final timer = watch(expire);
    try {
      return await wait(work());
    } finally {
      timer.cancel();
    }
  }

  void check({bool model = false, bool search = false, bool page = false}) {
    if (_cancelled) {
      throw AiEndpointException(
        stopReason ?? '已停止',
        kind: AiErrorKind.interrupted,
      );
    }
    if (expired) {
      deadlineHit = true;
      throw AiEndpointException(timeoutMessage, kind: AiErrorKind.interrupted);
    }
    if (model && remainingModels <= 0) {
      throw const AiEndpointException(
        '模型请求次数已达上限',
        kind: AiErrorKind.interrupted,
      );
    }
    if (search && searchesExhausted) {
      throw const AiEndpointException(
        '搜索次数已达上限',
        kind: AiErrorKind.interrupted,
      );
    }
    if (page && pagesExhausted) {
      throw const AiEndpointException(
        '读页次数已达上限',
        kind: AiErrorKind.interrupted,
      );
    }
  }

  int get _attempts => _tools.values.fold(0, (n, v) => n + v);
  bool get hasToolAttempts => _attempts > 0;
  int get remainingModels => math.min(requestLimit, maxModels) - _models;
  int get remainingTools => maxTools - _attempts;
  bool get searchesExhausted => _searches >= maxSearches;
  bool get pagesExhausted => _pages >= maxPages;
  bool get mcpExhausted => _mcp >= 9;
  bool toolExhausted(String name, int maximum) =>
      remainingTools <= 0 || attempts(name) >= maximum;
  int attempts(String name) => _tools[name] ?? 0;
  bool attempted(String name) => _tools.containsKey(name);
  bool reserveAnswer = false;

  /// 仅供可选参考预检。不预扣额度，实际请求仍须经过 allocation 和 model。
  bool canAfford(int input, int output) =>
      (policy.input == 0 || _input + input <= policy.input) &&
      (policy.output == 0 || _output + output <= policy.output) &&
      (policy.cost == 0 ||
          _price(_input + input, _output + output) <= policy.cost * 1000000);
  void tool(String name, int maximum) {
    check();
    if (toolExhausted(name, maximum)) {
      throw const AiEndpointException(
        '本轮工具调用已达上限',
        kind: AiErrorKind.interrupted,
      );
    }
    _tools[name] = attempts(name) + 1;
  }

  void mcp() {
    check();
    if (mcpExhausted) {
      throw const AiEndpointException(
        '本轮远程工具请求已达上限',
        kind: AiErrorKind.interrupted,
      );
    }
    _mcp++;
  }

  double _price(int i, int o) => i * policy.inputPrice + o * policy.outputPrice;
  int allocation(int input, int requested) {
    check(model: true);
    if (input < 0 ||
        requested <= 0 ||
        policy.input > 0 && _input + input > policy.input) {
      throw const AiEndpointException(
        '本轮输入 Token 预算不足',
        kind: AiErrorKind.interrupted,
      );
    }
    var out = policy.output > 0
        ? math.min(requested, policy.output - _output)
        : requested;
    if (policy.cost > 0) {
      if (policy.inputPrice <= 0 || policy.outputPrice <= 0) {
        throw const AiEndpointException('请先配置模型单价');
      }
      out = math.min(
        out,
        ((policy.cost * 1000000 - _price(_input + input, _output)) /
                policy.outputPrice)
            .floor(),
      );
    }
    if (out < 1) {
      throw const AiEndpointException(
        '本轮输出或费用预算不足',
        kind: AiErrorKind.interrupted,
      );
    }
    return out;
  }

  void model({
    int input = 4096,
    int output = 4096,
    bool repair = false,
    ContinuationReason? continuation,
    bool compatibility = false,
    bool deferObservation = false,
  }) {
    if (repair && _repairs != 0) {
      throw const AiEndpointException('本轮已发起修订', kind: AiErrorKind.interrupted);
    }
    if (continuation != null && !canContinue(continuation)) {
      throw const AiEndpointException(
        '本轮续写次数已用完',
        kind: AiErrorKind.interrupted,
      );
    }
    if (allocation(input, output) < output) {
      throw const AiEndpointException(
        '本轮模型预算不足',
        kind: AiErrorKind.interrupted,
      );
    }
    _models++;
    if (repair) _repairs++;
    if (continuation == ContinuationReason.truncated) _truncated++;
    if (continuation == ContinuationReason.empty) _empty++;
    if (compatibility) _compatibility++;
    _input += input;
    _output += output;
    _reservedInput = input;
    _reservedOutput = output;
    if (!deferObservation) sent();
  }

  /// 主请求需先预留并写检查点，到实际写出时才计入观测分母。
  void sent() {
    onSent?.call();
    if (observeUsage) {
      _requests.add({
        'estimatedInputTokens': _reservedInput!,
        'cacheUnknownRequests': 1,
      });
    }
  }

  // 后台摘要可能被随时取消，写出即登记，收到实报再结算。
  void Function()? onSent;

  void observe(TokenUsage? report) {
    if (!observeUsage ||
        report == null ||
        !active ||
        _reservedInput == null ||
        _requests.isEmpty ||
        _requests.last.containsKey('reportedRequests')) {
      return;
    }
    _requests.last
      ..remove('cacheUnknownRequests')
      ..addAll(report.counts);
  }

  /// 摘要即使被截断也可能计费。先补足实报超过预留的部分，完整返回后再正常结算。
  void reserveReported(TokenUsage usage) {
    if (_reservedInput == null || !active) return;
    final input = math.max(_reservedInput!, usage.input ?? 0);
    final output = math.max(_reservedOutput!, usage.output ?? 0);
    _input += input - _reservedInput!;
    _output += output - _reservedOutput!;
    _reservedInput = input;
    _reservedOutput = output;
  }

  /// 只在供应商返回拆分用量时结算预留。失败或没有计量的调用保留预估。
  void usage(int input, int output) {
    if (_reservedInput == null || input < 0 || output < 0 || !active) return;
    if (observeUsage) observe(TokenUsage(input: input, output: output));
    _input += input - _reservedInput!;
    _output += output - _reservedOutput!;
    _reportedIn += input;
    _reportedOut += output;
    _reportedTotal += input + output;
    _reservedInput = _reservedOutput = null;
  }

  void totalUsage(int? total) {
    if (total == null || total < 0 || _reservedInput == null || !active) return;
    if (observeUsage) observe(TokenUsage(total: total));
    _reportedTotal += total;
    _reservedInput = _reservedOutput = null;
  }

  void search({required bool responses}) {
    check(model: responses, search: true);
    if (responses && reserveAnswer && remainingModels <= 1) {
      throw const AiEndpointException(
        '剩余请求仅供最终回答',
        kind: AiErrorKind.interrupted,
      );
    }
    if (responses) model();
    _searches++;
  }

  void page() {
    check(page: true);
    _pages++;
  }

  Map<String, int> get counts => {
    'modelRequests': _models,
    if (_repairs > 0) 'repairRequests': _repairs,
    if (_truncated > 0) 'truncatedContinuations': _truncated,
    if (_empty > 0) 'emptyContinuations': _empty,
    if (_compatibility > 0) 'compatibilityRetries': _compatibility,
    'searchRequests': _searches,
    'pageRequests': _pages,
    if (_mcp > 0) 'mcpRequests': _mcp,
    if (_attempts > 0) 'toolAttempts': _attempts,
    if (_reportedIn + _reportedOut > 0) ...{
      'inputTokens': _reportedIn,
      'outputTokens': _reportedOut,
    },
    if (_reportedTotal > 0) 'reportedTokens': _reportedTotal,
    if (policy.cost > 0) 'estimatedMicros': _price(_input, _output).ceil(),
  };

  Map<String, dynamic> get snapshot => {
    ...counts,
    'spentMs': elapsed.inMilliseconds,
    'tools': {..._tools},
    if (_questionErrors > 0) 'questionErrors': _questionErrors,
    'input': _input,
    'output': _output,
  };
  factory AgentBudget.restore(Map raw, TaskLimits policy) {
    int read(String key) {
      final value = raw[key] ?? 0;
      if (value is! int || value < 0 || value > 1000000000) {
        throw const FormatException('无效任务计量');
      }
      return value;
    }

    final b = AgentBudget(policy: policy)
      .._models = read('modelRequests')
      .._questionErrors = read('questionErrors')
      .._repairs = read('repairRequests')
      .._truncated = read('truncatedContinuations') + read('reportSupplements')
      .._empty = read('emptyContinuations') + read('reportSupplements')
      .._compatibility = read('compatibilityRetries')
      .._searches = read('searchRequests')
      .._pages = read('pageRequests')
      .._spentMs = read('spentMs')
      .._mcp = read('mcpRequests')
      .._input = read('input')
      .._output = read('output')
      .._reportedIn = read('inputTokens')
      .._reportedOut = read('outputTokens')
      .._reportedTotal = read('reportedTokens');
    for (final entry in (raw['tools'] as Map).entries) {
      if (entry.value is! int || entry.value < 0 || entry.value > maxTools) {
        throw const FormatException('无效工具计量');
      }
      b._tools[entry.key as String] = entry.value as int;
    }
    if (b._attempts != read('toolAttempts')) {
      throw const FormatException('工具记录不完整');
    }
    b.check(model: true);
    return b;
  }
}

class DeadlineWatch {
  DeadlineWatch._(this._budget, this._fire) {
    _arm();
  }
  final AgentBudget _budget;
  final void Function() _fire;
  Timer? _timer;

  void _arm() {
    final seen = _budget._heldTimes;
    _timer = Timer(
      _budget._holds > 0 ? const Duration(seconds: 1) : _budget.remaining,
      () => _budget._holds > 0 || seen != _budget._heldTimes ? _arm() : _fire(),
    );
  }

  void cancel() => _timer?.cancel();
}
