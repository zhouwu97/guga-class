import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'edition.dart';
import 'features/ai/agent_budget.dart';
import 'features/ai/model_adapter.dart';
import 'features/ai/model_exchange.dart';
import 'features/ai/responses.dart';
import 'features/ai/completion.dart'
    show readResponseObject, completionProblem, isStructuredRejection;
import 'features/ai/token_usage.dart';

/// AI 直接识别只编进 GitHub 完整版：构建时传 `--dart-define=GUGA_EDITION=full`。
/// 应用商店版不传，[aiBuiltinEnabled] 为常量 false，依赖它的分支在编译期整段去掉，包里没有调用模型的代码。
/// 完整版也不带任何密钥：接口地址、模型和 API Key 由用户在「AI 接口」里自己填（见 ai_settings.dart）。
const aiBuiltinEnabled = fullEdition;

/// [effort] 给推理模型的思考强度（如 low），支持的模型默认 low，非推理模型不发送该参数。
typedef AiEndpoint = ({String url, String model, String key, String? effort});

bool modelBusy(Object? error) => RegExp(
  r'overloaded|over capacity|high demand|\bbusy\b|繁忙|过载',
  caseSensitive: false,
).hasMatch(error.toString());

/// 地址可以写基础地址（…/v1）或完整地址（…/chat/completions）。
Uri chatCompletionsUri(String url) {
  final base = url.trim().replaceFirst(RegExp(r'/+$'), '');
  return Uri.parse(
    base.endsWith('/chat/completions') ? base : '$base/chat/completions',
  );
}

/// 只按接口明确返回的状态和错误标识分类，不从耗时或可回显用户输入的正文猜测。
AiEndpointException? endpointTimeout(int status, Object? data) {
  const upstream = '上游服务响应超时，请稍后重试';
  const request = '接口报告请求超时，请稍后重试';
  if (status == HttpStatus.gatewayTimeout) {
    return AiEndpointException(
      upstream,
      statusCode: status,
      kind: AiErrorKind.interrupted,
    );
  }
  if (status == HttpStatus.requestTimeout) {
    return AiEndpointException(
      request,
      statusCode: status,
      kind: AiErrorKind.interrupted,
    );
  }
  // 保留鉴权、余额、模型不存在及限流等明确的状态。
  if (const {401, 402, 403, 404, 429}.contains(status)) return null;
  if (data is! Map) return null;
  final nested = data['error'];
  if (status == 200 && nested == null && data['type'] != 'error') return null;
  final error = nested is Map ? nested : data;
  for (final field in [error['code'], error['type']]) {
    if (field is! String) continue;
    switch (field.toLowerCase()) {
      case 'upstream_timeout' || 'gateway_timeout':
        return AiEndpointException(
          upstream,
          statusCode: status,
          kind: AiErrorKind.interrupted,
        );
      case 'timeout' || 'timeout_error' || 'request_timeout':
        return AiEndpointException(
          request,
          statusCode: status,
          kind: AiErrorKind.interrupted,
        );
    }
  }
  return null;
}

/// 拉取接口支持的模型名（GET …/models），按字母排序。
/// 地址写基础地址或完整的 …/chat/completions 都行。
Future<List<String>> listAiModels(
  HttpClient client,
  String url,
  String key,
) async {
  var base = url.trim().replaceFirst(RegExp(r'/+$'), '');
  base = base.replaceFirst(RegExp(r'/chat/completions$'), '');
  try {
    return await () async {
      final req = await client.getUrl(Uri.parse('$base/models'));
      req.followRedirects = false;
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      Object? data;
      try {
        data = jsonDecode(body);
      } on FormatException {
        data = null;
      }
      if (endpointTimeout(res.statusCode, data) case final error?) {
        throw error;
      }
      if (res.statusCode != 200) {
        final message = _redact(switch (data) {
          {'error': {'message': final String m}} => m,
          {'error': final String m} => m,
          _ => body,
        }, key);
        throw AiEndpointException(switch (res.statusCode) {
          401 || 403 => 'API Key 无效或没有权限（${res.statusCode}）：$message',
          404 => '这个服务不提供模型列表（404），请手动填写模型名',
          _ => '获取模型列表失败（${res.statusCode}）：$message',
        });
      }
      final list = switch (data) {
        {'data': final List l} => l,
        final List l => l,
        _ => const [],
      };
      final ids = <String>{
        for (final m in list)
          if (m is Map && m['id'] is String && (m['id'] as String).isNotEmpty)
            m['id'] as String
          else if (m is String && m.isNotEmpty)
            m,
      };
      if (ids.isEmpty) {
        throw const AiEndpointException('服务没有返回模型，请手动填写模型名');
      }
      return ids.toList()..sort();
    }().timeout(const Duration(seconds: 20));
  } on TimeoutException {
    throw const AiEndpointException('获取模型列表超时，请检查地址和网络');
  } on SocketException {
    throw const AiEndpointException('连不上 AI 服务，请检查地址和网络');
  } on HandshakeException {
    throw const AiEndpointException('AI 服务的 HTTPS 证书无效');
  } on FormatException {
    throw const AiEndpointException('接口地址格式不对');
  } on ArgumentError {
    throw const AiEndpointException('请检查接口地址和 API Key 格式');
  } on IOException {
    throw const AiEndpointException('获取模型列表失败，请检查网络和接口设置');
  }
}

