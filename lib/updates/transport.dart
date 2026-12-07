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
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response) {
          cancel?.check();
          if (bytes.length + chunk.length > limit) {
            throw const FormatException('更新资源超过大小限制');
          }
          bytes.add(chunk);
          progress?.call(bytes.length);
        }
        return bytes.takeBytes();
      }
      throw const HttpException('更新地址跳转过多');
    })().timeout(timeout);
  } finally {
    cancel?._listeners.remove(abort);
    client.close(force: true);
  }
}
