<div align="center">

<img src="docs/icon/guga-icon-1024.png" width="112" alt="咕嘎课程表图标">

# 咕嘎课程表（Guga Class）

**打开就知道下一节在哪上。无需注册，课表保存在手机上。完整版还可以用互动图解学知识、读课件、排复习计划。**

咕嘎课程表（Guga Class / guga-class）是基于 Flutter 开发的大学生课程表与 AI 学习助手，支持高校教务导入、自定义教务网址、WakeUp 文件导入和考试安排。源码公开，当前版本采用 [MITNC-1.0](LICENSE) 许可。

Guga Class is a source-available, local-first university timetable and student learning assistant for Android and iOS (iOS releases require signing). The full edition supports AI tool calling, interactive diagrams, document study, long-term memory and study planning with a user-configured model API. The store edition does not include built-in model calls.

[官方网站 / Official website](https://zhouwu97.github.io/guga-class/) · [使用文档](https://zhouwu97.github.io/guga-class/docs.html)

[![Release](https://img.shields.io/github/v/release/zhouwu97/guga-class?label=%E4%B8%8B%E8%BD%BD&color=4c8bf5)](https://github.com/zhouwu97/guga-class/releases)
![平台](https://img.shields.io/badge/%E5%B9%B3%E5%8F%B0-Android%20%7C%20iOS-6aa84f)
![Flutter](https://img.shields.io/badge/Flutter-3.41-02569B?logo=flutter)
[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-red.svg)](LICENSE)

[下载与版本](#下载) · [核心功能](#功能) · [AI 学习助手](#咕嘎-ai学习与课表助手) · [支持的学校](#支持的学校) · [隐私](#隐私) · [常见问题](#常见问题) · [开发](#开发与构建) · [贡献者](#贡献者)

</div>

---

## 为什么是咕嘎

- **看今天**　正在上哪节、离下课还有多久、下一节在哪个教室，一屏看完。
- **导课表**　内置 334 个教务入口。列表里找不到学校时，也可以填写教务网址或从文件导入。
- **改安排**　停课、调课和换教室单独记录，刷新教务后保留本机修改，也能恢复原排课。
- **学知识**　完整版可以逐步演示算法，讲解 PDF 课件，再按考试和课表空档安排复习。

<p align="center">
  <img src="docs/screenshots/today.png" width="24%" alt="今天的课程与空档">
  <img src="docs/screenshots/week.png" width="24%" alt="一周课程安排">
  <img src="docs/screenshots/ai-dp.png" width="24%" alt="动态规划逐格推导">
  <img src="docs/screenshots/ai-physics.png" width="24%" alt="调节质量和速率，观察动能变化">
</p>

## 下载

[最新正式版](https://github.com/zhouwu97/guga-class/releases/latest) · [全部版本](https://github.com/zhouwu97/guga-class/releases) · [Gitee 镜像](https://gitee.com/chunhezi/guga-class/releases)

**想体验上图的互动教学，请选完整版。** 本页按正式版 2.0.6 介绍功能，升级前建议先导出课表备份。

| 发行版 | 适合谁 | 更新方式 |
| --- | --- | --- |
| GitHub 完整版（`full`） | 看课表，或自备 HTTPS 接口与 API Key 使用 AI 对话、互动图解和课件研读 | 在「关于」检查新版，Android 另支持签名学校适配更新 |
| 应用商店版（`store`） | 只用本机课表，也可复制提示词给外部 AI，再粘回结果核对 | 随应用商店更新，适配脚本随包提供 |

两个版本共用应用标识。按设备选择文件后缀，具体以各发布页附件为准。

| 设备 | 完整版 | 应用商店版 |
| --- | --- | --- |
| Android 7.0+，大多数手机 | `*-full-arm64.apk` | `*-store-arm64.apk` |
| Android 其他架构 | `*-full-universal.apk` | `*-store-universal.apk` |
| iOS，需自行签名，真机尚未完整实测 | `*-full-ios-unsigned.ipa` | `*-store-ios-unsigned.ipa` |

安卓手表（Android 8.0+）另装 `guga-watch-*.apk`，两个发行版共用。装好后在手机「设置 → 同步到手表」里传课表（手机需 Android 12 或更高版本），以后可在手表的「关于」页检查更新。目前只在 OPPO Watch 2 上实测过。

## 功能

### 今天

- 标题下标明第几教学周和日期，日期条列出本周七天，圆点数就是当天课数。
- 主卡显示正在上的课（剩余分钟和进度）或下一节（倒计时）；课上完后变成当日小结，没课时给出两周内的下一节。
- 时间轴在当前时刻画一条红线，标出半小时以上的空档；下方是接下来六天的课程卡片。
- 左右滑动切换日期，可跨周末、跨学期相邻周；不在今天时点「回到今天」或底栏「今天」即可返回。
- 离开「今天」页时，底栏上方多一条「下一节」，点一下回来。

### 课表与考试

- 周视图展示整周课程，点星期栏跳到那一天，右上角切换学期课表。
- 手动添加或 AI 导入的考试按日期和时间显示在周课表。与课程、其他考试重叠或落在课间的考试列在表头，点考试可看详情；确认导入后点「在课表查看」可跳到对应周。
- 多张课表并存：在「设置 → 课表与存档」新建、复制、删除课表，左滑删除后有 5 秒撤销。
- 教务课程可整门改名，教师、教室可按全部周次、当周或指定周次修改；刷新教务时保留本机修改，并提示与教务冲突的字段，随时可恢复教务原值。
- 手动添加课程、临时补课（只占那一周）、停课、调课，删掉的课在「已删除的课程」里找回。
- 「教学周与作息」支持基础作息和按日期生效的分季作息（如夏季、冬季作息），可从其他课表复制，增删节次会同步到各套方案。

### 咕嘎 AI：学习与课表助手

**用自己的材料复习。** 在完整版点底栏「AI」，可以直接提问，也可以点「复习」在当前对话里编辑草稿。用「＋」附上课件或照片，也可以先说复习要求，下一条再发材料。核对接收方并确认发送，助手会按你的问题分析材料。

点右下角的铅笔圆钮展开输入框，点左侧 AI 圆钮恢复四个标签。也可以从今天或课表页点「＋ → 咕嘎 AI」直接提问。

首次使用请在「设置 → 咕嘎 AI → 管理接口与 API Key」填好兼容 Chat Completions 的 HTTPS 地址、模型和密钥。比如，周五要考试，第三章还没复习，可以这样做。

1. **从课件出题。** 点输入框的「＋」附上 PDF，问“根据第三章出三道自测题，标出原文页码，先别给答案。”也能读 DOCX、XLSX 和源码。
2. **把难点画出来。** 问“质量不变，速度翻倍，动能也翻倍吗？给我一个能调速率的图。”在动能图上把 2 kg 物体的速率从 2 调到 4 m/s，动能从 4 变为 16 J。拖动只在本机计算，再问“为什么是四倍？”会带上当前读数。
3. **找时间练习。** 问“查近期考试，考前找两个一小时的空档做题和订正。”在计划卡片里点「预览与调整」，避开冲突再保存。做完一项，就在侧栏勾掉一项。

| 还可以这样问 | 接下来能做什么 |
| --- | --- |
| “逐格演示 ABCB 和 BDCAB 的最长公共子序列。” | 停在不懂的那一格，追问“为什么取上方和左方的最大值？” |
| “下周哪天能连续空出两小时？” | 在空档卡片里按日期、时段和最短时长筛选，也可以查询当天课程和近期考试。 |
| “按这张通知调课，先让我看看改了什么。” | 按截图或文字生成变更提案，核对后再应用。课表没有其他变更时，可在当前会话撤销最近一次应用。 |
| “以后讲算法先举例，再给代码。” | 在「管理记忆」选择全局或当前课表等范围，置顶或锁定偏好。想单独问一次就用临时对话。 |

<details>
<summary>查看 PDF 提问、计划冲突和记忆设置截图</summary>

<p align="center">
  <img src="docs/screenshots/ai-pdf.png" width="32%" alt="发送前核对 PDF 和问题">
  <img src="docs/screenshots/study-plan.png" width="32%" alt="复习计划与冲突提醒">
  <img src="docs/screenshots/ai-memory.png" width="32%" alt="记忆的范围、分类和锁定">
</p>

</details>

文档在本机解析。PDF 可在发送前选「发送全部正文」或「按需读取」。安卓完整版另有「整份图文」，适合题图多的课件和扫描件。文字范围适用于本轮所有 PDF，其他文档按需读取。接口会收到文件名、目录和选中的图片，不接收文件原件。附件轮次禁用联网搜索、远程 MCP 和自动记忆。

「AI 设置 → 能力权限」可以分别控制读课表、查考试、找空档、提出变更和读写记忆，自由对话同样受限。「··· → 技能」只决定哪些技能会被自动挑选或点名使用，关掉技能后同类提问交给自由对话，不会因此禁止读取或改动。新版首次安装默认开启自动记忆，首次向服务商发送记忆前会询问授权。临时对话不读写记忆、不保留聊天记录，提问仍会发送到所选接口。默认自动联网，说「不要联网」可关闭本轮，在 AI 设置里选择「禁止联网」可持续关闭，点按段落旁的来源标签可核对出处。

[助手使用指南](docs/ai-user-guide.md) · [文档读取范围](docs/ai-file-tools.md) · [远程 MCP 工具](docs/ai-mcp.md) · [对话架构](docs/ai-architecture.md) · [验收规范](docs/ai-acceptance.md)

### 教务与文件导入

- 空课表可直接点「今天」页的「去导入」；常换表或帮同学导入时，在「设置 → 外观」关闭「底部 AI 入口」，底栏就会显示「导入」。
- **学校教务**：搜学校名、简称、教务类型或适配器编号，在 App 内登录教务后导入。
- **教务网址**：列表里没有的学校，填正方、强智、青果、乘方教务的 HTTPS 登录页即可，保存为「自定义」学校。
- **文件**：支持完整备份 JSON、课程明细 JSON、CSV、HTML 表格、ICS 日历和 WakeUp 课程表导出文件。
- 所有导入均先出**导入预览**：列出课程、排课、学期、作息、开学日期和解析问题，核对确认后才写入当前课表或新课表。

<p align="center">
  <img src="docs/screenshots/exams.png" width="24%" alt="考试日历与倒计时">
  <img src="docs/screenshots/import.png" width="24%" alt="查找教务入口">
  <img src="docs/screenshots/import-preview.png" width="24%" alt="导入前核对课程与作息">
  <img src="docs/screenshots/course-detail.png" width="24%" alt="课程详情与调整">
</p>

### 提醒、小组件与日历

- 课前提醒，可选提前分钟数。
- 在「设置 → 课程提醒」打开「常驻通知栏」可查看当前课或下一节课。支持实时更新的 Android 16 及以上设备从课前 15 分钟起显示倒计时，最后一分钟逐秒显示；iOS 为锁屏实时活动和灵动岛。
- 从「设置 → 桌面小组件 → 添加到桌面」选择「今日课表」或「近期考试」，点按直达本周课表和本学期考试。Android 各有 4×2 与 2×2 两种尺寸，iOS 另有锁屏「下一节课」。
- 同步到系统日历：写入独立的「咕嘎课程表」日历，关闭同步即整本删除，不碰你的其他日程。

<p align="center">
  <img src="docs/screenshots/home-widgets.png" width="32%" alt="今日课表与近期考试">
  <img src="docs/screenshots/live-notice.png" width="32%" alt="安卓实时倒计时">
</p>

### 外观、分享与备份

- **[手环提醒与离线课表](docs/wearables.md)**　在「设置 → 手环与课表」选择品牌和型号。也可在「课表与存档」左滑其他课表，点「分享 → 分享至手环」。可用手机通知、提醒日历和相册表盘图片。部分小米手环可导出 BIN 或 RPK，Amazfit Band 7 可导出 Zeus 工程。离线应用沿用手表版的小咕嘎和进度环，首页上滑看今天和考试，下滑查未来七天。请停用有重启反馈的[小米手环 7](docs/mi-band-7.md) 1.3.0 旧包。
- **外观**：深浅色手动切换或跟随系统，界面主色可选；支持课表背景图裁切、壁纸取色、遮罩与模糊，课程块颜色、透明度、行高、文字颜色和字号均可细调。
- **分享与备份**：「分享课表」可导出完整备份、课程明细 JSON、CSV（按 WakeUp 课程表模板，可直接导进 WakeUp）、ICS 和本周课表图片。换手机或卸载前导出一份完整备份，导入时会恢复为一张新课表。

<p align="center">
  <img src="docs/screenshots/today-dark.png" width="32%" alt="深色模式下的今天">
  <img src="docs/screenshots/week-dark.png" width="32%" alt="深色模式下的周课表">
</p>

<p align="center"><sub>截图来自 Android 模拟器，课表使用演示数据。</sub></p>

## 支持的学校

内置 **334 个教务入口**（按学校名称去重为 299 个）、320 个不同的适配脚本，来自 [拾光课程表](https://github.com/ShiGuangSchedule/shiguang_warehouse)、[南哪课表](https://github.com/WheretoSleepinNJU/NJU-Class-Shedule-Flutter) 的开源适配和本项目自有适配。334 个入口均通过 Android 离线启动检查，16 个入口另有合成课表用例。[@zqs74](https://github.com/zqs74) 在 [#12](https://github.com/zhouwu97/guga-class/pull/12) 中报告，已用本人账号在 Android 17 真机核对东莞理工学院原版适配脚本的导入结果。实际登录和导入仍取决于学校系统。

- [逐项学校矩阵](docs/school-matrix.md)：每个入口的来源、教务类型和验证状态
- [校外可达性](docs/school-reachability.md)：部分学校只允许校内或国内网络访问
- [逐脚本静态审计](docs/adapter-audit.tsv)

找不到你的学校？先试「用教务网址导入」；仍然不行，欢迎提 Issue 附上教务系统类型和登录页地址，或参照[参与适配](#参与适配)提交 PR。

## 隐私

- **数据本地保存**：无需注册，课表保存在 App 私有目录，不自动同步到云端。完整版的聊天记录、长期记忆和复习计划均保存在本机私有目录（会话与记忆使用系统安全存储密钥做 AES-256-GCM 加密），不进入课表备份。
- **教务登录**：登录在系统 WebView 中完成。自愿开启自动填入后，学号和密码保存在本机系统安全存储，仅填入绑定学校登记的 HTTPS 登录页面，交由学校网页处理。关闭开关不会删除记录，可在「设置 → 学校 → 学号密码」清除。凭据不进入课表存档或 AI 对话。每张课表的学校登录相互隔离，可随时「断开学校连接」。
- **适配有内置兜底**。Android 完整版会从 Gitee 自动同步学校适配，失败时尝试 GitHub。通过 Ed25519 签名与 SHA-256 摘要校验后，新增学校会出现在导入页。可在「设置 → 关于 → 学校适配」手动更新或恢复内置。应用商店版只使用随包脚本，桥接代码始终随包发布。
- **网络请求透明**。打开教务、读取校徽、检查更新、同步适配和主动使用咕嘎 AI 时会联网。Android 完整版的「自动检查更新」默认开启。首次启动即可同步适配，打开导入页或开始搜索时也会按需检查，成功后 15 分钟内不会重复请求。App 新版只提醒。可随时关闭自动更新，进入后台会取消请求。更新只请求 GitHub、Gitee 及构建时内置镜像，不发送课表、搜索词、学校选择、账号或设备标识（服务器仍可见 IP 和请求文件名）。
- **AI 外发边界**　完整版对话会将消息、选中的图片、对话上下文、按需读取的文档片段、你确认发送的 PDF 正文或课表与考试查询结果发送到你填写的第三方接口。API Key 和 MCP 令牌存于系统安全存储，不进课表备份。删除本机记忆与删除聊天记录相互独立，清理本机数据无法删除第三方服务商已保存的内容。外部 AI 提示词含课程与考试安排，分享前请核对。iOS 的远程适配与自动检查须完成平台验收后再开放。
- **权限按需申请**：通知、精确闹钟、日历、相机与相册都在你打开对应功能时才申请。

更细的存储、会话隔离和证书处理见 [技术说明](docs/technical-notes.md)。

## 常见问题

<details>
<summary>应用商店版和 GitHub 完整版怎么选？</summary>

只想纯粹看课表、导教务、用桌面小组件和提醒，选**应用商店版**即可（包内不含任何模型调用代码，但仍可复制提示词配合任意外部 AI 导入课表）。想把咕嘎当成日常学习工具，使用互动教学图解、读 PDF/Office 课件、排复习计划和长期记忆，请下载 **GitHub 完整版**并填入自己的接口与 API Key。
</details>

<details>
<summary>咕嘎 AI 要钱吗？附件文档会整份上传吗？</summary>

咕嘎本身免费开源，不提供也不代收任何模型费用。应用商店版可复制提示词给你常用的 AI。完整版调用你填写的接口和 API Key，由服务商按量计费。

文档原件不上传。选「发送全部正文」会把本轮所有 PDF 能提取的文字按原页码发给接口，长文可能分批处理，增加请求和费用。选「按需读取」会先发文件名和目录，模型再取所需片段。短文档可能一次读完。其他文档始终按需读取。

安卓完整版还可以手选页图，或点击「整份图文」。后者会分批发送这份 PDF 的全部页图和本轮所有 PDF 的可提取文字，按页整理笔记后回答。确认时请核对文件名和页数。每轮最多请求 9 次，至少留 1 次作答，每批最多 8 张。整份图文合计最多 64 页，若图片较大或模型窗口较小，实际可处理的页数会减少。超出时请拆分文件或手选页图。有文字层时也可只用文字。确认时会显示最少请求次数和整轮时限，单次请求仍可能提前超时。可处理的篇幅受模型窗口和本轮预算限制，分批笔记可能遗漏细节。页图仅随本轮发送，不存入资料库。普通聊天仍可能保存回答中的引文。
</details>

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
<summary>换手机怎么迁移课表和长期记忆？</summary>

课表在旧手机「分享课表」导出完整备份，新手机「导入 → 从文件导入」选这个文件即可。完整版的长期记忆不进课表备份，可在「管理记忆」导出独立口令加密的 `.gugamem` 文件后再到新手机导入。
</details>

<details>
<summary>为什么上课时 iOS 的实时活动没换到下一节？</summary>

iOS 只允许 App 在前台时开始和更新实时活动。下课后打开一次咕嘎，就会切到下一节课。
</details>

## 参与适配

学校适配是一段在教务页面里运行的 JavaScript，读取课表后交给咕嘎的导入预览。新增一所学校大致需要：

1. 把脚本放进 `assets/adapters/`。来自拾光的脚本按 `sg-<目录小写>--<文件名>` 命名，文件头注明本地适配，入口返回导入流程的 Promise。
2. 在 [`assets/schools.json`](assets/schools.json) 登记学校、入口地址、脚本和允许的认证域。
3. 同步上游时更新 [`assets/licenses/adapter-sources.txt`](assets/licenses/adapter-sources.txt) 的固定提交与数量，以及 `tool/audit_apk.py` 和原生测试里的入口总数。
4. 重新生成静态审计：`node tool/audit_adapters.cjs > docs/adapter-audit.tsv`。

配置[学校适配自动发布](docs/adapter-updates.md)后，学校变更合入 `main` 会触发脚本审计、签名、发布和 Gitee 镜像同步。兼容现有桥接和网络策略的新增学校无需重新打包 App。首次启用需配置专用签名密钥、发布带对应公钥的 Android 完整版，并实测国内镜像。

## 开发与构建

环境：Flutter 3.41.8、Dart 3.11.5、JDK 21。应用标识 `app.guga.schedule`，Android 最低 API 24，当前版本 2.0.6+2021。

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

推送 `v1.2.3` 这样的版本标签后，[Release](.github/workflows/release.yml) 会并行运行测试，构建完整版（`full`）和应用商店版（`store`）。每个发行版生成正式签名的 Android arm64 和通用 APK，以及未签名的 iOS IPA，另附手表版 APK 和手表检查更新用的 `guga-watch.json`。测试通过且全部安装包都通过校验后，一起发布到 GitHub Release。App 里的「检查更新」读的就是这里。

```sh
# 1. 同时改 pubspec.yaml 的 version 和 lib/app_info.dart 的 appVersion / appBuild，提交并推送
# 2. 打附注标签，标签说明就是 App 更新弹窗里显示的更新说明
git tag -a v1.0.1 -m "修复沈理「第N周」周次识别"
git push origin v1.0.1
```

- 标签必须和 pubspec 版本一致，否则发布失败。带后缀的标签（如 `v1.1.0-beta.1`）发成预发布，App 不会提示。
- 首次使用前在仓库 Settings → Secrets and variables → Actions 配置：secrets `ANDROID_KEYSTORE_BASE64`、`ANDROID_KEYSTORE_PASSWORD`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_PASSWORD`，variable `GUGA_ADAPTER_PUBLIC_KEY`。
- 手表版有自己的版本号，更新它要改 `watch/app/build.gradle.kts` 的版本和 `watch/app/src/main/res/raw/whatsnew.txt`。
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

### 官网部署

官网与使用文档：[zhouwu97.github.io/guga-class](https://zhouwu97.github.io/guga-class/)。

推送 `main` 分支的 `site/` 改动后，[官网部署工作流](.github/workflows/pages.yml)会先检查下载版本选择逻辑与 JavaScript 语法，再将 `site/` 发布到 GitHub Pages。也可以在 Actions 中手动运行该工作流。

### 项目结构

| 目录 | 内容 |
| --- | --- |
| `lib/` | 今天、课表、外观、提醒和设置，支持切换 AI 与导入入口的玻璃底栏 |
| `lib/features/ai/` | 咕嘎 AI 学习助手：对话运行时、Guga Lang 互动图解、本地文档工具、复习计划、双层加密长期记忆、联网搜索与远程 MCP |
| `lib/features/school_import/`、`lib/features/workspaces/` | 学校导入流程、课表工作簿与文件导入导出 |
| `packages/timetable/` | 课表核心：模型、周视图、编辑与调课、作息与提醒投影，见 [包说明](packages/timetable/README.md) |
| `assets/adapters/` | 随包的学校适配脚本 |
| `shaders/` | 液态玻璃着色器 |
| `site/` | 项目静态官网与在线使用文档 |
| `tool/` | 打包、APK 审计和适配脚本审计工具 |
| [`docs/`](docs/README.md) | 文档索引、助手使用与架构说明、学校适配维护和历次验收记录 |

## 相关项目

- [沈理校园 SYLUlive](https://github.com/zhouwu97/SYLUlive)：作者参与开发的沈阳理工大学校园综合服务 App，提供课表、成绩、学业、食堂和校园社区。[官网](https://sylulive.online/)

## 贡献者

| 贡献者 | 贡献内容 | PR |
| :---: | --- | :---: |
| [<img src="https://avatars.githubusercontent.com/u/74396962?v=4" width="40" height="40" alt=""><br>@zqs74](https://github.com/zqs74) | 适配东莞理工学院本科教务系统，支持导入课表和读取教学周历，并补充离线测试 | [#12](https://github.com/zhouwu97/guga-class/pull/12) |
| [<img src="https://avatars.githubusercontent.com/u/322570055?v=4" width="40" height="40" alt=""><br>@xianzai588](https://github.com/xianzai588) | 增加手环课程与考试提醒，支持在小米手环 7 和 Amazfit Band 7 上离线查看课表 | [#13](https://github.com/zhouwu97/guga-class/pull/13) |

## 致谢与许可

咕嘎课程表的代码以 [MITNC-1.0](LICENSE)（MIT + NO CLAUDE）许可发布，此前已发布的版本仍按 MIT 许可。下列第三方内容沿用各自许可，许可全文随包放在 [assets/licenses](assets/licenses)，App 内「设置 → 第三方许可」可查看。

| 内容 | 来源 | 许可 | 本仓库位置 |
| --- | --- | --- | --- |
| 学校适配，310 个入口、299 个脚本 | [ShiGuangSchedule/shiguang_warehouse](https://github.com/ShiGuangSchedule/shiguang_warehouse/tree/a7d7dde8b8e853bae00b8488eabd5a56fe89a86e)，固定提交 `a7d7dde` | MIT | `assets/adapters/sg-*.js` |
| 南哪课表解析脚本，13 个入口 | [WheretoSleepinNJU/NJU-Class-Shedule-Flutter](https://github.com/WheretoSleepinNJU/NJU-Class-Shedule-Flutter/tree/03ae14ef2799089248b930d8797e72869f8f9639)，固定提交 `03ae14e` | Apache-2.0 | `assets/adapters/nju-*.js` |
| 沈阳理工大学、遵义医科大学适配 | 本项目 | MITNC-1.0 | `assets/adapters/sylu.js`、`zmu.js` |
| 河南工学院青果教务适配 | 本项目，课表解析改编自拾光 `TSU/tsu_01.js` | MITNC-1.0，改编部分保留拾光 MIT 声明 | `assets/adapters/hait.js` |
| 液态玻璃折射与光谱色散 | [Kyant0/AndroidLiquidGlass](https://github.com/Kyant0/AndroidLiquidGlass)，Copyright 2025 Kyant | Apache-2.0 | `shaders/guga_glass.frag`、`shaders/guga_switch.frag` |
| 果冻弹簧动效与方向性菲涅尔光照 | [ruiqichenbiec/design-systems](https://github.com/ruiqichenbiec/design-systems/tree/7a424c93b9be13cf835b91ea67495fec2ec0584e)，Copyright 2026 DayDreamInAReverie | MIT | `lib/glass/dynamics.dart`、上述两个着色器 |
| 导航栏透明光学 | 作者本人的 [zhouwu97/yunkao](https://github.com/zhouwu97/yunkao/tree/6578d132b3ee3ecc85b3f329afdc7c7797b53390)，固定提交 `6578d13`；光学算法来自上面两项，版权声明随之保留 | MIT | `shaders/guga_glass.frag` |
| 玻璃底栏的渲染与按压手感 | 作者本人的液态玻璃组件 | MIT | `lib/glass/glass_bar.dart` |
| 开屏字体 站酷快乐体、Poppins（子集） | The ZCOOL KuaiLe Project Authors、The Poppins Project Authors | SIL OFL 1.1 | `assets/fonts/` |

两个着色器与动效代码的文件头写明了改编范围。其他学校的校徽不随包分发，App 在本机从学校官网读取网站图标。
