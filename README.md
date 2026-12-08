<div align="center">

<img src="docs/icon/guga-icon-1024.png" width="112" alt="咕嘎课程表图标">

# 咕嘎课程表

**不用注册、不连服务器的课程表。打开就是今天的课，课表只存在你自己的手机上。**

[![Release](https://img.shields.io/github/v/release/zhouwu97/guga-class?label=%E4%B8%8B%E8%BD%BD&color=4c8bf5)](https://github.com/zhouwu97/guga-class/releases)
![平台](https://img.shields.io/badge/%E5%B9%B3%E5%8F%B0-Android%20%7C%20iOS-6aa84f)
![Flutter](https://img.shields.io/badge/Flutter-3.41-02569B?logo=flutter)
[![License](https://img.shields.io/badge/license-MIT-lightgrey)](LICENSE)

[下载](#下载) · [功能](#功能) · [支持的学校](#支持的学校) · [隐私](#隐私) · [常见问题](#常见问题) · [开发](#开发与构建)

</div>

---

## 为什么是咕嘎

- **打开先看今天**：正在上哪节、还剩几分钟、下一节在哪个教室，一屏看完。
- **一键导入教务**：内置 329 个学校入口，覆盖正方、强智、青果、乘方等常见教务系统；不在列表里的学校也能填教务网址导入。
- **调课不怕乱**：停课、调课、换教室都记成调整，教务原始排课不动，随时能恢复。
- **全在本机**：没有账号、没有云端，App 不收集任何数据，网页密码交给系统管理。
- **好看**：液态玻璃底栏、跟随壁纸取色、自定义背景图和课程块颜色，深浅色随手切。

<p align="center">
  <img src="docs/screenshots/today.png" width="24%" alt="今天：当日小结与课程时间轴">
  <img src="docs/screenshots/week.png" width="24%" alt="课表：周视图">
  <img src="docs/screenshots/course-detail.png" width="24%" alt="课程详情与调整">
  <img src="docs/screenshots/import.png" width="24%" alt="导入：329 所学校">
</p>
<p align="center">
  <img src="docs/screenshots/import-preview.png" width="24%" alt="导入预览：核对课程与作息">
  <img src="docs/screenshots/today-dark.png" width="24%" alt="深色模式：今天">
  <img src="docs/screenshots/week-dark.png" width="24%" alt="深色模式：课表">
</p>

<p align="center"><sub>截图为 Android 模拟器上的演示课表</sub></p>

## 下载

在 [GitHub Releases](https://github.com/zhouwu97/guga-class/releases) 下载最新版本；尚未发布对应版本时，可按[开发与构建](#开发与构建)自行打包。

| 平台 | 安装包 | 说明 |
| --- | --- | --- |
| Android 7.0+ | `guga-<版本>-full-arm64.apk` | 绝大多数手机选这个 |
| Android（通用） | 含全部架构的 APK | 老旧或特殊架构设备使用 |
| iOS | 未签名 IPA | 需自行签名安装，真机尚未完整实测 |

咕嘎有两个发行版，共用同一份代码和应用标识，只差 AI 识别的方式：

| 发行版 | AI 识别 | 更新 |
| --- | --- | --- |
| **GitHub 完整版** | 填入自己的 AI 接口和 API Key 后，选截图直接识别 | 「关于」里可检查 GitHub 新版 |
| **应用商店版** | 复制提示词，连同截图发给任意 AI，再把回复粘贴回来；App 自身不调用任何模型，包里也不含调用代码 | 交给应用商店 |

## 功能

### 今天

- 标题下标明第几教学周和日期，日期条列出本周七天，圆点数就是当天课数。
- 主卡显示正在上的课（剩余分钟和进度）或下一节（倒计时）；课上完后变成当日小结，没课时给出两周内的下一节。
- 时间轴在当前时刻画一条红线，标出半小时以上的空档；下方是接下来六天的课程卡片。
- 左右滑动切换日期，可跨周末、跨学期相邻周；不在今天时点「回到今天」或底栏「今天」即可返回。
- 离开「今天」页时，底栏上方多一条「下一节」，点一下回来。

### 课表

- 周视图展示整周课程，点星期栏跳到那一天，右上角切换学期课表。
- 多张课表并存：在「设置 → 课表与存档」新建、复制、删除课表，左滑删除后有 5 秒撤销。
- 教务课程可整门改名，教师、教室可按全部周次、当周或指定周次修改；刷新教务时保留本机修改，并提示与教务冲突的字段，随时可恢复教务原值。
- 手动添加课程、临时补课（只占那一周）、停课、调课，删掉的课在「已删除的课程」里找回。
- 「教学周与作息」支持基础作息和按日期生效的分季作息（如夏季、冬季作息），可从其他课表复制，增删节次会同步到各套方案。

### 导入

- **学校教务**：搜学校名、简称、教务类型或适配器编号，在 App 内登录教务后导入。
- **教务网址**：列表里没有的学校，填正方、强智、青果、乘方教务的 HTTPS 登录页即可，保存为「自定义」学校。
- **文件**：完整备份、课程明细 JSON、CSV、HTML 表格、ICS 日历和 WakeUp 课程表导出文件。
- **AI 识别**：截一张课表图片或调课通知，AI 识别后新增课程，或按通知停课、调课、换教室。

所有导入都先出预览：列出课程、排课、学期、作息、开学日期和解析问题，核对确认后才写入当前课表或新课表。

### 提醒、小组件与日历

- 课前提醒，可选提前分钟数。
- 常驻提醒：Android 为通知栏卡片，课前 15 分钟起在 Android 16 上升级为状态栏实时倒计时；iOS 为锁屏实时活动和灵动岛。
- 桌面小组件：Android「今日课表」；iOS 主屏「今日课表」与锁屏「下一节课」。
- 同步到系统日历：写入独立的「咕嘎课程表」日历，关闭同步即整本删除，不碰你的其他日程。

### 外观

- 深浅色手动切换或跟随系统，界面主色可选。
- 课表背景图：调整位置、壁纸取色、遮罩与模糊。
- 课程块颜色、透明度、行高、文字颜色和字号都能调。

### 分享与备份

「分享课表」可导出完整备份、课程明细 JSON、CSV（按 WakeUp 课程表模板，可直接导进 WakeUp）、ICS 和本周课表图片。换手机或卸载前导出一份完整备份，导入时会恢复为一张新课表。

## 支持的学校

内置 **329** 个学校入口、315 个不同的适配脚本，来自 [拾光课程表](https://github.com/ShiGuangSchedule/shiguang_warehouse)、[南哪课表](https://github.com/WheretoSleepinNJU/NJU-Class-Shedule-Flutter) 的开源适配和本项目自有适配。其中 327 个入口通过 Android 离线启动冒烟测试，15 个入口另用合成课表核对了解析结果。

- [逐项学校矩阵](docs/school-matrix.md)：每个入口的来源、教务类型和验证状态
- [校外可达性](docs/school-reachability.md)：部分学校只允许校内或国内网络访问
- [逐脚本静态审计](docs/adapter-audit.tsv)

找不到你的学校？先试「用教务网址导入」；仍然不行，欢迎提 Issue 附上教务系统类型和登录页地址，或参照[参与适配](#参与适配)提交 PR。

## 隐私

- **没有账号、没有服务器**：课表只保存在 App 私有目录，App 不上传任何课表或个人信息。
- **不碰密码**：教务登录在系统 WebView 里完成，密码和 Cookie 由系统管理，App 只取走整理好的课程。每张课表的学校登录相互隔离，可随时「断开学校连接」。
- **适配有内置兜底**：两个发行版都内置完整学校适配。GitHub 完整版可从维护者发布源手动下载经过签名与摘要校验的适配资源；应用商店版只使用随包脚本。桥接代码始终随包发布。
- **网络请求透明**：联网发生在打开教务、加载学校官网图标、完整版检查更新/手动下载适配，以及主动使用 AI 识别时。完整版「设置 → 自动检查更新」默认开启：首次安装/升级启动跳过，之后前台成功检查间隔 24 小时，失败后 6 小时可重试，只提醒、不自动下载。可随时关闭，进入后台会取消请求。更新只请求 GitHub 及构建时内置的镜像，不发送课表、学校选择、账号或设备标识；服务器仍可看到 IP 和请求文件名。AI 图片直接发往自己填写的接口，API Key 存在系统钥匙串，不进课表文件或备份。iOS 的远程适配与自动检查须完成平台验收后再开放。
- **权限按需申请**：通知、精确闹钟、日历都在你打开对应功能时才申请。

更细的存储、会话隔离和证书处理见 [技术说明](docs/technical-notes.md)。

## 常见问题

<details>
<summary>学校页面打不开、一直转圈？</summary>

很多学校教务只允许校园网或学校 VPN 访问。连上后在错误页点重试即可；具体哪些学校有限制见 [校外可达性](docs/school-reachability.md)。如果错误页提示证书问题，说明学校证书本身有误，App 出于安全不会放行。
</details>

<details>
<summary>导入后开学日期或周次不对？</summary>

部分教务不返回开学日期，预览时会要求你核对。导入后也可以在「设置 → 开学第一周」修改。
</details>

<details>
<summary>学校调课了，要重新导入吗？</summary>

不用。在课程详情里直接调课、停课或换教室，或把调课通知截图交给 AI 识别。这些都记成调整，重新从教务刷新时也会保留。
</details>

<details>
<summary>换手机怎么迁移课表？</summary>

在旧手机「分享课表」导出完整备份，新手机「导入 → 从文件导入」选这个文件即可。
</details>

<details>
<summary>为什么上课时 iOS 的实时活动没换到下一节？</summary>

iOS 只允许 App 在前台时开始和更新实时活动。下课后打开一次咕嘎，就会切到下一节课。
</details>

<details>
<summary>AI 识别要钱吗？</summary>

咕嘎本身不提供 AI 服务。应用商店版通过复制提示词使用你常用的任意 AI；完整版使用你自己填写的接口和 API Key，费用由对应服务商收取。
</details>

## 参与适配

学校适配是一段在教务页面里运行的 JavaScript，读取课表后交给咕嘎的导入预览。新增一所学校大致需要：

1. 把脚本放进 `assets/adapters/`。来自拾光的脚本按 `sg-<目录小写>--<文件名>` 命名，文件头注明本地适配，入口返回导入流程的 Promise。
2. 在 [`assets/schools.json`](assets/schools.json) 登记学校、入口地址、脚本和允许的认证域。
3. 同步上游时更新 [`assets/licenses/adapter-sources.txt`](assets/licenses/adapter-sources.txt) 的固定提交与数量，以及 `tool/audit_apk.py` 和原生测试里的入口总数。
4. 重新生成静态审计：`node tool/audit_adapters.cjs > docs/adapter-audit.tsv`。

完整版学校资源的打包、签名、镜像配置与验证步骤见 [适配更新维护说明](docs/adapter-updates.md)。资源发布与 App 发布分开，首次公开发布前必须配置维护者公钥并完成国内镜像实测。

## 开发与构建

环境：Flutter 3.41.8、Dart 3.11.5、JDK 21。应用标识 `app.guga.schedule`，Android 最低 API 24，当前版本 1.0.0+1。

```sh
flutter pub get
flutter analyze
flutter test --reporter expanded
node --test tool/test_sylu_adapter.cjs   # 沈理适配脚本的周次解析，不需要手机
flutter pub deps --style=compact
```

### 打包 Android

```sh
# 一次打出应用商店版与完整版并逐个审计，产物在 build/editions/
python tool/build_editions.py --update-config E:/private/guga-update-public.json  # 加 --all-abi 打含全部架构的通用包

# 或手动构建
flutter build apk --release
python tool/audit_apk.py
flutter build apk --release --split-per-abi --target-platform android-arm64
python tool/audit_apk.py build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
flutter build apk --release --split-per-abi --target-platform android-arm64 --dart-define=GUGA_EDITION=full --dart-define-from-file=E:/private/guga-update-public.json
python tool/audit_apk.py build/app/outputs/flutter-apk/app-arm64-v8a-release.apk --full --update-config E:/private/guga-update-public.json
```

- 产物在 `build/app/outputs/flutter-apk/`：`app-arm64-v8a-release.apk` 供手机安装，`app-release.apk` 含全部架构。
- 不加 `GUGA_EDITION` 为应用商店版，加 `--dart-define=GUGA_EDITION=full` 为 GitHub 完整版。
- `tool/audit_apk.py` 核对包内资源、学校目录数量、禁用依赖和 AI 接口分版：默认按应用商店版检查，包里出现调用模型的代码即失败；加 `--full` 检查完整版确实带上接口。
- 完整版 release 必须配置有效的 Ed25519 公钥；双版脚本、Android/iOS 直接构建入口与 APK 审计都会校验。公开配置格式见 [适配更新维护说明](docs/adapter-updates.md)，文件只含公钥，不含签名私钥。iOS CI 需设置仓库变量 `GUGA_ADAPTER_PUBLIC_KEY`。
- release 包使用 `android/key.properties` 指向的正式签名，该文件和密钥库都不进仓库。没有它时退回调试签名，只能本机安装验证，不能上架。

### 自动发布

推送 `v1.2.3` 这样的版本标签，[Release](.github/workflows/release.yml) 会跑测试、打正式签名的完整版 APK（arm64 和通用包），并创建 GitHub Release；同时在 macOS 上打未签名的 iOS IPA，安卓发布完成后附到同一个 Release（安装前需自行重签）。App 里的「检查更新」读的就是这里。

```sh
# 1. 同时改 pubspec.yaml 的 version 和 lib/app_info.dart 的 appVersion / appBuild，提交并推送
# 2. 打附注标签，标签说明就是 App 更新弹窗里显示的更新说明
git tag -a v1.0.1 -m "修复沈理「第N周」周次识别"
git push origin v1.0.1
```

- 标签必须和 pubspec 版本一致，否则发布失败。带后缀的标签（如 `v1.1.0-beta.1`）发成预发布，App 不会提示。
- 首次使用前在仓库 Settings → Secrets and variables → Actions 配置：secrets `ANDROID_KEYSTORE_BASE64`、`ANDROID_KEYSTORE_PASSWORD`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_PASSWORD`，variable `GUGA_ADAPTER_PUBLIC_KEY`。
- 发布前会检查 APK 不是调试签名，并附上 `SHA256SUMS.txt`。

### Android 学校冒烟测试

原生采集夹具用 Android System WebView 和内存响应逐个启动学校入口。连接模拟器后在 `android/` 下执行（覆盖安装，保留设备上的课表）：

```powershell
.\gradlew.bat :app:assembleDebug :app:assembleDebugAndroidTest
adb install -r -t ../build/app/outputs/apk/debug/app-debug.apk
adb install -r -t ../build/app/outputs/apk/androidTest/debug/app-debug-androidTest.apk
adb shell am instrument -w -e class app.guga.schedule.SchoolCaptureTest app.guga.schedule.test/androidx.test.runner.AndroidJUnitRunner
```

### iOS

打开 `ios/Runner.xcworkspace`，为 Runner 和 CourseScheduleWidget 两个 target 选择同一开发团队，并启用 App Group `group.app.guga.schedule`。也可以推送到 `ios-ipa` 分支或手动运行 [`.github/workflows/ios.yml`](.github/workflows/ios.yml)，由 GitHub Actions（macOS 15）产出未签名 IPA。

### 项目结构

| 目录 | 内容 |
| --- | --- |
| `lib/` | App 外壳：今天、课表、导入、设置四页，玻璃底栏，外观与 AI 识别 |
| `lib/features/` | 学校导入流程、课表工作簿与文件导入导出 |
| `packages/timetable/` | 课表核心：模型、周视图、编辑与调课、作息与提醒投影，见 [包说明](packages/timetable/README.md) |
| `assets/adapters/` | 随包的学校适配脚本 |
| `shaders/` | 液态玻璃着色器 |
| `tool/` | 打包、APK 审计和适配脚本审计工具 |

## 致谢与许可

咕嘎课程表的代码以 [MIT](LICENSE) 许可发布。下列第三方内容沿用各自许可，许可全文随包放在 [assets/licenses](assets/licenses)，App 内「设置 → 第三方许可」可查看。

| 内容 | 来源 | 许可 | 本仓库位置 |
| --- | --- | --- | --- |
| 学校适配，310 个入口、299 个脚本 | [ShiGuangSchedule/shiguang_warehouse](https://github.com/ShiGuangSchedule/shiguang_warehouse/tree/a7d7dde8b8e853bae00b8488eabd5a56fe89a86e)，固定提交 `a7d7dde` | MIT | `assets/adapters/sg-*.js` |
| 南哪课表解析脚本，13 个入口 | [WheretoSleepinNJU/NJU-Class-Shedule-Flutter](https://github.com/WheretoSleepinNJU/NJU-Class-Shedule-Flutter/tree/03ae14ef2799089248b930d8797e72869f8f9639)，固定提交 `03ae14e` | Apache-2.0 | `assets/adapters/nju-*.js` |
| 沈阳理工大学、遵义医科大学适配 | 本项目 | MIT | `assets/adapters/sylu.js`、`zmu.js` |
| 河南工学院青果教务适配 | 本项目，课表解析改编自拾光 `TSU/tsu_01.js` | MIT | `assets/adapters/hait.js` |
| 液态玻璃折射与光谱色散 | [Kyant0/AndroidLiquidGlass](https://github.com/Kyant0/AndroidLiquidGlass)，Copyright 2025 Kyant | Apache-2.0 | `shaders/guga_glass.frag`、`shaders/guga_switch.frag` |
| 果冻弹簧动效与方向性菲涅尔光照 | [ruiqichenbiec/design-systems](https://github.com/ruiqichenbiec/design-systems/tree/7a424c93b9be13cf835b91ea67495fec2ec0584e)，Copyright 2026 DayDreamInAReverie | MIT | `lib/glass/dynamics.dart`、上述两个着色器 |
| 导航栏透明光学 | 作者本人的 [zhouwu97/yunkao](https://github.com/zhouwu97/yunkao/tree/6578d132b3ee3ecc85b3f329afdc7c7797b53390)，固定提交 `6578d13`；光学算法来自上面两项，版权声明随之保留 | MIT | `shaders/guga_glass.frag` |
| 玻璃底栏的渲染与按压手感 | 作者本人的液态玻璃组件 | MIT | `lib/glass/glass_bar.dart` |
| 开屏字体 站酷快乐体、Poppins（子集） | The ZCOOL KuaiLe Project Authors、The Poppins Project Authors | SIL OFL 1.1 | `assets/fonts/` |

两个着色器与动效代码的文件头写明了改编范围。其他学校的校徽不随包分发，App 在本机从学校官网读取网站图标。
