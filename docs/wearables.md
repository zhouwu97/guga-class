# 把咕嘎课表发到手环

打开「设置 → 手环与课表」，选择品牌和型号。下次从这里进入会直接打开上次使用的手环，可点右上角「换设备」重新选择。要分享其他课表，请在「设置 → 课表与存档」左滑课表，点「分享 → 分享至手环」。手机端导出后可选「保存到手机」或「分享文件」。

独立测试包「咕嘎手环版」与原版分别存储数据。第一次使用时，可从原版分享咕嘎存档，再用手环版的「从其他位置导入」打开。

<p>
  <img src="screenshots/wearable-brands.png" alt="从分享菜单选择品牌" width="260">
  <img src="screenshots/wearable-alerts.png" alt="小米手环 7 的课前提醒和导出入口" width="260">
  <img src="screenshots/wearable-exam.png" alt="深色模式下的安装与手势说明" width="260">
</p>

## 只想上课前振动

1. 选当前课表，进入手环型号页。点「自动提醒 → 课程和考试」。通知标题先写时间和科目，正文保留教室号与日期。在「设置 → 提醒时间」调整提前量。
2. 在配套应用里允许转发「咕嘎手环版」或「咕嘎课程表」的通知。具体名称以安装的手机应用为准。
3. 戴好手环，保持蓝牙连接，点「测试手环通知」并锁屏。手机会在约 5 秒后发一条测试提醒。也可用「发送当前或下一项」发送实际课程或考试。
4. 如果手机有消息而手环没有，检查配套应用的通知读取权限、后台运行、手环勿扰和仅锁屏时提醒等设置。咕嘎能确认提交到手机系统，无法读取厂商应用的转发结果。

「仅课程」沿用原来的课前提醒。「关闭提醒」会同时停用这一课表的手机自动提醒。切换课表、调课或删课后会更新系统提醒。Android 在同一进程内保留触发时间未变的闹钟，重新启动后重新调度。手环短通知与原有手机提醒共用一个队列，Android 最多排入接下来 400 项，iOS 最多 64 项。使用之前保存的文件和非当前课表时，只能导出文件。

## 不同设备能用什么

