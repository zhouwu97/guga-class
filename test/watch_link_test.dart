import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/platform/projection.dart';
import 'package:guga_schedule/platform/watch_link.dart';
import 'package:guga_schedule/platform/watch_sync.dart';

List<int> hex(String s) => [
  for (var i = 0; i < s.length; i += 2)
    int.parse(s.substring(i, i + 2), radix: 16),
];

/// 手表那一头，规则照 LinkService.kt。
class FakeWatch {
  final List<int> id = watchRandom(8);
  late List<int> hello;
  String code = '0427';

  /// [accepted] 是用户点了同意；[refuse] 是点了拒绝，直接挂断。
  bool accepted = true, refuse = false, nearby = true, stale = false;
  String radio = 'on';
  bool open = false;
  List<int>? phone, secret;
  WatchAgreement? agreement;
  final schedules = <Map<String, dynamic>>[];
  final calls = <String>[];
  Map<Object?, Object?>? lastOpen;

  Future<Object?> handle(MethodCall call) async {
    calls.add(call.method);
    final args = call.arguments is Map ? call.arguments as Map : const {};
    switch (call.method) {
      case 'watchRadio':
        return radio;
      case 'watchOpen':
        lastOpen = args;
        if (!nearby) return null;
        open = true;
        if (stale) return Uint8List.fromList([watchOk]);
        hello = [1, ...id, ...watchRandom(16), ...utf8.encode('OPPO Watch 2')];
        return Uint8List.fromList(hello);
      case 'watchClose':
        open = false;
        return null;
      case 'watchAsk':
        if (!open || refuse) {
          throw PlatformException(code: 'watch', message: '和手表的连接断了');
        }
        final body = args['body'] as Uint8List;
        return Uint8List.fromList(await answer(body[0], body.sublist(1)));
    }
    return null;
  }

