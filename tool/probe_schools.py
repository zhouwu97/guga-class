"""Probe the bundled school URLs with anonymous GETs. Run with python -I."""

from __future__ import annotations

import argparse
import csv
import http.client
import http.cookiejar
import io
import ipaddress
import json
import queue
import re
import shutil
import socket
import ssl
import subprocess
import tempfile
import threading
import xml.etree.ElementTree as ET
from collections import Counter
from concurrent.futures import Future, ThreadPoolExecutor, as_completed
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from time import monotonic
from urllib.parse import quote, urljoin, urlsplit
from urllib.request import Request


ROOT = Path(__file__).resolve().parents[1]
RES = ROOT / "android/app/src/main/res"
WORKERS = 16
CONNECT_TIMEOUT = 8
REQUEST_TIMEOUT = 20
MAX_REDIRECTS = 5
USER_AGENT = (
    "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
)
OUTCOMES = ("可打开", "超时", "DNS 失败", "连接被拒", "证书错误", "HTTP 错误码")
OPEN, TIMEOUT, DNS, CONNECTION, CERTIFICATE, HTTP = OUTCOMES
CHAIN_ERROR = "缺中间证书/不受信任链"
REDIRECT_CODES = {301, 302, 303, 307, 308}
PEM_PATTERN = re.compile(rb"-----BEGIN CERTIFICATE-----\s+.*?-----END CERTIFICATE-----", re.S)
PRIVATE_NETWORKS = tuple(map(ipaddress.ip_network, ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "fc00::/7")))
BENCHMARK_NETWORK = ipaddress.ip_network("198.18.0.0/15")


def remaining(deadline):
    duration = deadline - monotonic()
    if duration <= 0:
        raise TimeoutError("已用完时限")
    return duration


class Resolver:
    """Bound the caller's wait on the blocking system resolver."""

    def __init__(self):
        self.requests = queue.Queue()
        for _ in range(WORKERS):
            threading.Thread(target=self.worker, daemon=True).start()

    def worker(self):
        while True:
            future, host, port = self.requests.get()
            if future.set_running_or_notify_cancel():
                try:
                    future.set_result(socket.getaddrinfo(host, port, type=socket.SOCK_STREAM))
                except OSError as error:
                    future.set_exception(error)

    def resolve(self, host, port, deadline):
        future = Future()
        self.requests.put((future, host, port))
        try:
            return list(dict.fromkeys(future.result(timeout=remaining(deadline))))
        except TimeoutError as error:
            future.cancel()
            raise TimeoutError("DNS 解析超过时限") from error


def connect(addresses, deadline):
    deadline = min(deadline, monotonic() + CONNECT_TIMEOUT)
    errors = []
    for index, (family, kind, protocol, _, address) in enumerate(addresses):
        stream = socket.socket(family, kind, protocol)
        try:
            stream.settimeout(remaining(deadline) / (len(addresses) - index))
            stream.connect(address)
            return stream, address[0]
        except OSError as error:
            stream.close()
            errors.append((address[0], error))
    detail = " / ".join(f"{address} {error}" for address, error in errors)
    if any(isinstance(error, TimeoutError) for _, error in errors):
        raise TimeoutError(detail)
    raise OSError(detail or "DNS 未返回可连接地址")


class DeadlineReader(io.RawIOBase):
    def __init__(self, stream, deadline):
        self.stream = stream
        self.deadline = deadline

    def readable(self):
        return True

    def readinto(self, buffer):
        self.stream.settimeout(remaining(self.deadline))
        return self.stream.recv_into(buffer)

    def makefile(self, mode):
        return io.BufferedReader(self)


def request_headers(stream, url, host, port, cookies, deadline):
    parts = urlsplit(url)
    target = quote(parts.path or "/", safe="/%!$&'()*+,;=:@")
    if parts.query:
        target += "?" + quote(parts.query, safe="/?%!$&'()*+,;=:@")
    headers = {"User-Agent": USER_AGENT, "Accept": "text/html,*/*;q=0.8", "Connection": "close"}
    request = Request(url, headers=headers)
    cookies.add_cookie_header(request)
    stream.settimeout(remaining(deadline))
    connection = http.client.HTTPConnection(host, port)
    host_header = f"[{host}]" if ":" in host else host
    if parts.port is not None:
        host_header += f":{port}"
    connection.sock = stream
    connection.request("GET", target, headers={"Host": host_header, **dict(request.header_items())})
    with http.client.HTTPResponse(DeadlineReader(stream, deadline), method="GET") as response:
        response.begin()
        cookies.extract_cookies(response, request)
        return response.status, response.reason, response.getheader("Location")


