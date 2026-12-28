import AppKit
import Foundation
import SwiftUI

extension EngineController {
    // MARK: - Region & Node Configuration

    func setTargetRegion(instanceName: String, countryCode: String, forceUnlockCrossRegion: Bool = false) async {
        let reg = TargetRegion.region(for: countryCode)
        var updates: [String: String] = [
            "TARGET_COUNTRY": reg.code,
            "MANUAL_TZ": reg.defaultTZ,
            "MANUAL_LANG": reg.defaultLocale
        ]
        if forceUnlockCrossRegion {
            updates["LOCKED_COUNTRY"] = reg.code
        }
        bumpMutationEpoch(for: instanceName)
        if let idx = instances.firstIndex(where: { $0.name == instanceName }) {
            instances[idx].targetCountry = reg.code
            instances[idx].manualTZ = reg.defaultTZ
            instances[idx].manualLang = reg.defaultLocale
            if forceUnlockCrossRegion {
                instances[idx].lockedCountry = reg.code
            }
            // 实时同步刷新已有 IP 报告的地区核对状态、异常列表、所有分数段的风险等级与结论
            if var rep = instances[idx].ipReport, !rep.actual_country.isEmpty {
                rep = Self.realignedReport(rep, forTargetCountry: reg.code)
                instances[idx].ipReport = rep
            }
        }
        await updateEnvValues(for: instanceName, updates: updates)
    }

    static func realignedReport(_ original: IPQualityReport, forTargetCountry targetCC: String) -> IPQualityReport {
        var rep = original
        let reg = TargetRegion.region(for: targetCC)
        let actualName = TargetRegion.displayName(for: rep.actual_country)
        let expectedName = reg.name
        let wasMatched = rep.region_matched
        let nowMatched = !rep.actual_country.isEmpty && (rep.actual_country.uppercased() == reg.code.uppercased())
        rep.expected_country = reg.code
        rep.region_matched = nowMatched

        rep.anomalies.removeAll { $0.hasPrefix("地区不匹配：") }
        if !nowMatched && !rep.actual_country.isEmpty {
            rep.anomalies.insert("地区不匹配：您选择的目标地区为「\(expectedName)」，但当前节点实际归属地为「\(actualName)」！", at: 0)
        }

        if !wasMatched && nowMatched {
            rep.score = min(100, rep.score + 25)
        } else if wasMatched && !nowMatched {
            rep.score = max(0, rep.score - 25)
        }

        if rep.isHardBlocked {
            rep.risk_level = "高风险（严禁登录，已硬阻断）"
        } else if !nowMatched {
            rep.risk_level = "中等风险（地区不匹配）"
            rep.conclusion = "目标地区（\(expectedName)）与实测出口 IP 归属地（\(actualName)）不一致，请切换节点或调整目标地区。"
        } else if rep.score >= 85 {
            rep.risk_level = rep.meets_native_residential
                ? "极低风险（满足原生家宽标准）"
                : "中低风险（独享商业机房可用，非原生家宽）"
            rep.conclusion = "该 IP (\(rep.displayExitIP)) 归属地（\(actualName)）与目标地区核对一致，综合评分 \(rep.score)/100。"
        } else if rep.score >= 70 {
            rep.risk_level = "中低风险（地区核对一致，存在轻微提示项）"
            rep.conclusion = "该 IP (\(rep.displayExitIP)) 归属地（\(actualName)）已与目标地区（\(expectedName)）核对一致，综合评分 \(rep.score)/100，请确认该 IP 为您独享且无封号历史。"
        } else {
            rep.risk_level = "高风险（评分偏低或存在泄露风险，建议更换节点）"
            rep.conclusion = "该 IP (\(rep.displayExitIP)) 虽位于 \(actualName)，但综合评分仅 \(rep.score)/100，存在明显风险或泄露异常，强烈建议更换纯净独享节点。"
        }
        return rep
    }

    // MARK: - Multi-Node Pool & Subscription Importer

    func nodesURL(for name: String) -> URL {
        name == "default"
            ? workspaceURL.appendingPathComponent("net/nodes.json")
            : workspaceURL.appendingPathComponent("instances/\(name)/nodes.json")
    }

    func loadImportedNodes(for name: String) -> [ImportedNode] {
        guard let data = try? Data(contentsOf: nodesURL(for: name)),
              let list = try? JSONDecoder().decode([ImportedNode].self, from: data) else {
            return []
        }
        return list
    }

