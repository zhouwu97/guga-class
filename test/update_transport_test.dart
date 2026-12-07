import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/updates/transport.dart';
import 'package:guga_schedule/updates/app_release.dart';
import 'package:guga_schedule/app_info.dart';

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
        () => fetchLatestRelease(),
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
        () => fetchLatestRelease(),
        createHttpClient: (_) => failure,
      ),
      throwsA(isA<HttpException>()),
    );
    final proxy = Client([])
      ..failure = const HttpException('proxy error contains HTTP 404');
    await expectLater(
      HttpOverrides.runZoned(
        () => fetchLatestRelease(),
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
        () => fetchLatestRelease(),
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
