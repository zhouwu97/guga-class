import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'eval_csv.dart';

const requiredSettings = [
  'GUGA_EVAL_BASE_URL',
  'GUGA_EVAL_API_KEY',
  'GUGA_EVAL_MODEL',
];

int? evalWindow(String? value) {
  if (value == null) return null;
  final window = int.tryParse(value, radix: 10);
  if (window == null || window < 1024 || window > 10000000) {
    throw const FormatException(
      'GUGA_EVAL_WINDOW 须为已核实的 1024 至 10000000 之间的整数',
    );
  }
  return window;
}

int evalMcpPadKB(String? value) {
  if (value == null || value == '0') return 0;
  final kb = int.tryParse(value, radix: 10);
  if (kb == null || kb < 20 || kb > 64) {
    throw const FormatException('GUGA_EVAL_MCP_PAD 仅接受 0 或 20 至 64 的整数（KiB）');
  }
  return kb;
}

String _safeLine(String line) {
  for (final name in requiredSettings.take(2)) {
    final value = Platform.environment[name];
    if (value != null && value.isNotEmpty) line = line.replaceAll(value, '***');
  }
  return line;
}

Future<int> _worker(
  Map<String, String> environment, {
  String? prefix,
  bool assets = true,
  void Function(String)? onLine,
  void Function(Process)? onStart,
}) async {
  final process = await Process.start(
    'flutter',
    [
      'test',
      '--no-pub',
      '--reporter',
      'expanded',
      if (!assets) '--no-test-assets',
      '--dart-define=GUGA_EDITION=full',
      '--dart-define=GUGA_HYBRID_SKILLS=${environment["GUGA_EVAL_SKILLS"] == "B"}',
      if (Platform.environment['CJK_FONT'] case final font?)
        '--dart-define=CJK_FONT=$font',
      if (Platform.environment['SYMBOL_FONT'] case final font?)
        '--dart-define=SYMBOL_FONT=$font',
      'tool/eval_worker_test.dart',
    ],
    runInShell: Platform.isWindows,
    environment: environment,
  );
  onStart?.call(process);
  Future<void> pipe(Stream<List<int>> stream, IOSink sink) async {
    await for (final line
        in stream.transform(utf8.decoder).transform(const LineSplitter())) {
      final safe = _safeLine(line);
      onLine?.call(safe);
      sink.writeln(prefix == null ? safe : '$prefix $safe');
    }
  }

  final pumps = [pipe(process.stdout, stdout), pipe(process.stderr, stderr)];
  final status = await process.exitCode;
  await Future.wait(pumps);
  return status;
}

Future<void> _stop(Process process) async {
  if (Platform.isWindows) {
    await Process.run('taskkill', [
      '/PID',
      '${process.pid}',
      '/T',
      '/F',
    ], runInShell: true);
  } else {
    process.kill();
  }
}

Map<String, List<List<String>>> _summary(File file) {
  if (!file.existsSync()) return {};
  final rows = evalCsvRows(file.readAsStringSync()).toList();
  if (rows.isEmpty || rows.first.first != 'id') {
    throw const FormatException('summary.csv 表头无效');
  }
  final map = <String, List<List<String>>>{};
  for (final row in rows.skip(1)) {
    if (row.isNotEmpty && row.first.isNotEmpty) {
      map.putIfAbsent(row.first, () => []).add(row);
    }
  }
  return map;
}

bool _done(List<String> row, List<String> header) {
  final index = header.indexOf('status');
  final status = index < 0 ? '' : row.elementAtOrNull(index) ?? '';
  return status.isEmpty || status == 'completed';
}

