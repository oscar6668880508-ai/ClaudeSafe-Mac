#!/bin/bash
# ==============================================================================
# ClaudeSafe Mac 端公共库（兼容 macOS 自带 bash 3.2）
# 支持 Docker Desktop / OrbStack / Colima 自动识别与一机多开实例管理
# ==============================================================================

INSTANCES_DIR="instances"

fail() {
  echo
  echo "✗ $*"
  [ -t 0 ] && { echo "按回车键关闭窗口..."; read -r; }
  exit 1
}

# 读取 / 写入当前 $ENV_FILE 中的键值
get_env() {
  local key="$1"
  [ -f "$ENV_FILE" ] || return 0
  grep -E "^${key}=" "$ENV_FILE" 2>/dev/null | tail -n1 | cut -d= -f2-
}

set_env() {
  local key="$1" val="$2" tmp
  [ -f "$ENV_FILE" ] || touch "$ENV_FILE"
  tmp="$(mktemp)"
  awk -v k="$key" -v v="$val" '
    BEGIN { done=0 }
    index($0, k "=") == 1 { if (!done) { print k "=" v; done=1 } next }
    { print }
    END { if (!done) print k "=" v }
  ' "$ENV_FILE" > "$tmp"
  mv "$tmp" "$ENV_FILE"
  chmod 600 "$ENV_FILE"
}

# 自动检测并启动 Mac 上的 Docker 运行时（优先 OrbStack，其次 Docker Desktop，其次 Colima）
ensure_docker() {
  # 补充常见 Mac Docker CLI 路径
  export PATH="/usr/local/bin:/opt/homebrew/bin:$HOME/.orbstack/bin:/Applications/Docker.app/Contents/Resources/bin:$PATH"

  if ! command -v docker >/dev/null 2>&1; then
    fail "未检测到 docker 命令。请先在 Mac 上安装 OrbStack（推荐，更省内存）或 Docker Desktop。"
  fi

  if ! docker info >/dev/null 2>&1; then
    if [ -d "/Applications/OrbStack.app" ]; then
      echo "正在启动 OrbStack..."
      open -a OrbStack
    elif [ -d "/Applications/Docker.app" ]; then
      echo "正在启动 Docker Desktop..."
      open -a Docker
    elif command -v colima >/dev/null 2>&1; then
      echo "正在启动 Colima..."
      colima start
    else
      fail "Docker 引擎未运行，请手动启动 OrbStack 或 Docker Desktop 后重试。"
    fi
    local _
    for _ in $(seq 1 60); do
      docker info >/dev/null 2>&1 && break
      sleep 2
    done
  fi
  docker info >/dev/null 2>&1 || fail "Docker 启动超时，请确认 OrbStack / Docker Desktop 已就绪后重试。"
}

