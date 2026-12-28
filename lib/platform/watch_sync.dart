import 'dart:async';
import 'dart:convert';
import 'dart:io' show gzip;

import 'package:cryptography/dart.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../error_log.dart';
import 'projection.dart' show schedulePlatform;
import 'watch_link.dart';

const _vault = FlutterSecureStorage(
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  ),
);
const _slot = 'guga.watch';

/// 手表相关的调用：安卓整个在原生里（WatchSync.kt）；iPhone 只有蓝牙收发在原生里
/// （WatchGatt.swift），配对、加密和记录由 [WatchSync] 做。两边的方法名、返回和失败码相同。
Future<T?> watchCall<T>(String method, [String? argument]) async {
  if (defaultTargetPlatform != TargetPlatform.iOS) {
    final T? value;
    try {
      value = await schedulePlatform.invokeMethod<T>(method, argument);
    } on PlatformException catch (e) {
      _record(e, method);
      rethrow;
    }
    // 平时在后台同步，失败只有原生知道，读状态时补记。
    if (value case {'error': final String error, 'errorAt': final int at}) {
      ErrorLog.instance.add(
        ErrorKind.watch,
        error,
        title: '手表同步没成功',
        at: DateTime.fromMillisecondsSinceEpoch(at),
      );
    }
    return value;
  }
  final sync = WatchSync.instance;
  Object? value;
  switch (method) {
    case 'watchState':
      value = await sync.state();
    case 'watchPermission':
      value = await sync.permission();
    case 'watchFind':
      value = await sync.find();
    case 'watchPair':
      await sync.pair(argument!);
    case 'watchCancel':
      await sync.cancel();
    case 'watchForget':
      await sync.forget();
    case 'watchSync':
      await sync.push(force: true);
    default:
      throw MissingPluginException(method);
  }
  return value as T?;
}

/// 数字输错了可以接着输，不算出错。
void _record(
  PlatformException e,
  String method, [
  Object? cause,
  StackTrace? stack,
]) {
  if (e.code == 'watch_code') return;
  ErrorLog.instance.report(
    ErrorKind.watch,
    cause ?? e,
    stack,
    title: switch (method) {
      'watchFind' || 'watchPair' => '连接手表没成功',
      'watchSync' => '手表同步没成功',
      _ => '',
    },
    message: e.message,
  );
}

class _Failure extends PlatformException {
  _Failure(String message, [String code = 'watch'])
    : super(code: code, message: message);
}

/// 把课表送到手表上的咕嘎。第一次要在手表上点同意、在手机上输四位数字；
/// 之后每次打开咕嘎或改了课表都顺带送一次，内容没变就不连，没送到的下次再试。
class WatchSync {
  static WatchSync instance = WatchSync();

  /// 最近一次投影里手表要的部分。
  List<int>? _body;
  Map<String, dynamic>? _saved;

  /// 所有要用蓝牙的事排队做。
  Future<void> _queue = Future.value();

  /// 正在配对的连接：手表显示着数字，等用户输入。
  WatchHello? _pairing;
  WatchHello? _last;

