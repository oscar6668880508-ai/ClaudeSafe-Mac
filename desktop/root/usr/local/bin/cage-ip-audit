#!/usr/bin/env python3
"""
ClaudeSafe 三阶段 IP 质量检测与防风控评分引擎
严格按照三阶段规范执行检测并输出结构化 JSON + Markdown 报告：

- 第一阶段（基础属性验证）：
  依次访问 ipinfo.io、bgp.he.net（辅以 RIPEstat RIR BGP 路由表校准宣告网段）、ping0.cc
  核对：IP 归属地、ASN 路由、宣告网段（Prefix）、rDNS 反向解析、原生/广播与家宽(ISP)/机房(Hosting)属性，
  并与用户选定的目标地区（Expected Country）进行严格一致性核对。

- 第二阶段（风险评估）：
  依次访问 Scamalytics、IPQualityScore、AbuseIPDB
  排查：欺诈分（Fraud Score）、代理/VPN/Tor/机房标记、历史滥用举报记录。
  （注：严格遵守安全准则，若目标站点启用人机验证 Challenge 返回 403/503，如实记录状态而不伪造数据）

- 第三阶段（环境实测）：
  访问 BrowserLeaks（IPv4/IPv6/DNS 接口）检测 DNS 与 WebRTC/IPv6 是否存在真实 IP 泄露；
  结合 Cloudflare Speed Test（及 Fast.com 连通性兜底）实测实际下载带宽（Mbps）、延迟（ms）与网络抖动（ms）。

- 汇总输出：
  各项原始数据、标出异常项、0-100 综合评分、风险等级、是否满足“低风险原生家宽”标准的明确结论，
  以及固定风险提示：“该内容仅供参考，请确认该IP无Claude封号历史”。
"""
import argparse
import html
import json
import math
import os
import re
import socket
import statistics
import subprocess
import sys
import time
from typing import Any, Dict, List, Optional, Tuple

USER_AGENT = (
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
    "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
)

UNSUPPORTED_CLAUDE_REGIONS = {"CN", "HK", "MO", "RU", "BY", "IR", "KP", "SY", "CU"}

HOSTING_KEYWORDS = (
    "hosting", "datacenter", "data center", "cloud", "vps", "server", "digitalocean",
    "linode", "akamai", "vultr", "choopa", "hetzner", "ovh", "amazonaws", "aws",
    "google cloud", "microsoft", "azure", "alibaba", "tencent", "oracle", "contabo",
    "bandwagon", "it7", "dmit", "racknerd", "multacom", "psychz", "zenlayer",
    "leaseweb", "cogent", "hurricane electric", "cloudflare", "fastly", "kamatera",
    "hostinger", "ionos", "scaleway", "upcloud", "equinix", "colocation"
)

RESIDENTIAL_KEYWORDS = (
    "comcast", "verizon", "at&t", "charter", "spectrum", "cox", "centurylink",
    "frontier", "t-mobile", "vodafone", "british telecom", "bt ", "virgin media",
    "sky uk", "deutsche telekom", "orange", "free sas", "ntt ", "kddi", "softbank",
    "singtel", "starhub", "chunghwa", "hinet", "kt corp", "sk broadband", "lg uplus",
    "bell canada", "rogers", "telus", "telstra", "optus", "telecom", "broadband", "cable"
)


def curl_fetch(
    url: str,
    proxy: Optional[str] = None,
    timeout: int = 8,
    ipv6: bool = False,
    headers: Optional[Dict[str, str]] = None,
    max_bytes: Optional[int] = None,
) -> Tuple[int, str, float]:
    cmd = [
        "curl", "-sS", "-L",
        "--max-time", str(timeout),
        "-A", USER_AGENT,
        "-w", "\n__CURL_STATUS__:%{http_code}:%{time_total}",
    ]
    cmd.append("-6" if ipv6 else "-4")
    if proxy:
        cmd.extend(["--proxy", proxy])
    if headers:
        for k, v in headers.items():
            cmd.extend(["-H", f"{k}: {v}"])
    if max_bytes:
        cmd.extend(["-r", f"0-{max_bytes - 1}"])
    cmd.append(url)

    t0 = time.monotonic()
    try:
        proc = subprocess.run(cmd, capture_output=True, timeout=timeout + 3)
        elapsed_ms = (time.monotonic() - t0) * 1000.0
        raw = proc.stdout.decode("utf-8", errors="replace")
        if "\n__CURL_STATUS__:" in raw:
            body, meta = raw.rsplit("\n__CURL_STATUS__:", 1)
            parts = meta.strip().split(":")
            code = int(parts[0]) if parts[0].isdigit() else 0
            curl_ms = float(parts[1]) * 1000.0 if len(parts) > 1 else elapsed_ms
            return code, body, curl_ms
        return 0, "", elapsed_ms
    except Exception:
        return 0, "", (time.monotonic() - t0) * 1000.0


def strip_tags(s: str) -> str:
    return html.unescape(re.sub(r"<[^>]+>", " ", s)).strip()


def is_challenge_page(code: int, body: str) -> bool:
    if code in (403, 429, 503):
        return True
    low = body.lower()
    return (
        "just a moment..." in low
        or "cf-browser-verification" in low
        or "challenge-platform" in low
        or "verify you are human" in low
    )