def certificate_type(code):
    if code == 10:
        return "过期"
    if code in (62, 64):
        return "域名不匹配"
    if code in (18, 19):
        return "自签名"
    if code in (2, 20, 21, 27, 28):
        return CHAIN_ERROR
    return "其他"


def private_ip(address):
    ip = ipaddress.ip_address(address)
    return any(ip in network for network in PRIVATE_NETWORKS)


@dataclass
class Attempt:
    url: str
    outcome: str = ""
    status: int | None = None
    cert_type: str = ""
    endpoint: tuple[str, int, str] | None = None
    detail: str = ""
    milliseconds: int = 0
    upgraded: bool = False
    private_addresses: tuple[str, ...] = ()
    benchmark_dns: bool = False


def probe(url, resolver, trust, deadline):
    started = monotonic()
    result = Attempt(url)
    cookies = http.cookiejar.CookieJar()
    stage = "URL"
    try:
        for hop in range(MAX_REDIRECTS + 1):
            stage = "URL"
            parts = urlsplit(result.url)
            https = parts.scheme == "https"
            if parts.scheme not in {"http", "https"} or not parts.hostname or parts.username is not None:
                raise ValueError("入口或重定向须为不带账号的 HTTP(S) URL")
            host = parts.hostname.encode("idna").decode("ascii")
            port = parts.port if parts.port is not None else (443 if https else 80)
            if not 0 < port < 65536:
                raise ValueError("无效端口")
            stage = "DNS"
            addresses = resolver.resolve(host, port, deadline)
            if not addresses:
                raise socket.gaierror("未返回地址")
            ips = tuple(dict.fromkeys(entry[4][0] for entry in addresses))
            result.benchmark_dns |= any(ipaddress.ip_address(ip) in BENCHMARK_NETWORK for ip in ips)
            result.private_addresses = ips if all(map(private_ip, ips)) else ()
            stage = "TCP"
            stream, peer = connect(addresses, deadline)
            try:
                if https:
                    stage = "TLS"
                    result.endpoint = (host, port, peer)
                    stream.settimeout(remaining(deadline))
                    stream = trust.wrap_socket(stream, server_hostname=host)
                stage = "HTTP"
                result.status, reason, location = request_headers(stream, result.url, host, port, cookies, deadline)
            finally:
                stream.close()
            if 200 <= result.status < 300:
                result.outcome = OPEN
                break
            if result.status == 412:
                # 瑞数等反爬先回 412 和一段 JS，浏览器执行后带 cookie 重新加载，能正常进入。
                result.outcome = OPEN
                result.detail = "HTTP 412 反爬挑战页，浏览器执行 JS 后进入"
                break
            result.outcome = HTTP
            if result.status not in REDIRECT_CODES or not location:
                result.detail = f"HTTP {result.status} {reason}".rstrip()
                if result.status in REDIRECT_CODES:
                    result.detail += "，缺少 Location"
                break
            if hop == MAX_REDIRECTS:
                result.detail = f"HTTP {result.status}，超过 {MAX_REDIRECTS} 跳重定向"
                break
            next_url = urljoin(result.url, location)
            result.upgraded |= parts.scheme == "http" and urlsplit(next_url).scheme == "https"
            result.url, result.status = next_url, None
    except ssl.SSLCertVerificationError as error:
        result.outcome = CERTIFICATE
        result.cert_type = certificate_type(error.verify_code)
        result.detail = f"TLS 校验 {error.verify_code} {error.verify_message}"
    except socket.gaierror as error:
        result.outcome, result.detail = DNS, str(error)
    except TimeoutError as error:
        result.outcome, result.detail = TIMEOUT, f"{stage} {error}"
    except (OSError, http.client.HTTPException, ValueError) as error:
        result.outcome = HTTP if stage == "URL" or result.status is not None else CONNECTION
        result.detail = f"{stage} {type(error).__name__} {error}".rstrip()
    result.milliseconds = round((monotonic() - started) * 1000)
    return result


