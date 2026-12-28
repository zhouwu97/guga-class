import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:html/dom.dart' show Document, Element, Text;
import 'package:html/parser.dart' as html;

import '../../ai_endpoint.dart';
import 'session.dart' show Data;
import 'table_rows.dart' show tableRows;
import 'web_search.dart';

const _unreadable = AiEndpointException('只能读取公开的 HTTPS 文字网页');
const _maxBytes = 512 * 1024;

/// 仅选择公网 IPv4，拒绝本地、保留、文档、组播以及过渡地址。
bool publicPageAddress(InternetAddress address) {
  if (address.type != InternetAddressType.IPv4) return false;
  final b = address.rawAddress;
  return switch (b[0]) {
    0 || 10 || 127 || >= 224 => false,
    100 when b[1] >= 64 && b[1] <= 127 => false,
    169 when b[1] == 254 => false,
    172 when b[1] >= 16 && b[1] <= 31 => false,
    192 when b[1] == 0 || b[1] == 168 || (b[1] == 88 && b[2] == 99) => false,
    198 when b[1] == 18 || b[1] == 19 || (b[1] == 51 && b[2] == 100) => false,
    203 when b[1] == 0 && b[2] == 113 => false,
    _ => true,
  };
}

/// 配图、表格与正文使用同一片可见内容，不从隐藏区域提取额外资料。
Element _article(Document document) {
  final root = document.body;
  if (root == null) throw _unreadable;
  for (final node in root.querySelectorAll(
    'script,style,iframe,object,embed,form,svg,template,noscript,nav,footer,[hidden],[inert],[aria-hidden=true]',
  )) {
    node.remove();
  }
  for (final node in root.querySelectorAll('[style]')) {
    final style = node.attributes['style']!.toLowerCase().replaceAll(
      RegExp(r'\s+'),
      '',
    );
    if (style.contains('display:none') || style.contains('visibility:hidden')) {
      node.remove();
    }
  }
  return root.querySelector('article,main') ?? root;
}

String pageText(String input, {required bool isHtml}) =>
    _pageText(input, isHtml ? _article(html.parse(input)) : null);

String _pageText(String text, Element? article) {
  if (article != null) {
    // 单元格和段落不能直接相连，否则两个数字可能拼成一个错误日期。
    for (final node in article.querySelectorAll(
      'p,div,li,tr,td,th,h1,h2,h3,h4,h5,h6,br,section',
    )) {
      node.append(Text(' '));
    }
    text = article.text;
  }
  final cleaned = text
      .replaceAll(RegExp(r'[\s\x00-\x1f\u202a-\u202e\u2066-\u2069]+'), ' ')
      .trim();
  if (cleaned.isEmpty) throw _unreadable;
  return String.fromCharCodes(cleaned.runes.take(32000));
}

typedef PageExtras = ({
  List<List<Data>> tables,
  List<({String url, String alt})> images,
});

// 路径段、下划线和连字符都可分词，不能把 silicon 里的 icon 当作图标。
final _decorativeImage = RegExp(
  r'(?:^|[^a-z0-9])(?:logo|icon|avatar|sprite|qrcode|blank|loading)(?:$|[^a-z0-9])',
);

/// 绝对地址先检查原文，避免 Uri 规范化时丢失用户信息或端口。
Uri? _resolve(Uri? base, String raw) {
  if (raw.isEmpty || raw.length > 2048 || raw.contains('\\')) return null;
  final uri = Uri.tryParse(raw);
  if (uri == null || !uri.hasScheme && base == null) return null;
  final url = uri.hasScheme
      ? raw
      : uri.hasAuthority
      ? 'https:$raw'
      : base!.resolveUri(uri).toString();
  return SearchSource.read({'url': url})?.uri.removeFragment();
}

