# ClaudeSafe 安全架构与加固说明

本文档说明 ClaudeSafe 相比参考项目 `jidouqie/goldcage` 所做的系统级安全升级，以及剩余的信任边界。

---

## 1. 六大安全等级提升

### 1.1 双重网络硬熔断（iptables Kill-Switch + sing-box TUN）
- **原版风险**：仅依赖 `sing-box` 的 `strict_route` 与无 `direct` 出口；一旦 `sing-box` 进程异常退出或重载，底层网卡路由可能出现瞬间裸奔；同时 `route_exclude_address` 放行了整个宿主机网段，容器可扫描 Mac 上监听的所有本地服务。
- **ClaudeSafe 加固**：
  - `net` 容器启动脚本 [net/entrypoint.sh](net/entrypoint.sh) 在拉起 `sing-box` **之前**，即设置 `iptables -P OUTPUT DROP` 与 `iptables -P FORWARD DROP`，且 `INPUT` 侧 3000 端口严格限定 `-i eth0`（彻底阻断 `tun0` 远端入站访问 3000 的可能）。
  - 仅白名单放行：`lo`、`tun0`、`ESTABLISHED,RELATED`，以及精确到 `PROXY_IP/32` + `PROXY_PORT` 的唯一上游代理。
  - **关于 `sing-box.json.example` 中 `route_exclude_address` 的说明**：配置中保留 `10.0.0.0/8`、`172.16.0.0/12`、`192.168.0.0/16` 与 `198.18.0.0/15`（OrbStack 网桥）仅用于避免宿主机至容器 `127.0.0.1:3000` 的 Selkies 回包被 `tun0` 劫持；容器主动向宿主机或局域网发起的任何探测流量均由内核 `iptables -P OUTPUT DROP` 直接在网卡层拦截。
  - `ENABLE_HOSTRUN=false`（默认）时，连宿主机 SSH 22 端口也被完全封死，实现真正的**宿主机横向隔离**。

### 1.2 内核级 IPv6 彻底封禁
- **原版风险**：仅在 `sing-box` DNS 策略中设置 `ipv4_only`，未在 Linux 内核层面关闭 IPv6 协议栈。
- **ClaudeSafe 加固**：
  - 在 [compose.yaml](compose.yaml) 的 `net` 容器中直接注入内核 `sysctls`：`net.ipv6.conf.all.disable_ipv6=1`、`default=1`、`lo=1`；
  - 同时在 [net/entrypoint.sh](net/entrypoint.sh) 中对 `ip6tables` 执行全表 `DROP`。

### 1.3 网页桌面访问防劫持（Basic Auth + Origin 锁定 + 禁命令通道）
- **原版风险**：`SELKIES_ENABLE_BASIC_AUTH=false`、`SELKIES_ALLOWED_ORIGINS=*`、`SELKIES_COMMAND_ENABLED=true`。宿主机上的任意恶意进程或绕过本地网络保护的网页都可能通过 WebSocket 直接操控容器桌面甚至执行命令。
- **ClaudeSafe 加固**：
  - 首次启动由 [mac/lib-common.sh](mac/lib-common.sh) 自动生成 16 位强随机密码 `WEB_PASSWORD`（权限 `600` 存入 `.env`），强制开启 `SELKIES_ENABLE_BASIC_AUTH=true`；
  - `SELKIES_ALLOWED_ORIGINS` 严格锁定为 `http://127.0.0.1:${DESKTOP_PORT},http://localhost:${DESKTOP_PORT}`；
  - 强制关闭 `SELKIES_COMMAND_ENABLED=false`。

### 1.4 最小权限容器（Capability Drop + 受限 sudo + PID 限制）
- **原版风险**：保留 Docker 默认 14 项能力（含 `NET_RAW` 等），且给 `abc` 用户开放免密 `sudo ALL`。
- **ClaudeSafe 加固**：
  - `desktop` 容器启用 `cap_drop: [ALL]`，仅按需回加 s6 初始化必须的 7 项最小能力，彻底剥离 `NET_ADMIN`、`NET_RAW`、`SYS_ADMIN`、`SYS_TIME`、`SYS_PTRACE`、`MKNOD`、`NET_BIND_SERVICE`。
  - 默认 `ALLOW_FULL_SUDO=false`，`/etc/sudoers.d/90-cage` 仅允许无密码执行 `cage-check`、`cage-update`、`cage-sync-geo`、`cage-launchers` 四个审计脚本。
  - 配置 `pids_limit: 512` 防止进程耗尽宿主机资源。