def probe_url(url, resolver, trust, retry):
    deadline = monotonic() + REQUEST_TIMEOUT
    attempts = [probe(url, resolver, trust, deadline)]
    if retry and attempts[0].outcome in {DNS, TIMEOUT, CONNECTION} and deadline - monotonic() >= 1:
        attempts.append(probe(url, resolver, trust, deadline))
    return attempts


def decode_pems(pems):
    with tempfile.TemporaryDirectory(prefix="school-probe-") as directory:
        path = Path(directory, "certificate.pem")
        certificates = []
        for pem in pems:
            path.write_bytes(pem + b"\n")
            certificates.append(ssl._ssl._test_decode_cert(str(path)))
    return certificates


def openssl_chain(endpoint, openssl, timeout):
    host, port, peer = endpoint
    address = f"[{peer}]" if ":" in peer else peer
    try:
        ipaddress.ip_address(host)
    except ValueError:
        identity = ["-servername", host, "-verify_hostname", host]
    else:
        identity = ["-noservername", "-verify_ip", host]
    command = [openssl, "s_client", "-showcerts", "-verify_return_error", "-connect", f"{address}:{port}", *identity]
    output = subprocess.run(command, input=b"", capture_output=True, timeout=timeout)
    return decode_pems(PEM_PATTERN.findall(output.stdout))


def python_chain(endpoint, resolver, deadline):
    """Capture the TLS Certificate message before normal verification completes."""
    host, port, peer = endpoint
    messages = []

    def observe(stream, direction, version, content_type, message_type, data):
        if direction == "read" and message_type == 11:
            messages.append((version, data))

    trust = ssl.create_default_context()
    trust._msg_callback = observe
    with connect(resolver.resolve(peer, port, deadline), deadline)[0] as stream:
        stream.settimeout(remaining(deadline))
        try:
            with trust.wrap_socket(stream, server_hostname=host):
                pass
        except ssl.SSLError:
            if not messages:
                raise
    if not messages:
        return []
    version, message = messages[0]
    tls13 = version == ssl.TLSVersion.TLSv1_3
    offset = 5 + message[4] if tls13 else 4
    end = offset + 3 + int.from_bytes(message[offset:offset + 3], "big")
    offset += 3
    pems = []
    while offset + 3 <= min(end, len(message)):
        size = int.from_bytes(message[offset:offset + 3], "big")
        offset += 3
        if not size or offset + size > min(end, len(message)):
            break
        pems.append(ssl.DER_cert_to_PEM_cert(message[offset:offset + size]).encode("ascii"))
        offset += size
        if tls13:
            offset += 2 + int.from_bytes(message[offset:offset + 2], "big")
    return decode_pems(pems)


def inspect_chain(endpoint, resolver, openssl):
    deadline = monotonic() + CONNECT_TIMEOUT
    try:
        if openssl:
            chain = openssl_chain(endpoint, openssl, remaining(deadline))
            return chain, "OpenSSL" if chain else "OpenSSL 未输出证书链"
        chain = python_chain(endpoint, resolver, deadline)
        return chain, "Python ssl" if chain else "Python ssl 未捕获证书链"
    except (OSError, subprocess.SubprocessError, AttributeError, ValueError) as error:
        return [], str(error)


def name_text(name):
    abbreviations = {
        "commonName": "CN", "organizationName": "O", "organizationalUnitName": "OU",
        "countryName": "C", "stateOrProvinceName": "ST", "localityName": "L",
    }
    return ", ".join(f"{abbreviations.get(key, key)}={value}" for group in reversed(name) for key, value in group)


def common_name(name):
    return next((value for group in name for key, value in group if key == "commonName"), name_text(name))


def find_gap(chain, trusted_subjects):
    supplied = {certificate["subject"]: certificate for certificate in chain}
    certificate = chain[0]
    seen = set()
    while certificate["issuer"] in supplied:
        if certificate["subject"] in seen or certificate["subject"] == certificate["issuer"]:
            return None
        seen.add(certificate["subject"])
        certificate = supplied[certificate["issuer"]]
    return None if certificate["issuer"] in trusted_subjects else certificate