Future<int> _parallel({
  required File input,
  required Directory out,
  required bool resume,
  required int count,
  required Map<String, String> baseEnv,
}) async {
  final rows = evalCsvRows(
    input.readAsStringSync().replaceFirst(RegExp('^\uFEFF'), ''),
  ).toList();
  evalCases(rows, {});
  final header = rows.first;
  final idColumn = header.indexOf('id');
  out.createSync(recursive: true);
  final summary = File('${out.path}/summary.csv');
  final old = resume ? _summary(summary) : <String, List<List<String>>>{};
  final oldHeader = resume && summary.existsSync()
      ? evalCsvRows(summary.readAsStringSync()).first
      : <String>[];
  final pending = rows.skip(1).where((row) {
    final entries = old[row[idColumn]];
    return entries == null || !_done(entries.last, oldHeader);
  }).toList();
  final temporary = Directory(
    '${out.path}/.eval-shards-${DateTime.now().microsecondsSinceEpoch}',
  )..createSync();
  final prepared = Directory('${temporary.path}/prepare')..createSync();
  final common = {
    ...baseEnv,
    'GUGA_EVAL_INPUT': input.absolute.path,
    'GUGA_EVAL_REPLAY': 'false',
  };
  final warm = await _worker({
    ...common,
    'GUGA_EVAL_PROBE_STAGE': pending.isEmpty ? 'skip' : 'start',
    'GUGA_EVAL_PROBE_OUT': out.absolute.path,
    'GUGA_EVAL_PROBE_RESUME': resume.toString(),
    'GUGA_EVAL_OUT': prepared.absolute.path,
    'GUGA_EVAL_RESUME': 'false',
    'GUGA_EVAL_METRICS_ONLY': 'true',
  }, prefix: '[准备]');
  if (warm != 0) return warm;
  final jobs = <Process>[];
  final tasks = <Future<int>>[];
  final dirs = <Directory>[];
  String? fatal;
  final stopping = <Future<void>>[];
  final shards = List.generate(count, (_) => <List<String>>[]);
  for (final (i, row) in pending.indexed) {
    shards[i % count].add(row);
  }
  for (var i = 0; i < count; i++) {
    final dir = Directory('${temporary.path}/shard-${i + 1}')..createSync();
    dirs.add(dir);
    final csv = File('${dir.path}/input.csv')
      ..writeAsStringSync([header, ...shards[i]].map(evalCsvRow).join('\r\n'));
    if (shards[i].isEmpty) continue;
    final label = '[${i + 1}/$count]';
    tasks.add(
      _worker(
        {
          ...common,
          'GUGA_EVAL_INPUT': csv.absolute.path,
          'GUGA_EVAL_OUT': dir.absolute.path,
          'GUGA_EVAL_RESUME': 'false',
          'GUGA_EVAL_SHARD': 'true',
        },
        prefix: label,
        assets: false,
        onStart: (p) {
          jobs.add(p);
          if (fatal != null) stopping.add(_stop(p));
        },
        onLine: (line) {
          final at = line.indexOf('GUGA_EVAL_FATAL:');
          if (at >= 0 && fatal == null) {
            fatal = line.substring(at + 'GUGA_EVAL_FATAL:'.length).trim();
            for (final p in jobs) {
              stopping.add(_stop(p));
            }
          }
        },
      ),
    );
  }
  final codes = await Future.wait(tasks);
  await Future.wait(stopping);
  final merged = <String, List<List<String>>>{
    for (final e in old.entries) e.key: [...e.value],
  };
  List<String>? newHeader;
  for (final dir in dirs) {
    final file = File('${dir.path}/summary.csv');
    if (!file.existsSync()) continue;
    final data = evalCsvRows(file.readAsStringSync()).toList();
    if (data.isEmpty) continue;
    newHeader ??= data.first;
    final group = _summary(file);
    for (final e in group.entries) {
      merged.putIfAbsent(e.key, () => []).addAll(e.value);
      // 失败题也保留已经完成的前置轮次。
      final id = e.key;
      final matches = RegExp(
        '^${RegExp.escape(id)}(?:\\.md(?:\\..*\\.md)?|-[0-9]+(?:-before|-after)?\\.png)\$',
      );
      for (final item in dir.listSync().whereType<File>()) {
        final name = item.uri.pathSegments.last;
        if (matches.hasMatch(name)) item.copySync('${out.path}/$name');
      }
    }
  }
  final finalHeader =
      newHeader ??
      (oldHeader.isNotEmpty
          ? oldHeader
          : evalCsvRows(
              File('${prepared.path}/summary.csv').readAsStringSync(),
            ).first);
  if (oldHeader.isNotEmpty &&
      (oldHeader.length > finalHeader.length ||
          !oldHeader.asMap().entries.every(
            (e) => e.value == finalHeader[e.key],
          ))) {
    throw const FormatException('summary.csv 表头不兼容');
  }
  summary.writeAsStringSync('${finalHeader.join(',')}\r\n');
  for (final row in rows.skip(1)) {
    for (final record in merged[row[idColumn]] ?? <List<String>>[]) {
      summary.writeAsStringSync(
        '${evalCsvRow(record)}\r\n',
        mode: FileMode.append,
      );
    }
  }
  final metricStatus = await _worker(
    {
      ...common,
      'GUGA_EVAL_PROBE_STAGE': pending.isEmpty ? 'reuse' : 'finish',
      'GUGA_EVAL_OUT': out.absolute.path,
      'GUGA_EVAL_RESUME': 'true',
      'GUGA_EVAL_METRICS_ONLY': 'true',
    },
    prefix: '[汇总]',
    assets: false,
  );
  final done = rows.skip(1).where((row) {
    final records = merged[row[idColumn]];
    return records != null && _done(records.last, finalHeader);
  }).length;
  if (metricStatus == 0) {
    if (temporary.absolute.parent.path != out.absolute.path) {
      throw StateError('分片目录不在输出目录内');
    }
    temporary.deleteSync(recursive: true);
  }
  if (fatal != null) {
    final hint = fatal!.contains('402') ? '补充余额后' : '修正配置后';
    stderr.writeln('$fatal，已完成 $done/${rows.length - 1}，$hint 用 --resume 继续');
    return 1;
  }
  return metricStatus != 0
      ? metricStatus
      : codes.any((code) => code != 0)
      ? 1
      : 0;
}

