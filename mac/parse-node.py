#!/usr/bin/env python3
"""
ClaudeSafe 通用节点与订阅导入引擎（零第三方依赖，macOS 原生 Python 3）
支持：
  1. import-text <nodes.json> <text_or_sub_url>
     - 自动识别：订阅链接 (http/https)、Base64 订阅内容、多行节点分享链接、Clash YAML proxies 区块、单条节点链接
     - 提取每个节点的备注名、协议、服务器、端口与 sing-box outbound，写入 nodes.json 并输出节点列表 JSON
  2. select-node <nodes.json> <sing-box.json> <node_id> [template.json]
     - 将选中的节点写入 sing-box.json（容器直连模式），输出 NodeSummary JSON
  3. ping-nodes <nodes.json> [node_id]
     - 并发实测所有节点（或指定单个节点）的 TCP 握手延迟 (ms)，更新并返回节点列表 JSON
  4. write-uri / write-local / inspect（保持向后兼容）
"""
import base64
import concurrent.futures
import hashlib
import json
import re
import socket
import subprocess
import sys
import time
import urllib.parse
from typing import Any, Dict, List, Optional, Tuple

SHIELD_DOMAINS = [
    ".cn", "baidu.com", "bdstatic.com", "qq.com", "gtimg.cn", "weixin.qq.com",
    "taobao.com", "alicdn.com", "aliyun.com", "bilibili.com", "zhihu.com",
    "weibo.com", "163.com", "126.com", "sina.com", "feishu.cn", "dingtalk.com",
    "wps.cn", "ipip.net", "cip.cc", "ip138.com", "ip.cn", "pconline.com.cn", "sohu.com"
]

NODE_SCHEMES = ("vless://", "vmess://", "trojan://", "ss://", "hysteria2://", "hy2://", "tuic://", "socks5://", "socks://")


def b64decode_pad(s: str) -> bytes:
    s = re.sub(r"\s+", "", s).replace("-", "+").replace("_", "/")
    s += "=" * ((4 - len(s) % 4) % 4)
    return base64.b64decode(s)


def make_protocol_label(out: dict) -> str:
    if not out.get("server") or int(out.get("server_port") or 0) <= 0:
        return "未配置节点"
    otype = (out.get("type") or "unknown").upper()
    tls = out.get("tls") or {}
    trans = (out.get("transport") or {}).get("type", "").upper()
    suffix = f" + {trans}" if trans else ""
    if (tls.get("reality") or {}).get("enabled"):
        return f"{otype} + Reality{suffix}"
    if tls.get("enabled"):
        return f"{otype} + TLS{suffix}"
    return f"{otype}{suffix}"


def decode_yaml_escapes(s: str) -> str:
    s = re.sub(r"\\U([0-9a-fA-F]{8})", lambda m: chr(int(m.group(1), 16)), s)
    s = re.sub(r"\\u([0-9a-fA-F]{4})", lambda m: chr(int(m.group(1), 16)), s)
    return s


def make_node_record(name: str, out: dict, raw_uri: str = "") -> dict:
    srv = str(out.get("server") or "").strip()
    port = int(out.get("server_port") or 0)
    proto = make_protocol_label(out)
    sni = (out.get("tls") or {}).get("server_name", "")
    clean_name = decode_yaml_escapes(urllib.parse.unquote(name)).strip() if name else f"{proto} · {srv}:{port}"
    key_src = f"{out.get('type')}|{srv}|{port}|{clean_name}"
    nid = hashlib.sha1(key_src.encode("utf-8")).hexdigest()[:10]
    return {
        "id": nid,
        "name": clean_name,
        "type": out.get("type", "unknown"),
        "protocol_label": proto,
        "server": srv,
        "server_port": port,
        "sni": sni,
        "latency_ms": None,
        "raw_uri": raw_uri,
        "outbound": out,
    }