# 实例管理
instance_list() {
  echo default
  local d
  for d in "$INSTANCES_DIR"/*/; do
    [ -f "${d}.env" ] && basename "$d"
  done 2>/dev/null
}

instance_use() {
  INSTANCE="$1"
  if [ "$INSTANCE" = "default" ]; then
    ENV_FILE=".env"
    PROJECT="claudesafe"
  else
    ENV_FILE="$INSTANCES_DIR/$INSTANCE/.env"
    PROJECT="claudesafe-$INSTANCE"
  fi
  [ -f "$ENV_FILE" ] || { echo "找不到实例 $INSTANCE 的配置：$ENV_FILE"; return 1; }
}

dc() {
  docker compose -p "$PROJECT" --env-file "$ENV_FILE" "$@"
}

port_of() {
  ( instance_use "$1" >/dev/null 2>&1 && p="$(get_env DESKTOP_PORT)" && echo "${p:-3000}" )
}

instance_pick() {
  local arg="${1:-}" names=() n i ans name
  if [ -n "$arg" ]; then PICKED="$arg"; return 0; fi
  for name in $(instance_list); do names+=("$name"); done
  n=${#names[@]}
  if [ "$n" -le 1 ]; then PICKED=default; return 0; fi
  echo
  echo "【选择隔离实例】"
  for ((i = 0; i < n; i++)); do
    printf '  %d) %-14s http://127.0.0.1:%s\n' $((i + 1)) "${names[$i]}" "$(port_of "${names[$i]}")"
  done
  [ "${ALLOW_ALL:-0}" = "1" ] && echo "  a) 全部实例"
  read -r -p "  请输入编号（回车默认选 1）：" ans
  ans="${ans:-1}"
  if [ "${ALLOW_ALL:-0}" = "1" ] && [[ "$ans" == [aA] ]]; then PICKED=all; return 0; fi
  if [[ "$ans" =~ ^[0-9]+$ ]] && [ "$ans" -ge 1 ] && [ "$ans" -le "$n" ]; then
    PICKED="${names[$((ans - 1))]}"
    return 0
  fi
  fail "无效编号：$ans"
}

# 随机身份生成（每台独立且持久化，真实商用主机名 + 真实厂商 OUI MAC + 强随机 Web 鉴权密码）
gen_hostname() {
  local names=(alex amy andrew anna ben beth brian carlos chris claire daniel david diana emily emma eric ethan
    grace hannah henry isaac jack james jason jenny jessica john jordan josh julia kate kevin kyle laura leo
    linda lucas luke maria mark matt maya megan michael mike nate nick nina noah olivia omar paul peter rachel
    ryan sam sara sean sophia steve tom tony tyler victor will zoe aaron adam alan amber ashley austin
    blake brandon caleb cameron chloe cody colin derek dylan elena evan felix frank gavin hailey ian
    ivan jake jared jeff joel kai karen leah lily logan mason max mia nathan owen quinn riley ruby
    scott seth simon tara theo tim tina wes xavier zack)
  local suf=(desktop desktop pc pc workstation linux dev home office tower)
  local n="${names[$((RANDOM % ${#names[@]}))]}"
  if [ $((RANDOM % 8)) -eq 0 ]; then
    printf '%s\n' "$n"
  else
    printf '%s-%s\n' "$n" "${suf[$((RANDOM % ${#suf[@]}))]}"
  fi
}

gen_mac() {
  # 使用常见 Intel / Dell / Lenovo 商用网卡 OUI 前缀，避免 Docker 默认 02:42:ac 容器指纹
  local ouis=("00:1b:21" "3c:97:0e" "b8:ca:3a" "f0:1f:af" "68:05:ca" "54:e1:ad")
  local oui="${ouis[$((RANDOM % ${#ouis[@]}))]}"
  local tail
  tail="$(openssl rand -hex 3 2>/dev/null | sed -E 's/(..)(..)(..)/\1:\2:\3/')"
  [ -n "$tail" ] || tail="$(printf '%02x:%02x:%02x' $((RANDOM % 256)) $((RANDOM % 256)) $((RANDOM % 256)))"
  printf '%s:%s\n' "$oui" "$tail"
}

gen_password() {
  openssl rand -base64 16 2>/dev/null | tr -dc 'A-Za-z0-9' | head -c 16
}

ensure_identity() {
  local h m pw v
  h="$(get_env BOX_HOSTNAME)"
  if [ -z "$h" ] || [ "$h" = "debian-desktop" ]; then
    h="$(gen_hostname)"
    set_env BOX_HOSTNAME "$h"
    echo "  已生成独立随机主机名：$h"
  fi

  m="$(get_env NET_MAC_ADDRESS)"
  if [ -z "$m" ] || [ "$m" = "00:1b:21:8a:4c:2e" ]; then
    m="$(gen_mac)"
    set_env NET_MAC_ADDRESS "$m"
    echo "  已生成独立随机 MAC：$m"
  fi

  pw="$(get_env WEB_PASSWORD)"
  if [ -z "$pw" ]; then
    pw="$(gen_password)"
    set_env WEB_PASSWORD "$pw"
    echo "  已生成强随机桌面访问密码（已保存在 $ENV_FILE，仅本机可读）"
  fi

  v="$(get_env DATA_VOLUME)"
  if [ -z "$v" ]; then
    if [ "$INSTANCE" = "default" ]; then v="desktop_config"
    else v="desktop-${INSTANCE}_config"; fi
    set_env DATA_VOLUME "$v"
  fi
}

# 探测并展示代理出口节点信息与防分流检查
probe_proxy_node() {
  local test_host="$1" port="$2" geo ip cc city tz cnip
  geo="$(curl -s -m 8 --socks5-hostname "${test_host}:${port}" https://ipinfo.io/json 2>/dev/null || true)"
  if [ -n "$geo" ]; then
    ip="$(printf '%s' "$geo" | sed -nE 's/.*"ip"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p' | head -n1)"
    cc="$(printf '%s' "$geo" | sed -nE 's/.*"country"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p' | head -n1)"
    city="$(printf '%s' "$geo" | sed -nE 's/.*"city"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p' | head -n1)"
    tz="$(printf '%s' "$geo" | sed -nE 's/.*"timezone"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p' | head -n1)"
    echo "  [节点探测] 出口 IP: ${ip:-未知} | 地区: ${city:-未知}, ${cc:-未知} | 时区: ${tz:-未知}"
    echo "  [自动适配] 容器启动后将自动将系统时区、Locale 与 Chrome 语言对齐至该节点！"
    if [ "$cc" = "CN" ]; then
      echo "  [严重警告] 探测到出口位于中国大陆 (CN)！请务必将代理软件切换为【全局模式】并选择海外独享节点！"
    fi
    cnip="$(curl -s -m 6 --socks5-hostname "${test_host}:${port}" https://myip.ipip.net 2>/dev/null || true)"
    if [ -n "$cnip" ] && [ -n "$ip" ] && ! printf '%s' "$cnip" | grep -qF "$ip"; then
      echo "  [分流兼容] 检测到您的 Mac 代理处于【规则/分流模式】（宿主机国内直连）。"
      echo "             ✓ 容器已内置「防分流泄露护盾」：自动拦截 .cn 及国内探测域名，零国内 IP/低延迟泄露，Mac 可放心保持分流！"
      echo "             ★ 如需极致独立（容器 100% 直连海外 VPS），也可以在下方直接粘贴节点链接 (vless:// / trojan:// / ss:// / hy2:// / socks5://)。"
    fi
  fi
}

# 自动检测 Mac 本机正在运行的可用代理（系统代理 -> 环境变量 -> 代理进程监听端口 -> 常见混合端口）
# 成功时设置 DETECTED_PROXY_HOST / DETECTED_PROXY_PORT / DETECTED_PROXY_SRC 并返回 0
detect_mac_proxy() {
  DETECTED_PROXY_HOST=""
  DETECTED_PROXY_PORT=""
  DETECTED_PROXY_SRC=""

  local candidates="" seen="" item hp src h p test_h code
  add_candidate() {
    local ch="$1" cp="$2" csrc="$3"
    [ -n "$ch" ] && [ -n "$cp" ] || return 0
    [[ "$cp" =~ ^[0-9]{1,5}$ ]] || return 0
    [ "$cp" -ge 1 ] && [ "$cp" -le 65535 ] || return 0
    case "$ch" in localhost|0.0.0.0|"*"|"::"|"[::]") ch="127.0.0.1" ;; esac
    case " $seen " in *" ${ch}:${cp} "*) return 0 ;; esac
    seen="$seen ${ch}:${cp}"
    candidates="${candidates}${ch}|${cp}|${csrc}"$'\n'
  }

  # 1) 读取 macOS 系统代理设置（ClashX / Clash Verge / Mihomo / Surge / Stash / Karing / V2RayU 等）
  if command -v scutil >/dev/null 2>&1; then
    local sc s_en s_h s_p h_en h_h h_p hs_en hs_h hs_p
    sc="$(scutil --proxy 2>/dev/null || true)"
    s_en="$(printf '%s\n' "$sc" | awk '/SOCKSEnable/{print $3; exit}')"
    s_h="$(printf '%s\n' "$sc" | awk '/SOCKSProxy/{print $3; exit}')"
    s_p="$(printf '%s\n' "$sc" | awk '/SOCKSPort/{print $3; exit}')"
    [ "$s_en" = "1" ] && add_candidate "$s_h" "$s_p" "macOS 系统 SOCKS5 代理"

    h_en="$(printf '%s\n' "$sc" | awk '/HTTPEnable/{print $3; exit}')"
    h_h="$(printf '%s\n' "$sc" | awk '/HTTPProxy/{print $3; exit}')"
    h_p="$(printf '%s\n' "$sc" | awk '/HTTPPort/{print $3; exit}')"
    [ "$h_en" = "1" ] && add_candidate "$h_h" "$h_p" "macOS 系统代理混合端口"

    hs_en="$(printf '%s\n' "$sc" | awk '/HTTPSEnable/{print $3; exit}')"
    hs_h="$(printf '%s\n' "$sc" | awk '/HTTPSProxy/{print $3; exit}')"
    hs_p="$(printf '%s\n' "$sc" | awk '/HTTPSPort/{print $3; exit}')"
    [ "$hs_en" = "1" ] && add_candidate "$hs_h" "$hs_p" "macOS 系统 HTTPS 代理"
  fi

  # 2) 读取终端环境变量
  local ev raw
  for ev in ALL_PROXY all_proxy HTTPS_PROXY https_proxy HTTP_PROXY http_proxy; do
    eval "raw=\${$ev:-}"
    [ -n "$raw" ] || continue
    raw="${raw#*://}"; raw="${raw#*@}"; raw="${raw%%/*}"
    if [[ "$raw" =~ ^([A-Za-z0-9.-]+):([0-9]{1,5})$ ]]; then
      add_candidate "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "环境变量 ${ev}"
    fi
  done

  # 3) 扫描已知代理软件进程监听的本地端口（适配自定义端口或仅开 TUN 模式的情况）
  if command -v lsof >/dev/null 2>&1; then
    local line proc port
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      proc="$(printf '%s' "$line" | awk '{print $1}')"
      port="$(printf '%s' "$line" | sed -nE 's/.*:([0-9]+)[[:space:]]*\(LISTEN\).*/\1/p')"
      # 跳过常见的管理面板 API 端口（如 9090 / 9097）
      case "$port" in ""|9090|9097|53|5353) continue ;; esac
      add_candidate "127.0.0.1" "$port" "本机进程 ${proc}"
    done <<EOF