    func importNodes(instanceName: String, rawText: String) async -> Result<[ImportedNode], Error> {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(NSError(domain: "ClaudeSafe", code: 1, userInfo: [NSLocalizedDescriptionKey: "导入框是空的，请先粘贴节点链接、多行节点列表、Base64 订阅或订阅 URL"]))
        }
        isBusy = true
        busyTitle = "正在解析并导入节点列表..."
        defer { isBusy = false }

        let nURL = nodesURL(for: instanceName)
        let script = workspaceURL.appendingPathComponent("mac/parse-node.py").path
        let res = await runQuickCommand(["/usr/bin/python3", script, "import-text", nURL.path, trimmed], timeout: 25)
        if res.exitCode != 0 {
            let msg = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "未识别到有效节点"
            return .failure(NSError(domain: "ClaudeSafe", code: 2, userInfo: [NSLocalizedDescriptionKey: msg]))
        }
        guard let data = res.stdout.data(using: .utf8),
              let nodes = try? JSONDecoder().decode([ImportedNode].self, from: data),
              !nodes.isEmpty else {
            return .failure(NSError(domain: "ClaudeSafe", code: 3, userInfo: [NSLocalizedDescriptionKey: "节点列表解析为空"]))
        }

        bumpMutationEpoch(for: instanceName)
        if let idx = instances.firstIndex(where: { $0.name == instanceName }) {
            instances[idx].importedNodes = nodes
            instances[idx].directNodeURI = ""
        }
        await updateEnvValues(for: instanceName, updates: ["DIRECT_NODE_URI": ""])
        invalidateIPReport(for: instanceName)
        if let first = nodes.first {
            _ = await selectNode(instanceName: instanceName, nodeID: first.id, autoTest: false)
        }
        showToast("已导入 \(nodes.count) 个节点并默认选中第 1 个，请点击「测 IP」或第 3 步完成检测后进入桌面", style: .success)
        return .success(nodes)
    }

    /// 出站节点变化后，旧 IP 报告不再代表当前节点，必须作废，避免进入桌面时复用上一个节点的评分。
    func invalidateIPReport(for instanceName: String) {
        bumpMutationEpoch(for: instanceName)
        if let idx = instances.firstIndex(where: { $0.name == instanceName }) {
            instances[idx].ipReport = nil
            instances[idx].ipReportNodeFingerprint = ""
            instances[idx].ipReportAuditedAt = nil
        }
    }

    func selectNode(instanceName: String, nodeID: String, autoTest: Bool) async -> Result<NodeSummary, Error> {
        let prevInst = instances.first(where: { $0.name == instanceName })
        let previousSelected = prevInst?.selectedNodeID ?? ""
        let previousMode = prevInst?.nodeSummary.mode ?? ""

        let nURL = nodesURL(for: instanceName)
        guard let sbURL = await resolvedSingBoxURL(for: instanceName) else {
            return .failure(NSError(domain: "ClaudeSafe", code: 4, userInfo: [NSLocalizedDescriptionKey: "读取本地配置超时，未切换节点"]))
        }
        let tmplURL = workspaceURL.appendingPathComponent("net/sing-box.json.example")
        let script = workspaceURL.appendingPathComponent("mac/parse-node.py").path

        let res = await runQuickCommand(["/usr/bin/python3", script, "select-node", nURL.path, sbURL.path, nodeID, tmplURL.path], timeout: 10)
        if res.exitCode != 0 {
            let msg = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "节点配置写入失败"
            showToast("切换节点失败，仍保持原节点：" + msg, style: .error)
            return .failure(NSError(domain: "ClaudeSafe", code: 4, userInfo: [NSLocalizedDescriptionKey: msg]))
        }

        let nodeChanged = (previousSelected != nodeID) || (previousMode == "local_gateway")
        var envUpdates: [String: String] = [
            "SELECTED_NODE_ID": nodeID,
            "DIRECT_NODE_URI": ""
        ]
        if let localPort = await autoDetectLocalMacProxyPort() {
            envUpdates["PROXY_URL"] = "http://host.docker.internal:\(localPort)"
        }
        await updateEnvValues(for: instanceName, updates: envUpdates)

        let summary = await inspectSingBox(at: sbURL, timeout: 8)
        bumpMutationEpoch(for: instanceName)
        if let idx = instances.firstIndex(where: { $0.name == instanceName }) {
            instances[idx].selectedNodeID = nodeID
            instances[idx].directNodeURI = ""
            instances[idx].nodeSummary = summary
        }
        if nodeChanged {
            invalidateIPReport(for: instanceName)
        }

        if autoTest, let inst = instances.first(where: { $0.name == instanceName }) {
            _ = await runThreeStageIPAudit(for: inst)
        } else if nodeChanged, let inst = instances.first(where: { $0.name == instanceName }) {
            // 新节点尚未通过 IP 检测，若原容器或桌面仍在运行，必须立即关闭容器，严禁顶着未验证节点保持运行
            if inst.isRunning || inst.workspaceMode == .embeddedDesktop {
                await stopInstance(inst, silent: true)
                showToast("已切换至新节点并自动关闭容器：新节点通过 IP 检测后方可重新进入桌面", style: .warning)
            } else {
                await ensureDisconnectedIfIdle(for: instanceName, silent: true)
            }
        }
        return .success(summary)
    }

    func pingImportedNodes(instanceName: String, onlyNodeID: String? = nil) async {
        let nURL = nodesURL(for: instanceName)
        let nodePath = nURL.path
        guard await localFileOp("读取节点列表", { FileManager.default.fileExists(atPath: nodePath) }) == true else { return }
        isBusy = true
        busyTitle = onlyNodeID == nil ? "正在并发测试全部节点 TCP 握手延迟..." : "正在测试所选节点延迟..."
        defer { isBusy = false }

        let script = workspaceURL.appendingPathComponent("mac/parse-node.py").path
        var args = ["/usr/bin/python3", script, "ping-nodes", nURL.path]
        if let nid = onlyNodeID { args.append(nid) }
        let res = await runQuickCommand(args, timeout: 30)
        if res.exitCode == 0, let data = res.stdout.data(using: .utf8),
           let nodes = try? JSONDecoder().decode([ImportedNode].self, from: data),
           let idx = instances.firstIndex(where: { $0.name == instanceName }) {
            bumpMutationEpoch(for: instanceName)
            instances[idx].importedNodes = nodes
            let okCount = nodes.filter { ($0.latency_ms ?? -1) >= 0 }.count
            let failCount = nodes.filter { ($0.latency_ms ?? 0) < 0 }.count
            showToast(failCount > 0 ? "延迟测试完成：\(okCount) 个连通，\(failCount) 个超时" : "节点延迟测试完成（全部 \(okCount) 个连通）", style: .success)
        }
    }

    func removeImportedNode(instanceName: String, nodeID: String) async {
        let nURL = nodesURL(for: instanceName)
        let script = workspaceURL.appendingPathComponent("mac/parse-node.py").path
        let res = await runQuickCommand(["/usr/bin/python3", script, "remove-node", nURL.path, nodeID], timeout: 10)
        guard res.exitCode == 0,
              let data = res.stdout.data(using: .utf8),
              let remaining = try? JSONDecoder().decode([ImportedNode].self, from: data) else {
            showToast("移除节点失败", style: .error)
            return
        }
        let wasSelected = instances.first(where: { $0.name == instanceName })?.selectedNodeID == nodeID
        bumpMutationEpoch(for: instanceName)
        if let idx = instances.firstIndex(where: { $0.name == instanceName }) {
            instances[idx].importedNodes = remaining
        }
        if remaining.isEmpty {
            await clearImportedNodes(instanceName: instanceName)
            return
        }
        if wasSelected, let next = remaining.first {
            _ = await selectNode(instanceName: instanceName, nodeID: next.id, autoTest: false)
        }
        showToast("已移除所选节点", style: .success)
    }

    func importNodesFromFile(instanceName: String, fileURL: URL) async -> Result<[ImportedNode], Error> {
        isBusy = true
        busyTitle = "正在解析本地代理配置文件..."
        defer { isBusy = false }

        let nURL = nodesURL(for: instanceName)
        let script = workspaceURL.appendingPathComponent("mac/parse-node.py").path
        let res = await runQuickCommand(["/usr/bin/python3", script, "import-file", nURL.path, fileURL.path], timeout: 25)
        if res.exitCode != 0 {
            let msg = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "配置文件中未找到节点"
            return .failure(NSError(domain: "ClaudeSafe", code: 5, userInfo: [NSLocalizedDescriptionKey: msg]))
        }
        guard let data = res.stdout.data(using: .utf8),
              let nodes = try? JSONDecoder().decode([ImportedNode].self, from: data),
              !nodes.isEmpty else {
            return .failure(NSError(domain: "ClaudeSafe", code: 6, userInfo: [NSLocalizedDescriptionKey: "未解析出节点"]))
        }
        bumpMutationEpoch(for: instanceName)
        if let idx = instances.firstIndex(where: { $0.name == instanceName }) {
            instances[idx].importedNodes = nodes
            instances[idx].directNodeURI = ""
        }
        await updateEnvValues(for: instanceName, updates: ["DIRECT_NODE_URI": ""])
        invalidateIPReport(for: instanceName)
        if let first = nodes.first {
            _ = await selectNode(instanceName: instanceName, nodeID: first.id, autoTest: false)
        }
        showToast("已从文件导入 \(nodes.count) 个节点并默认选中第 1 个，请点击「测 IP」核对后再进入桌面", style: .success)
        return .success(nodes)
    }

    func addManualNode(instanceName: String, proto: String, server: String, port: String, secret: String, sni: String, method: String, name: String) async -> Result<[ImportedNode], Error> {
        let nURL = nodesURL(for: instanceName)
        let script = workspaceURL.appendingPathComponent("mac/parse-node.py").path
        let res = await runQuickCommand(["/usr/bin/python3", script, "add-manual", nURL.path, proto, server, port, secret, sni, method, name], timeout: 10)
        if res.exitCode != 0 {
            let msg = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "手动节点参数有误"
            return .failure(NSError(domain: "ClaudeSafe", code: 7, userInfo: [NSLocalizedDescriptionKey: msg]))
        }
        guard let data = res.stdout.data(using: .utf8),
              let nodes = try? JSONDecoder().decode([ImportedNode].self, from: data),
              let first = nodes.first else {
            return .failure(NSError(domain: "ClaudeSafe", code: 8, userInfo: [NSLocalizedDescriptionKey: "节点写入失败"]))
        }
        bumpMutationEpoch(for: instanceName)
        if let idx = instances.firstIndex(where: { $0.name == instanceName }) {
            instances[idx].importedNodes = nodes
            instances[idx].directNodeURI = ""
        }
        await updateEnvValues(for: instanceName, updates: ["DIRECT_NODE_URI": ""])
        invalidateIPReport(for: instanceName)
        showToast("已保存手动节点，正在自动核对出口 IP…", style: .success)
        _ = await selectNode(instanceName: instanceName, nodeID: first.id, autoTest: true)
        return .success(nodes)
    }

    func clearImportedNodes(instanceName: String) async {
        let path = nodesURL(for: instanceName).path
        guard await localFileOp("清空节点列表", onLate: { [weak self] (_: Bool) in
            guard let self else { return }
            Task { await self.reloadInstances() }
        }, { () -> Bool in
            if FileManager.default.fileExists(atPath: path) {
                try? FileManager.default.removeItem(atPath: path)
            }
            return true
        }) != nil else { return }

        if let sbURL = await resolvedSingBoxURL(for: instanceName) {
            let tmplURL = workspaceURL.appendingPathComponent("net/sing-box.json.example")
            let script = workspaceURL.appendingPathComponent("mac/parse-node.py").path
            _ = await runQuickCommand(["/usr/bin/python3", script, "reset-unconfigured", sbURL.path, tmplURL.path], timeout: 8)
        }
        await updateEnvValues(for: instanceName, updates: [
            "SELECTED_NODE_ID": "",
            "DIRECT_NODE_URI": ""
        ])
        appliedNetFingerprintByInstance.removeValue(forKey: instanceName)
        bumpMutationEpoch(for: instanceName)
        if let idx = instances.firstIndex(where: { $0.name == instanceName }) {
            instances[idx].importedNodes = []
            instances[idx].selectedNodeID = ""
            instances[idx].directNodeURI = ""
            instances[idx].nodeSummary = NodeSummary()
            instances[idx].ipReport = nil
            instances[idx].ipReportNodeFingerprint = ""
            instances[idx].ipReportAuditedAt = nil
        }
        await ensureDisconnectedIfIdle(for: instanceName, silent: true)
        showToast("已清空全部节点配置并确认处于断联状态", style: .success)
    }

    func inspectSingBox(at url: URL, timeout: TimeInterval? = nil) async -> NodeSummary {
        let script = workspaceURL.appendingPathComponent("mac/parse-node.py").path
        let res = await runQuickCommand(["/usr/bin/python3", script, "inspect", url.path], timeout: timeout ?? 10)
        if res.exitCode == 0, let data = res.stdout.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(NodeSummary.self, from: data) {
            return decoded
        }
        return NodeSummary()
    }

    func applyDirectNodeURI(instanceName: String, uri: String) async -> Result<NodeSummary, Error> {
        let importRes = await importNodes(instanceName: instanceName, rawText: uri)
        switch importRes {
        case .failure(let err):
            return .failure(err)
        case .success:
            if let inst = instances.first(where: { $0.name == instanceName }) {
                _ = await runThreeStageIPAudit(for: inst)
                return .success(inst.nodeSummary)
            }
            return .success(NodeSummary())
        }
    }

    func applyLocalGateway(instanceName: String, host: String, port: Int, enableShield: Bool) async -> Result<NodeSummary, Error> {
        guard port > 0 && port <= 65535 else {
            showToast("无效的代理端口号，请输入 1～65535 之间的端口", style: .error)
            return .failure(NSError(domain: "ClaudeSafe", code: 3, userInfo: [NSLocalizedDescriptionKey: "无效端口号"]))
        }
        guard let sbURL = await resolvedSingBoxURL(for: instanceName) else {
            return .failure(NSError(domain: "ClaudeSafe", code: 3, userInfo: [NSLocalizedDescriptionKey: "读取本地配置超时，未写入本地网关"]))
        }
        let tmplURL = workspaceURL.appendingPathComponent("net/sing-box.json.example")
        let script = workspaceURL.appendingPathComponent("mac/parse-node.py").path
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "host.docker.internal"

        let res = await runQuickCommand(["/usr/bin/python3", script, "write-local", sbURL.path, cleanHost, "\(port)", enableShield ? "true" : "false", tmplURL.path], timeout: 10)
        if res.exitCode != 0 {
            let errText = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "写入本地网关配置失败"
            showToast("应用本地代理网关失败：\(errText)", style: .error)
            return .failure(NSError(domain: "ClaudeSafe", code: 3, userInfo: [NSLocalizedDescriptionKey: errText]))
        }
        let dockerHost = (cleanHost == "127.0.0.1" || cleanHost == "localhost") ? "host.docker.internal" : cleanHost
        await updateEnvValues(for: instanceName, updates: [
            "PROXY_URL": "http://\(dockerHost):\(port)",
            "DIRECT_NODE_URI": "",
            "SELECTED_NODE_ID": ""
        ])
        let summary = await inspectSingBox(at: sbURL, timeout: 8)
        bumpMutationEpoch(for: instanceName)
        if let idx = instances.firstIndex(where: { $0.name == instanceName }) {
            instances[idx].selectedNodeID = ""
            instances[idx].directNodeURI = ""
            instances[idx].nodeSummary = summary
        }
        invalidateIPReport(for: instanceName)
        if let inst = instances.first(where: { $0.name == instanceName }) {
            _ = await runThreeStageIPAudit(for: inst)
        }
        return .success(summary)
    }

    func autoDetectLocalMacProxyPort() async -> Int? {
        let sc = await runQuickCommand(["/usr/sbin/scutil", "--proxy"], timeout: 5)
        if sc.exitCode == 0 {
            let lines = sc.stdout.components(separatedBy: .newlines)
            func val(_ key: String) -> String? {
                lines.first(where: { $0.contains(key) })?.components(separatedBy: ":").last?.trimmingCharacters(in: .whitespaces)
            }
            if val("SOCKSEnable") == "1", let p = Int(val("SOCKSPort") ?? "") { return p }
            if val("HTTPEnable") == "1", let p = Int(val("HTTPPort") ?? "") { return p }
        }
        for port in [7890, 7897, 6153, 10808, 1082, 1087, 3067, 2080, 1080] {
            let chkSocks = await runQuickCommand(["/usr/bin/curl", "-s", "-o", "/dev/null", "-m", "2", "-w", "%{http_code}", "--socks5-hostname", "127.0.0.1:\(port)", "https://www.gstatic.com/generate_204"], timeout: 4)
            if chkSocks.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "204" { return port }
            let chkHTTP = await runQuickCommand(["/usr/bin/curl", "-s", "-o", "/dev/null", "-m", "2", "-w", "%{http_code}", "-x", "http://127.0.0.1:\(port)", "https://www.gstatic.com/generate_204"], timeout: 4)
            if chkHTTP.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "204" { return port }
        }
        return nil
    }

    // MARK: - True Container Tunnel IP Quality Audit & Fast Re-Check

    func nodeAuditHistoryKey(for inst: CageInstance) -> String {
        let srv = inst.nodeSummary.server.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cc = inst.targetCountry.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return "\(inst.nodeSummary.mode)|\(srv):\(inst.nodeSummary.server_port)|\(cc)"
    }

    func hasPassedAuditRecord(for inst: CageInstance) -> Bool {
        guard inst.nodeSummary.isConfigured else { return false }
        return passedNodeAudits[nodeAuditHistoryKey(for: inst)] != nil
    }

    func recordPassedAuditIfEligible(_ report: IPQualityReport, for inst: CageInstance) {
        guard inst.nodeSummary.isConfigured,
              report.ok,
              report.exitMeasured,
              report.region_matched,
              !report.isHardBlocked,
              !report.hasCriticalLeak,
              report.score >= 70 else { return }
        let key = nodeAuditHistoryKey(for: inst)
        passedNodeAudits[key] = PassedNodeAuditRecord(report: report, passedAt: Date())
        if let data = try? JSONEncoder().encode(passedNodeAudits) {
            UserDefaults.standard.set(data, forKey: passedAuditsKey)
        }
    }

    /// 确保轻量级 net 隔离网关容器已按当前最新选中的节点配置启动且 tun0 就绪（保证测 IP 100% 走真实容器隧道，绝不裸测宿主机或复用旧节点隧道）
    func ensureNetTunnelForAudit(instanceName: String) async -> Bool {
        await refreshDockerStatus()
        if !dockerInfo.isInstalled {
            return false
        }
        if !dockerInfo.isRunning {
            await startDockerRuntime()
            guard dockerInfo.isRunning else { return false }
        }
        guard let inst = instances.first(where: { $0.name == instanceName }) else { return false }
        let proj = inst.composeProjectName
        let netContainer = "\(proj)-net-1"

        // 若 claudesafe-net:latest 尚未构建，自动构建轻量 net 镜像（Alpine + sing-box，耗时仅数秒）
        let netInspect = await runQuickCommand(["docker", "image", "inspect", "claudesafe-net:latest"], timeout: 8)
        if netInspect.exitCode != 0 {
            if let localPort = await autoDetectLocalMacProxyPort() {
                await updateEnvValues(for: inst.name, updates: ["PROXY_URL": "http://host.docker.internal:\(localPort)"])
            }
            busyTitle = "首次准备轻量级隔离网关容器镜像..."
            let buildCode = await runStreamingCommand(composeBaseArgs(for: inst) + ["build", "net"])
            guard buildCode == 0 else { return false }
        }

        let currentFP = inst.currentNodeFingerprint
        let netRunning = await isSpecificContainerRunning(netContainer)
        let fingerprintMatches = (appliedNetFingerprintByInstance[inst.name] == currentFP)

        if !netRunning || !fingerprintMatches {
            busyTitle = "正在拉起隔离隧道网关以核验真实出口 IP..."
            let upRes = await runQuickCommand(composeBaseArgs(for: inst) + ["up", "-d", "--force-recreate", "net"], timeout: 25)
            guard upRes.exitCode == 0 else {
                appendConsole("[隧道预检] 启动 net 容器失败：\(upRes.stderr)\n")
                return false
            }
            appliedNetFingerprintByInstance[inst.name] = currentFP
            // 若隔离桌面也在运行（运行中切换节点），同步在桌面内重对齐新节点时区与语言
            let desktopContainer = "\(proj)-desktop-1"
            if await isSpecificContainerRunning(desktopContainer) {
                _ = await runQuickCommand(composeBaseArgs(for: inst) + ["exec", "-T", "-u", "root", "desktop", "/usr/local/bin/cage-sync-geo", "--restart-apps"], timeout: 15)
            }
        }

        // 等待 tun0 网卡就绪
        for _ in 0..<20 {
            let tun = await runQuickCommand(["docker", "exec", netContainer, "ip", "link", "show", "tun0"], timeout: 4)
            if tun.exitCode == 0 {
                return true
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        return false
    }

    func runQuickAuditCheck(for inst: CageInstance, cached: PassedNodeAuditRecord, tunnelReady: Bool) async -> IPQualityReport? {
        var quick: QuickIPCheckResult?

        if tunnelReady {
            let res = await runQuickCommand(
                composeBaseArgs(for: inst) + ["exec", "-T", "net", "python3", "/usr/local/bin/cage-ip-audit", "--in-container", "--quick"],
                timeout: 14
            )
            if res.exitCode == 0, let data = res.stdout.data(using: .utf8) {
                quick = try? JSONDecoder().decode(QuickIPCheckResult.self, from: data)
            }
        } else if inst.nodeSummary.mode == "local_gateway", inst.nodeSummary.isConfigured {
            let auditScript = workspaceURL.appendingPathComponent("mac/ip-quality-audit.py").path
            let h = inst.nodeSummary.server == "host.docker.internal" ? "127.0.0.1" : inst.nodeSummary.server
            let scheme = inst.nodeSummary.type == "http" ? "http" : "socks5h"
            let res = await runQuickCommand(["/usr/bin/python3", auditScript, "--quick", "--proxy", "\(scheme)://\(h):\(inst.nodeSummary.server_port)"], timeout: 12)
            if res.exitCode == 0, let data = res.stdout.data(using: .utf8) {
                quick = try? JSONDecoder().decode(QuickIPCheckResult.self, from: data)
            }
        }

        guard let q = quick, q.ok, !q.ip.isEmpty else { return nil }
        let actualCC = q.country.uppercased()
        let latestTargetCC = (instances.first(where: { $0.name == inst.name })?.targetCountry ?? inst.targetCountry).uppercased()
        guard !IPQualityReport.blockedCountryCodes.contains(actualCC),
              actualCC == latestTargetCC,
              !q.ipv6_leaked,
              !q.dns_leak else {
            return nil
        }

        var merged = cached.report
        merged.ip = q.ip
        merged.actual_country = actualCC
        merged.expected_country = latestTargetCC
        merged.region_matched = true
        if !q.city.isEmpty { merged.city = q.city }
        if !q.timezone.isEmpty { merged.timezone = q.timezone }
        let regionName = TargetRegion.displayName(for: actualCC)
        merged.conclusion = "快速简单测试通过：该节点此前已通过完整三阶段检测，本次已在真实隔离隧道内核验连通性、出口地区（\(regionName)）与 IPv6/DNS 零泄露（\(q.dns_colo_info)）。"
        return merged
    }

    func runThreeStageIPAudit(for inst: CageInstance, forceFull: Bool = false) async -> IPQualityReport? {
        let instanceName = inst.name
        guard let currentInst = instances.first(where: { $0.name == instanceName }),
              currentInst.nodeSummary.isConfigured else {
            showToast("请您先在第 2 步配置并选择节点后再执行 IP 检测", style: .warning)
            return nil
        }

        let auditedFingerprint = currentInst.currentNodeFingerprint
        runtimeKillSwitchAlertByInstance.removeValue(forKey: instanceName)
        isBusy = true
        auditingInstanceNames.insert(instanceName)
        defer {
            auditingInstanceNames.remove(instanceName)
            isBusy = false
        }

        let tunnelReady = await ensureNetTunnelForAudit(instanceName: instanceName)
        // 测试结束后若未打开该实例的独立隔离桌面窗口，立即停掉临时拉起的 net 容器，严格兑现空闲必断联承诺
        defer {
            Task { @MainActor in
                await self.ensureDisconnectedIfIdle(for: instanceName, silent: true)
            }
        }

        if !tunnelReady && currentInst.nodeSummary.mode != "local_gateway" {
            await forceStopContainerWhenIPNotPassed(
                for: instanceName,
                toastMessage: !dockerInfo.isInstalled
                    ? "未检测到 OrbStack / Docker：直连节点需要在真实隔离网关隧道内测 IP，请先安装或定位容器引擎"
                    : "隔离网关隧道未能建立连接，已自动关闭容器，请检查所选节点地址/端口是否可用",
                style: !dockerInfo.isInstalled ? .warning : .error
            )
            if !dockerInfo.isInstalled {
                selection = .dockerEngine
            }
            return nil
        }

        let freshInst = instances.first(where: { $0.name == instanceName }) ?? currentInst
        if !forceFull, let cached = passedNodeAudits[nodeAuditHistoryKey(for: freshInst)] {
            busyTitle = "该节点已通过完整检测，正在真实隧道内执行快速简单测试（连通性 / 地区 / 防泄露）..."
            if let quickReport = await runQuickAuditCheck(for: freshInst, cached: cached, tunnelReady: tunnelReady) {
                saveReport(quickReport, for: instanceName, auditedFingerprint: auditedFingerprint)
                showToast("快速简单测试通过（\(quickReport.score)分 · 真实隔离隧道已核验）", style: .success)
                return quickReport
            }
            busyTitle = "快速复检发现变化，正在真实隧道内执行完整三阶段 IP 质量检测..."
        } else {
            busyTitle = "正在真实隔离隧道内执行完整三阶段 IP 质量检测 (ipinfo / BGP / Scamalytics / BrowserLeaks / Cloudflare)..."
        }

        let targetCC = instances.first(where: { $0.name == instanceName })?.targetCountry ?? freshInst.targetCountry

        if tunnelReady {
            let res = await runQuickCommand(
                composeBaseArgs(for: freshInst) + [
                    "exec", "-T", "net", "python3", "/usr/local/bin/cage-ip-audit",
                    "--in-container", "--expected-country", targetCC, "--format", "json"
                ],
                timeout: 75
            )
            if res.exitCode == 0, let data = res.stdout.data(using: .utf8),
               let report = try? JSONDecoder().decode(IPQualityReport.self, from: data) {
                saveReport(report, for: instanceName, auditedFingerprint: auditedFingerprint)
                let finalReport = instances.first(where: { $0.name == instanceName })?.ipReport ?? report
                if let latestInst = instances.first(where: { $0.name == instanceName }),
                   latestInst.currentNodeFingerprint == auditedFingerprint {
                    recordPassedAuditIfEligible(finalReport, for: latestInst)
                }
                // 只要 IP 检测未通过（无法出网 / 高危地区 / 地区不匹配 / 存在泄露 / 低分未达标），强制关闭容器与桌面窗口
                if !finalReport.canSafelyEnter {
                    let msg: String
                    if !finalReport.ok || !finalReport.exitMeasured {
                        msg = "节点连接失败：隧道内无法连通海外网络，已自动关闭容器，请检查或更换节点"
                    } else if finalReport.isHardBlocked {
                        msg = "高危地区拦截（\(finalReport.displayActualRegionName)）：已强制关闭容器并禁止进入桌面"
                    } else if !finalReport.region_matched {
                        msg = "地区核对不一致（选 \(finalReport.displayExpectedRegionName) ≠ 实测 \(finalReport.displayActualRegionName)）：已自动关闭容器"
                    } else {
                        msg = "IP 检测未通过（\(finalReport.score)分 / 存在风险异常）：已自动关闭容器，建议更换纯净独享节点"
                    }
                    await forceStopContainerWhenIPNotPassed(for: instanceName, toastMessage: msg, style: finalReport.isHardBlocked || !finalReport.ok ? .error : .warning)
                }
                return finalReport
            }
        } else if freshInst.nodeSummary.mode == "local_gateway" {
            let auditScript = workspaceURL.appendingPathComponent("mac/ip-quality-audit.py").path
            let h = freshInst.nodeSummary.server == "host.docker.internal" ? "127.0.0.1" : freshInst.nodeSummary.server
            let scheme = freshInst.nodeSummary.type == "http" ? "http" : "socks5h"
            let res = await runQuickCommand([
                "/usr/bin/python3", auditScript,
                "--expected-country", targetCC,
                "--proxy", "\(scheme)://\(h):\(freshInst.nodeSummary.server_port)",
                "--format", "json"
            ], timeout: 75)
            if res.exitCode == 0, let data = res.stdout.data(using: .utf8),
               let report = try? JSONDecoder().decode(IPQualityReport.self, from: data) {
                saveReport(report, for: instanceName, auditedFingerprint: auditedFingerprint)
                let finalReport = instances.first(where: { $0.name == instanceName })?.ipReport ?? report
                if let latestInst = instances.first(where: { $0.name == instanceName }),
                   latestInst.currentNodeFingerprint == auditedFingerprint {
                    recordPassedAuditIfEligible(finalReport, for: latestInst)
                }
                if !finalReport.canSafelyEnter {
                    await forceStopContainerWhenIPNotPassed(
                        for: instanceName,
                        toastMessage: "IP 检测未通过（\(finalReport.score)分 · \(finalReport.displayActualRegionName)）：已确保容器处于关闭断联状态",
                        style: .warning
                    )
                }
                return finalReport
            }
        }

        await forceStopContainerWhenIPNotPassed(for: instanceName, toastMessage: "IP 质量检测执行失败，已自动关闭容器，请检查节点连通性或本地代理状态", style: .error)
        return nil
    }

    /// 任何未通过 IP 检测的场景都必须强制停掉容器并关闭已打开的隔离桌面窗口
    func forceStopContainerWhenIPNotPassed(for instanceName: String, toastMessage: String, style: ToastStyle) async {
        stopRuntimeExitWatchdog(for: instanceName)
        if let inst = instances.first(where: { $0.name == instanceName }) {
            let proj = inst.composeProjectName
            let runningNow = dockerInfo.isRunning ? await hasRunningProjectContainers(projectName: proj) : false
            if runningNow || inst.isRunning || inst.workspaceMode == .embeddedDesktop {
                await stopInstance(inst, silent: true)
            }
        }
        showToast(toastMessage, style: style)
    }

    /// 保存 IP 检测报告（注意：仅在真正进入隔离桌面时才锁定 LOCKED_COUNTRY，配置页测 IP 绝不提前锁死地区！）
    func saveReport(_ report: IPQualityReport, for instanceName: String, auditedFingerprint: String) {
        guard let idx = instances.firstIndex(where: { $0.name == instanceName }) else { return }
        // 若检测耗时期间用户已切换了其他节点，丢弃陈旧节点的检测结果，杜绝分数张冠李戴
        guard instances[idx].currentNodeFingerprint == auditedFingerprint else { return }

        var aligned = report
        let currentTarget = instances[idx].targetCountry
        if aligned.expected_country.uppercased() != currentTarget.uppercased() {
            aligned = Self.realignedReport(aligned, forTargetCountry: currentTarget)
        }
        bumpMutationEpoch(for: instanceName)
        instances[idx].ipReport = aligned
        instances[idx].ipReportNodeFingerprint = auditedFingerprint
        instances[idx].ipReportAuditedAt = Date()
    }
}
