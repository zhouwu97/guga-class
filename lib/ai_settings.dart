import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoActivityIndicator;
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'ai_endpoint.dart';
import 'error_log.dart';
import 'features/ai/completion.dart';
import 'features/ai/agent_budget.dart';
import 'features/ai/model_picker.dart';
import 'features/ai/model_adapter.dart';
import 'features/ai/web_search.dart';
import 'features/ai/token_usage.dart';
import 'glass_dock.dart';
import 'ios.dart';

/// GitHub 完整版的 AI 接口由用户自己填：地址、模型、API Key 和思考强度
/// 都存在系统钥匙串（iOS Keychain、Android Keystore 加密的存储），不进课表文件、不随备份导出。
/// 只在 [aiBuiltinEnabled] 为真的分支里用到，应用商店版整段编不进去。
const _vault = FlutterSecureStorage(
  aOptions: AndroidOptions(encryptedSharedPreferences: true),
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  ),
);

const aiDefaultUrl = '';
const aiDefaultModel = '';
const aiDefaultContextTokens = 258000;

int _contextTokens(Map<String, dynamic> profile) {
  final saved = profile['limit'];
  // 旧版保存接口时总会写入 32000。新版允许用户明确改回这个数。
  if (saved == null || (saved == 32000 && profile['customLimit'] != true)) {
    return aiDefaultContextTokens;
  }
  return saved as int;
}

String _windowLabel(int tokens) =>
    tokens % 1000 == 0 ? '${tokens ~/ 1000}K' : tokens.toString();

int? parseContextTokens(String text) {
  final value = text.trim();
  final match = RegExp(r'^(\d+)(?:\.(\d{1,3}))?\s*[kK]$').firstMatch(value);
  if (match == null) return int.tryParse(value, radix: 10);
  final fraction = (match[2] ?? '').padRight(3, '0');
  return int.tryParse('${match[1]}$fraction');
}

class AiProfiles {
  final List<Map<String, dynamic>> items;
  AiProfiles(this.items);
  static Future<AiProfiles> load() async {
    final profiles = await _read();
    ErrorLog.instance.hide(profiles.reservedTokens);
    return profiles;
  }

  static Future<AiProfiles> _read() async {
    final values = await _vault.readAll();
    if (values['ai.profiles'] case final raw?) {
      return AiProfiles(List<Map<String, dynamic>>.from(jsonDecode(raw)));
    }
    return AiProfiles([
      if (values['ai.key'] != null)
        {
          'url': values['ai.url'] ?? aiDefaultUrl,
          'model': values['ai.model'] ?? aiDefaultModel,
          'key': values['ai.key'],
          'effort': values['ai.effort'] ?? 'low',
        },
    ]);
  }

  Map<String, dynamic> get active => items.firstOrNull ?? {};
  int get limit => _contextTokens(active);
  TaskLimits get taskLimits {
    final limits = active['taskLimits'];
    return TaskLimits.read(limits is Map ? limits[active['model']] : null);
  }

  static int windowFor(
    int limit,
    int verified, {
    int feedback = 0,
    bool fullPdf = false,
  }) {
    final fallback = fullPdf ? limit : 32000;
    final configured = (verified >= 1024 ? verified : fallback).clamp(
      1024,
      limit,
    );
    return feedback >= 1024 && feedback < configured ? feedback : configured;
  }

  int get feedbackWindow {
    final e = endpoint;
    return e == null ? 0 : adapterFor(e).feedbackWindow;
  }

  int get effectiveWindow =>
      windowFor(limit, taskLimits.window, feedback: feedbackWindow);

  // 仅用户选定整份 PDF 后，可先尝试配置窗口。已核对值和接口反馈仍是硬上限。
  int get fullPdfWindow => windowFor(
    limit,
    taskLimits.window,
    feedback: feedbackWindow,
    fullPdf: true,
  );

