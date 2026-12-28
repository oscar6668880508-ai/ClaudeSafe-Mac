import AppKit
import Foundation
import SwiftUI

extension EngineController {
    // MARK: - Compose Args & Container Inspection Helpers

    func composeBaseArgs(for inst: CageInstance, includeDMI: Bool = false) -> [String] {
        var args = [
            "docker", "compose",
            "-p", inst.composeProjectName,
            "--env-file", envURL(for: inst.name).path,
            "-f", workspaceURL.appendingPathComponent("compose.yaml").path
        ]
        if includeDMI, cachedUseDMIOverride == true {
            let dmiURL = workspaceURL.appendingPathComponent("compose.dmi.yaml")
            if FileManager.default.fileExists(atPath: dmiURL.path) {
                args.append(contentsOf: ["-f", dmiURL.path])
            }
        }
        return args
    }

    func detectDMIOverrideIfNeeded() async -> Bool {
        if let cached = cachedUseDMIOverride { return cached }
        guard dockerInfo.isRunning else { return false }
        let res = await runQuickCommand(["docker", "run", "--rm", "--entrypoint", "test", "claudesafe-net:latest", "-d", "/sys/devices/virtual/dmi/id"], timeout: 8)
        let supported = (res.exitCode == 0)
        cachedUseDMIOverride = supported
        return supported
    }