def parse_single_uri(uri: str) -> Optional[dict]:
    uri = uri.strip()
    if not uri or not uri.lower().startswith(NODE_SCHEMES):
        return None

    frag_name = ""
    if "#" in uri:
        base_part, frag = uri.rsplit("#", 1)
        frag_name = urllib.parse.unquote(frag).strip()
    else:
        base_part = uri

    low = base_part.lower()

    if low.startswith(("socks5://", "socks://")):
        u = urllib.parse.urlparse(base_part)
        if not u.hostname:
            return None
        out: Dict[str, Any] = {
            "type": "socks",
            "tag": "upstream-proxy",
            "server": u.hostname,
            "server_port": u.port or 1080,
            "version": "5",
        }
        if u.username:
            out["username"] = urllib.parse.unquote(u.username)
        if u.password:
            out["password"] = urllib.parse.unquote(u.password)
        return make_node_record(frag_name or f"SOCKS5 · {u.hostname}", out, uri)

    if low.startswith("ss://"):
        body = base_part[5:]
        if "@" in body:
            userinfo, hostport = body.rsplit("@", 1)
            if ":" not in userinfo:
                userinfo = b64decode_pad(urllib.parse.unquote(userinfo)).decode("utf-8", errors="ignore")
        else:
            decoded = b64decode_pad(body).decode("utf-8", errors="ignore")
            if "@" not in decoded:
                return None
            userinfo, hostport = decoded.rsplit("@", 1)
        if ":" not in userinfo or ":" not in hostport:
            return None
        method, password = userinfo.split(":", 1)
        hostport = hostport.split("?", 1)[0].rstrip("/")
        host, port = hostport.rsplit(":", 1)
        out = {
            "type": "shadowsocks",
            "tag": "upstream-proxy",
            "server": host.strip("[]"),
            "server_port": int(port),
            "method": urllib.parse.unquote(method),
            "password": urllib.parse.unquote(password),
        }
        return make_node_record(frag_name, out, uri)

    if low.startswith("trojan://"):
        u = urllib.parse.urlparse(base_part)
        if not u.hostname:
            return None
        q = urllib.parse.parse_qs(u.query)
        sni = (q.get("sni") or q.get("peer") or [u.hostname])[0]
        out = {
            "type": "trojan",
            "tag": "upstream-proxy",
            "server": u.hostname,
            "server_port": u.port or 443,
            "password": urllib.parse.unquote(u.username or ""),
            "tls": {
                "enabled": True,
                "server_name": sni,
                "insecure": (q.get("allowInsecure") or ["0"])[0] == "1",
            },
        }
        net_type = (q.get("type") or ["tcp"])[0]
        if net_type == "ws":
            out["transport"] = {
                "type": "ws",
                "path": (q.get("path") or ["/"])[0],
                "headers": {"Host": (q.get("host") or [sni])[0]},
            }
        elif net_type == "grpc":
            out["transport"] = {
                "type": "grpc",
                "service_name": (q.get("serviceName") or [""])[0],
            }
        return make_node_record(frag_name, out, uri)

    if low.startswith("vless://"):
        u = urllib.parse.urlparse(base_part)
        if not u.hostname:
            return None
        q = urllib.parse.parse_qs(u.query)
        sec = (q.get("security") or ["none"])[0]
        sni = (q.get("sni") or [u.hostname])[0]
        fp = (q.get("fp") or ["chrome"])[0]
        out = {
            "type": "vless",
            "tag": "upstream-proxy",
            "server": u.hostname,
            "server_port": u.port or 443,
            "uuid": urllib.parse.unquote(u.username or ""),
        }
        flow = (q.get("flow") or [""])[0]
        if flow:
            out["flow"] = flow
        if sec in ("tls", "reality"):
            tls: Dict[str, Any] = {
                "enabled": True,
                "server_name": sni,
                "utls": {"enabled": True, "fingerprint": fp},
            }
            if sec == "reality":
                tls["reality"] = {
                    "enabled": True,
                    "public_key": (q.get("pbk") or [""])[0],
                    "short_id": (q.get("sid") or [""])[0],
                }
            out["tls"] = tls
        net_type = (q.get("type") or ["tcp"])[0]
        if net_type == "ws":
            out["transport"] = {
                "type": "ws",
                "path": (q.get("path") or ["/"])[0],
                "headers": {"Host": (q.get("host") or [sni])[0]},
            }
        elif net_type == "grpc":
            out["transport"] = {
                "type": "grpc",
                "service_name": (q.get("serviceName") or [""])[0],
            }
        elif net_type == "httpupgrade":
            out["transport"] = {
                "type": "httpupgrade",
                "path": (q.get("path") or ["/"])[0],
                "host": (q.get("host") or [sni])[0],
            }
        return make_node_record(frag_name, out, uri)

    if low.startswith("vmess://"):
        data = json.loads(b64decode_pad(base_part[8:]).decode("utf-8"))
        out = {
            "type": "vmess",
            "tag": "upstream-proxy",
            "server": data["add"],
            "server_port": int(data["port"]),
            "uuid": data["id"],
            "alter_id": int(data.get("aid", 0)),
            "security": data.get("scy") or "auto",
        }
        if data.get("tls") == "tls":
            out["tls"] = {
                "enabled": True,
                "server_name": data.get("sni") or data.get("host") or data["add"],
            }
        if data.get("net") == "ws":
            out["transport"] = {
                "type": "ws",
                "path": data.get("path") or "/",
                "headers": {"Host": data.get("host") or data["add"]},
            }
        elif data.get("net") == "grpc":
            out["transport"] = {"type": "grpc", "service_name": data.get("path") or ""}
        return make_node_record(data.get("ps") or frag_name, out, uri)

    if low.startswith(("hysteria2://", "hy2://")):
        u = urllib.parse.urlparse(base_part)
        if not u.hostname:
            return None
        q = urllib.parse.parse_qs(u.query)
        sni = (q.get("sni") or [u.hostname])[0]
        out = {
            "type": "hysteria2",
            "tag": "upstream-proxy",
            "server": u.hostname,
            "server_port": u.port or 443,
            "password": urllib.parse.unquote(u.username or ""),
            "tls": {
                "enabled": True,
                "server_name": sni,
                "insecure": (q.get("insecure") or ["0"])[0] == "1",
            },
        }
        if (q.get("obfs") or [""])[0] == "salamander":
            out["obfs"] = {"type": "salamander", "password": (q.get("obfs-password") or [""])[0]}
        return make_node_record(frag_name, out, uri)

    if low.startswith("tuic://"):
        u = urllib.parse.urlparse(base_part)
        if not u.hostname:
            return None
        q = urllib.parse.parse_qs(u.query)
        sni = (q.get("sni") or [u.hostname])[0]
        out = {
            "type": "tuic",
            "tag": "upstream-proxy",
            "server": u.hostname,
            "server_port": u.port or 443,
            "uuid": urllib.parse.unquote(u.username or ""),
            "password": urllib.parse.unquote(u.password or ""),
            "congestion_control": (q.get("congestion_control") or ["bbr"])[0],
            "tls": {"enabled": True, "server_name": sni, "alpn": (q.get("alpn") or ["h3"])[0].split(",")},
        }
        return make_node_record(frag_name, out, uri)

    return None