def app_anchors():
    anchors = {}
    config = RES / "xml/school_network_security.xml"
    if config.is_file():
        for block in ET.parse(config).getroot().iter("domain-config"):
            domains = [(item.text.strip().lower(), item.get("includeSubdomains") == "true") for item in block.findall("domain")]
            for item in block.findall("trust-anchors/certificates"):
                source = item.get("src", "")
                if source.startswith("@raw/"):
                    pem = RES / "raw" / (source.removeprefix("@raw/") + ".pem")
                    if pem.is_file():
                        for certificate in decode_pems(PEM_PATTERN.findall(pem.read_bytes())):
                            anchors.setdefault(certificate["subject"], []).extend(domains)
    return anchors


def compact(text, limit=200):
    text = " ".join(re.sub(r"[\x00-\x1f\x7f-\x9f]", " ", str(text)).split())
    return text if len(text) <= limit else text[:limit - 1] + "…"


def attempt_detail(url, attempts):
    parts = []
    limit = (200 - 3 * (len(attempts) - 1)) // len(attempts)
    for number, result in enumerate(attempts, 1):
        fields = [result.detail] if result.detail else []
        if urlsplit(url).scheme == "http":
            fields.insert(0, "HTTP→HTTPS=" + ("是" if result.upgraded else "否"))
        if len(attempts) > 1:
            status = f" HTTP {result.status}" if result.status and not result.detail else ""
            fields.insert(0, f"第{number}次 {result.outcome}{status} {result.milliseconds}ms")
        parts.append(compact("，".join(fields), limit))
    return " | ".join(parts)


def write_tsv(rows, results):
    with (ROOT / "docs/school-reachability.tsv").open("w", encoding="utf-8", newline="") as output:
        writer = csv.writer(output, delimiter="\t", lineterminator="\n")
        writer.writerow(("id", "school", "url", "结论", "证书问题类型", "状态码", "最终 URL", "耗时毫秒", "错误详情"))
        for row in rows:
            attempts = results[row["url"]]
            final = attempts[-1]
            writer.writerow((row["id"], row["school"], row["url"], final.outcome, final.cert_type, final.status,
                             final.url, sum(attempt.milliseconds for attempt in attempts), attempt_detail(row["url"], attempts)))


def table_row(*cells):
    return "| " + " | ".join(str(cell).replace("|", r"\|").replace("\n", " ") for cell in cells) + " |"


def table(lines, headers, records):
    if records:
        lines.extend([table_row(*headers), table_row(*(["---"] * len(headers)))])
        lines.extend(table_row(*record) for record in records)
    else:
        lines.append("无。")
    lines.append("")


def certificate_rows(rows, results, chains, trust):
    trusted_subjects = {certificate["subject"] for certificate in trust.get_ca_certs()}
    anchors = app_anchors()
    errors, missing = [], []
    for row in rows:
        result = results[row["url"]][-1]
        if result.outcome != CERTIFICATE:
            continue
        host, port, _ = result.endpoint
        domain = f"{host}:{port}" if port != 443 else host
        chain, method = chains[result.endpoint]
        issuer = name_text(chain[0]["issuer"]) if chain else "未取得"
        supplied = " → ".join(common_name(cert["subject"]) for cert in chain)
        explanation = f"{len(chain)} 张 · {supplied}（{method}）" if chain else compact(method)
        if chain and result.cert_type == "过期":
            explanation += f"。叶证书到期 {chain[0]['notAfter']}"
        if result.cert_type == "域名不匹配":
            explanation += "。由学校核实证书覆盖的官方教务入口"
        if chain and result.cert_type == CHAIN_ERROR:
            gap = find_gap(chain, trusted_subjects)
            if gap:
                name = gap["issuer"]
                candidates = anchors.get(name, [])
                hint = name_text(name)
                if any(host == pattern or (subdomains and host.endswith("." + pattern)) for pattern, subdomains in candidates):
                    action = "App 此域已配置同名 CA，复核签名与手机端链路"
                elif candidates:
                    action = "App 已有同名 CA，核验后考虑为此域单独补链"
                elif gap.get("caIssuers"):
                    action = "有 CA Issuers 线索，向签发机构核验该 CA 及其根后评估按域补链"
                else:
                    action = "先向学校核实签发者属于公开中间 CA 还是私有根"
                explanation += f"。链中未见直接签发者 {hint}"
                if gap.get("caIssuers"):
                    explanation += "。CA Issuers " + ", ".join(gap["caIssuers"])
                missing.append((row["school"], row["id"], domain, hint, action))
            else:
                explanation += "。需进一步确认系统信任链"
        errors.append((row["school"], row["id"], domain, result.cert_type, issuer, explanation))
    return errors, missing


