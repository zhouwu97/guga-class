import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

/// 手机和手表之间的约定，iPhone 用的这一份。安卓手机和手表共用 WatchLink.kt，说明都写在那里；
/// 两边要逐字节一致，test/watch_link_test.dart 用安卓那份算出来的结果核对。
const watchPair = 1, watchKey = 2, watchProof = 3, watchSchedule = 10;
const watchOk = 1, watchBad = 2, watchBusy = 3, watchDenied = 4;

class WatchLinkException implements Exception {
  const WatchLinkException(this.message);
  final String message;

  @override
  String toString() => message;
}

final _random = Random.secure();
Uint8List watchRandom(int size) =>
    Uint8List.fromList(List.generate(size, (_) => _random.nextInt(256)));

List<int> _hmac(List<int> key, List<List<int>> parts) =>
    const DartHmac(DartSha256())
        .calculateMacSync(
          parts.expand((p) => p).toList(),
          secretKeyData: SecretKeyData(key),
          nonce: const [],
        )
        .bytes;

bool watchSame(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

/// 连上后读到的第一份内容：版本、手表编号、这次连接的随机数、手表名。
class WatchHello {
  WatchHello.parse(List<int> b)
    : watch = b.length < 25 ? const [] : b.sublist(1, 9),
      nonce = b.length < 25 ? const [] : b.sublist(9, 25),
      name = b.length < 25
          ? ''
          : utf8
                .decode(b.sublist(25), allowMalformed: true)
                .replaceAll(RegExp('\uFFFD+\$'), '') {
    if (b.length < 25) throw const WatchLinkException('不是咕嘎手表');
    if (b[0] != 1) {
      throw const WatchLinkException('两边的咕嘎版本对不上，请都更新到最新版');
    }
  }
  final List<int> watch, nonce;
  final String name;
}

/// 一次连接里的加密收发。
class WatchSession {
  WatchSession(List<int> secret, List<int> nonce)
    : _key = SecretKeyData(_hmac(secret, [nonce, utf8.encode('session')]));
  final SecretKeyData _key;
  static final _aes = DartAesGcm();

  /// [label] 是操作编号，手表的回答用负数。
  Future<Uint8List> seal(int label, List<int> plain) async =>
      (await _aes.encrypt(
        plain,
        secretKey: _key,
        aad: [label & 0xFF],
      )).concatenation();

  Future<List<int>> open(int label, List<int> sealed) {
    if (sealed.length < 28) throw const WatchLinkException('内容不完整');
    return _aes.decrypt(
      SecretBox.fromConcatenation(sealed, nonceLength: 12, macLength: 16),
      secretKey: _key,
      aad: [label & 0xFF],
    );
  }
}

/// SPEKE：用四位数字换出强密钥。
class WatchSpeke {
  /// [secret] 只给测试固定用。
  WatchSpeke(String code, {List<int>? secret})
    : _secret = _big(secret ?? (watchRandom(32)..[0] |= 0x80)) {
    final wide = [
      for (var i = 0; i < 8; i++)
        ...const DartSha256()
            .hashSync(utf8.encode('guga-watch-$i-$code'))
            .bytes,
    ];
    final base = (_big(wide) % prime).modPow(BigInt.two, prime);
    public = _fixed(base.modPow(_secret, prime));
  }

  static const size = 256;
  final BigInt _secret;
  late final Uint8List public;

  /// [peer] 是对方的公开值；双方的公开值、编号和随机数都进密钥，换一处就对不上。
  WatchAgreement agree(
    List<int> peer, {
    required List<int> phoneKey,
    required List<int> watchKey,
    required List<int> phone,
    required WatchHello hello,
  }) {
    final other = _big(peer);
    if (peer.length != size ||
        other <= BigInt.one ||
        other >= prime - BigInt.one) {
      throw const WatchLinkException('公开值不对');
    }
    return WatchAgreement._(
      _hmac(hello.nonce, [
        utf8.encode('guga-watch'),
        phone,
        hello.watch,
        phoneKey,
        watchKey,
        _fixed(other.modPow(_secret, prime)),
      ]),
    );
  }

  static BigInt _big(List<int> bytes) => BigInt.parse(
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
    radix: 16,
  );
  static Uint8List _fixed(BigInt n) {
    final hex = n.toRadixString(16).padLeft(size * 2, '0');
    return Uint8List.fromList([
      for (var i = 0; i < hex.length; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ]);
  }

  /// RFC 3526 第 14 组，2048 位安全素数。
  static final prime = BigInt.parse(
    'FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DD'
    'EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED'
    'EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F'
    '83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B'
    'E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA0510'
    '15728E5A8AACAA68FFFFFFFFFFFFFFFF',
    radix: 16,
  );
}

class WatchAgreement {
  WatchAgreement._(this._key);
  final List<int> _key;
  List<int> get phoneProof => _hmac(_key, [utf8.encode('phone')]);
  List<int> get watchProof => _hmac(_key, [utf8.encode('watch')]);

  /// 双方存下来的长期密钥。
  List<int> get secret => _hmac(_key, [utf8.encode('secret')]);
}
