#!/bin/sh
# ==============================================================================
# ClaudeSafe 网络网关硬熔断入口（iptables Kill-Switch + IPv6 封禁 + sing-box）
# 作用：即使 sing-box 意外崩溃或重启，eth0 上也不可能有任何数据包直连泄露，
#       同时阻止容器扫描宿主机上的其他监听端口（横向隔离）。
# ==============================================================================
set -eu

CONF="/etc/sing-box/config.json"

if [ ! -f "$CONF" ]; then
  echo "[net] 错误：找不到配置文件 $CONF" >&2
  exit 1
fi

PROXY_HOST="$(jq -r '.outbounds[0].server // empty' "$CONF")"
PROXY_PORT="$(jq -r '.outbounds[0].server_port // empty' "$CONF")"

if [ -z "$PROXY_HOST" ] || [ -z "$PROXY_PORT" ]; then
  echo "[net] 错误：无法从 $CONF 解析上游代理 server / server_port" >&2
  exit 1
fi

# 将代理主机名（如 host.docker.internal 或海外节点域名）解析为真实 IPv4 地址
# 关键防坑：Mac 开启 Clash/Mihomo TUN Fake-IP 时，默认 DNS 会返回 198.18.x.x 假 IP！
# 对公网节点域名优先通过真实公共 DNS (dig @223.5.5.5 / @119.29.29.29 / @1.1.1.1) 解析真实公网 IPv4。
is_fake_ip() {
  case "$1" in
    198.18.*|198.19.*) return 0 ;;
    *) return 1 ;;
  esac
}

resolve_ipv4() {
  target="$1"
  case "$target" in
    host.docker.internal)
      ip="$(getent ahostsv4 "$target" 2>/dev/null | awk '{print $1; exit}')"
      [ -n "$ip" ] || ip="$(awk -v h="$target" '$0 ~ "(^|[[:space:]])" h "([[:space:]]|$)" && $1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ {print $1; exit}' /etc/hosts 2>/dev/null || true)"
      printf '%s' "$ip"
      return 0
      ;;
    *[!0-9.]*)
      # 1) 优先通过海外公共 DoH (Cloudflare / Google) 解析真实公网 IPv4，避免将节点域名优先暴露给国内 DNS；
      #    仅在直连海外 DoH 均不可达时才降级到国内 DoH 兜底，同时彻底绕过宿主机 Clash/Mihomo TUN 的 Fake-IP 劫持
      if command -v curl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
        for doh in \
          "https://1.1.1.1/dns-query?name=${target}&type=A" \
          "https://8.8.8.8/resolve?name=${target}&type=A" \
          "https://223.5.5.5/resolve?name=${target}&type=A" \
          "https://223.6.6.6/resolve?name=${target}&type=A"; do
          ip="$(curl -sS -4 --max-time 3 -H 'accept: application/dns-json' "$doh" 2>/dev/null \
            | jq -r '[.Answer[]? | select(.type==1) | .data][0] // empty' 2>/dev/null || true)"
          if [ -n "$ip" ] && ! is_fake_ip "$ip"; then
            printf '%s' "$ip"
            return 0
          fi
        done
      fi
      # 2) 备选：公共 DNS (dig)，同样优先海外 DNS
      if command -v dig >/dev/null 2>&1; then
        for ns in 1.1.1.1 8.8.8.8 223.5.5.5 119.29.29.29; do
          ip="$(dig +short +time=2 +tries=1 A "$target" @"$ns" 2>/dev/null | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | head -n1 || true)"
          if [ -n "$ip" ] && ! is_fake_ip "$ip"; then
            printf '%s' "$ip"
            return 0
          fi
        done
      fi
      # 3) 兜底：系统解析
      ip="$(getent ahostsv4 "$target" 2>/dev/null | awk '{print $1; exit}')"
      printf '%s' "$ip"
      ;;
    *)
      printf '%s' "$target"
      ;;
  esac
}

PROXY_IP="$(resolve_ipv4 "$PROXY_HOST")"
if [ -z "$PROXY_IP" ]; then
  echo "[net] 错误：无法将上游代理 $PROXY_HOST 解析为 IPv4 地址" >&2
  exit 1
fi

# 若上游代理为海外域名（直连独享节点模式），将解析结果固定写入 /etc/hosts，
# 确保开启 iptables 硬熔断后 sing-box 连接节点无需任何额外外部 DNS 查询
case "$PROXY_HOST" in
  host.docker.internal|*[!0-9.]*)
    if ! grep -qE "[[:space:]]${PROXY_HOST}([[:space:]]|$)" /etc/hosts 2>/dev/null; then
      printf '%s %s\n' "$PROXY_IP" "$PROXY_HOST" >> /etc/hosts
    fi
    ;;
esac

echo "[net] 正在应用 iptables 硬熔断防火墙：仅允许出口代理 ${PROXY_HOST}(${PROXY_IP}):${PROXY_PORT}"

# 1) 彻底封死 IPv6（即便 sysctl 之外仍有残余规则也全部 DROP）
if command -v ip6tables >/dev/null 2>&1; then
  ip6tables -F 2>/dev/null || true
  ip6tables -P INPUT DROP 2>/dev/null || true
  ip6tables -P FORWARD DROP 2>/dev/null || true
  ip6tables -P OUTPUT DROP 2>/dev/null || true
fi

# 2) IPv4 防火墙规则：默认丢弃所有出站，仅白名单放行
iptables -F
iptables -P FORWARD DROP
iptables -P INPUT DROP
iptables -P OUTPUT DROP

# INPUT：放行回环、已建立连接、以及仅从宿主机网桥 eth0 进入的 Selkies 网页桌面 3000 端口（阻断 tun0 侧访问 3000）
iptables -A INPUT -i lo -j ACCEPT
iptables -A INPUT -i tun0 -j ACCEPT
iptables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A INPUT -i eth0 -p tcp --dport 3000 -j ACCEPT

# OUTPUT：放行回环、tun0（由 sing-box 接管）、以及已建立连接的回包（用于网页桌面响应）
iptables -A OUTPUT -o lo -j ACCEPT
iptables -A OUTPUT -o tun0 -j ACCEPT
iptables -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

# OUTPUT：仅允许访问指定的上游 SOCKS5 代理 IP + 端口（TCP & UDP）
iptables -A OUTPUT -d "${PROXY_IP}/32" -p tcp --dport "$PROXY_PORT" -j ACCEPT
iptables -A OUTPUT -d "${PROXY_IP}/32" -p udp --dport "$PROXY_PORT" -j ACCEPT

# OUTPUT：仅当显式开启 ENABLE_HOSTRUN=true 时，才放行访问宿主机 SSH 22 端口
if [ "${ENABLE_HOSTRUN:-false}" = "true" ]; then
  HOST_GW_IP="$(resolve_ipv4 host.docker.internal)"
  if [ -n "$HOST_GW_IP" ]; then
    iptables -A OUTPUT -d "${HOST_GW_IP}/32" -p tcp --dport 22 -j ACCEPT
    echo "[net] 已按需放行宿主机 SSH (hostrun): ${HOST_GW_IP}:22"
  fi
else
  echo "[net] hostrun 已关闭：宿主机 SSH 及其他所有宿主机端口均已被防火墙隔离"
fi

echo "[net] 防火墙硬熔断已激活，启动 sing-box..."
exec /usr/local/bin/sing-box run -c "$CONF"