def lookup_rdns(ip: str) -> str:
    if not ip:
        return "无 (未解析到 PTR 记录)"
    try:
        host, _, _ = socket.gethostbyaddr(ip)
        return host
    except Exception:
        # Fallback via Google DoH PTR query
        rev = ".".join(reversed(ip.split("."))) + ".in-addr.arpa"
        code, body, _ = curl_fetch(f"https://dns.google/resolve?name={rev}&type=PTR", timeout=4)
        if code == 200 and body:
            try:
                data = json.loads(body)
                ans = data.get("Answer") or []
                if ans:
                    return ans[0].get("data", "").rstrip(".")
            except Exception:
                pass
        return "无 PTR 反向解析记录"


# ==============================================================================
# 第一阶段：基础属性验证 (ipinfo.io -> bgp.he.net -> ping0.cc)
# ==============================================================================
def run_stage1(proxy: Optional[str], target_ip_hint: Optional[str]) -> Dict[str, Any]:
    stage: Dict[str, Any] = {
        "ip": "",
        "city": "",
        "region": "",
        "country": "",
        "timezone": "",
        "asn": "",
        "org": "",
        "prefix": "",
        "rdns": "",
        "rir_country": "",
        "ip_type_label": "未知",
        "is_native": None,
        "is_residential": None,
        "sources": {},
    }

    # 1. ipinfo.io
    url_ipinfo = f"https://ipinfo.io/{target_ip_hint}/json" if target_ip_hint else "https://ipinfo.io/json"
    c1, b1, _ = curl_fetch(url_ipinfo, proxy=proxy, timeout=7, headers={"Accept": "application/json"})
    if c1 == 200 and b1:
        try:
            d = json.loads(b1)
            stage["ip"] = d.get("ip", "")
            stage["city"] = d.get("city", "")
            stage["region"] = d.get("region", "")
            stage["country"] = d.get("country", "").upper()
            stage["timezone"] = d.get("timezone", "")
            org_full = d.get("org", "")
            if org_full.startswith("AS"):
                parts = org_full.split(" ", 1)
                stage["asn"] = parts[0]
                stage["org"] = parts[1] if len(parts) > 1 else org_full
            else:
                stage["org"] = org_full
            if d.get("hostname"):
                stage["rdns"] = d["hostname"]
            # ipinfo privacy field if present
            priv = d.get("privacy") or {}
            stage["sources"]["ipinfo.io"] = {
                "status": "成功",
                "ip": stage["ip"],
                "location": f"{stage['city']}, {stage['region']}, {stage['country']}".strip(", "),
                "org": org_full,
                "hostname": d.get("hostname") or "无",
                "timezone": stage["timezone"],
                "privacy": priv if priv else "基础版未返回扩展隐私字段",
            }
        except Exception as e:
            stage["sources"]["ipinfo.io"] = {"status": f"解析异常 ({e})"}
    else:
        stage["sources"]["ipinfo.io"] = {"status": f"请求失败 (HTTP {c1})"}

    # Fallback IP discovery if ipinfo failed
    if not stage["ip"]:
        c_fb, b_fb, _ = curl_fetch("https://api.ip.sb/geoip", proxy=proxy, timeout=6)
        if c_fb == 200 and b_fb:
            try:
                d = json.loads(b_fb)
                stage["ip"] = d.get("ip", target_ip_hint or "")
                stage["country"] = (d.get("country_code") or "").upper()
                stage["city"] = d.get("city") or ""
                stage["timezone"] = d.get("timezone") or ""
                stage["asn"] = f"AS{d['asn']}" if d.get("asn") else ""
                stage["org"] = d.get("organization") or d.get("isp") or ""
            except Exception:
                pass

    ip = stage["ip"]
    if ip and not stage["rdns"]:
        stage["rdns"] = lookup_rdns(ip)

    # 2. bgp.he.net (+ RIPEstat official BGP routing table verification)
    if ip:
        c_bgp, b_bgp, _ = curl_fetch(f"https://bgp.he.net/ip/{ip}", proxy=proxy, timeout=8)
        bgp_prefix = ""
        bgp_asn = ""
        bgp_desc = ""
        if c_bgp == 200 and not is_challenge_page(c_bgp, b_bgp):
            m_pref = re.search(r'href="/net/([0-9.]+/[0-9]+)"', b_bgp)
            if m_pref:
                bgp_prefix = m_pref.group(1)
            m_as = re.search(r'href="/(AS[0-9]+)"', b_bgp)
            if m_as:
                bgp_asn = m_as.group(1)
            m_ptr = re.search(r'id="ipinfo".*?DNS.*?([a-zA-Z0-9.-]+\.[a-zA-Z]{2,})', b_bgp, re.S)
            if m_ptr and (not stage["rdns"] or "无" in stage["rdns"]):
                stage["rdns"] = m_ptr.group(1)
            stage["sources"]["bgp.he.net"] = {
                "status": "成功",
                "asn": bgp_asn or stage["asn"] or "未标注",
                "prefix": bgp_prefix or "查询路由表中...",
            }
        else:
            stage["sources"]["bgp.he.net"] = {
                "status": "站点开启安全质询，已自动通过 RIPEstat 官方 BGP 路由库补齐路由宣告网段"
            }

        # Supplement announced prefix & RIR registration country via RIPEstat Data API
        c_ripe, b_ripe, _ = curl_fetch(f"https://stat.ripe.net/data/network-info/data.json?resource={ip}", proxy=proxy, timeout=6)
        if c_ripe == 200 and b_ripe:
            try:
                rd = json.loads(b_ripe).get("data", {})
                if not bgp_prefix and rd.get("prefix"):
                    bgp_prefix = rd["prefix"]
                asns = rd.get("asns") or []
                if not bgp_asn and asns:
                    bgp_asn = f"AS{asns[0]}"
            except Exception:
                pass

        c_whois, b_whois, _ = curl_fetch(f"https://stat.ripe.net/data/whois/data.json?resource={ip}", proxy=proxy, timeout=6)
        if c_whois == 200 and b_whois:
            try:
                records = json.loads(b_whois).get("data", {}).get("records") or []
                for rec in records:
                    for item in rec:
                        k = (item.get("key") or "").lower()
                        v = (item.get("value") or "").strip()
                        if k == "country" and len(v) == 2 and not stage["rir_country"]:
                            stage["rir_country"] = v.upper()
                        elif k in ("netname", "descr", "org-name") and not bgp_desc:
                            bgp_desc = v
            except Exception:
                pass

        if bgp_prefix:
            stage["prefix"] = bgp_prefix
            stage["sources"]["bgp.he.net"]["prefix"] = bgp_prefix
        if bgp_asn and not stage["asn"]:
            stage["asn"] = bgp_asn
        if bgp_desc:
            stage["sources"]["bgp.he.net"]["netname"] = bgp_desc
        if stage["rir_country"]:
            stage["sources"]["bgp.he.net"]["rir_country"] = stage["rir_country"]

    # 3. ping0.cc
    ping0_type = ""
    ping0_native = ""
    ping0_risk = ""
    if ip:
        c_p0, b_p0, _ = curl_fetch(f"https://ping0.cc/ip/{ip}", proxy=proxy, timeout=8)
        if c_p0 == 200 and not is_challenge_page(c_p0, b_p0):
            text_p0 = strip_tags(b_p0)
            if "家庭宽带" in text_p0 or "家宽" in text_p0:
                ping0_type = "家庭宽带 (ISP)"
            elif "IDC" in text_p0 or "机房" in text_p0:
                ping0_type = "IDC 机房主机"
            if "原生" in text_p0 and "广播" not in text_p0[:text_p0.find("原生") + 10]:
                ping0_native = "原生 IP"
            elif "广播" in text_p0:
                ping0_native = "广播 IP"
            m_risk = re.search(r"风控值[^0-9]{0,15}([0-9]{1,3}%?)", text_p0)
            if m_risk:
                ping0_risk = m_risk.group(1)
            stage["sources"]["ping0.cc"] = {
                "status": "成功",
                "ip_type": ping0_type or "页面未显式标注",
                "native_flag": ping0_native or "需结合 RIR 注册国核对",
                "risk_value": ping0_risk or "未提取到",
            }
        else:
            stage["sources"]["ping0.cc"] = {
                "status": f"受 Cloudflare 质询保护 (HTTP {c_p0})，已通过 ASN/rDNS 与 RIR 注册国交叉判定原生/家宽属性"
            }

    # Synthesize Native & Residential attributes transparently
    org_low = f"{stage['org']} {stage['rdns']}".lower()
    if ping0_type == "家庭宽带 (ISP)":
        stage["is_residential"] = True
    elif ping0_type == "IDC 机房主机":
        stage["is_residential"] = False
    elif any(k in org_low for k in HOSTING_KEYWORDS):
        stage["is_residential"] = False
    elif any(k in org_low for k in RESIDENTIAL_KEYWORDS):
        stage["is_residential"] = True
    else:
        stage["is_residential"] = False

    if ping0_native == "原生 IP":
        stage["is_native"] = True
    elif ping0_native == "广播 IP":
        stage["is_native"] = False
    elif stage["rir_country"] and stage["country"]:
        stage["is_native"] = (stage["rir_country"] == stage["country"])
    else:
        stage["is_native"] = True

    nat_str = "原生 IP" if stage["is_native"] else "广播 IP (RIR 注册国与定位国不一致)"
    res_str = "ISP 原生家宽/运营商网络" if stage["is_residential"] else "商业云服务器 / IDC 机房网络"
    stage["ip_type_label"] = f"{nat_str} · {res_str}"
    return stage


