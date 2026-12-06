import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'ai_endpoint.dart';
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

const aiDefaultUrl = 'https://gugaapi.online/v1';
const aiDefaultModel = 'gpt-6.1-terra';

/// 读出用户填的接口；没填 API Key 时返回 null。
Future<AiEndpoint?> loadAiEndpoint() async {
  final key = (await _vault.read(key: 'ai.key'))?.trim() ?? '';
  if (key.isEmpty) return null;
  return (
    url: (await _vault.read(key: 'ai.url')) ?? aiDefaultUrl,
    model: (await _vault.read(key: 'ai.model')) ?? aiDefaultModel,
    key: key,
    effort: await _vault.read(key: 'ai.effort') == 'off' ? null : 'low',
  );
}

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
                        return Material(
                          color: ios.cell,
                          borderRadius: BorderRadius.vertical(
                            top: Radius.circular(i == 0 ? 14 : 0),
                            bottom: Radius.circular(
                              i == shown.length - 1 ? 14 : 0,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: ListTile(
                            dense: true,
                            title: Text(
                              m,
                              style: TextStyle(
                                fontSize: 15.5,
                                fontWeight: on
                                    ? FontWeight.w700
                                    : FontWeight.w400,
                              ),
                            ),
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

/// 「AI 接口」设置页；返回后调用方用 [loadAiEndpoint] 重新读取。
class AiSettingsPage extends StatefulWidget {
  const AiSettingsPage({super.key});

  @override
  State<AiSettingsPage> createState() => _AiSettingsPageState();
}

class _AiSettingsPageState extends State<AiSettingsPage> {
  final url = TextEditingController(text: aiDefaultUrl);
  final model = TextEditingController(text: aiDefaultModel);
  final key = TextEditingController();
  bool lowEffort = true, hidden = true, testing = false, fetching = false;
  HttpClient? http;

  @override
  void initState() {
    super.initState();
    () async {
      final values = await _vault.readAll();
      if (!mounted) return;
      setState(() {
        url.text = values['ai.url'] ?? aiDefaultUrl;
        model.text = values['ai.model'] ?? aiDefaultModel;
        key.text = values['ai.key'] ?? '';
        lowEffort = values['ai.effort'] != 'off';
      });
    }();
  }

  @override
  void dispose() {
    http?.close(force: true);
    url.dispose();
    model.dispose();
    key.dispose();
    super.dispose();
  }

  AiEndpoint get current => (
    url: url.text.trim().isEmpty ? aiDefaultUrl : url.text.trim(),
    model: model.text.trim().isEmpty ? aiDefaultModel : model.text.trim(),
    key: key.text.trim(),
    effort: lowEffort ? 'low' : null,
  );

  /// 地址要是 https，免得 API Key 明文过网。
  String? get problem {
    final uri = Uri.tryParse(current.url);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      return '接口地址要以 https:// 开头';
    }
    if (current.key.isEmpty) return '请填入 API Key';
    return null;
  }

  Future<void> save() async {
    if (problem case final p?) return showDockToast(context, p);
    final e = current;
    await _vault.write(key: 'ai.url', value: e.url);
    await _vault.write(key: 'ai.model', value: e.model);
    await _vault.write(key: 'ai.key', value: e.key);
    await _vault.write(key: 'ai.effort', value: lowEffort ? 'low' : 'off');
    if (mounted) Navigator.pop(context);
  }

  Future<void> clear() async {
    for (final k in ['ai.url', 'ai.model', 'ai.key', 'ai.effort']) {
      await _vault.delete(key: k);
    }
    if (!mounted) return;
    setState(() {
      url.text = aiDefaultUrl;
      model.text = aiDefaultModel;
      key.clear();
      lowEffort = true;
    });
    showDockToast(context, '已清除 AI 接口');
  }

  /// 用输入框里当前的值（不必先保存）发一句很短的话。
  Future<void> test() async {
    FocusScope.of(context).unfocus();
    if (problem case final p?) return showDockToast(context, p);
    setState(() => testing = true);
    try {
      final reply = await askAiEndpoint(
        http ??= HttpClient()..connectionTimeout = const Duration(seconds: 15),
        current,
        '只回复两个字：收到',
      );
      if (!mounted) return;
      final short = reply.trim().replaceAll('\n', ' ');
      showDockToast(
        context,
        '连接正常：${short.length > 20 ? '${short.substring(0, 20)}…' : short}',
      );
    } on AiEndpointException catch (e) {
      if (mounted) showDockToast(context, e.message);
    } finally {
      if (mounted) setState(() => testing = false);
    }
  }

  /// 用当前地址和 API Key 拉模型列表，弹出可搜索的列表让用户点选。
  Future<void> pickModel() async {
    FocusScope.of(context).unfocus();
    if (problem case final p?) return showDockToast(context, p);
    setState(() => fetching = true);
    try {
      final models = await listAiModels(
        http ??= HttpClient()..connectionTimeout = const Duration(seconds: 15),
        current.url,
        current.key,
      );
      if (!mounted) return;
      setState(() => fetching = false);
      final picked = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        backgroundColor: IosColors.of(context).page,
        builder: (_) =>
            _ModelSheet(models: models, selected: model.text.trim()),
      );
      if (picked != null && mounted) setState(() => model.text = picked);
    } on AiEndpointException catch (e) {
      if (mounted) showDockToast(context, e.message);
    } finally {
      if (mounted && fetching) setState(() => fetching = false);
    }
  }

  Widget field(
    TextEditingController t,
    String label, {
    bool secret = false,
    TextInputType? type,
    Widget? suffix,
  }) {
    final ios = IosColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 16, right: 4),
      child: Row(
        children: [
          SizedBox(
            width: 72,
            child: Text(label, style: const TextStyle(fontSize: 16.5)),
          ),
          Expanded(
            child: TextField(
              controller: t,
              obscureText: secret && hidden,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: type,
              style: const TextStyle(fontSize: 16.5),
              decoration: InputDecoration(
                hintText: label,
                hintStyle: TextStyle(color: ios.chevron),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 14),
              ),
            ),
          ),
          ?suffix,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ios = IosColors.of(context);
    return Scaffold(
      backgroundColor: ios.page,
      appBar: AppBar(
        title: const Text('AI 接口'),
        backgroundColor: ios.page,
        scrolledUnderElevation: 0,
        actions: [IosTextButton('保存', bold: true, onPressed: save)],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 16),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          IosGroup(
            footer:
                '支持兼容 OpenAI 格式、能识图的服务。API Key 只存在这台设备的系统钥匙串里，'
                '识别时图片和补充说明从手机直接发给上面的地址。',
            children: [
              field(url, '地址', type: TextInputType.url),
              field(
                model,
                '模型',
                suffix: Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: fetching
                      ? const Padding(
                          padding: EdgeInsets.all(12),
                          child: SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      : TextButton.icon(
                          onPressed: pickModel,
                          icon: const Icon(Icons.list_rounded, size: 18),
                          label: const Text('选择'),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                          ),
                        ),
                ),
              ),
              field(
                key,
                'API Key',
                secret: true,
                suffix: IconButton(
                  tooltip: hidden ? '显示' : '隐藏',
                  icon: Icon(
                    hidden
                        ? Icons.visibility_rounded
                        : Icons.visibility_off_rounded,
                    size: 20,
                    color: ios.secondary,
                  ),
                  onPressed: () => setState(() => hidden = !hidden),
                ),
              ),
            ],
          ),
          IosGroup(
            footer: '推理模型少想一会儿，识别更快；模型不支持这个参数报错时关掉。',
            children: [
              IosRow(
                icon: Icons.bolt_rounded,
                tint: const Color(0xFFFF9500),
                title: '低思考',
                trailing: IosSwitch(
                  value: lowEffort,
                  onChanged: (v) => setState(() => lowEffort = v),
                ),
              ),
            ],
          ),
          IosGroup(
            children: [
              IosRow(
                icon: Icons.wifi_tethering_rounded,
                tint: const Color(0xFF34C759),
                title: testing ? '测试中…' : '测试连接',
                enabled: !testing,
                onTap: test,
              ),
              IosRow(
                icon: Icons.delete_outline_rounded,
                tint: const Color(0xFFFF3B30),
                title: '清除 AI 接口',
                titleColor: const Color(0xFFFF3B30),
                onTap: clear,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
