# Changelog

本文件遵循 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/) 格式。

## [1.1.0] - 2026-12-28

### Added

- **运行期网络断连与出口 IP 跳动硬熔断守护（Kill-Switch Watchdog）**：隔离桌面使用期间每 15 秒实时核验隧道连通性与真实出口 IP，桌面顶栏新增绿色「IP 守护中」状态指示。
- **异常自动关容器与主窗口熔断告警**：网络连续断连、出口 IP/国家突然跳动或出现高危地区/IPv6/DNS 泄露时，自动停止容器、关闭隔离桌面窗口、作废旧 IP 报告，并在主窗口显示醒目红色熔断原因卡片。
- **未通过 IP 检测强制关停容器**：节点测 IP 失败、高危拦截、地区不匹配、低分风险或切换至未认证节点时，强制关闭容器并确保空闲零残留。

## [1.0.0] - 2026-12-27

### Added

- 首次开源发布 ClaudeSafe for macOS：原生 SwiftUI 双容器隔离桌面。
- 傻瓜式引导安装容器环境，并自动检测、筛选适合的网络配置。
- 真实 `sing-box` 隧道内的三阶段 IP 质量检测。
- 自建独享 VPS 接入说明：在 VPS 上部署代理服务端后，将节点链接导入应用。
- 仓库文档规范化：界面预览截图、Issue 模板、Pull Request 模板与本变更记录。

[1.0.0]: https://github.com/oscar6668880508-ai/ClaudeSafe-Mac/releases/tag/v1.0.0