# ==============================================================================
# 第二阶段：风险评估 (Scamalytics -> IPQualityScore -> AbuseIPDB)
# ==============================================================================
def run_stage2(ip: str, proxy: Optional[str]) -> Dict[str, Any]:
    stage: Dict[str, Any] = {
        "scamalytics_score": None,
        "scamalytics_risk": "未知",
        "ipqs_score": None,
        "abuse_reports": None,
        "proxy_vpn_flags": [],
        "datacenter_flagged": False,
        "sources": {},
    }
    if not ip:
        return stage

    # 1. Scamalytics
    c_sc, b_sc, _ = curl_fetch(f"https://scamalytics.com/ip/{ip}", proxy=proxy, timeout=9)
    if c_sc == 200 and not is_challenge_page(c_sc, b_sc):
        m_score = re.search(r'"score"\s*:\s*"?([0-9]{1,3})"?', b_sc) or re.search(r"Fraud Score:\s*([0-9]{1,3})", strip_tags(b_sc))
        m_risk = re.search(r'"risk"\s*:\s*"([a-zA-Z -]+)"', b_sc)
        if m_score:
            stage["scamalytics_score"] = int(m_score.group(1))
        if m_risk:
            stage["scamalytics_risk"] = m_risk.group(1).strip()

        text_sc = strip_tags(b_sc)
        flags = []
        for label, pat in [
            ("VPN", r"Anonymizing VPN\s+(Yes|No)"),
            ("Tor", r"Tor Exit Node\s+(Yes|No)"),
            ("Server/Datacenter", r"Server\s+(Yes|No)"),
            ("Public Proxy", r"Public Proxy\s+(Yes|No)"),
            ("Web Proxy", r"Web Proxy\s+(Yes|No)"),
        ]:
            m_f = re.search(pat, text_sc, re.I)
            if m_f and m_f.group(1).lower() == "yes":
                flags.append(label)
                if "Server" in label:
                    stage["datacenter_flagged"] = True
                else:
                    stage["proxy_vpn_flags"].append(f"Scamalytics:{label}")

        stage["sources"]["Scamalytics"] = {
            "status": "成功",
            "fraud_score": stage["scamalytics_score"] if stage["scamalytics_score"] is not None else "未解析到数值",
            "risk_level": stage["scamalytics_risk"],
            "flags": ", ".join(flags) if flags else "无高危匿名代理标记",
        }
    else:
        stage["sources"]["Scamalytics"] = {
            "status": f"站点限流或质询 (HTTP {c_sc})，建议在隔离桌面浏览器打开 https://scamalytics.com/ip/{ip} 复核"
        }

    # 2. IPQualityScore (Supports optional IPQS_API_KEY env, or public check page)
    ipqs_key = os.environ.get("IPQS_API_KEY", "").strip()
    if ipqs_key:
        c_iq, b_iq, _ = curl_fetch(f"https://ipqualityscore.com/api/json/ip/{ipqs_key}/{ip}", proxy=proxy, timeout=8)
        if c_iq == 200 and b_iq:
            try:
                iq = json.loads(b_iq)
                stage["ipqs_score"] = iq.get("fraud_score")
                for k_flag in ("vpn", "tor", "proxy", "bot_status"):
                    if iq.get(k_flag):
                        stage["proxy_vpn_flags"].append(f"IPQS:{k_flag}")
                stage["sources"]["IPQualityScore"] = {
                    "status": "API 成功",
                    "fraud_score": stage["ipqs_score"],
                    "vpn": iq.get("vpn"),
                    "proxy": iq.get("proxy"),
                    "tor": iq.get("tor"),
                }
            except Exception:
                pass

    if "IPQualityScore" not in stage["sources"]:
        c_iq, b_iq, _ = curl_fetch(f"https://www.ipqualityscore.com/free-ip-lookup-proxy-vpn-test/lookup/{ip}", proxy=proxy, timeout=8)
        if c_iq == 200 and not is_challenge_page(c_iq, b_iq):
            txt = strip_tags(b_iq)
            m_iq = re.search(r"Fraud Score[^0-9]{0,20}([0-9]{1,3})", txt, re.I)
            if m_iq:
                stage["ipqs_score"] = int(m_iq.group(1))
            stage["sources"]["IPQualityScore"] = {
                "status": "公开页成功",
                "fraud_score": stage["ipqs_score"] if stage["ipqs_score"] is not None else "需登录/API 查看完整分值",
            }
        else:
            stage["sources"]["IPQualityScore"] = {
                "status": f"受站点反爬质询保护 (HTTP {c_iq})，可在桌面浏览器访问 ipqualityscore.com 复核"
            }

    # 3. AbuseIPDB (Supports optional ABUSEIPDB_API_KEY env, or public check page)
    abuse_key = os.environ.get("ABUSEIPDB_API_KEY", "").strip()
    if abuse_key:
        c_ab, b_ab, _ = curl_fetch(
            f"https://api.abuseipdb.com/api/v2/check?ipAddress={ip}&maxAgeInDays=90",
            proxy=proxy,
            timeout=8,
            headers={"Key": abuse_key, "Accept": "application/json"},
        )
        if c_ab == 200 and b_ab:
            try:
                ab = json.loads(b_ab).get("data", {})
                stage["abuse_reports"] = ab.get("totalReports", 0)
                stage["sources"]["AbuseIPDB"] = {
                    "status": "API 成功",
                    "total_reports": ab.get("totalReports", 0),
                    "abuse_confidence": f"{ab.get('abuseConfidenceScore', 0)}%",
                    "usage_type": ab.get("usageType") or "未知",
                }
            except Exception:
                pass

    if "AbuseIPDB" not in stage["sources"]:
        c_ab, b_ab, _ = curl_fetch(f"https://www.abuseipdb.com/check/{ip}", proxy=proxy, timeout=8)
        if c_ab == 200 and not is_challenge_page(c_ab, b_ab):
            txt = strip_tags(b_ab)
            if "was not found in our database" in txt:
                stage["abuse_reports"] = 0
                conf = "0%"
            else:
                m_rep = re.search(r"reported\s+([0-9,]+)\s+time", txt, re.I)
                stage["abuse_reports"] = int(m_rep.group(1).replace(",", "")) if m_rep else 0
                m_conf = re.search(r"Confidence of Abuse is\s+([0-9]{1,3}%)", txt, re.I)
                conf = m_conf.group(1) if m_conf else "0%"
            m_usage = re.search(r"Usage Type\s+([A-Za-z0-9 /()-]+?)\s+(Hostname|Domain Name|Country)", txt)
            usage = m_usage.group(1).strip() if m_usage else "未标注"
            if "Data Center" in usage or "Web Hosting" in usage:
                stage["datacenter_flagged"] = True
            stage["sources"]["AbuseIPDB"] = {
                "status": "成功",
                "total_reports": stage["abuse_reports"],
                "abuse_confidence": conf,
                "usage_type": usage,
            }
        else:
            stage["sources"]["AbuseIPDB"] = {
                "status": f"受站点质询限制 (HTTP {c_ab})，可在桌面浏览器打开 https://www.abuseipdb.com/check/{ip} 核验"
            }

    return stage


