# ==============================================================================
# ClaudeSafe 隔离桌面镜像（Mac 专用高安全版）
# 底座：Debian + XFCE + Selkies（支持 Apple Silicon arm64 与 Intel amd64）
# 特点：
#   - 预装 Claude Desktop（官方 GPG 指纹校验）、Google Chrome（arm64 自动兜底 Chromium）
#   - 预生成主流欧美/亚太地区 Locale，支持启动时与切节点后毫秒级自动适配节点时区与语言
#   - 彻底不安装 fcitx5 / 中文输入法包（消除东亚输入法包指纹），仅保留轻量 GTK3 im-sync 防丢字模块
# ==============================================================================
ARG BASE_IMAGE=lscr.io/linuxserver/webtop:debian-xfce

# --- 阶段 1：编译轻量 GTK3 X11 键码同步模块（防止 Mac 宿主机输入法经 Selkies 远程输入中文丢字）---
FROM ${BASE_IMAGE} AS imsync-builder
RUN set -eux; \
    retry() { n=0; until "$@"; do n=$((n+1)); [ "$n" -ge 3 ] && return 1; sleep 2; done; }; \
    retry apt-get update; \
    retry env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        gcc libc6-dev pkg-config libgtk-3-dev
COPY imsync/im-sync.c /src/im-sync.c
RUN gcc -shared -fPIC -O2 -Wall -Werror -o /src/im-sync.so /src/im-sync.c \
        $(pkg-config --cflags --libs gtk+-3.0 x11)

# --- 阶段 2：构建最终隔离桌面镜像 ---
FROM ${BASE_IMAGE}

LABEL org.opencontainers.image.title="ClaudeSafe Desktop" \
      org.opencontainers.image.description="Mac-only hardened isolated desktop for Claude with auto geo timezone/language sync"

ARG CLAUDE_KEY_FPR=31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE

ENV TZ=America/Los_Angeles \
    LANG=en_US.UTF-8 \
    LC_ALL=en_US.UTF-8 \
    LANGUAGE=en_US:en \
    GTK_IM_MODULE=imsync

