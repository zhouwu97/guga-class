# 适配更新实现与验证记录

初验日期：2026-12-06；审阅修复复核日期：2026-12-07。实现范围为 Android GitHub 完整版；iOS 新能力保持关闭。未提交、推送或公开发布。

## 已验证

| 检查 | 结果 |
| --- | --- |
| App `flutter analyze` | 无问题 |
| 商店版 `flutter test` | 73 项通过 |
| 完整版 `flutter test --dart-define=GUGA_EDITION=full` | 73 项通过 |
| 课表核心包 analyze / test | 无问题，30 项通过 |
| Python 资源生成、签名与验证回归 | 3 项通过 |
| Python / Dart Ed25519 与 SHA-256 共享测试向量 | 通过；测试公钥不进入正式信任配置 |
| 候选资源还原后的静态审计 | 329 个学校入口完成审计 |
| Android System WebView 候选资源测试 | 22 项通过，包含全目录启动与已有解析夹具 |
| 双版 arm64 release 构建与 APK 审计 | 通过；商店包无 App 更新接口及适配下载源地址，完整版包含对应能力 |

更新相关测试覆盖签名/摘要篡改、重复 JSON 键、未知密钥、缺许可、删除学校 ID、新增 HTTP 域、镜像回退、协议降级和跳转次数、响应流大小限制、取消、状态写入失败、损坏状态重建高水位、恢复内置、已打开快照保持、默认开关、首次启动跳过、24 小时节流、6 小时失败退避、两类检查独立、请求共用和已读红点。

候选资源为当前随包基线，共 329 个入口、315 个学校脚本；JSON 4,809,538 字节，SHA-256 为 `dac15ae67b535dd4f5c7759f61d03e639844e469eab54d4bdb234f2d1e611117`。候选仅使用公开测试密钥做本地链路验证，不是可公开发布的签名资源。

本地结果日志在 `build/`：`analyze.log`、`store-tests.log`、`full-tests.log`、`core-tests.log`、`native-candidate-tests.log`、`candidate-adapter-audit.tsv`、`edition-build.log`。构建产物在 `build/editions/`。

## 尚未完成的发布验收

- 维护者生成并保管正式私钥，将公钥通过构建配置加入完整版；缺少或配置了无效公钥时，完整版 release 已被构建入口与审计阻止；debug 仍可供本机开发。
- 授权创建固定预发布 Release 与镜像发布分支，上线签名索引和资源包；本次未执行远程写操作。
- 镜像候选为 jsDelivr 的专用产物分支。当前开发网络读取 `@main/assets/schools.json` 返回 200，但 `@adapter-dist/index.json` 返回 404；GitHub 固定资源源请求未成功。现阶段不能将未上线的候选镜像加入默认源，也不能据此声称国内可达。需在国内运营商测点使用源探测工具复验。
- Android 真实弱网/代理体验、杀进程在各提交点的设备验收，以及跨发行版覆盖安装的实际设备验收；目前以单元故障注入、生命周期取消测试与 APK 审计覆盖，不冒充设备验收。
- iOS 设备与 macOS 构建验证，完成前不开放其远程适配和自动检查。
- 学校账号真实登录、真实课表正确性，以及公开 Release 与 App `releases/latest` 的线上联调；合成夹具和离线冒烟不替代这些检查。

正式发布步骤与构建参数见 [适配更新维护说明](adapter-updates.md)。

## 2026-12-07 审阅修复复核

- 采用严格发布策略：双版脚本和 APK 审计必须提供公开更新配置；Android 直接 release 构建也会校验。已实际运行缺公钥构建，确认失败于 `:app:validateAdapterReleaseKey`。配置有效公钥后的双版构建与审计通过，错配公钥的 APK 审计被拒绝。
- iOS Xcode 构建阶段同样接入校验，shell 失败即停止；校验脚本的 Release/Debug、完整版/商店版场景已通过 Python 测试。未在本机执行 Xcode 实际构建，iOS 新能力继续关闭。
- 缓存读取、验签、摘要和严格 JSON 解析移入后台 isolate；每个文件只计算一次摘要。约 4.5 MB、30 候选的同机测试样本，修复前总耗时约 1300 ms、主 isolate 最大心跳间隔约 1249 ms；修复后独立样本约 173 ms / 7.5 ms，并发回归运行约 202–325 ms / 8–16 ms。这是开发环境样本，不能视为所有真机的帧耗时保证。
- 下载后再检查的组件测试不再出现取消行或进度条；真实组件生命周期覆盖 inactive 保持下载、hidden 取消下载。检查服务覆盖 inactive 保持请求、paused 取消请求。
- 两个更新红点复用同一圆点组件；学校适配、自动检查与关于行直接放入 IosGroup。Android 模拟器已截图核对分隔线，并实际加载约 4.8 MB 的签名缓存显示为“已更新 · 1 / 329 所学校”；之后恢复原缓存。物理真机未连接。
- GitHub Accept 请求头已恢复；404 使用结构化状态码判断，500 和异常文案中出现 HTTP 404 都不会被当成“无 Release”。

本轮 App 分析无问题，两个发行版各 73 项测试通过；Python 发布配置 3 项与资源工具 3 项测试通过。日志位于 `build/review-analyze.log`、`build/review-store-tests.log`、`build/review-full-tests.log`、`build/review-build.log`、`build/release-no-key.log`、`build/review-wrong-key-audit.log`；界面截图为 `build/review-settings.png`、`build/review-cache.png`。

正向构建使用公开测试向量公钥，仅验证链路。对应完整版 APK 已移至 `build/review-editions/guga-1.0.0-1-full-test-key-arm64.apk`，不可作为正式发布包；正式发布仍须维护者自己的公钥和已上线的签名源。本次未提交或推送。
