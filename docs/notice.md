# 公告与远程提示维护说明

GitHub/Gitee 完整版每 24 小时读取一次仓库里的 `runtime/notice.json`（先读 Gitee，失败再读 GitHub），用于：

- **公告**：首页弹一次，关于页「公告」里能随时查看。
- **学校故障提示**：在导入页对应学校下面显示一行橙色提示。
- **常用链接**：显示在关于页「常用链接」。

商店版不读取这些内容。

## 文件格式

编辑 `runtime/notice.src.json`（明文，不会被 App 读取）：

```json
{
  "type": "guga-notice",
  "sequence": 2,
  "announcements": [
    {
      "id": "2026-12-exam-week",
      "title": "考试周课表提醒",
      "body": "考试周部分学校会调整课表，导入后请核对。",
      "until": "2027-01-20T00:00:00+08:00",
      "link": { "title": "查看说明", "url": "https://gitee.com/chunhezi/guga-class" }
    }
  ],
  "schools": [
    { "id": "sylu", "message": "教务系统维护中，预计 12 月 15 日恢复", "until": "2026-12-16T00:00:00+08:00" }
  ],
  "links": [
    { "title": "反馈 QQ 群", "url": "https://qm.qq.com/..." }
  ]
}
```

- `sequence` 每次发布都要加 1。App 不会接受比已经见过的更小的序号，防止旧文件被重新推送。
- 公告按 `id` 记录是否看过，**改内容要换新 id** 才会再弹。
- 每一条都可以带 `until`（过期后不显示）、`minBuild` / `maxBuild`（只对这个构建号范围内的 App 生效，构建号见 `lib/app_info.dart` 的 `appBuild`）。
- 学校 `id` 与 `assets/schools.json` 里的 `id` 一致。
- 链接只能是 HTTPS，域名限于 gitee.com、github.com、qq.com、wjx.cn、wjx.top、feishu.cn（含子域名），其他链接会被丢弃。名单在 `lib/updates/notice.dart` 的 `noticeLinkHosts`。

## 签名与发布

用学校适配的同一把私钥签名（私钥只放仓库外）：

```powershell
python tool/build_adapter_bundle.py sign --payload runtime/notice.src.json --key E:/private/guga-adapters.pem --out runtime/notice.json
```

然后提交并推送到 `main`。[Gitee 同步](../.github/workflows/gitee-mirror.yml) 会把 `main` 推到 Gitee，配置了 `secrets.GITEE_TOKEN` 才会执行。没签名、签错或者类型不是 `guga-notice` 的文件，App 一律不显示。