// 旧版手册默认 A。续跑复用已完成题，还要核对全部尝试中有实录的配置。
String? evalConfigConflict(
  Directory out,
  String variant, {
  ({String model, int? window})? resume,
}) {
  const skills = 'GUGA_EVAL_SKILLS';
  final metrics = File('${out.path}/metrics.md');
  if (metrics.existsSync()) {
    final old = RegExp(
      r'^skillsVariant=(\w+)',
      multiLine: true,
    ).firstMatch(metrics.readAsStringSync())?.group(1);
    if ((old ?? 'A') != variant) return skills;
  }
  // 上次运行可能在汇总前退出，或只保留了 summary.csv。
  final summary = File('${out.path}/summary.csv');
  if (!summary.existsSync()) return null;
  final rows = evalCsvRows(summary.readAsStringSync()).iterator;
  if (!rows.moveNext()) return null;
  final column = rows.current.indexOf('turns');
  while (rows.moveNext()) {
    final value = column < 0 ? '' : rows.current.elementAtOrNull(column) ?? '';
    if (value.isEmpty) {
      if (variant != 'A') return skills;
      continue;
    }
    final turns = jsonDecode(value);
    if (turns is! List) return skills;
    for (final row in turns) {
      if (row is! Map || (row['skillsVariant'] ?? 'A') != variant) {
        return skills;
      }
      if (resume == null) continue;
      final model = row['configuredModel'];
      if (model != null && model != '' && model != resume.model) {
        return 'GUGA_EVAL_MODEL';
      }
      // 旧版仅记录实际窗口，当时它就是原配置。未核实按工作进程默认的 32K 比对。
      final effective = row['effectiveWindow'];
      final hasConfigured = row.containsKey('configuredWindow');
      if (!hasConfigured && (effective == null || effective == '')) continue;
      final configured = hasConfigured ? row['configuredWindow'] : effective;
      if (configured is! int ||
          configured != (resume.window ?? 32000) ||
          effective is! int ||
          effective < 1024 ||
          effective > configured) {
        return 'GUGA_EVAL_WINDOW';
      }
    }
  }
  return null;
}

// 并发分片可能在写出总目录的 metrics 和 summary 前中断。
bool _claimVariant(Directory out, String variant) {
  out.createSync(recursive: true);
  final marker = File('${out.path}/.skillsVariant');
  try {
    marker.createSync(exclusive: true);
  } on PathExistsException {
    return marker.readAsStringSync().trim() == variant;
  }
  marker.writeAsStringSync(variant, flush: true);
  return true;
}

