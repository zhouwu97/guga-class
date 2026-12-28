import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import '../../ai_endpoint.dart';
import 'public_page.dart';
import 'web_search.dart';

/// 只在内存中复用下载。即使之前读过此地址，每条消息仍须独立授权。
abstract final class FigureImages {
  static const _limit = 8;
  static final _cache = <String, Uint8List>{};
  static final _loading = <String, Future<Uint8List>>{};
  static final _waiting = Queue<Completer<void>>();
  static int _available = 3;

  static Future<Uint8List> load(
    String url, {
    required Set<String> approved,
    bool temporary = false,
    bool Function()? active,
  }) {
    if (!aiBuiltinEnabled || !approved.contains(url) || !_valid(url)) {
      return Future.error(const AiEndpointException('未获准读取这张图片'));
    }
    if (temporary) return _read(url, temporary: true, active: active);
    final saved = _cache.remove(url);
    if (saved != null) return Future.value(_cache[url] = saved);
    return _loading.putIfAbsent(url, () => _read(url));
  }

  /// 长轮播可能同时挂载多张图片。只允许三个请求并行，失败不缓存。
  static Future<Uint8List> _read(
    String url, {
    bool temporary = false,
    bool Function()? active,
  }) async {
    if (_available == 0) {
      final ready = Completer<void>();
      _waiting.add(ready);
      await ready.future;
    } else {
      _available--;
    }
    try {
      final bytes = await PublicPageReader().image(
        Uri.parse(url),
        active: active,
      );
      if (temporary) return bytes;
      if (_cache.length >= _limit) _cache.remove(_cache.keys.first);
      return _cache[url] = bytes;
    } finally {
      if (!temporary) _loading.remove(url);
      if (_waiting.isEmpty) {
        _available++;
      } else {
        _waiting.removeFirst().complete();
      }
    }
  }

  static bool _valid(String url) => SearchSource.read({'url': url}) != null;

  /// 消息里记录的地址。旧消息、导入和粘贴的内容没有这个字段，不加载图片。
  static Set<String> approved(Object? saved) => {
    if (aiBuiltinEnabled && saved is List)
      for (final v in saved.take(40))
        if (v is String && _valid(v)) v,
  };
}