def parse_clash_inline_proxies(text: str) -> List[dict]:
    """轻量解析 Clash YAML 订阅中的 inline JSON-style `- {name: ..., type: ..., server: ..., port: ...}` 及块状 proxies"""
    nodes: List[dict] = []

    def build_from_kv(kv: Dict[str, Any]) -> Optional[dict]:
        ptype = str(kv.get("type", "")).lower()
        srv = str(kv.get("server", "")).strip()
        try:
            port = int(str(kv.get("port", "0")).strip())
        except Exception:
            return None
        if not srv or port <= 0:
            return None
        name = str(kv.get("name") or f"{ptype.upper()} · {srv}:{port}").strip()
        sni = str(kv.get("sni") or kv.get("servername") or srv).strip()
        out: Optional[Dict[str, Any]] = None

        if ptype == "ss":
            out = {
                "type": "shadowsocks", "tag": "upstream-proxy",
                "server": srv, "server_port": port,
                "method": str(kv.get("cipher") or "aes-256-gcm"),
                "password": str(kv.get("password") or ""),
            }
        elif ptype == "trojan":
            out = {
                "type": "trojan", "tag": "upstream-proxy",
                "server": srv, "server_port": port,
                "password": str(kv.get("password") or ""),
                "tls": {"enabled": True, "server_name": sni, "insecure": str(kv.get("skip-cert-verify", "")).lower() == "true"},
            }
        elif ptype == "vmess":
            out = {
                "type": "vmess", "tag": "upstream-proxy",
                "server": srv, "server_port": port,
                "uuid": str(kv.get("uuid") or ""),
                "alter_id": int(str(kv.get("alterId") or 0)),
                "security": str(kv.get("cipher") or "auto"),
            }
            if str(kv.get("tls", "")).lower() == "true":
                out["tls"] = {"enabled": True, "server_name": sni}
        elif ptype == "vless":
            out = {
                "type": "vless", "tag": "upstream-proxy",
                "server": srv, "server_port": port,
                "uuid": str(kv.get("uuid") or ""),
            }
            if kv.get("flow"):
                out["flow"] = str(kv["flow"])
            if str(kv.get("tls", "")).lower() == "true" or kv.get("public-key"):
                tls: Dict[str, Any] = {"enabled": True, "server_name": sni}
                if kv.get("public-key"):
                    tls["reality"] = {"enabled": True, "public_key": str(kv["public-key"]), "short_id": str(kv.get("short-id") or "")}
                    tls["utls"] = {"enabled": True, "fingerprint": str(kv.get("client-fingerprint") or "chrome")}
                out["tls"] = tls
        elif ptype in ("hysteria2", "hy2"):
            out = {
                "type": "hysteria2", "tag": "upstream-proxy",
                "server": srv, "server_port": port,
                "password": str(kv.get("password") or ""),
                "tls": {"enabled": True, "server_name": sni, "insecure": str(kv.get("skip-cert-verify", "")).lower() == "true"},
            }
        elif ptype == "socks5":
            out = {"type": "socks", "tag": "upstream-proxy", "server": srv, "server_port": port, "version": "5"}
            if kv.get("username"):
                out["username"] = str(kv["username"])
            if kv.get("password"):
                out["password"] = str(kv["password"])

        if out and ptype in ("trojan", "vmess", "vless"):
            net_type = str(kv.get("network") or "").lower().strip()
            ws_host = str(kv.get("Host") or kv.get("host") or "").strip()
            ws_path = str(kv.get("path") or "").strip()
            grpc_svc = str(kv.get("grpc-service-name") or kv.get("service-name") or "").strip()
            if net_type == "ws":
                trans: Dict[str, Any] = {"type": "ws", "path": ws_path or "/"}
                if ws_host:
                    trans["headers"] = {"Host": ws_host}
                out["transport"] = trans
            elif net_type == "grpc":
                out["transport"] = {"type": "grpc", "service_name": grpc_svc}
            elif net_type in ("h2", "http"):
                trans = {"type": "http", "path": ws_path or "/"}
                if ws_host:
                    trans["host"] = [h.strip() for h in ws_host.split(",") if h.strip()]
                out["transport"] = trans

        if out:
            return make_node_record(name, out, "")
        return None

    # 1) Inline `{name: ..., type: ...}` (支持未加引号的带空格名称，以及嵌套 reality-opts / ws-opts / grpc-opts / headers)
    nested_container_keys = {"ws-opts", "reality-opts", "grpc-opts", "h2-opts", "http-opts", "headers", "smux", "plugin-opts"}
    override_keys = {"public-key", "short-id", "path", "Host", "host", "grpc-service-name", "service-name"}
    for m in re.finditer(r"-\s*\{([^\n]+)\}", text):
        inner = m.group(1)
        kv: Dict[str, str] = {}
        for km in re.finditer(r'([A-Za-z0-9_-]+)\s*:\s*(?:"([^"]*)"|\'([^\']*)\'|(\{)|([^,\{\}]+))', inner):
            k = km.group(1).strip()
            if km.group(4) is not None or k in nested_container_keys:
                continue
            raw_v = km.group(2) if km.group(2) is not None else (km.group(3) if km.group(3) is not None else (km.group(5) or ""))
            v = raw_v.strip()
            if not v:
                continue
            if k not in kv or k in override_keys:
                kv[k] = v
        rec = build_from_kv(kv)
        if rec:
            nodes.append(rec)

    if nodes:
        return nodes

    # 2) Block-style YAML under `proxies:` (兼容嵌套缩进的 ws-opts / reality-opts / grpc-opts / headers)
    in_proxies = False
    cur: Dict[str, str] = {}
    for line in text.splitlines():
        s = line.strip()
        if re.match(r"^proxies\s*:", s):
            in_proxies = True
            continue
        if in_proxies and line and not line.startswith((" ", "\t", "-")) and ":" in s:
            if cur:
                rec = build_from_kv(cur)
                if rec:
                    nodes.append(rec)
                cur = {}
            break
        if not in_proxies:
            continue
        if re.match(r"^-\s+", s):
            if cur:
                rec = build_from_kv(cur)
                if rec:
                    nodes.append(rec)
                cur = {}
            s = re.sub(r"^-\s+", "", s, count=1).strip()
        if ":" in s and not s.startswith("#"):
            k, v = s.split(":", 1)
            k = k.strip()
            v = v.strip()
            if not v or k in nested_container_keys:
                continue
            v = v.strip("'\"")
            if k not in cur or k in override_keys:
                cur[k] = v
    if cur:
        rec = build_from_kv(cur)
        if rec:
            nodes.append(rec)
    return nodes