RUN set -eux; \
    printf 'Acquire::Retries "3";\nAcquire::http::Pipeline-Depth "5";\nAcquire::Languages "none";\n' > /etc/apt/apt.conf.d/80fast; \
    retry() { n=0; until "$@"; do n=$((n+1)); [ "$n" -ge 3 ] && return 1; sleep 2; done; }; \
    retry apt-get update; \
    # 基础桌面依赖（后文独立层会补齐完整标准桌面字体族与 Noto CJK 并卸载大陆特征文泉驿字体）
    retry env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        tzdata locales \
        ca-certificates curl git xz-utils gnupg sudo openssh-client jq procps iproute2 dnsutils python3 \
        fonts-inter fonts-noto-color-emoji papirus-icon-theme \
        gnome-keyring libsecret-1-0 libsecret-tools dbus-x11 xfce4-terminal; \
    \
    # 安装 GitHub 高星 macOS 浅色美化主题 WhiteSur-Light (214KB 预编译包 + WhiteSur 图标)
    retry curl -fsSLo /tmp/WhiteSur-Light.tar.xz \
        https://raw.githubusercontent.com/vinceliuice/WhiteSur-gtk-theme/master/release/WhiteSur-Light.tar.xz \
      && tar -xf /tmp/WhiteSur-Light.tar.xz -C /usr/share/themes/ && rm -f /tmp/WhiteSur-Light.tar.xz || true; \
    git clone --depth 1 https://github.com/vinceliuice/WhiteSur-icon-theme.git /tmp/ws-icons \
      && /tmp/ws-icons/install.sh -d /usr/share/icons && rm -rf /tmp/ws-icons || true; \
    git clone --depth 1 https://github.com/vinceliuice/WhiteSur-cursors.git /tmp/ws-cursors \
      && mkdir -p /usr/share/icons/WhiteSur-cursors && cp -r /tmp/ws-cursors/dist/* /usr/share/icons/WhiteSur-cursors/ && rm -rf /tmp/ws-cursors || true; \
    mkdir -p /usr/share/backgrounds && retry curl -fsSLo /usr/share/backgrounds/WhiteSur-light.jpg \
      https://raw.githubusercontent.com/vinceliuice/WhiteSur-wallpapers/main/1080p/WhiteSur-light.jpg || true; \
    \
    # 构建阶段仅预生成 en_US.UTF-8（1 秒完成）；其他国家 Locale 由 cage-sync-geo 在首次启动时按需毫秒级生成
    sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen; \
    locale-gen en_US.UTF-8; \
    ln -snf /usr/share/zoneinfo/America/Los_Angeles /etc/localtime; \
    echo "America/Los_Angeles" > /etc/timezone; \
    update-locale LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 LANGUAGE=en_US:en

RUN set -eux; \
    retry() { n=0; until "$@"; do n=$((n+1)); [ "$n" -ge 3 ] && return 1; sleep 2; done; }; \
    ARCH="$(dpkg --print-architecture)"; \
    # 安装官方 Claude Desktop（校验 GPG 指纹）
    retry curl -fsSLo /usr/share/keyrings/claude-desktop-archive-keyring.asc \
        https://downloads.claude.ai/claude-desktop/key.asc; \
    gpg --show-keys --with-colons /usr/share/keyrings/claude-desktop-archive-keyring.asc \
        | grep -q "fpr:::::::::${CLAUDE_KEY_FPR}:"; \
    echo "deb [arch=amd64,arm64 signed-by=/usr/share/keyrings/claude-desktop-archive-keyring.asc] https://downloads.claude.ai/claude-desktop/apt/stable stable main" \
        > /etc/apt/sources.list.d/claude-desktop.list; \
    \
    # Apple Silicon (arm64) 直接安装原生 Chromium，跳过 Google Chrome amd64 无包重试浪费
    if [ "$ARCH" = "amd64" ]; then \
      retry curl -fsSL https://dl.google.com/linux/linux_signing_key.pub \
          | gpg --dearmor -o /usr/share/keyrings/google-chrome.gpg; \
      echo "deb [arch=amd64 signed-by=/usr/share/keyrings/google-chrome.gpg] https://dl.google.com/linux/chrome/deb/ stable main" \
          > /etc/apt/sources.list.d/google-chrome.list; \
      retry apt-get update; \
      retry env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends claude-desktop google-chrome-stable; \
    else \
      retry apt-get update; \
      retry env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends claude-desktop chromium; \
    fi; \
    \
    # 占位 machine-id（首次启动由 10-identity 替换为每台独立的随机持久化值）
    mkdir -p /var/lib/dbus; \
    echo "00000000000000000000000000000000" > /etc/machine-id; \
    cp /etc/machine-id /var/lib/dbus/machine-id; \
    \
    # 确保 Chrome / Chromium 策略目录存在
    mkdir -p /etc/opt/chrome/policies/managed /etc/chromium/policies/managed; \
    apt-get clean; rm -rf /var/lib/apt/lists/*

# 安装轻量 GTK3 键码同步模块（不启动任何输入法进程）
COPY --from=imsync-builder /src/im-sync.so /tmp/im-sync.so
RUN set -eux; \
    dir="$(ls -d /usr/lib/*/gtk-3.0/3.0.0/immodules | head -n1)"; \
    install -m 644 /tmp/im-sync.so "$dir/im-sync.so"; rm -f /tmp/im-sync.so; \
    "$(ls /usr/lib/*/libgtk-3-0*/gtk-query-immodules-3.0 | head -n1)" --update-cache; \
    grep -q '"imsync"' "$dir/../immodules.cache"

# 补充 GdkPixbuf SVG 矢量图标加载器、补齐真实桌面标准字体族（消除「桌面系统却几乎无字体」的反检测破绽并卸载大陆特征文泉驿字体）及卸载 plank
RUN set -eux; \
    apt-get update; \
    env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        librsvg2-common \
        fonts-dejavu \
        fonts-liberation2 \
        fonts-freefont-ttf \
        fonts-urw-base35 \
        fonts-noto-core \
        fonts-noto-cjk \
        fonts-cantarell \
        fonts-croscore; \
    apt-get purge -y plank fonts-wqy-microhei || true; \
    fc-cache -f || true; \
    /usr/lib/*/gdk-pixbuf-2.0/gdk-pixbuf-query-loaders --update-cache || true; \
    gtk-update-icon-cache -f -t /usr/share/icons/WhiteSur 2>/dev/null || true; \
    gtk-update-icon-cache -f -t /usr/share/icons/Papirus-Light 2>/dev/null || true; \
    apt-get clean; rm -rf /var/lib/apt/lists/*

# 包装桌面会话入口：先清洗容器环境变量、注入动态 Geo TZ/LANG，再进入 XFCE
RUN test -f /defaults/startwm.sh && mv /defaults/startwm.sh /defaults/startwm.base.sh

COPY root/ /
RUN find /custom-cont-init.d /usr/local/bin /defaults/startwm.sh -type f \
        -exec sed -i 's/\r$//' {} + -exec chmod 755 {} +

# 固定 Selkies 网页端像素密度（避免在 Mac 内置 Retina 屏与外接显示器间拖动时分辨率抖动）
RUN set -eux; \
    if [ -f /usr/share/selkies/web/index.html ]; then \
      perl -0pi -e 'BEGIN { local $/; open my $f, "<", "/usr/local/share/cage/dpr-snippet.html" or die; $s = <$f> } s#<title>Selkies</title>#<title>ClaudeSafe 隔离桌面</title>#; s#<head>#<head>$s#' \
        /usr/share/selkies/web/index.html; \
    fi