  Future<T> _run<T>(String method, Future<T> Function() work) {
    final result = _queue.then((_) => work()).catchError((
      Object e,
      StackTrace stack,
    ) {
      final failure = switch (e) {
        PlatformException() => e,
        WatchLinkException(:final message) => _Failure(message),
        _ => _Failure('和手表的通信出错了'),
      };
      _record(failure, method, e, stack);
      throw failure;
    });
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<Map<String, dynamic>> _load() async =>
      _saved ??= switch (await _vault.read(key: _slot)) {
        final String text => jsonDecode(text) as Map<String, dynamic>,
        null => {},
      };

  Future<void> _save(Map<String, dynamic> change) async {
    final next = {...await _load(), ...change}
      ..removeWhere((_, value) => value == null);
    await _vault.write(key: _slot, value: jsonEncode(next));
    _saved = next;
  }

  List<int>? _bytes(Map<String, dynamic> saved, String key) =>
      saved[key] is String ? base64Decode(saved[key] as String) : null;

  Future<Map<String, dynamic>> state() async {
    final saved = await _load();
    return {
      'supported': true,
      'name': saved.containsKey('secret') ? saved['name'] ?? '手表' : null,
      'synced': saved['synced'] ?? 0,
      'error': saved['error'],
    };
  }

  Future<String?> _radio() => schedulePlatform.invokeMethod('watchRadio');

  /// 第一次会弹出系统的蓝牙权限询问。
  Future<bool> permission() async => await _radio() != 'denied';

  Future<void> _check() async {
    switch (await _radio()) {
      case 'on':
        return;
      case 'denied':
        throw _Failure('没有蓝牙权限，请到系统设置里允许咕嘎使用蓝牙');
      case 'unsupported':
        throw _Failure('这台设备不支持低功耗蓝牙');
      default:
        throw _Failure('手机蓝牙没有打开');
    }
  }

  /// 搜到并连上手表，搜不到返回 null。
  Future<WatchHello?> _open({
    List<int>? secret,
    required double search,
    required double settle,
    required double timeout,
  }) async {
    final bytes = await schedulePlatform.invokeMethod<Uint8List>('watchOpen', {
      if (secret != null) 'secret': Uint8List.fromList(secret),
      'search': search,
      'settle': settle,
      'timeout': timeout,
    });
    if (bytes == null) return null;
    try {
      return _last = WatchHello.parse(bytes);
    } on WatchLinkException {
      // 手表也连着这台手机的其他应用时，iPhone 不会真的断开，手表以为还是上一次连接，
      // 读到的是上次的回答；那次的随机数仍然有效。
      return _last ?? (throw _Failure('手表还没准备好，请过几分钟再试'));
    }
  }

  Future<Uint8List> _ask(List<int> body, [double timeout = 10]) async =>
      await schedulePlatform.invokeMethod<Uint8List>('watchAsk', {
        'body': Uint8List.fromList(body),
        'timeout': timeout,
      }) ??
      Uint8List(0);

  Future<void> _close() => schedulePlatform.invokeMethod('watchClose');

  // ───────── 第一次连接 ─────────

  /// 搜旁边开着咕嘎的手表并请求同步，成功时返回手表名，手表上会问同不同意。
  Future<String> find() async {
    await cancel();
    return _run('watchFind', () async {
      await _check();
      final saved = await _load();
      final phone = _bytes(saved, 'phone') ?? watchRandom(8);
      if (!saved.containsKey('phone')) {
        await _save({'phone': base64Encode(phone)});
      }
      try {
        final hello =
            await _open(search: 12, settle: 1.5, timeout: 15) ??
            (throw _Failure('没有找到手表，请在手表上打开咕嘎，放在手机旁边'));
        final answer = await _ask([
          watchPair,
          ...phone,
          ...utf8.encode('iPhone'),
        ]);
        if (answer.firstOrNull != watchOk) {
          throw _Failure('手表正忙，请回到咕嘎首页再试');
        }
        _pairing = hello;
        return hello.name;
      } catch (_) {
        await _close();
        rethrow;
      }
    });
  }

  /// 用户输好了数字。数字不对时失败码是 watch_code，手表已换了一组，可以接着输。
  Future<void> pair(String code) => _run('watchPair', () async {
    final hello = _pairing ?? (throw _Failure('和手表的连接断了，请重新连接'));
    const wrong = '数字不对，请输入手表上新的数字';
    try {
      final phone = _bytes(await _load(), 'phone')!;
      final speke = WatchSpeke(code);
      final answer = await _ask([watchKey, ...speke.public]);
      if (answer.length == 1 && answer[0] == watchBusy) {
        throw _Failure('请先在手表上点「同意」，再输入数字', 'watch_code');
      }
      if (answer.length == 1) throw _Failure(wrong, 'watch_code');
      if (answer.length != WatchSpeke.size + 32) {
        throw const WatchLinkException('手表的回答不对');
      }
      final theirs = answer.sublist(0, WatchSpeke.size);
      final agreement = speke.agree(
        theirs,
        phoneKey: speke.public,
        watchKey: theirs,
        phone: phone,
        hello: hello,
      );
      final good = watchSame(
        agreement.watchProof,
        answer.sublist(WatchSpeke.size),
      );
      // 对不上时不把自己的证明交出去，送一份空的让手表换数字。
      final last = await _ask([
        watchProof,
        ...good ? agreement.phoneProof : Uint8List(32),
      ]);
      if (!good || last.firstOrNull != watchOk) {
        throw _Failure(wrong, 'watch_code');
      }
      await _save({
        'secret': base64Encode(agreement.secret),
        'name': hello.name,
        'synced': null,
        'hash': null,
        'error': null,
      });
      await cancel();
    } on _Failure catch (e) {
      if (e.code != 'watch_code') await cancel();
      rethrow;
    } on PlatformException {
      await cancel();
      throw _Failure('和手表的连接断了，可能是手表上点了拒绝');
    } catch (_) {
      await cancel();
      rethrow;
    }
  });

  /// 不排队：用户取消时要马上断开。
  Future<void> cancel() async {
    if (_pairing == null) return;
    _pairing = null;
    await _close();
  }

  Future<void> forget() => _save({
    for (final key in ['secret', 'name', 'synced', 'hash', 'error']) key: null,
  });

  // ───────── 之后 ─────────

  /// 课表投影到系统时调用；失败只记下来，在手表页显示。
  void project(Map<String, Object?> snapshot) {
    if (defaultTargetPlatform != TargetPlatform.iOS) return;
    // 手表只要课程和考试。课前提醒是手机的普通通知，由系统转到绑定的手表。
    _body = utf8.encode(
      jsonEncode({
        for (final key in ['monday', 'weeks', 'days', 'exams'])
          key: snapshot[key],
      }),
    );
    push().ignore();
  }

  /// [force] 是用户点「立即同步」，内容没变也送。
  Future<void> push({bool force = false}) => _run('watchSync', () async {
    final saved = await _load();
    final secret = _bytes(saved, 'secret'), phone = _bytes(saved, 'phone');
    if (secret == null || phone == null) {
      if (force) throw _Failure('还没有连接手表');
      return;
    }
    // 只有一条连接，别把正在输数字的配对挤掉；配好后会再送。
    if (_pairing != null) return;
    try {
      final body = _body ?? (throw _Failure('还没有可以同步的课表'));
      final hash = base64Encode(const DartSha256().hashSync(body).bytes);
      if (force || hash != saved['hash']) {
        await _check();
        if (await _send(secret, phone, body) != watchOk) {
          throw _Failure('手表没能保存课表，请更新手表上的咕嘎');
        }
        // 同步途中用户可能停止了同步，别把结果记回去。
        if ((await _load())['secret'] != saved['secret']) return;
        await _save({
          'hash': hash,
          'synced': DateTime.now().millisecondsSinceEpoch,
          'error': null,
        });
      } else if (saved['error'] != null) {
        await _save({'error': null});
      }
    } catch (e) {
      if ((await _load())['secret'] == saved['secret']) {
        await _save({
          'error': switch (e) {
            PlatformException(:final message?) => message,
            WatchLinkException(:final message) => message,
            _ => '和手表的通信出错了',
          },
        });
      }
      rethrow;
    }
  });

  /// 找到配过的那块手表，加密送一次，返回手表的回答。
  Future<int> _send(List<int> secret, List<int> phone, List<int> body) async {
    try {
      final hello =
          await _open(secret: secret, search: 10, settle: 0, timeout: 10) ??
          (throw _Failure('手表不在旁边，或手表上的咕嘎没在运行'));
      final session = WatchSession(secret, hello.nonce);
      final sealed = await session.seal(watchSchedule, gzip.encode(body));
      final answer = await _ask([watchSchedule, ...phone, ...sealed], 60);
      if (answer.length == 1) throw _Failure('手表已断开这台手机，请重新连接');
      try {
        return (await session.open(-watchSchedule, answer)).first;
      } catch (_) {
        throw _Failure('手表的回答不对，请重新连接');
      }
    } finally {
      await _close();
    }
  }
}