def fetch_subscription_url(url: str) -> str:
    cmd = ["curl", "-fsSL", "--proto", "=http,https", "--max-time", "12", "-A", "clash-verge/v2.0.0", url]
    proc = subprocess.run(cmd, capture_output=True, timeout=15)
    if proc.returncode != 0:
        raise RuntimeError(f"无法拉取订阅链接（请确认当前 Mac 网络可访问该订阅地址）：{proc.stderr.decode('utf-8', errors='ignore').strip()}")
    return proc.stdout.decode("utf-8", errors="replace")


def extract_nodes_from_input(raw_input: str) -> List[dict]:
    text = raw_input.strip()
    if not text:
        return []

    # 如果是单独的 http(s):// 订阅链接，自动拉取订阅内容
    if "\n" not in text and re.match(r"^https?://", text, re.I) and "@" not in text.split("/", 3)[2]:
        text = fetch_subscription_url(text)

    # 如果用户输入的是纯域名（如 xxx.example.com），不静默扫描宿主机隐私目录，直接交由前端弹出手动参数补全框
    if "\n" not in text and re.match(r"^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$", text):
        raise ValueError(f"BARE_DOMAIN:{text}")

    nodes: List[dict] = []

    # 尝试解析直接包含的节点 URI
    def scan_lines(content: str):
        for line in content.splitlines():
            line = line.strip()
            if line.lower().startswith(NODE_SCHEMES):
                try:
                    rec = parse_single_uri(line)
                    if rec:
                        nodes.append(rec)
                except Exception:
                    continue

    scan_lines(text)

    # 若未直接找到 URI，尝试 Base64 解码（标准机场/面板订阅格式）
    if not nodes and "proxies:" not in text:
        try:
            decoded = b64decode_pad(text).decode("utf-8", errors="ignore")
            scan_lines(decoded)
        except Exception:
            pass

    # 若仍未找到，尝试 Clash YAML 解析
    if not nodes and ("proxies:" in text or re.search(r"-\s*\{[^}]*server\s*:", text)):
        nodes.extend(parse_clash_inline_proxies(text))

    # 若仍未找到，尝试 sing-box JSON outbounds 解析
    if not nodes and text.startswith("{"):
        try:
            obj = json.loads(text)
            for out in obj.get("outbounds", []):
                if out.get("type") in ("vless", "vmess", "trojan", "shadowsocks", "hysteria2", "tuic", "socks") and out.get("server"):
                    o = dict(out)
                    o["tag"] = "upstream-proxy"
                    nodes.append(make_node_record(out.get("tag") or "", o, ""))
        except Exception:
            pass

    # 去重（按 id）
    seen = set()
    uniq: List[dict] = []
    for n in nodes:
        if n["id"] not in seen:
            seen.add(n["id"])
            uniq.append(n)
    return uniq