/// srcset 的地址本身可能含逗号（如 data: 占位或裁剪参数）。
Iterable<String> _srcset(String? value) sync* {
  if (value == null) return;
  final token = RegExp(r'[^,\s]\S*');
  for (var start = 0; start < value.length;) {
    final match = token.allMatches(value, start).firstOrNull;
    if (match == null) return;
    final url = match[0]!;
    if (url.endsWith(',')) {
      yield url.substring(0, url.length - 1);
      start = match.end;
      continue;
    }
    final comma = value.indexOf(',', match.end);
    final descriptor = value
        .substring(match.end, comma < 0 ? null : comma)
        .trim();
    if (descriptor.isEmpty ||
        RegExp(
          r'^(?:[1-9]\d*w|(?:\d+(?:\.\d+)?|\.\d+)x)$',
        ).hasMatch(descriptor)) {
      yield url;
    }
    if (comma < 0) return;
    start = comma + 1;
  }
}

/// 供图解引用的规整表格和正文配图。合并单元格无法可靠对齐，整张跳过。
PageExtras pageExtras(String input, Uri base) {
  final root = html.parse(input);
  return _extras(root, _article(root), base);
}

PageExtras _extras(Document root, Element body, Uri base) {
  final tables = <List<Data>>[];
  final images = <({String url, String alt})>[];
  String tidy(String s) => s
      .replaceAll(RegExp(r'[\s\x00-\x1f\u202a-\u202e\u2066-\u2069]+'), ' ')
      .trim();
  bool merged(Element cell) => const [
    'colspan',
    'rowspan',
  ].any((k) => int.tryParse(cell.attributes[k] ?? '1') != 1);
  for (final table in body.querySelectorAll('table')) {
    if (tables.length == 3) break;
    if (table.querySelector('table') != null) continue;
    final cells = [
      for (final row in table.querySelectorAll('tr'))
        row.children
            .where((c) => c.localName == 'td' || c.localName == 'th')
            .toList(),
    ].where((r) => r.isNotEmpty).toList();
    final width = cells.firstOrNull?.length ?? 0;
    if (cells.length < 2 ||
        cells.length == 2 && !cells.first.any((c) => c.localName == 'th') ||
        width < 2 ||
        width > 12 ||
        cells.any((r) => r.length != width || r.any(merged))) {
      continue;
    }
    tables.add(
      tableRows(
        [for (final c in cells.first) tidy(c.text)],
        [
          for (final r in cells.skip(1).take(200))
            [for (final c in r) tidy(c.text)],
        ],
      ),
    );
  }
  final href = root.head
      ?.querySelector('base[href]')
      ?.attributes['href']
      ?.trim();
  final imageBase = href == null || href.isEmpty ? base : _resolve(base, href);
  bool image(String? raw, String alt) {
    final src = raw?.trim() ?? '';
    if (src.isEmpty || src.startsWith('#')) return false;
    final full = _resolve(imageBase, src);
    if (full == null) return false;
    final path = Uri.decodeComponent(full.path).toLowerCase();
    if (path.endsWith('.svg') ||
        path.endsWith('.gif') ||
        _decorativeImage.hasMatch(path)) {
      return false;
    }
    final item = (
      url: '$full',
      alt: String.fromCharCodes(tidy(alt).runes.take(60)),
    );
    final index = images.indexWhere((i) => i.url == item.url);
    if (index < 0) {
      images.add(item);
    } else if (images[index].alt.isEmpty && item.alt.isNotEmpty) {
      images[index] = item;
    }
    return true;
  }

  final title = root.querySelector('title')?.text ?? '';
  image(
    root.head
        ?.querySelector('meta[property="og:image"]')
        ?.attributes['content'],
    title,
  );
  int? pixels(String? value) => int.tryParse(
    (value ?? '').trim().toLowerCase().replaceFirst(RegExp(r'px$'), ''),
  );
  for (final node in body.querySelectorAll('img')) {
    if (images.length == 6) break;
    final a = node.attributes;
    final width = pixels(a['width']), height = pixels(a['height']);
    if (width != null && width < 200 || height != null && height < 120) {
      continue;
    }
    final alt = a['alt'] ?? '';
    if (image(a['data-src'], alt) ||
        image(a['data-original'], alt) ||
        image(a['data-lazy-src'], alt) ||
        _srcset(a['data-srcset']).any((url) => image(url, alt)) ||
        _srcset(a['srcset']).any((url) => image(url, alt))) {
      continue;
    }
    image(a['src'], alt);
  }
  return (tables: tables, images: images);
}

