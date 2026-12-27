#!/bin/bash
# 切换代理节点后，双击一键重新探测出口 IP 并自动适配系统时区、Locale 与 Chrome 语言
cd "$(dirname "$0")/.." || exit 1
# shellcheck source=lib-common.sh
. mac/lib-common.sh

ensure_docker
ALLOW_ALL=1 instance_pick "${1:-}"

sync_one() {
  instance_use "$1" || return 1
  echo
  echo "======== 同步节点时区与语言：$1 ========"
  dc exec -u root desktop /usr/local/bin/cage-sync-geo --restart-apps
}

if [ "$PICKED" = "all" ]; then
  for i in $(instance_list); do sync_one "$i"; done
else
  sync_one "$PICKED"
fi

echo
echo "同步完成。按回车键关闭窗口..."
[ -t 0 ] && read -r