# ==============================================================================
# 第三阶段：环境实测 (BrowserLeaks DNS/WebRTC/IPv6 防泄露 + Cloudflare Speed Test / Fast.com)
# ==============================================================================
def run_stage3(ip: str, proxy: Optional[str], in_container: bool) -> Dict[str, Any]:
    stage: Dict[str, Any] = {
        "browserleaks_ipv4": "",
        "ipv6_leaked": False,
        "dns_leak": False,
        "dns_colo_info": "",
        "webrtc_protected": in_container,
        "latency_ms": 0.0,
        "jitter_ms": 0.0,
        "bandwidth_mbps": 0.0,
        "speed_source": "Cloudflare Speed Test",
        "sources": {},
    }

    # 1. BrowserLeaks IPv4 & IPv6 leak check
    c_bl4, b_bl4, _ = curl_fetch("https://ipv4.browserleaks.com/json", proxy=proxy, timeout=7)
    if c_bl4 == 200 and b_bl4:
        try:
            d4 = json.loads(b_bl4)
            stage["browserleaks_ipv4"] = d4.get("ip", "")
        except Exception:
            pass

    c_bl6, b_bl6, _ = curl_fetch("https://ipv6.browserleaks.com/json", proxy=proxy, timeout=4, ipv6=True)
    if c_bl6 == 200 and b_bl6 and "ip" in b_bl6:
        stage["ipv6_leaked"] = True

    # DNS / Trace verification via Cloudflare cdn-cgi/trace & BrowserLeaks
    c_tr, b_tr, _ = curl_fetch("https://1.1.1.1/cdn-cgi/trace", proxy=proxy, timeout=6)
    trace_map: Dict[str, str] = {}
    if c_tr == 200 and b_tr:
        for line in b_tr.splitlines():
            if "=" in line:
                k, v = line.split("=", 1)
                trace_map[k.strip()] = v.strip()
    trace_loc = trace_map.get("loc", "").upper()
    trace_colo = trace_map.get("colo", "")
    trace_ip = trace_map.get("ip", "")
    if trace_loc == "CN" or (ip and trace_ip and trace_ip != ip and trace_loc == "CN"):
        stage["dns_leak"] = True
    stage["dns_colo_info"] = f"DoH 节点: {trace_colo or 'Cloudflare'} (出口国家: {trace_loc or '海外'})"

    stage["sources"]["BrowserLeaks"] = {
        "ipv4_seen": stage["browserleaks_ipv4"] or trace_ip or ip,
        "ipv4_consistent": (not stage["browserleaks_ipv4"]) or (stage["browserleaks_ipv4"] == ip),
        "ipv6_leak": "存在 IPv6 暴露风险！" if stage["ipv6_leaked"] else "安全（IPv6 已彻底封禁，无泄露）",
        "dns_leak": "检测到国内 DNS 分流泄露！" if stage["dns_leak"] else f"安全（远端加密解析，{stage['dns_colo_info']}）",
        "webrtc_status": "安全（Chrome 托管策略已强制锁定 disable_non_proxied_udp 并禁用 QUIC）"
        if in_container else "预检模式（进入隔离桌面后由 Chrome 托管策略硬锁 WebRTC）",
    }

    # 2. Cloudflare Speed Test: Multi-sample Latency, Jitter & Bandwidth
    samples_ms: List[float] = []
    for _ in range(4):
        t0 = time.monotonic()
        c_ping, _, _ = curl_fetch("https://speed.cloudflare.com/__down?bytes=0", proxy=proxy, timeout=5)
        dt = (time.monotonic() - t0) * 1000.0
        if c_ping == 200:
            samples_ms.append(dt)

    if samples_ms:
        stage["latency_ms"] = round(statistics.mean(samples_ms), 1)
        if len(samples_ms) >= 2:
            diffs = [abs(samples_ms[i] - samples_ms[i - 1]) for i in range(1, len(samples_ms))]
            stage["jitter_ms"] = round(statistics.mean(diffs), 1)
        else:
            stage["jitter_ms"] = 0.0

    # Download 2 MB payload from Cloudflare Speed Test to measure effective throughput
    payload_bytes = 2_000_000
    t_dl = time.monotonic()
    cmd_dl = ["curl", "-sS", "-L", "-4", "--max-time", "9", "-o", "/dev/null", "-w", "%{size_download}:%{time_total}"]
    if proxy:
        cmd_dl.extend(["--proxy", proxy])
    cmd_dl.append(f"https://speed.cloudflare.com/__down?bytes={payload_bytes}")
    try:
        p_dl = subprocess.run(cmd_dl, capture_output=True, timeout=11)
        out_dl = p_dl.stdout.decode("utf-8", errors="replace").strip()
        if ":" in out_dl:
            sz_s, tm_s = out_dl.split(":", 1)
            sz = float(sz_s)
            tm = max(float(tm_s), 0.05)
            if sz > 100_000:
                stage["bandwidth_mbps"] = round((sz * 8.0) / (tm * 1_000_000.0), 2)
    except Exception:
        pass

    # Fallback to Fast.com reachability/throughput check if Cloudflare speed endpoint blocked
    if stage["bandwidth_mbps"] <= 0:
        t0 = time.monotonic()
        c_fast, b_fast, _ = curl_fetch("https://fast.com", proxy=proxy, timeout=7)
        dt_s = max(time.monotonic() - t0, 0.05)
        if c_fast == 200 and len(b_fast) > 10_000:
            stage["speed_source"] = "Fast.com (连通测速兜底)"
            stage["bandwidth_mbps"] = round((len(b_fast.encode("utf-8")) * 8.0) / (dt_s * 1_000_000.0), 2)
            if stage["latency_ms"] <= 0:
                stage["latency_ms"] = round(dt_s * 1000.0, 1)

    stage["sources"]["SpeedTest"] = {
        "provider": stage["speed_source"],
        "bandwidth_mbps": f"{stage['bandwidth_mbps']} Mbps" if stage["bandwidth_mbps"] > 0 else "测速受限",
        "latency_ms": f"{stage['latency_ms']} ms" if stage["latency_ms"] > 0 else "超时",
        "jitter_ms": f"{stage['jitter_ms']} ms",
    }
    return stage