    func hasRunningProjectContainers(projectName: String) async -> Bool {
        let res = await runQuickCommand(["docker", "ps", "-q", "--filter", "label=com.docker.compose.project=\(projectName)"], timeout: 6)
        return res.exitCode == 0 && !res.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func isSpecificContainerRunning(_ containerName: String) async -> Bool {
        let res = await runQuickCommand(["docker", "inspect", "-f", "{{.State.Running}}", containerName], timeout: 5)
        return res.exitCode == 0 && res.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }

    /// 当隔离桌面正在使用中用户切换了节点时，立即热重建 net 容器与 iptables 白名单，并在桌面内重对齐时区
    func recreateNetForActiveDesktop(_ inst: CageInstance) async {
        guard dockerInfo.isRunning else { return }
        isBusy = true
        busyTitle = "正在切换隔离网关至新节点并刷新防火墙白名单..."
        defer { isBusy = false }

        let useDMI = await detectDMIOverrideIfNeeded()
        let upRes = await runQuickCommand(composeBaseArgs(for: inst, includeDMI: useDMI) + ["up", "-d", "--force-recreate", "net"], timeout: 25)
        if upRes.exitCode == 0 {
            appliedNetFingerprintByInstance[inst.name] = inst.currentNodeFingerprint
            _ = await runQuickCommand(composeBaseArgs(for: inst, includeDMI: useDMI) + ["exec", "-T", "-u", "root", "desktop", "/usr/local/bin/cage-sync-geo", "--restart-apps"], timeout: 15)
            await reloadInstances()
            reloadDesktopWebView(for: inst.name)
            showToast("已切换隔离桌面底层节点并重新对齐时区，建议重新检测 IP 核对出口", style: .success)
        } else {
            showToast("切换运行中容器节点失败，请查看控制台日志", style: .error)
        }
    }

    // MARK: - Effortless 1-Click Verified Desktop Entry

    func requestEnterFromMenu(_ inst: CageInstance) async {
        if inst.ipReport == nil && !developerMode {
            showToast("请先完成第 3 步 IP 测试，看到结果后再进入隔离桌面", style: .warning)
            return
        }
        await verifyAndEnterDesktop(inst)
    }

    func verifyAndEnterDesktop(_ inst: CageInstance, forceOverrideMismatch: Bool = false, forceOverrideLowScore: Bool = false) async {
        let instanceName = inst.name
        guard !verifyingInstanceNames.contains(instanceName) else {
            showToast("正在核对并进入隔离桌面，请稍候…", style: .warning)
            return
        }
        verifyingInstanceNames.insert(instanceName)
        defer {
            verifyingInstanceNames.remove(instanceName)
            if instances.first(where: { $0.name == instanceName })?.workspaceMode != .embeddedDesktop {
                Task { @MainActor in
                    await self.ensureDisconnectedIfIdle(for: instanceName, silent: true)
                }
            }
        }

        guard var currentInst = instances.first(where: { $0.name == instanceName }) else { return }

        if developerMode {
            await refreshDockerStatus()
            if !dockerInfo.isRunning || !currentInst.isRunning {
                enterSandboxDesktopPreview(for: instanceName)
                return
            }
        }

        if !currentInst.nodeSummary.isConfigured {
            showToast("请您先在第 2 步粘贴并选中您的海外独享直连节点", style: .warning)
            return
        }

        let report: IPQualityReport?
        if let cached = currentInst.ipReport,
           cached.ok,
           cached.exitMeasured,
           currentInst.ipReportNodeFingerprint == currentInst.currentNodeFingerprint,
           cached.expected_country.uppercased() == currentInst.targetCountry.uppercased(),
           let auditedAt = currentInst.ipReportAuditedAt,
           Date().timeIntervalSince(auditedAt) < 600 {
            report = cached
        } else {
            report = await runThreeStageIPAudit(for: currentInst)
        }

        // 重新获取 await 之后的最新实例快照，杜绝跨长耗时 await 使用陈旧值类型副本
        guard let refreshedInst = instances.first(where: { $0.name == instanceName }) else { return }
        currentInst = refreshedInst

        if report == nil && !developerMode {
            return
        }

        if let rep = currentInst.ipReport ?? report, !developerMode {
            if rep.isHardBlocked {
                showToast("已拦截：当前 IP 位于高危不支持地区 (\(rep.displayActualRegionName)) 或无法出网，禁止进入桌面！", style: .error)
                return
            }
            if !rep.region_matched && !forceOverrideMismatch {
                showToast("地区核对不一致：您选择了 \(currentInst.targetRegionInfo.name)，但节点实测位于 \(rep.displayActualRegionName)，请先核对报告。", style: .warning)
                return
            }
            if (rep.score < 70 || rep.hasCriticalLeak) && !forceOverrideLowScore && !forceOverrideMismatch {
                showToast("安全提示：当前节点评分仅 \(rep.score) 分或存在泄露风险，请在界面确认风险警告或更换纯净独享节点", style: .warning)
                return
            }
        }

        await refreshDockerStatus()
        if !dockerInfo.isInstalled {
            selection = .dockerEngine
            showToast("未检测到 OrbStack / Docker，请先安装或扫描定位本地容器引擎", style: .warning)
            return
        }
        if !dockerInfo.isRunning {
            await startDockerRuntime()
            guard dockerInfo.isRunning else { return }
        }

        let proj = currentInst.composeProjectName
        let netRunning = await isSpecificContainerRunning("\(proj)-net-1")
        let desktopRunning = await isSpecificContainerRunning("\(proj)-desktop-1")
        let desktopHTTPReady = desktopRunning ? await checkDesktopHTTP(port: currentInst.port, projectName: proj) : false
        let fingerprintMatches = (appliedNetFingerprintByInstance[instanceName] == currentInst.currentNodeFingerprint)

        if !netRunning || !desktopRunning || !desktopHTTPReady || !fingerprintMatches {
            isBusy = true
            buildingInstanceName = instanceName
            buildStage = BuildStageInfo(
                isActive: true,
                progress: 0.05,
                stageIndex: 0,
                stageTitle: "准备构建隔离环境...",
                latestLogLine: "检查本地镜像缓存...",
                startedAt: Date()
            )

            let netInspect = await runQuickCommand(["docker", "image", "inspect", "claudesafe-net:latest"], timeout: 8)
            let deskInspect = await runQuickCommand(["docker", "image", "inspect", "claudesafe-desktop:latest"], timeout: 8)
            if netInspect.exitCode != 0 || deskInspect.exitCode != 0 {
                if let localPort = await autoDetectLocalMacProxyPort() {
                    await updateEnvValues(for: instanceName, updates: ["PROXY_URL": "http://host.docker.internal:\(localPort)"])
                    buildStage.latestLogLine = "已自动借用本机代理端口 :\(localPort) 加速镜像构建..."
                }
                busyTitle = "正在并行构建隔离桌面镜像..."
                buildStage.stageTitle = "首次并行构建安全网关与隔离桌面镜像（已开启 BuildKit 加速）"
                buildStage.progress = 0.08
                let bCode = await runStreamingCommand(composeBaseArgs(for: currentInst) + ["build", "--parallel"])
                if bCode != 0 {
                    isBusy = false
                    buildingInstanceName = nil
                    buildStage.isActive = false
                    showConsole = true
                    showToast("镜像构建中断或失败，请查看底部控制台日志", style: .error)
                    return
                }
            }

            let useDMI = await detectDMIOverrideIfNeeded()
            // 重新读取最新实例参数（防止构建耗时期间端口/配置更新）
            currentInst = instances.first(where: { $0.name == instanceName }) ?? currentInst

            buildStage.stageIndex = 3
            buildStage.progress = max(buildStage.progress, 0.78)
            buildStage.stageTitle = "正在拉起双容器硬熔断网关与桌面..."
            _ = await runQuickCommand(["docker", "volume", "create", currentInst.dataVolume], timeout: 10)
            let uCode = await runStreamingCommand(composeBaseArgs(for: currentInst, includeDMI: useDMI) + ["up", "-d", "--force-recreate"])
            if uCode != 0 {
                isBusy = false
                buildingInstanceName = nil
                buildStage.isActive = false
                showConsole = true
                showToast("容器启动失败，请查看控制台", style: .error)
                return
            }
            appliedNetFingerprintByInstance[instanceName] = currentInst.currentNodeFingerprint

            buildStage.stageIndex = 4
            buildStage.progress = 0.88
            buildStage.stageTitle = "正在对齐节点时区与语言，等待隔离桌面就绪..."
            var portReady = false
            for step in 0..<60 {
                if await checkDesktopHTTP(port: currentInst.port, projectName: proj) {
                    buildStage.progress = 0.98
                    portReady = true
                    break
                }
                buildStage.progress = min(0.96, 0.88 + Double(step) * 0.004)
                buildStage.latestLogLine = "等待桌面流媒体端口 127.0.0.1:\(currentInst.port) 就绪..."
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }

            buildStage.progress = 1.0
            buildStage.stageTitle = portReady ? "构建完成，即将进入隔离桌面！" : "容器已启动，正在连接隔离桌面画面..."
            try? await Task.sleep(nanoseconds: 350_000_000)
            buildStage.isActive = false
            buildingInstanceName = nil
            isBusy = false
        }

        await reloadInstances()

        // 容器在线后统一执行故障关闭（Fail-Closed）的真实隧道出口核验：不通、超时、高危地区或泄露一律阻断并停机！
        if !developerMode {
            let tunnelSafe = await syncLiveContainerExitIP(for: instanceName, forceOverrideMismatch: forceOverrideMismatch)
            guard tunnelSafe else { return }
        }

        if let idx = instances.firstIndex(where: { $0.name == instanceName }) {
            bumpMutationEpoch(for: instanceName)
            // 仅在真正首次成功进入隔离桌面时，才锁定该桌面的归属国家/地区
            if instances[idx].lockedCountry.isEmpty {
                let liveCC = instances[idx].ipReport?.actual_country ?? ""
                let lockCC = (!liveCC.isEmpty ? liveCC : instances[idx].targetCountry).uppercased()
                if !lockCC.isEmpty {
                    instances[idx].lockedCountry = lockCC
                    await updateEnvValues(for: instanceName, updates: ["LOCKED_COUNTRY": lockCC])
                }
            }
            runtimeKillSwitchAlertByInstance.removeValue(forKey: instanceName)
            instances[idx].isRunning = true
            instances[idx].isMockSandboxDesktop = false
            instances[idx].workspaceMode = .embeddedDesktop
            reloadDesktopWebView(for: instanceName)
            pendingDesktopWindowRequest = DesktopWindowRequest(instanceName: instanceName)

            // 启动运行期断连与 IP 跳动硬熔断守护：一旦断网或出口 IP 突然跳动，立即自动关停容器并关闭桌面窗口
            if !developerMode, let base = baselineExitByInstance[instanceName] {
                startRuntimeExitWatchdog(for: instanceName, baselineIP: base.ip, baselineCountry: base.country)
            }
        }
    }

    /// 故障关闭（Fail-Closed）真实隧道出口校验：任何超时、断网、高危地区或 IPv6/DNS 泄露均自动停机拦截
    func syncLiveContainerExitIP(for instanceName: String, forceOverrideMismatch: Bool) async -> Bool {
        guard dockerInfo.isRunning,
              let inst = instances.first(where: { $0.name == instanceName }) else {
            showToast("启动拦截：容器运行引擎未就绪，无法确认隔离隧道安全状态", style: .error)
            return false
        }
        let res = await runQuickCommand(
            composeBaseArgs(for: inst) + [
                "exec", "-T", "net", "python3", "/usr/local/bin/cage-ip-audit",
                "--in-container", "--quick"
            ],
            timeout: 14
        )
        guard res.exitCode == 0,
              let data = res.stdout.data(using: .utf8),
              let q = try? JSONDecoder().decode(QuickIPCheckResult.self, from: data),
              q.ok, !q.ip.isEmpty else {
            await stopInstance(inst, silent: true)
            showToast("启动拦截：容器隔离隧道无法连通海外网络或出口校验超时，已自动断开容器，请检查节点可用性", style: .error)
            return false
        }

        let actualCC = q.country.uppercased()
        let expectedCC = inst.targetCountry.uppercased()

        if IPQualityReport.blockedCountryCodes.contains(actualCC) || q.ipv6_leaked || q.dns_leak {
            await stopInstance(inst, silent: true)
            showToast("紧急熔断：容器隧道实测真实出口 (\(q.ip) · \(TargetRegion.displayName(for: actualCC))) 位于高危地区或存在泄露，已自动断开容器！", style: .error)
            return false
        }

        let matched = expectedCC.isEmpty || (actualCC == expectedCC)
        if let idx = instances.firstIndex(where: { $0.name == instanceName }),
           var rep = instances[idx].ipReport {
            bumpMutationEpoch(for: instanceName)
            rep.ip = q.ip
            if !actualCC.isEmpty { rep.actual_country = actualCC }
            if !q.city.isEmpty { rep.city = q.city }
            if !q.timezone.isEmpty { rep.timezone = q.timezone }
            rep.region_matched = matched
            rep.anomalies.removeAll { $0.hasPrefix("地区不匹配：") }
            if !matched {
                rep.anomalies.insert("地区不匹配：您选择的目标地区为「\(TargetRegion.displayName(for: expectedCC))」，但容器隧道实测真实出口归属地为「\(TargetRegion.displayName(for: actualCC))」(\(q.ip))！", at: 0)
            }
            instances[idx].ipReport = rep
            if matched {
                recordPassedAuditIfEligible(rep, for: instances[idx])
            }
        }

        if !matched && !forceOverrideMismatch {
            await stopInstance(inst, silent: true)
            showToast("地区核对不一致：节点真实出口位于 \(TargetRegion.displayName(for: actualCC)) (\(q.ip))，与所选目标地区 \(TargetRegion.displayName(for: expectedCC)) 不符，已自动断开容器！", style: .warning)
            return false
        }
        baselineExitByInstance[instanceName] = (ip: q.ip, country: actualCC)
        return true
    }

    // MARK: - Runtime Disconnect & Exit-IP Jump Kill-Switch Watchdog

    func startRuntimeExitWatchdog(for instanceName: String, baselineIP: String, baselineCountry: String) {
        stopRuntimeExitWatchdog(for: instanceName)
        baselineExitByInstance[instanceName] = (ip: baselineIP, country: baselineCountry)
        activeWatchdogInstances.insert(instanceName)
        appendConsole("[IP 守护] 已启动 \(instanceName) 运行期硬熔断监控（基准出口：\(baselineIP) · \(TargetRegion.displayName(for: baselineCountry))，每 15 秒核验连通性与 IP 稳定性）。\n")

        watchdogTasks[instanceName] = Task { [weak self] in
            guard let self else { return }
            defer {
                Task { @MainActor in
                    self.activeWatchdogInstances.remove(instanceName)
                }
            }

            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if Task.isCancelled { break }

                guard let inst = self.instances.first(where: { $0.name == instanceName }),
                      inst.workspaceMode == .embeddedDesktop,
                      !inst.isMockSandboxDesktop,
                      self.dockerInfo.isRunning else {
                    break
                }
                // 正在执行用户主动测 IP 时跳过该轮守护
                if self.auditingInstanceNames.contains(instanceName) || self.verifyingInstanceNames.contains(instanceName) {
                    continue
                }

                let firstProbe = await self.probeLiveContainerExitOnce(for: inst)
                if Task.isCancelled { break }

                // 情况 1：网络断连或超时 -> 3 秒后立即复核一次，连续 2 次不通则立刻熔断关停容器！
                if firstProbe == nil {
                    self.appendConsole("[IP 守护] 警告：\(instanceName) 首次隧道探测无响应，3 秒后进行断连复核…\n")
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    if Task.isCancelled { break }
                    guard let latestInst = self.instances.first(where: { $0.name == instanceName }),
                          latestInst.workspaceMode == .embeddedDesktop else { break }

                    let retryProbe = await self.probeLiveContainerExitOnce(for: latestInst)
                    if retryProbe == nil {
                        await self.triggerRuntimeKillSwitch(
                            for: instanceName,
                            reason: "安全熔断：检测到隔离容器网络已断连（连续 2 次复核无法出网），已立即自动关闭容器与隔离桌面窗口，防止异常重连泄露。"
                        )
                        break
                    }
                    if let q = retryProbe {
                        if await self.evaluateWatchdogProbe(q, for: instanceName, baselineIP: baselineIP, baselineCountry: baselineCountry) {
                            break
                        }
                    }
                    continue
                }

                // 情况 2：连通正常 -> 零容忍校验出口 IP 跳动、国家跳变、高危地区与 IPv6/DNS 泄露
                if let q = firstProbe {
                    if await self.evaluateWatchdogProbe(q, for: instanceName, baselineIP: baselineIP, baselineCountry: baselineCountry) {
                        break
                    }
                }
            }
        }
    }

