# ClaudeSafe — Project Context (AGENTS.md)

## Overview
Native macOS SwiftUI + AppKit application (`ClaudeSafe.app`, macOS 14+) wrapping a dual-container isolated Debian XFCE + Selkies desktop with container-level proxy routing (`sing-box` TUN + `iptables` kill-switch) and automatic geo timezone/locale alignment.

## Tech Stack & Architecture
- **macOS App (`macos-app/`)**: Pure SwiftUI + AppKit + WebKit compiled directly with `swiftc` (no Xcode project required).
  - `Sources/ClaudeSafeApp.swift`: App entry, `WindowGroup` (`MainWindowView` + dedicated `isolated-desktop` container window), menu commands, Developer Test window (`⇧⌘D`).
  - `Sources/Models.swift`: Data models (`CageInstance` with per-instance `lockedCountry`, `TargetRegion`, `IPQualityReport`, `NodeSummary`, `AntiBanPledgeItem`, `AntiBanStep`).
  - `Sources/EngineController.swift`, `EngineController+NodesAndAudit.swift`, `EngineController+LifecycleAndFiles.swift`, `LocalFileLoader.swift`: Modularized `ObservableObject` state store & async orchestration (OrbStack/Docker lifecycle & Spotlight scan, node parsing, 3-stage + `--quick` IP audit, live container tunnel exit verification, idle auto-disconnect, `docker cp` file import/export).
  - `Sources/EmbeddedDesktopWebView.swift`: `WKWebView` wrapper with automatic HTTP Basic Auth for Selkies (`127.0.0.1:3000`), user-script CSS/JS injection for light theme & dynamic auto-fit viewport resize.
  - `Sources/Views.swift`, `LaunchpadSheetsAndCards.swift`, `GuideAndSupportViews.swift`, `ComplianceGateView.swift`, `DesignTokens.swift`, `SidebarComponents.swift`, `DesktopWorkspaceComponents.swift`: Light-mode native macOS HIG UI.
  - `Sources/DeveloperTestView.swift`: Developer test & 3-stage IP audit window.
  - `make-icon.swift`: Confirmed v2 app icon generator — **DO NOT MODIFY**.
- **Automated Tests (`tests/test_engine_scripts.py`)**: Unit tests for IP quality scoring rules and `sing-box` node parser.
- **Container Engine (`desktop/`, `net/`, `mac/`, `compose.yaml`)**:
  - `desktop/`: Debian Trixie + XFCE + Selkies + WhiteSur-Light GTK/XFWM4 + WhiteSur icons + WhiteSur-cursors + Inter/Noto/DejaVu desktop fonts + native `xfce4-panel` porcelain Dock + `cage-theme` / `cage-launchers` / `cage-sync-geo`.
  - `net/`: `sing-box` TUN + `iptables` OUTPUT DROP + IPv6 disabled. **Do not modify network/node/security contracts during UI refactors.**
  - `mac/`: Python helpers (`parse-node.py`, `ip-quality-audit.py`).

## Build & Verification Commands
```bash
# Build & ad-hoc sign ClaudeSafe.app (must produce 0 warnings)
./macos-app/build-app.sh

# Strict code signature verification
codesign --verify --deep --strict ClaudeSafe.app
```
- Compiler cache path is set to `/tmp/claudesafe-swift-cache`.
- `build-app.sh` copies `desktop/`, `net/`, `mac/`, `compose.yaml`, `compose.dmi.yaml`, `.env.example` into `ClaudeSafe.app/Contents/Resources/engine/` (stripping `net/sing-box.json`).

## Styling & UX Conventions
- **Aesthetic**: Native macOS light-mode, porcelain-white surfaces, warm terracotta accent (`#D95B38` / `rgb(0.85, 0.36, 0.22)`), restrained hairline borders, generous breathing room, tabular monospaced figures for IPs/latency/scores.
- **Region Display Policy**: Never display the Taiwan flag emoji or replace it with a flag icon or `TW` flag badge. Display plain text `中国台湾`.
- **Dynamic Viewport Fit**: Never force macOS fullscreen or force-resize the user's window. Selkies desktop must dynamically resize to fill 100% of the `WKWebView` viewport with zero black bars.
- **Compliance Gate**: First-time users and users entering the testing stage must see and confirm the 4 Anti-Ban Iron Rules and Subscription Checklist highlights before proceeding.

## Security & Git Guardrails
- **NEVER commit**: `.env`, `net/sing-box.json`, `net/nodes.json`, `ClaudeSafe.app/`, or any passwords/proxy URIs.
- **NEVER** bind-mount host `/Users/...` directories for file transfer; always use `docker cp` + `chown 1000:1000` to `/config/Desktop/MacDrop/`.
- **Git workflow**: Commit locally per verified module, keep secrets out of git history, and ensure `python3 -m unittest discover -s tests` and `./macos-app/build-app.sh` pass with 0 warnings before opening a PR.

## Known Pitfalls
1. **Selkies served HTML**: Running Selkies binary may serve its built-in `index.html` rather than `/usr/share/selkies/web/index.html`; always inject critical WebView CSS/JS via `WKUserScript` in `EmbeddedDesktopWebView.swift` in addition to `dpr-snippet.html`.
2. **XFCE + Plank rendering without Xvfb black-box artifacts**: Keep `xfwm4 /general/use_compositing = false` (and disable `picom`) in headless Xvfb containers; otherwise software compositing can cause black boxes or flickering behind Plank/menus.
3. **macOS China locale flag glyph**: The Taiwan flag emoji renders as a boxed cross in macOS SwiftUI Text when system region is China mainland — never render that flag emoji or a `TW` flag badge; always render plain text `中国台湾`.
