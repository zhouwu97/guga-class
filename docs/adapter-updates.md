# 适配更新维护说明

Android GitHub 完整版具备手动资源更新与前台低频检查；商店版保持随包适配。iOS 新增能力默认关闭，须在 macOS/iOS 完成验收后另行开放。更新检查不自动下载或执行资源。

## 哪些改动可以免发版

Android 完整版可通过「设置 → 关于 → 学校适配 → 下载并应用」安装签名资源。发布到更新源后才可用，合并学校 PR 不会自动发布。用户可以恢复内置适配。

- 新增 HTTPS 教务入口、更新目录、作息和 JS 解析规则时，目标版本已有的桥接能力足够即可走资源更新。
- 新增 HTTP 来源时，即使该地址只用于登录回跳，旧版也会拒绝整个资源包。先在新版内置目录和原生网络配置中登记该来源。东莞理工学院的认证会回跳到 `http://jwx.dgut.edu.cn`，因此带此入口的资源包不适用于 2.0.6（build 2021）。课表采集只允许在 HTTPS 教务页执行。
- 需要新桥接方法、证书配置或其他原生改动时，先发布对应 App 版本。资源包不含 `bridge.js`。为旧版保留兼容候选时，须用旧版的内置目录和客户端校验候选资源。

## 发布前配置

代码不信任任何测试公钥。公开发布前必须由维护者生成发布密钥；私钥只存仓库外，勿上传、勿加入构建配置或日志。

```powershell
python tool/build_adapter_bundle.py keygen --out E:/private/guga-adapters.pem
```

父目录需事先存在。命令只输出公开公钥。用该公钥准备构建配置，例如：

```json
{
  "GUGA_ADAPTER_KEY_ID": "release-1",
  "GUGA_ADAPTER_PUBLIC_KEY": "<命令输出的 Base64 公钥>",
  "GUGA_ADAPTER_MIRROR": "https://cdn.jsdelivr.net/gh/zhouwu97/guga-class@adapter-dist/"
}
```

镜像地址是待验收候选，不是已上线承诺。`adapter-dist` 必须由维护者授权创建并同步；实现工作不会推送分支或创建 Release。主源固定为 `https://github.com/zhouwu97/guga-class/releases/download/adapter-stable-v1/`，默认不加入未上线的镜像。国内不同运营商需实测同一份索引及 4.8 MB 资源的下载和摘要，保留时间、网络位置、状态码和耗时。仅从当前开发机请求成功不能证明国内可达。

产物上线后，在国内测点运行 `python tool/probe_adapter_sources.py --source <主源> --source <镜像基地址> --public-key <公钥> --location "地区/运营商" --output build/source-probe.json`。工具实际下载索引及资源并独立验签、核对摘要，只读取网络，不上传报告。

```powershell
python tool/build_editions.py --update-config E:/private/guga-update-public.json
```

该配置仅传给完整版。完整版 release 缺少或配置了无效公钥时直接构建失败；APK 审计还要求传入同一份 `--update-config`，核对实际二进制含有对应公钥。直接运行 Flutter 的 Android/iOS release 构建也有同样校验；debug 可不配置公钥供本机开发。iOS CI 需设置仓库变量 `GUGA_ADAPTER_PUBLIC_KEY`，尚未完成平台验收的运行能力仍保持关闭。构建时可以设置 `GUGA_UPDATES=false` 禁用远程适配。App 版本与 build 定义于 `lib/app_info.dart`，须与 pubspec 同步。

## 生成与验证资源

依赖 Python `cryptography==48.0.1`。固定日期、说明和输入文件以保证产物可复现。先将 `$minBuild`、`$maxBuild` 设为通过验证的最低、最高 App 构建号。两项默认值都是 1，省略会导致当前客户端查不到更新。