/// 按 OpenAI 兼容格式发一次对话，返回模型回复的文字。
/// 图片以 data URL 内嵌；没有图片时只发文字，纯文本模型也能用。
/// [client] 由页面持有，离开页面时强制关闭即可中断请求。
Future<String> askAiEndpoint(
  HttpClient client,
  AiEndpoint e,
  String prompt, {
  ({List<Map<String, dynamic>> rows, int tokens}) Function()? summaryHistory,
  List<Map<String, dynamic>> summaryTools = const [],
  List<int>? image,
  String mime = 'image/jpeg',
  void Function()? beforeSend,
  int? maxOutput,
  ModelAdapter? adapter,
  AgentBudget? budget,
  int inputTokens = 4096,
  bool requireComplete = false,
}) async {
  final limits = budget ?? AgentBudget();
  final model = adapter ?? ModelAdapter(e);
  final wire = ResponseWire(e, model);
  try {
    return await limits.withinDeadline(() async {
      final exchange = ModelExchange(client, limits);
      var retry = false;
      final triedHistory = <ReasoningHistory>{};
      while (true) {
        late Map<String, dynamic> effort;
        var padded = false;
        final summarizing = summaryHistory != null;
        void write(HttpClientRequest req, bool transientRetry) {
          // 连接和重试等待期间授权、课表都可能变化。每次写出前重新核对投影。
          final projected = summaryHistory?.call();
          effort = wire.effort;
          padded =
              projected?.rows.any((row) => row['reasoning_content'] == ' ') ??
              false;
          final payload = utf8.encode(
            wire.encode(
              jsonEncode({
                'model': e.model,
                if (maxOutput != null) 'max_tokens': maxOutput,
                ...effort,
                'messages': [
                  ...?projected?.rows,
                  {
                    'role': 'user',
                    'content': image == null
                        ? prompt
                        : [
                            {'type': 'text', 'text': prompt},
                            {
                              'type': 'image_url',
                              'image_url': {
                                'url':
                                    'data:$mime;base64,${base64Encode(image)}',
                              },
                            },
                          ],
                  },
                ],
                if (summaryTools.isNotEmpty) 'tools': summaryTools,
                if (wire.responses && summaryTools.isNotEmpty)
                  'tool_choice': 'none',
              }),
            ),
          );
          beforeSend?.call();
          limits.model(
            input: projected?.tokens ?? inputTokens,
            output: maxOutput ?? 4096,
            compatibility: retry && !transientRetry,
            deferObservation: true,
          );
          req.followRedirects = false;
          req.headers.contentType = ContentType.json;
          req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${e.key}');
          req.add(payload);
          limits.sent();
          model.sent(effort, responses: wire.responses);
        }

        Future<String?> read(int status, Stream<List<int>> bytes) async {
          // 鉴权拒绝与正文是否完整无关。不能因错误正文解码失败而继续发出本轮提问。
          if (summarizing && (status == 401 || status == 403)) {
            throw AiEndpointException(
              'AI 服务拒绝了请求（$status）',
              statusCode: status,
            );
          }
          final body = await bytes.transform(utf8.decoder).join();
          limits.check();
          Object? data;
          try {
            data = jsonDecode(body);
          } on FormatException {
            data = null;
          }
          // 摘要和后台整理可能收到已计费的截断或拒答，先结算再决定是否采用。
          final settleBeforeValidation =
              summarizing || wire.responses && requireComplete;
          if ((limits.observeUsage || settleBeforeValidation) && data is Map) {
            final usage = TokenUsage.parse(data['usage']);
            if (limits.observeUsage) limits.observe(usage);
            if (settleBeforeValidation && usage != null) {
              // 正文截断也要结算完整的实报用量。只有部分数据时不释放预算。
              if (status == 200 && usage.complete) {
                limits.usage(usage.input!, usage.output!);
              } else if (status == 200 && usage.total != null) {
                limits.reserveReported(usage);
                limits.totalUsage(usage.total);
              } else {
                limits.reserveReported(usage);
              }
            }
          }
          if (wire.retry(status, body, tools: summaryTools.isNotEmpty)) {
            return null;
          }
          if (wire.responses) {
            if (status != 200) throw completionProblem(status, body);
            final answer = readResponseObject(data);
            if (answer.finishReason == 'refusal' ||
                answer.calls.isNotEmpty ||
                answer.interrupted ||
                answer.text.trim().isEmpty) {
              throw AiEndpointException(
                summarizing ? '摘要未完整生成，已保留上下文' : 'AI 服务没有返回完整文字',
                kind: answer.finishReason == 'refusal'
                    ? AiErrorKind.rejected
                    : AiErrorKind.interrupted,
              );
            }
            if (!settleBeforeValidation &&
                answer.chatInputTokens != null &&
                answer.chatOutputTokens != null) {
              limits.usage(answer.chatInputTokens!, answer.chatOutputTokens!);
            }
            wire.accepted(effort);
            return answer.text;
          }
          if (summarizing && (status == 400 || status == 422)) {
            final detail = ModelAdapter.rejectionDetail(body);
            if (detail.contains('reasoning_content')) {
              if (model.disabled) {
                throw const AiEndpointException(ModelAdapter.historyError);
              }
              model.rejectHistory(detail, triedHistory, padded: padded);
              return null;
            }
          }
          if (model.rejectEffort(status, body)) return null;
          if (endpointTimeout(status, data) case final error?) {
            throw error;
          }
          if (status != 200) {
            final message = _redact(switch (data) {
              {'error': {'message': final String m}} => m,
              {'error': final String m} => m,
              _ => body,
            }, e.key);
            throw AiEndpointException(
              switch (status) {
                401 || 403 => 'AI 服务拒绝了请求（$status）：$message',
                404 => 'AI 服务地址或模型不可用（404）：$message',
                429 => 'AI 服务额度用完或请求太频繁（429），请稍后再试',
                _ => 'AI 服务返回 $status：$message',
              },
              statusCode: status,
              busy: modelBusy(body),
              kind:
                  (status == 429 && !isStructuredRejection(data)) ||
                      status >= 500 ||
                      modelBusy(body)
                  ? AiErrorKind.interrupted
                  : AiErrorKind.rejected,
            );
          }
          if (data case {
            'choices': [final Map choice, ...],
          } when requireComplete) {
            final reason = choice['finish_reason'];
            if (reason != null && reason != 'stop') {
              if (data case {
                'usage': {
                  'prompt_tokens': final int input,
                  'completion_tokens': final int output,
                },
              }) {
                limits.usage(input, output);
              }
              throw const AiEndpointException(
                '整理结果不完整',
                kind: AiErrorKind.interrupted,
              );
            }
          }
          // 摘要是对后续历史的替代。被截断、拒绝或没有有效文字时不能提交。
          if (data case {'choices': [final Map choice, ...]} when summarizing) {
            final reason = choice['finish_reason'];
            final message = choice['message'];
            final calls = message is Map ? message['tool_calls'] : null;
            // 自动压缩沿用工具表，只接收文字，调用信息永远不进入执行器。
            final advertised = summaryTools.isNotEmpty;
            if (reason != null &&
                    reason != 'stop' &&
                    !(advertised && reason == 'tool_calls') ||
                !advertised &&
                    calls != null &&
                    (calls is! List || calls.isNotEmpty) ||
                message is Map &&
                    (message['function_call'] != null ||
                        message['refusal'] != null)) {
              throw const AiEndpointException(
                '摘要未完整生成，已保留上下文',
                kind: AiErrorKind.interrupted,
              );
            }
          }
          // 少数兼容接口把内容拆成多段 {type: text}。
          final content = switch (data) {
            {'choices': [{'message': {'content': final String c}}, ...]} => c,
            {'choices': [{'message': {'content': final List parts}}, ...]} =>
              parts
                  .whereType<Map>()
                  .where(
                    (p) =>
                        !summarizing ||
                        p['type'] == null ||
                        p['type'] == 'text' ||
                        p['type'] == 'output_text',
                  )
                  .map((p) => p['text'])
                  .whereType<String>()
                  .join(),
            _ => null,
          };
          if (content == null || content.trim().isEmpty) {
            if (modelBusy(data is Map ? data['error'] ?? data : body)) {
              throw const AiEndpointException(
                '模型服务繁忙，请稍后重试',
                statusCode: 200,
                busy: true,
              );
            }
            throw const AiEndpointException('AI 服务没有返回文字，请换张图或改用复制提示词');
          }
          model.accepted(effort);
          if (!summarizing && data is Map) {
            final usage = TokenUsage.parse(data['usage']);
            if (usage != null) {
              if (usage.complete) {
                limits.usage(usage.input!, usage.output!);
              } else if (usage.total != null) {
                limits.totalUsage(usage.total);
              }
            }
          }
          return content;
        }

        final answer = await exchange.send(
          e,
          uri: wire.uri,
          write: write,
          read: read,
          canRetry: () => !wire.trial && limits.active,
        );
        if (answer != null) return answer;
        retry = true;
      }
    });
  } on SocketException {
    throw const AiEndpointException(
      '连不上 AI 服务，请检查网络',
      kind: AiErrorKind.interrupted,
    );
  } on HandshakeException {
    throw const AiEndpointException('AI 服务的 HTTPS 证书无效');
  } on FormatException {
    throw const AiEndpointException('接口地址或响应内容格式不对');
  } on ArgumentError {
    throw const AiEndpointException('请检查接口地址和 API Key 格式');
  } on IOException {
    throw const AiEndpointException(
      '与 AI 服务的连接中断，请稍后重试',
      kind: AiErrorKind.interrupted,
    );
  }
}