$(lsof -nP -iTCP -sTCP:LISTEN 2>/dev/null | grep -iE '^(clash|mihomo|sing-box|surge|karing|stash|v2ray|xray|hiddify|flclash|verge|nekoray|shadow)' || true)
EOF

    # 4) 检查常见混合/SOCKS5 代理端口是否正在监听
    local cp
    for cp in 7890 7897 6153 6152 10808 10809 3067 3066 2080 2081 1080 1087 8889 12334; do
      if lsof -nP -iTCP:"$cp" -sTCP:LISTEN >/dev/null 2>&1; then
        add_candidate "127.0.0.1" "$cp" "常见本机代理端口"
      fi
    done
  fi

  # 依次验证 SOCKS5 实际连通性
  while IFS='|' read -r h p src; do
    [ -n "$h" ] && [ -n "$p" ] || continue
    test_h="$h"
    code="$(curl -s -o /dev/null -m 3 -w '%{http_code}' --socks5-hostname "${test_h}:${p}" https://www.gstatic.com/generate_204 2>/dev/null)"
    if [ "$code" = "204" ]; then
      DETECTED_PROXY_HOST="$h"
      DETECTED_PROXY_PORT="$p"
      DETECTED_PROXY_SRC="$src"
      return 0
    fi
  done <<EOF