def tcp_ping(host: str, port: int, timeout: float = 2.5) -> Optional[float]:
    t0 = time.monotonic()
    try:
        with socket.create_connection((host, int(port)), timeout=timeout):
            return round((time.monotonic() - t0) * 1000.0, 1)
    except Exception:
        return None


def load_or_template(sb_path: str, tmpl_path: Optional[str] = None) -> dict:
    try:
        with open(sb_path, "r", encoding="utf-8") as f:
            return json.load(f)
    except FileNotFoundError:
        if tmpl_path:
            with open(tmpl_path, "r", encoding="utf-8") as f:
                return json.load(f)
        raise


def ensure_orbstack_routes(cfg: dict):
    """确保 route_exclude_address 包含 OrbStack (198.18.0.0/15) 与 Docker Desktop 网段，避免 127.0.0.1:3000 回包被 tun0 吞掉"""
    wanted = ["127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "198.18.0.0/15"]
    for inb in cfg.get("inbounds", []):
        if inb.get("type") == "tun":
            cur = inb.get("route_exclude_address") or []
            for cidr in wanted:
                if cidr not in cur:
                    cur.append(cidr)
            inb["route_exclude_address"] = cur


def set_shield(cfg: dict, enabled: bool):
    ensure_orbstack_routes(cfg)
    rules = [r for r in cfg.get("route", {}).get("rules", []) if r.get("action") != "reject"]
    if enabled:
        rules.append({"domain_suffix": SHIELD_DOMAINS, "action": "reject"})
    cfg.setdefault("route", {})["rules"] = rules


def summarize(cfg: dict) -> dict:
    outs = cfg.get("outbounds") or [{}]
    out = outs[0]
    srv = out.get("server", "")
    port = int(out.get("server_port") or 0)
    otype = out.get("type", "unknown")
    if not srv or port <= 0 or otype == "unconfigured":
        return {
            "mode": "direct_node",
            "type": "unconfigured",
            "protocol_label": "未配置节点",
            "server": "",
            "server_port": 0,
            "sni": "",
            "split_shield": False,
        }
    is_local = srv in ("host.docker.internal", "127.0.0.1", "localhost") or srv.startswith(("192.168.", "10.", "172."))
    tls = out.get("tls") or {}
    has_shield = any(r.get("action") == "reject" for r in cfg.get("route", {}).get("rules", []))
    return {
        "mode": "local_gateway" if is_local and otype in ("socks", "http") and not out.get("username") else "direct_node",
        "type": otype,
        "protocol_label": make_protocol_label(out),
        "server": srv,
        "server_port": port,
        "sni": tls.get("server_name", ""),
        "split_shield": has_shield,
    }


def probe_socks5_port(host: str, port: int, timeout: float = 1.2) -> bool:
    """探测目标本地网关端口是否支持 SOCKS5 握手（若不支持则说明是纯 HTTP 代理端口）"""
    probe_host = "127.0.0.1" if host in ("host.docker.internal", "127.0.0.1", "localhost") else host
    try:
        with socket.create_connection((probe_host, port), timeout=timeout) as sock:
            sock.settimeout(timeout)
            sock.sendall(b"\x05\x01\x00")
            resp = sock.recv(2)
            return len(resp) >= 1 and resp[0] == 0x05
    except Exception:
        return True


def main():
    if len(sys.argv) < 3:
        print("用法: parse-node.py <import-text|select-node|ping-nodes|remove-node|reset-unconfigured|write-uri|write-local|inspect> ...", file=sys.stderr)
        sys.exit(1)

    cmd = sys.argv[1]
    if cmd not in ("import-text", "import-file", "add-manual", "select-node", "ping-nodes", "remove-node", "reset-unconfigured", "write-uri", "write-local", "inspect"):
        cmd = "write-uri"
        args = sys.argv[1:]
    else:
        args = sys.argv[2:]

    if cmd == "inspect":
        cfg = load_or_template(args[0])
        print(json.dumps(summarize(cfg), ensure_ascii=False))
        return

    if cmd == "import-file":
        nodes_path, file_path = args[0], args[1]
        with open(file_path, "r", encoding="utf-8", errors="ignore") as f:
            raw = f.read()
        imported = extract_nodes_from_input(raw)
        if not imported:
            raise ValueError("所选文件中未找到可识别的代理节点配置")
        existing: List[dict] = []
        try:
            with open(nodes_path, "r", encoding="utf-8") as f:
                existing = json.load(f)
        except Exception:
            existing = []
        new_ids = {n["id"] for n in imported}
        merged = imported + [e for e in existing if e.get("id") not in new_ids]
        with open(nodes_path, "w", encoding="utf-8") as f:
            json.dump(merged, f, indent=2, ensure_ascii=False)
        print(json.dumps(merged, ensure_ascii=False))
        return

    if cmd == "add-manual":
        nodes_path, ptype, srv, port_s, secret = args[0], args[1].lower(), args[2].strip(), args[3], args[4]
        sni = args[5].strip() if len(args) > 5 and args[5].strip() else srv
        method = args[6].strip() if len(args) > 6 and args[6].strip() else "aes-256-gcm"
        name = args[7].strip() if len(args) > 7 and args[7].strip() else f"{ptype.upper()} · {srv}:{port_s}"
        port = int(port_s)
        out: Dict[str, Any]
        if ptype == "vless":
            out = {"type": "vless", "tag": "upstream-proxy", "server": srv, "server_port": port, "uuid": secret, "tls": {"enabled": True, "server_name": sni}}
        elif ptype == "trojan":
            out = {"type": "trojan", "tag": "upstream-proxy", "server": srv, "server_port": port, "password": secret, "tls": {"enabled": True, "server_name": sni}}
        elif ptype == "vmess":
            out = {"type": "vmess", "tag": "upstream-proxy", "server": srv, "server_port": port, "uuid": secret, "alter_id": 0, "security": "auto", "tls": {"enabled": True, "server_name": sni}}
        elif ptype in ("ss", "shadowsocks"):
            out = {"type": "shadowsocks", "tag": "upstream-proxy", "server": srv, "server_port": port, "method": method, "password": secret}
        elif ptype in ("hysteria2", "hy2"):
            out = {"type": "hysteria2", "tag": "upstream-proxy", "server": srv, "server_port": port, "password": secret, "tls": {"enabled": True, "server_name": sni}}
        elif ptype == "socks5":
            out = {"type": "socks", "tag": "upstream-proxy", "server": srv, "server_port": port, "version": "5"}
            if ":" in secret:
                u, p = secret.split(":", 1)
                out["username"], out["password"] = u, p
        else:
            raise ValueError(f"不支持的手动协议类型: {ptype}")
        rec = make_node_record(name, out, "")
        existing = []
        try:
            with open(nodes_path, "r", encoding="utf-8") as f:
                existing = json.load(f)
        except Exception:
            existing = []
        merged = [rec] + [e for e in existing if e.get("id") != rec["id"]]
        with open(nodes_path, "w", encoding="utf-8") as f:
            json.dump(merged, f, indent=2, ensure_ascii=False)
        print(json.dumps(merged, ensure_ascii=False))
        return

    if cmd == "import-text":
        nodes_path = args[0]
        raw = args[1] if len(args) > 1 else sys.stdin.read()
        imported = extract_nodes_from_input(raw)
        if not imported:
            raise ValueError(
                "未识别到有效节点。支持粘贴：完整节点链接 (vless:// / vmess:// / trojan:// / ss:// / hy2:// / tuic:// / socks5://)、多行节点列表、Base64 订阅内容、Clash YAML 或订阅链接 (https://...)"
            )
        # 合并已有节点列表（新导入排在前面）
        existing: List[dict] = []
        try:
            with open(nodes_path, "r", encoding="utf-8") as f:
                existing = json.load(f)
        except Exception:
            existing = []
        new_ids = {n["id"] for n in imported}
        merged = imported + [e for e in existing if e.get("id") not in new_ids]
        with open(nodes_path, "w", encoding="utf-8") as f:
            json.dump(merged, f, indent=2, ensure_ascii=False)
        print(json.dumps(merged, ensure_ascii=False))
        return

    if cmd == "select-node":
        nodes_path, sb_path, node_id = args[0], args[1], args[2]
        tmpl = args[3] if len(args) > 3 else None
        with open(nodes_path, "r", encoding="utf-8") as f:
            nodes = json.load(f)
        target = next((n for n in nodes if n.get("id") == node_id), None)
        if not target:
            raise ValueError(f"找不到节点 ID: {node_id}")
        cfg = load_or_template(sb_path, tmpl)
        cfg["outbounds"] = [target["outbound"]]
        set_shield(cfg, False)
        with open(sb_path, "w", encoding="utf-8") as f:
            json.dump(cfg, f, indent=2, ensure_ascii=False)
            f.write("\n")
        print(json.dumps(summarize(cfg), ensure_ascii=False))
        return

    if cmd == "ping-nodes":
        nodes_path = args[0]
        only_id = args[1] if len(args) > 1 else ""
        with open(nodes_path, "r", encoding="utf-8") as f:
            nodes = json.load(f)

        def ping_one(n: dict) -> Tuple[str, Optional[float]]:
            return n["id"], tcp_ping(n["server"], n["server_port"])

        targets = [n for n in nodes if (not only_id or n["id"] == only_id)]
        with concurrent.futures.ThreadPoolExecutor(max_workers=12) as ex:
            results = dict(ex.map(ping_one, targets))
        for n in nodes:
            if n["id"] in results:
                val = results[n["id"]]
                n["latency_ms"] = val if val is not None else -1.0
        with open(nodes_path, "w", encoding="utf-8") as f:
            json.dump(nodes, f, indent=2, ensure_ascii=False)
        print(json.dumps(nodes, ensure_ascii=False))
        return

    if cmd == "remove-node":
        nodes_path, node_id = args[0], args[1]
        try:
            with open(nodes_path, "r", encoding="utf-8") as f:
                nodes = json.load(f)
        except Exception:
            nodes = []
        remaining = [n for n in nodes if n.get("id") != node_id]
        with open(nodes_path, "w", encoding="utf-8") as f:
            json.dump(remaining, f, indent=2, ensure_ascii=False)
        print(json.dumps(remaining, ensure_ascii=False))
        return

    if cmd == "reset-unconfigured":
        sb_path = args[0]
        tmpl = args[1] if len(args) > 1 else None
        cfg = load_or_template(sb_path, tmpl)
        cfg["outbounds"] = [{"type": "block", "tag": "upstream-proxy"}]
        set_shield(cfg, False)
        with open(sb_path, "w", encoding="utf-8") as f:
            json.dump(cfg, f, indent=2, ensure_ascii=False)
            f.write("\n")
        print(json.dumps(summarize(cfg), ensure_ascii=False))
        return

    if cmd == "write-uri":
        sb_path, uri = args[0], args[1]
        tmpl = args[2] if len(args) > 2 else None
        rec = parse_single_uri(uri)
        if not rec:
            raise ValueError("不支持的节点协议（请粘贴完整链接：vless:// / vmess:// / trojan:// / ss:// / hy2:// / tuic:// / socks5://）")
        cfg = load_or_template(sb_path, tmpl)
        cfg["outbounds"] = [rec["outbound"]]
        set_shield(cfg, False)
        with open(sb_path, "w", encoding="utf-8") as f:
            json.dump(cfg, f, indent=2, ensure_ascii=False)
            f.write("\n")
        print(json.dumps(summarize(cfg), ensure_ascii=False))
        return

    if cmd == "write-local":
        sb_path, host, port = args[0], args[1], int(args[2])
        shield = (args[3].lower() != "false") if len(args) > 3 else True
        tmpl = args[4] if len(args) > 4 else None
        raw_host = host
        if host in ("127.0.0.1", "localhost"):
            host = "host.docker.internal"
        cfg = load_or_template(sb_path, tmpl)
        if probe_socks5_port(raw_host, port):
            cfg["outbounds"] = [{"type": "socks", "tag": "upstream-proxy", "server": host, "server_port": port, "version": "5"}]
        else:
            cfg["outbounds"] = [{"type": "http", "tag": "upstream-proxy", "server": host, "server_port": port}]
        set_shield(cfg, shield)
        with open(sb_path, "w", encoding="utf-8") as f:
            json.dump(cfg, f, indent=2, ensure_ascii=False)
            f.write("\n")
        print(json.dumps(summarize(cfg), ensure_ascii=False))
        return


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"节点解析失败: {exc}", file=sys.stderr)
        sys.exit(1)