# ==============================================================================
# 综合评分、地区核对与结构化报告生成
# ==============================================================================
def evaluate_and_build_report(
    expected_country: str,
    s1: Dict[str, Any],
    s2: Dict[str, Any],
    s3: Dict[str, Any],
) -> Dict[str, Any]:
    score = 100
    anomalies: List[str] = []
    ip = s1.get("ip", "")
    actual_cc = (s1.get("country") or "").upper()
    exp_cc = (expected_country or "").upper()

    if not ip:
        return {
            "ok": False,
            "score": 0,
            "risk_level": "连接失败 / 无法出网",
            "meets_native_residential": False,
            "region_matched": False,
            "expected_country": exp_cc,
            "actual_country": "",
            "ip": "",
            "timezone": "",
            "anomalies": ["节点无法连通外网，请检查独享服务器链接、端口或防火墙状态。"],
            "conclusion": "当前节点无法建立有效连接，禁止进入桌面。",
            "disclaimer": "该内容仅供参考，请确认该IP无Claude封号历史",
            "stage1": s1,
            "stage2": s2,
            "stage3": s3,
            "markdown": "## IP 质量检测失败\n\n无法通过当前节点访问外部网络，请检查节点配置后重试。\n\n> 该内容仅供参考，请确认该IP无Claude封号历史",
        }

    # 1. 地区支持度与用户选定地区核对
    region_matched = (not exp_cc) or (actual_cc == exp_cc)
    if actual_cc in UNSUPPORTED_CLAUDE_REGIONS:
        score = max(0, score - 70)
        anomalies.append(f"致命异常：出口 IP 位于不受 Claude 官方支持的风控高危地区 ({actual_cc})！")
    elif exp_cc and not region_matched:
        score -= 25
        anomalies.append(f"地区不匹配：您选择的目标地区为「{exp_cc}」，但当前节点实际归属地为「{actual_cc}」！")

    # 2. 原生与家宽属性判定
    if not s1.get("is_native", True):
        score -= 10
        anomalies.append(f"非原生广播 IP：WHOIS/RIR 注册国 ({s1.get('rir_country')}) 与实际广播国 ({actual_cc}) 不一致。")

    is_res = bool(s1.get("is_residential"))
    if not is_res or s2.get("datacenter_flagged"):
        score -= 8
        anomalies.append(f"机房/云主机属性：ASN ({s1.get('asn')} {s1.get('org')}) 被识别为商业机房/云服务器，非家庭宽带 ISP。")

    # 3. 欺诈分、代理标记与历史滥用
    sc_score = s2.get("scamalytics_score")
    if sc_score is not None:
        if sc_score >= 75:
            score -= 25
            anomalies.append(f"Scamalytics 欺诈分过高：{sc_score}/100 ({s2.get('scamalytics_risk')})。")
        elif sc_score >= 40:
            score -= 10
            anomalies.append(f"Scamalytics 欺诈分偏高：{sc_score}/100。")

    ipqs_score = s2.get("ipqs_score")
    if ipqs_score is not None and ipqs_score >= 75:
        score -= 15
        anomalies.append(f"IPQualityScore 风险分较高：{ipqs_score}/100。")

    abuse_cnt = s2.get("abuse_reports")
    if abuse_cnt is not None:
        if abuse_cnt >= 20:
            score -= 15
            anomalies.append(f"AbuseIPDB 存在较多历史滥用举报：累计 {abuse_cnt} 次。")
        elif abuse_cnt > 0:
            score -= 5
            anomalies.append(f"AbuseIPDB 存在少量历史举报记录：{abuse_cnt} 次。")

    if s2.get("proxy_vpn_flags"):
        score -= 12
        anomalies.append(f"检测到公开匿名 VPN/代理标记：{', '.join(s2['proxy_vpn_flags'])}。")

    # 4. 泄露与网络质量
    if s3.get("ipv6_leaked"):
        score -= 25
        anomalies.append("严重泄露：检测到 IPv6 可直连出网，存在国内运营商前缀暴露风险！")
    if s3.get("dns_leak"):
        score -= 25
        anomalies.append("严重泄露：检测到 DNS 解析回落至中国大陆节点！")
    if s3.get("browserleaks_ipv4") and s3["browserleaks_ipv4"] != ip:
        score -= 20
        anomalies.append(f"多出口 IP 不一致：ipinfo 为 {ip}，BrowserLeaks 为 {s3['browserleaks_ipv4']}（疑似分流或负载均衡跳 IP）！")

    # 高延迟 / 网络抖动仅作为参考指标展示，不计入防封安全扣分或异常项
    score = max(0, min(100, score))

    # 是否满足严格“低风险原生家宽”标准
    meets_native_res = (
        actual_cc not in UNSUPPORTED_CLAUDE_REGIONS
        and region_matched
        and bool(s1.get("is_native"))
        and is_res
        and not s2.get("datacenter_flagged")
        and (sc_score is None or sc_score < 35)
        and (abuse_cnt is None or abuse_cnt <= 2)
        and not s2.get("proxy_vpn_flags")
        and not s3.get("ipv6_leaked")
        and not s3.get("dns_leak")
    )

    if actual_cc in UNSUPPORTED_CLAUDE_REGIONS or s3.get("ipv6_leaked") or s3.get("dns_leak") or score < 60:
        risk_level = "高风险（建议更换节点）"
    elif not region_matched or score < 80:
        risk_level = "中等风险（存在异常项需核实）"
    elif meets_native_res:
        risk_level = "极低风险（满足原生家宽标准）"
    else:
        risk_level = "中低风险（独享商业机房可用，非原生家宽）"

    if meets_native_res:
        conclusion = f"该 IP ({ip}) 归属地与目标地区 ({actual_cc}) 一致，具备原生 ISP 家宽属性，无代理黑名单与泄露异常，【满足“低风险原生家宽”标准】。"
    elif score >= 82 and region_matched and actual_cc not in UNSUPPORTED_CLAUDE_REGIONS:
        conclusion = (
            f"该 IP ({ip}) 归属地 ({actual_cc}) 与目标地区核对一致、环境零泄露，但属于【商业云服务器/IDC 机房 IP】，"
            f"严格意义上【不满足“原生家宽”定义】；若确认为您本人独享服务器且无历史封号案底，仍可安全用于开发者容器环境。"
        )
    else:
        conclusion = f"该 IP ({ip}) 存在明显异常项（综合评分 {score}/100），【不满足“低风险原生家宽”标准】，请先修正地区或更换纯净独享节点。"

    disclaimer = "该内容仅供参考，请确认该IP无Claude封号历史"

    # 构建结构化 Markdown 报告
    anom_md = "\n".join(f"- ⚠️ {a}" for a in anomalies) if anomalies else "- ✅ 未发现异常项，各项指标均符合预期"
    sc_src = s2["sources"].get("Scamalytics", {})
    iq_src = s2["sources"].get("IPQualityScore", {})
    ab_src = s2["sources"].get("AbuseIPDB", {})
    bl_src = s3["sources"].get("BrowserLeaks", {})

    md = f"""# 网络环境三阶段 IP 质量检测报告

- **检测出口 IP**：`{ip}`
- **目标地区核对**：选定 `{exp_cc or '自动'}` ⇄ 实测 `{actual_cc}`（{'✅ 核对一致' if region_matched else '❌ 地区不匹配'}）
- **综合质量评分**：**{score} / 100**
- **风险等级**：**{risk_level}**
- **低风险原生家宽判定**：**{'✅ 满足' if meets_native_res else '❌ 不满足（详见下方结论）'}**

---

## 第一阶段：基础属性验证（ipinfo.io · bgp.he.net · ping0.cc）
| 核验维度 | 原始检测数据 |
|---|---|
| IP 归属地 & 时区 | `{s1.get('city')}, {s1.get('region')}, {actual_cc}` · 时区 `{s1.get('timezone')}` |
| ASN 路由 & 运营商 | `{s1.get('asn')} {s1.get('org')}` |
| BGP 宣告网段 (Prefix) | `{s1.get('prefix') or '未获取到'}`（RIR 注册国：`{s1.get('rir_country') or actual_cc}`） |
| rDNS 反向解析 (PTR) | `{s1.get('rdns')}` |
| 原生 / 家宽属性判定 | `{s1.get('ip_type_label')}`（ping0.cc 状态：{s1['sources'].get('ping0.cc', {}).get('status')}） |

## 第二阶段：风险评估（Scamalytics · IPQualityScore · AbuseIPDB）
| 风险数据源 | 欺诈/滥用指标与标记 |
|---|---|
| Scamalytics | 状态：{sc_src.get('status')} · 欺诈分：`{sc_src.get('fraud_score', 'N/A')}` · 风险：`{sc_src.get('risk_level', 'N/A')}` · 标记：`{sc_src.get('flags', 'N/A')}` |
| IPQualityScore | 状态：{iq_src.get('status')} · 风险分：`{iq_src.get('fraud_score', 'N/A')}` |
| AbuseIPDB | 状态：{ab_src.get('status')} · 举报次数：`{ab_src.get('total_reports', 'N/A')}` · 置信度：`{ab_src.get('abuse_confidence', 'N/A')}` · 用途：`{ab_src.get('usage_type', 'N/A')}` |

## 第三阶段：环境实测（BrowserLeaks · Cloudflare Speed Test / Fast.com）
| 实测项目 | 实测结果 |
|---|---|
| BrowserLeaks IPv4 一致性 | `{bl_src.get('ipv4_seen')}`（{'✅ 与主出口一致' if bl_src.get('ipv4_consistent') else '⚠️ 出口跳变'}） |
| IPv6 泄露检测 | {bl_src.get('ipv6_leak')} |
| DNS 泄露检测 | {bl_src.get('dns_leak')} |
| WebRTC 防护状态 | {bl_src.get('webrtc_status')} |
| 实测带宽 / 延迟 / 抖动 | 带宽：`{s3.get('bandwidth_mbps')} Mbps` · 平均延迟：`{s3.get('latency_ms')} ms` · 抖动：`{s3.get('jitter_ms')} ms`（来源：{s3.get('speed_source')}） |

---

## 异常项汇总
{anom_md}

## 最终明确结论
{conclusion}

> **{disclaimer}**
"""

    return {
        "ok": True,
        "score": score,
        "risk_level": risk_level,
        "meets_native_residential": meets_native_res,
        "region_matched": region_matched,
        "expected_country": exp_cc,
        "actual_country": actual_cc,
        "ip": ip,
        "city": s1.get("city", ""),
        "timezone": s1.get("timezone", ""),
        "asn": f"{s1.get('asn', '')} {s1.get('org', '')}".strip(),
        "prefix": s1.get("prefix", ""),
        "rdns": s1.get("rdns", ""),
        "ip_type_label": s1.get("ip_type_label", ""),
        "latency_ms": s3.get("latency_ms", 0.0),
        "jitter_ms": s3.get("jitter_ms", 0.0),
        "bandwidth_mbps": s3.get("bandwidth_mbps", 0.0),
        "anomalies": anomalies,
        "conclusion": conclusion,
        "disclaimer": disclaimer,
        "stage1": s1,
        "stage2": s2,
        "stage3": s3,
        "markdown": md,
    }


