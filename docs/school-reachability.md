# 内置学校教务入口可达性

- 检测时间从 2026-12-04T16:13:54+08:00 到 2026-12-04T16:14:28+08:00，总耗时 34.5 秒。
- 检测网络为本机校外网络（Windows），系统 DNS 和 TCP 出站经过 Mihomo TUN。Python 使用系统解析器和 TCP 套接字。
- 共 329 个 ID、325 个不同 URL。313 个 URL 的某次 DNS 解析出现 `198.18.0.0/15` 地址。
- 代理映射地址表示本机解析成功。出口解析失败仍可能表现为断连或超时。
- 16 路并发。每跳 TCP 限 8 秒，每个 URL 的请求阶段共限 20 秒，最多跟随 5 跳。开启瞬时失败重试，本轮有 61 个 URL 重试一次。
- 用手机浏览器 User-Agent 匿名发送 GET，以最终响应头计时。TLS 使用 Python 默认系统信任库校验证书链和主机名。证书链复查只读取握手数据。
- 82 个 HTTP URL 在最终一次尝试中有 7 个遇到 HTTP→HTTPS 重定向。每次尝试的升级情况记录在 TSV 的错误详情列。

## 结论计数

| 结论 | ID | 去重 URL |
| --- | --- | --- |
| 可打开 | 258 | 254 |
| 超时 | 4 | 4 |
| DNS 失败 | 0 | 0 |
| 连接被拒 | 60 | 60 |
| 证书错误 | 1 | 1 |
| HTTP 错误码 | 6 | 6 |

`可打开` 对应 HTTP 2xx。检测范围为匿名 HTTP 响应，页面渲染与登录功能需要在客户端另行验证。`连接被拒` 归入 TCP 拒绝、连接中断、TLS 协议错误及未收到有效 HTTP 响应等。本轮这组包含 36 个 TLS 阶段断连、22 个 HTTP 响应前断连、2 个 TLS 握手警报。重定向失败时，最终 URL 对应失败的那一跳。耗时为请求阶段各次尝试之和。

## 证书错误

| 学校 | ID | TLS 域名或地址 | 问题类型 | 叶证书签发方 | 服务器发送的证书链 |
| --- | --- | --- | --- | --- | --- |
| 菏泽学院 | sg/HZU | 222.206.176.102 | 域名不匹配 | CN=DigiCert Basic OV G2 TLS CN RSA4096 SHA256 2022 CA1, O=DigiCert, Inc., C=US | 2 张 · *.hezeu.edu.cn → DigiCert Basic OV G2 TLS CN RSA4096 SHA256 2022 CA1（OpenSSL）。由学校核实证书覆盖的官方教务入口 |

## 超时

| 学校 | ID | 失败 URL | 详情 |
| --- | --- | --- | --- |
| 湖南商务职业技术学院 | sg/HNVCC_01 | http://jwxt.hnvcc.edu.cn/ | HTTP→HTTPS=否，HTTP timed out |
| 广西电力职业技术学院 | sg/GXDLXY_01 | https://jw.gxdlxy.com/jsxsd/framework/xsMain.jsp | TLS _ssl.c:993: The handshake operation timed out |
| 文华学院 | sg/WENHUA_01 | https://jw1.hustwenhua.net/jwglxt/xtgl/login_slogin.html | HTTP The read operation timed out |
| 吉林大学 | sg/JLU_01 | https://iedu.jlu.edu.cn/ | TLS _ssl.c:993: The handshake operation timed out |

## DNS 失败

无。

## App 建议

### 补中间证书

优先联系学校让服务器发送完整中间证书链。需要兼容时，可参考沈阳理工大学的做法，在 `android/app/src/main/res/xml/school_network_security.xml` 按域配置经核验的中间 CA。过期和域名不匹配分别由学校更新证书或修正入口域名。自签名入口由学校换用受信任的证书或提供官方访问入口。

本轮证书复查未发现可确认需要补中间 CA 的入口。

### 校园网或学校 VPN

对校外访问失败的私网地址和标注校园网的入口，优先提示用户连接校园网或使用学校 VPN。同校可达的 VPN 入口可优先显示。对其他超时、断连或 DNS 失败的入口，先用国内公网和校园网或学校 VPN 分别复测，再确认学校的访问策略。

