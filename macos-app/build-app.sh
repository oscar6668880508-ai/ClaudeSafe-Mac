#!/bin/bash
# ==============================================================================
# 编译并打包完整的 macOS 原生应用：ClaudeSafe.app
# - 使用原生 SwiftUI + AppKit 编译（支持 Apple Silicon arm64 / 当前架构）
# - 自动生成符合 Apple HIG Squircle 规范的高清 AppIcon.icns
# - 内置完整双容器隔离与直连引擎（Contents/Resources/engine），可原地双击也可拖入 /Applications 独立运行
# ==============================================================================
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="${ROOT_DIR}/ClaudeSafe.app"
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RES_DIR="${CONTENTS_DIR}/Resources"
ENGINE_DIR="${RES_DIR}/engine"
TMP_BUILD="/tmp/claudesafe-build-$$"
mkdir -p "$TMP_BUILD"

trap 'rm -rf "$TMP_BUILD"' EXIT

echo "== 1. 准备 macOS 高清应用图标 (AppIcon.icns) =="
MOD_CACHE="/tmp/claudesafe-swift-cache"
mkdir -p "$MOD_CACHE"

# 若已存在锁定的 v2 AppIcon.icns，直接保留原二进制，避免重复渲染导致哈希漂移
if [ -f "${RES_DIR}/AppIcon.icns" ]; then
  echo "    保留现有锁定 AppIcon.icns"
  cp "${RES_DIR}/AppIcon.icns" "${TMP_BUILD}/AppIcon.icns"
else
  MASTER_PNG="${TMP_BUILD}/icon_1024.png"
  ICONSET_DIR="${TMP_BUILD}/AppIcon.iconset"
  mkdir -p "$ICONSET_DIR"

  swiftc -module-cache-path "$MOD_CACHE" "${ROOT_DIR}/macos-app/make-icon.swift" -o "${TMP_BUILD}/make-icon"
  "${TMP_BUILD}/make-icon" "$MASTER_PNG"

  for sz in 16 32 128 256 512; do
    sz2=$((sz * 2))
    sips -z "$sz" "$sz" "$MASTER_PNG" --out "${ICONSET_DIR}/icon_${sz}x${sz}.png" >/dev/null
    sips -z "$sz2" "$sz2" "$MASTER_PNG" --out "${ICONSET_DIR}/icon_${sz}x${sz}@2x.png" >/dev/null
  done
  if ! iconutil -c icns "$ICONSET_DIR" -o "${TMP_BUILD}/AppIcon.icns" 2>/dev/null; then
    sips -z 512 512 "$MASTER_PNG" --out "${TMP_BUILD}/icon_512.png" >/dev/null
    sips -s format icns "${TMP_BUILD}/icon_512.png" --out "${TMP_BUILD}/AppIcon.icns" >/dev/null
  fi
fi

echo "== 2. 编译原生 SwiftUI 应用二进制 =="
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$ENGINE_DIR"

swiftc \
  -O \
  -module-cache-path "$MOD_CACHE" \
  -parse-as-library \
  -framework SwiftUI \
  -framework AppKit \
  -framework WebKit \
  "${ROOT_DIR}/macos-app/Sources/"*.swift \
  -o "${MACOS_DIR}/ClaudeSafe"

chmod 755 "${MACOS_DIR}/ClaudeSafe"
cp "${TMP_BUILD}/AppIcon.icns" "${RES_DIR}/AppIcon.icns"

echo "== 3. 写入 Info.plist 与内嵌容器直连引擎 =="
cat > "${CONTENTS_DIR}/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>
  <string>ClaudeSafe</string>
  <key>CFBundleDisplayName</key>
  <string>ClaudeSafe</string>
  <key>CFBundleIdentifier</key>
  <string>com.claudesafe.mac</string>
  <key>CFBundleVersion</key>
  <string>2.0.0</string>
  <key>CFBundleShortVersionString</key>
  <string>2.0</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleExecutable</key>
  <string>ClaudeSafe</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key>
  <true/>
</dict>
</plist>
EOF

# 同步单一真源 mac/ip-quality-audit.py 至 net/ 与 desktop/，消除多副本手工同步漂移
cp "${ROOT_DIR}/mac/ip-quality-audit.py" "${ROOT_DIR}/net/ip-quality-audit.py"
cp "${ROOT_DIR}/mac/ip-quality-audit.py" "${ROOT_DIR}/desktop/root/usr/local/bin/cage-ip-audit"
chmod 755 "${ROOT_DIR}/net/ip-quality-audit.py" "${ROOT_DIR}/desktop/root/usr/local/bin/cage-ip-audit"

# 打包内置引擎资源（支持把 ClaudeSafe.app 拖入 /Applications 独立运行）
cp "${ROOT_DIR}/compose.yaml" "${ROOT_DIR}/compose.dmi.yaml" "${ROOT_DIR}/.env.example" "$ENGINE_DIR/"
cp -R "${ROOT_DIR}/net" "${ROOT_DIR}/desktop" "${ROOT_DIR}/mac" "$ENGINE_DIR/"
rm -f "${ENGINE_DIR}/net/sing-box.json" "${ENGINE_DIR}/net/nodes.json"
find "$ENGINE_DIR" -name "__pycache__" -type d -exec rm -rf {} + 2>/dev/null || true

echo "== 4. 应用本地 Ad-hoc 代码签名并清理隔离属性 =="
xattr -cr "$APP_DIR" 2>/dev/null || true
codesign --force --deep --sign - "$APP_DIR"

echo
echo "[√] 构建成功：${APP_DIR}"
echo "    可直接双击打开 ClaudeSafe.app，也可将其拖入 /Applications 应用程序文件夹独立使用！"