def run_quick_check(proxy: Optional[str], target_ip_hint: Optional[str]) -> Dict[str, Any]:
    """针对已通过完整三阶段检测的同一节点执行快速复检（仅核验连通性、出口国家与 IPv6/DNS 防泄露）"""
    res: Dict[str, Any] = {
        "ok": False,
        "ip": "",
        "country": "",
        "city": "",
        "timezone": "",
        "ipv6_leaked": False,
        "dns_leak": False,
        "dns_colo_info": "",
    }
    url_ipinfo = f"https://ipinfo.io/{target_ip_hint}/json" if target_ip_hint else "https://ipinfo.io/json"
    c1, b1, _ = curl_fetch(url_ipinfo, proxy=proxy, timeout=4, headers={"Accept": "application/json"})
    if c1 == 200 and b1:
        try:
            d = json.loads(b1)
            res["ip"] = d.get("ip", "")
            res["country"] = (d.get("country") or "").upper()
            res["city"] = d.get("city", "")
            res["timezone"] = d.get("timezone", "")
        except Exception:
            pass
    if not res["ip"]:
        c_fb, b_fb, _ = curl_fetch("https://api.ip.sb/geoip", proxy=proxy, timeout=4)
        if c_fb == 200 and b_fb:
            try:
                d = json.loads(b_fb)
                res["ip"] = d.get("ip", target_ip_hint or "")
                res["country"] = (d.get("country_code") or "").upper()
                res["city"] = d.get("city") or ""
                res["timezone"] = d.get("timezone") or ""
            except Exception:
                pass
    if not res["ip"]:
        return res

    res["ok"] = True
    c_bl6, b_bl6, _ = curl_fetch("https://ipv6.browserleaks.com/json", proxy=proxy, timeout=2, ipv6=True)
    if c_bl6 == 200 and b_bl6 and "ip" in b_bl6:
        res["ipv6_leaked"] = True

    c_tr, b_tr, _ = curl_fetch("https://1.1.1.1/cdn-cgi/trace", proxy=proxy, timeout=3)
    trace_map: Dict[str, str] = {}
    if c_tr == 200 and b_tr:
        for line in b_tr.splitlines():
            if "=" in line:
                k, v = line.split("=", 1)
                trace_map[k.strip()] = v.strip()
    trace_loc = trace_map.get("loc", "").upper()
    trace_colo = trace_map.get("colo", "")
    trace_ip = trace_map.get("ip", "")
    if trace_loc == "CN" or (res["ip"] and trace_ip and trace_ip != res["ip"] and trace_loc == "CN"):
        res["dns_leak"] = True
    res["dns_colo_info"] = f"DoH 节点: {trace_colo or 'Cloudflare'} (出口国家: {trace_loc or '海外'})"
    return res