### 1.5 动态节点时区/语言对齐 + CN 出口安全护栏
- **新增机制**：[desktop/root/usr/local/bin/cage-sync-geo](desktop/root/usr/local/bin/cage-sync-geo) 通过 `tun0` 多源探测出口 IP 的真实国家与 IANA 时区，自动对齐：
  1. Linux 系统时区（`/etc/localtime`、`/etc/timezone`）与系统 Locale（`/etc/default/locale`、`/etc/environment`、`/etc/profile.d/99-locale.sh`、`s6` 环境变量）；
  2. Chrome / Chromium 托管策略（`ApplicationLocaleValue`、`ForcedLanguages`、`SpellcheckLanguage`、`SyncTypesListDisabled: ["preferences"]`、`WebRtcIPHandling: "disable_non_proxied_udp"`、`QuicAllowed: false`、`DnsOverHttpsMode: "off"`）；
  3. Chrome `Preferences`（清除可能由账号同步带入的 `zh-CN` 语言记录）；
  4. 桌面应用启动器 `--lang=` 参数。
- **CN / 高危出口双重红线拦截**：
  - `cage-sync-geo` 若探测到出口为 `CN`，立即拒绝同步并写入 `/run/cage-geo-alert`；
  - `ClaudeSafe.app` 在容器拉起后通过 `syncLiveContainerExitIP` 在真实 `net` 隧道内部二次实测真实出口 IP（解决中转/IPLC 节点入口 IP 与真实出口 IP 不一致的问题），一旦发现真实出口落入不受支持地区或发生泄露，立即自动执行容器硬熔断停止。

### 1.6 去指纹与零国内残留
- **零中文输入法软件包**：镜像构建阶段彻底移除 `fcitx5` 与 `fcitx5-chinese-addons`，仅编译安装轻量级 GTK3 `im-sync.so` 键码同步模块，不驻留任何输入法守护进程。
- **商用网卡 OUI MAC 随机化**：每套实例首次启动时随机生成带 Intel / Dell / Lenovo 合法 OUI 前缀的持久化 MAC 地址，替代 Docker 默认的 `02:42:ac:...` 容器特征。
- **国内镜像源扫描**：`cage-check` 主动扫描 `apt` / `npm` / `pip` / `git` 配置，确保无阿里/清华/腾讯等国内源痕迹。

### 1.7 运行期网络断连与 IP 跳动自动关容器守护（Kill-Switch Watchdog）
- **运行期主动熔断**：隔离桌面打开后，`EngineController` 自动启动按实例隔离的后台守护任务（每 15 秒通过 `net` 容器隧道执行 `--in-container --quick` 核验，桌面顶栏显示绿色「IP 守护中」标识）：
  - **网络断连自动关停**：首次探测无响应后 3 秒内立即复核，连续 2 次无法出网时立刻执行 `docker compose stop` 停止容器并自动关闭隔离桌面窗口；
  - **出口 IP / 地区跳动零容忍**：一旦检测到真实出口 IP 相对进入桌面时的基准 IP 发生任何变化，或落入高危不支持地区 / 出现 IPv6 或 DNS 泄露，首次发现即立刻停机并关闭桌面窗口，同时作废旧 IP 报告、在主界面弹出醒目红色熔断原因卡片。
- **未通过 IP 强制关停**：任何未通过 IP 质量检测的场景（检测失败、无法出网、高危不支持地区、地区不匹配、低分或泄露异常、切换至未认证的新节点），系统均强制停止关联容器并关闭已打开的桌面窗口，确保未通过 IP 验证时容器绝不保持运行。

---

## 2. 宿主机算力桥接（`hostrun`）安全边界

- 默认**完全关闭**（`ENABLE_HOSTRUN=false`，iptables 拦截宿主机 22 端口）。
- 开启时务必在 Mac `~/.ssh/authorized_keys` 中强制绑定 [mac/hostrun-gate.sh](mac/hostrun-gate.sh)：
  - 禁用交互式 Shell 与 SSH 端口转发（`restrict`）；
  - 拦截 `security`（钥匙串）、`sudo`/`su`、`dscl`、`launchctl`、`osascript`、`pbpaste` 及读取 `.ssh/`、`Keychains/`、`.env`、`sing-box.json` 的命令；
  - 全程审计日志写入 `~/claudesafe-hostrun.log`。
- `cage-hostrun-setup` 不会将真实 Mac 用户名或 Apple 硬件型号写入容器内 `CLAUDE.md`。

---

## 3. 已知边界与使用原则

1. **浏览器沙箱**：由于 Docker 默认 seccomp 限制了非特权 user namespace，容器内 Chrome 与 Claude Desktop 仍需 `--no-sandbox`；隔离边界由外层最小权限容器 + iptables 硬防火墙 + 无宿主机挂载提供。
2. **不要在隔离桌面外登录注册邮箱**：确保注册 Claude 所用邮箱仅在隔离容器内的 Chrome 中使用。
3. **本方案防的是环境特征与网络泄露**：账号自身的使用行为合规性（如异常高并发脚本调用）及上游独享 IP 的历史清白度，仍需使用者自行把控。
