#!/bin/bash
# 双击交互式修改：代理端口、自动时区语言模式、共享目录、是否开启 hostrun
cd "$(dirname "$0")/.." || exit 1
# shellcheck source=lib-common.sh
. mac/lib-common.sh

first_run_default
ensure_docker
instance_pick "${1:-}"
instance_use "$PICKED" || fail "找不到实例：$PICKED"

SB_PATH="$(get_env SINGBOX_CONFIG)"
SB_PATH="${SB_PATH:-./net/sing-box.json}"

echo
echo "【配置实例：${PICKED}】"
echo "  1) 修改上游代理节点地址/端口"
echo "  2) 修改自动时区与语言适配模式（当前：GEO_AUTO_SYNC=$(get_env GEO_AUTO_SYNC), GEO_LANG_MODE=$(get_env GEO_LANG_MODE)）"
echo "  3) 开启/关闭 hostrun 宿主机算力桥接（当前：ENABLE_HOSTRUN=$(get_env ENABLE_HOSTRUN)）"
read -r -p "请选择操作编号（1-3）：" choice

case "$choice" in
  1)
    ask_proxy "$SB_PATH" 7890
    echo "正在应用新代理配置并重启容器..."
    dc up -d --force-recreate
    ;;
  2)
    ask_geo_mode
    echo "正在重建 desktop 并重新同步节点时区与语言..."
    dc up -d --force-recreate desktop
    ;;
  3)
    cur="$(get_env ENABLE_HOSTRUN)"
    if [ "$cur" = "true" ]; then
      set_env ENABLE_HOSTRUN false
      echo "已关闭 ENABLE_HOSTRUN（防火墙将重新封死宿主机 22 端口）。"
    else
      set_env ENABLE_HOSTRUN true
      echo "已开启 ENABLE_HOSTRUN（建议同时在 ~/.ssh/authorized_keys 中绑定 mac/hostrun-gate.sh 网关）。"
    fi
    dc up -d --force-recreate net
    ;;
  *)
    echo "未做任何修改。"
    ;;
esac

echo
echo "配置完成。按回车键关闭窗口..."
[ -t 0 ] && read -r
