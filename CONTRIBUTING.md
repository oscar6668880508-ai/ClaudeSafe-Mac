# 贡献与二次开发指南 (Contributing to ClaudeSafe)

欢迎 Fork、二次开发（二改）、定制主题或向 **ClaudeSafe** 提交 Pull Request！本项目采用 **MIT 开源协议**，你可以自由用于个人、团队部署或二次衍生开发。

---

## 快速本地开发与验证

1. **前置依赖**：macOS 14+（Apple Silicon / Intel）、Xcode Command Line Tools（`swiftc`）、Python 3、以及 [OrbStack](https://orbstack.dev) 或 Docker Desktop。
2. **运行 Python 核心引擎单元测试**：
   ```bash
   python3 -m unittest discover -s tests -v
   ```
3. **编译并本地签名 `ClaudeSafe.app`（要求 0 警告）**：
   ```bash
   ./macos-app/build-app.sh
   codesign --verify --deep --strict ClaudeSafe.app
   ```
   > 无需打开 Xcode 工程，`build-app.sh` 直接调用 `swiftc` 在数秒内完成编译、同步 `mac/ip-quality-audit.py` 至 `net/` 与 `desktop/`、打包内置容器引擎并完成 Ad-hoc 签名。

---

## 代码结构与二改切入点

| 需求 | 对应文件 |
|---|---|
| 新增/修改支持地区、默认时区与语言 | `macos-app/Sources/Models.swift` (`TargetRegion.supportedRegions`) + `desktop/root/usr/local/bin/cage-sync-geo` |
| 扩展代理协议或订阅格式解析 | `mac/parse-node.py` + `tests/test_engine_scripts.py` |
| 调整三阶段 IP 质量检测与评分规则 | `mac/ip-quality-audit.py`（唯一真源，执行 `build-app.sh` 自动同步至 `net/` 与 `desktop/`） |
| 修改主窗口 3 步配置流程与交互卡片 | `macos-app/Sources/Views.swift`、`LaunchpadSheetsAndCards.swift`、`SidebarComponents.swift` |
| 修改独立隔离桌面窗口、顶栏与拖放传文件 | `macos-app/Sources/DesktopWorkspaceComponents.swift`、`EmbeddedDesktopWebView.swift` |
| 修改容器编排、隔离网络与防火墙策略 | `compose.yaml`、`net/entrypoint.sh`、`net/Dockerfile` |
| 定制 Linux 隔离桌面外观、字体与浏览器策略 | `desktop/Dockerfile`、`desktop/root/usr/local/bin/cage-theme`、`cage-sync-geo` |

---

## 提交安全红线（PR 必查）

- **严禁提交敏感文件**：`.env`、`net/sing-box.json`、`net/nodes.json`、`instances/`、`ClaudeSafe.app/` 或任何真实代理链接、服务器 IP、密码。
- **严禁挂载宿主机 `/Users/...` 目录**：文件传输必须走 `docker cp` + `chown 1000:1000` 到容器 `/config/Desktop/MacDrop/`。
- **保持 0 警告编译与 CI 全绿**：提交前请确保 `python3 -m unittest discover -s tests -v` 与 `./macos-app/build-app.sh` 均零报错零警告通过。