$candidates
EOF
  return 1
}

# 自动检测并确认上游代理（包含出口地区探测 + 分流防泄露预检）
ask_proxy() {
  local sb="$1" def="$2" ans yn host port test_host code auto_ok=0
  printf '  正在自动检测本机可用的代理端口...'
  if detect_mac_proxy; then
    echo " 已找到！"
    auto_ok=1
    if [ "$DETECTED_PROXY_HOST" = "127.0.0.1" ]; then
      host="host.docker.internal"
      test_host="127.0.0.1"
    else
      host="$DETECTED_PROXY_HOST"
      test_host="$DETECTED_PROXY_HOST"
    fi
    port="$DETECTED_PROXY_PORT"
    echo "  [√] 自动检测到可用代理：${test_host}:${port}（来源：${DETECTED_PROXY_SRC}）"
    probe_proxy_node "$test_host" "$port"
  else
    echo " 未自动检测到"
    echo "  提示：请确认代理软件已启动且开启了混合/SOCKS5 端口；若代理在局域网其他电脑，可直接输入 IP:端口。"
  fi

  while true; do
    if [ "$auto_ok" = "1" ]; then
      read -r -p "  直接回车使用 ${test_host}:${port}（也可直接粘贴海外节点链接，或输入其他端口 / IP:端口）：" ans || fail "未读取到输入"
      if [ -z "$ans" ]; then
        break
      fi
    else
      read -r -p "  请输入端口、IP:端口或直接粘贴海外节点链接（输入 r 重新检测，回车用 ${def}）：" ans || fail "未读取到输入"
      if [ "$ans" = "r" ] || [ "$ans" = "R" ]; then
        printf '  正在重新自动检测本机代理...'
        if detect_mac_proxy; then
          echo " 已找到！"
          auto_ok=1
          if [ "$DETECTED_PROXY_HOST" = "127.0.0.1" ]; then
            host="host.docker.internal"; test_host="127.0.0.1"
          else
            host="$DETECTED_PROXY_HOST"; test_host="$DETECTED_PROXY_HOST"
          fi
          port="$DETECTED_PROXY_PORT"
          echo "  [√] 自动检测到可用代理：${test_host}:${port}（来源：${DETECTED_PROXY_SRC}）"
          probe_proxy_node "$test_host" "$port"
        else
          echo " 仍未检测到"
        fi
        continue
      fi
      ans="${ans:-$def}"
    fi

    # 支持直接粘贴海外独享节点分享链接（容器直连海外 VPS，宿主机随便分流或不开代理）
    case "$ans" in
      vless://*|vmess://*|trojan://*|ss://*|hysteria2://*|hy2://*|socks5://*|socks://*)
        local parsed p_type p_srv p_port
        if parsed="$(python3 mac/parse-node.py "$sb" "$ans")"; then
          IFS='|' read -r p_type p_srv p_port <<<"$parsed"
          echo "  [√] 已配置容器直连海外节点：${p_type} -> ${p_srv}:${p_port}"
          echo "      （容器 100% 独立全局出海，Mac 宿主机可完全保持分流模式，互不干扰！）"
          if [ "$auto_ok" = "1" ]; then
            set_env PROXY_URL "http://host.docker.internal:${DETECTED_PROXY_PORT}"
          fi
          return 0
        else
          echo "  ✗ 节点链接解析失败，请检查链接格式或改用本机代理端口"
          continue
        fi
        ;;
    esac

    ans="${ans// /}"; ans="${ans#*://}"; ans="${ans%/}"
    if [[ "$ans" =~ ^[0-9]{1,5}$ ]]; then
      host="host.docker.internal"; port="$ans"
    elif [[ "$ans" =~ ^([A-Za-z0-9.-]+):([0-9]{1,5})$ ]]; then
      host="${BASH_REMATCH[1]}"; port="${BASH_REMATCH[2]}"
    else
      echo "  ✗ 格式错误，请输入端口（如 7890）或 IP:端口（如 192.168.1.10:7890）"
      continue
    fi
    if [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then
      echo "  ✗ 端口范围必须在 1~65535 之间"
      continue
    fi
    case "$host" in localhost|127.0.0.1) host="host.docker.internal" ;; esac
    test_host="$host"; [ "$host" = "host.docker.internal" ] && test_host="127.0.0.1"

    printf '  正在测试代理 %s:%s ...' "$test_host" "$port"
    code="$(curl -s -o /dev/null -m 8 -w '%{http_code}' --socks5-hostname "${test_host}:${port}" https://www.gstatic.com/generate_204 2>/dev/null)"
    if [ "$code" = "204" ]; then
      echo " 连通成功！"
      probe_proxy_node "$test_host" "$port"
      break
    fi
    echo " 无法连通"
    auto_ok=0
    read -r -p "  请确认代理已开启且端口正确。回车重新输入，输入 y 强行继续：" yn || fail "未读取到输入"
    case "$yn" in [yY]*) break ;; esac
  done

  sed -i '' -E "/\"outbounds\"/,/\}/ s/\"server\": \"[^\"]*\"/\"server\": \"${host}\"/" "$sb"
  sed -i '' -E "s/\"server_port\": [0-9]+/\"server_port\": ${port}/" "$sb"
  set_env PROXY_URL "http://${host}:${port}"
}

