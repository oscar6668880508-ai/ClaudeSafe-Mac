#!/usr/bin/env python3
"""
Unit tests for ClaudeSafe core Python engines:
- mac/ip-quality-audit.py (evaluate_and_build_report scoring, high-latency non-deduction, leak & region rules)
- mac/parse-node.py (URI parsing, sing-box config generation, OrbStack 198.18.0.0/15 exclusion)
"""
import importlib.machinery
import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
AUDIT_PATH = ROOT / "mac" / "ip-quality-audit.py"
PARSE_PATH = ROOT / "mac" / "parse-node.py"
TEMPLATE_PATH = ROOT / "net" / "sing-box.json.example"


def load_module(name: str, path: Path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    spec = importlib.util.spec_from_loader(name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


audit = load_module("ip_quality_audit", AUDIT_PATH)


def make_clean_stages(country="US", is_native=True, is_residential=True, latency=45.0, jitter=5.0):
    s1 = {
        "ip": "73.162.84.19",
        "city": "Los Angeles",
        "region": "California",
        "country": country,
        "timezone": "America/Los_Angeles",
        "asn": "AS7922",
        "org": "Comcast Cable",
        "prefix": "73.160.0.0/14",
        "rdns": "c-73-162-84-19.hsd1.ca.comcast.net",
        "rir_country": country if is_native else "SG",
        "ip_type_label": "原生 IP · ISP 原生家宽/运营商网络",
        "is_native": is_native,
        "is_residential": is_residential,
        "sources": {"ping0.cc": {"status": "成功"}},
    }
    s2 = {
        "scamalytics_score": 0,
        "scamalytics_risk": "low",
        "ipqs_score": 0,
        "abuse_reports": 0,
        "proxy_vpn_flags": [],
        "datacenter_flagged": not is_residential,
        "sources": {
            "Scamalytics": {"status": "成功", "fraud_score": 0, "risk_level": "low", "flags": "无"},
            "IPQualityScore": {"status": "成功", "fraud_score": 0},
            "AbuseIPDB": {"status": "成功", "total_reports": 0, "abuse_confidence": "0%", "usage_type": "ISP"},
        },
    }
    s3 = {
        "browserleaks_ipv4": "73.162.84.19",
        "ipv6_leaked": False,
        "dns_leak": False,
        "dns_colo_info": "DoH 节点: LAX (出口国家: US)",
        "webrtc_protected": True,
        "latency_ms": latency,
        "jitter_ms": jitter,
        "bandwidth_mbps": 150.0,
        "speed_source": "Cloudflare Speed Test",
        "sources": {
            "BrowserLeaks": {
                "ipv4_seen": "73.162.84.19",
                "ipv4_consistent": True,
                "ipv6_leak": "安全",
                "dns_leak": "安全",
                "webrtc_status": "安全",
            }
        },
    }
    return s1, s2, s3


class TestIPQualityAuditScoring(unittest.TestCase):
    def test_high_latency_and_jitter_do_not_deduct_score(self):
        s1, s2, s3 = make_clean_stages(country="TW", latency=3075.0, jitter=1946.8)
        rep = audit.evaluate_and_build_report("TW", s1, s2, s3)
        self.assertTrue(rep["ok"])
        self.assertEqual(rep["score"], 100)
        self.assertTrue(rep["region_matched"])
        self.assertEqual(rep["anomalies"], [])

    def test_unsupported_region_hard_penalty(self):
        s1, s2, s3 = make_clean_stages(country="HK")
        rep = audit.evaluate_and_build_report("US", s1, s2, s3)
        self.assertLessEqual(rep["score"], 30)
        self.assertIn("高风险", rep["risk_level"])

    def test_region_mismatch_deducts_25(self):
        s1, s2, s3 = make_clean_stages(country="JP")
        rep = audit.evaluate_and_build_report("US", s1, s2, s3)
        self.assertFalse(rep["region_matched"])
        self.assertEqual(rep["score"], 75)

    def test_ipv6_and_dns_leak_deductions(self):
        s1, s2, s3 = make_clean_stages(country="US")
        s3["ipv6_leaked"] = True
        s3["dns_leak"] = True
        rep = audit.evaluate_and_build_report("US", s1, s2, s3)
        self.assertEqual(rep["score"], 50)
        self.assertFalse(rep["meets_native_residential"])

    def test_datacenter_ip_deducts_8_but_passes(self):
        s1, s2, s3 = make_clean_stages(country="US", is_residential=False)
        rep = audit.evaluate_and_build_report("US", s1, s2, s3)
        self.assertEqual(rep["score"], 92)
        self.assertFalse(rep["meets_native_residential"])


class TestNodeParser(unittest.TestCase):
    def test_import_and_select_vless_and_trojan_preserves_orbstack_exclusion(self):
        raw = "\n".join([
            "vless://11111111-2222-3333-4444-555555555555@us-lax.example.com:443?security=tls&sni=us-lax.example.com&type=tcp#US-LAX",
            "trojan://mySecretPass@tw-hinet.example.com:8443?sni=tw-hinet.example.com#TW-HiNet",
        ])
        with tempfile.TemporaryDirectory() as tmp:
            nodes_json = Path(tmp) / "nodes.json"
            sb_json = Path(tmp) / "sing-box.json"

            p1 = subprocess.run(
                [sys.executable, str(PARSE_PATH), "import-text", str(nodes_json), raw],
                capture_output=True,
                text=True,
                check=True,
            )
            nodes = json.loads(p1.stdout)
            self.assertEqual(len(nodes), 2)
            self.assertEqual(nodes[0]["server"], "us-lax.example.com")
            self.assertEqual(nodes[1]["server"], "tw-hinet.example.com")

            subprocess.run(
                [sys.executable, str(PARSE_PATH), "select-node", str(nodes_json), str(sb_json), nodes[1]["id"], str(TEMPLATE_PATH)],
                capture_output=True,
                text=True,
                check=True,
            )
            cfg = json.loads(sb_json.read_text(encoding="utf-8"))
            self.assertEqual(cfg["outbounds"][0]["server"], "tw-hinet.example.com")
            self.assertEqual(cfg["outbounds"][0]["server_port"], 8443)
            inb = cfg["inbounds"][0]
            self.assertIn("198.18.0.0/15", inb.get("route_exclude_address", []))

            # Test remove-node and reset-unconfigured
            p_rem = subprocess.run(
                [sys.executable, str(PARSE_PATH), "remove-node", str(nodes_json), nodes[0]["id"]],
                capture_output=True,
                text=True,
                check=True,
            )
            rem_nodes = json.loads(p_rem.stdout)
            self.assertEqual(len(rem_nodes), 1)
            self.assertEqual(rem_nodes[0]["id"], nodes[1]["id"])

            p_reset = subprocess.run(
                [sys.executable, str(PARSE_PATH), "reset-unconfigured", str(sb_json), str(TEMPLATE_PATH)],
                capture_output=True,
                text=True,
                check=True,
            )
            summary = json.loads(p_reset.stdout)
            self.assertEqual(summary["server"], "")
            self.assertEqual(summary["server_port"], 0)
            self.assertEqual(summary["protocol_label"], "未配置节点")

    def test_clash_yaml_ws_grpc_and_unquoted_spaced_names(self):
        clash_yaml = "\n".join([
            "proxies:",
            "  - {name: US Dedicated WS 01, type: vless, server: ws.example.com, port: 443, uuid: 11111111-2222-3333-4444-555555555555, tls: true, servername: ws.example.com, network: ws, ws-opts: {path: /vless-ws, headers: {Host: cdn.example.com}}}",
            "  - {name: JP Dedicated gRPC 02, type: trojan, server: grpc.example.com, port: 443, password: secret, sni: grpc.example.com, network: grpc, grpc-opts: {grpc-service-name: my-grpc}}",
        ])
        with tempfile.TemporaryDirectory() as tmp:
            nodes_json = Path(tmp) / "nodes.json"
            p = subprocess.run(
                [sys.executable, str(PARSE_PATH), "import-text", str(nodes_json), clash_yaml],
                capture_output=True,
                text=True,
                check=True,
            )
            nodes = json.loads(p.stdout)
            self.assertEqual(len(nodes), 2)
            self.assertEqual(nodes[0]["name"], "US Dedicated WS 01")
            self.assertEqual(nodes[0]["outbound"]["transport"]["type"], "ws")
            self.assertEqual(nodes[0]["outbound"]["transport"]["path"], "/vless-ws")
            self.assertEqual(nodes[0]["outbound"]["transport"]["headers"]["Host"], "cdn.example.com")
            self.assertEqual(nodes[1]["name"], "JP Dedicated gRPC 02")
            self.assertEqual(nodes[1]["outbound"]["transport"]["type"], "grpc")
            self.assertEqual(nodes[1]["outbound"]["transport"]["service_name"], "my-grpc")


if __name__ == "__main__":
    unittest.main()