    func stopRuntimeExitWatchdog(for instanceName: String) {
        watchdogTasks[instanceName]?.cancel()
        watchdogTasks.removeValue(forKey: instanceName)
        activeWatchdogInstances.remove(instanceName)
    }

    private func probeLiveContainerExitOnce(for inst: CageInstance) async -> QuickIPCheckResult? {
        let res = await runQuickCommand(
            composeBaseArgs(for: inst) + [
                "exec", "-T", "net", "python3", "/usr/local/bin/cage-ip-audit",
                "--in-container", "--quick"
            ],
            timeout: 10
        )
        guard res.exitCode == 0,
              let data = res.stdout.data(using: .utf8),
              let q = try? JSONDecoder().decode(QuickIPCheckResult.self, from: data),
              q.ok, !q.ip.isEmpty else {
            return nil
        }
        return q
    }

    /// 返回 true 表示已触发硬熔断并应结束守护循环
    private func evaluateWatchdogProbe(_ q: QuickIPCheckResult, for instanceName: String, baselineIP: String, baselineCountry: String) async -> Bool {
        let actualCC = q.country.uppercased()
        if IPQualityReport.blockedCountryCodes.contains(actualCC) || q.ipv6_leaked || q.dns_leak {
            await triggerRuntimeKillSwitch(
                for: instanceName,
                reason: "安全熔断：运行期间检测到出口落入高危不支持地区（\(TargetRegion.displayName(for: actualCC)) · \(q.ip)）或存在 IPv6/DNS 泄露，已立即自动关闭隔离容器与桌面窗口！"
            )
            return true
        }
        if q.ip != baselineIP || (!baselineCountry.isEmpty && actualCC != baselineCountry) {
            await triggerRuntimeKillSwitch(
                for: instanceName,
                reason: "安全熔断：运行期间检测到出口 IP 发生跳动（\(baselineIP) → \(q.ip) · \(TargetRegion.displayName(for: actualCC))），已立即自动关闭隔离容器与桌面窗口！请重新检测 IP 确认无误后再进入。"
            )
            return true
        }
        return false
    }

    private func triggerRuntimeKillSwitch(for instanceName: String, reason: String) async {
        stopRuntimeExitWatchdog(for: instanceName)
        baselineExitByInstance.removeValue(forKey: instanceName)
        appendConsole("[安全熔断] \(reason)\n")
        if let inst = instances.first(where: { $0.name == instanceName }) {
            await stopInstance(inst, silent: true)
        }
        invalidateIPReport(for: instanceName)
        runtimeKillSwitchAlertByInstance[instanceName] = reason
        showToast(reason, style: .error)
    }

    func updateBuildProgress(from chunk: String) {
        guard buildStage.isActive else { return }
        let lines = chunk.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let lastLine = lines.last else { return }
        buildStage.latestLogLine = lastLine

        let low = chunk.lowercased()
        if low.contains("net") && (low.contains("from") || low.contains("apk add")) {
            buildStage.stageIndex = max(buildStage.stageIndex, 0)
            buildStage.progress = max(buildStage.progress, 0.16)
            buildStage.stageTitle = "阶段 1/5 · 正在构建 sing-box 硬熔断网络网关..."
        } else if low.contains("imsync") || low.contains("libgtk-3-dev") {
            buildStage.stageIndex = max(buildStage.stageIndex, 1)
            buildStage.progress = max(buildStage.progress, 0.30)
            buildStage.stageTitle = "阶段 2/5 · 正在拉取桌面底座并编译 GTK 防丢字模块..."
        } else if low.contains("locale-gen") || low.contains("fonts-noto-cjk") {
            buildStage.stageIndex = max(buildStage.stageIndex, 1)
            buildStage.progress = max(buildStage.progress, 0.44)
            buildStage.stageTitle = "阶段 2/5 · 正在预生成多国 Locale 与桌面运行依赖..."
        } else if low.contains("claude-desktop") || low.contains("google-chrome") || low.contains("chromium") {
            buildStage.stageIndex = max(buildStage.stageIndex, 2)
            buildStage.progress = max(buildStage.progress, 0.58)
            buildStage.stageTitle = "阶段 3/5 · 正在安装官方 Claude Desktop 与 Google Chrome..."
        } else if low.contains("exporting to image") || low.contains("writing image") || low.contains("naming to") {
            buildStage.stageIndex = max(buildStage.stageIndex, 2)
            buildStage.progress = max(buildStage.progress, 0.72)
            buildStage.stageTitle = "阶段 3/5 · 正在封装隔离桌面镜像..."
        } else if low.contains("creating") || low.contains("starting") || low.contains("started") {
            buildStage.stageIndex = max(buildStage.stageIndex, 3)
            buildStage.progress = max(buildStage.progress, 0.84)
            buildStage.stageTitle = "阶段 4/5 · 正在启动双容器并激活 iptables 硬熔断..."
        } else if buildStage.progress < 0.70 {
            buildStage.progress = min(0.70, buildStage.progress + 0.008)
        }
    }

    func exitEmbeddedDesktopView(for instanceName: String) {
        stopRuntimeExitWatchdog(for: instanceName)
        showConsole = false
        var shouldDisconnect = false
        if let idx = instances.firstIndex(where: { $0.name == instanceName }) {
            bumpMutationEpoch(for: instanceName)
            shouldDisconnect = (instances[idx].workspaceMode == .embeddedDesktop || instances[idx].isRunning)
            instances[idx].workspaceMode = .launchpad
            instances[idx].isMockSandboxDesktop = false
        }
        if shouldDisconnect {
            Task { await ensureDisconnectedIfIdle(for: instanceName, silent: false) }
        }
    }

