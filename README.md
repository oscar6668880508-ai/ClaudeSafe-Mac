<div align="center">

# ClaudeSafe

**macOS 原生双容器隔离桌面 · 开源可二改**

[![License: MIT](https://img.shields.io/badge/License-MIT-orange.svg)](LICENSE)
[![Platform: macOS 14+](https://img.shields.io/badge/macOS-14%2B%20SwiftUI-0071e3.svg)](#快速开始与源码构建)
[![Engine: OrbStack / Docker](https://img.shields.io/badge/Container-OrbStack%20%7C%20Docker-2496ed.svg)](#环境要求)

</div>

![ClaudeSafe for macOS 功能总览](docs/screenshots/overview-banner.png)

## 目录

- [界面预览（实机截图）](#界面预览实机截图)
- [为什么需要 ClaudeSafe？](#为什么需要-claudesafe)
- [核心特性](#核心特性)
- [环境要求](#环境要求)
- [快速开始与源码构建](#快速开始与源码构建)
- [网络配置筛选与自建独享 VPS 接入](#网络配置筛选与自建独享-vps-接入)
- [目录结构](#目录结构)
- [二次开发与测试验证](#二次开发与测试验证)
- [免责声明](#免责声明)
- [开源协议](#开源协议)

## 界面预览（实机截图）

以下为 `ClaudeSafe.app` 实机界面。截图中的出口 IP 与节点信息已替换为示例值。

| 三步引导与节点配置 | 三阶段 IP 质量检测 |
| --- | --- |
| ![三步引导与节点配置](docs/screenshots/launchpad.png) | ![三阶段 IP 质量检测报告](docs/screenshots/ip-audit.png) |

![隔离桌面窗口](docs/screenshots/isolated-desktop.png)

> **一款专为 macOS 打造的原生 SwiftUI 隔离桌面应用（`ClaudeSafe.app`）**：**全程傻瓜式引导，自动协助安装容器环境并帮你检测筛选适合的网络配置，无需懂 Docker 或命令行**。底层采用「网络网关容器 + 无网卡桌面容器」双容器物理隔离架构，内置 `sing-box` 透明代理与 `iptables` 硬熔断防火墙，支持**真实隧道三阶段 IP 质量评分、自动对齐节点时区与语言、多账号独立桌面防关联、零密码弹窗内嵌 60fps Retina 桌面**以及 **Mac 拖放无痕传文件**。

本项目受 [jidouqie/goldcage](https://github.com/jidouqie/goldcage) 启发，面向 macOS 进行深度安全加固与原生应用重构，采用 **MIT 协议完全开源，欢迎自由使用、Fork 与二次开发（二改）**。

---

## 为什么需要 ClaudeSafe？

在主力 Mac 上直接使用对环境敏感的海外 AI 服务（如 Claude Desktop / Claude Code / 网页端）时，极易因为宿主机分流规则波动、国内运营商 IPv6 泄露、DNS 回落、系统时区/语言错位或本机中文输入法/软件特征触发风控。

ClaudeSafe 通过**纯本地轻量双容器隔离**彻底切断宿主机环境污染，同时保留 Mac 主力机的流畅体验与原生中文输入法打字能力：

```mermaid
flowchart LR
    subgraph Mac["macOS 宿主机（日常分流/直连 100% 零干扰）"]
        App["ClaudeSafe.app (原生 SwiftUI + WKWebView)"]
        Drop["MacDrop 拖放/导出 (docker cp，零 /Users 路径挂载)"]
    end

    subgraph Net["net 容器（唯一网络出口 · 硬熔断）"]
        SB["sing-box TUN (tun0)"]
        FW["iptables OUTPUT DROP + 内核禁 IPv6"]
    end

    subgraph Desk["desktop 容器（无网卡 · 最小权限）"]
        XFCE["Debian Trixie + WhiteSur 浅色 XFCE"]
        Apps["Claude Desktop · Claude Code · Chromium"]
        Geo["cage-sync-geo 自动对齐节点时区/语言"]
    end

    App -- "127.0.0.1:3000 (Basic Auth 自动鉴权)" --> Net
    Drop -. "docker cp -> /config/Desktop/MacDrop" .-> Desk
    Desk -- "network_mode: service:net" --> Net
    Net -- "唯一放行上游节点 IP:端口" --> VPS["您的海外独享节点"]
```

---

## 核心特性

### 1. 容器级硬熔断网络隔离（Mac 分流零干扰）
- **双容器网络分离**：`desktop` 桌面容器共享 `net` 网络命名空间，自身剥离 `NET_ADMIN / NET_RAW / SYS_ADMIN` 能力，无法修改路由或绕过代理。
- **`iptables` 白名单硬熔断**：`net` 容器启动时默认 `OUTPUT DROP`，仅放行 `tun0`、`lo` 与您配置的唯一上游节点 `IP:端口`；上游断线瞬间容器立刻物理断网，绝不回落宿主机国内网络。
- **内核级彻底禁用 IPv6**：通过 `sysctl` 与 `ip6tables` 全拦截，杜绝运营商 IPv6 前缀泄露。
- **运行期断连与 IP 跳动硬熔断守护**：隔离桌面运行期间每 15 秒实时探测隧道连通性与真实出口 IP；一旦检测到**网络断连（连续 2 次复核不通）**、**出口 IP 突然跳动**或**高危地区/IPv6/DNS 泄露**，立刻自动停止容器并关闭隔离桌面窗口，同时作废旧报告并在主界面弹出醒目熔断原因。
- **未通过 IP 强制关停 & 空闲自动断联**：任何未通过 IP 质量检测的场景（检测失败、高危地区、地区不匹配、低分泄露、切换至未认证节点）均自动关闭容器；未打开隔离桌面且未在测 IP 时自动停掉空闲容器，退出 App（`⌘Q`）同步停机清理，杜绝后台孤儿容器。

### 2. 真实隔离隧道三阶段 IP 质量检测与地区核对
- **绝不裸测宿主机**：点击「测 IP」时自动拉起轻量 `net` 容器，在真实 `sing-box` 隧道内部执行全量三阶段检测，测完若未进桌面立即自动断联；支持中转/IPLC 节点真实落地出口核验。
- **三阶段结构化报告**：
  - **第一阶段（基础属性）**：`ipinfo.io` / `bgp.he.net` / `ping0.cc` 核验归属地、ASN、宣告网段、rDNS 与原生家宽/机房属性。
  - **第二阶段（风险评估）**：`Scamalytics` / `IPQualityScore` / `AbuseIPDB` 排查欺诈分、代理/VPN 标记与历史滥用记录。
  - **第三阶段（环境防泄露）**：`BrowserLeaks` 实测 IPv4 一致性、IPv6 与 DNS 零泄露 + `Cloudflare` 延迟与带宽实测（**高延迟/高抖动仅作参考，不扣分**）。
- **快速复检机制**：同一已通过检测的节点后续默认走 `--quick` 极速复检（约 1～2 秒），一旦发现出口漂移或泄露自动回退完整三阶段检测。
- **单桌面归属地锁定**：首次进入隔离桌面后自动锁定归属地区，防止误切跨国节点触发异地风控；如需切换国家，可一键新建独立多开实例。

### 3. 全自动节点时区、语言与浏览器指纹对齐
- 每次启动或切换节点时，`cage-sync-geo` 自动探测出口 IP 所在国家与 IANA 时区，联动同步系统 `/etc/localtime`、`Locale`、浏览器托管策略（强制禁用 WebRTC 非代理 UDP、QUIC、Privacy Sandbox 与敏感硬件 API）。
- 镜像内置 265+ 完整标准桌面字体族与多语言 `Noto CJK`，彻底移除大陆特征字体与冗余输入法进程，同时保留 Mac 原生中文输入法流畅打字体验。
- 支持一键**高危地区硬拦截**（`CN / HK / MO / RU / BY / IR / KP / SY / CU`）。

### 4. 原生 macOS 体验 & 多账号物理隔离
- **傻瓜式引导装容器 + 筛选网络配置**：打开软件即可跟随内置向导自动检测并协助安装容器引擎与镜像，完全不用手动敲 Docker 命令；选目标地区并导入节点（支持 `vless / vmess / trojan / ss / hysteria2 / tuic / socks5` 单条链接、多行文本、Base64 订阅、订阅 URL、Clash YAML 含 `ws/grpc/h2` 传输层、本地配置文件与手动补全）后，软件会自动在隔离隧道里帮你筛选和核对适合的网络配置，一键进入独立隔离桌面窗口。
- **多开账号彻底隔离**：每个多开实例拥有独立的随机商用主机名、随机 OUI MAC 地址、独立持久化数据卷与 4 个独立命名工作卷（`${DATA_VOLUME}_skills / _desktop / _downloads / _code`），支持侧栏右键一键**「重置桌面环境」**或**「删除隔离桌面」**。
- **零路径泄露文件传输（MacDrop）**：直接把 Mac 文件拖入隔离桌面窗口，或点击顶栏「传入文件 / 导出文件」，底层全部走 `docker cp` 与独立实例导出子目录，**绝不 bind-mount 宿主机 `/Users/...` 目录**。

---

## 环境要求

- **操作系统**：macOS 14.0+（Apple Silicon `arm64` 优先，亦支持 Intel Mac）
- **容器引擎**：强烈推荐 [OrbStack](https://orbstack.dev)（启动仅需 2 秒、内存占用低），亦兼容 Docker Desktop / Colima
- **源码编译依赖**：macOS Xcode Command Line Tools（`xcode-select --install`）与系统自带 Python 3

---

## 快速开始与源码构建

```bash
# 1. 克隆仓库
git clone https://github.com/oscar6668880508-ai/ClaudeSafe-Mac.git
cd ClaudeSafe-Mac

# 2. 一键编译并本地签名生成 ClaudeSafe.app（无需打开 Xcode，0 警告编译）
./macos-app/build-app.sh

# 3. 启动应用（也可直接将 ClaudeSafe.app 拖入 /Applications 独立运行）
open ClaudeSafe.app
```

> **提示**：首次进入隔离桌面时会自动拉取并并行构建 `claudesafe-net:latest` 与 `claudesafe-desktop:latest` 双容器镜像（约 2～5 分钟，界面提供 5 阶段可视化进度条与实时日志），构建完成后后续每次启动仅需数秒。

### 命令行快捷脚本（可选）
除原生 GUI App 外，`mac/` 目录下仍提供完整的命令行运维脚本：
- `mac/start.command` / `mac/stop.command`：启停隔离容器
- `mac/check.command`：运行容器内环境自检
- `mac/sync-geo.command`：手动重对齐节点时区与语言
- `mac/new-instance.command`：命令行创建多开实例

---

## 网络配置筛选与自建独享 VPS 接入

- **自动帮你找适合的网络配置**：如果你手头有多条节点或订阅，直接导入即可，软件会在真实 `sing-box` 隔离隧道内自动完成归属地、风险分与防泄露核验，帮你挑出干净可用的配置，无需自己盲猜或在宿主机裸测。
- **自建独享海外 VPS 怎么接入**：
  1. 裸 VPS 本身不能直接把公网 IP 填进 ClaudeSafe，请先在你的海外独享 VPS 上部署任意常见代理服务端（如 `VLESS + Reality`、`Trojan`、`Shadowsocks`、`Hysteria2` 或 `SOCKS5`）并导出标准节点链接。
  2. 将节点链接直接粘贴导入 `ClaudeSafe`，内置 `sing-box` 会自动接管连接，**无需在宿主机额外安装或开启第三方代理客户端转发**。
- **关于独享机房 IP 评分的说明**：自建独享 VPS 在第一阶段检测中通常会识别为「机房 / Hosting」而非「原生家宽」，总分略低于真住宅 IP 属于正常现象。只要确认该 IP 为**本人独享、第二阶段风险分低且无历史滥用、第三阶段 IPv6/DNS 零泄露、出口地区位于目标服务支持列表内**，即可放心使用。

---

## 目录结构

```text
.
├── macos-app/
│   ├── build-app.sh                             # 一键编译、同步单一真源脚本、打包内置引擎与签名
│   ├── make-icon.swift                          # macOS HIG Squircle 应用图标生成器
│   └── Sources/                                 # 模块化原生 SwiftUI + AppKit 源码（15 个文件）
│       ├── ClaudeSafeApp.swift                  # App 入口、主窗口单例、独立桌面窗口、退出断联钩子
│       ├── Models.swift                         # 数据模型、地区映射、IP 质量报告与风控门禁规则
│       ├── EngineController.swift               # 核心状态存储、工作区解析、OrbStack/Docker 探测
│       ├── EngineController+NodesAndAudit.swift # 节点导入/测速、真实容器隧道三阶段 IP 检测与快速复检
│       ├── EngineController+LifecycleAndFiles.swift # 容器编排、Fail-Closed 核验、重置/删除与 MacDrop 传输
│       ├── LocalFileLoader.swift                # 后台安全 .env / nodes.json 读写队列
│       ├── EmbeddedDesktopWebView.swift         # WKWebView 零弹窗 Basic Auth 与动态自适应视口缩放
│       ├── Views.swift                          # 主配置页 3 步引导界面与底部进入控制栏
│       ├── DesktopWorkspaceComponents.swift     # 独立隔离桌面窗口、顶栏、拖放区与首次测试规范门禁
│       ├── LaunchpadSheetsAndCards.swift        # 完整 IP 报告、高级设置、跨区免责警告与新建实例弹窗
│       ├── SidebarComponents.swift              # 侧栏多实例列表、右键重置/删除与引擎状态入口
│       ├── ComplianceGateView.swift             # 首次启动免责声明与四条防封铁律确认弹窗
│       ├── GuideAndSupportViews.swift           # 订阅 6 步清单、Docker 引擎页、实时控制台与 Toast
│       ├── DeveloperTestView.swift              # 开发者测试与诊断中心（⇧⌘D）
│       └── DesignTokens.swift                   # 浅色瓷白视觉令牌与通用组件
├── net/                                         # 独立网络网关镜像（sing-box v1.14.11 + iptables 硬熔断）
├── desktop/                                     # 隔离桌面镜像（Debian Trixie + XFCE + WhiteSur + Selkies）
├── mac/                                         # Python 节点解析引擎 (parse-node.py) 与三阶段 IP 审计脚本
├── tests/                                       # Python 单元测试套件 (test_engine_scripts.py)
├── docs/screenshots/                            # 功能总览图与实机界面截图
├── CHANGELOG.md                                 # 版本变更记录
├── compose.yaml / compose.dmi.yaml              # 双容器安全编排与可选 DMI 硬件信息伪装覆盖
├── SECURITY.md                                  # 安全边界、威胁模型与防泄露说明
└── CONTRIBUTING.md                              # 二次开发、定制与 PR 贡献指南
```

---

## 二次开发与测试验证

项目源码高度模块化、零第三方 Swift 包依赖、无需 Xcode 工程配置，非常适合自由二改：

```bash
# 运行 Python 核心解析与评分单元测试
python3 -m unittest discover -s tests -v

# 验证脚本同步、构建与严格签名
./macos-app/build-app.sh && codesign --verify --deep --strict ClaudeSafe.app
```

更多二改切入点（新增地区、扩展协议、定制桌面主题/软件预装、修改评分模型等）请参见 [CONTRIBUTING.md](CONTRIBUTING.md) 与 [SECURITY.md](SECURITY.md)。

---

## 免责声明

- 本项目仅作为本地容器化隔离桌面与网络环境自检开源工具，**不提供**任何代理节点、海外服务器、账号代购、代充或 KYC 服务。
- 三阶段 IP 质量检测结果与评分仅供参考，请确认所用 IP 为您本人独享且无历史封号记录；因违反第三方服务条款或环境/支付异常引发的任何账号或资金风险，均由使用者自行承担。
- 请严格遵守您所在地及目标服务商的相关法律法规与使用条款。

---

## 开源协议

本项目基于 **[MIT License](LICENSE)** 开源，允许自由使用、复制、修改（二改）、合并、发布、分发与商用。