# 询问自动时区与语言适配模式
ask_geo_mode() {
  local ans
  echo
  echo "【自动适配代理节点的时区与语言】"
  echo "  1) 全自动匹配（推荐）：时区和语言全部自动对齐出口节点国家（如美国->洛杉矶/en-US，日本->东京/ja-JP，英国->伦敦/en-GB）"
  echo "  2) 时区跟节点 + 英文界面：时区严格对齐节点，界面语言保持英语（美/英/加/澳/新自动对应地区英文）"
  echo "  3) 手动锁定：固定使用 America/Los_Angeles / en_US.UTF-8"
  read -r -p "  请选择（直接回车选 1）：" ans
  case "${ans:-1}" in
    2) set_env GEO_AUTO_SYNC true; set_env GEO_LANG_MODE english ;;
    3) set_env GEO_AUTO_SYNC false; set_env GEO_LANG_MODE manual ;;
    *) set_env GEO_AUTO_SYNC true; set_env GEO_LANG_MODE auto ;;
  esac
}

first_run_default() {
  ENV_FILE=".env"
  if [ ! -f .env ] && [ -f .env.example ]; then
    cp .env.example .env
    chmod 600 .env
  fi
  if [ ! -f net/sing-box.json ] && [ -f net/sing-box.json.example ]; then
    local tmp; tmp="$(mktemp)"
    cp net/sing-box.json.example "$tmp"
    echo
    echo "【首次配置：上游独享代理】"
    echo "  提醒：请使用自己独享的海外服务器节点，并将代理软件设为【全局模式】。"
    ask_proxy "$tmp" 7890
    chmod 644 "$tmp"
    mv "$tmp" net/sing-box.json
    ask_geo_mode
  fi
}

