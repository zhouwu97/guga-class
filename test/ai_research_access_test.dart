import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/ai_endpoint.dart';
import 'package:guga_schedule/ai_settings.dart';
import 'package:guga_schedule/features/ai/agent_budget.dart';
import 'package:guga_schedule/features/ai/agent_run.dart';
import 'package:guga_schedule/features/ai/chat_turn.dart';
import 'package:guga_schedule/features/ai/public_page.dart';
import 'package:guga_schedule/features/ai/research.dart';
import 'package:guga_schedule/features/ai/session.dart';
import 'package:guga_schedule/features/ai/web_search.dart';

class _Provider implements SearchProvider {
  @override
  String host = 'example.org';
  final queries = <String>[];
  final source = SearchSource(
    '2027 浙江赛区组委会公告',
    Uri.parse('https://meet.example.org/start'),
  );
  @override
  Future<WebSearchResult> search(
    String query, {
    required void Function(String) onStage,
    required bool Function() active,
  }) async {
    queries.add(query);
    return WebSearchResult('报名须知', [source]);
  }
}

void main() {
  const endpoint = 'https://api.example.org/v1';
  AiProfiles profiles() => AiProfiles([
    {
      'url': endpoint,
      'key': 'model-only',
      'model': 'example',
      'tavily_key': 'tvly-legacy',
    },
  ]);

  test('自动检索跟随当前协议、域名、端口与路径，旧密钥不可改变接收方', () {
    final settings = profiles();
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    expect(settings.searchProvider(client), isA<ResponsesWebSearchProvider>());
    expect(settings.webMode, WebSearchMode.auto);
    for (final url in [
      'https://api.example.org:9443/v1',
      'https://api.example.org/v2',
      'https://other.example.org/v1',
    ]) {
      settings.active['url'] = url;
      expect(
        (settings.searchProvider(client) as ResponsesWebSearchProvider)
            .endpoint
            .url,
        url,
      );
    }
    settings.active['url'] = endpoint;
    settings.active['search_provider'] = 'tavily';
    expect(settings.searchProvider(client), isA<TavilySearchProvider>());
  });

  test('同一接收方只告知一次，公开关键词可补查，重复不发', () async {
    final provider = _Provider();
    final run = AgentRun('session')..start();
    var prompts = 0;
    final research = AgentResearch(
      mode: WebSearchMode.auto,
      provider: provider,
      run: run,
      allowRecipient: () async {
        prompts++;
        return true;
      },
      active: () => true,
      onStage: (_) {},
    );
    final ask = research.tools.first.execute;
    await ask({'query': '北京赛区'});
    await ask({'query': '浙江赛区'});
    await ask({'query': '北京赛区'});
    await ask({'query': '组委会公告'});
    expect(prompts, 1);
    expect(provider.queries, ['北京赛区', '浙江赛区', '组委会公告']);
    expect(research.available('web_search'), isFalse);
    research.close();
    run.finish();
  });

  test('正式入口使用当前接口授权，关闭联网不注册工具，读页在拿到来源后可用', () async {
    final settings = profiles();
    for (final mode in WebSearchMode.values) {
      settings.active['web_mode'] = mode.name;
      final turn = ChatTurn(
        target: ChatSession('term'),
        budget: AgentBudget(),
        isCurrent: () => true,
        publish: (_) {},
        onTimeout: () {},
      );
      turn.start(
        profiles: settings,
        question: '查询天文年历',
        allowTavily: false,
        enableResearch: true,
        informRecipient: () async => fail('模型接口无需另外授权'),
      );
      final r = turn.research;
      expect(r == null, !aiBuiltinEnabled || mode == WebSearchMode.off);
      if (!aiBuiltinEnabled) {
        await expectLater(
          turn.searchOnce('天文年历'),
          throwsA(
            isA<AiEndpointException>().having(
              (e) => e.message,
              '发行版',
              contains('当前发行版不提供内置联网'),
            ),
          ),
        );
        expect(turn.run.budget.counts['searchRequests'], 0);
      }
      if (r != null) {
        expect(
          r.tools.map((t) => t.name),
          containsAll([
            'web_search',
            'fetch_url',
            'find_in_page',
            'search_sources',
          ]),
        );
        expect(r.available('fetch_url'), isFalse);
        expect(r.canSend('天文年历'), isTrue);
        r.privacy.protectValues(['未提及的私有数据']);
        expect(r.canSend('未提及的私有数据'), isFalse);
        expect(r.canSend('我的天文年历'), isFalse);
        r.privacy.protectValues(['天文年历']);
        expect(r.canSend('天文年历'), isFalse);
        expect(r.preferSearch, mode == WebSearchMode.required);
      }
      turn.stop();
      expect(r?.canSend('天文年历') ?? false, isFalse);
    }
  });

  test('摘要、正文、回答引用和日期各自记录', () async {
    final provider = _Provider();
    final run = AgentRun('session')..start();
    var reads = 0;
    final research = AgentResearch(
      mode: WebSearchMode.auto,
      provider: provider,
      run: run,
      readPage: (_) async {
        reads++;
        return '转载。发布日期：2027-02-03。报名截止：2027年3月4日。';
      },
      active: () => true,
      onStage: (_) {},
    );
    Future<Data> tool(String name, Data args) async => jsonDecode(
      await research.tools.singleWhere((t) => t.name == name).execute(args),
    );
    await tool('web_search', {'query': '浙江赛区 组委会公告'});
    expect(research.records('').single['pageRead'], isFalse);
    await tool('fetch_url', {'source': 1});
    await tool('fetch_url', {'source': 1});
    expect(reads, 1);
    final hits = await tool('find_in_page', {'source': 1, 'text': '截止'});
    expect(hits['untrusted_matches'], hasLength(1));
    final record = research.records('报名时间尚待核对 [1]。').single;
    expect(record['pageRead'], isTrue);
    expect(record['evidence'], contains('截止'));
    expect(record['claim'], contains('尚待核对'));
    expect(record['dates'], contains('2027年3月4日'));
    expect(record['dates'], contains('2027-02-03'));
    final session = ChatSession('term');
    session.record('assistant', '报名时间尚待核对 [1]。')['webSources'] = [record];
    final saved = jsonEncode(session.toJson());
    expect(saved, isNot(contains('报名截止')));
    expect(saved, contains('2027-02-03'));
    expect(saved, contains('尚待核对'));
    expect(record['evidence'], contains('报名截止'));
    expect(jsonEncode(run.view.sources), isNot(contains('报名截止')));
    expect(
      (await tool('search_sources', {}))['sources'][0]['page_read'],
      isTrue,
    );
    research.close();
    run.finish();
  });

  test('正文抽取分隔段落并拒绝隐藏文字、编码凭据、未授权重定向', () {
    expect(
      pageText(
        '<main><p>乙</p><p>丙</p><span style="display: none">丁</span></main>',
        isHtml: true,
      ),
      '乙 丙',
    );
    for (final s in [
      'https://@docs.example.org/',
      'https://docs.example.org/file?%61ccess_token=secret',
      'https://docs.example.org/file%0a',
      'https://docs.example.org/file?signature=secret',
    ]) {
      expect(SearchSource.read({'url': s}), isNull, reason: s);
    }
  });

  testWidgets('独立接收方取消不记为已告知，确认后跨配置生效', (_) async {
    FlutterSecureStorage.setMockInitialValues({});
    var prompts = 0;
    Future<bool> notify() async => ++prompts > 1;
    for (final expected in [false, true, true]) {
      expect(await profiles().informTavily(notify, () => true), expected);
    }
    expect(prompts, 2);
  });
}