  static String windowSummary(int limit, int verified, {int feedback = 0}) {
    final size = windowFor(limit, verified, feedback: feedback);
    final actual = _windowLabel(size);
    final source = verified >= 1024
        ? '任务预算中已核对接口上限 ${_windowLabel(verified)}'
        : '接口容量未核实，普通对话按 $actual 使用';
    final accepted = size < windowFor(limit, verified)
        ? '接口反馈 $actual，缩窗重试成功后沿用该上限。在任务预算中重新填写并保存已核对容量可清除反馈'
        : source;
    final pdf = windowFor(limit, verified, feedback: feedback, fullPdf: true);
    final extra = pdf > size
        ? '\n选用整份 PDF 时优先尝试 ${_windowLabel(pdf)}，装不下时按预算分批。'
        : '';
    return '配置上限 ${_windowLabel(limit)} · 当前实际生效窗口 $actual\n$accepted$extra';
  }

  ModelAdapter adapterFor(AiEndpoint e, {void Function(String)? activity}) {
    final id = ModelAdapter.identity(e);
    for (final item in items) {
      final records = item['observations'];
      if (records is Map && records[id] is Map) {
        return ModelAdapter(e, saved: records[id], activity: activity);
      }
    }
    return ModelAdapter(e, activity: activity);
  }

  bool _cache(AiEndpoint e, ModelAdapter adapter, {bool rechecked = false}) {
    if (adapter.id != ModelAdapter.identity(e)) return false;
    final record = adapter.snapshot;
    var changed = false;
    for (final item in items) {
      if (item['url'] is! String ||
          chatCompletionsUri(item['url']) != chatCompletionsUri(e.url)) {
        continue;
      }
      final old = item['observations'];
      final records = <String, dynamic>{
        if (old is Map<String, dynamic>) ...old,
      };
      // 手动核对划定新的起点。核对前发出的请求不能把已经清除的反馈写回来。
      final saved = records.remove(adapter.id);
      final revision = saved is Map ? saved['windowRevision'] ?? 0 : 0;
      if (!rechecked && revision != adapter.windowRevision) continue;
      // 同一版本内，迟到的大窗口或无关观测也不能放大已确认的容量。
      final previous = rechecked ? 0 : ModelAdapter.savedFeedback(saved);
      records[adapter.id] =
          previous > 0 &&
              (adapter.feedbackWindow == 0 || previous < adapter.feedbackWindow)
          ? {...record, 'feedbackWindow': previous}
          : record;
      while (records.length > 32) {
        records.remove(records.keys.first);
      }
      item['observations'] = records;
      changed = true;
    }
    return changed;
  }

  /// 只合并画像，不把迟到的设置快照写回已删除或更换的接口。
  Future<void> remember(AiEndpoint e, ModelAdapter adapter) {
    if (!adapter.shouldRemember || !_cache(e, adapter)) return Future.value();
    return _enqueue(() async {
      final current = await AiProfiles.load();
      if (current._cache(e, adapter)) {
        await current._save(jsonEncode(current.items));
      }
    }).catchError((Object _) {
      // 本地统计不可用不影响已交付的回答。
    });
  }

  Set<String> get reservedTokens => {
    for (final p in items)
      for (final key in ['key', 'tavily_key'])
        if (p[key] case final String s when s.isNotEmpty) s,
  };

  WebSearchMode get webMode => WebSearchMode.parse(active['web_mode']);
  String get tavilyKey => (active['tavily_key'] as String? ?? '').trim();
  // 旧配置可能留有密钥。只有明确选择后才改用单独的接收方。
  bool get useTavily => active['search_provider'] == 'tavily';

  /// 独立接收方只告知一次，切换模型或对话不会重置。兼容旧的持续授权。
  Future<bool> informTavily(
    Future<bool> Function() notify,
    bool Function() active,
  ) async {
    const recipient = 'tavily:https://api.tavily.com/search';
    const key = 'ai.searchNotice.tavily';
    if (!active()) return false;
    if (await _vault.read(key: key) == recipient) return active();
    if (!active()) return false;
    if (!items.any((p) => p['search_grant'] == recipient) && !await notify()) {
      return false;
    }
    if (!active()) return false;
    await _vault.write(key: key, value: recipient);
    return active();
  }