apply_dmi_override() {
  local img
  rm -f compose.override.yaml
  img="$(get_env DESKTOP_IMAGE)"; img="${img:-claudesafe-desktop:latest}"
  if docker run --rm --entrypoint test "$img" -d /sys/devices/virtual/dmi/id 2>/dev/null; then
    cp compose.dmi.yaml compose.override.yaml
  fi
}

port_in_use() {
  local p="$1" i
  for i in $(instance_list); do [ "$(port_of "$i")" = "$p" ] && return 0; done
  lsof -nP -iTCP:"$p" -sTCP:LISTEN >/dev/null 2>&1
}

free_port() {
  local p=3100
  while port_in_use "$p"; do p=$((p + 1)); done
  echo "$p"
}

open_desktop() {
  local port="$1" user="$2" pass="$3" url
  [ "${NO_BROWSER:-0}" = "1" ] && return 0
  url="http://127.0.0.1:${port}"
  echo
  echo "  桌面访问地址：${url}"
  echo "  登录用户名  ：${user}"
  echo "  登录密码    ：${pass}"
  echo "  （密码已开启本机防劫持保护，保存在 ${ENV_FILE} 中）"
  if [ -d "/Applications/Google Chrome.app" ]; then
    open -na "Google Chrome" --args "--app=${url}"
  else
    open "${url}"
  fi
}

