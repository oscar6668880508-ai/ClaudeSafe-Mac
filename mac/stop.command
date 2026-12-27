#!/bin/bash
# 双击停止 ClaudeSafe 实例（所有持久化数据卷完整保留）
cd "$(dirname "$0")/.." || exit 1
# shellcheck source=lib-common.sh
. mac/lib-common.sh

ensure_docker
ALLOW_ALL=1 instance_pick "${1:-}"

if [ "$PICKED" = "all" ]; then
  for i in $(instance_list); do
    instance_use "$i" && { echo "正在停止实例 $i..."; dc stop; }
  done
else
  instance_use "$PICKED" || fail "找不到实例：$PICKED"
  echo "正在停止实例 $PICKED..."
  dc stop
fi

echo "已停止。持久化数据卷已安全保留。"