    /// 按实例维度核验并确保空闲容器彻底断联（带 await 前后双重 TOCTOU 校验，不会因另一实例正在测速而漏断，也不会误杀刚启动的桌面）
    func ensureDisconnectedIfIdle(for instanceName: String, silent: Bool = false) async {
        guard !auditingInstanceNames.contains(instanceName),
              !verifyingInstanceNames.contains(instanceName) else { return }
        guard let inst = instances.first(where: { $0.name == instanceName }),
              inst.workspaceMode != .embeddedDesktop else { return }

        guard dockerInfo.isRunning else {
            if let idx = instances.firstIndex(where: { $0.name == instanceName }) {
                instances[idx].isRunning = false
            }
            appliedNetFingerprintByInstance.removeValue(forKey: instanceName)
            return
        }

        let proj = inst.composeProjectName
        let hasRunning = await hasRunningProjectContainers(projectName: proj)

        // await 返回后二次校验 TOCTOU：确认等待期间该实例没有进入测速或桌面会话
        guard !auditingInstanceNames.contains(instanceName),
              !verifyingInstanceNames.contains(instanceName),
              let latest = instances.first(where: { $0.name == instanceName }),
              latest.workspaceMode != .embeddedDesktop else { return }

        if hasRunning {
            _ = await runQuickCommand(composeBaseArgs(for: latest) + ["stop"], timeout: 20)
            appliedNetFingerprintByInstance.removeValue(forKey: instanceName)
            appendConsole("[安全断联] 当前无正在进行的测试或桌面会话，已断开 \(latest.displayTitle) 容器网络并确认处于断联状态。\n")
            if !silent {
                showToast("已断开 \(latest.displayTitle) 容器网络，当前处于安全断联状态", style: .success)
            }
        }
        if let idx = instances.firstIndex(where: { $0.name == instanceName }) {
            instances[idx].isRunning = false
        }
    }

