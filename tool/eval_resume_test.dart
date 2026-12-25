import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'eval_csv.dart';
import 'eval_run.dart' show evalConfigConflict;
import 'eval_session.dart' show EvalProfiles;

void main() {
  late Directory out;
  late File summary;
  const endpoint = (
    url: 'http://127.0.0.1:1/v1',
    model: 'sample-model',
    key: 'loopback-only',
    effort: 'low',
  );

  setUp(() {
    out = (Directory('build')..createSync()).createTempSync('eval-resume-');
    summary = File('${out.path}/summary.csv');
    addTearDown(() => out.deleteSync(recursive: true));
  });

  test('旧记录缺少标识仍可续跑，按配置名核对，未指定窗口时与工作进程一致', () {
    String? check(int? window) => evalConfigConflict(
      out,
      'A',
      resume: (model: endpoint.model, window: window),
    );
    summary.writeAsStringSync('id,status\nold,completed\n');
    expect(check(64000), isNull);
    for (final window in [null, 64000]) {
      final effective = EvalProfiles(endpoint, window: window).effectiveWindow;
      final turns = [
        {'responseModel': 'other-route'},
        {'configuredModel': endpoint.model, 'effectiveWindow': effective},
      ];
      summary.writeAsStringSync(
        'id,turns\n${evalCsvRow(['demo', jsonEncode(turns)])}\n',
      );
      expect(check(window), isNull);
      expect(check(effective), isNull);
      expect(check(window == null ? 64000 : null), 'GUGA_EVAL_WINDOW');
    }
  });

  test('串行和并行续跑在启动工作进程前拒绝任一尝试中的配置冲突', () async {
    final input = File('${out.path}/input.csv')
      ..writeAsStringSync('id,question\ndemo,样例\npending,待评\n');
    const current = {
      'configuredModel': 'sample-model',
      'effectiveWindow': 32000,
    };
    for (final (old, window, count, field) in [
      ({'configuredModel': 'old-model'}, null, 1, 'GUGA_EVAL_MODEL'),
      ({'effectiveWindow': 32000}, '64000', 2, 'GUGA_EVAL_WINDOW'),
      ({'effectiveWindow': 64000}, null, 1, 'GUGA_EVAL_WINDOW'),
    ]) {
      final compatible = {
        ...current,
        if (window != null) 'effectiveWindow': 64000,
      };
      final csv = [
        'id,status,turns',
        evalCsvRow([
          'demo',
          'request_failed',
          jsonEncode([compatible, old]),
        ]),
        evalCsvRow([
          'demo',
          'completed',
          jsonEncode([compatible]),
        ]),
      ].join('\r\n');
      summary.writeAsStringSync(csv);
      final result = await Process.run(
        'dart',
        [
          'tool/eval_run.dart',
          '--resume',
          '--concurrency',
          '$count',
          input.path,
          'v2',
          out.path,
        ],
        includeParentEnvironment: false,
        environment: {
          for (final e in Platform.environment.entries)
            if (!e.key.toUpperCase().startsWith('GUGA_EVAL_')) e.key: e.value,
          'GUGA_EVAL_BASE_URL': endpoint.url,
          'GUGA_EVAL_API_KEY': endpoint.key,
          'GUGA_EVAL_MODEL': endpoint.model,
          if (window != null) 'GUGA_EVAL_WINDOW': window,
        },
        runInShell: Platform.isWindows,
        stderrEncoding: utf8,
      );
      expect(result.exitCode, 64, reason: result.stderr);
      expect(result.stderr, contains(field));
      expect(result.stderr, isNot(contains(endpoint.key)));
      expect(summary.readAsStringSync(), csv);
      expect(
        out.listSync().map((e) => e.uri.pathSegments.last),
        unorderedEquals(['input.csv', 'summary.csv']),
      );
    }
  });
}
