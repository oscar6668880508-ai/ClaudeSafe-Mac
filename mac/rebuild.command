#!/bin/bash
# 安全重建镜像：先自动备份数据卷到 ~/claudesafe-backups/，失败时自动提示回滚
cd "$(dirname "$0")/.." || exit 1
# shellcheck source=lib-common.sh
. mac/lib-common.sh

ensure_docker
instance_pick "${1:-}"
instance_use "$PICKED" || fail "找不到实例：$PICKED"

VOL="$(get_env DATA_VOLUME)"
BAK_DIR="$HOME/claudesafe-backups"
TS="$(date +%Y%m%d-%H%M%S)"
mkdir -p "$BAK_DIR"

if [ -n "$VOL" ] && docker volume inspect "$VOL" >/dev/null 2>&1; then
  echo "正在备份数据卷 ${VOL} 至 ${BAK_DIR}/${VOL}-${TS}.tar.gz ..."
  docker run --rm -v "${VOL}:/src:ro" -v "${BAK_DIR}:/bak" alpine:3.21 \
    tar czf "/bak/${VOL}-${TS}.tar.gz" -C /src . || fail "数据卷备份失败，已中止重建"
  echo "  [√] 备份完成。"
fi

echo "正在拉取最新底座并重建 net 与 desktop 镜像..."
dc build --pull || fail "镜像构建失败，原容器与数据卷未受影响"

echo "正在重启实例 ${PICKED}..."
apply_dmi_override
dc up -d --force-recreate || fail "重建启动失败"

echo "正在运行自检..."
sleep 6
dc exec -u root desktop /usr/local/bin/cage-check || true

echo
echo "重建完成。按回车键关闭窗口..."
[ -t 0 ] && read -r