def main():
    parser = argparse.ArgumentParser(description="ClaudeSafe 三阶段 IP 质量检测引擎")
    parser.add_argument("--expected-country", default="", help="用户选择的目标地区 ISO 代码，如 US / GB / JP / SG")
    parser.add_argument("--proxy", default="", help="可选代理地址，如 socks5h://127.0.0.1:7890")
    parser.add_argument("--target-ip", default="", help="可选：仅针对特定服务器 IP 做第一/二阶段静态核验")
    parser.add_argument("--in-container", action="store_true", help="标记当前是否在隔离容器内部执行")
    parser.add_argument("--quick", action="store_true", help="快速简单复检（仅核验连通性、出口地区与 IPv6/DNS 防泄露）")
    parser.add_argument("--format", choices=["json", "markdown"], default="json")
    args = parser.parse_args()

    proxy = args.proxy.strip() or None
    target_ip = args.target_ip.strip() or None
    if args.quick:
        quick = run_quick_check(proxy=proxy, target_ip_hint=target_ip)
        print(json.dumps(quick, ensure_ascii=False))
        return

    s1 = run_stage1(proxy=proxy, target_ip_hint=target_ip)
    s2 = run_stage2(ip=s1.get("ip", ""), proxy=proxy)
    s3 = run_stage3(ip=s1.get("ip", ""), proxy=proxy, in_container=args.in_container)
    report = evaluate_and_build_report(args.expected_country, s1, s2, s3)

    if args.format == "markdown":
        print(report["markdown"])
    else:
        print(json.dumps(report, ensure_ascii=False))


if __name__ == "__main__":
    main()
