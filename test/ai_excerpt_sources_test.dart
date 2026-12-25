import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/answer_sources.dart';
import 'package:guga_schedule/features/ai/session.dart';

void main() {
  Data ask(String text) => {'role': 'user', 'content': text};
  Data reply(String text) => {'role': 'assistant', 'content': text};

  test('首包写出后补选只登记实际发送的正文依赖，不重新登记已发回答', () {
    final sources = AnswerSources();
    final question = ask('早期问题');
    const text = '北侧测点重新核验后的湿度记录需要单独存放';
    final answer = reply(text)..['reasoning_content'] = '未出站的推理';
    final recent = [ask('近期问题'), reply('近期回答')];
    final omitted = [ask('未入选问题'), reply('未入选回答')];
    final prior = [question, answer, ...omitted, ...recent];
    final original = {
      'exposedMemories': {'selected': 2},
      'usedMemories': {'selected': 2},
      'libraryRefs': [
        {'id': 'file', 'version': 3},
      ],
      'readChats': [
        {'id': 'thread', 'sentAt': 17},
      ],
    };
    sources.history[answer] = original;
    sources.history[omitted.last] = {
      'exposedMemories': {'omitted': 1},
    };
    sources.history[recent.last] = {};
    sources.rememberEarlier(prior);
    sources.narrowHistory(prior, recent, null);
    sources.prepare(recent, injected: false)();
    expect(sources.history, isEmpty);
    expect(sources.hasMemory, isFalse);
    expect(sources.allowEarlier(question, answer, recent.toSet()), isTrue);

    final sent = sources.prepare(
      [
        for (final row in recent) {...row},
      ],
      injected: false,
      earlier: [question, answer],
    );
    expect(sources.memoriesCurrent(0, (_) => false), isFalse);
    expect(sources.memoriesCurrent(0, (id) => id == 'selected'), isTrue);
    expect(sources.hasMemory, isFalse);
    expect(sources.allowsToolReplay, isTrue);
    sent();
    final fields = sources.fields(text);
    expect(fields['exposedMemories'], {'selected': 2});
    expect(fields['usedMemories'], {'selected': 2});
    expect(fields['inheritedLibraryRefs'], original['libraryRefs']);
    expect(fields['readChats'], original['readChats']);
    expect(sources.allowsToolReplay, isFalse);

    sources.changed({'selected': 3});
    sources.prepare([], injected: false, earlier: [question, answer])();
    expect(sources.fields(text)['exposedMemories'], {'selected': 3});
  });

  test('首次选窗节选不带回推理依赖，私密输入仍只在写出后禁用工具回放', () {
    final sources = AnswerSources();
    final q = ask('带附件的旧问题');
    final a = reply('旧回答')..['reasoning_content'] = '未发送的历史推理';
    sources.history[a] = {
      'memoryRevisions': {'legacy': 1},
      'memoryAt': 50,
    };
    sources.privateInputs.add(q);
    sources.replayRevisions[a] = {'trace': 1};
    sources.rememberEarlier([q, a]);
    final sent = sources.prepare(
      [ask('本轮提问')],
      injected: false,
      replay: true,
      earlier: [q, a],
    );
    expect(sources.replayCurrent, isTrue);
    expect(sources.memoriesCurrent(49, (id) => id == 'legacy'), isTrue);
    expect(sources.memoriesCurrent(50, (_) => true), isFalse);
    expect(sources.allowsToolReplay, isTrue);
    sent();
    expect(sources.allowsToolReplay, isFalse);
    expect(sources.fields('')['exposedMemories'], {'legacy': 1});
    expect(sources.allowEarlier(q, a, {}), isTrue);
  });

  test('节选保留原话身份约束，首次裁剪前后被遮盖的回答都不可补发', () {
    final sources = AnswerSources();
    final original = ask('原话');
    final q = ask('追问'), a = reply('依赖原话');
    final hidden = reply('不可用');
    final prior = [original, reply('回应'), q, a, ask('旧问题'), hidden];
    sources.history[a] = {};
    sources.history[hidden] = {};
    sources.withheld.add(hidden);
    sources.requireOriginals(3, a, {0});
    sources.rememberEarlier(prior);
    expect(sources.allowEarlier(q, a, {original}), isTrue);
    expect(
      sources.allowEarlier(q, a, {
        {...original},
      }),
      isFalse,
    );
    expect(sources.allowEarlier({...q}, a, {original}), isFalse);
    expect(sources.allowEarlier(q, {...a}, {original}), isFalse);
    sources.narrowHistory(prior, [q, a], null);
    sources.prepare([q, a], injected: false)();
    expect(a['content'], unavailableAnswer);
    expect(sources.allowEarlier(q, a, {original}), isFalse);
    expect(sources.allowEarlier(prior[4], hidden, {original}), isFalse);
  });
}
