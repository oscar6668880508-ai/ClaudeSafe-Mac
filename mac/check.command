#!/bin/bash
# 双击运行深度安全与防风控自检（含 0-100 综合纯净度评分）
cd "$(dirname "$0")/.." || exit 1
# shellcheck source=lib-common.sh
. mac/lib-common.sh

ensure_docker
instance_pick "${1:-}"
instance_use "$PICKED" || fail "找不到实例：$PICKED"

dc exec -u root desktop /usr/local/bin/cage-check

echo
echo "按回车键关闭窗口..."
[ -t 0 ] && read -r