def campus_rows(rows, results):
    campus = []
    vpn_by_school = {}
    for row in rows:
        result = results[row["url"]][-1]
        if result.outcome == OPEN and "vpn" in (row["title"] + row["url"]).lower():
            vpn_by_school.setdefault(row["school"], []).append(row["id"])
    for row in rows:
        result = results[row["url"]][-1]
        evidence = []
        hostname = urlsplit(row["url"]).hostname
        if hostname:
            try:
                if private_ip(hostname):
                    evidence.append(f"私网 IP {hostname}")
            except ValueError:
                if result.private_addresses:
                    evidence.append("探测时解析到私网地址 " + "、".join(result.private_addresses))
        if re.search(r"校园网|内网|仅校内|校内访问", row["title"]):
            evidence.append(f"入口名称“{row['title']}”")
        if evidence:
            alternatives = ", ".join(sorted(set(vpn_by_school.get(row["school"], [])) - {row["id"]}))
            campus.append((row["school"], row["id"], "，".join(evidence), result.outcome, alternatives or "—"))
    return campus


def write_report(rows, results, chains, trust, network, started, finished, duration, retry):
    counts = Counter(results[row["url"]][-1].outcome for row in rows)
    url_counts = Counter(attempts[-1].outcome for attempts in results.values())
    plaintext = [attempts[-1] for url, attempts in results.items() if urlsplit(url).scheme == "http"]
    proxy_dns = sum(any(attempt.benchmark_dns for attempt in attempts) for attempts in results.values())
    dns_note = ["- 代理映射地址表示本机解析成功。出口解析失败仍可能表现为断连或超时。"] if proxy_dns else []
    retry_count = sum(len(attempts) == 2 for attempts in results.values())
    lines = [
        "# 内置学校教务入口可达性", "",
        f"- 检测时间从 {started} 到 {finished}，总耗时 {duration:.1f} 秒。",
        f"- 检测网络为{network}。Python 使用系统解析器和 TCP 套接字。",
        f"- 共 {len(rows)} 个 ID、{len(results)} 个不同 URL。{proxy_dns} 个 URL 的某次 DNS 解析出现 `198.18.0.0/15` 地址。",
        *dns_note,
        f"- {WORKERS} 路并发。每跳 TCP 限 {CONNECT_TIMEOUT} 秒，每个 URL 的请求阶段共限 {REQUEST_TIMEOUT} 秒，最多跟随 {MAX_REDIRECTS} 跳。"
        f"{'开启' if retry else '关闭'}瞬时失败重试，本轮有 {retry_count} 个 URL 重试一次。",
        "- 用手机浏览器 User-Agent 匿名发送 GET，以最终响应头计时。TLS 使用 Python 默认系统信任库校验证书链和主机名。证书链复查只读取握手数据。",
        f"- {len(plaintext)} 个 HTTP URL 在最终一次尝试中有 {sum(result.upgraded for result in plaintext)} 个遇到 HTTP→HTTPS 重定向。"
        "每次尝试的升级情况记录在 TSV 的错误详情列。",
        "", "## 结论计数", "",
    ]
    table(lines, ("结论", "ID", "去重 URL"), [(outcome, counts[outcome], url_counts[outcome]) for outcome in OUTCOMES])
    lines.extend([
        "`可打开` 对应 HTTP 2xx。检测范围为匿名 HTTP 响应，页面渲染与登录功能需要在客户端另行验证。"
        "`连接被拒` 归入 TCP 拒绝、连接中断、TLS 协议错误及未收到有效 HTTP 响应等，具体原因见 TSV。"
        "重定向失败时，最终 URL 对应失败的那一跳。耗时为请求阶段各次尝试之和。", "",
    ])

    cert_errors, missing = certificate_rows(rows, results, chains, trust)
    lines.extend(["## 证书错误", ""])
    table(lines, ("学校", "ID", "TLS 域名或地址", "问题类型", "叶证书签发方", "服务器发送的证书链"), cert_errors)
    for outcome in (TIMEOUT, DNS):
        lines.extend([f"## {outcome}", ""])
        records = [(row["school"], row["id"], results[row["url"]][-1].url, attempt_detail(row["url"], results[row["url"]]))
                   for row in rows if results[row["url"]][-1].outcome == outcome]
        table(lines, ("学校", "ID", "失败 URL", "详情"), records)

    lines.extend([
        "## App 建议", "", "### 补中间证书", "",
        "优先联系学校让服务器发送完整中间证书链。需要兼容时，可参考沈阳理工大学的做法，"
        "在 `android/app/src/main/res/xml/school_network_security.xml` 按域配置经核验的中间 CA。"
        "过期和域名不匹配分别由学校更新证书或修正入口域名。自签名入口由学校换用受信任的证书或提供官方访问入口。", "",
    ])
    if missing:
        table(lines, ("学校", "ID", "域名或地址", "链中未发送的直接签发者", "处理建议"), missing)
    else:
        lines.extend(["本轮证书复查未发现可确认需要补中间 CA 的入口。", ""])
    lines.extend([
        "### 校园网或学校 VPN", "",
        "对校外访问失败的私网地址和标注校园网的入口，优先提示用户连接校园网或使用学校 VPN。"
        "同校可达的 VPN 入口可优先显示。对其他超时、断连或 DNS 失败的入口，先用国内公网和校园网或学校 VPN 分别复测，再确认学校的访问策略。", "",
    ])
    table(lines, ("学校", "ID", "访问限制线索", "本机结果", "可达的同校 VPN 入口 ID"), campus_rows(rows, results))
    (ROOT / "docs/school-reachability.md").write_text("\n".join(lines), encoding="utf-8", newline="\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--network", default="本机网络（校内或校外由执行者确认）", help="检测网络说明")
    parser.add_argument("--retry", action="store_true", help="在同一个 20 秒限额内重试一次瞬时网络失败")
    args = parser.parse_args()
    rows = json.loads((ROOT / "assets/schools.json").read_text(encoding="utf-8-sig"))
    urls = dict.fromkeys(row["url"] for row in rows)
    trust = ssl.create_default_context()
    resolver = Resolver()
    openssl = shutil.which("openssl")
    started = datetime.now().astimezone().isoformat(timespec="seconds")
    timer = monotonic()
    print(f"检测 {len(rows)} 个入口、{len(urls)} 个不同 URL", flush=True)
    results = {}
    with ThreadPoolExecutor(max_workers=WORKERS) as pool:
        tasks = {pool.submit(probe_url, url, resolver, trust, args.retry): url for url in urls}
        for future in as_completed(tasks):
            results[tasks[future]] = future.result()
            if len(results) % 25 == 0 or len(results) == len(urls):
                print(f"GET {len(results)}/{len(urls)}", flush=True)
        endpoints = {attempts[-1].endpoint for attempts in results.values() if attempts[-1].outcome == CERTIFICATE}
        print(f"复查 {len(endpoints)} 个 TLS 地址", flush=True)
        tasks = {pool.submit(inspect_chain, endpoint, resolver, openssl): endpoint for endpoint in endpoints}
        chains = {tasks[future]: future.result() for future in as_completed(tasks)}
    finished = datetime.now().astimezone().isoformat(timespec="seconds")
    write_tsv(rows, results)
    write_report(rows, results, chains, trust, args.network, started, finished, monotonic() - timer, args.retry)
    counts = Counter(results[row["url"]][-1].outcome for row in rows)
    print("，".join(f"{outcome} {counts[outcome]}" for outcome in OUTCOMES), flush=True)


if __name__ == "__main__":
    main()
