import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../test/fixtures/ai_clock.dart';
import '../test/fixtures/ai_layers.dart';
import 'eval_csv.dart';

void main() {
  test(
    '两分片共用首尾探测，400 后精简重试，自检与正式对话隔离，输出不含接口配置',
    () async {
      final dir = Directory('build/lang-smoke')..createSync(recursive: true);
      final root = dir.createTempSync('cache-');
      final out = Directory('${root.path}/out');
      const first = '请给这艘纸船起个名字。';
      const last = '给它配一句短诗。';
      final csv = File('${root.path}/questions.csv')
        ..writeAsStringSync('id,question,前置问题\na,$last,$first\nb,画室里有几盏灯？,\n');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final base = 'http://127.0.0.1:${server.port}/v1';
      const key = 'loopback-only-3721';
      final bodies = <Map>[];
      server.listen((request) async {
        final packet =
            jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        bodies.add(packet);
        final messages = packet['messages'] as List;
        final probe = messages.first['role'] == 'user';
        final tiny = probe && messages.first['content'] == '1';
        if (tiny && bodies.length == 1) {
          request.response.statusCode = 400;
          request.response.add(utf8.encode('拒绝探测参数 $base $key'));
          await request.response.close();
          return;
        }
        final q = probe
            ? messages.last['content']
            : clockBody(messages.last['content']);
        final answer = q == first ? '折月号' : '样本 $base $key';
        final data = {
          'choices': [
            {
              if (q == first)
                'delta': {'content': answer}
              else
                'message': {'content': answer},
              'finish_reason': 'stop',
            },
          ],
          if (probe || q == first)
            'usage': {
              'prompt_tokens': tiny ? (bodies.length == 2 ? 11 : 12) : 4096,
              'completion_tokens': 1,
              if (!tiny) ...{
                'prompt_cache_hit_tokens': q == '3' ? 0 : 1024,
                'prompt_tokens_details': {'cache_write_tokens': 30},
              },
            },
        };
        request.response.headers.contentType = q == first
            ? ContentType('text', 'event-stream', charset: 'utf-8')
            : ContentType.json;
        request.response.write(
          q == first
              ? 'data: ${jsonEncode(data)}\n\ndata: [DONE]\n\n'
              : jsonEncode(data),
        );
        await request.response.close();
      });
      final result = await Process.run(
        'dart',
        [
          'tool/eval_run.dart',
          '--concurrency',
          '2',
          '--effort',
          'high',
          csv.path,
          'v2',
          out.path,
        ],
        environment: {
          'GUGA_EVAL_BASE_URL': base,
          'GUGA_EVAL_API_KEY': key,
          'GUGA_EVAL_MODEL': 'mock',
          'GUGA_EVAL_CACHE_CHECK': '1',
          'GUGA_EVAL_SMOKE': '0',
        },
        runInShell: Platform.isWindows,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(bodies, hasLength(10));
      expect(bodies.first, bodies.last);
      expect(bodies.first['messages'], [
        {'role': 'user', 'content': '1'},
      ]);
      expect(bodies.first['max_tokens'], 512);
      expect(bodies.first['reasoning_effort'], 'high');
      expect(bodies[1], {
        'model': bodies.first['model'],
        'messages': bodies.first['messages'],
      });
      for (var i = 3; i <= 5; i++) {
        final messages = bodies[i]['messages'] as List;
        expect(messages.take(messages.length - 2), bodies[i - 1]['messages']);
      }
      final actual = bodies.skip(6).take(3);
      List rowsFor(String query) => actual.singleWhere(
        (b) => clockBody(b['messages'].last['content']) == query,
      )['messages'];
      final start = rowsFor(first);
      final follow = rowsFor(last);
      expect(conversationRows(follow), hasLength(4));
      expect(follow.first, start.first);
      expect(follow[1], start.last);
      expect(follow[1]['content'], sentText(first));
      expect(follow[2]['content'], '折月号');
      expect(follow.last['content'], sentText(last));
      expect(jsonEncode(actual.toList()), isNot(contains('0123456789abcdef ')));
      final metrics = File('${out.path}/metrics.md').readAsStringSync();
      expect(metrics, contains('额外输入 10 / 11'));
      expect(metrics, contains('不可比'));
      expect(metrics, contains('前后读数不一致'));
      expect(metrics, isNot(contains('没有取得读数')));
      expect(metrics, contains('本接口的缓存数据不可用于对比'));
      expect(metrics, contains('有效上报覆盖率 33.3%（1/3）'));
      final rows = evalCsvRows(
        File('${out.path}/turns.csv').readAsStringSync(),
      ).toList();
      final firstTurn = Map.fromIterables(rows.first, rows[1]);
      expect(firstTurn['cacheReadTokens'], '1024');
      expect(firstTurn['cacheWriteTokens'], '30');
      for (final file in out.listSync(recursive: true).whereType<File>()) {
        final text = utf8.decode(file.readAsBytesSync(), allowMalformed: true);
        expect(text, isNot(contains(key)));
        expect(text, isNot(contains(base)));
        expect(text, isNot(contains('拒绝探测参数')));
        expect(
          text,
          isNot(
            contains(bodies[2]['messages'].first['content'].split(' ').first),
          ),
        );
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
