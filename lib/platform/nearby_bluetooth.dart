import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';

import '../features/workspaces/workspace.dart';
import 'nearby_schedule.dart';
import 'projection.dart' show schedulePlatform;

enum NearbyStage {
  waiting('等待对方发送'),
  searching('正在寻找对方的手机'),
  checking('正在核对接收码'),
  sending('正在发送课表'),
  receiving('正在接收课表');

  const NearbyStage(this.label);
  final String label;
}

typedef NearbyStatus = void Function(NearbyStage stage, double? progress);

/// 一次前台互传。广播中只带两位设备选择号，不广播设备名或课表内容。
class NearbyBluetooth {
  static final _pipe = UUID.fromString('8d19054b-71df-4a48-aab3-66776bf7dceb');
  static UUID _service(String code) => UUID.fromString(
    '87d1ef46-5bf5-4f33-b8ea-0be4019612${code.substring(0, 2)}',
  );

  final _cancelled = Completer<String>();
  final _subscriptions = <StreamSubscription<Object>>[];
  bool _done = false;

  void cancel([String message = '已停止蓝牙互传']) {
    if (!_cancelled.isCompleted) _cancelled.complete(message);
  }

  void _check() {
    if (_done || _cancelled.isCompleted) throw const FormatException('已停止蓝牙互传');
  }

  Future<T> _run<T>(
    Future<T> Function() action,
    Future<void> Function() cleanup,
  ) async {
    final timer = Timer(
      const Duration(minutes: 3),
      () => cancel('接收码已过期，请重新接收'),
    );
    try {
      return await Future.any([
        action(),
        _cancelled.future.then<T>((message) => throw FormatException(message)),
      ]);
    } finally {
      _done = true;
      timer.cancel();
      for (final subscription in _subscriptions) {
        await subscription.cancel();
      }
      await cleanup();
    }
  }

  Future<void> _quiet(Future<void> Function() action) async {
    try {
      await action().timeout(const Duration(seconds: 3));
    } catch (_) {
      // 关蓝牙或离开信号范围时，系统可能已经释放连接。
    }
  }

  Future<void> _ready(BluetoothLowEnergyManager manager) async {
    final android = Platform.isAndroid;
    if (android &&
        await schedulePlatform.invokeMethod<bool>('nearbySupported') != true) {
      throw const FormatException('蓝牙互传需要 Android 12 或更高版本');
    }
    if (manager.state == BluetoothLowEnergyState.unknown) {
      await manager.stateChanged
          .firstWhere((s) => s.state != BluetoothLowEnergyState.unknown)
          .timeout(const Duration(seconds: 30));
    }
    _check();
    const denied = FormatException('请在系统设置中允许咕嘎使用蓝牙或附近的设备');
    if (android && manager.state == BluetoothLowEnergyState.unauthorized) {
      if (!await manager.authorize()) throw denied;
      if (manager.state == BluetoothLowEnergyState.unauthorized) {
        await manager.stateChanged
            .firstWhere((s) => s.state != BluetoothLowEnergyState.unauthorized)
            .timeout(const Duration(seconds: 5), onTimeout: () => throw denied);
      }
    }
    _check();
    switch (manager.state) {
      case BluetoothLowEnergyState.poweredOn:
        _subscriptions.add(
          manager.stateChanged.listen((event) {
            if (event.state != BluetoothLowEnergyState.poweredOn) {
              cancel('蓝牙已关闭或权限已撤销');
            }
          }),
        );
      case BluetoothLowEnergyState.unauthorized:
        throw denied;
      case BluetoothLowEnergyState.unsupported:
        throw const FormatException('设备不支持此蓝牙功能，请改用文件分享');
      default:
        throw const FormatException('请先打开手机蓝牙');
    }
  }

  Future<void> send(LocalTerm term, String code, NearbyStatus status) async {
    if (!validNearbyCode(code)) throw const FormatException('请输入 8 位接收码');
    final manager = CentralManager();
    final uuid = _service(code);
    Peripheral? connected;
    var scanning = false;
    await _run(
      () async {
        await _ready(manager);
        _check();
        status(NearbyStage.searching, null);
        final found = Completer<Peripheral>();
        _subscriptions.add(
          manager.discovered.listen((event) {
            if (!found.isCompleted &&
                event.advertisement.serviceUUIDs.contains(uuid)) {
              found.complete(event.peripheral);
            }
          }),
        );
        scanning = true;
        await manager.startDiscovery(serviceUUIDs: [uuid]);
        final device = await found.future.timeout(
          const Duration(seconds: 25),
          onTimeout: () =>
              throw const FormatException('没找到接收方，请核对接收码，并让对方停留在接收页'),
        );
        _check();
        await manager.stopDiscovery();
        scanning = false;
        _check();
        connected = device;
        status(NearbyStage.checking, null);
        await manager.connect(device).timeout(const Duration(seconds: 15));
        _check();
        _subscriptions.add(
          manager.connectionStateChanged.listen((event) {
            if (event.peripheral.uuid == device.uuid &&
                event.state == ConnectionState.disconnected) {
              cancel('与接收方的连接已断开，请重新发送');
            }
          }),
        );
        if (Platform.isAndroid) {
          await _quiet(() async {
            await manager.requestMTU(device, mtu: 247);
          });
        }
        _check();
        final services = await manager
            .discoverGATT(device)
            .timeout(const Duration(seconds: 15));
        final pipe = services
            .firstWhere((s) => s.uuid == uuid)
            .characteristics
            .firstWhere((c) => c.uuid == _pipe);
        const type = GATTCharacteristicWriteType.withResponse;
        final mtu = (await manager.getMaximumWriteLength(
          device,
          type: type,
        )).clamp(20, 512);
        var pairing = true;
        await sendNearbySchedule(term, code, (request, length) async {
          for (var i = 0; i < request.length; i += mtu) {
            _check();
            final end = min(i + mtu, request.length);
            await manager
                .writeCharacteristic(
                  device,
                  pipe,
                  type: type,
                  value: Uint8List.sublistView(request, i, end),
                )
                .timeout(const Duration(seconds: 12));
            if (!pairing) status(NearbyStage.sending, end / request.length);
          }
          // 每次只读 20 字节，避免各系统对长读和偏移量的处理差异。
          final response = BytesBuilder(copy: false);
          while (response.length < length) {
            _check();
            final part = await manager
                .readCharacteristic(device, pipe)
                .timeout(const Duration(seconds: 12));
            if (part.isEmpty || response.length + part.length > length) {
              throw const FormatException('收到的蓝牙应答不完整');
            }
            response.add(part);
          }
          pairing = false;
          return response.takeBytes();
        });
      },
      () async {
        if (scanning) await _quiet(manager.stopDiscovery);
        if (connected case final device?) {
          await _quiet(() => manager.disconnect(device));
        }
      },
    );
  }

