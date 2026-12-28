enum WristApp { mi7, vela, zepp }

/// 图片像素与设备应用能力分开。没有相册表盘的设备不显示图片入口。
class BandModel {
  const BandModel(
    this.name,
    this.width,
    this.height, {
    this.app,
    this.capsule = false,
  });
  const BandModel.alerts(this.name)
    : width = 0,
      height = 0,
      app = null,
      capsule = false;

  final String name;
  final int width, height;
  final WristApp? app;
  final bool capsule;
  bool get supportsImage => width != 0;
  String get size => '$width × $height';
}

class BandFamily {
  const BandFamily(this.name, this.companion, this.models);
  final String name, companion;
  final List<BandModel> models;

  String notificationPath(BandModel model) => switch (name) {
    '华为' || '荣耀' => '$companion → 设备 → 手环 → 消息通知',
    '小米 / REDMI' =>
      model.app == WristApp.vela
          ? '小米运动健康 → 设备 → 消息通知'
          : '$companion → 手环 → 应用通知',
    '三星' => 'Galaxy Wearable → 手环设置 → 通知 → 应用通知',
    'Amazfit 华米' => 'Zepp → 手环 → 通知与提醒 → 应用通知',
    'Garmin 佳明' => 'Garmin Connect → 智能通知',
    'Fitbit' => '$companion → 手环 → 通知',
    _ => '$companion → 设备通知',
  };
}

const bandFamilies = [
  BandFamily('小米 / REDMI', '小米运动健康或 Zepp Life', [
    BandModel('小米手环 7', 192, 480, capsule: true, app: WristApp.mi7),
    BandModel('小米手环 8 Pro', 336, 480, app: WristApp.vela),
    BandModel('小米手环 9', 192, 490, capsule: true, app: WristApp.vela),
    BandModel('小米手环 9 Pro', 336, 480, app: WristApp.vela),
    BandModel('小米手环 10', 212, 520, capsule: true, app: WristApp.vela),
    BandModel('小米手环 10 Pro', 336, 480, app: WristApp.vela),
    BandModel('小米手环 8', 192, 490, capsule: true),
    BandModel('小米手环 7 Pro', 280, 456),
    BandModel('小米手环 6', 152, 486, capsule: true),
    BandModel('小米手环 5', 126, 294, capsule: true),
    BandModel('小米手环 4', 120, 240, capsule: true),
    BandModel('小米手环 8 / 9 Active', 172, 320),
    BandModel('REDMI 手环 2 / 3', 172, 320),
    BandModel.alerts('其他小米设备'),
  ]),
  BandFamily('华为', '华为运动健康', [
    BandModel('华为手环 11 / 11 Pro', 286, 482),
    BandModel('华为手环 9 / 10', 194, 368),
    BandModel('华为手环 6 / 7 / 8', 194, 368),
    BandModel.alerts('其他华为设备'),
  ]),
  BandFamily('荣耀', '荣耀运动健康或华为运动健康', [
    BandModel('荣耀手环 9 / 10', 256, 402),
    BandModel('荣耀手环 6 / 7', 194, 368),
    BandModel.alerts('其他荣耀设备'),
  ]),
  BandFamily('Amazfit 华米', 'Zepp', [
    BandModel('Amazfit Band 7', 194, 368, app: WristApp.zepp),
    BandModel.alerts('其他 Amazfit 设备'),
  ]),
  BandFamily('OPPO / 一加', '欢太健康或 OHealth', [
    BandModel('OPPO 手环 2', 256, 402),
    BandModel('OPPO 手环 / 一加手环', 126, 294, capsule: true),
    BandModel.alerts('其他 OPPO / 一加设备'),
  ]),
  BandFamily('三星', 'Galaxy Wearable', [
    BandModel('Galaxy Fit3', 256, 402),
    BandModel.alerts('Galaxy Fit / Fit2 等'),
  ]),
  BandFamily('Fitbit', 'Fitbit 或 Google Health', [
    BandModel.alerts('Charge 5 / 6、Inspire 3 等'),
  ]),
  BandFamily('Garmin 佳明', 'Garmin Connect', [
    BandModel.alerts('vívosmart 4 / 5 等支持通知的设备'),
  ]),
  BandFamily('其他品牌', '手环的配套应用', [
    BandModel.alerts('通用通知与日历'),
    BandModel('窄屏 · 192 × 490', 192, 490, capsule: true),
    BandModel('长方屏 · 194 × 368', 194, 368),
    BandModel('宽屏 · 336 × 480', 336, 480),
  ]),
];