| 学校 | ID | 访问限制线索 | 本机结果 | 可达的同校 VPN 入口 ID |
| --- | --- | --- | --- | --- |
| 重庆科技大学 | sg/CQUST_03 | 入口名称“重庆科技大学本科教务 (IPv4/校园网)” | 连接被拒 | sg/CQUST_01 |
| 武汉商学院 | sg/WBU_02 | 入口名称“武汉商学院-校园网访问” | 连接被拒 | sg/WBU_03 |
| 华南理工大学 | sg/SCUT_02 | 入口名称“华南理工大学内网适配教务” | 连接被拒 | sg/SCUT_01 |
| 呼和浩特民族学院 | sg/IMNC_02 | 入口名称“已连接校园网？” | 连接被拒 | sg/IMNC_01 |
| 江苏电子信息职业学院 | sg/JSEI_02 | 入口名称“江苏电子信息职业学院（校园网）” | 可打开 | sg/JSEI_01 |
| 四川机电职业技术学院 | sg/SCEMI_01 | 私网 IP 192.168.73.155 | 连接被拒 | — |

## 复核（2026-12-04）

- 本机 Mihomo 对 `edu.cn` 按域名规则走直连（`DomainSuffix edu.cn → DIRECT`），检测结果反映国内校外网络，不是境外节点被学校拦截。
- 60 个「连接被拒」用放宽兼容性的 TLS（允许旧式重协商、`SECLEVEL=0`、TLS 1.0 起，证书照常校验）重试：
  - 5 个握手成功：沈阳理工大学（`sylu/undergraduate`，仅支持 `AES256-SHA`）、河南工学院（`hait/undergraduate`，仅支持 `AES128-SHA`）、济源职业技术学院、福州英华职业学院、南京信息工程大学，另有重庆城市科技学院的 HTTP 入口返回 200。Python 默认 TLS 配置不接受这类旧套件，Android System WebView 145 可以打开：模拟器 Chrome 145 实测沈阳理工登录页正常显示。这 6 个按「可打开」计。
  - 其余 54 个在直连下仍被服务器断开（TLS 握手中途 EOF 或 HTTP 空响应），模拟器 Chrome 打开北京邮电大学同样是 `ERR_CONNECTION_RESET`。这些入口在校外网络打不开，App 内会显示「连上校园网或学校 VPN 后再试」。
- 复核后：可打开 264，校外打不开 54，超时 4，HTTP 错误码 6，证书错误 1（菏泽学院入口用 IP，证书只覆盖 `*.hezeu.edu.cn`）。

### 第二轮复核：错误码、超时与证书（模拟器 Chrome 145 实测）

- 兰州理工大学、兰州大学、西南大学、南京师范大学的 412 是瑞数反爬挑战页（响应体含 `$_ts`），浏览器执行 JS 后正常进入登录页，按「可打开」计。App 的 Android 端原来会把主框架 412 报成「服务器返回 412」，已改为不报；检测脚本也把 412 计为可打开。
- 广西电力职业技术学院：原入口 `/jsxsd/framework/xsMain.jsp` 在 Chrome 里是 404，`/jsxsd/` 是强智登录页，入口已改。适配脚本的课表请求原来写死 VPN 域名 `jw.vpn.gxdlxy.com`，从 `jw.gxdlxy.com` 登录时跨域带不上登录态，已改为相对路径，两个入口通用。Python 握手被断开、Chrome 能连上，属于服务器按 TLS 指纹放行。
- 菏泽学院：`jwxt.hezeu.edu.cn`（222.206.176.104）在校外被重置连接，IP 入口能连上但证书只覆盖 `*.hezeu.edu.cn`。App 不放行证书错误，需要学校提供带有效证书的域名入口，入口暂不改。
- 南开大学研究生系统 403、哈尔滨工业大学 ivpn 地址 404：校外被拦或 VPN 地址失效，没有可核实的替代入口，暂不改。
- 湖南商务职业技术学院、文华学院、吉林大学：Chrome 30 秒仍是白屏，属于校外超时；吉林大学已有 WebVPN 入口 `sg/JLU_02`。
- 第二轮后：可打开 269，校外打不开 54，超时 3，HTTP 错误码 2，证书错误 1。