/// 让模型报告自身上下文窗口。该值来自模型自报，服务端不提供元数据时只能作为参考。
Future<int?> askAiContextWindow(
  HttpClient client,
  AiEndpoint endpoint, {
  ModelAdapter? adapter,
}) async {
  final response = await askAiEndpoint(
    client,
    endpoint,
    '请报告你当前模型单次请求可接收的最大上下文窗口，单位为 token。'
    '只返回 JSON 对象，格式为 {"context_window_tokens":整数}。'
    '若你无法确定，请返回 {"context_window_tokens":null}。不要猜测。',
    adapter: adapter,
  );
  final match = RegExp(
    r'\{[^{}]*"context_window_tokens"\s*:\s*(\d+)[^{}]*\}',
  ).firstMatch(response);
  final value = int.tryParse(match?.group(1) ?? '');
  return value != null && value >= 1024 && value <= 10000000 ? value : null;
}

String _redact(String message, String key) {
  final safe = (key.isEmpty ? message : message.replaceAll(key, '***'))
      .replaceAll(
        RegExp(r'(?:sk-|Bearer\s+)[^\s"<>]+', caseSensitive: false),
        '***',
      );
  return safe.length > 160 ? '${safe.substring(0, 160)}…' : safe;
}

/// 结构化错误类别，由抛出点明确标注，供中断历史等策略区分。
/// 默认取 [rejected]（fail-closed）：未显式标记为常规中断的异常不回放进后续历史。
enum AiErrorKind {
  /// 常规运行时中断（用户停止、超时、预算或次数耗尽、网络/连接中断、服务端 5xx/429/繁忙、输出达限）。
  /// 已有可见正文时可保留进中断历史并附带中断说明。
  interrupted,