Future<void> main(List<String> args) async {
  final env = Platform.environment;
  var effort = 'low';
  var concurrency = 1;
  int? timeout;
  final positional = <String>[];
  var resume = false;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '--effort') {
      if (++i >= args.length ||
          !const {
            'none',
            'low',
            'medium',
            'high',
            'xhigh',
            'max',
          }.contains(args[i])) {
        stderr.writeln('--effort 需要 none、low、medium、high、xhigh 或 max');
        exitCode = 64;
        return;
      }
      effort = args[i];
      continue;
    }
    if (arg == '--resume') {
      resume = true;
      continue;
    }
    if (arg == '--concurrency' || arg == '--model-timeout') {
      if (++i >= args.length) {
        stderr.writeln('$arg 需要正整数');
        exitCode = 64;
        return;
      }
      final value = int.tryParse(args[i]);
      if (value == null || value < 1) {
        stderr.writeln('$arg 需要正整数');
        exitCode = 64;
        return;
      }
      if (arg == '--concurrency') {
        concurrency = value;
      } else {
        timeout = value;
      }
      continue;
    }
    positional.add(arg);
  }
  args = positional;
  final replay = args.firstOrNull == '--replay';
  if (replay &&
      (args.length != 3 ||
          !Directory(args[1]).existsSync() ||
          Directory(args[1]).absolute.path ==
              Directory(args[2]).absolute.path ||
          concurrency != 1)) {
    stderr.writeln('用法 dart tool/eval_run.dart --replay 回复目录 另一个输出目录');
    exitCode = 64;
    return;
  }
  final missing = requiredSettings.where(
    (k) => env[k]?.trim().isNotEmpty != true,
  );
  if (!replay && missing.isNotEmpty) {
    stderr.writeln('缺少环境变量 ${missing.join("、")}');
    exitCode = 64;
    return;
  }
  // 旧命令的 v2 位置参数只为兼容现有脚本，工作进程没有模式参数。
  if (args.isEmpty ||
      args.length > 3 ||
      (!replay && args.length > 1 && args[1] != 'v2') ||
      !replay && !File(args.first).existsSync()) {
    stderr.writeln(
      '用法 dart tool/eval_run.dart [--resume] [--effort 档位] [--concurrency N] [--model-timeout 秒] 输入.csv [v2 输出目录]',
    );
    exitCode = 64;
    return;
  }
  int? window;
  if (!replay) {
    final baseline = env['GUGA_EVAL_BASELINE_EXTRA'];
    if (baseline != null && (int.tryParse(baseline) ?? -1) < 0) {
      stderr.writeln('GUGA_EVAL_BASELINE_EXTRA 需要非负整数');
      exitCode = 64;
      return;
    }
    try {
      evalMcpPadKB(env['GUGA_EVAL_MCP_PAD']);
      window = evalWindow(env['GUGA_EVAL_WINDOW']);
    } on FormatException catch (e) {
      stderr.writeln(e.message);
      exitCode = 64;
      return;
    }
    final url = Uri.tryParse(env[requiredSettings.first]!.trim());
    if (url == null ||
        !{'http', 'https'}.contains(url.scheme) ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty) {
      stderr.writeln('GUGA_EVAL_BASE_URL 无效');
      exitCode = 64;
      return;
    }
  }
  final out = Directory(args.elementAtOrNull(2) ?? 'build/eval-v2').absolute;
  final priorMetrics = File('${out.path}/metrics.md');
  final variant = env['GUGA_EVAL_SKILLS'] ?? 'A';
  if (!replay && !const {'A', 'B'}.contains(variant)) {
    stderr.writeln('GUGA_EVAL_SKILLS 仅接受 A 或 B');
    exitCode = 64;
    return;
  }
  if (resume && !replay && priorMetrics.existsSync()) {
    final old = RegExp(
      r'^effort=(\w+)',
      multiLine: true,
    ).firstMatch(priorMetrics.readAsStringSync())?.group(1);
    if (old != null && old != effort) {
      stderr.writeln('续跑的 --effort 与原记录不一致');
      exitCode = 64;
      return;
    }
  }
  final common = <String, String>{
    'GUGA_EVAL_SKILLS': variant,
    'GUGA_EVAL_EFFORT': effort,
    if (replay)
      for (final name in requiredSettings) name: '',
    'GUGA_EVAL_REPLAY': replay.toString(),
    'GUGA_EVAL_RESUME': resume.toString(),
    'GUGA_EVAL_INPUT': replay
        ? Directory(args[1]).absolute.path
        : File(args.first).absolute.path,
    'GUGA_EVAL_OUT': out.path,
    'GUGA_EVAL_MODEL_TIMEOUT': timeout?.toString() ?? '',
    'GUGA_EVAL_SHARD': 'false',
    'GUGA_EVAL_PROBE_STAGE': 'both',
    'GUGA_EVAL_METRICS_ONLY': 'false',
  };
  try {
    if (!replay) {
      final conflict = evalConfigConflict(
        out,
        variant,
        resume: resume
            ? (model: _safeLine(env['GUGA_EVAL_MODEL']!), window: window)
            : null,
      );
      if (conflict != null || !_claimVariant(out, variant)) {
        stderr.writeln('输出目录与 ${conflict ?? 'GUGA_EVAL_SKILLS'} 档位不一致，请分目录评测');
        exitCode = 64;
        return;
      }
    }
    exitCode = concurrency == 1
        ? await _worker(common)
        : await _parallel(
            input: File(args.first),
            out: out,
            resume: resume,
            count: concurrency,
            baseEnv: common,
          );
  } on Object catch (e) {
    stderr.writeln(_safeLine('评测失败：$e'));
    exitCode = 1;
  }
}
