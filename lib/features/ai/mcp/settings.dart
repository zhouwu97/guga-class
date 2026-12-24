import 'dart:async';
import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../../ui.dart';
import '../agent_budget.dart';
import 'catalog.dart';
import 'mcp.dart' show McpRequest;
import 'protocol.dart';
import 'schema.dart';

Future<bool> askMcp(BuildContext context, McpRequest request) async {
  if (!context.mounted || !request.budget.active) return false;
  final navigator = Navigator.of(context), theme = Theme.of(context);
  final route = CupertinoDialogRoute<bool>(
    context: context,
    builder: (context) => IosTheme(
      data: theme,
      child: CupertinoAlertDialog(
        title: Text(request.readOnly ? '允许本次远程调用？' : '确认可能产生变更的操作'),
        content: _DialogBody([
          Text('接收方\n${request.endpoint}\n\n工具\n${request.name}'),
          const SizedBox(height: 12),
          Text(request.authenticated ? '附带此服务专用令牌，发送以下参数' : '发送以下参数'),
          const SizedBox(height: 6),
          SelectableText(
            request.arguments,
            style: const TextStyle(fontFamily: 'monospace'),
          ),
          const SizedBox(height: 12),
          Text(
            '结果将发送给 ${request.modelHost} 用于回答。'
            '外部服务的声明无法独立验证，请核对参数和后果。已发出的请求无法撤回。',
          ),
        ]),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('拒绝'),
          ),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(context, true),
            child: const Text('仅允许本次'),
          ),
        ],
      ),
    ),
  );
  void dismiss() {
    if (navigator.mounted && route.isActive) navigator.removeRoute(route);
  }

  final timer = Timer(request.budget.remaining, dismiss);
  request.budget.whenCancelled.then((_) => dismiss());
  try {
    final answer = await navigator.push(route);
    return answer == true && request.budget.active;
  } finally {
    timer.cancel();
  }
}

/// 弹窗里的长说明：左对齐，便于逐条核对。
class _DialogBody extends StatelessWidget {
  const _DialogBody(this.children);
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: DefaultTextStyle.merge(
      textAlign: TextAlign.start,
      style: const TextStyle(height: 1.4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    ),
  );
}

class McpSettingsPage extends StatefulWidget {
  const McpSettingsPage({
    super.key,
    required this.modelHost,
    this.reservedTokens = const {},
  });
  final String modelHost;
  final Set<String> reservedTokens;

  @override
  State<McpSettingsPage> createState() => _McpSettingsPageState();
}

class _McpSettingsPageState extends State<McpSettingsPage> {
  final address = TextEditingController(), token = TextEditingController();
  McpCatalog? catalog;
  AgentBudget? connecting;
  String? error;
  bool legacy = false, busy = false;
  final expanded = <String>{};

  @override
  void initState() {
    super.initState();
    _work(McpCatalog.load);
  }