  SearchProvider searchProvider(
    HttpClient client, {
    bool allowTavily = false,
    bool includeImages = true,
    void Function({required bool responses})? beforeSearch,
    void Function(String)? onSummary,
    void Function(int input, int output)? onSearchUsage,
    void Function(TokenUsage?)? onSearchReport,
    int? maxSearchOutputTokens,
    void Function(String?)? onSearchEffort,
  }) => !useTavily && (!allowTavily || tavilyKey.isEmpty)
      ? ResponsesWebSearchProvider(
          client,
          endpoint!,
          onSummary: onSummary,
          onUsage: onSearchUsage,
          onReport: onSearchReport,
          maxOutputTokens: maxSearchOutputTokens,
          onEffort: onSearchEffort,
          beforeSend: () => beforeSearch?.call(responses: true),
        )
      : TavilySearchProvider(
          client,
          items.any((item) => item['key'] == tavilyKey) ? '' : tavilyKey,
          includeImages: includeImages,
          beforeSend: () => beforeSearch?.call(responses: false),
        );
  AiEndpoint? get endpoint {
    if (active['url'] is! String ||
        active['model'] is! String ||
        active['key'] is! String) {
      return null;
    }
    final AiEndpoint e = (
      url: active['url'],
      model: active['model'],
      key: active['key'],
      effort: active['effort'] == 'auto' ? 'low' : active['effort'] ?? 'low',
    );
    final uri = Uri.tryParse(e.url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        e.model.trim().isEmpty ||
        e.key.trim().isEmpty) {
      return null;
    }
    return (url: e.url, model: e.model, key: e.key, effort: selectedEffort(e));
  }

  static Future<void>? _pending;
  static Future<void> _enqueue(Future<void> Function() action) {
    final write = (_pending ?? Future<void>.value()).then((_) => action());
    final tail = write.catchError((Object _) {});
    _pending = tail;
    tail.then((_) {
      if (identical(_pending, tail)) _pending = null;
    });
    return write;
  }

  Future<void> persist({bool recheckedWindow = false}) {
    final e = endpoint;
    if (e != null &&
        (taskLimits.window > 0 || active['observations'] != null)) {
      final adapter = adapterFor(e);
      final verified = taskLimits.window;
      final rechecked =
          verified >= 1024 &&
          verified <= 10000000 &&
          (recheckedWindow || verified != adapter.verifiedWindow);
      adapter.verifyWindow(verified, rechecked: rechecked);
      _cache(e, adapter, rechecked: rechecked);
    }
    final snapshot = jsonEncode(items);

    // 快速拖动多次也要按松手次序保存，错误由相应的调用方处理。
    return _enqueue(() => _save(snapshot));
  }

  Future<void> _save(String snapshot) async {
    await _vault.write(key: 'ai.profiles', value: snapshot);
    for (final k in ['ai.url', 'ai.model', 'ai.key', 'ai.effort']) {
      await _vault.delete(key: k);
    }
  }
}

Future<bool> showTavilyNotice(BuildContext context) async =>
    await showIosActions(
      context,
      title: '使用 Tavily 检索',
      message:
          '公开关键词将自动发送至 api.tavily.com，结果会交给当前对话模型，可能另行计费。可在 AI 设置中切回模型接口或禁止联网。',
      actions: const ['知道了'],
    ) ==
    '知道了';

/// 模型列表底部弹层：顶部搜索，点一项即选中返回；数量多时也好找。
class _ModelSheet extends StatefulWidget {
  const _ModelSheet({required this.models, required this.selected});
  final List<String> models;
  final String selected;

  @override
  State<_ModelSheet> createState() => _ModelSheetState();
}

