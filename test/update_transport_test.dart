import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/updates/transport.dart';
import 'package:guga_schedule/updates/app_release.dart';
import 'package:guga_schedule/app_info.dart';
import 'package:guga_schedule/updates/app_install.dart';

class Headers implements HttpHeaders {
  Headers([this.location]);
  final String? location;
  final values = <String, Object>{};
  @override
  String? value(String name) =>
      name == HttpHeaders.locationHeader ? location : null;
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name] = value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class Response extends Stream<List<int>> implements HttpClientResponse {
  Response(this.statusCode, {String? location, this.chunks = const []})
    : headers = Headers(location);
  @override
  final int statusCode;
  @override
  final HttpHeaders headers;
  final List<List<int>> chunks;
  @override
  int get contentLength => -1;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.fromIterable(chunks).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class Request implements HttpClientRequest {
  Request(this.response);
  final Response response;
  @override
  bool followRedirects = true;
  @override
  final HttpHeaders headers = Headers();
  @override
  Future<HttpClientResponse> close() async => response;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class Client implements HttpClient {
  Client(this.responses);
  final List<Response> responses;
  final targets = <Uri>[];
  final requests = <Request>[];
  bool closed = false;
  Object? failure;
  @override
  Duration? connectionTimeout;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    if (failure != null) throw failure!;
    targets.add(url);
    final request = Request(responses.removeAt(0));
    requests.add(request);
    return request;
  }

  @override
  void close({bool force = false}) {
    closed = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('App 检查发送 GitHub Accept，只有真实 404 表示没有 Release', () async {
    final client = Client([Response(404)]);
    expect(
      await HttpOverrides.runZoned(
        () => fetchGithubRelease(),
        createHttpClient: (_) => client,
      ),
      isNull,
    );
    expect(
      (client.requests.single.headers as Headers).values[HttpHeaders
          .acceptHeader],
      'application/vnd.github+json',
    );
    final failure = Client([Response(500)]);
    await expectLater(
      HttpOverrides.runZoned(
        () => fetchGithubRelease(),
        createHttpClient: (_) => failure,
      ),
      throwsA(isA<HttpException>()),
    );
    final proxy = Client([])
      ..failure = const HttpException('proxy error contains HTTP 404');
    await expectLater(
      HttpOverrides.runZoned(
        () => fetchGithubRelease(),
        createHttpClient: (_) => proxy,
      ),
      throwsA(isA<HttpException>()),
    );
  });
  test('App 检查只认版本号最高的正式 App 标签，并取完整版安装包大小', () async {
    Map<String, Object?> release(
      String tag, {
      bool pre = false,
      bool draft = false,
      List<(String, int)> apks = const [],
    }) => {
      'tag_name': tag,
      'prerelease': pre,
      'draft': draft,
      'html_url': 'https://github.com/zhouwu97/guga-class/releases/tag/$tag',
      'body': '说明 $tag',
      'published_at': '2026-12-01T00:00:00Z',
      'assets': [
        for (final (name, size) in apks)
          {
            'name': name,
            'size': size,
            'browser_download_url': 'https://dl.invalid/$name',
          },
      ],
    };
    Future<Release?> fetch(List<Map<String, Object?>> list) {
      final client = Client([
        Response(200, chunks: [utf8.encode(jsonEncode(list))]),
      ]);
      return HttpOverrides.runZoned(
        () => fetchGithubRelease(),
        createHttpClient: (_) => client,
      );
    }

    final r = await fetch([
      release('adapter-stable-v1', apks: [('x.apk', 1)]),
      release('v1.3.0-beta.1'),
      release('v1.4.0', pre: true),
      release('v1.5.0', draft: true),
      release(
        'v1.2.0',
        apks: [
          ('guga-1.2.0-2-store-arm64.apk', 10),
          ('guga-1.2.0-2-full-universal.apk', 30),
          ('guga-1.2.0-2-full-arm64.apk', 20),
        ],
      ),
      release('v1.10.0-x'),
      release('1.1.9'),
    ]);
    expect(r?.version, '1.2.0');
    expect(r?.url, endsWith('/tag/v1.2.0'));
    expect(r?.notes, '说明 v1.2.0');
    expect(r?.size, 20);
    expect(r?.download, 'https://dl.invalid/guga-1.2.0-2-full-arm64.apk');
    expect((await fetch([release('v1.3.0')]))?.download, isNull);
    expect(await fetch([release('adapter-stable-v1')]), isNull);
    expect(await fetch([]), isNull);
  });

  group('Gitee 优先', () {
    Map<String, Object?> gitee(String tag, {List<String> files = const []}) => {
      'tag_name': tag,
      'prerelease': false,
      'name': '咕嘎课程表 $tag',
      'body': '说明 $tag',
      'created_at': '2026-12-01T08:00:00+08:00',
      'assets': [
        for (final name in files)
          {
            'name': name,
            'browser_download_url':
                'https://gitee.com/chunhezi/guga-class/releases/download/$tag/$name',
          },
        {
          'name': '$tag.zip',
          'browser_download_url': 'https://gitee.com/x/archive/$tag.zip',
        },
      ],
    };
    Response json(Object body) =>
        Response(200, chunks: [utf8.encode(jsonEncode(body))]);

    test('解析 Gitee Release：没有大小，拼出页面地址并带上校验清单', () async {
      final client = Client([
        json([
          gitee('v1.1.0'),
          gitee(
            'v1.2.0',
            files: [
              'guga-1.2.0-3-full-universal.apk',
              'guga-1.2.0-3-full-arm64.apk',
              'SHA256SUMS.txt',
            ],
          ),
        ]),
      ]);
      final r = await HttpOverrides.runZoned(
        () => fetchLatestRelease(),
        createHttpClient: (_) => client,
      );
      expect(client.targets.single.host, 'gitee.com');
      expect(r?.source, 'Gitee');
      expect(r?.version, '1.2.0');
      expect(r?.size, isNull);
      expect(r?.date, DateTime.utc(2026, 12, 1).toLocal());
      expect(
        r?.url,
        'https://gitee.com/chunhezi/guga-class/releases/tag/v1.2.0',
      );
      expect(r?.download, endsWith('/guga-1.2.0-3-full-arm64.apk'));
      expect(r?.sums, endsWith('/SHA256SUMS.txt'));
    });

    test('镜像只有源码、其他版本的包或缺校验清单时，用 GitHub 同版完整版', () async {
      const apk = 'guga-2.0.6-2021-full-arm64.apk';
      const sums = 'SHA256SUMS.txt';
      for (final files in [
        <String>[],
        ['guga-watch-1.0.0.apk', 'guga-2.0.6-2021-store-arm64.apk', sums],
        [apk],
      ]) {
        final client = Client([
          json([gitee('v2.0.6', files: files)]),
          json([
            {
              'tag_name': 'v2.0.6',
              'html_url': 'https://github.com/$githubRepo/releases/tag/v2.0.6',
              'assets': [
                for (final name in [apk, sums])
                  {
                    'name': name,
                    'browser_download_url':
                        'https://github.com/$githubRepo/releases/download/v2.0.6/$name',
                  },
              ],
            },
          ]),
        ]);
        final r = await HttpOverrides.runZoned(
          () => fetchLatestRelease(),
          createHttpClient: (_) => client,
        );
        expect(r?.source, 'GitHub');
        expect(r?.download, endsWith('/$apk'));
        expect(r?.sums, endsWith('/$sums'));
      }
    });

    test('GitHub 不可用时保留发布页，不把手表包装到手机', () async {
      final client = Client([
        json([
          gitee('v2.0.6', files: ['guga-watch-1.0.0.apk', 'SHA256SUMS.txt']),
        ]),
        Response(502),
      ]);
      final r = await HttpOverrides.runZoned(
        () => fetchLatestRelease(),
        createHttpClient: (_) => client,
      );
      expect(r?.url, endsWith('/tag/v2.0.6'));
      expect(r?.download, isNull);
    });

    test('Gitee 出错或没有 App 版本时退回 GitHub', () async {
      for (final first in [
        Response(500),
        json([gitee('adapter-stable-v1')]),
      ]) {
        final client = Client([
          first,
          json([
            {
              'tag_name': 'v2.0.0',
              'html_url':
                  'https://github.com/zhouwu97/guga-class/releases/tag/v2.0.0',
              'assets': [],
            },
          ]),
        ]);
        final r = await HttpOverrides.runZoned(
          () => fetchLatestRelease(),
          createHttpClient: (_) => client,
        );
        expect(client.targets.map((u) => u.host), [
          'gitee.com',
          'api.github.com',
        ]);
        expect(r?.source, 'GitHub');
        expect(r?.version, '2.0.0');
      }
    });

    test('两边都失败时抛出错误，取消不会退回 GitHub', () async {
      await expectLater(
        HttpOverrides.runZoned(
          () => fetchLatestRelease(),
          createHttpClient: (_) => Client([Response(500), Response(502)]),
        ),
        throwsA(isA<HttpException>()),
      );
      final cancelled = Client([]);
      await expectLater(
        HttpOverrides.runZoned(
          () => fetchLatestRelease(cancel: DownloadCancel()..cancel()),
          createHttpClient: (_) => cancelled,
        ),
        throwsA(isA<UpdateCancelled>()),
      );
      expect(cancelled.targets, isEmpty);
    });
  });

  test('从 SHA256SUMS 找到对应文件的摘要', () {
    final a = 'A' * 64, b = 'b' * 64;
    final sums = '$a  guga-full-arm64.apk\r\n$b *guga-full-universal.apk\n';
    expect(checksumFor(sums, 'guga-full-arm64.apk'), 'a' * 64);
    expect(checksumFor(sums, 'guga-full-universal.apk'), b);
    expect(checksumFor(sums, 'other.apk'), isNull);
  });

  test('安装包文件名只接受安全的 .apk 名字', () {
    expect(
      apkFileName('https://x.invalid/d/guga-1.2.0-full-arm64.apk'),
      'guga-1.2.0-full-arm64.apk',
    );
    expect(apkFileName('https://x.invalid/d/..%2F..%2Fevil.apk'), 'update.apk');
    expect(apkFileName('https://x.invalid/d/setup.exe'), 'update.apk');
  });

  group('应用内下载安装包', () {
    late Directory temp;
    setUp(() async => temp = await Directory.systemTemp.createTemp('guga'));
    tearDown(() => temp.delete(recursive: true));
    const apk = [1, 2, 3, 4, 5];
    // sha256 of bytes 1..5
    const digest =
        '74f81fe167d99b4cb41d6d0ccda82278caee9f3e2f25d5e5a3936ff3dcec60d0';
    Release release({String? sums}) => (
      version: '9.0.0',
      url: 'https://gitee.com/x',
      notes: '',
      date: null,
      size: 5,
      download:
          'https://gitee.com/x/releases/download/v9.0.0/guga-full-arm64.apk',
      sums: sums,
      source: 'Gitee',
    );
    Future<File> download(Client client, Release r) => HttpOverrides.runZoned(
      () => downloadAppUpdate(r, directory: () async => temp),
      createHttpClient: (_) => client,
    );

    test('校验通过时写入 updates 目录，并汇报进度', () async {
      final client = Client([
        Response(200, chunks: [utf8.encode('$digest  guga-full-arm64.apk\n')]),
        Response(200, chunks: [apk.sublist(0, 2), apk.sublist(2)]),
      ]);
      final file = await download(client, release(sums: 'https://gitee.com/s'));
      expect(file.path, endsWith('updates/guga-full-arm64.apk'));
      expect(await file.readAsBytes(), apk);
    });

    test('摘要不符或清单缺这一行时拒绝，并删掉下载的文件', () async {
      final wrong = Client([
        Response(
          200,
          chunks: [utf8.encode('${'0' * 64}  guga-full-arm64.apk')],
        ),
        Response(200, chunks: [apk]),
      ]);
      await expectLater(
        download(wrong, release(sums: 'https://gitee.com/s')),
        throwsA(isA<InstallCheckFailed>()),
      );
      expect(
        File('${temp.path}/updates/guga-full-arm64.apk').existsSync(),
        isFalse,
      );
      final missing = Client([
        Response(200, chunks: [utf8.encode('$digest  other.apk')]),
      ]);
      await expectLater(
        download(missing, release(sums: 'https://gitee.com/s')),
        throwsA(isA<InstallCheckFailed>()),
      );
    });

    test('超过大小限制时删掉写了一半的文件', () async {
      final file = File('${temp.path}/part.apk');
      await expectLater(
        HttpOverrides.runZoned(
          () => downloadUpdateToFile(
            Uri.parse('https://x.invalid/a.apk'),
            file,
            limit: 4,
            timeout: const Duration(seconds: 1),
          ),
          createHttpClient: (_) => Client([
            Response(200, chunks: [apk.sublist(0, 3), apk.sublist(3)]),
          ]),
        ),
        throwsFormatException,
      );
      expect(file.existsSync(), isFalse);
    });
  });

  test('更新说明去掉 Markdown 记号和 GitHub 对比链接', () {
    expect(
      releaseNotesText(
        "## 更新内容\r\n\r\n- 修复 **沈理** 周次\n* 见 [说明](https://x)\n\n\n\n"
        '**Full Changelog**: https://github.com/a/b/compare/v1...v2',
      ),
      '更新内容\n\n• 修复 沈理 周次\n• 见 说明',
    );
  });

  test('app_info.dart 的版本号与 pubspec.yaml 一致', () {
    final version = RegExp(
      r'^version:\s*(\S+)',
      multiLine: true,
    ).firstMatch(File('pubspec.yaml').readAsStringSync())![1]!;
    expect(version, '$appVersion+$appBuild');
  });
  final uri = Uri.parse('https://source.invalid/index.json');
  Future<List<int>> run(
    Client client, {
    int limit = 10,
    DownloadCancel? cancel,
  }) => HttpOverrides.runZoned(
    () => downloadUpdate(
      uri,
      limit: limit,
      timeout: const Duration(seconds: 1),
      cancel: cancel,
    ),
    createHttpClient: (_) => client,
  );

  test('逐跳拒绝 HTTP，跳转响应不参与资源校验', () async {
    final client = Client([
      Response(302, location: 'http://mirror.invalid/index.json'),
    ]);
    await expectLater(run(client), throwsFormatException);
    expect(client.targets.length, 1);
    expect(client.closed, isTrue);
  });
  test('最多五次 HTTPS 跳转，拒绝第六次', () async {
    final client = Client(
      List.generate(6, (_) => Response(302, location: '/next')),
    );
    await expectLater(run(client), throwsA(isA<HttpException>()));
    expect(client.targets.length, 6);
    expect(client.closed, isTrue);
  });
  test('解压后的分块累计超过限制立即终止', () async {
    final client = Client([
      Response(
        200,
        chunks: [
          [1, 2, 3],
          [4, 5, 6],
        ],
      ),
    ]);
    await expectLater(run(client, limit: 5), throwsFormatException);
    expect(client.closed, isTrue);
  });
  test('HTTPS 镜像字节读取成功；取消不发请求', () async {
    final client = Client([
      Response(302, location: 'https://mirror.invalid/resource'),
      Response(
        200,
        chunks: [
          [1, 2],
          [3],
        ],
      ),
    ]);
    expect(await run(client), [1, 2, 3]);
    final cancelled = Client([]);
    await expectLater(
      run(cancelled, cancel: DownloadCancel()..cancel()),
      throwsA(isA<UpdateCancelled>()),
    );
    expect(cancelled.targets, isEmpty);
  });
}
