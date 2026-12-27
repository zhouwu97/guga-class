# 适配更新维护说明

Android GitHub 完整版默认在前台同步学校目录与适配脚本。商店版和 iOS 仍使用内置资源。更新开关位于「设置 → 关于 → 自动检查更新」，关闭后仍可手动下载。

## 哪些改动可以免发版

首次启用需要发布一次带有自动更新逻辑和对应公钥的 Android 完整版。配置发布流程后，学校 PR 合入 `main` 就能触发独立的资源发布。新目录会在同步完成后立即生效。手动操作入口为「设置 → 关于 → 学校适配」。

- 新增 HTTPS 教务入口、更新目录、作息和 JS 解析规则时，目标版本已有的桥接能力足够即可走资源更新。
- 新增 HTTP 来源时，即使该地址只用于登录回跳，旧版也会拒绝整个资源包。先在新版内置目录和原生网络配置中登记该来源。东莞理工学院的认证会回跳到 `http://jwx.dgut.edu.cn`，因此带此入口的资源包不适用于 2.0.6（build 2021）。课表采集只允许在 HTTPS 教务页执行。
- 需要新桥接方法、证书配置或其他原生改动时，先发布对应 App 版本。资源包不含 `bridge.js`。为旧版保留兼容候选时，须用旧版的内置目录和客户端校验候选资源。

## 启用自动发布和 Gitee 同步

工作流 [Publish school adapters](../.github/workflows/adapter-dist.yml) 只对主分支运行。它会在学校目录、脚本、许可、策略、Android 网络配置或 App 构建号发生变化时运行。也可在 Actions 选择 `main` 手动运行，首次初始化和 Gitee 补同步均走同一流程。

1. 保留原维护者公钥 `vars.GUGA_ADAPTER_PUBLIC_KEY`。原私钥继续离线保存，仍可签发公告和手动发布的适配。
2. 另生成一对专供学校自动发布的 Ed25519 密钥，例如 `python tool/build_adapter_bundle.py keygen --out E:/private/guga-adapter-ci.pem`。在 Actions 变量 `GUGA_ADAPTER_CI_PUBLIC_KEY` 填写输出的 Base64 公钥，在 Actions 密文 `GUGA_ADAPTER_CI_KEY` 填写这把专用私钥的完整 PEM。仅在可信主分支签名步骤读取。禁止复用离线私钥或 APK 签名密钥。客户端仅接受此公钥签发的适配索引，公告仍使用维护者公钥。
3. 配置有目标仓库写入权限的 `secrets.GITEE_TOKEN`。默认镜像为 `chunhezi/guga-class`。改用 `vars.GITEE_REPO` 时也需让客户端的 `giteeRepo` 与实际路径一致。
4. 在正式构建前配置好两把公钥。[Android 发布工作流](../.github/workflows/release.yml) 会将公钥传入完整版并审计 APK。仅含旧公钥的安装包无法验证专用密钥的签名。更换信任的公钥需要更新 App。

工作流先在独立任务中审计脚本并运行测试，再从同一提交构建快照。工具会核对上一版签名和摘要，保留官方 ID，计算变更的学校并递增序号。桥接、网络配置或协议改变时须提高构建号，并保留旧版候选。脚本或目录变化时沿用兼容的最低构建号。没有变化时复用原包和索引。

GitHub 和 Gitee 的 `adapter-dist` 分支保存同一份提交，包含 `index.json` 和对应的不可变资源。只做快进推送。若第二步失败，重新运行即可补同步，不要强推。原 [Gitee mirror](../.github/workflows/gitee-mirror.yml) 仍只负责同步 `main` 上的源码和公告。

## 本地构建与验证

代码不信任任何测试公钥。首次创建离线维护者密钥时使用下列命令。已有密钥时沿用原密钥。离线私钥只存仓库外，勿上传、勿加入构建配置或日志。

```powershell
python tool/build_adapter_bundle.py keygen --out E:/private/guga-adapters.pem
```

父目录需事先存在。命令只输出公开公钥。用该公钥准备构建配置，例如：

```json
{
  "GUGA_ADAPTER_KEY_ID": "release-1",
  "GUGA_ADAPTER_PUBLIC_KEY": "<命令输出的 Base64 公钥>",
  "GUGA_ADAPTER_CI_PUBLIC_KEY": "<自动发布专用 Base64 公钥>"
}
```

默认按以下顺序读取。构建参数 `GUGA_ADAPTER_MIRROR` 可在 GitHub 分支与旧版 Release 之间加入额外的 HTTPS 镜像。

1. `https://gitee.com/chunhezi/guga-class/raw/adapter-dist/`
2. `https://raw.githubusercontent.com/zhouwu97/guga-class/adapter-dist/`
3. `https://github.com/zhouwu97/guga-class/releases/download/adapter-stable-v1/`

产物上线后，在国内测点运行 `python tool/probe_adapter_sources.py --source https://gitee.com/chunhezi/guga-class/raw/adapter-dist/ --source https://raw.githubusercontent.com/zhouwu97/guga-class/adapter-dist/ --key-id adapter-ci-1 --public-key <自动发布公钥> --location "地区/运营商" --output build/source-probe.json`。工具实际下载索引及资源并独立验签、核对摘要，只读取网络，不上传报告。