  Future<void> _work(Future<McpCatalog> Function() perform) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      catalog = await perform();
    } on McpException catch (e) {
      error = e.reason;
    } catch (_) {
      error = '连接或保存失败，请检查地址、网络和本机安全存储';
    } finally {
      connecting?.cancel();
      connecting = null;
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    connecting?.cancel();
    address.dispose();
    token.dispose();
    super.dispose();
  }

  Future<void> _connect() => _work(() async {
    final secret = token.text.trim();
    if (secret.isNotEmpty &&
            (widget.reservedTokens.contains(secret) ||
                catalog!.containsSecret(secret, const {})) ||
        catalog!.containsSecret(address.text, widget.reservedTokens) ||
        secret.isNotEmpty && address.text.contains(secret)) {
      throw const McpException('请使用独立的服务令牌，不能复用其他密钥或在地址中放入令牌');
    }
    final budget = connecting = AgentBudget(
      deadline: const Duration(seconds: 45),
    );
    final entry = await McpService.discover(
      url: address.text,
      modelHost: widget.modelHost,
      token: secret,
      legacy: legacy,
      budget: budget,
    );
    if (!mounted || !budget.active) throw const McpException('已取消连接');
    final result = await catalog!.save(entry);
    if (mounted) {
      token.clear();
      address.clear();
    }
    return result;
  });

  Future<void> _configure(McpService service, McpTool tool) async {
    final current = service.access[tool.name] ?? McpAccess.off;
    var format = false;
    final choice = await showIosDialog<McpAccess>(
      context: context,
      barrierDismissible: true,
      builder: (context) => CupertinoAlertDialog(
        title: Text(tool.name),
        content: _DialogBody([
          Text('服务提供的说明\n${tool.description}'),
          const SizedBox(height: 12),
          Text(
            '启用后，工具定义和调用结果将发送给 ${service.modelHost}。'
            '仅信任你核验过的服务，工具说明可能与实际行为不符。',
          ),
          if (tool.canTrust)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: Text('只有你确认该操作只读、无参数且返回内容可公开时，才能允许免确认调用。'),
            ),
          StatefulBuilder(
            builder: (context, update) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  expanded: format,
                  child: IosPressable(
                    pressedScale: .97,
                    onTap: () => update(() => format = !format),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      child: Text(
                        format ? '收起数据格式' : '查看数据格式',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    ),
                  ),
                ),
                if (format)
                  SelectableText(
                    const JsonEncoder.withIndent('  ').convert(tool.toJson()),
                    style: const TextStyle(fontFamily: 'monospace'),
                  ),
              ],
            ),
          ),
        ]),
        actions: [
          if (current != McpAccess.ask)
            CupertinoDialogAction(
              isDefaultAction: true,
              onPressed: () => Navigator.pop(context, McpAccess.ask),
              child: const Text('每次确认'),
            ),
          if (tool.canTrust && current != McpAccess.trusted)
            CupertinoDialogAction(
              onPressed: () => Navigator.pop(context, McpAccess.trusted),
              child: const Text('我已核验，持续允许'),
            ),
          if (current != McpAccess.off)
            CupertinoDialogAction(
              isDestructiveAction: true,
              onPressed: () => Navigator.pop(context, McpAccess.off),
              child: const Text('停用并撤销'),
            ),
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (choice != null && mounted) {
      await _work(() => catalog!.save(service.withAccess(tool, choice)));
    }
  }

  Future<void> _remove(McpService service) async {
    final yes = await showIosDialog<bool>(
      context: context,
      builder: (context) => CupertinoAlertDialog(
        title: const Text('移除远程服务？'),
        content: Text('删除 ${service.endpoint} 的本机凭据和工具授权。远端令牌需要在服务方撤销。'),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(context, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (yes == true && mounted) {
      await _work(() => catalog!.save(service, remove: true));
    }
  }

  Widget _entry(McpService service, {required bool first}) {
    final open = expanded.contains(service.id);
    final ios = IosColors.of(context);
    return Padding(
      padding: EdgeInsets.only(top: first ? 0 : 12),
      child: IosGroup(
        header: first ? '已连接的服务' : null,
        children: [
          Semantics(
            expanded: open,
            child: IosRow(
              title: service.endpoint.host,
              subtitle:
                  '已启用 ${service.access.length} / ${service.tools.length} 项 · ${service.legacy ? mcpLegacy : mcpCurrent}',
              trailing: AnimatedRotation(
                turns: open ? .25 : 0,
                duration: const Duration(milliseconds: 180),
                child: const IosChevron(),
              ),
              onTap: () => setState(
                () => open
                    ? expanded.remove(service.id)
                    : expanded.add(service.id),
              ),
            ),
          ),
          if (open) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: SizedBox(
                width: double.infinity,
                child: Text(
                  '${service.endpoint}\n仅供 ${service.modelHost} 使用'
                  '${service.unsupported > 0 ? '\n${service.unsupported} 项定义暂不支持' : ''}',
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: ios.secondary,
                  ),
                ),
              ),
            ),
            for (final tool in service.tools)
              IosRow(
                title: tool.name,
                subtitle: switch (service.access[tool.name]) {
                  McpAccess.ask => '每次确认',
                  McpAccess.trusted => '持续允许 · 仅限无参只读',
                  _ => '已停用',
                },
                enabled: !busy,
                onTap: () => _configure(service, tool),
              ),
            IosRow(
              title: '移除并撤销授权',
              titleColor: Theme.of(context).colorScheme.error,
              chevron: false,
              enabled: !busy,
              onTap: () => _remove(service),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const spinner = CupertinoActivityIndicator();
    return IosGroupedPage(
      title: 'MCP 远程工具',
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          IosGroup(
            header: '当前模型接口',
            children: [
              IosRow(
                title: widget.modelHost.isEmpty
                    ? '请先填写 HTTPS 模型地址'
                    : widget.modelHost,
              ),
            ],
          ),
          if (catalog == null) ...[
            const SizedBox(height: 18),
            IosGroup(
              children: [
                IosRow(
                  title: busy ? '正在读取…' : '重新读取',
                  titleColor: scheme.primary,
                  chevron: false,
                  enabled: !busy,
                  trailing: busy ? spinner : null,
                  onTap: () => _work(McpCatalog.load),
                ),
              ],
            ),
          ],
          for (final (i, entry)
              in (catalog?.services ?? const <McpService>[]).indexed)
            _entry(entry, first: i == 0),
          IosGroup(
            header: '连接受信任的服务',
            footer:
                '连接会向上方地址发送专用令牌和协议请求以读取工具列表。工具默认停用。'
                '配置仅保存在本机安全存储，移除后可重新连接更新目录。',
            children: [
              IosFieldRow(
                label: '服务地址',
                hint: 'https://…/mcp',
                controller: address,
                enabled: !busy,
                keyboardType: TextInputType.url,
              ),
              IosFieldRow(
                label: '专用令牌',
                hint: 'Bearer 令牌，可选',
                controller: token,
                enabled: !busy,
                secret: true,
              ),
              IosRow(
                title: '兼容旧版协议',
                subtitle: legacy ? '$mcpLegacy / 2025-06-18' : mcpCurrent,
                trailing: IosSwitch(
                  value: legacy,
                  onChanged: busy ? null : (v) => setState(() => legacy = v),
                ),
              ),
            ],
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(36, 12, 36, 0),
              child: Text(
                error!,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.45,
                  color: scheme.error,
                ),
              ),
            ),
          const SizedBox(height: 18),
          IosGroup(
            children: [
              if (connecting != null)
                IosRow(
                  title: '取消连接',
                  titleColor: scheme.error,
                  chevron: false,
                  trailing: spinner,
                  onTap: () => connecting?.cancel(),
                )
              else
                IosRow(
                  title: '连接并发现工具',
                  titleColor: scheme.primary,
                  chevron: false,
                  enabled:
                      !busy && catalog != null && widget.modelHost.isNotEmpty,
                  onTap: _connect,
                ),
            ],
          ),
        ],
      ),
    );
  }
}
