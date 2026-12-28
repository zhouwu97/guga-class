import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart' hide Sha256;
import 'package:cryptography/cryptography.dart';

import 'projection.dart';

/// 小米 aiot-toolkit 2.0.5 的 RPK 容器。只打包本应用自己的编译资源。
/// 摘要和签名均交给标准库，私钥不离开手机。校验工具见 tool/check_vela.cjs。
class VelaSigner {
  const VelaSigner(this.certificate, this.publicKey, this.sign);
  final Uint8List certificate, publicKey;
  final Future<Uint8List> Function(Uint8List) sign;

  static Future<VelaSigner> android() async {
    final keys = await schedulePlatform.invokeListMethod<Uint8List>('velaKey');
    return VelaSigner(
      keys![0],
      keys[1],
      (data) async =>
          (await schedulePlatform.invokeMethod<Uint8List>('velaKey', data))!,
    );
  }
}

Uint8List _u32(int n) =>
    (ByteData(4)..setUint32(0, n, Endian.little)).buffer.asUint8List();
Uint8List _u64(int n) =>
    (ByteData(8)..setUint64(0, n, Endian.little)).buffer.asUint8List();
Uint8List _join(List<List<int>> pieces) {
  final out = BytesBuilder(copy: false);
  for (final piece in pieces) {
    out.add(piece);
  }
  return out.takeBytes();
}

Uint8List _sized(Uint8List data) => _join([_u32(data.length), data]);
Uint8List _algorithm(Uint8List data) =>
    _sized(_join([_u32(0x0103), _sized(data)]));
Uint8List _pair(int type, Uint8List data) =>
    _join([_u64(data.length + 8), _u32(type), _sized(data)]);
Future<Uint8List> _digest(List<int> data) async =>
    Uint8List.fromList((await Sha256().hash(data)).bytes);

/// 以同一证书签名应用资源清单和外层包。内部清单在 SDK 中有单独的摘要规则。
Future<Uint8List> buildVelaRpk(
  Map<String, Uint8List> files,
  VelaSigner key,
  String comment,
) async {
  final hashes = <String, Uint8List>{
    for (final e in files.entries) e.key: await _digest(e.value),
  };
  final manifest = utf8.encode(
    jsonEncode({
      'algorithm': 'SHA-256',
      'digests': {
        for (final e in hashes.entries)
          e.key: e.value.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
      },
    }),
  );
  final meta = _zip({'hash.json': manifest}, '');
  final cert = await _signed(meta, '', {'hash.json': await _digest(meta)}, key);
  return _signed(_zip({'META-INF/CERT': cert, ...files}, comment), comment, {
    'META-INF/CERT': await _digest(cert),
    ...hashes,
  }, key);
}

Uint8List _zip(Map<String, Uint8List> files, String comment) {
  final zip = Archive()..comment = comment;
  for (final file in files.entries) {
    zip.addFile(ArchiveFile.bytes(file.key, file.value));
  }
  return ZipEncoder().encodeBytes(zip);
}

Future<Uint8List> _signed(
  Uint8List zip,
  String comment,
  Map<String, Uint8List> hashes,
  VelaSigner key,
) async {
  // 本地创建的普通 ZIP，中央目录后为定长尾记录和 UTF-8 注释。
  final end = zip.length - 22 - utf8.encode(comment).length;
  final bytes = ByteData.sublistView(zip);
  if (bytes.getUint32(end, Endian.little) != 0x06054b50) {
    throw const FormatException('快应用资源打包失败');
  }
  final cd = bytes.getUint32(end + 16, Endian.little);
  final sections = [
    Uint8List.sublistView(zip, 0, cd),
    Uint8List.sublistView(zip, cd, end),
    Uint8List.sublistView(zip, end),
  ];
  final digest = await _digest(
    _join([
      [0x5a],
      _u32(3),
      for (final part in sections)
        await _digest(
          _join([
            [0xa5],
            _sized(part),
          ]),
        ),
    ]),
  );
  final signedData = _join([
    _sized(_algorithm(digest)),
    _sized(_sized(key.certificate)),
    _u32(0),
  ]);
  final signer = _sized(
    _join([
      _sized(signedData),
      _sized(_algorithm(await key.sign(signedData))),
      _sized(key.publicKey),
    ]),
  );
  final entries = _join([
    _u32(0x0103),
    for (final e in hashes.entries) ...[
      _u32(getCrc32(utf8.encode(e.key))),
      [32, 0],
      e.value,
    ],
  ]);
  final pairs = _join([
    _pair(0x01000101, signer),
    _pair(
      0x01000201,
      _join([_sized(entries), _algorithm(await key.sign(entries))]),
    ),
  ]);
  final size = _u64(pairs.length + 24);
  final block = _join([size, pairs, size, ascii.encode('RPK Sig Block 42')]);
  bytes.setUint32(end + 16, cd + block.length, Endian.little);
  return _join([sections[0], block, sections[1], sections[2]]);
}