| 设备 | 离线应用 | 其他途径 |
| --- | --- | --- |
| [小米手环 7](mi-band-7.md) | 手机导出 BIN，适配 192 × 480 | 通知、ICS、图片 |
| 小米手环 9、10 | Android 导出 Vela RPK，分别为 192 × 490、212 × 520 | 通知、ICS、图片 |
| 小米手环 8 Pro、9 Pro、10 Pro | 336 × 480 的 Vela RPK，10 Pro 固件兼容性待实测 | 通知、ICS、图片 |
| [Amazfit Band 7](https://docs.zepp.com/docs/1.0/reference/related-resources/device-list/) | 导出含课表的 Zeus 工程，适配 194 × 368 | 通知、ICS、图片 |
| 小米手环 4 至 6、7 Pro、8、8 / 9 Active、REDMI 手环 2 / 3 | 无 | 通知、ICS、图片 |
| 华为手环 6 至 11、11 Pro，荣耀手环 6、7、9、10 | 无 | 通知、ICS、图片 |
| OPPO 手环、手环 2、一加手环、Galaxy Fit3 | 无 | 通知、ICS、图片 |
| Fitbit、Garmin、其他能接收应用消息的设备 | 无 | 通知、ICS。其他品牌可选通用尺寸的图片 |

此表列的是手机端导出选项。能否安装、启用日程同步、选择相册表盘或显示完整通知还取决于地区、型号、固件和配套应用。请按实际功能选择。查看厂商的通知说明可参阅[小米](https://www.mi.com/global/support/faq/details/KA-579104/)、[华为](https://consumer.huawei.com/cn/support/content/zh-cn15948469/)、[荣耀](https://www.honor.com/cn/support/content/zh-cn15818853/)、[Amazfit](https://support.amazfit.com/en/amazfit_band_7/docs/QGAGdp6KkoroNHxgv3xcPeP0nve)、[三星](https://www.samsung.com/ae/support/mobile-devices/how-to-manage-notifications-on-the-galaxy-fit3/)和 [Fitbit](https://support.google.com/googlehealth/answer/14225533?hl=en-ir)。

## 离线应用

- 小米手环 7 按[专用说明](mi-band-7.md)安装。请停用有重启反馈的 1.3.0。
- 小米 Vela 设备用「导出快应用 RPK」，把文件交给对应型号支持的安装工具。Android 在本机生成独立签名密钥。卸载手机应用或更换手机后密钥会变化，原应用可能无法覆盖安装。iOS 和桌面导出工程 ZIP，解压后在项目根执行 `npm install` 和 `npm run build`，产物在 `dist`。不要把工程解压到名为 `build` 的目录下。屏幕尺寸依据[小米多屏适配文档](https://iot.mi.com/vela/quickapp/zh/guide/multi-screens/)和 [10 Pro 规格](https://www.mi.com/prod/xiaomi-smart-band-10-pro/specs)。
- Amazfit Band 7 的 ZIP 需要在电脑解压，使用自己的 Zepp 开发者应用 ID，执行 `zeus build -t band` 生成 ZAB，或按 [Zepp 真机预览说明](https://docs.zepp.com/zh-cn/docs/guides/quick-start/preview/)使用开发者模式。预览流程可能把包交给平台，请先用示例课表测试。

### 离线应用 2.0

- 打开即显示当前或下一项。沿用[安卓手表版](../watch/app/src/main/kotlin/app/guga/watch/WatchView.kt)的像素小咕嘎、倒计时气泡、浅色主卡和深色列表。外圈和进度条在课前 15 分钟开始，开课或开考后按实际时长重新计时。考试与课程重叠时优先显示考试。
- 从首页**上滑**查看剩余课程，每页两节。继续上滑依次看考试。今天的课已上完或当天没有课时，有未结束的考试就直接进入考试页。每场显示倒数天数、日期、起止时间、科目和考场。
- 从首页**下滑**查看未来七天的日期、周次、课程与考试。反向滑动逐页返回。设备横滑交给系统。手环端按分钟更新，不用点击，也不在后台常驻。振动提醒依靠手机通知。
- 手机上若已填写考场座位，导出应用前可打开「包含考试座位号」。默认关闭，仅对本次导出有效。通知、ICS、图片和系统日历不写入座位号。
- 手机「同步到手表」用于安装安卓手表 APK 的设备。手环离线包通过文件更新，修改课表或考试后需重新导出并安装。单份课表数据上限为 12 KiB 和 128 种不同标签，超限会明确提示。

以下是 Vela 模拟器中的考试倒计时、今日课程、考试日程、次日课表和宽屏倒计时。三种分辨率均检查了启动、上下滑动、翻页和返回。实体设备的安装限制、横滑退出、续航和通知转发仍需实测。

<p>
  <img src="screenshots/vela-192-home.png" alt="192 × 490 倒计时" height="310">
  <img src="screenshots/vela-212-list.png" alt="212 × 520 今日课程" height="310">
  <img src="screenshots/vela-212-exams.png" alt="212 × 520 考试日程" height="310">
  <img src="screenshots/vela-212-tomorrow.png" alt="212 × 520 次日课表" height="310">
  <img src="screenshots/vela-336-home.png" alt="336 × 480 倒计时" height="310">
</p>

## 日历与图片

- 「导出提醒日历 ICS」包含课程和考试，可选从今天起 7 天或全部。用手机日历导入，再开启日历应用的消息转发，或使用设备支持的[日程同步](https://consumer.huawei.com/cn/support/content/zh-cn15818718/)。提醒按学校时间 UTC+8 写入。日历客户端可能忽略文件内的提前量。重复导入或同时开启手机自动提醒可能造成重复通知。
- 「同步到系统日历」沿用咕嘎已有的自动同步，同步当前课表的课程和考试。考试改期和删除会随课表更新，不写入座位号、备注，也不另设闹钟。
- 「生成课表图片」可选课日、翻页，给表盘时钟在顶部或底部留空。右上角可导出当前页 PNG，多页时可选「打包当天全部图片」导出 ZIP。解压后在配套应用的相册表盘中选图。日期不会自动更新。
- 导出内容含明文课名、时间和地点。不要把含个人课表的安装包、工程、日历或图片公开上传。

## 开发与复核

Android 只读模拟器已验证 2.2.0 到 2.3.0 的覆盖安装、示例存档导入、浅色和深色切换、BIN 与 RPK 保存。两种格式的手机导出脚本和课表数据与命令行导出结果一致。通知和手机闹钟可独立使用，手环是否振动需要在实际配对后测试。

`assets/vela` 中的 UX 是源码，两个 JS 文件是使用小米工具编译的手机打包模板。手机端在签名前用 JSON 字符串填入课表和屏幕尺寸。手环通过原生[弧形进度条](https://iot.mi.com/vela/quickapp/zh/components/basic/progress.html)和直线绘制外环，无需解码整屏图片。应用私钥由 Android Keystore 管理。下面的示例构建只使用本机 `output/vela-tool/sign` 中的测试密钥，首次运行需要 OpenSSL。可设置 `OPENSSL` 环境变量指定可执行文件。

```sh
npm install --prefix build/wear-sdk --ignore-scripts aiot-toolkit@2.0.5
node tool/build_vela.cjs --check
flutter test --no-pub tool/wearables_test.dart
node tool/check_vela.cjs
node --test tool/mi_band_7.test.cjs tool/vela.test.cjs
flutter test --no-pub test/wearables_test.dart test/mi_band_7_test.dart test/widget_test.dart test/schedule_validation_test.dart
```

修改 UX 或共享的 `assets/mi_band_7/agenda.js` 后执行 `node tool/build_vela.cjs` 刷新模板。示例导出在 `output/wrist-demo`，可用 `--dart-define=GUGA_DEMO_FONT=本机中文字体路径` 额外生成各尺寸 PNG。签名测试使用同一个测试证书，逐字节比较手机实现和小米工具为示例包生成的签名块。禁止提交私钥和个人数据。

已验证 Android 模拟器的分享页和手机通知、文件结构、示例编译和脚本交互。实体手环的安装、手势、振动、稳定性和耗电仍待验证。iOS 端尚未在 Xcode 上编译。
