#!/bin/bash
# 双击启动 ClaudeSafe（Mac 专享高安全版）
# 支持终端指定实例：mac/start.command work
cd "$(dirname "$0")/.." || exit 1
# shellcheck source=lib-common.sh
. mac/lib-common.sh

first_run_default
ensure_docker
ALLOW_ALL=1 instance_pick "${1:-}"

if [ "$PICKED" = "all" ]; then
  for i in $(instance_list); do start_instance "$i"; done
else
  start_instance "$PICKED"
fi

echo
echo "提示："
echo "  1. 切换代理节点后，双击 mac/sync-geo.command 或桌面「Sync Node Geo」即可自动对齐新节点时区与语言。"
echo "  2. 首次登录 Claude 前，务必双击 mac/check.command 确认安全评分达到 90 分以上。"