/// 独立短连接。固定已检查的 IP，同时用原域名做 TLS 握手与证书校验。
/// 不走模型连接、不带凭据、不执行脚本。重定向一律先断开，重新检查目标地址、隐私和请求预算。
class PublicPageReader {
  PublicPageReader({this.lookup = InternetAddress.lookup});
  final Future<List<InternetAddress>> Function(
    String host, {
    InternetAddressType type,
  })
  lookup;

  HttpClient? _client;
  int _generation = 0;

  void close() {
    _generation++;
    _client?.close(force: true);
    _client = null;
  }

  Future<String> read(
    SearchSource source,
    bool Function() active, {
    void Function()? beforeSend,
    Future<bool> Function(SearchSource target)? approveRedirect,
    void Function(Uri)? onRead,
    void Function(PageExtras)? onExtras,
  }) async {
    final generation = ++_generation;
    bool live() => _generation == generation && active();
    var target = source;
    final seen = <Uri>{};
    try {
      while (live()) {
        final uri = target.uri.removeFragment();
        if (SearchSource.read(target.toJson()) == null || !seen.add(uri)) {
          throw _unreadable;
        }
        if (seen.length > 1 &&
            (seen.length > 2 ||
                approveRedirect == null ||
                !await approveRedirect(target) ||
                !live())) {
          throw _unreadable;
        }
        final result = await _readOne(
          uri,
          live,
          beforeSend,
        ).timeout(const Duration(seconds: 20));
        if (!live()) throw _unreadable;
        if (result.page case final String page) {
          onRead?.call(uri);
          if (result.extras case final extras?) onExtras?.call(extras);
          return page;
        }
        target = SearchSource(source.title, result.redirect!);
      }
      throw _unreadable;
    } finally {
      if (_generation == generation) close();
    }
  }

  Future<({String? page, Uri? redirect, PageExtras? extras})> _readOne(
    Uri uri,
    bool Function() active,
    void Function()? beforeSend,
  ) async {
    final got = await _get(
      uri,
      active,
      beforeSend,
      accept: 'text/html, text/plain',
      allows: (mime) => mime == 'text/html' || mime == 'text/plain',
      limit: _maxBytes,
    );
    final bytes = got.bytes;
    if (bytes == null) {
      return (page: null, redirect: got.redirect, extras: null);
    }
    final text = utf8.decode(bytes);
    final root = got.mime == 'text/html' ? html.parse(text) : null;
    final article = root == null ? null : _article(root);
    final extras = root == null ? null : _extras(root, article!, uri);
    return (page: _pageText(text, article), redirect: null, extras: extras);
  }

  /// 读取一张网页配图。与读页同样只连公网地址，不带来源页、凭据和 Cookie。
  Future<Uint8List> image(Uri address, {bool Function()? active}) async {
    if (!aiBuiltinEnabled) throw _unreadable;
    final generation = ++_generation;
    bool live() => _generation == generation && (active?.call() ?? true);
    var uri = address.removeFragment();
    final seen = <Uri>{};
    try {
      for (var hop = 0; hop < 3; hop++) {
        if (!live() ||
            !seen.add(uri) ||
            SearchSource.read({'title': '图片', 'url': '$uri'}) == null) {
          throw _unreadable;
        }
        final got = await _get(
          uri,
          live,
          null,
          accept: 'image/webp, image/jpeg, image/png',
          allows: const {'image/webp', 'image/jpeg', 'image/png'}.contains,
          limit: 4 * 1024 * 1024,
        ).timeout(const Duration(seconds: 20));
        if (got.bytes case final bytes?) {
          await _validateImage(bytes, got.mime);
          if (!live()) throw _unreadable;
          return bytes;
        }
        uri = got.redirect!;
      }
      throw _unreadable;
    } finally {
      if (_generation == generation) close();
    }
  }

