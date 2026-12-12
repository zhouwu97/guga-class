import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/updates/adapters.dart';
import 'package:guga_schedule/updates/checker.dart';
import 'package:guga_schedule/updates/notice.dart';
import 'package:guga_schedule/updates/transport.dart';

class _NoAssets extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) => throw StateError('无资源 $key');
}

void main() {
  late SimpleKeyPair key;
  late String publicKey;
  final now = DateTime.utc(2026, 12, 12);
  setUpAll(() async {
    key = await Ed25519().newKeyPair();
    publicKey = base64Encode((await key.extractPublicKey()).bytes);
  });

  Future<Uint8List> sign(Object payload, {String keyId = 'test'}) async {
    final bytes = utf8.encode(jsonEncode(payload));
    final signature = await Ed25519().sign(bytes, keyPair: key);
    return Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'keyId': keyId,
          'payload': base64Encode(bytes),
          'signature': base64Encode(signature.bytes),
        }),
      ),
    );
  }

  Map<String, Object?> payload({int sequence = 1}) => {
    'type': noticeType,
    'sequence': sequence,
    'announcements': [
      {'id': 'a1', 'title': ' 考试周 ', 'body': '核对课表'},
      {
        'id': 'old',
        'title': '已过期',
        'body': 'x',
        'until': '2026-12-01T00:00:00Z',
      },
      {'id': 'new-build', 'title': '只给新版', 'body': 'x', 'minBuild': 2},
      {
        'id': 'linked',
        'title': '问卷',
        'body': 'x',
        'link': {'title': '填写', 'url': 'https://wj.qq.com/s/1'},
      },
      {
        'id': 'bad-link',
        'title': '外链',
        'body': 'x',
        'link': {'title': '打开', 'url': 'http://wj.qq.com/s/1'},
      },
      {'id': 'broken', 'title': 3},
    ],
    'schools': [
      {'id': 'sylu', 'message': '教务维护中'},
      {'id': 'gone', 'message': 'x', 'until': '2026-01-01T00:00:00Z'},
    ],
    'links': [
      {'title': '反馈群', 'url': 'https://qm.qq.com/q/abc'},
      {'title': '钓鱼', 'url': 'https://qq.com.evil.invalid/x'},
      {'title': '钓鱼2', 'url': 'https://evilqq.com/x'},
    ],
  };

  Future<RemoteNotice> verify(Uint8List raw) =>
      verifyNotice(raw, keys: {'test': publicKey}, build: 1, now: now);

  test('验签后按有效期、构建号和链接白名单过滤', () async {
    final n = await verify(await sign(payload()));
    expect(n.sequence, 1);
    expect(n.announcements.map((a) => a.id), ['a1', 'linked', 'bad-link']);
    expect(n.announcements.first.title, '考试周');
    expect(n.announcements[1].link?.url, 'https://wj.qq.com/s/1');
    expect(n.announcements[2].link, isNull);
    expect(n.schoolIssues, {'sylu': '教务维护中'});
    expect(n.links.map((l) => l.title), ['反馈群']);
  });

  test('签名不对、未知密钥或类型不是公告时拒绝', () async {
    final good = await sign(payload());
    final tampered = jsonDecode(utf8.decode(good)) as Map<String, dynamic>;
    tampered['payload'] = base64Encode(
      utf8.encode(jsonEncode(payload(sequence: 9))),
    );
    await expectLater(
      verify(Uint8List.fromList(utf8.encode(jsonEncode(tampered)))),
      throwsFormatException,
    );
    await expectLater(
      verify(await sign(payload(), keyId: 'other')),
      throwsFormatException,
    );
    // 同一把密钥签的适配索引不能当公告用。
    await expectLater(
      verify(await sign({'channel': 'adapter-stable-v1', 'sequence': 3})),
      throwsFormatException,
    );
  });

  group('检查与缓存', () {
    late Directory temp;
    setUp(() async => temp = await Directory.systemTemp.createTemp('notice'));
    tearDown(() => temp.delete(recursive: true));

    UpdateChecker checker(
      Future<Uint8List> Function({DownloadCancel? cancel}) fetch,
    ) => UpdateChecker(
      adapters: AdapterRepository(
        bundle: _NoAssets(),
        directory: () async => temp,
        enabled: true,
        targetPlatform: 'android',
        keys: {'test': publicKey},
      ),
      stateFile: () async => File('${temp.path}/checks.json'),
      enabled: true,
      now: () => now,
      fetchApp: ({cancel}) async => null,
      fetchNotice: fetch,
    );

    test('不接受更小的序号，看过的公告不再弹，重启后从缓存恢复', () async {
      var raw = await sign(payload(sequence: 2));
      final first = checker(({cancel}) async => raw);
      await first.checkNotice();
      expect(first.notice?.sequence, 2);
      expect(remoteNotice.value?.schoolIssues['sylu'], '教务维护中');
      expect(first.pendingAnnouncement?.id, 'a1');
      await first.markAnnouncementSeen('a1');
      expect(first.pendingAnnouncement?.id, 'linked');

      raw = await sign(payload(sequence: 1));
      await first.checkNotice();
      expect(first.notice?.sequence, 2);

      final restarted = checker(
        ({cancel}) async => throw const SocketException('offline'),
      );
      await restarted.initialize();
      expect(restarted.notice?.sequence, 2);
      expect(restarted.pendingAnnouncement?.id, 'linked');
    });

    test('篡改的公告不会替换手上的内容', () async {
      var raw = await sign(payload());
      final c = checker(({cancel}) async => raw);
      await c.checkNotice();
      raw = Uint8List.fromList(utf8.encode('{"keyId":"test"}'));
      await expectLater(c.checkNotice(), throwsA(anything));
      expect(c.notice?.sequence, 1);
    });
  });
}