  /// 授权、身份、资料来源或本轮请求已失效。不得进中断历史。
  unauthorized,

  /// 越权操作、被拒提案或违反安全/外发边界。不得进中断历史。
  forbidden,

  /// 接口明确拒绝请求（鉴权失败、参数错误、内容被拒等）。不得进中断历史。
  rejected,
}

class AiEndpointException implements Exception {
  const AiEndpointException(
    this.message, {
    this.statusCode,
    this.modelMissing = false,
    this.busy = false,
    this.kind = AiErrorKind.rejected,
  });
  final int? statusCode;
  final bool modelMissing;
  final bool busy;
  final AiErrorKind kind;
  final String message;
  @override
  String toString() => message;
}

const effortLabels = {
  'low': '轻度',
  'medium': '中',
  'high': '高',
  'xhigh': '极高',
  'max': 'Ultra',
};
const _standardEfforts = ['low', 'medium', 'high'];
const _extendedEfforts = [..._standardEfforts, 'xhigh'];
const _allEfforts = [..._extendedEfforts, 'max'];
const _maxModels = {
  'gpt-5.6',
  'gpt-5.6-sol',
  'gpt-5.6-terra',
  'gpt-5.6-luna',
  'gpt-6-astra',
  'gpt-6-sol',
  'gpt-6-luna',
  'gpt-6.1-sol',
  'gpt-6.1-terra',
  'gpt-6.2-astra',
  'gpt-6.2-sol',
  'gpt-6.3-astra',
};

