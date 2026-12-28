import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../features/workspaces/workspace.dart';
import 'watch_link.dart';

/// 一次只发一张课表。收发都经过同一份过滤，避免对方写入本地设置或文件路径。
String nearbyArchive(LocalTerm term) {
  final data = term.toJson()
    ..remove('school')
    ..remove('schoolConfig')
    ..remove('sourceTerm')
    ..remove('wristMode')
    ..['reminders'] = false
    ..['appearance'] = <String, dynamic>{}
    ..['workspace'] = 'nearby'
    ..['id'] = 'nearby';
  for (final course in data['courses'] as List) {
    course['semester_id'] = 'nearby';
    for (final meeting in course['meetings'] as List) {
      meeting.remove('note');
    }
  }
  for (final change in data['overrides'] as List) {
    change['semester_id'] = 'nearby';
  }
  for (final exam in (data['exams'] as List?) ?? const []) {
    exam.remove('seat');
    exam.remove('note');
  }
  return jsonEncode({'schema': 1, 'table': data});
}

const _limit = 512 * 1024;
const _helloLength = 25, _idLength = 8, _proofLength = 32, _overhead = 28;
const _offerLength = _idLength + WatchSpeke.size;
const _replyLength = _helloLength + WatchSpeke.size + _proofLength;
const _schedule = 31;
const _badCode = FormatException('接收码不匹配，请对方重新接收并核对新号码');
const _invalid = FormatException('收到的课表不完整，请重新发送');

/// 前两位用于寻找设备，后六位仅用于本次配对。每次接收只尝试一次。
String newNearbyCode() =>
    Random.secure().nextInt(100000000).toString().padLeft(8, '0');
bool validNearbyCode(String code) => RegExp(r'^[0-9]{8}$').hasMatch(code);

WatchSpeke _pair(String code) {
  if (!validNearbyCode(code)) throw _badCode;
  return WatchSpeke('guga-nearby-v1-$code');
}

/// 复用手表同步已经使用的口令交换和认证加密。临时密钥只用于这一次传输。
typedef NearbyExchange =
    Future<Uint8List> Function(Uint8List request, int replyLength);

Future<void> sendNearbySchedule(
  LocalTerm term,
  String code,
  NearbyExchange exchange,
) async {
  final data = utf8.encode(nearbyArchive(term));
  if (data.length > _limit) {
    throw const FormatException('这张课表超过 512 KB，请用文件分享');
  }
  final sender = watchRandom(_idLength);
  final pair = _pair(code);
  final reply = await exchange(
    Uint8List.fromList([...sender, ...pair.public]),
    _replyLength,
  );
  if (reply.length != _replyLength) throw _invalid;
  final hello = WatchHello.parse(reply.sublist(0, _helloLength));
  final peer = reply.sublist(_helloLength, _replyLength - _proofLength);
  final agreement = pair.agree(
    peer,
    phoneKey: pair.public,
    watchKey: peer,
    phone: sender,
    hello: hello,
  );
  if (!watchSame(
    agreement.watchProof,
    reply.sublist(_replyLength - _proofLength),
  )) {
    throw _badCode;
  }
  final session = WatchSession(agreement.secret, hello.nonce);
  final sealed = await session.seal(_schedule, data);
  final length = ByteData(4)..setUint32(0, sealed.length);
  final receipt = await exchange(
    Uint8List.fromList([
      ...agreement.phoneProof,
      ...length.buffer.asUint8List(),
      ...sealed,
    ]),
    _overhead + 1,
  );
  if (!watchSame(await session.open(-_schedule, receipt), [1])) throw _invalid;
}

/// 每条写入按 MTU 分片。长度上限在分配缓冲区之前检查，错误和完成都会关闭会话。
class NearbyInbox {
  NearbyInbox(this.code);

  final String code;
  final _buffer = BytesBuilder(copy: false);
  WatchSession? _session;
  List<int>? _proof;
  int _expected = _offerLength;
  bool _closed = false;
  String? archive;

  double? get progress =>
      _session == null || _proof != null ? null : _buffer.length / _expected;

  Future<Uint8List?> add(Uint8List chunk) async {
    if (_closed) throw _invalid;
    _closed = true;
    if (chunk.isEmpty || chunk.length > 512) throw _invalid;
    _buffer.add(chunk);
    if (_proof != null && _buffer.length >= _expected) {
      final bytes = _buffer.takeBytes();
      if (!watchSame(bytes.sublist(0, _proofLength), _proof!)) throw _badCode;
      _proof = null;
      final length = ByteData.sublistView(bytes).getUint32(_proofLength);
      if (length <= _overhead || length > _limit + _overhead) throw _invalid;
      _expected = length;
      _buffer.add(Uint8List.sublistView(bytes, _proofLength + 4));
    }
    if (_buffer.length > _expected) throw _invalid;
    if (_buffer.length < _expected) {
      _closed = false;
      return null;
    }
    final bytes = _buffer.takeBytes();
    final session = _session;
    if (session == null) {
      final pair = _pair(code);
      final greeting = [1, ...watchRandom(_helloLength - 1)];
      final hello = WatchHello.parse(greeting);
      final peer = bytes.sublist(_idLength);
      final agreement = pair.agree(
        peer,
        phoneKey: peer,
        watchKey: pair.public,
        phone: bytes.sublist(0, _idLength),
        hello: hello,
      );
      _session = WatchSession(agreement.secret, hello.nonce);
      _proof = agreement.phoneProof;
      _expected = _proofLength + 4;
      _closed = false;
      return Uint8List.fromList([
        ...greeting,
        ...pair.public,
        ...agreement.watchProof,
      ]);
    }
    final plain = await session.open(_schedule, bytes);
    final data = jsonDecode(utf8.decode(plain));
    if (data is! Map || data['schema'] != 1 || data['table'] is! Json) {
      throw _invalid;
    }
    archive = nearbyArchive(LocalTerm.read(data['table']));
    return session.seal(-_schedule, [1]);
  }
}
