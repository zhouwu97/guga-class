import 'dart:async';
import 'dart:convert';

import 'package:flutter/cupertino.dart' show CupertinoAlertDialog;
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/agent_runtime.dart';
import 'package:guga_schedule/features/ai/completion.dart';
import 'package:guga_schedule/features/ai/mcp/catalog.dart';
import 'package:guga_schedule/features/ai/mcp/mcp.dart';
import 'package:guga_schedule/features/ai/mcp/protocol.dart';
import 'package:guga_schedule/features/ai/mcp/schema.dart';
import 'package:guga_schedule/features/ai/mcp/transport.dart';
import 'package:guga_schedule/features/ai/session.dart';

const _host = 'https://chat.example.org:7443';
const _endpoint = 'https://services.example.org/tools';
const _token = 'external-token';
const _lookup = {
  'name': 'catalog.lookup',
  'description': '按标签和页码读取条目',
  'inputSchema': {
    'type': 'object',
    'required': ['label', 'page'],
    'properties': {
      'label': {'type': 'string', 'x-mcp-header': 'Tag', 'maxLength': 32},
      'page': {'type': 'integer', 'minimum': 1, 'maximum': 100},
    },
  },
  'outputSchema': {
    'type': 'object',
    'required': ['count'],
    'properties': {
      'count': {'type': 'integer'},
    },
  },
};
const _ping = {
  'name': 'service_info',
  'annotations': {'readOnlyHint': true, 'openWorldHint': false},
  'inputSchema': {'type': 'object', 'properties': <String, dynamic>{}},
};
const _args = {'label': '图谱', 'page': 8};
final _invalid = throwsA(isA<McpException>());

/// 仅在测试侧提供替代网络传输，协议、目录、授权和运行循环走产品代码。
class _Wire implements McpWire {
  bool closed = false;
  List<Data> definitions = [_lookup, _ping];
  Data result = {
    'structuredContent': {'count': 13},
  };
  Completer<void>? block;
  final entered = Completer<void>();
  final requests = <Data>[];
  final headers = <Map<String, String>>[];
  final endpoints = <Uri>[];
  Iterable<String> get methods => requests.map((e) => e['method'] as String);
  @override
  void close() {
    closed = true;
  }

  @override
  Future<McpResponse> post(
    Uri endpoint,
    Data body,
    Map<String, String> meta,
    void Function() beforeSend,
  ) async {
    beforeSend();
    endpoints.add(endpoint);
    requests.add(body);
    headers.add(meta);
    if (!entered.isCompleted) entered.complete();
    await block?.future;
    final method = body['method'];
    if (method == 'notifications/initialized') {
      return (body: <String, dynamic>{}, session: null);
    }
    final payload = switch (method) {
      'server/discover' => {
        'supportedVersions': [mcpCurrent],
        'capabilities': {'tools': <String, dynamic>{}},
      },
      'initialize' => {
        'protocolVersion': mcpLegacy,
        'capabilities': {'tools': <String, dynamic>{}},
      },
      'tools/list' => {'tools': definitions},
      'tools/call' => result,
      _ => throw StateError('unexpected request'),
    };
    return (
      body: <String, dynamic>{
        'jsonrpc': '2.0',
        'id': body['id'],
        'result': <String, dynamic>{
          if (meta.containsKey('Mcp-Method')) 'resultType': 'complete',
          ...payload,
        },
      },
      session: method == 'initialize' ? 'isolated-session' : null,
    );
  }
}

Future<McpService> _connect({
  bool legacy = false,
  _Wire? discovery,
  McpAccess grant = McpAccess.ask,
}) async {
  final service = await McpService.discover(
    url: _endpoint,
    modelHost: _host,
    token: _token,
    legacy: legacy,
    budget: AgentBudget(),
    transport: discovery ?? _Wire(),
  );
  final next = service.withAccess(
    grant == McpAccess.trusted ? service.tools.last : service.tools.first,
    grant,
  );
  await (await McpCatalog.load()).save(next);
  return next;
}