bool deepSeek(AiEndpoint e) =>
    Uri.tryParse(e.url)?.host == 'api.deepseek.com' ||
    e.model.toLowerCase().contains('deepseek');
String _modelId(AiEndpoint e) => e.model
    .split('/')
    .last
    .trim()
    .toLowerCase()
    .replaceFirst(RegExp(r'-(?:\d{4}-\d{2}-\d{2}|latest)$'), '');

/// 只为已知支持 max 的型号提供 Ultra。兼容接口的服务商前缀和日期快照不影响匹配。
List<String> effortOptions(AiEndpoint e) {
  final id = _modelId(e);
  if (id.isEmpty ||
      RegExp(r'^(gpt-4|gpt-3|embedding|text-embedding)').hasMatch(id) ||
      id.endsWith('-chat') ||
      id == 'deepseek-reasoner' ||
      id.startsWith('deepseek-r1') ||
      id.startsWith('deepseek-v3')) {
    return const [];
  }
  if (_maxModels.contains(id)) return _allEfforts;
  if (RegExp(r'^deepseek-(?:v4(?:\.1)?-)?(?:flash|pro)$').hasMatch(id)) {
    return const ['low', 'high', 'max'];
  }
  if (RegExp(r'^gpt-5\.[245]-pro$').hasMatch(id)) {
    return const ['medium', 'high', 'xhigh'];
  }
  if (RegExp(r'^gpt-5\.[2-5](?:-(?:mini|nano|codex))?$').hasMatch(id) ||
      id == 'gpt-5.1-codex-max') {
    return _extendedEfforts;
  }
  return _standardEfforts;
}

/// 旧版关闭思考的配置从轻度起步，已知的非推理模型仍不传参数。
String? selectedEffort(AiEndpoint e) {
  final choices = effortOptions(e);
  if (choices.isEmpty) return null;
  if (choices.contains(e.effort)) return e.effort;
  // 已存强度超出新模型的范围时，取它能提供的最高档。
  if (e.effort == 'max') return choices.last;
  if (e.effort == 'medium' || e.effort == 'xhigh') return 'high';
  if (e.effort == 'off' ||
      deepSeek(e) ||
      RegExp(r'^(gpt-\d|o[134])').hasMatch(_modelId(e))) {
    return choices.first;
  }
  return null;
}

// 仅在请求被明确拒绝时降级。不因超时、鉴权或限流重发问题。
bool rejectsEffort(int status, String body) =>
    (status == 400 || status == 422) &&
    RegExp(
      r'\b(reasoning(?:[_ ]effort)?|thinking)\b',
      caseSensitive: false,
    ).hasMatch(body) &&
    rejectsParameter(body);

bool rejectsParameter(String body) => RegExp(
  r'unsupported|not (supported|allowed|permitted)|does not support|only supports?|unknown|unrecognized|invalid|unexpected|extra inputs|不支持|无效|不允许',
  caseSensitive: false,
).hasMatch(body.toLowerCase().replaceAll('invalid_request', ''));

Map<String, dynamic> effortFields(AiEndpoint e) {
  final v = selectedEffort(e);
  if (v == null) return {};
  return {
    if (deepSeek(e)) 'thinking': {'type': 'enabled'},
    'reasoning_effort': v,
  };
}