```powershell
python tool/build_editions.py --update-config E:/private/guga-update-public.json
```

该配置仅传给完整版。完整版 release 缺少或配置了无效公钥时直接构建失败；APK 审计还要求传入同一份 `--update-config`，核对实际二进制含有对应公钥。直接运行 Flutter 的 Android/iOS release 构建也有同样校验；debug 可不配置公钥供本机开发。iOS CI 需设置仓库变量 `GUGA_ADAPTER_PUBLIC_KEY`，尚未完成平台验收的运行能力仍保持关闭。构建时可以设置 `GUGA_UPDATES=false` 禁用远程适配。App 版本与 build 定义于 `lib/app_info.dart`，须与 pubspec 同步。

## 手动生成与验证资源

依赖 Python `cryptography==48.0.1`。固定日期、说明和输入文件以保证产物可复现。先将 `$minBuild`、`$maxBuild` 设为通过验证的最低、最高 App 构建号。两项默认值都是 1，省略会导致当前客户端查不到更新。

```powershell
python tool/build_adapter_bundle.py build --sequence 1 --index-sequence 1 --min-build $minBuild --max-build $maxBuild --date 2026-12-06T00:00:00Z --notes "首次适配基线" --out build/adapter-release
python tool/build_adapter_bundle.py sign --payload build/adapter-release/index-payload.json --key E:/private/guga-adapters.pem --out build/adapter-release/index.json
python tool/build_adapter_bundle.py verify --index build/adapter-release/index.json --public-key "<Base64 公钥>" --extract build/adapter-audit
npm ci --prefix tool --ignore-scripts
node tool/audit_adapters.cjs build/adapter-audit/1
```

脚本与目录从 assets 提取，远程包的 `path` 统一规范为随包逻辑路径；上游出处保留在许可来源说明中。协议限额只定义在 `assets/adapter-policy.json`，客户端与打包器共用。包内不含桥接脚本、登录凭据或课表。序号不可复用；通过 `--previous-index`、`--public-key` 可保留旧客户端需要的已签名兼容候选，之前的包文件仍须与索引一同保留。

旧版手动发布使用固定预发布 Release `adapter-stable-v1`。先上传不可变资源文件并同步镜像，下载复验后再覆盖 `index.json`。资源名为 `adapters-<序号>-<摘要前12位>.json`。各源共享序号空间，切勿独立发布同序号的不同内容。签名不能替代脚本审查。

发布错误时发更高序号修复包，用户也可恢复内置。不要覆盖旧包内容或回退索引。保留被索引引用的附件及最近三个序号，最后再清理其余附件。

## 客户端行为

- 冷启动首帧约 5 秒后和回前台检查到期。安装、升级、发行版转换的首次启动立即允许检查适配，App 版本与公告仍跳过首日。常规检查按成功 24 小时、失败 6 小时分别记录。
- 打开导入页或从空搜索词开始搜索时，适配按成功 15 分钟、失败 5 分钟节流。只请求公共资源，不上传搜索词。目录先显示本地内容，更新后保留搜索词并重新筛选。关闭自动更新会取消自动请求，退到后台也会取消下载。
- 自动检查优先采用首个验签成功的索引，发现更高兼容版本就下载并验证。手动检查遍历各源并保留「下载并应用」。应用前再次验签并核对摘要、兼容范围、目录与许可。失败时保留原快照。恢复内置后自动跳过刚撤回的版本，仍能手动重装。
- 设置红点按“已读版本”记录。查看后红点消失，详情页仍保留下载入口；更高版本再次提醒。
- 缓存目录扫描、文件读取、签名与摘要校验、严格 JSON 解析在后台 isolate 执行；每个缓存文件只计算一次摘要。下载后的大包校验同样在后台执行。
- 采集快照包含内存中的源码，不依赖磁盘文件存活。当前实现保留已验证的磁盘快照作为恢复高水位的证据；不会自动激活未提交快照。状态损坏时使用内置，再从签名快照重建序号。
- 启动校验并提交高水位后清理历史快照，保留当前激活快照、最高索引序号与最高资源序号的签名证据（可能为同一包）。恢复内置后仍保留必要证据，以便 state.json 损坏时重建序号；已打开的采集页持有源码内存，不受磁盘清理影响。

## 验证入口

```powershell
python tool/test_adapter_bundle.py
python tool/test_adapter_dist.py
flutter analyze
flutter test
flutter test --dart-define=GUGA_EDITION=full
python tool/build_editions.py --update-config E:/private/guga-update-public.json
```

Android 原生夹具支持候选包：把已签名验证过的资源 JSON 复制到目标 App 私有 `files/adapter-candidate.json` 后，运行 README 的 instrumentation 命令并追加 `-e adapterBundle adapter-candidate.json`。桥接仍从 APK 读取，所有原有合成夹具与目录冒烟都使用候选脚本。参数仅在测试 APK 中存在。

检查资源下载、取消、恢复内置、进程中断后恢复、离线冷启动、商店版覆盖完整版及返回完整版。真实教务登录和课程正确性需学校账号另行核对，冒烟或合成夹具通过不等于真人验证。Windows 上无法验证 iOS，iOS 默认关闭不作为已通过验收。