```powershell
python tool/build_adapter_bundle.py build --sequence 1 --index-sequence 1 --min-build $minBuild --max-build $maxBuild --date 2026-12-06T00:00:00Z --notes "首次适配基线" --out build/adapter-release
python tool/build_adapter_bundle.py sign --payload build/adapter-release/index-payload.json --key E:/private/guga-adapters.pem --out build/adapter-release/index.json
python tool/build_adapter_bundle.py verify --index build/adapter-release/index.json --public-key "<Base64 公钥>" --extract build/adapter-audit
npm ci --prefix tool --ignore-scripts
node tool/audit_adapters.cjs build/adapter-audit/1
```

脚本与目录从 assets 提取，远程包的 `path` 统一规范为随包逻辑路径；上游出处保留在许可来源说明中。协议限额只定义在 `assets/adapter-policy.json`，客户端与打包器共用。包内不含桥接脚本、登录凭据或课表。序号不可复用；通过 `--previous-index`、`--public-key` 可保留旧客户端需要的已签名兼容候选，之前的包文件仍须与索引一同保留。

发布使用一个固定预发布 Release `adapter-stable-v1`。先上传不可变资源文件并同步镜像，下载复验后再覆盖 `index.json`。资源名为 `adapters-<序号>-<摘要前12位>.json`。所有平台能力、域名变更和校验错误都应在公开前验证；签名只证明来源，不能替代脚本审查。

发布错误时发更高序号修复包，用户也可恢复内置。不要覆盖旧包内容或回退索引。保留被索引引用的附件及最近三个序号，最后再清理其余附件。

## 客户端行为

- 冷启动首帧约 5 秒后和回前台检查到期；安装/升级/发行版转换的首次启动不联网检查。
- App 与适配成功后 24 小时再查，失败后 6 小时可重试，分别记录。默认开关可在设置关闭，关闭会取消进行中的自动请求。进入 paused/hidden 或退出应用时取消手动与自动请求，管理页也会取消下载；通知栏、权限框触发的 inactive 不取消。
- 自动只拉签名索引，首个有效源成功即停；手动检查遍历所有源，选最高已验证索引的兼容候选。候选经过签名校验才显示，应用时再次验签并核对摘要、兼容范围、目录与许可。
- 设置红点按“已读版本”记录。查看后红点消失，详情页仍保留下载入口；更高版本再次提醒。
- 缓存目录扫描、文件读取、签名与摘要校验、严格 JSON 解析在后台 isolate 执行；每个缓存文件只计算一次摘要。下载后的大包校验同样在后台执行。
- 采集快照包含内存中的源码，不依赖磁盘文件存活。当前实现保留已验证的磁盘快照作为恢复高水位的证据；不会自动激活未提交快照。状态损坏时使用内置，再从签名快照重建序号。
- 启动校验并提交高水位后清理历史快照，保留当前激活快照、最高索引序号与最高资源序号的签名证据（可能为同一包）。恢复内置后仍保留必要证据，以便 state.json 损坏时重建序号；已打开的采集页持有源码内存，不受磁盘清理影响。

## 验证入口

```powershell
python tool/test_adapter_bundle.py
flutter analyze
flutter test
flutter test --dart-define=GUGA_EDITION=full
python tool/build_editions.py --update-config E:/private/guga-update-public.json
```

Android 原生夹具支持候选包：把已签名验证过的资源 JSON 复制到目标 App 私有 `files/adapter-candidate.json` 后，运行 README 的 instrumentation 命令并追加 `-e adapterBundle adapter-candidate.json`。桥接仍从 APK 读取，所有原有合成夹具与目录冒烟都使用候选脚本。参数仅在测试 APK 中存在。

检查资源下载、取消、恢复内置、进程中断后恢复、离线冷启动、商店版覆盖完整版及返回完整版。真实教务登录和课程正确性需学校账号另行核对，冒烟或合成夹具通过不等于真人验证。Windows 上无法验证 iOS，iOS 默认关闭不作为已通过验收。
