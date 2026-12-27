#!/bin/bash
# 桌面会话入口：清洗所有容器配置环境变量，加载最新自动适配的节点时区与语言，再启动 XFCE。

for v in $(compgen -e); do
  case "$v" in
    SELKIES_SESSION_BUS|SELKIES_SESSION_ID) ;;
    SELKIES_*|BOX_*|HOST_*|GEO_*|MANUAL_*|ALLOW_FULL_SUDO|CUSTOM_USER|PASSWORD|WEB_*|TITLE|LSIO_*|S6_*|VIRTUAL_ENV|PUID|PGID|START_DOCKER|DISABLE_DRI3|NVIDIA_*|FAKE_UDEV_LIB)
      unset "$v" ;;
  esac
done

# 加载 05-geo-sync 动态写入的节点时区与语言
if [ -r /etc/profile.d/99-locale.sh ]; then
  # shellcheck disable=SC1091
  . /etc/profile.d/99-locale.sh
fi

# 清理 PATH 中的容器底座内部目录
clean=""
IFS=: read -r -a parts <<<"$PATH"
for p in "${parts[@]}"; do
  case "$p" in /lsiopy/bin|/command|"") continue ;; esac
  clean="${clean:+$clean:}$p"
done
export PATH="$clean"

exec bash /defaults/startwm.base.sh "$@"