  Future<List<int>> answer(int op, List<int> data) async {
    final h = WatchHello.parse(hello);
    switch (op) {
      case watchPair:
        phone = data.sublist(0, 8);
        return [watchOk];
      case watchKey:
        if (!accepted) return [watchBusy];
        final speke = WatchSpeke(code);
        agreement = speke.agree(
          data,
          phoneKey: data,
          watchKey: speke.public,
          phone: phone!,
          hello: h,
        );
        return [...speke.public, ...agreement!.watchProof];
      case watchProof:
        if (!watchSame(agreement!.phoneProof, data)) return [watchDenied];
        secret = agreement!.secret;
        return [watchOk];
      case watchSchedule:
        if (secret == null || !watchSame(phone!, data.sublist(0, 8))) {
          return [watchDenied];
        }
        final session = WatchSession(secret!, h.nonce);
        final plain = await session.open(op, data.sublist(8));
        schedules.add(jsonDecode(utf8.decode(gzip.decode(plain))));
        return session.seal(-op, [watchOk]);
    }
    return [watchBad];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final v =
      (jsonDecode(File('test/fixtures/watch_link.json').readAsStringSync())
              as Map)
          .cast<String, String>();

  test('加密结果和手表那份代码逐字节一致', () async {
    final hello = WatchHello.parse(hex(v['hello']!));
    expect(hello.name, v['name']);
    final speke = WatchSpeke(v['code']!, secret: hex(v['phoneSecret']!));
    expect(speke.public, hex(v['phoneKey']!));
    final watchKey = hex(v['watchKey']!);
    final agreement = speke.agree(
      watchKey,
      phoneKey: speke.public,
      watchKey: watchKey,
      phone: hex(v['phone']!),
      hello: hello,
    );
    expect(agreement.watchProof, hex(v['watchProof']!));
    expect(agreement.phoneProof, hex(v['phoneProof']!));
    expect(agreement.secret, hex(v['secret']!));
    final session = WatchSession(agreement.secret, hello.nonce);
    expect(await session.open(-watchSchedule, hex(v['reply']!)), [watchOk]);
    expect(
      () => session.open(watchSchedule, hex(v['reply']!)),
      throwsA(anything),
    );
  });

  test('拒绝会泄露密钥的公开值', () {
    final speke = WatchSpeke('0427');
    for (final bad in [
      Uint8List(256),
      Uint8List(256)..[255] = 1,
      Uint8List(3),
      Uint8List(256)..fillRange(0, 256, 255),
    ]) {
      expect(
        () => speke.agree(
          bad,
          phoneKey: speke.public,
          watchKey: bad,
          phone: hex(v['phone']!),
          hello: WatchHello.parse(hex(v['hello']!)),
        ),
        throwsA(isA<WatchLinkException>()),
      );
    }
    expect(() => WatchHello.parse([9]), throwsA(isA<WatchLinkException>()));
  });

  group('iPhone 同步', () {
    late FakeWatch watch;
    late WatchSync sync;
    Map<String, Object?> snapshot([String monday = '2026-09-07']) => {
      'monday': monday,
      'weeks': 20,
      'days': {
        '2026-09-07': [
          {'name': '高等数学', 'start': '08:00'},
        ],
      },
      'exams': [],
      'reminders': [1],
      'keepAlive': true,
    };
    Matcher fails(String text, [String code = 'watch']) => throwsA(
      isA<PlatformException>()
          .having((e) => e.code, 'code', code)
          .having((e) => e.message, 'message', contains(text)),
    );

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      FlutterSecureStorage.setMockInitialValues({});
      watch = FakeWatch();
      sync = WatchSync.instance = WatchSync();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(schedulePlatform, watch.handle);
    });
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    Future<void> connect() async {
      expect(await watchCall<String>('watchFind'), 'OPPO Watch 2');
      await watchCall('watchPair', '0427');
    }

    Future<void> settle() => sync.push().then((_) {}, onError: (_) {});

    test('配对、同步、内容没变不再连、改了自动送', () async {
      sync.project(snapshot());
      await settle();
      expect(watch.calls, isEmpty, reason: '没配过对就不碰蓝牙，也不弹权限');

      await connect();
      expect(watch.open, isFalse);
      await watchCall('watchSync');
      expect(watch.schedules.single.keys, ['monday', 'weeks', 'days', 'exams']);
      expect(watch.lastOpen!['secret'], watch.secret);
      var state = (await watchCall<Map<Object?, Object?>>('watchState'))!;
      expect(state['name'], 'OPPO Watch 2');
      expect(state['synced'], greaterThan(0));

      // 重启后密钥还在，同样的课表不重复送。
      sync = WatchSync.instance = WatchSync();
      watch.calls.clear();
      sync.project(snapshot());
      await settle();
      expect(watch.calls, isEmpty);
      sync.project(snapshot('2026-08-31'));
      await settle();
      expect(watch.schedules, hasLength(2));
      expect(watch.open, isFalse);

      await watchCall('watchForget');
      state = (await watchCall<Map<Object?, Object?>>('watchState'))!;
      expect(state['name'], isNull);
      await expectLater(watchCall('watchSync'), fails('还没有连接手表'));
    });

    test('没点同意或数字不对可以接着输', () async {
      await watchCall('watchFind');
      watch.accepted = false;
      await expectLater(
        watchCall('watchPair', '0427'),
        fails('请先在手表上点「同意」', 'watch_code'),
      );
      watch.accepted = true;
      await expectLater(
        watchCall('watchPair', '1111'),
        fails('数字不对', 'watch_code'),
      );
      expect(watch.secret, isNull);
      expect(watch.open, isTrue);
      await watchCall('watchPair', '0427');
      expect(watch.secret, isNotNull);
    });

    test('拒绝、取消、搜不到、蓝牙没开都说清楚', () async {
      await watchCall('watchFind');
      watch.refuse = true;
      await expectLater(watchCall('watchPair', '0427'), fails('点了拒绝'));
      await expectLater(watchCall('watchPair', '0427'), fails('请重新连接'));
      watch.refuse = false;
      await watchCall('watchFind');
      await watchCall('watchCancel');
      expect(watch.open, isFalse);
      watch.nearby = false;
      await expectLater(watchCall('watchFind'), fails('没有找到手表'));
      watch.radio = 'off';
      await expectLater(watchCall('watchFind'), fails('蓝牙没有打开'));
      watch.radio = 'denied';
      expect(await watchCall<bool>('watchPermission'), isFalse);
    });

    test('自动同步没送到会记下原因，下次补送', () async {
      await connect();
      watch.nearby = false;
      sync.project(snapshot());
      await settle();
      var state = await sync.state();
      expect(state['error'], contains('不在旁边'));
      watch.nearby = true;
      sync.project(snapshot());
      await settle();
      state = await sync.state();
      expect(state['error'], isNull);
      expect(watch.schedules, hasLength(1));
    });

    test('正在输数字时自动同步不抢连接', () async {
      await connect();
      await watchCall('watchFind');
      sync.project(snapshot());
      await settle();
      expect(watch.schedules, isEmpty);
      await watchCall('watchPair', '0427');
      await watchCall('watchSync');
      expect(watch.schedules, hasLength(1));
    });

    test('系统没有真的断开时沿用上一次的随机数', () async {
      await connect();
      watch.stale = true;
      sync.project(snapshot());
      await settle();
      expect(watch.schedules, hasLength(1));
    });
  });
}
