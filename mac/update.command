#!/bin/bash
# 双击一键升级容器内的 Claude Desktop、Claude Code CLI 与 Google Chrome
cd "$(dirname "$0")/.." || exit 1
# shellcheck source=lib-common.sh
. mac/lib-common.sh

ensure_docker
instance_pick "${1:-}"
instance_use "$PICKED" || fail "找不到实例：$PICKED"

dc exec -u root desktop /usr/local/bin/cage-update

echo
echo "按回车键关闭窗口..."
[ -t 0 ] && read -r