start_instance() {
  local port net_img desk_img user pass t0 told
  instance_use "$1" || fail "找不到实例：$1"
  port="$(get_env DESKTOP_PORT)"; port="${port:-3000}"

  echo
  echo "======== 启动隔离实例：$INSTANCE ========"
  ensure_identity
  user="$(get_env WEB_USER)"; user="${user:-desktop}"
  pass="$(get_env WEB_PASSWORD)"

  if curl -s -o /dev/null -m 2 -u "${user}:${pass}" "http://127.0.0.1:$port" 2>/dev/null; then
    echo "实例 $INSTANCE 已在运行，直接打开桌面窗口..."
    open_desktop "$port" "$user" "$pass"
    return 0
  fi

  net_img="$(get_env NET_IMAGE)"; net_img="${net_img:-claudesafe-net:latest}"
  desk_img="$(get_env DESKTOP_IMAGE)"; desk_img="${desk_img:-claudesafe-desktop:latest}"
  if ! docker image inspect "$net_img" >/dev/null 2>&1 || ! docker image inspect "$desk_img" >/dev/null 2>&1; then
    echo "首次运行正在构建网关与隔离桌面镜像（约 5-15 分钟，取决于代理网速），请保持窗口打开..."
    dc build || fail "镜像构建失败，请检查上方报错及 Docker 代理配置。"
  fi

  apply_dmi_override
  docker volume create "$(get_env DATA_VOLUME)" >/dev/null 2>&1 || true
  dc up -d || fail "容器启动失败，请检查上方报错。"

  echo "等待隔离网络与桌面就绪（正在自动适配节点时区与语言）..."
  t0=$SECONDS; told=0
  while [ $((SECONDS - t0)) -lt 300 ]; do
    if curl -s -o /dev/null -m 2 -u "${user}:${pass}" "http://127.0.0.1:$port" 2>/dev/null; then
      break
    fi
    sleep 2
    if [ "$told" = "0" ] && [ $((SECONDS - t0)) -gt 25 ]; then
      echo "（首次启动会自动安装 Claude Code 并探测节点时区，请耐心等待...）"
      told=1
    fi
  done

  open_desktop "$port" "$user" "$pass"
}

new_instance() {
  local name="$1" dir base_env base_sb port
  [[ "$name" =~ ^[a-z0-9][a-z0-9-]{0,19}$ ]] || fail "实例名仅允许小写字母、数字和连字符（最多 20 位）：$name"
  [ "$name" != "default" ] || fail "default 是默认实例名，请换一个名称"
  dir="$INSTANCES_DIR/$name"
  [ ! -e "$dir" ] || fail "实例 $name 已存在：$dir"

  base_env=".env"; [ -f "$base_env" ] || base_env=".env.example"
  base_sb="net/sing-box.json"; [ -f "$base_sb" ] || base_sb="net/sing-box.json.example"
  mkdir -p "$dir" || fail "无法创建目录 $dir"
  cp "$base_env" "$dir/.env"
  cp "$base_sb" "$dir/sing-box.json"
  chmod 600 "$dir/.env"

  instance_use "$name" || fail "初始化实例失败"
  port="$(free_port)"
  set_env DESKTOP_PORT "$port"
  set_env BOX_HOSTNAME "$(gen_hostname)"
  set_env NET_MAC_ADDRESS "$(gen_mac)"
  set_env WEB_PASSWORD "$(gen_password)"
  set_env DATA_VOLUME "desktop-${name}_config"
  set_env SINGBOX_CONFIG "./$dir/sing-box.json"
  set_env DATA_DIR ""

  echo
  echo "【配置新实例 ${name} 的独立上游代理】"
  echo "  不同账号强烈建议绑定各自独立的海外独享节点端口，彻底防关联！"
  ask_proxy "$dir/sing-box.json" 7890
  ask_geo_mode

  echo
  echo "  [√] 实例 ${name} 创建完成："
  echo "      端口   : ${port}"
  echo "      主机名 : $(get_env BOX_HOSTNAME)"
  echo "      MAC    : $(get_env NET_MAC_ADDRESS)"
  echo "      数据卷 : $(get_env DATA_VOLUME)"
}
