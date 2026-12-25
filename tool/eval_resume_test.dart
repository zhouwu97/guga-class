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

  String? check(int? window) => evalConfigConflict(
    out,
    'A',
    resume: (model: endpoint.model, window: window),
  );

  void writeTurns(List<Map> turns) {
    summary.writeAsStringSync(
      'id,turns\n${evalCsvRow(['demo', jsonEncode(turns)])}\n',
    );
  }

  test('旧记录缺少标识仍可续跑，按配置名核对，未指定窗口时与工作进程一致', () {
    summary.writeAsStringSync('id,status\nold,completed\n');
    expect(check(64000), isNull);
    for (final window in [null, 64000]) {
      final effective = EvalProfiles(endpoint, window: window).effectiveWindow;
      writeTurns([
        {'responseModel': 'other-route'},
        {'configuredModel': endpoint.model, 'effectiveWindow': effective},
      ]);
      expect(check(window), isNull);
      expect(check(effective), isNull);
      expect(check(window == null ? 64000 : null), 'GUGA_EVAL_WINDOW');
    }
  });

  test('同一配置逐轮保留接口调低的窗口，续跑不能把反馈值当成新配置', () async {
    for (final window in [null, 64000]) {
      final profiles = EvalProfiles(endpoint, window: window);
      final configured = window ?? 32000;
      final initial = profiles.windowRecord;
      expect(initial, {'effectiveWindow': configured});
      final adapter = profiles.adapterFor(endpoint)..reportedWindow(16000);
      await profiles.remember(endpoint, adapter);
      expect(profiles.windowRecord, initial);
      adapter.confirmWindow(16000);
      await profiles.remember(endpoint, adapter);
      expect(profiles.adapterFor(endpoint).feedbackWindow, 16000);
      final reduced = profiles.windowRecord;
      expect(reduced, {
        'configuredWindow': configured,
        'effectiveWindow': 16000,
      });
      expect(initial, {'effectiveWindow': configured});
      expect(EvalProfiles(endpoint, window: window).windowRecord, initial);
      for (final history in [
        [reduced],
        [initial, reduced],
      ]) {
        writeTurns(history);
        expect(check(window), isNull);
        expect(check(configured), isNull);
        expect(check(16000), 'GUGA_EVAL_WINDOW');
        expect(check(window == null ? 64000 : null), 'GUGA_EVAL_WINDOW');
      }
    }
  });

  test('记录了原窗口时必须有有效范围内的整数实际窗口', () {
    for (final invalid in [
      {'configuredWindow': 64000},
      {'configuredWindow': null, 'effectiveWindow': 64000},
      {'configuredWindow': '64000', 'effectiveWindow': 32000},
      for (final value in [null, '', 1023, 64001, 16000.5, '16000'])
        {'configuredWindow': 64000, 'effectiveWindow': value},
    ]) {
      writeTurns([invalid]);
      expect(check(64000), 'GUGA_EVAL_WINDOW', reason: '$invalid');
    }
    writeTurns([
      {'configuredWindow': 64000, 'effectiveWindow': 1024},
    ]);
    expect(check(64000), isNull);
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
      (
        {'configuredWindow': 64000, 'effectiveWindow': 32000},
        null,
        2,
        'GUGA_EVAL_WINDOW',
      ),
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