class _ModelSheetState extends State<_ModelSheet> {
  String query = '';

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final shown = [
      for (final m in widget.models)
        if (m.toLowerCase().contains(query.trim().toLowerCase())) m,
    ];
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.7,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(
                children: [
                  const Text(
                    '选择模型',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '共 ${widget.models.length} 个',
                    style: TextStyle(fontSize: 13, color: ios.secondary),
                  ),
                ],
              ),
            ),
            if (widget.models.length > 8)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (v) => setState(() => query = v),
                  decoration: InputDecoration(
                    hintText: '搜索模型',
                    prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    isDense: true,
                    filled: true,
                    fillColor: ios.cell,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
            Expanded(
              child: shown.isEmpty
                  ? Center(
                      child: Text(
                        '没有匹配的模型',
                        style: TextStyle(color: ios.secondary),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      itemCount: shown.length,
                      itemBuilder: (_, i) {
                        final m = shown[i];
                        final on = m == widget.selected;
                        return ClipRRect(
                          borderRadius: BorderRadius.vertical(
                            top: Radius.circular(i == 0 ? iosCellRadius : 0),
                            bottom: Radius.circular(
                              i == shown.length - 1 ? iosCellRadius : 0,
                            ),
                          ),
                          child: ColoredBox(
                            color: ios.cell,
                            child: IosRow(
                              title: m,
                              chevron: false,
                              trailing: on
                                  ? Icon(
                                      Icons.check_rounded,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.primary,
                                    )
                                  : null,
                              onTap: () => Navigator.pop(context, m),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 「AI 接口」设置页；返回后调用方用 [AiProfiles.load] 重新读取。
class AiSettingsPage extends StatefulWidget {
  const AiSettingsPage({super.key});

  @override
  State<AiSettingsPage> createState() => _AiSettingsPageState();
}

class _AiSettingsPageState extends State<AiSettingsPage> {
  final url = TextEditingController(text: aiDefaultUrl);
  final model = TextEditingController(text: aiDefaultModel);
  final key = TextEditingController();
  final tavily = TextEditingController();
  bool useTavily = false;
  WebSearchMode webMode = WebSearchMode.auto;
  final label = TextEditingController(), window = TextEditingController();
  String effort = 'low';
  bool hidden = true, fetching = false, detectingWindow = false;

  // 连接测试独占客户端，超时或更换配置时不会中断模型列表等其他请求。
  HttpClient? _testClient;
  bool get testing => _testClient != null;
  String? tested;
  bool testedOk = false;
  HttpClient? http;
  AiProfiles? profiles;
  int selected = -1;
  bool advanced = false, saving = false, loadFailed = false;
  bool get working => saving || fetching || detectingWindow;
  late String _original;
  String get _snapshot => jsonEncode([
    label.text,
    url.text,
    key.text,
    model.text,
    window.text,
    effort,
    webMode.name,
    tavily.text,
    useTavily,
  ]);
  List<String> models = [];
  void select(int index) {
    selected = index;
    final Map<String, dynamic> m = index < 0 ? {} : profiles!.items[index];
    label.text = m['name'] ?? '';
    url.text = m['url'] ?? aiDefaultUrl;
    model.text = m['model'] ?? aiDefaultModel;
    key.text = m['key'] ?? '';
    tavily.text = m['tavily_key'] ?? '';
    useTavily = m['search_provider'] == 'tavily';
    webMode = WebSearchMode.parse(m['web_mode']);
    window.text = _windowLabel(_contextTokens(m));
    effort = m['effort'] == 'auto' ? 'low' : m['effort'] ?? 'low';
    models = List<String>.from(m['models'] ?? []);
    hidden = true;
    advanced = false;
    _resetTest();
    _original = _snapshot;
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final v = await AiProfiles.load();
      if (mounted) {
        setState(() {
          profiles = v;
          select(v.items.isEmpty ? -1 : 0);
        });
      }
    } catch (_) {
      if (mounted) setState(() => loadFailed = true);
    }
  }

  @override
  void dispose() {
    _resetTest();
    http?.close(force: true);
    label.dispose();
    window.dispose();
    url.dispose();
    model.dispose();
    key.dispose();
    tavily.dispose();
    super.dispose();
  }

  AiEndpoint get current => (
    url: url.text.trim().isEmpty ? aiDefaultUrl : url.text.trim(),
    model: model.text.trim().isEmpty ? aiDefaultModel : model.text.trim(),
    key: key.text.trim(),
    effort: effort,
  );

  String get _windowSummary {
    final limit = parseContextTokens(window.text);
    if (limit == null || limit < 1024 || limit > 10000000) {
      return '配置上限请输入 1024 至 10000000';
    }
    final item = selected < 0 ? null : profiles!.items[selected];
    final limits = item?['taskLimits'];
    final verified = limits is Map && item?['url'] == current.url
        ? TaskLimits.read(limits[current.model]).window
        : 0;
    final feedback = problem == null
        ? profiles!.adapterFor(current).feedbackWindow
        : 0;
    return AiProfiles.windowSummary(limit, verified, feedback: feedback);
  }

  /// 地址要是 https，免得 API Key 明文过网。
  String? get problem =>
      connectionProblem ?? (current.model.isEmpty ? '请填写或选择模型' : null);

  String? get connectionProblem {
    final uri = Uri.tryParse(current.url);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      return '接口地址要以 https:// 开头';
    }
    if (uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment) {
      return '请使用不含凭证和查询参数的接口地址';
    }
    if (current.key.isEmpty) return '请填入 API Key';
    return null;
  }

  Future<void> save() async {
    if (problem case final p?) return showDockToast(context, p);
    final e = current;
    final limit = parseContextTokens(window.text);
    if (useTavily &&
        (!tavily.text.trim().startsWith('tvly-') ||
            tavily.text.trim() == e.key ||
            RegExp(r'\s').hasMatch(tavily.text.trim()))) {
      setState(() => advanced = true);
      return showDockToast(context, '请填写独立的 Tavily 搜索密钥，或切换到模型接口');
    }
    if (limit == null || limit < 1024 || limit > 10000000) {
      setState(() => advanced = true);
      return showDockToast(context, '请输入 1024 至 10000000 个 Token，例如 258K');
    }
    final next = AiProfiles([...profiles!.items]);
    if (selected >= 0) next.items.removeAt(selected);
    next.items.insert(0, {
      'url': e.url,
      'key': e.key,
      if (selected >= 0 &&
          profiles!.items[selected]['url'] == e.url &&
          profiles!.items[selected]['observations'] is Map)
        'observations': profiles!.items[selected]['observations'],
      if (selected >= 0 &&
          profiles!.items[selected]['url'] == e.url &&
          profiles!.items[selected]['taskLimits'] is Map)
        'taskLimits': profiles!.items[selected]['taskLimits'],
      'name': label.text.trim().isEmpty
          ? Uri.parse(e.url).host
          : label.text.trim(),
      'model': e.model,
      'models': models,
      'effort': selectedEffort(e),
      'web_mode': webMode.name,
      if (useTavily) 'search_provider': 'tavily',
      if (tavily.text.trim().isNotEmpty) 'tavily_key': tavily.text.trim(),
      'limit': limit,
      if (limit == 32000) 'customLimit': true,
    });
    if (await commit(next) && mounted) Navigator.pop(context);
  }

  Future<bool> commit(AiProfiles next) async {
    if (working) return false;
    setState(() => saving = true);
    try {
      await next.persist();
      if (mounted) {
        setState(() {
          profiles = next;
          select(next.items.isEmpty ? -1 : 0);
        });
      }
      return true;
    } catch (_) {
      if (mounted) showDockToast(context, '无法保存到系统钥匙串，请重试');
      return false;
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> clear() async {
    if (selected < 0 || working) return;
    final action = await showIosActions(
      context,
      title: '删除此接口？',
      message: '将从这台设备移除接口和 API Key，已有对话会保留。',
      actions: ['删除接口'],
      destructive: {'删除接口'},
    );
    if (action == null || !mounted) return;
    final next = AiProfiles([...profiles!.items]..removeAt(selected));
    if (await commit(next) && mounted) showDockToast(context, '已移除接口');
  }

  Future<void> switchTo(int index) async {
    if (working || selected == index) return;
    FocusScope.of(context).unfocus();
    if (_snapshot != _original) {
      final discard = await showIosActions(
        context,
        title: '放弃未保存的修改？',
        actions: ['放弃修改'],
        destructive: {'放弃修改'},
      );
      if (discard == null || !mounted) return;
    }
    setState(() => select(index));
  }

  String nameOf(int index) {
    if (index < 0) return '新接口';
    final item = profiles!.items[index];
    final value = (item['name'] as String?)?.trim() ?? '';
    return value.isNotEmpty
        ? value
        : Uri.tryParse(item['url'] ?? '')?.host ?? '接口 ${index + 1}';
  }

  Future<void> chooseProvider() async {
    final names = [
      for (final i in profiles!.items.asMap().keys) '${i + 1}. ${nameOf(i)}',
    ];
    final v = await showIosActions(
      context,
      title: '选择接口',
      actions: names,
      selected: selected < 0 ? null : names[selected],
    );
    if (mounted && v != null) await switchTo(names.indexOf(v));
  }

  void _resetTest() {
    _testClient?.close(force: true);
    _testClient = null;
    tested = null;
  }

  /// 用输入框里当前的值（不必先保存）发一句很短的话。
  Future<void> test() async {
    if (working || testing) return;
    FocusScope.of(context).unfocus();
    if (problem case final p?) return showDockToast(context, p);
    final client = HttpClient();
    setState(() => _testClient = client);
    final endpoint = current;
    final adapter = profiles!.adapterFor(endpoint);
    String? result, error;
    try {
      final timing = await testAiConnection(client, endpoint, adapter: adapter);
      final ms = timing.firstText.inMilliseconds;
      final seconds = (ms / 1000).toStringAsFixed(1);
      result = timing.streamed ? '流式 · 首字 $seconds 秒' : '整段 · $seconds 秒';
    } on AiEndpointException catch (e) {
      error = e.message;
    } finally {
      if (mounted && identical(_testClient, client)) {
        unawaited(profiles!.remember(endpoint, adapter));
        client.close(force: true);
        setState(() {
          _testClient = null;
          tested = result ?? '连接失败';
          testedOk = result != null;
        });
        if (error != null) showDockToast(context, error);
      }
    }
  }

  /// 用当前地址和 API Key 拉模型列表，弹出可搜索的列表让用户点选。
  Future<void> pickModel() async {
    FocusScope.of(context).unfocus();
    if (connectionProblem case final p?) return showDockToast(context, p);
    setState(() => fetching = true);
    try {
      final models = await listAiModels(
        http ??= HttpClient()..connectionTimeout = const Duration(seconds: 15),
        current.url,
        current.key,
      );
      if (!mounted) return;
      if (!models.any(isChatModel)) {
        showDockToast(context, '未找到对话模型，请手动填写');
        return;
      }
      setState(() {
        this.models = models;
        fetching = false;
      });
      final picked = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        sheetAnimationStyle: iosSheetAnimation,
        backgroundColor: IosColors.of(context).page,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        builder: (_) => _ModelSheet(
          models: models.where(isChatModel).toList(),
          selected: model.text.trim(),
        ),
      );
      if (picked != null && mounted) {
        setState(() {
          model.text = picked;
          _resetTest();
          effort = selectedEffort(current) ?? 'low';
        });
      }
    } on AiEndpointException catch (e) {
      if (mounted) showDockToast(context, e.message);
    } finally {
      if (mounted && fetching) setState(() => fetching = false);
    }
  }

  /// 通过当前模型自报窗口长度，结果仍需由用户核对。
  Future<void> detectContextWindow() async {
    FocusScope.of(context).unfocus();
    if (problem case final p?) return showDockToast(context, p);
    setState(() => detectingWindow = true);
    final endpoint = current;
    final adapter = profiles!.adapterFor(endpoint);
    try {
      final detected = await askAiContextWindow(
        http ??= HttpClient()..connectionTimeout = const Duration(seconds: 15),
        endpoint,
        adapter: adapter,
      );
      if (!mounted) return;
      if (detected == null) {
        showDockToast(context, '模型无法可靠报告上下文长度，请手动填写');
      } else {
        setState(() => window.text = _windowLabel(detected));
        showDockToast(context, '模型报告 $detected Token，请核对后保存');
      }
    } on AiEndpointException catch (e) {
      if (mounted) showDockToast(context, e.message);
    } finally {
      http?.close(force: true);
      http = null;
      await profiles!.remember(endpoint, adapter);
      if (mounted) setState(() => detectingWindow = false);
    }
  }

  Widget field(
    TextEditingController t,
    String label, {
    required String hint,
    bool secret = false,
    TextInputType? type,
    Widget? suffix,
  }) {
    final ios = IosColors.of(context);
    return Padding(
      padding: EdgeInsets.only(left: 16, right: suffix == null ? 16 : 4),
      child: Row(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width * .29,
            ),
            child: Text(label, style: const TextStyle(fontSize: 16.5)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: t,
              readOnly: working,
              textInputAction: TextInputAction.done,
              onTapOutside: (_) => FocusScope.of(context).unfocus(),
              onChanged: (v) {
                if (t == url) {
                  if (selected >= 0 &&
                      Uri.tryParse(v)?.authority !=
                          Uri.tryParse(
                            profiles!.items[selected]['url'],
                          )?.authority) {
                    key.clear();
                  }
                  models = [];
                }
                if (t == key) models = [];
                if (t == model && !effortOptions(current).contains(effort)) {
                  effort = 'low';
                }
                if (t == url || t == model || t == key) setState(_resetTest);
                if (t == window) setState(() {});
              },
              obscureText: secret && (t == tavily || hidden),
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: type,
              textAlign: TextAlign.end,
              style: TextStyle(
                fontSize: 15.5,
                color: Theme.of(context).colorScheme.onSurface,
              ),
              decoration: InputDecoration(
                hintText: hint,
                hintStyle: TextStyle(color: ios.chevron),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 16),
              ),
            ),
          ),
          ?suffix,
        ],
      ),
    );
  }

  Future<void> pickEffort() async {
    final v = await showEffortPicker(context, current);
    if (v != null && mounted) {
      setState(() {
        effort = v;
        _resetTest();
      });
    }
  }

  Future<void> pickWebMode() async {
    final choice = await showIosActions(
      context,
      title: '联网搜索',
      message: '默认按需搜索并读取公开网页，网站可见网络地址。本轮可说“不要联网”。停止后不再发出新请求，已经发送的请求可能计费。',
      actions: [for (final mode in WebSearchMode.values) mode.label],
      selected: webMode.label,
      subtitles: {
        for (final mode in WebSearchMode.values)
          mode.label: switch (mode) {
            WebSearchMode.auto => '按需检索公开关键词，不发送课表、记忆或附件',
            WebSearchMode.required => '每次先查证公开资料再回答，说不要联网时照你说的做',
            WebSearchMode.off => '关闭本接口的网页搜索与读取，仍可正常对话',
          },
      },
    );
    if (mounted && choice != null) {
      setState(() {
        webMode = WebSearchMode.values.firstWhere((m) => m.label == choice);
      });
    }
  }

  Future<void> pickSearchProvider() async {
    const choices = ['模型接口', 'Tavily'];
    final choice = await showIosActions(
      context,
      title: '检索服务',
      message: '只向选定服务发送合规公开关键词。搜索结果交给当前对话模型，可能另行计费。',
      actions: choices,
      selected: choices[useTavily ? 1 : 0],
      subtitles: const {
        '模型接口': '需要兼容 Responses 网页搜索',
        'Tavily': '使用独立密钥请求 api.tavily.com',
      },
    );
    if (!mounted || choice == null || (choice == 'Tavily') == useTavily) return;
    if (choice == 'Tavily' &&
        !await profiles!.informTavily(
          () => showTavilyNotice(context),
          () => mounted,
        )) {
      return;
    }
    if (!mounted) return;
    setState(() {
      useTavily = choice == 'Tavily';
    });
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    final colors = Theme.of(context).colorScheme;
    final accent = colors.primary;
    final all = profiles?.items ?? const [];
    const spinner = CupertinoActivityIndicator();
    return Scaffold(
      backgroundColor: ios.page,
      appBar: IosSettingsBar(
        'AI 接口',
        busy: saving,
        actions: [
          if (saving)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 22),
              child: spinner,
            )
          else
            IosTextButton(
              '保存',
              bold: true,
              onPressed: working || profiles == null ? null : save,
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: profiles == null
            ? Center(
                child: loadFailed
                    ? TextButton(
                        onPressed: load,
                        child: const Text('无法读取系统钥匙串，点此重试'),
                      )
                    : const CupertinoActivityIndicator(),
              )
            : ListView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.only(bottom: 32),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(36, 2, 18, 4),
                    child: Row(
                      children: [
                        if (all.length > 1 || (selected < 0 && all.isNotEmpty))
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton(
                                style: TextButton.styleFrom(
                                  padding: EdgeInsets.zero,
                                ),
                                onPressed: working ? null : chooseProvider,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Flexible(
                                      child: Text(
                                        nameOf(selected),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    const Icon(
                                      Icons.expand_more_rounded,
                                      size: 18,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          )
                        else
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.only(
                                top: 12,
                                bottom: 8,
                              ),
                              child: Text(
                                '连接',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: ios.secondary,
                                ),
                              ),
                            ),
                          ),
                        if (selected >= 0)
                          TextButton.icon(
                            onPressed: working ? null : () => switchTo(-1),
                            icon: const Icon(Icons.add_rounded, size: 18),
                            label: const Text('添加接口'),
                          ),
                      ],
                    ),
                  ),
                  IosGroup(
                    children: [
                      field(label, '名称', hint: '可选'),
                      field(
                        url,
                        '地址',
                        hint: 'https://…/v1',
                        type: TextInputType.url,
                      ),
                      field(
                        key,
                        'API Key',
                        hint: '输入密钥',
                        secret: true,
                        suffix: IconButton(
                          tooltip: hidden ? '显示密钥' : '隐藏密钥',
                          onPressed: () => setState(() => hidden = !hidden),
                          icon: Icon(
                            hidden
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                            color: ios.secondary,
                            size: 20,
                          ),
                        ),
                      ),
                    ],
                  ),
                  IosGroup(
                    header: '模型',
                    children: [
                      field(
                        model,
                        '默认模型',
                        hint: '填写或选取',
                        suffix: IconButton(
                          tooltip: '获取模型列表',
                          onPressed: working ? null : pickModel,
                          icon: fetching
                              ? spinner
                              : Icon(
                                  Icons.unfold_more_rounded,
                                  color: accent,
                                  size: 22,
                                ),
                        ),
                      ),
                      if (effortOptions(current).isNotEmpty)
                        IosRow(
                          title: '默认思考强度',
                          value: effortLabels[selectedEffort(current)],
                          onTap: working ? null : pickEffort,
                        ),
                      IosRow(
                        title: '测试连接',
                        titleColor: accent,
                        chevron: false,
                        onTap: working || testing ? null : test,
                        trailing: testing
                            ? spinner
                            : tested == null
                            ? null
                            : Flexible(
                                child: Text(
                                  tested!,
                                  textAlign: TextAlign.end,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: testedOk
                                        ? ios.secondary
                                        : colors.error,
                                  ),
                                ),
                              ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  IosGroup(
                    footer: '密钥仅存于本机钥匙串。对话、附件、摘要和按需查询的课表内容会发送至所选接口。',
                    children: [
                      IosRow(
                        title: '高级设置',
                        onTap: () => setState(() => advanced = !advanced),
                        trailing: Icon(
                          advanced
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded,
                          color: ios.secondary,
                          size: 22,
                        ),
                      ),
                      if (advanced) ...[
                        field(
                          window,
                          '上下文窗口',
                          hint: _windowLabel(aiDefaultContextTokens),
                          suffix: Padding(
                            padding: const EdgeInsets.only(left: 5, right: 12),
                            child: Text(
                              'Tokens',
                              style: TextStyle(
                                color: IosColors.of(context).secondary,
                              ),
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
                          child: Text(
                            _windowSummary,
                            style: TextStyle(
                              color: ios.secondary,
                              fontSize: 13,
                              height: 1.45,
                            ),
                          ),
                        ),
                        IosRow(
                          title: '询问模型窗口大小',
                          titleColor: accent,
                          subtitle: '额外请求一次，结果需核对',
                          chevron: false,
                          trailing: detectingWindow ? spinner : null,
                          onTap: working ? null : detectContextWindow,
                        ),
                        IosRow(
                          title: '联网搜索',
                          value: webMode.label,
                          onTap: working ? null : pickWebMode,
                        ),
                        if (webMode != WebSearchMode.off) ...[
                          IosRow(
                            title: '检索服务',
                            value: useTavily ? 'Tavily' : '模型接口',
                            onTap: working ? null : pickSearchProvider,
                          ),
                          if (useTavily)
                            field(tavily, '搜索密钥', hint: 'tvly-…', secret: true),
                        ],
                      ],
                    ],
                  ),
                  if (selected >= 0 && advanced) ...[
                    const SizedBox(height: 18),
                    IosGroup(
                      children: [
                        IosRow(
                          title: '删除此接口',
                          titleColor: colors.error,
                          chevron: false,
                          onTap: working ? null : clear,
                        ),
                      ],
                    ),
                  ],
                ],
              ),
      ),
    );
  }
}