    /// 应用退出（⌘Q）时的同步兜底断联钩子，杜绝残留后台孤儿容器
    nonisolated func stopAllContainersOnTerminate() {
        let pathEnv = "/usr/local/bin:/opt/homebrew/bin:\(FileManager.default.homeDirectoryForCurrentUser.path)/.orbstack/bin:/Applications/Docker.app/Contents/Resources/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "IDS=$(docker ps -q --filter 'name=^claudesafe'); if [ -n \"$IDS\" ]; then docker stop -t 2 $IDS >/dev/null 2>&1; fi"]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = pathEnv
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

    // MARK: - Container Maintenance & Multi-Instance Lifecycle

    func startDockerRuntime() async {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "/Applications/OrbStack.app",
            "\(home)/Applications/OrbStack.app",
            "/Applications/Docker.app",
            "\(home)/Applications/Docker.app"
        ]
        guard let appPath = candidates.first(where: { fm.fileExists(atPath: $0) }) else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: appPath))
        let wasAlreadyBusy = isBusy
        if !wasAlreadyBusy { isBusy = true }
        busyTitle = "正在唤醒本地容器引擎..."
        for _ in 0..<40 {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await refreshDockerStatus()
            if dockerInfo.isRunning { break }
        }
        if !wasAlreadyBusy { isBusy = false }
        await reloadInstances()
    }

    func stopInstance(_ inst: CageInstance, silent: Bool = false) async {
        stopRuntimeExitWatchdog(for: inst.name)
        baselineExitByInstance.removeValue(forKey: inst.name)
        let wasBusy = isBusy
        if !wasBusy { isBusy = true }
        busyTitle = "正在停止 \(inst.displayTitle)..."
        _ = await runQuickCommand(composeBaseArgs(for: inst) + ["stop"], timeout: 25)
        appliedNetFingerprintByInstance.removeValue(forKey: inst.name)
        if !wasBusy { isBusy = false }

        if let idx = instances.firstIndex(where: { $0.name == inst.name }) {
            bumpMutationEpoch(for: inst.name)
            instances[idx].isRunning = false
            instances[idx].workspaceMode = .launchpad
            instances[idx].isMockSandboxDesktop = false
        }
        pendingCloseDesktopInstanceName = inst.name
        if !silent {
            showToast("已停止 \(inst.displayTitle) 并断开网络，数据卷已完整保留", style: .success)
        }
    }

    /// 重置当前实例隔离环境：销毁旧容器与全部关联数据卷、重生成全新随机主机名/MAC、解除归属地锁（用于 IP/环境污染后一键重建全新机器）
    func resetInstanceEnvironment(_ inst: CageInstance) async {
        guard !isBusy else { return }
        isBusy = true
        busyTitle = "正在彻底销毁并重置 \(inst.displayTitle) 环境..."
        defer { isBusy = false }

        pendingCloseDesktopInstanceName = inst.name
        appliedNetFingerprintByInstance.removeValue(forKey: inst.name)

        if dockerInfo.isRunning {
            _ = await runQuickCommand(composeBaseArgs(for: inst) + ["down", "--remove-orphans"], timeout: 25)
            let volBase = inst.dataVolume
            let vols = [volBase, "\(volBase)_skills", "\(volBase)_desktop", "\(volBase)_downloads", "\(volBase)_code"]
            _ = await runQuickCommand(["docker", "volume", "rm", "-f"] + vols, timeout: 15)
            _ = await runQuickCommand(["docker", "volume", "create", volBase], timeout: 10)
        }

        await updateEnvValues(for: inst.name, updates: [
            "LOCKED_COUNTRY": "",
            "BOX_HOSTNAME": "",
            "NET_MAC_ADDRESS": "",
            "WEB_PASSWORD": ""
        ])
        let ws = workspaceURL
        _ = await localFileOp("重新生成实例硬件身份") {
            LocalFileLoader.ensureIdentity(workspace: ws, name: inst.name)
        }
        if let idx = instances.firstIndex(where: { $0.name == inst.name }) {
            bumpMutationEpoch(for: inst.name)
            instances[idx].lockedCountry = ""
            instances[idx].isRunning = false
            instances[idx].workspaceMode = .launchpad
            instances[idx].isMockSandboxDesktop = false
            instances[idx].geoState = GeoState()
            instances[idx].ipReport = nil
            instances[idx].ipReportNodeFingerprint = ""
            instances[idx].ipReportAuditedAt = nil
        }
        await reloadInstances()
        showToast("已彻底重置 \(inst.displayTitle)：旧浏览器缓存与硬件指纹已清除，地区锁已解除", style: .success)
    }

    /// 删除多开实例（默认实例不可删除，仅支持重置）：彻底停止容器、清理专属数据卷并移除 instances/<name> 目录
    func deleteInstance(_ inst: CageInstance) async {
        guard inst.name != "default" else {
            showToast("默认隔离桌面不可删除；如需全新环境请使用「重置桌面环境」", style: .warning)
            return
        }
        guard !isBusy else { return }
        isBusy = true
        busyTitle = "正在删除隔离桌面 \(inst.name)..."
        defer { isBusy = false }

        pendingCloseDesktopInstanceName = inst.name
        appliedNetFingerprintByInstance.removeValue(forKey: inst.name)

        if dockerInfo.isRunning {
            _ = await runQuickCommand(composeBaseArgs(for: inst) + ["down", "--remove-orphans"], timeout: 25)
            let volBase = inst.dataVolume
            let vols = [volBase, "\(volBase)_skills", "\(volBase)_desktop", "\(volBase)_downloads", "\(volBase)_code"]
            _ = await runQuickCommand(["docker", "volume", "rm", "-f"] + vols, timeout: 15)
        }

        let dir = workspaceURL.appendingPathComponent("instances/\(inst.name)", isDirectory: true)
        _ = await localFileOp("删除实例目录") { () -> Bool in
            try? FileManager.default.removeItem(at: dir)
            return true
        }

        instances.removeAll { $0.name == inst.name }
        if case .instance(let cur) = selection, cur == inst.name {
            selection = .instance("default")
        }
        showToast("已删除隔离桌面「\(inst.name)」及其专属数据卷", style: .success)
    }

    func syncNodeGeo(_ inst: CageInstance) async {
        guard !isBusy else {
            showToast("当前有其他任务正在执行，请稍候", style: .warning)
            return
        }
        guard inst.isRunning else {
            showToast("容器未在运行，无法重对齐时区", style: .warning)
            return
        }
        isBusy = true
        busyTitle = "正在重新探测出口 IP 并同步时区与语言..."
        showToast("正在重对齐节点时区与语言…", style: .success)
        let code = await runStreamingCommand(composeBaseArgs(for: inst) + ["exec", "-T", "-u", "root", "desktop", "/usr/local/bin/cage-sync-geo", "--restart-apps"])
        isBusy = false
        await reloadInstances()
        reloadDesktopWebView(for: inst.name)
        if code == 0 {
            showToast("时区与语言已按当前节点重新对齐。正在运行的浏览器与 Claude 已被关闭，重新打开即可生效", style: .success)
        } else {
            showToast("重对齐时区失败，请打开控制台查看日志", style: .error)
        }
    }

    func updateClaudeSuite(_ inst: CageInstance) async {
        guard !isBusy else {
            showToast("当前有其他任务正在执行，请稍候", style: .warning)
            return
        }
        guard inst.isRunning else { return }
        showConsole = true
        isBusy = true
        busyTitle = "正在升级容器内 Claude 全家桶与浏览器..."
        let code = await runStreamingCommand(composeBaseArgs(for: inst) + ["exec", "-T", "-u", "root", "desktop", "/usr/local/bin/cage-update"])
        isBusy = false
        if code == 0 {
            showToast("容器内 Claude 全家桶与浏览器升级完成", style: .success)
        } else {
            showToast("组件升级未完成，请查看控制台日志", style: .error)
        }
    }

    func saveInstanceSettings(_ inst: CageInstance) async {
        let autoStr = inst.geoLangMode == .manual ? "false" : "true"
        bumpMutationEpoch(for: inst.name)
        await updateEnvValues(for: inst.name, updates: [
            "GEO_AUTO_SYNC": autoStr,
            "GEO_LANG_MODE": inst.geoLangMode.rawValue,
            "MANUAL_TZ": inst.manualTZ,
            "MANUAL_LANG": inst.manualLang,
            "BOX_SCALE": "\(inst.boxScale)",
            "MEM_LIMIT": inst.memLimit,
            "ENABLE_HOSTRUN": inst.enableHostrun ? "true" : "false",
            "CODE_DIR": "",
            "SKILLS_DIR": "",
            "DOWNLOADS_DIR": "",
            "DESKTOP_DIR": ""
        ])
        await reloadInstances()
        if inst.isRunning {
            showToast("高级设置已保存（显示倍率、内存或时区策略变更将在下次重新进入桌面时完整生效）", style: .warning)
        } else {
            showToast("高级设置已保存", style: .success)
        }
    }

    func createNewInstance(name: String, targetCountry: String, directURI: String) async -> Result<String, Error> {
        let clean = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let regex = try! NSRegularExpression(pattern: "^[a-z0-9][a-z0-9-]{0,19}$")
        guard regex.firstMatch(in: clean, range: NSRange(clean.startIndex..., in: clean)) != nil, clean != "default" else {
            return .failure(NSError(domain: "ClaudeSafe", code: 10, userInfo: [NSLocalizedDescriptionKey: "名称仅支持小写字母、数字和连字符（1～20 位，且不能为 default）"]))
        }
        let ws = workspaceURL
        let dir = ws.appendingPathComponent("instances/\(clean)", isDirectory: true)
        let sbDest = dir.appendingPathComponent("sing-box.json")
        let tmplSB = ws.appendingPathComponent("net/sing-box.json.example")
        let prepared = await localFileOp("新建隔离桌面") { () -> Bool? in
            let fm = FileManager.default
            if fm.fileExists(atPath: dir.path) { return false }
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let baseEnv = ws.appendingPathComponent(".env.example")
            if fm.fileExists(atPath: baseEnv.path) {
                try? fm.copyItem(at: baseEnv, to: dir.appendingPathComponent(".env"))
            } else {
                try? "".write(to: dir.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
            }
            try? fm.copyItem(at: tmplSB, to: sbDest)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dir.appendingPathComponent(".env").path)
            return true
        }
        guard let prepared else {
            return .failure(NSError(domain: "ClaudeSafe", code: 12, userInfo: [NSLocalizedDescriptionKey: "本地配置文件暂时没有响应，新建未完成，请稍后重试"]))
        }
        if prepared == false {
            return .failure(NSError(domain: "ClaudeSafe", code: 11, userInfo: [NSLocalizedDescriptionKey: "实例「\(clean)」已存在"]))
        }

        // 将新实例 sing-box.json 初始化为「未配置节点」，绝不静默指向宿主机 7890 端口
        let script = ws.appendingPathComponent("mac/parse-node.py").path
        _ = await runQuickCommand(["/usr/bin/python3", script, "reset-unconfigured", sbDest.path, tmplSB.path], timeout: 8)

        let usedPorts = Set(instances.map(\.port))
        var nextPort = 3100
        while usedPorts.contains(nextPort) { nextPort += 1 }
        let reg = TargetRegion.region(for: targetCountry)

        await updateEnvValues(for: clean, updates: [
            "DESKTOP_PORT": "\(nextPort)",
            "BOX_HOSTNAME": "",
            "NET_MAC_ADDRESS": "",
            "WEB_PASSWORD": "",
            "DATA_VOLUME": "desktop-\(clean)_config",
            "SINGBOX_CONFIG": "./instances/\(clean)/sing-box.json",
            "TARGET_COUNTRY": reg.code,
            "LOCKED_COUNTRY": "",
            "SELECTED_NODE_ID": "",
            "MANUAL_TZ": reg.defaultTZ,
            "MANUAL_LANG": reg.defaultLocale,
            "DATA_DIR": "",
            "CODE_DIR": "",
            "SKILLS_DIR": "",
            "DOWNLOADS_DIR": "",
            "DESKTOP_DIR": "",
            "ENABLE_HOSTRUN": "false",
            "DIRECT_NODE_URI": ""
        ])
        _ = await localFileOp("补齐实例配置") { LocalFileLoader.ensureIdentity(workspace: ws, name: clean) }
        await reloadInstances()
        selection = .instance(clean)

        let trimmedInput = directURI.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedInput.isEmpty {
            let imp = await importNodes(instanceName: clean, rawText: trimmedInput)
            if case .failure(let err) = imp {
                showToast("实例「\(clean)」已创建，但初始节点导入失败：\(err.localizedDescription)", style: .warning)
            }
        } else {
            showToast("已创建独立隔离桌面「\(clean)」（目标地区：\(reg.name)），请导入专属节点", style: .success)
        }
        return .success(clean)
    }

    // MARK: - Developer Test Window Tools

    func runCustomDevIPAudit(expectedCountry: String, targetIP: String, proxyURL: String) async -> (report: IPQualityReport?, errorText: String?) {
        let script = workspaceURL.appendingPathComponent("mac/ip-quality-audit.py").path
        var args = ["/usr/bin/python3", script, "--expected-country", expectedCountry, "--format", "json"]
        if !targetIP.trimmingCharacters(in: .whitespaces).isEmpty {
            args.append(contentsOf: ["--target-ip", targetIP.trimmingCharacters(in: .whitespaces)])
        }
        if !proxyURL.trimmingCharacters(in: .whitespaces).isEmpty {
            args.append(contentsOf: ["--proxy", proxyURL.trimmingCharacters(in: .whitespaces)])
        }
        let res = await runQuickCommand(args, timeout: 75)
        if res.exitCode == 0, let data = res.stdout.data(using: .utf8),
           let rep = try? JSONDecoder().decode(IPQualityReport.self, from: data) {
            return (rep, nil)
        }
        let err = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "三阶段检测执行失败，请检查代理地址格式或网络连接"
        return (nil, err)
    }

    func previewParseNodeURI(_ uri: String) async -> String {
        let tmp = "/tmp/claudesafe-dev-preview.json"
        let tmpl = workspaceURL.appendingPathComponent("net/sing-box.json.example").path
        try? FileManager.default.removeItem(atPath: tmp)
        let script = workspaceURL.appendingPathComponent("mac/parse-node.py").path
        let res = await runQuickCommand(["/usr/bin/python3", script, "write-uri", tmp, uri, tmpl], timeout: 10)
        if res.exitCode != 0 {
            return "解析错误：\n\(res.stderr)"
        }
        if let data = try? Data(contentsOf: URL(fileURLWithPath: tmp)),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let outs = obj["outbounds"],
           let pretty = try? JSONSerialization.data(withJSONObject: outs, options: [.prettyPrinted, .sortedKeys]),
           let str = String(data: pretty, encoding: .utf8) {
            return str
        }
        return res.stdout
    }

    func injectMockScenario(_ scenario: MockAuditScenario, for instanceName: String) {
        guard let idx = instances.firstIndex(where: { $0.name == instanceName }) else { return }
        let disc = "该内容仅供参考，请确认该IP无Claude封号历史"
        let rep: IPQualityReport
        switch scenario {
        case .nativeUS97:
            instances[idx].targetCountry = "US"
            rep = IPQualityReport(
                ok: true, score: 97, risk_level: "极低风险（满足原生家宽标准）",
                meets_native_residential: true, region_matched: true,
                expected_country: "US", actual_country: "US",
                ip: "73.162.84.19", city: "Los Angeles", timezone: "America/Los_Angeles",
                asn: "AS7922 Comcast Cable Communications, LLC", prefix: "73.160.0.0/14",
                rdns: "c-73-162-84-19.hsd1.ca.comcast.net", ip_type_label: "原生 IP · ISP 原生家宽/运营商网络",
                latency_ms: 148.5, jitter_ms: 6.2, bandwidth_mbps: 186.4,
                anomalies: [],
                conclusion: "该 IP (73.162.84.19) 归属地与目标地区 (美国) 一致，具备原生 ISP 家宽属性，无代理黑名单与泄露异常，【满足“低风险原生家宽”标准】。",
                disclaimer: disc,
                markdown: "# 模拟检测报告：美国原生家宽 (97/100)\n\n- Scamalytics 欺诈分：`0` (Low Risk)\n- AbuseIPDB 举报：`0` 次\n- BrowserLeaks DNS/IPv6/WebRTC：`零泄露`\n- Cloudflare 测速：`186.4 Mbps` / `148.5 ms` / 抖动 `6.2 ms`\n\n> **\(disc)**"
            )
        case .idcUS88:
            instances[idx].targetCountry = "US"
            rep = IPQualityReport(
                ok: true, score: 88, risk_level: "中低风险（独享商业机房可用，非原生家宽）",
                meets_native_residential: false, region_matched: true,
                expected_country: "US", actual_country: "US",
                ip: "154.21.98.42", city: "Los Angeles", timezone: "America/Los_Angeles",
                asn: "AS54574 DMIT Cloud Services", prefix: "154.21.98.0/24",
                rdns: "154-21-98-42.lax.dmit.io", ip_type_label: "原生 IP · 商业云服务器 / IDC 机房网络",
                latency_ms: 136.2, jitter_ms: 3.1, bandwidth_mbps: 312.0,
                anomalies: ["机房/云主机属性：ASN (AS54574 DMIT Cloud Services) 被识别为商业机房/云服务器，非家庭宽带 ISP。"],
                conclusion: "该 IP (154.21.98.42) 归属地 (美国) 与目标地区核对一致、环境零泄露，属于【商业云服务器/IDC 机房 IP】；若确认为您本人独享服务器且无历史封号案底，可安全用于开发者隔离容器。",
                disclaimer: disc,
                markdown: "# 模拟检测报告：美国独享 CN2 GIA 商业机房 (88/100)\n\n- Scamalytics 欺诈分：`12` (Low Risk, Server: Yes)\n- AbuseIPDB 举报：`0` 次\n- BrowserLeaks DNS/IPv6/WebRTC：`零泄露`\n- Cloudflare 测速：`312.0 Mbps` / `136.2 ms` / 抖动 `3.1 ms`\n\n> **\(disc)**"
            )
        case .mismatchJP68:
            instances[idx].targetCountry = "US"
            rep = IPQualityReport(
                ok: true, score: 68, risk_level: "中等风险（地区不匹配）",
                meets_native_residential: false, region_matched: false,
                expected_country: "US", actual_country: "JP",
                ip: "133.18.204.11", city: "Tokyo", timezone: "Asia/Tokyo",
                asn: "AS2516 KDDI CORPORATION", prefix: "133.18.0.0/16",
                rdns: "kd133018204011.ppp-bb.dion.ne.jp", ip_type_label: "原生 IP · ISP 原生家宽/运营商网络",
                latency_ms: 58.0, jitter_ms: 4.5, bandwidth_mbps: 240.0,
                anomalies: ["地区不匹配：您选择的目标地区为「美国」，但当前节点实际归属地为「日本」！"],
                conclusion: "目标地区（美国）与实测出口 IP 归属地（日本）不一致！已自动暂停进入桌面，请更换美国节点或将目标地区改为日本。",
                disclaimer: disc,
                markdown: "# 模拟检测报告：地区不匹配拦截 (68/100)\n\n- 选定目标地区：`美国` ⇄ 实测出口地区：`日本`（❌ 不一致）\n\n> **\(disc)**"
            )
        case .blockedHK15:
            instances[idx].targetCountry = "US"
            rep = IPQualityReport(
                ok: true, score: 15, risk_level: "高风险（严禁登录，已硬阻断）",
                meets_native_residential: false, region_matched: false,
                expected_country: "US", actual_country: "HK",
                ip: "103.116.45.88", city: "Hong Kong", timezone: "Asia/Hong_Kong",
                asn: "AS136800 HK Hosting Ltd", prefix: "103.116.45.0/24",
                rdns: "无 PTR 反向解析记录", ip_type_label: "广播 IP · 商业云服务器 / IDC 机房网络",
                latency_ms: 32.0, jitter_ms: 14.0, bandwidth_mbps: 95.0,
                anomalies: [
                    "致命异常：出口 IP 位于不受 Claude 官方支持的风控高危地区 (HK)！",
                    "Scamalytics 欺诈分过高：84/100 (Very High Risk)。",
                    "AbuseIPDB 存在较多历史滥用举报：累计 47 次。"
                ],
                conclusion: "该 IP 位于 Claude 不支持地区 (HK) 且欺诈分极高，已被安全门禁硬阻断，严禁进入桌面登录账号！",
                disclaimer: disc,
                markdown: "# 模拟检测报告：高危不支持地区硬阻断 (15/100)\n\n- 出口位于 `HK`（不受支持地区），已硬拦截。\n\n> **\(disc)**"
            )
        }
        bumpMutationEpoch(for: instanceName)
        instances[idx].ipReport = rep
        selection = .instance(instanceName)
        showToast("已注入模拟测试场景：\(scenario.rawValue)", style: .success)
    }

    func enterSandboxDesktopPreview(for instanceName: String) {
        guard let idx = instances.firstIndex(where: { $0.name == instanceName }) else { return }
        if instances[idx].ipReport == nil {
            injectMockScenario(.nativeUS97, for: instanceName)
        }
        bumpMutationEpoch(for: instanceName)
        instances[idx].isMockSandboxDesktop = true
        instances[idx].workspaceMode = .embeddedDesktop
        selection = .instance(instanceName)
        reloadDesktopWebView(for: instanceName)
        pendingDesktopWindowRequest = DesktopWindowRequest(instanceName: instanceName)
        showToast("已在新窗口打开开发者沙盒预览（无需启动 Docker 即可测试桌面交互）", style: .success)
    }

    func mockDesktopHTML(for inst: CageInstance) -> String {
        let ip = inst.ipReport?.ip ?? "73.162.84.19"
        let tz = inst.ipReport?.timezone ?? inst.targetRegionInfo.defaultTZ
        let score = inst.ipReport?.score ?? 97
        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <style>
          * { box-sizing: border-box; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; user-select: none; }
          body { margin: 0; height: 100vh; background: linear-gradient(135deg, #f6f7fb 0%, #eef1f8 100%); color: #1e2433; display: flex; flex-direction: column; overflow: hidden; }
          .panel { height: 32px; background: rgba(255, 255, 255, 0.92); border-bottom: 1px solid rgba(0,0,0,0.08); display: flex; align-items: center; padding: 0 16px; font-size: 12px; justify-content: space-between; }
          .workspace { flex: 1; display: flex; padding: 28px; gap: 28px; align-items: flex-start; }
          .icons { display: grid; grid-template-columns: 92px; gap: 18px; }
          .icon-item { display: flex; flex-direction: column; align-items: center; gap: 7px; padding: 10px 6px; border-radius: 10px; cursor: pointer; text-align: center; font-size: 12px; }
          .icon-box { width: 48px; height: 48px; border-radius: 12px; display: flex; align-items: center; justify-content: center; font-size: 22px; font-weight: 700; color: #fff; box-shadow: 0 6px 14px rgba(0,0,0,0.12); }
          .win { flex: 1; max-width: 720px; background: #ffffff; border-radius: 12px; border: 1px solid rgba(0,0,0,0.09); box-shadow: 0 18px 44px rgba(0,0,0,0.10); overflow: hidden; }
          .win-bar { height: 38px; background: #f8f9fc; border-bottom: 1px solid rgba(0,0,0,0.07); display: flex; align-items: center; padding: 0 14px; gap: 8px; font-size: 12px; color: #475569; }
          .dot { width: 11px; height: 11px; border-radius: 50%; }
          .win-body { padding: 24px; line-height: 1.65; font-size: 13.5px; color: #334155; }
          .badge { display: inline-block; padding: 3px 10px; border-radius: 99px; background: rgba(22,163,74,0.12); color: #15803d; font-weight: 600; font-size: 12px; }
          code { background: #f1f5f9; padding: 2px 7px; border-radius: 5px; font-family: ui-monospace, monospace; color: #c2410c; }
        </style>
        </head>
        <body>
          <div class="panel">
            <div><strong>XFCE Isolated Desktop</strong> · Hostname: <code>\(inst.hostname)</code> · Direct Exit: <code>\(ip)</code></div>
            <div>TZ: <code>\(tz)</code> · Security Score: <strong>\(score)/100</strong></div>
          </div>
          <div class="workspace">
            <div class="icons">
              <div class="icon-item"><div class="icon-box" style="background:linear-gradient(135deg,#e87b58,#b94828)">C</div><span>Claude</span></div>
              <div class="icon-item"><div class="icon-box" style="background:linear-gradient(135deg,#3b82f6,#1d4ed8)">🌐</div><span>Browser</span></div>
              <div class="icon-item"><div class="icon-box" style="background:linear-gradient(135deg,#10b981,#047857)">⌘</div><span>Claude Code</span></div>
              <div class="icon-item"><div class="icon-box" style="background:linear-gradient(135deg,#d97706,#b45309)">📁</div><span>MacDrop</span></div>
            </div>
            <div class="win">
              <div class="win-bar">
                <span class="dot" style="background:#ef4444"></span>
                <span class="dot" style="background:#f59e0b"></span>
                <span class="dot" style="background:#22c55e"></span>
                <span style="margin-left:8px">开发者内嵌桌面沙盒预览（浅色主题 + WKWebView Auto-Auth 已就绪）</span>
              </div>
              <div class="win-body">
                <div class="badge">✓ 零密码弹窗内嵌连接验证通过</div>
                <h3 style="margin:14px 0 8px">欢迎体验 ClaudeSafe 原生内嵌隔离桌面</h3>
                <p>真实容器模式下，此处渲染 60fps Retina 高清隔离 Linux 桌面（Selkies 流），并在底层自动完成本机 Basic Auth 校验，<strong>无需任何密码弹窗</strong>。</p>
                <ul>
                  <li>当前锁定主机名：<code>\(inst.hostname)</code> · 商用随机 MAC：<code>\(inst.macAddress)</code></li>
                  <li>出口 IP 与时区对齐：<code>\(ip)</code> → <code>\(tz)</code></li>
                  <li>支持将 Mac 文件直接拖入此窗口传入容器 <code>MacDrop</code> 文件夹，零路径暴露。</li>
                </ul>
              </div>
            </div>
          </div>
        </body>
        </html>
        """
    }

    // MARK: - Safe In-Process Desktop HTTP Readiness Check (Zero CLI Password Leak, Zero Port-3000 False Positive)

    private static let desktopProbeSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 1.5
        cfg.timeoutIntervalForResource = 1.5
        return URLSession(configuration: cfg)
    }()

    func checkDesktopHTTP(port: Int, projectName: String) async -> Bool {
        guard await isSpecificContainerRunning("\(projectName)-desktop-1") else { return false }
        guard let url = URL(string: "http://127.0.0.1:\(port)/") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        do {
            let (_, resp) = try await Self.desktopProbeSession.data(for: req)
            if let http = resp as? HTTPURLResponse {
                return http.statusCode == 200 || http.statusCode == 401
            }
            return false
        } catch {
            return false
        }
    }

    func readLiveGeoState(instanceName: String) async -> GeoState {
        guard let inst = instances.first(where: { $0.name == instanceName }) else { return GeoState() }
        let res = await runQuickCommand(composeBaseArgs(for: inst) + ["exec", "-T", "desktop", "cat", "/config/.geo-state"], timeout: 8)
        guard res.exitCode == 0 else { return GeoState() }
        var g = GeoState()
        for line in res.stdout.components(separatedBy: .newlines) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = String(line[..<eq])
            let v = String(line[line.index(after: eq)...]).replacingOccurrences(of: "\\", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "'\" "))
            switch k {
            case "GEO_IP": g.ip = v
            case "GEO_COUNTRY": g.country = v
            case "GEO_CITY": g.city = v
            case "GEO_TZ": g.timezone = v
            case "GEO_LOCALE": g.locale = v
            case "GEO_CHROME_LANG": g.chromeLang = v
            case "GEO_SOURCE": g.source = v
            default: break
            }
        }
        return g
    }

    // MARK: - Mac <-> 容器 MacDrop 文件传输（docker cp，零 /Users 路径泄露，多开实例独立导出子目录）

    private func desktopContainerName(for inst: CageInstance) -> String {
        "\(inst.composeProjectName)-desktop-1"
    }

    func chooseAndImportFiles(for inst: CageInstance) {
        guard !inst.isMockSandboxDesktop else {
            showToast("开发者沙盒预览没有真实容器，无法传入文件", style: .warning)
            return
        }
        let panel = NSOpenPanel()
        panel.title = "传入文件到容器桌面 MacDrop"
        panel.prompt = "传入"
        panel.message = "选择要传入隔离桌面「MacDrop」文件夹的文件或文件夹"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = true
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        Task { await importFilesFromMac(urls, into: inst) }
    }

    func importFilesFromMac(_ urls: [URL], into inst: CageInstance) async {
        guard !inst.isMockSandboxDesktop else {
            showToast("开发者沙盒预览没有真实容器，无法传入文件", style: .warning)
            return
        }
        let sources = urls.filter { $0.isFileURL }
        guard !sources.isEmpty else {
            showToast("没有可传入的本地文件", style: .warning)
            return
        }
        guard !isFileTransferBusy else {
            showToast("上一次文件传输还没完成，请稍候", style: .warning)
            return
        }
        isFileTransferBusy = true
        defer { isFileTransferBusy = false }

        let container = desktopContainerName(for: inst)
        guard await isSpecificContainerRunning(container) else {
            showToast("传入失败：隔离桌面容器没有在运行", style: .error)
            return
        }
        let drop = Self.macDropContainerPath
        let mk = await runQuickCommand(["docker", "exec", "-u", "root", container, "mkdir", "-p", drop], timeout: 10)
        guard mk.exitCode == 0 else {
            showToast("传入失败：无法在容器中准备 MacDrop 文件夹", style: .error)
            return
        }

        var okNames: [String] = []
        var failedNames: [String] = []
        for url in sources {
            let scoped = url.startAccessingSecurityScopedResource()
            var src = url.standardizedFileURL.path
            while src.count > 1 && src.hasSuffix("/") { src.removeLast() }
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: src, isDirectory: &isDir)
            let base = (src as NSString).lastPathComponent
            if isDir.boolValue && !base.isEmpty && base != "." && base != ".." {
                _ = await runQuickCommand(["docker", "exec", "-u", "root", container, "sh", "-c",
                                           "if [ -d \"$1/$2\" ]; then rm -rf \"$1/$2\"; fi", "sh", drop, base], timeout: 15)
            }
            let cp = await runQuickCommand(["docker", "cp", src, "\(container):\(drop)/"], timeout: 120)
            if scoped { url.stopAccessingSecurityScopedResource() }
            if cp.exitCode == 0 {
                okNames.append(base)
                appendConsole("[文件传入] \(base) -> \(container):\(drop)/\n")
            } else {
                failedNames.append(base)
                appendConsole("[文件传入失败] \(base)：\(cp.stderr.trimmingCharacters(in: .whitespacesAndNewlines))\n")
            }
        }

        let chown = await runQuickCommand(["docker", "exec", "-u", "root", container, "chown", "-R", "1000:1000", drop], timeout: 15)

        if failedNames.isEmpty {
            let preview = okNames.prefix(3).joined(separator: "、") + (okNames.count > 3 ? " 等" : "")
            var msg = "已传入 \(okNames.count) 项到容器桌面 MacDrop：\(preview)"
            if chown.exitCode != 0 { msg += "（权限修正失败，文件可能无法在容器内打开）" }
            showToast(msg, style: chown.exitCode == 0 ? .success : .warning)
        } else {
            showToast("已传入 \(okNames.count) 项，失败 \(failedNames.count) 项：\(failedNames.joined(separator: "、"))", style: .error)
        }
    }

    func exportContainerFiles(for inst: CageInstance) async {
        guard !inst.isMockSandboxDesktop else {
            showToast("开发者沙盒预览没有真实容器，无法导出文件", style: .warning)
            return
        }
        guard !isFileTransferBusy else {
            showToast("上一次文件传输还没完成，请稍候", style: .warning)
            return
        }
        isFileTransferBusy = true
        defer { isFileTransferBusy = false }

        let container = desktopContainerName(for: inst)
        guard await isSpecificContainerRunning(container) else {
            showToast("导出失败：隔离桌面容器没有在运行", style: .error)
            return
        }
        let drop = Self.macDropContainerPath
        let relSubdir = inst.name == "default" ? "Downloads/ClaudeSafe-Exports" : "Downloads/ClaudeSafe-Exports/\(inst.name)"
        let dest = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(relSubdir, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        } catch {
            showToast("导出失败：无法创建导出目录 ~/\(relSubdir)", style: .error)
            return
        }

        let list = await runQuickCommand(["docker", "exec", container, "sh", "-c", "ls -A \"$1\" 2>/dev/null | grep -v '^\\.' ; true", "sh", drop], timeout: 10)
        let names = list.stdout.split(whereSeparator: { $0.isNewline }).map(String.init).filter { !$0.isEmpty }
        guard !names.isEmpty else {
            NSWorkspace.shared.open(dest)
            showToast("容器桌面 MacDrop 里暂无可导出的文件", style: .warning)
            return
        }

        let cp = await runQuickCommand(["docker", "cp", "\(container):\(drop)/.", dest.path], timeout: 120)
        NSWorkspace.shared.open(dest)
        if cp.exitCode == 0 {
            showToast("已从容器 MacDrop 导出 \(names.count) 项到 ~/\(relSubdir)", style: .success)
        } else {
            appendConsole("[文件导出失败] \(cp.stderr.trimmingCharacters(in: .whitespacesAndNewlines))\n")
            showToast("导出失败，请查看控制台日志", style: .error)
        }
    }

    // MARK: - Toast, Bounded Console & Deadlock-Free Subprocess Runners

    func showToast(_ text: String, style: ToastStyle? = nil) {
        let resolved: ToastStyle
        if let style {
            resolved = style
        } else if text.contains("失败") || text.contains("拦截") || text.contains("阻断") || text.contains("紧急熔断") || text.contains("错误") || text.contains("无法") {
            resolved = .error
        } else if text.contains("中止") || text.contains("超时") || text.contains("不一致") || text.contains("未检测到") || text.contains("未扫描到") || text.contains("暂不可") || text.contains("请先") {
            resolved = .warning
        } else {
            resolved = .success
        }
        let item = ToastItem(text: text, style: resolved)
        withAnimation(.easeInOut(duration: 0.2)) { toastItem = item }
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if toastItem?.id == item.id {
                withAnimation(.easeInOut(duration: 0.2)) { toastItem = nil }
            }
        }
    }

    private static let maxConsoleCharacters = 120_000

    func appendConsole(_ text: String) {
        let cleaned = text.replacingOccurrences(of: #"\u{001B}\[[0-9;]*[a-zA-Z]"#, with: "", options: .regularExpression)
        consoleLog.append(cleaned)
        if consoleLog.count > Self.maxConsoleCharacters {
            let overflow = consoleLog.count - Self.maxConsoleCharacters
            let dropIdx = consoleLog.index(consoleLog.startIndex, offsetBy: overflow)
            if let nextNL = consoleLog[dropIdx...].firstIndex(of: "\n") {
                consoleLog = "[…早期日志已自动截断…]\n" + String(consoleLog[consoleLog.index(after: nextNL)...])
            } else {
                consoleLog = String(consoleLog[dropIdx...])
            }
        }
    }

    /// 零死锁并发管道读取器：在 waitUntilExit 之前于独立后台队列并发排空 stdout / stderr，彻底消除 >64KB 大订阅输出时的 POSIX 管道死锁
    func runQuickCommand(_ args: [String], timeout: TimeInterval? = nil) async -> (exitCode: Int32, stdout: String, stderr: String) {
        let cwd = workspaceURL
        let pathEnv = enrichedPATH
        return await Task.detached(priority: .userInitiated) {
            Self.executeQuickCommandSync(args: args, cwd: cwd, pathEnv: pathEnv, timeout: timeout)
        }.value
    }

    private nonisolated static func executeQuickCommandSync(
        args: [String],
        cwd: URL,
        pathEnv: String,
        timeout: TimeInterval?
    ) -> (exitCode: Int32, stdout: String, stderr: String) {
        let p = Process()
        p.currentDirectoryURL = cwd
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = pathEnv
        env["DOCKER_BUILDKIT"] = "1"
        env["COMPOSE_DOCKER_CLI_BUILD"] = "1"
        p.environment = env
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe

        do {
            try p.run()
        } catch {
            return (-1, "", error.localizedDescription)
        }

        final class PipeBuffer: @unchecked Sendable {
            var outData = Data()
            var errData = Data()
            var timedOut = false
            let lock = NSLock()
        }
        let buf = PipeBuffer()
        let ioGroup = DispatchGroup()

        ioGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let d = outPipe.fileHandleForReading.readDataToEndOfFile()
            buf.lock.lock(); buf.outData = d; buf.lock.unlock()
            ioGroup.leave()
        }

        ioGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let d = errPipe.fileHandleForReading.readDataToEndOfFile()
            buf.lock.lock(); buf.errData = d; buf.lock.unlock()
            ioGroup.leave()
        }

        var watchdog: DispatchWorkItem?
        if let timeout {
            let item = DispatchWorkItem {
                guard p.isRunning else { return }
                buf.lock.lock(); buf.timedOut = true; buf.lock.unlock()
                p.terminate()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) {
                    if p.isRunning {
                        kill(p.processIdentifier, SIGKILL)
                    }
                }
            }
            watchdog = item
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: item)
        }

        ioGroup.wait()
        p.waitUntilExit()
        watchdog?.cancel()

        buf.lock.lock()
        let didTimeout = buf.timedOut
        let outStr = String(data: buf.outData, encoding: .utf8) ?? ""
        let errStr = String(data: buf.errData, encoding: .utf8) ?? ""
        buf.lock.unlock()

        if didTimeout {
            return (-2, outStr, "命令超过 \(Int(timeout ?? 0)) 秒没有返回，已停止等待")
        }
        return (p.terminationStatus, outStr, errStr)
    }

    func runStreamingCommand(_ args: [String]) async -> Int32 {
        let cwd = workspaceURL
        let pathEnv = enrichedPATH
        return await withCheckedContinuation { continuation in
            let p = Process()
            p.currentDirectoryURL = cwd
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = args
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = pathEnv
            env["DOCKER_BUILDKIT"] = "1"
            env["COMPOSE_DOCKER_CLI_BUILD"] = "1"
            p.environment = env
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            self.activeProcess = p

            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
                Task { @MainActor in
                    self?.appendConsole(chunk)
                    self?.updateBuildProgress(from: chunk)
                }
            }
            p.terminationHandler = { [weak self] proc in
                pipe.fileHandleForReading.readabilityHandler = nil
                Task { @MainActor in
                    if self?.activeProcess === proc {
                        self?.activeProcess = nil
                    }
                    continuation.resume(returning: proc.terminationStatus)
                }
            }
            do {
                try p.run()
            } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                self.appendConsole("执行错误: \(error.localizedDescription)\n")
                continuation.resume(returning: -1)
            }
        }
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