  Future<String> receive(String code, NearbyStatus status) async {
    if (!validNearbyCode(code)) throw const FormatException('接收码无效');
    final manager = PeripheralManager();
    final uuid = _service(code);
    final inbox = NearbyInbox(code);
    final received = Completer<String>();
    final service = GATTService(
      uuid: uuid,
      isPrimary: true,
      includedServices: const [],
      characteristics: [
        GATTCharacteristic.mutable(
          uuid: _pipe,
          properties: const [
            GATTCharacteristicProperty.read,
            GATTCharacteristicProperty.write,
          ],
          permissions: const [
            GATTCharacteristicPermission.read,
            GATTCharacteristicPermission.write,
          ],
          descriptors: const [],
        ),
      ],
    );
    var advertising = false, added = false, busy = false;
    UUID? sender;
    Timer? idle;
    void activity() {
      idle?.cancel();
      idle = Timer(const Duration(seconds: 35), () => cancel('传输中断，请重新接收'));
    }

    var response = Uint8List(0);
    return _run(
      () async {
        await _ready(manager);
        _check();
        await manager.addService(service);
        added = true;
        if (_done) {
          await _quiet(() => manager.removeService(service));
          _check();
        }
        if (Platform.isAndroid) {
          _subscriptions.add(
            manager.connectionStateChanged.listen((event) {
              if (event.central.uuid == sender &&
                  event.state == ConnectionState.disconnected &&
                  !received.isCompleted &&
                  inbox.archive == null) {
                cancel('发送方已断开，请重新接收');
              }
            }),
          );
        }
        _subscriptions.add(
          manager.characteristicWriteRequested.listen((event) async {
            final request = event.request;
            if (event.characteristic.uuid != _pipe ||
                request.offset != 0 ||
                busy ||
                response.isNotEmpty ||
                (sender != null && sender != event.central.uuid)) {
              await _quiet(
                () => manager.respondWriteRequestWithError(
                  request,
                  error: GATTError.writeNotPermitted,
                ),
              );
              return;
            }
            busy = true;
            try {
              sender ??= event.central.uuid;
              activity();
              final result = await inbox.add(request.value);
              _check();
              if (result != null) response = result;
              status(
                inbox.progress == null
                    ? NearbyStage.checking
                    : NearbyStage.receiving,
                inbox.progress,
              );
              await manager.respondWriteRequest(request);
            } catch (_) {
              await _quiet(
                () => manager.respondWriteRequestWithError(
                  request,
                  error: GATTError.invalidPDU,
                ),
              );
              cancel('课表校验失败，请重新接收');
            } finally {
              busy = false;
            }
          }),
        );
        _subscriptions.add(
          manager.characteristicReadRequested.listen((event) async {
            final request = event.request;
            if (event.characteristic.uuid != _pipe ||
                request.offset != 0 ||
                event.central.uuid != sender ||
                response.isEmpty) {
              await _quiet(
                () => manager.respondReadRequestWithError(
                  request,
                  error: GATTError.readNotPermitted,
                ),
              );
              return;
            }
            activity();
            final end = min(20, response.length);
            final part = Uint8List.sublistView(response, 0, end);
            response = Uint8List.sublistView(response, end);
            try {
              await manager.respondReadRequestWithValue(request, value: part);
              if (response.isEmpty &&
                  inbox.archive != null &&
                  !received.isCompleted) {
                received.complete(inbox.archive!);
              }
            } catch (_) {
              cancel('蓝牙连接已断开，请重新接收');
            }
          }),
        );
        advertising = true;
        await manager.startAdvertising(Advertisement(serviceUUIDs: [uuid]));
        if (_done) await _quiet(manager.stopAdvertising);
        _check();
        status(NearbyStage.waiting, null);
        return received.future;
      },
      () async {
        idle?.cancel();
        if (advertising) await _quiet(manager.stopAdvertising);
        if (added) await _quiet(() => manager.removeService(service));
      },
    );
  }
}
