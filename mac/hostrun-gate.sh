#!/bin/bash
# ==============================================================================
# hostrun-gate.sh —— Mac 宿主机侧 SSH 命令安全网关
# 用法：在 Mac 的 ~/.ssh/authorized_keys 中，将容器公钥前缀设为：
#   restrict,command="/path/to/Claude safe/mac/hostrun-gate.sh" ssh-ed25519 AAAA...
# 作用：
#   1. 禁止交互式登录与端口转发（配合 restrict）
#   2. 拦截读取 ~/.ssh 私钥、macOS Keychain (security)、代理敏感配置、sudo 提权等高危命令
#   3. 记录每一条从容器委派到宿主机的命令到 ~/claudesafe-hostrun.log 供审计
# ==============================================================================
set -euo pipefail

LOG_FILE="$HOME/claudesafe-hostrun.log"
CMD="${SSH_ORIGINAL_COMMAND:-}"

if [ -z "$CMD" ]; then
  echo "[hostrun-gate] 拒绝：禁止交互式 Shell 登录，仅允许单条受控命令。" >&2
  exit 1
fi

printf '%s | %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$CMD" >> "$LOG_FILE"

# 高危操作黑名单（防止容器内被攻破的网页/进程窃取 Mac 宿主机凭据）
if printf '%s' "$CMD" | grep -Eqi '(^|[;&|[:space:]])(security|sudo|su|passwd|dscl|launchctl|osascript|ssh-keygen|pbpaste|defaults[[:space:]]+write)([[:space:]]|$)|(\.ssh/|authorized_keys|Keychains/|login\.keychain|sing-box\.json|\.env)'; then
  echo "[hostrun-gate] 拦截高危命令：$CMD" >&2
  exit 126
fi

exec /bin/zsh -lc "$CMD"