  Future<({Uint8List? bytes, String? mime, Uri? redirect})> _get(
    Uri uri,
    bool Function() active,
    void Function()? beforeSend, {
    required String accept,
    required bool Function(String?) allows,
    required int limit,
  }) async {
    final addresses = await lookup(
      uri.host,
      type: InternetAddressType.IPv4,
    ).timeout(const Duration(seconds: 5));
    if (!active() || addresses.isEmpty || !addresses.every(publicPageAddress)) {
      throw _unreadable;
    }
    final address = addresses.first;
    final client = HttpClient()
      ..autoUncompress = false
      ..connectionTimeout = const Duration(seconds: 8)
      ..findProxy = ((_) => 'DIRECT')
      ..connectionFactory = (url, proxy, port) async {
        if (!active() ||
            url.host != uri.host ||
            url.scheme != 'https' ||
            url.port != 443 ||
            proxy != null) {
          throw _unreadable;
        }
        final task = await Socket.startConnect(address, 443);
        Socket? raw;
        final secure = task.socket.then((socket) {
          raw = socket;
          if (!active()) {
            socket.destroy();
            throw _unreadable;
          }
          return SecureSocket.secure(socket, host: uri.host);
        });
        return ConnectionTask.fromSocket(secure, () {
          task.cancel();
          raw?.destroy();
        });
      };
    _client = client;
    try {
      final request = await client.getUrl(uri);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, accept);
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (!active()) throw _unreadable;
      beforeSend?.call();
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      if (!active()) throw _unreadable;
      if (const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        final target = location == null ? null : _resolve(uri, location);
        if (target == null) throw _unreadable;
        return (bytes: null, mime: null, redirect: target);
      }
      final type = response.headers.contentType;
      final mime = type?.mimeType;
      final encoding = response.headers.value(
        HttpHeaders.contentEncodingHeader,
      );
      if (response.statusCode != 200 ||
          (encoding != null && encoding.toLowerCase() != 'identity') ||
          !const {
            null,
            'utf-8',
            'utf8',
            'us-ascii',
          }.contains(type?.charset?.toLowerCase()) ||
          response.contentLength > limit ||
          !allows(mime)) {
        throw _unreadable;
      }
      final bytes = BytesBuilder(copy: false);
      await for (final part in response.timeout(const Duration(seconds: 5))) {
        if (!active() || bytes.length + part.length > limit) {
          throw _unreadable;
        }
        bytes.add(part);
      }
      if (response.contentLength >= 0 &&
          bytes.length != response.contentLength) {
        throw _unreadable;
      }
      return (bytes: bytes.takeBytes(), mime: mime, redirect: null);
    } finally {
      client.close(force: true);
      if (_client == client) _client = null;
    }
  }
}

/// 先核实响应类型，再从编码头读取尺寸。拒绝动画及过大的像素缓冲，
/// 避免小体积文件在渲染或放大时触发大额内存分配。
Future<void> _validateImage(Uint8List bytes, String? mime) async {
  bool matches(int offset, List<int> prefix) {
    if (bytes.length < offset + prefix.length) return false;
    for (var i = 0; i < prefix.length; i++) {
      if (bytes[offset + i] != prefix[i]) return false;
    }
    return true;
  }

  final valid = switch (mime) {
    'image/png' => matches(0, const [137, 80, 78, 71, 13, 10, 26, 10]),
    'image/jpeg' => matches(0, const [255, 216, 255]),
    'image/webp' =>
      matches(0, 'RIFF'.codeUnits) && matches(8, 'WEBP'.codeUnits),
    _ => false,
  };
  if (!valid) throw _unreadable;
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final w = descriptor.width, h = descriptor.height;
    if (w <= 0 || h <= 0 || w > 8192 || h > 8192 || w * h > 12000000) {
      throw _unreadable;
    }
    codec = await descriptor.instantiateCodec(targetWidth: 1, targetHeight: 1);
    if (codec.frameCount != 1) throw _unreadable;
    (await codec.getNextFrame()).image.dispose();
  } catch (_) {
    throw _unreadable;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}
