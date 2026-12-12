import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

class UpdateCancelled implements Exception {}

/// 保留真实 HTTP 状态码，调用者不必解析异常文案。
class UpdateHttpException extends HttpException {
  UpdateHttpException(this.statusCode) : super('HTTP $statusCode');
  final int statusCode;
}

class DownloadCancel {
  bool cancelled = false;
  final Set<void Function()> _listeners = {};
  void cancel() {
    cancelled = true;
    for (final listener in _listeners.toList()) {
      listener();
    }
  }

  void check() {
    if (cancelled) throw UpdateCancelled();
  }
}

typedef UpdateDownload =
    Future<Uint8List> Function(
      Uri uri, {
      required int limit,
      required Duration timeout,
      DownloadCancel? cancel,
      void Function(int)? progress,
    });

/// 不带 Cookie 或凭据，大小限制按解压后的实际响应计算。
Future<Uint8List> downloadUpdate(
  Uri uri, {
  required int limit,
  required Duration timeout,
  DownloadCancel? cancel,
  void Function(int)? progress,
  String? accept,
}) {
  final bytes = BytesBuilder(copy: false);
  return _fetch(
    uri,
    limit: limit,
    timeout: timeout,
    cancel: cancel,
    progress: progress,
    accept: accept,
    onChunk: bytes.add,
  ).then((_) => bytes.takeBytes());
}

/// 和 [downloadUpdate] 同样的 HTTPS、跳转与大小限制，但边下边写进 [file]，
/// 适合几十 MB 的安装包。任何失败都会删掉写了一半的文件。
/// [idle] 内收不到新数据就按超时处理，总时长另由 [timeout] 限制。
Future<void> downloadUpdateToFile(
  Uri uri,
  File file, {
  required int limit,
  required Duration timeout,
  Duration idle = const Duration(seconds: 30),
  DownloadCancel? cancel,
  void Function(int received, int? total)? progress,
  void Function(List<int> chunk)? onChunk,
}) async {
  await file.parent.create(recursive: true);
  final sink = file.openWrite();
  int? total;
  var ok = false;
  try {
    await _fetch(
      uri,
      limit: limit,
      timeout: timeout,
      idle: idle,
      cancel: cancel,
      total: (n) => total = n,
      progress: (n) => progress?.call(n, total),
      onChunk: (chunk) {
        sink.add(chunk);
        onChunk?.call(chunk);
      },
    );
    await sink.flush();
    ok = true;
  } finally {
    await sink.close().catchError((_) {});
    if (!ok) await file.delete().catchError((_) => file);
  }
}

Future<void> _fetch(
  Uri uri, {
  required int limit,
  required Duration timeout,
  required void Function(List<int>) onChunk,
  Duration? idle,
  DownloadCancel? cancel,
  void Function(int)? progress,
  void Function(int?)? total,
  String? accept,
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  void abort() => client.close(force: true);
  cancel?._listeners.add(abort);
  try {
    return await (() async {
      var target = uri;
      for (var redirects = 0; redirects <= 5; redirects++) {
        cancel?.check();
        if (target.scheme != 'https' ||
            target.userInfo.isNotEmpty ||
            target.host.isEmpty) {
          throw const FormatException('更新地址必须使用 HTTPS');
        }
        final request = await client.getUrl(target);
        request.followRedirects = false;
        request.headers.set(HttpHeaders.userAgentHeader, 'guga-schedule');
        if (accept != null) {
          request.headers.set(HttpHeaders.acceptHeader, accept);
        }
        final response = await request.close();
        if ([301, 302, 303, 307, 308].contains(response.statusCode)) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          if (location == null || redirects == 5) {
            throw const HttpException('更新地址跳转过多');
          }
          target = target.resolve(location);
          // 取消跳转响应，避免读取没有大小限制的响应体。
          final subscription = response.listen((_) {});
          await subscription.cancel();
          continue;
        }
        if (response.statusCode != 200) {
          throw UpdateHttpException(response.statusCode);
        }
        final length = response.contentLength;
        if (length > limit) {
          throw const FormatException('更新资源超过大小限制');
        }
        total?.call(length > 0 ? length : null);
        var received = 0;
        final Stream<List<int>> body = idle == null
            ? response
            : response.timeout(idle);
        await for (final chunk in body) {
          cancel?.check();
          if (received + chunk.length > limit) {
            throw const FormatException('更新资源超过大小限制');
          }
          received += chunk.length;
          onChunk(chunk);
          progress?.call(received);
        }
        return;
      }
      throw const HttpException('更新地址跳转过多');
    })().timeout(timeout);
  } finally {
    cancel?._listeners.remove(abort);
    client.close(force: true);
  }
}
