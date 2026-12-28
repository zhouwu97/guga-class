import CoreBluetooth
import CryptoKit
import Flutter
import UIKit

/// 和手表上的咕嘎的低功耗蓝牙连接，不需要系统配对。这里只管搜索、连上、送一帧收一帧；
/// 配对、加密和存密钥在 lib/platform/watch_sync.dart，约定见安卓工程的 WatchLink.kt。
/// 只在主线程用，同一时间只有一个连接、一个请求。
final class WatchGatt: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private static let service = CBUUID(string: "6b1f0c5e-7a52-4c1b-9d53-67756761a001")
    private static let pipeId = CBUUID(string: "6b1f0c5e-7a52-4c1b-9d53-67756761a002")

    private var central: CBCentralManager?
    private var waiting: [(CBManagerState) -> Void] = []

    private var watch: CBPeripheral?
    private var pipe: CBCharacteristic?
    private var best: (device: CBPeripheral, rssi: Int)?
    private var accept: (Data?) -> Bool = { _ in false }
    private var settle: TimeInterval = 0
    private var linkTimeout: TimeInterval = 0
    /// 读到过第一份内容，之后再断开就不自己重连了。
    private var linked = false
    private var retried = false

    private var frame = Data()
    private var sent = 0
    private var done: FlutterResult?
    private var timer: Timer?
    private var background = UIBackgroundTaskIdentifier.invalid

    /// 返回 false 表示不是手表的方法。
    func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) -> Bool {
        let args = call.arguments as? [String: Any] ?? [:]
        func seconds(_ key: String) -> TimeInterval { (args[key] as? NSNumber)?.doubleValue ?? 0 }
        switch call.method {
        case "watchRadio":
            // 第一次创建时系统会问蓝牙权限，回答之前状态一直是 unknown。
            radio { state in
                switch state {
                case .poweredOn: result("on")
                case .unauthorized: result("denied")
                case .unsupported: result("unsupported")
                default: result("off")
                }
            }
        case "watchOpen":
            open((args["secret"] as? FlutterStandardTypedData)?.data, search: seconds("search"),
                 settle: seconds("settle"), timeout: seconds("timeout"), result)
        case "watchAsk":
            ask((args["body"] as? FlutterStandardTypedData)?.data ?? Data(), timeout: seconds("timeout"), result)
        case "watchClose":
            close()
            result(nil)
        default: return false
        }
        return true
    }

    private func radio(_ then: @escaping (CBManagerState) -> Void) {
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
        let state = central!.state
        if state == .unknown || state == .resetting { waiting.append(then) } else { then(state) }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        if state != .poweredOn { fail("手机蓝牙没有打开") }
        guard state != .unknown, state != .resetting else { return }
        let ready = waiting
        waiting = []
        ready.forEach { $0(state) }
    }

    // MARK: 搜索和连接

    /// 有 [secret] 时只认配过对的那块手表，否则找正等着配对的，挑信号最强（离得最近）的。
    /// 成功时返回手表的第一份内容，没搜到返回 nil。
    private func open(_ secret: Data?, search: TimeInterval, settle: TimeInterval, timeout: TimeInterval,
                      _ result: @escaping FlutterResult) {
        guard let central = central, central.state == .poweredOn else { result(Self.error("手机蓝牙没有打开")); return }
        guard done == nil else { result(Self.error("正在和手表通信")); return }
        close()
        done = result
        self.settle = settle
        linkTimeout = timeout
        retried = false
        accept = { beacon in
            // 约定见 WatchLink.beacon：是否等着配对、4 字节随机数、4 字节标记。
            guard let b = beacon.map({ [UInt8]($0) }), b.count == 9 else { return false }
            guard let secret = secret else { return b[0] == 1 }
            let mark = HMAC<SHA256>.authenticationCode(for: Data(b[1..<5]), using: SymmetricKey(data: secret))
            return Array(mark.prefix(4)) == Array(b[5...])
        }
        // 改完课表马上切走时，让这一次送完。
        background = UIApplication.shared.beginBackgroundTask(withName: "guga-watch") { [weak self] in self?.close() }
        after(search) { [weak self] in
            self?.central?.stopScan()
            self?.complete(nil)
            self?.close()
        }
        // 手表把标记放在扫描应答里，可能比第一次发现晚到，所以要重复回调。
        central.scanForPeripherals(withServices: [Self.service], options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    func centralManager(_ central: CBCentralManager, didDiscover device: CBPeripheral,
                        advertisementData: [String: Any], rssi: NSNumber) {
        guard done != nil, watch == nil else { return }
        let beacons = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data]
        guard accept(beacons?[Self.service]) else { return }
        // 127 表示这次没量到信号。
        let strength = rssi.intValue == 127 ? -127 : rssi.intValue
        let first = best == nil
        if first || strength > best!.rssi { best = (device, strength) }
        if first { after(settle) { [weak self] in self?.connect() } }
    }

    private func connect() {
        guard let device = best?.device else { return }
        central?.stopScan()
        watch = device
        device.delegate = self
        after(linkTimeout) { [weak self] in self?.fail("手表没有回应") }
        central?.connect(device)
    }

    func centralManager(_ central: CBCentralManager, didConnect device: CBPeripheral) {
        if device === watch { device.discoverServices([Self.service]) }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect device: CBPeripheral, error: Error?) { lost(device) }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral device: CBPeripheral, error: Error?) { lost(device) }

    private func lost(_ device: CBPeripheral) {
        guard device === watch else { return }
        // 连接建立偶尔会莫名失败，再试一次。
        if done != nil, !linked, !retried {
            retried = true
            pipe = nil
            central?.connect(device)
        } else {
            fail("和手表的连接断了")
        }
    }

    func peripheral(_ device: CBPeripheral, didDiscoverServices error: Error?) {
        guard device === watch else { return }
        guard let found = device.services?.first(where: { $0.uuid == Self.service }) else { fail("这不是咕嘎手表"); return }
        device.discoverCharacteristics([Self.pipeId], for: found)
    }

    func peripheral(_ device: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard device === watch else { return }
        guard let found = service.characteristics?.first(where: { $0.uuid == Self.pipeId }) else { fail("这不是咕嘎手表"); return }
        pipe = found
        device.readValue(for: found)
    }

    // MARK: 送一帧，读回答

    private func ask(_ body: Data, timeout: TimeInterval, _ result: @escaping FlutterResult) {
        guard done == nil else { result(Self.error("正在和手表通信")); return }
        guard watch?.state == .connected, pipe != nil else { result(Self.error("和手表的连接断了")); return }
        done = result
        frame = withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) } + body
        sent = 0
        after(timeout) { [weak self] in self?.fail("手表没有回应") }
        write()
    }

    private func write() {
        guard let device = watch, let pipe = pipe else { return }
        // 用不需回应的长度，它等于一次能发完的大小。需回应的那个会算上系统自动拆分的长写入，手表不收。
        let chunk = min(max(device.maximumWriteValueLength(for: .withoutResponse), 20), 509)
        let end = min(sent + chunk, frame.count)
        let part = frame.subdata(in: sent..<end)
        sent = end
        device.writeValue(part, for: pipe, type: .withResponse)
    }

    func peripheral(_ device: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        guard device === watch, done != nil else { return }
        if error != nil { fail("和手表的连接断了") } else if sent < frame.count { write() } else { device.readValue(for: c) }
    }

    func peripheral(_ device: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard device === watch, done != nil else { return }
        if error != nil { fail("和手表的连接断了"); return }
        linked = true
        complete(FlutterStandardTypedData(bytes: c.value ?? Data()))
    }

    // MARK: 收尾

    private static func error(_ message: String) -> FlutterError { FlutterError(code: "watch", message: message, details: nil) }

    private func after(_ delay: TimeInterval, _ action: @escaping () -> Void) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in action() }
    }

    private func complete(_ value: Any?) {
        timer?.invalidate()
        timer = nil
        let result = done
        done = nil
        result?(value)
    }

    private func fail(_ message: String) {
        complete(Self.error(message))
        close()
    }

    /// 随时可以调用；正在等的请求会报断开。
    private func close() {
        complete(Self.error("和手表的连接断了"))
        if central?.state == .poweredOn {
            central?.stopScan()
            if let device = watch { central?.cancelPeripheralConnection(device) }
        }
        watch?.delegate = nil
        watch = nil
        pipe = nil
        best = nil
        linked = false
        frame = Data()
        if background != .invalid {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
    }
}