Future<List<AgentTool>> _tools(
  _Wire wire, {
  McpApproval? approve,
  String host = _host,
  AgentBudget? budget,
  Set<String> reserved = const {},
}) => mcpTools(
  approve: approve ?? (_) => fail('不应申请授权'),
  active: () => true,
  budget: budget ?? AgentBudget(),
  modelHost: host,
  openWire: () => wire,
  reservedTokens: reserved,
);

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('M2B S7 目录只读标记不免除带参确认，拒绝潜在写入不发包', () async {
    final wire = _Wire();
    final service = await _connect();
    final write = (await _tools(
      wire,
      approve: (r) async {
        expect(r.readOnly, isFalse);
        return false;
      },
    )).single;
    expect(write.mayWrite, isTrue);
    expect(jsonDecode(await write.execute(_args)), contains('error'));
    expect(wire.requests, isEmpty);
    await (await McpCatalog.load()).save(service, remove: true);
    final readWire = _Wire()
      ..definitions = [
        {..._lookup, 'annotations': _ping['annotations']},
      ];
    await _connect(discovery: readWire);
    readWire.requests.clear();
    var approvals = 0;
    final read = (await _tools(
      readWire,
      approve: (r) async {
        expect(r.readOnly, isTrue);
        approvals++;
        return true;
      },
    )).single;
    expect(read.mayWrite, isFalse);
    expect(read.needsApproval, isTrue);
    expect(
      jsonDecode(await read.execute(_args)),
      contains('untrustedExternalData'),
    );
    expect(approvals, 1);
    expect(readWire.methods, ['tools/list', 'tools/call']);
  });

  test('拒绝协议降级、敏感路径、内网和显式拒绝意图', () {
    for (final url in [
      'http://tools.example.org',
      'https://127.0.0.1',
      'https://[::1]',
      'https://169.254.169.254',
      'https://user@service.org',
      'https://tools.internal/path',
      'https://tools.example.org:8080',
      'https://tools.example.org/?api_key=value',
      'https://tools.example.org/#name',
      'https://tools.example.org/%0A',
    ]) {
      expect(() => mcpEndpoint(url), _invalid, reason: url);
    }
    expect(mcpEndpoint(_endpoint).host, 'services.example.org');
    for (final text in [
      '仅用本地',
      '请勿联网，不要使用 MCP',
      'Do not call remote tools',
      '禁止调用外部工具',
    ]) {
      expect(declinesMcp(text), isTrue, reason: text);
    }
  });

  test('递归验证参数、范围、镜像头和不支持的约束', () {
    final tool = McpTool.parse(_lookup);
    expect(tool.headers(_args), {
      'Mcp-Param-Tag': '=?base64?${base64.encode(utf8.encode("图谱"))}?=',
    });
    for (final v in [0, -1, 1.2, '3', 101, null, 9007199254740992]) {
      expect(() => tool.headers({..._args, 'page': v}), _invalid);
    }
    expect(() => tool.headers({..._args, 'token': _token}), _invalid);
    expect(() => tool.headers({'page': 1}), _invalid);
    expect(() => tool.headers({..._args, 'label': 'a\u202eb'}), _invalid);
    final props = {'type': 'string', 'x-mcp-header': 'Tag'};
    for (final field in [
      {'type': 'integer', 'x-mcp-header': 'tag'},
      {'type': 'string', 'x-mcp-header': 'invalid: name'},
      {'type': 'string', 'x-mcp-header': 'line\r\nX-Bad'},
      {'type': 'number', 'x-mcp-header': 'Another'},
      {
        'type': 'array',
        'items': {'type': 'string', 'x-mcp-header': 'Inside'},
      },
      {'type': 'object', r'$ref': 'https://server.invalid/x'},
    ]) {
      expect(
        () => McpTool.parse({
          'name': 'x',
          'inputSchema': {
            'type': 'object',
            'properties': {'tag': props, 'extra': field},
          },
        }),
        _invalid,
      );
    }
  });

  test('B22 同一模型来源最多启用 48 项，第 49 项明确提示且不覆盖原授权', () async {
    final wire = _Wire()
      ..definitions = [
        for (var i = 0; i < 49; i++) {..._ping, 'name': 'item_$i'},
      ];
    var service = await _connect(discovery: wire, grant: McpAccess.off);
    for (final tool in service.tools.take(48)) {
      service = service.withAccess(tool, McpAccess.ask);
    }
    final catalog = await (await McpCatalog.load()).save(service);
    expect(await _tools(wire), hasLength(48));
    await expectLater(
      catalog.save(service.withAccess(service.tools.last, McpAccess.ask)),
      throwsA(
        isA<McpException>().having(
          (e) => e.reason,
          'reason',
          contains('每个模型接口可启用 48 个工具'),
        ),
      ),
    );
    expect(await _tools(wire), hasLength(48));
    expect(
      (await McpCatalog.load()).services.single.access,
      isNot(contains('item_48')),
    );
  });

  test('新协议发现后默认停用，不向其他模型服务提供目录', () async {
    final wire = _Wire()
      ..definitions.add({
        'name': 'opaque',
        'inputSchema': {'type': 'string'},
      });
    final service = await _connect(grant: McpAccess.off, discovery: wire);
    expect(wire.methods, ['server/discover', 'tools/list']);
    expect(wire.headers.first['MCP-Protocol-Version'], mcpCurrent);
    expect(
      wire
          .requests
          .first['params']['_meta']['io.modelcontextprotocol/clientCapabilities'],
      isEmpty,
    );
    expect(service.unsupported, 1);
    expect(await _tools(_Wire()), isEmpty);
    expect(
      () => service.withAccess(service.tools.first, McpAccess.trusted),
      _invalid,
    );
    await (await McpCatalog.load()).save(
      service.withAccess(service.tools.first, McpAccess.ask),
    );
    expect(await _tools(_Wire(), host: 'https://chat.example.org'), isEmpty);
    expect(await _tools(_Wire(), reserved: {_token}), isEmpty);
    expect((await _tools(_Wire())).single.source, ToolSource.remote);
  });

  test('通过现有执行器授权，只发送实际参数，真实结果触发下一轮', () async {
    await _connect();
    final run = AgentRun('thread')..start();
    final wire = _Wire();
    final approvals = <McpRequest>[];
    final tools = await mcpTools(
      approve: (r) async {
        approvals.add(r);
        return true;
      },
      active: () => true,
      budget: run.budget,
      modelHost: _host,
      run: run,
      openWire: () => wire,
    );
    final runtime = AgentRuntime(
      tools: tools,
      maxSteps: 3,
      active: () => true,
      onTool: (_) {},
      onStage: run.stage,
      run: run,
      validate: (_, __) {},
      model: (history, schemas, round) async {
        expect(jsonEncode(schemas), isNot(contains(_token)));
        if (round == 0) {
          return Completion()
            ..calls[0] = {
              'id': 'invocation',
              'type': 'function',
              'function': {
                'name': tools.single.name,
                'arguments': jsonEncode(_args),
              },
            };
        }
        expect(history.last['tool_call_id'], 'invocation');
        final result = jsonDecode(history.last['content']);
        expect(
          result['untrustedExternalData']['structuredContent']['count'],
          13,
        );
        expect(result['mayHaveSideEffects'], true);
        expect(result['service'], 'services.example.org');
        return Completion()..text = '完成';
      },
    );
    await runtime.execute([
      {'role': 'user', 'content': '私人历史'},
    ]);
    expect(wire.methods, ['tools/list', 'tools/call']);
    expect(run.state.tools, ['远程调用 catalog.lookup']);
    expect(wire.closed, true);
    expect(approvals.single.endpoint, Uri.parse(_endpoint));
    expect(jsonDecode(approvals.single.arguments), _args);
    expect(wire.headers.last['Mcp-Method'], 'tools/call');
    expect(wire.headers.last['Mcp-Name'], 'catalog.lookup');
    expect(wire.headers.last['Mcp-Param-Tag'], startsWith('=?base64?'));
    expect(wire.headers.last['Authorization'], 'Bearer $_token');
    expect(wire.requests.last['params']['arguments'], _args);
    expect(jsonEncode(wire.requests), isNot(contains('私人历史')));
    expect(run.budget.counts['mcpRequests'], 2);
    expect(
      jsonDecode(
        await tools.single.execute({'page': 8, 'label': '图谱'}),
      )['error'],
      isNotNull,
    );
    expect(wire.requests, hasLength(2));
    run.finish();
  });

  test('旧协议会话凭据隔离，手动持续授权仅限无参只读；撤销后旧注册也失效', () async {
    final service = await _connect(legacy: true, grant: McpAccess.trusted);
    final wire = _Wire();
    final tool = (await _tools(wire)).single;
    expect(
      jsonDecode(await tool.execute({'memo': 'secret'}))['error'],
      isNotNull,
    );
    expect(wire.requests, isEmpty);
    expect(
      jsonDecode(await tool.execute({}))['untrustedExternalData'],
      isNotNull,
    );
    expect(wire.methods, [
      'initialize',
      'notifications/initialized',
      'tools/list',
      'tools/call',
    ]);
    expect(wire.headers.first.containsKey('Mcp-Session-Id'), isFalse);
    expect(wire.headers.last['Mcp-Session-Id'], 'isolated-session');
    expect(wire.headers.last['MCP-Protocol-Version'], mcpLegacy);
    final stale = _Wire();
    final old = (await _tools(stale)).single;
    await (await McpCatalog.load()).save(service, remove: true);
    expect(jsonDecode(await old.execute({}))['error'], isNotNull);
    expect(stale.requests, isEmpty);
    expect(await _tools(_Wire()), isEmpty);
  });

  test('凭据、错误参数、拒绝和撤销均不发出请求', () async {
    final service = await _connect();
    final wire = _Wire();
    var approvals = 0;
    final tool = (await _tools(
      wire,
      reserved: {'chat-token'},
      approve: (_) async {
        approvals++;
        return false;
      },
    )).single;
    for (final args in [
      {..._args, 'label': _token},
      {..._args, 'label': 'chat-token'},
      {..._args, 'x': 3},
      _args,
      _args,
    ]) {
      expect(jsonDecode(await tool.execute(args))['error'], isNotNull);
    }
    expect(approvals, 1);
    final late = (await _tools(
      wire,
      approve: (_) async {
        await (await McpCatalog.load()).save(service, remove: true);
        return true;
      },
    )).single;
    expect(jsonDecode(await late.execute(_args))['error'], isNotNull);
    expect(wire.requests, isEmpty);
  });

  test('服务定义变化、预算不足、远端失败与错误类型都不会计成功', () async {
    await _connect();
    final changed = _Wire()
      ..definitions = [
        {..._lookup, 'description': 'new operation'},
      ];
    final stale = (await _tools(changed, approve: (_) async => true)).single;
    expect(jsonDecode(await stale.execute(_args))['error'], contains('变更'));
    expect(changed.methods, ['tools/list']);
    final budget = AgentBudget();
    for (var n = 0; n < 8; n++) {
      budget.mcp();
    }
    final limited = _Wire();
    final tool = (await _tools(
      limited,
      budget: budget,
      approve: (_) async => true,
    )).single;
    expect(jsonDecode(await tool.execute(_args))['error'], contains('上限'));
    expect(limited.methods, ['tools/list']);
    for (final raw in [
      {
        'structuredContent': {'count': 'wrong'},
      },
      {'isError': true},
      {
        'structuredContent': {'count': 1, 'other': _token},
      },
    ]) {
      final wire = _Wire()..result = raw;
      final t = (await _tools(wire, approve: (_) async => true)).single;
      final result = jsonDecode(await t.execute(_args));
      expect(result['error'], isNotNull);
      expect(result['callSent'], isTrue);
      expect(jsonEncode(result), isNot(contains(_token)));
    }
  });

  test('取消主动关闭独立连接，迟到的目录不能再触发调用', () async {
    await _connect();
    final budget = AgentBudget();
    final wire = _Wire()..block = Completer<void>();
    final tool = (await _tools(
      wire,
      budget: budget,
      approve: (_) async => true,
    )).single;
    final pending = tool.execute(_args);
    await wire.entered.future;
    budget.cancel();
    expect(jsonDecode(await pending)['error'], isNotNull);
    expect(wire.closed, isTrue);
    wire.block!.complete();
    await Future<void>.delayed(Duration.zero);
    expect(wire.methods, ['tools/list']);
  });

  test('Streamable HTTP 分帧核对 ID，忽略进度，拒绝越界及服务端反向请求', () async {
    const record = '{"jsonrpc":"2.0","id":"trace","result":{"text":"图"}}';
    const source =
        'data: {"jsonrpc":"2.0","method":"notifications/progress"}\n\ndata: $record\n\n';
    final bytes = Stream<List<int>>.fromIterable(
      utf8.encode(source).map((b) => [b]),
    );
    expect(
      await readMcpMessage(bytes, 'text/event-stream', 'trace'),
      jsonDecode(record),
    );
    expect(
      await readMcpMessage(
        Stream.value(utf8.encode(record)),
        'application/json',
        'trace',
      ),
      jsonDecode(record),
    );
    await expectLater(
      readMcpMessage(
        Stream.value(utf8.encode(record)),
        'application/json',
        'other',
      ),
      _invalid,
    );
    await expectLater(
      readMcpMessage(
        Stream.value(List.filled(262145, 32)),
        'application/json',
        'trace',
      ),
      _invalid,
    );
    await expectLater(
      readMcpMessage(
        Stream.value(
          utf8.encode(
            '{"jsonrpc":"2.0","id":"trace","method":"sampling/createMessage"}',
          ),
        ),
        'application/json',
        'trace',
      ),
      _invalid,
    );
  });

  testWidgets('设置页持久化单个工具的启停和服务删除，不允许为可变参数授权免确认', (tester) async {
    await _connect(grant: McpAccess.off);
    await tester.pumpWidget(
      const MaterialApp(home: McpSettingsPage(modelHost: _host)),
    );
    await tester.pumpAndSettle();
    Future<void> tap(String text) async {
      await tester.ensureVisible(find.text(text));
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    await tap('services.example.org');
    await tap('catalog.lookup');
    expect(find.text('我已核验，持续允许'), findsNothing);
    await tap('每次确认');
    expect((await _tools(_Wire())).single.source, ToolSource.remote);
    await tap('catalog.lookup');
    await tap('停用并撤销');
    expect(await _tools(_Wire()), isEmpty);
    await tap('service_info');
    await tap('我已核验，持续允许');
    expect(
      (await McpCatalog.load()).services.single.access['service_info'],
      McpAccess.trusted,
    );
    await tap('移除并撤销授权');
    await tap('移除');
    expect((await McpCatalog.load()).services, isEmpty);
  });

  testWidgets('小屏审批展示实际接收方和参数，停止任务自动关闭，绝不显示凭据', (tester) async {
    tester.view.physicalSize = const Size(340, 620);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _connect();
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Text('chat'))),
    );
    final context = tester.element(find.text('chat'));
    final budget = AgentBudget();
    final wire = _Wire();
    final tool = (await _tools(
      wire,
      budget: budget,
      approve: (request) => askMcp(context, request),
    )).single;
    final future = tool.execute(_args);
    await tester.pumpAndSettle();
    expect(find.byType(CupertinoAlertDialog), findsOneWidget);
    expect(find.textContaining(_endpoint), findsOneWidget);
    expect(find.textContaining('图谱'), findsOneWidget);
    expect(find.textContaining(_token), findsNothing);
    expect(tester.takeException(), isNull);
    budget.cancel();
    await tester.pumpAndSettle();
    expect(jsonDecode(await future)['error'], isNotNull);
    expect(find.byType(CupertinoAlertDialog), findsNothing);
    expect(wire.requests, isEmpty);
  });
}
