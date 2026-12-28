import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Root Window (Apple HIG Split-View + Onboarding Gate)

struct MainWindowView: View {
    @ObservedObject var engine: EngineController
    @Environment(\.openWindow) private var openWindow
    @State private var showingNewInstanceSheet = false

    var body: some View {
        NavigationSplitView {
            SidebarView(engine: engine, showingNewInstanceSheet: $showingNewInstanceSheet)
                .navigationSplitViewColumnWidth(min: 215, ideal: 242, max: 290)
        } detail: {
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    if let warning = engine.localFilesWarning {
                        LocalFilesWarningBanner(text: warning, engine: engine, showRecoveryActions: engine.localFilesWarningIsProtectedDir)
                    }
                    if let mismatch = engine.mountMismatchWarning {
                        MountMismatchBanner(text: mismatch)
                    }
                    detailContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if engine.showConsole {
                        Divider()
                        ConsoleDrawerView(engine: engine)
                            .frame(minHeight: 150, idealHeight: 210, maxHeight: 300)
                    }
                }

                if let toast = engine.toastItem {
                    ToastBanner(item: toast)
                        .padding(.bottom, engine.showConsole ? 226 : 20)
                }
            }
            .frame(minWidth: 680, minHeight: 580)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    engine.showAntiBanPledgeSheet = true
                } label: {
                    Label("防封与免责", systemImage: "checkmark.shield")
                }
                .labelStyle(.titleAndIcon)
                .help("查看免责声明、四条防封铁律与订阅全流程规范")

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        engine.showConsole.toggle()
                    }
                } label: {
                    Label("控制台", systemImage: engine.showConsole ? "terminal.fill" : "terminal")
                }
                .labelStyle(.titleAndIcon)
                .help("显示或隐藏运行日志 (⌘J)")

                Menu {
                    Button {
                        showingNewInstanceSheet = true
                    } label: {
                        Label("新建多账号隔离桌面", systemImage: "plus.circle")
                    }

                    Divider()

                    Toggle(isOn: Binding(
                        get: { engine.developerMode },
                        set: { engine.setDeveloperMode($0) }
                    )) {
                        Label("开发者模式（跳过 Docker 依赖）", systemImage: "wrench.and.screwdriver")
                    }

                    if engine.developerMode {
                        Button {
                            openWindow(id: "developer-test")
                        } label: {
                            Label("打开开发者测试窗口 (⇧⌘D)", systemImage: "hammer")
                        }
                    }
                } label: {
                    Label(engine.developerMode ? "开发模式" : "更多", systemImage: engine.developerMode ? "wrench.and.screwdriver.fill" : "ellipsis.circle")
                }
                .help("新建多开实例与开发调试入口")
            }
        }
        .sheet(isPresented: $engine.showAntiBanPledgeSheet) {
            AntiBanPledgeOnboardingSheet(engine: engine)
                .interactiveDismissDisabled(!engine.hasConfirmedAntiBanPledge)
        }
        .sheet(isPresented: $showingNewInstanceSheet) {
            NewInstanceSheet(engine: engine)
        }
        .onChange(of: engine.pendingDesktopWindowRequest) { _, req in
            guard let req else { return }
            openWindow(id: "isolated-desktop", value: req.instanceName)
            engine.pendingDesktopWindowRequest = nil
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch engine.selection {
        case .instance(let name):
            if let inst = engine.instances.first(where: { $0.name == name }) ?? engine.instances.first {
                InstanceRootView(engine: engine, instance: inst)
                    .id(inst.name)
            } else {
                ContentUnavailablePlaceholder()
            }
        case .antiBanGuide:
            AntiBanGuideDetailView(engine: engine)
        case .dockerEngine:
            DockerEngineDetailView(engine: engine)
        }
    }
}

// MARK: - Instance Root Switcher (Main Window stays on Launchpad; Desktop opens in Independent Window)

struct InstanceRootView: View {
    @ObservedObject var engine: EngineController
    let instance: CageInstance

    var body: some View {
        InstanceLaunchpadView(engine: engine, instance: instance)
    }
}

// MARK: - Mode A: Streamlined 3-Step Pre-Flight Launchpad

struct InstanceLaunchpadView: View {
    @ObservedObject var engine: EngineController
    let instance: CageInstance

    @State private var connectionMode: ConnectionMode = .directNode
    @State private var nodeURIInput: String = ""
    @State private var gatewayHost: String = "127.0.0.1"
    @State private var gatewayPort: String = "7890"
    @State private var nodeErrorText: String?

    @State private var showingFullReportSheet = false
    @State private var showingAdvancedSheet = false
    @State private var showingManualNodeSheet = false
    @State private var manualPrefillServer = ""
    @State private var showingClearNodesConfirm = false
    @State private var showingStopContainerConfirm = false
    @State private var showingLowScoreEnterConfirm = false
    @State private var nodeSearchText: String = ""
    @State private var pendingCrossRegionAlert: CrossRegionWarningContext?
    @State private var lastSyncedInstanceName: String = ""
    @State private var lastSyncedNodeMode: String = ""

    private var lockedRegionInfo: TargetRegion? {
        guard !instance.lockedCountry.isEmpty else { return nil }
        return TargetRegion.region(for: instance.lockedCountry)
    }

    private func requestRegionChange(to reg: TargetRegion) {
        if let locked = lockedRegionInfo,
           locked.code.uppercased() != reg.code.uppercased() {
            pendingCrossRegionAlert = CrossRegionWarningContext(
                mode: .switchRegion(target: reg),
                fromRegionName: locked.name,
                toRegionName: reg.name,
                exitIP: instance.ipReport?.displayExitIP
            )
            return
        }
        Task { await engine.setTargetRegion(instanceName: instance.name, countryCode: reg.code) }
    }

    private let regionColumns = [
        GridItem(.adaptive(minimum: 124, maximum: 168), spacing: 10)
    ]

    private var filteredNodes: [ImportedNode] {
        let q = nodeSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return instance.importedNodes }
        return instance.importedNodes.filter {
            $0.displayName.lowercased().contains(q)
                || $0.server.lowercased().contains(q)
                || $0.protocol_label.lowercased().contains(q)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // Top Header (Calm, Breathable)
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 10) {
                            Text(instance.displayTitle)
                                .font(.system(size: 22, weight: .bold))
                            if engine.isAuditing(instance.name) {
                                StatusBadge(title: "测试连接中…", color: CSColor.warn)
                            } else if instance.isRunning && instance.workspaceMode == .embeddedDesktop {
                                StatusBadge(title: "已连接（桌面使用中）", color: CSColor.good)
                            } else if instance.isRunning {
                                StatusBadge(title: "后台容器未断开", color: CSColor.warn)
                            } else {
                                StatusBadge(title: "已确认断联（无节点连接）", color: .secondary)
                            }
                            if engine.developerMode {
                                StatusBadge(title: "开发者模式", color: CSColor.warn)
                            }
                        }
                        Text("选择目标地区与独享节点，核对出口 IP 后即可一键进入隔离桌面")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 12)

                    HStack(spacing: 8) {
                        if engine.developerMode {
                            Button {
                                engine.enterSandboxDesktopPreview(for: instance.name)
                            } label: {
                                Label("预览桌面", systemImage: "play.desktopcomputer")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                        }

                        if instance.isRunning {
                            Button(instance.workspaceMode == .embeddedDesktop ? "停止容器" : "立即断联") {
                                if instance.workspaceMode == .embeddedDesktop {
                                    showingStopContainerConfirm = true
                                } else {
                                    Task { await engine.ensureDisconnectedIfIdle(for: instance.name, silent: false) }
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(engine.isBusy)
                        }

                        Button {
                            showingAdvancedSheet = true
                        } label: {
                            Label("高级设置", systemImage: "gearshape")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.bottom, 2)

                // Runtime Kill-Switch Alert Banner (Visible when network disconnect or exit IP jump auto-stopped the container)
                if let ksAlert = engine.runtimeKillSwitchAlertByInstance[instance.name] {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "bolt.shield.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(CSColor.danger)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("安全熔断已自动关闭容器")
                                .font(.callout.weight(.bold))
                                .foregroundStyle(CSColor.danger)
                            Text(ksAlert)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Button("知道了") {
                            engine.runtimeKillSwitchAlertByInstance.removeValue(forKey: instance.name)
                        }
                        .controlSize(.small)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(CSColor.danger.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(CSColor.danger.opacity(0.32), lineWidth: 1)
                    )
                }

                // Container Engine Download / Scan Guidance (Visible when OrbStack/Docker is not installed or not running)
                if engine.hasCheckedDocker && !engine.developerMode && (!engine.dockerInfo.isInstalled || !engine.dockerInfo.isRunning) {
                    ContainerEngineOnboardingCard(engine: engine)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                // Determinate Build & Launch Progress Bar Card (Visible only for the building instance)
                if engine.buildStage.isActive && (engine.buildingInstanceName == nil || engine.buildingInstanceName == instance.name) {
                    BuildProgressCard(engine: engine)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                // STEP 1: Target Region Selection (Compact 2-Row Airy Grid)
                StepCard(
                    stepNumber: "1",
                    title: "选择目标地区",
                    subtitle: lockedRegionInfo.map {
                        "此桌面已锁定归属地「\($0.name)」· 跨国家/地区请新建独立桌面 · 时区：\(instance.targetRegionInfo.defaultTZ)"
                    } ?? "进入桌面后自动对齐该地区时区与语言 · 当前：\(instance.targetRegionInfo.defaultTZ)（\(instance.targetRegionInfo.tagNote)）"
                ) {
                    LazyVGrid(columns: regionColumns, spacing: 10) {
                        ForEach(TargetRegion.supportedRegions) { reg in
                            let selected = instance.targetCountry.uppercased() == reg.code
                            let isLockedHere = !instance.lockedCountry.isEmpty && instance.lockedCountry.uppercased() == reg.code
                            Button {
                                requestRegionChange(to: reg)
                            } label: {
                                HStack(spacing: 7) {
                                    if !reg.flag.isEmpty {
                                        Text(reg.flag)
                                            .font(.system(size: 16))
                                    }
                                    Text(reg.name)
                                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                                        .foregroundStyle(selected ? CSColor.brandAccent : .primary)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                    if isLockedHere {
                                        Image(systemName: "lock.fill")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(selected ? CSColor.brandAccent : .secondary)
                                            .help("该隔离桌面已锁定此归属地")
                                    }
                                    if selected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 13))
                                            .foregroundStyle(CSColor.brandAccent)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(
                                    selected ? CSColor.brandAccentSoft : CSColor.subtleFill,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(
                                            selected ? CSColor.brandAccent.opacity(0.65) : CSColor.hairlineBorder,
                                            lineWidth: selected ? 1.25 : 0.75
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(engine.isBusy || engine.isVerifying(instance.name))
                        }
                    }
                }

                // STEP 2: Container Direct Node & Subscription Importer + Interactive Node Picker
                StepCard(
                    stepNumber: "2",
                    title: "导入并选择节点",
                    subtitle: "支持节点链接、订阅 URL、Base64 或 Clash 配置，点击行选中节点"
                ) {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(alignment: .center, spacing: 12) {
                            Picker("连接方式", selection: $connectionMode) {
                                ForEach(ConnectionMode.allCases) { m in
                                    Text(m.title).tag(m)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: 380)

                            Spacer(minLength: 8)

                            if connectionMode == .directNode && instance.nodeSummary.isConfigured {
                                let isLiveConnected = instance.isRunning && instance.workspaceMode == .embeddedDesktop
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(engine.isAuditing(instance.name) ? CSColor.warn : (isLiveConnected ? CSColor.good : Color.secondary.opacity(0.45)))
                                        .frame(width: 7, height: 7)
                                    Text(instance.nodeSummary.protocol_label)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(instance.nodeSummary.endpointText)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    if !isLiveConnected && !engine.isAuditing(instance.name) {
                                        Text("· 已断联")
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(CSColor.subtleFill, in: Capsule())
                            }
                        }

                        if connectionMode == .directNode {
                            // Row 1: Clean Import Input + Primary CTA
                            HStack(spacing: 10) {
                                TextField("粘贴节点链接、多行节点、订阅 URL 或 Clash 配置…", text: $nodeURIInput)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(.callout, design: .monospaced))
                                    .onSubmit {
                                        if !nodeURIInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !engine.isBusy {
                                            importPastedNodes()
                                        }
                                    }

                                Button {
                                    if nodeURIInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                       let clip = NSPasteboard.general.string(forType: .string),
                                       !clip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        nodeURIInput = clip.trimmingCharacters(in: .whitespacesAndNewlines)
                                    }
                                    importPastedNodes()
                                } label: {
                                    Label(nodeURIInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "粘贴并导入" : "立即导入", systemImage: "doc.on.clipboard")
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(CSColor.brandAccent)
                                .disabled(engine.isBusy)
                            }

                            // Row 2: Secondary Import Methods (Airy, Uncrowded)
                            HStack(spacing: 10) {
                                Button {
                                    let panel = NSOpenPanel()
                                    panel.canChooseFiles = true
                                    panel.canChooseDirectories = false
                                    panel.allowsMultipleSelection = false
                                    if panel.runModal() == .OK, let url = panel.url {
                                        nodeErrorText = nil
                                        Task {
                                            let res = await engine.importNodesFromFile(instanceName: instance.name, fileURL: url)
                                            if case .failure(let err) = res { nodeErrorText = err.localizedDescription }
                                        }
                                    }
                                } label: {
                                    Label("从文件导入…", systemImage: "doc.badge.plus")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(engine.isBusy)

                                Button {
                                    manualPrefillServer = nodeURIInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                    showingManualNodeSheet = true
                                } label: {
                                    Label("手动填写参数", systemImage: "slider.horizontal.3")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(engine.isBusy)

                                Spacer()
                            }

                            if let err = nodeErrorText {
                                Label(err, systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .foregroundStyle(CSColor.danger)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(CSColor.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }

                            // Imported Node List
                            if !instance.importedNodes.isEmpty {
                                Divider()
                                    .overlay(CSColor.hairlineBorder)

                                VStack(alignment: .leading, spacing: 10) {
                                    HStack(spacing: 10) {
                                        Text("节点列表（\(instance.importedNodes.count)）")
                                            .font(.callout.weight(.semibold))
                                            .foregroundStyle(.primary)

                                        if instance.importedNodes.count > 8 {
                                            TextField("筛选节点名称或地址…", text: $nodeSearchText)
                                                .textFieldStyle(.roundedBorder)
                                                .controlSize(.small)
                                                .frame(maxWidth: 210)
                                        }

                                        Spacer()

                                        Button {
                                            Task { await engine.pingImportedNodes(instanceName: instance.name) }
                                        } label: {
                                            Label("测延迟", systemImage: "speedometer")
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .disabled(engine.isBusy)

                                        Button("清空", role: .destructive) {
                                            showingClearNodesConfirm = true
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    }

                                    ScrollView {
                                        LazyVStack(spacing: 7) {
                                            ForEach(filteredNodes) { node in
                                                let isSelected = (instance.selectedNodeID == node.id)
                                                HStack(spacing: 12) {
                                                    Button {
                                                        Task {
                                                            _ = await engine.selectNode(instanceName: instance.name, nodeID: node.id, autoTest: false)
                                                        }
                                                    } label: {
                                                        HStack(spacing: 10) {
                                                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                                                .font(.system(size: 14))
                                                                .foregroundStyle(isSelected ? CSColor.brandAccent : .secondary.opacity(0.6))

                                                            VStack(alignment: .leading, spacing: 3) {
                                                                Text(node.displayName)
                                                                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                                                                    .foregroundStyle(.primary)
                                                                    .lineLimit(1)
                                                                HStack(spacing: 8) {
                                                                    Text(node.protocol_label)
                                                                        .font(.caption2.weight(.medium))
                                                                        .foregroundStyle(CSColor.brandAccent)
                                                                    Text(node.endpointText)
                                                                        .font(.caption2.monospaced())
                                                                        .foregroundStyle(.secondary)
                                                                        .lineLimit(1)
                                                                        .truncationMode(.middle)
                                                                }
                                                            }
                                                            Spacer(minLength: 8)
                                                        }
                                                        .contentShape(Rectangle())
                                                    }
                                                    .buttonStyle(.plain)

                                                    if let lat = node.latency_ms {
                                                        if lat < 0 {
                                                            Text("超时")
                                                                .font(.caption2.weight(.semibold))
                                                                .foregroundStyle(CSColor.danger)
                                                                .padding(.horizontal, 7)
                                                                .padding(.vertical, 3)
                                                                .background(CSColor.danger.opacity(0.10), in: Capsule())
                                                        } else {
                                                            Text("\(Int(lat)) ms")
                                                                .font(.caption2.monospacedDigit().weight(.semibold))
                                                                .foregroundStyle(lat < 200 ? CSColor.good : .secondary)
                                                                .padding(.horizontal, 7)
                                                                .padding(.vertical, 3)
                                                                .background(CSColor.subtleFill, in: Capsule())
                                                        }
                                                    }

                                                    Button("测 IP") {
                                                        Task {
                                                            _ = await engine.selectNode(instanceName: instance.name, nodeID: node.id, autoTest: true)
                                                        }
                                                    }
                                                    .controlSize(.small)
                                                    .buttonStyle(.bordered)
                                                    .disabled(engine.isBusy)
                                                }
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 9)
                                                .background(
                                                    isSelected ? CSColor.brandAccentSoft : Color.primary.opacity(0.025),
                                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                )
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                        .strokeBorder(
                                                            isSelected ? CSColor.brandAccent.opacity(0.55) : CSColor.hairlineBorder,
                                                            lineWidth: isSelected ? 1.2 : 0.75
                                                        )
                                                )
                                                .contextMenu {
                                                    Button("选中并测 IP") {
                                                        Task {
                                                            _ = await engine.selectNode(instanceName: instance.name, nodeID: node.id, autoTest: true)
                                                        }
                                                    }
                                                    .disabled(engine.isBusy)

                                                    Divider()

                                                    Button("删除此节点", role: .destructive) {
                                                        Task {
                                                            await engine.removeImportedNode(instanceName: instance.name, nodeID: node.id)
                                                        }
                                                    }
                                                    .disabled(engine.isBusy)
                                                }
                                            }
                                        }
                                    }
                                    .frame(maxHeight: 220)
                                }
                            }
                        } else {
                            HStack(spacing: 10) {
                                TextField("网关地址", text: $gatewayHost)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 160)
                                TextField("端口", text: $gatewayPort)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 90)
                                Button("自动检测端口") {
                                    Task {
                                        if let p = await engine.autoDetectLocalMacProxyPort() {
                                            gatewayHost = "127.0.0.1"
                                            gatewayPort = "\(p)"
                                            _ = await engine.applyLocalGateway(instanceName: instance.name, host: gatewayHost, port: p, enableShield: true)
                                        } else {
                                            engine.showToast("未检测到本机运行中的代理端口", style: .warning)
                                        }
                                    }
                                }
                                .buttonStyle(.bordered)
                                .disabled(engine.isBusy)
                                Button("应用并检测 IP") {
                                    Task {
                                        _ = await engine.applyLocalGateway(instanceName: instance.name, host: gatewayHost, port: Int(gatewayPort) ?? 7890, enableShield: true)
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(CSColor.brandAccent)
                                .disabled(engine.isBusy)
                            }
                        }
                    }
                }

                // STEP 3: Pre-Entry 3-Stage IP Quality Score, Region Cross-Check
                StepCard(
                    stepNumber: "3",
                    title: "IP 质量与地区核对",
                    subtitle: "三阶段检测归属地、风险标记与防泄露（高延迟仅作参考，不扣分）"
                ) {
                    VStack(alignment: .leading, spacing: 16) {
                        if let rep = instance.ipReport {
                            ipReportSummaryView(rep)
                        } else {
                            HStack(spacing: 14) {
                                Image(systemName: "waveform.path.ecg.rectangle")
                                    .font(.system(size: 26))
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(engine.isAuditing(instance.name) ? "正在真实隔离隧道内执行三阶段 IP 检测…" : "尚未检测当前节点")
                                        .font(.callout.weight(.medium))
                                    Text("点击下方按钮核对出口 IP 与目标地区（\(instance.targetRegionInfo.name)），通过后即可从底部进入隔离桌面。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 8)
                        }

                        Divider()
                            .overlay(CSColor.hairlineBorder)

                        // Action Bar
                        HStack(spacing: 10) {
                            let hasPassed = engine.hasPassedAuditRecord(for: instance)
                            Button {
                                Task { _ = await engine.runThreeStageIPAudit(for: instance, forceFull: false) }
                            } label: {
                                Label(
                                    hasPassed
                                        ? "快速简单测试"
                                        : (instance.ipReport == nil ? "运行完整 IP 检测" : "重新检测"),
                                    systemImage: hasPassed ? "bolt.shield" : "network.badge.shield.half.filled"
                                )
                            }
                            .buttonStyle(.bordered)
                            .disabled(engine.isBusy || !instance.nodeSummary.isConfigured)

                            if hasPassed {
                                Button {
                                    Task { _ = await engine.runThreeStageIPAudit(for: instance, forceFull: true) }
                                } label: {
                                    Label("完整三阶段重测", systemImage: "arrow.triangle.2.circlepath")
                                }
                                .buttonStyle(.bordered)
                                .disabled(engine.isBusy || !instance.nodeSummary.isConfigured)
                            }

                            if instance.ipReport != nil {
                                Button {
                                    showingFullReportSheet = true
                                } label: {
                                    Label("完整报告", systemImage: "doc.richtext")
                                }
                                .buttonStyle(.bordered)
                            }

                            Spacer()

                            if hasPassed && !engine.isBusy {
                                StatusBadge(title: "同节点已认证 · 自动快速复检", color: CSColor.good)
                            }

                            if engine.isBusy {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text(engine.busyTitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
        }
        .background(CSColor.porcelainSurface)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Divider()
                    .overlay(CSColor.hairlineBorder)
                HStack(spacing: 14) {
                    HStack(spacing: 8) {
                        RegionBadgeView(region: instance.targetRegionInfo, compact: true)
                        if let rep = instance.ipReport {
                            Text(rep.displayExitIP)
                                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            CSScorePill(score: rep.score, compact: true)
                            Text(!rep.exitMeasured ? "出口未测出" : (rep.region_matched ? "地区一致" : "地区不一致"))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(!rep.exitMeasured ? CSColor.warn : (rep.region_matched ? CSColor.good : CSColor.warn))
                        } else if instance.nodeSummary.isConfigured {
                            Text("\(instance.nodeSummary.protocol_label) · 待检测 IP")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(connectionMode == .localGateway ? "请先配置代理网关" : "请先导入并选择节点")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 12)
                    primaryEnterButton
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 14)
                .background(CSColor.controlBarSurface)
            }
        }
        .confirmationDialog(
            "确定清空已导入的 \(instance.importedNodes.count) 个节点？",
            isPresented: $showingClearNodesConfirm,
            titleVisibility: .visible
        ) {
            Button("清空节点列表", role: .destructive) {
                Task { await engine.clearImportedNodes(instanceName: instance.name) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清空后需要重新粘贴订阅链接或节点文本才能恢复列表。")
        }
        .confirmationDialog(
            "确定停止当前运行的隔离容器？",
            isPresented: $showingStopContainerConfirm,
            titleVisibility: .visible
        ) {
            Button("停止容器", role: .destructive) {
                Task { await engine.stopInstance(instance) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("停止后桌面中未保存的内容可能会丢失，已保存在 MacDrop 或容器磁盘的文件不会丢失。")
        }
        .confirmationDialog(
            "当前节点评分较低或存在泄露风险，确认仍要进入隔离桌面？",
            isPresented: $showingLowScoreEnterConfirm,
            titleVisibility: .visible
        ) {
            Button("自行承担风险，仍进入桌面", role: .destructive) {
                Task { await engine.verifyAndEnterDesktop(instance, forceOverrideLowScore: true) }
            }
            Button("取消（建议更换纯净独享节点）", role: .cancel) {}
        } message: {
            Text("实测该节点存在高风险标记或低分异常，登录主力账号可能触发风控。建议优先更换纯净独享海外节点后再进入。")
        }
        .onAppear(perform: syncInputs)
        .onChange(of: instance) { _, _ in syncInputs() }
        .sheet(isPresented: $showingFullReportSheet) {
            if let rep = instance.ipReport {
                FullIPReportSheet(report: rep, onClose: { showingFullReportSheet = false })
            }
        }
        .sheet(isPresented: $showingAdvancedSheet) {
            AdvancedSettingsSheet(engine: engine, instance: instance)
        }
        .sheet(isPresented: $showingManualNodeSheet) {
            ManualNodeCompleteSheet(engine: engine, instanceName: instance.name, prefillServer: manualPrefillServer)
        }
        .sheet(item: $pendingCrossRegionAlert) { ctx in
            CrossRegionDisclaimerSheet(
                context: ctx,
                onCancel: { pendingCrossRegionAlert = nil },
                onConfirmProceed: {
                    let action = ctx.mode
                    pendingCrossRegionAlert = nil
                    switch action {
                    case .switchRegion(let target):
                        Task { await engine.setTargetRegion(instanceName: instance.name, countryCode: target.code, forceUnlockCrossRegion: true) }
                    case .enterDesktop:
                        Task { await engine.verifyAndEnterDesktop(instance, forceOverrideMismatch: true) }
                    }
                }
            )
        }
    }

    private func syncInputs() {
        let switchedInstance = (lastSyncedInstanceName != instance.name)
        let modeChanged = (lastSyncedNodeMode != instance.nodeSummary.mode)
        if switchedInstance || modeChanged {
            connectionMode = instance.nodeSummary.mode == "local_gateway" ? .localGateway : .directNode
            lastSyncedInstanceName = instance.name
            lastSyncedNodeMode = instance.nodeSummary.mode
        }
        // 仅在没有节点列表且输入框为空时才回填历史单条直连 URI，杜绝导入节点后反复被旧 URI 塞满输入框
        if instance.importedNodes.isEmpty && nodeURIInput.isEmpty {
            let trimmed = instance.directNodeURI.trimmingCharacters(in: .whitespacesAndNewlines)
            let validSchemes = ["vless://", "vmess://", "trojan://", "ss://", "ssr://", "hy2://", "hysteria2://", "tuic://", "socks5://"]
            if validSchemes.contains(where: { trimmed.lowercased().hasPrefix($0) }) {
                nodeURIInput = trimmed
            }
        }
        if instance.nodeSummary.mode == "local_gateway" {
            gatewayHost = instance.nodeSummary.server == "host.docker.internal" ? "127.0.0.1" : instance.nodeSummary.server
            gatewayPort = "\(instance.nodeSummary.server_port > 0 ? instance.nodeSummary.server_port : 7890)"
        }
    }

    private func importPastedNodes() {
        nodeErrorText = nil
        Task {
            let res = await engine.importNodes(instanceName: instance.name, rawText: nodeURIInput)
            if case .failure(let err) = res {
                let msg = err.localizedDescription
                if let range = msg.range(of: "BARE_DOMAIN:") {
                    let domain = String(msg[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    manualPrefillServer = domain
                    showingManualNodeSheet = true
                    nodeErrorText = "已识别到纯域名「\(domain)」，本机代理配置未自动匹配到密码/端口，请在弹出窗口中补齐参数（或直接导入 Clash 配置文件）。"
                } else if msg.contains("未识别") || msg.contains("无法") || msg.contains("解析") || msg.contains("未找到") {
                    nodeErrorText = "没有识别出可用节点：输入的内容不是有效的节点链接、订阅或 Clash 配置。请检查后重试。（\(msg)）"
                } else {
                    nodeErrorText = msg
                }
            } else {
                nodeURIInput = ""
            }
        }
    }

    @ViewBuilder
    private var primaryEnterButton: some View {
        primaryEnterButtonContent
            .disabled(engine.isBusy)
    }

    @ViewBuilder
    private var primaryEnterButtonContent: some View {
        if instance.workspaceMode == .embeddedDesktop && (instance.isRunning || instance.isMockSandboxDesktop) {
            Button {
                engine.pendingDesktopWindowRequest = DesktopWindowRequest(instanceName: instance.name)
            } label: {
                Label("切换至隔离桌面窗口", systemImage: "macwindow.on.rectangle")
                    .fontWeight(.semibold)
            }
            .buttonStyle(.borderedProminent)
            .tint(CSColor.good)
            .controlSize(.large)
            .keyboardShortcut("r", modifiers: [.command])
        } else if engine.developerMode {
            Button {
                Task { await engine.verifyAndEnterDesktop(instance, forceOverrideMismatch: true) }
            } label: {
                if engine.isVerifyingEntry {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在进入测试桌面…").fontWeight(.semibold)
                    }
                } else {
                    Label("进入测试桌面", systemImage: "play.desktopcomputer")
                        .fontWeight(.semibold)
                }
            }
            .disabled(engine.isVerifyingEntry)
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.large)
            .keyboardShortcut("r", modifiers: [.command])
        } else if let rep = instance.ipReport {
            if rep.isHardBlocked {
                Button {} label: {
                    if !rep.exitMeasured {
                        Label("出口未测出，暂不可进入", systemImage: "hand.raised.fill")
                    } else {
                        Label("高危地区已阻断进入", systemImage: "hand.raised.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)
                .disabled(true)
            } else if !rep.region_matched {
                HStack(spacing: 10) {
                    if let exactTarget = TargetRegion.exactRegion(for: rep.actual_country) {
                        Button("切换为 \(exactTarget.name)") {
                            requestRegionChange(to: exactTarget)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }

                    Button {
                        let baseRegion = lockedRegionInfo ?? instance.targetRegionInfo
                        pendingCrossRegionAlert = CrossRegionWarningContext(
                            mode: .enterDesktop,
                            fromRegionName: baseRegion.name,
                            toRegionName: rep.displayActualRegionName,
                            exitIP: rep.displayExitIP
                        )
                    } label: {
                        if engine.isVerifying(instance.name) {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("正在进入…").fontWeight(.semibold)
                            }
                        } else {
                            Label("仍进入桌面", systemImage: "exclamationmark.triangle")
                        }
                    }
                    .disabled(engine.isVerifying(instance.name))
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            } else {
                let isRiskyScore = (rep.score < 70 || rep.hasCriticalLeak)
                Button {
                    if let locked = lockedRegionInfo,
                       !rep.actual_country.isEmpty,
                       rep.actual_country.uppercased() != locked.code.uppercased() {
                        pendingCrossRegionAlert = CrossRegionWarningContext(
                            mode: .enterDesktop,
                            fromRegionName: locked.name,
                            toRegionName: rep.displayActualRegionName,
                            exitIP: rep.displayExitIP
                        )
                    } else if isRiskyScore {
                        showingLowScoreEnterConfirm = true
                    } else {
                        Task { await engine.verifyAndEnterDesktop(instance) }
                    }
                } label: {
                    if engine.isVerifying(instance.name) {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("正在进入隔离桌面…").fontWeight(.semibold)
                        }
                    } else if isRiskyScore {
                        Label("低分/风险提示 · 仍进入桌面", systemImage: "exclamationmark.triangle.fill")
                            .fontWeight(.semibold)
                    } else {
                        Label("进入隔离桌面", systemImage: "arrow.right.circle.fill")
                            .fontWeight(.semibold)
                    }
                }
                .disabled(engine.isVerifying(instance.name))
                .buttonStyle(.borderedProminent)
                .tint(isRiskyScore ? CSColor.warn : CSColor.brandAccent)
                .controlSize(.large)
                .keyboardShortcut("r", modifiers: [.command])
            }
        } else {
            Button {} label: {
                Label("请先检测 IP 后进入", systemImage: "shield.lefthalf.filled.badge.checkmark")
                    .fontWeight(.semibold)
            }
            .buttonStyle(.borderedProminent)
            .tint(CSColor.brandAccent)
            .controlSize(.large)
            .disabled(true)
            .keyboardShortcut("r", modifiers: [.command])
        }
    }

    @ViewBuilder
    private func ipReportSummaryView(_ rep: IPQualityReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Top Score & Region Match Banner
            HStack(spacing: 16) {
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(0.08), lineWidth: 6)
                        .frame(width: 64, height: 64)
                    Circle()
                        .trim(from: 0, to: CGFloat(rep.score) / 100.0)
                        .stroke(scoreColor(rep.score), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 64, height: 64)
                    VStack(spacing: 0) {
                        Text("\(rep.score)")
                            .font(.title3.weight(.bold).monospacedDigit())
                        Text("分")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        StatusBadge(
                            title: rep.displayRegionMatchBadge,
                            color: rep.region_matched ? .green : .red
                        )
                        StatusBadge(title: rep.displayRiskLevel, color: rep.riskSourcesUnavailable ? .orange : scoreColor(rep.score))
                    }

                    StatusBadge(
                        title: rep.ip_type_label ?? (rep.meets_native_residential ? "原生家宽达标" : "商业机房 / 非家宽"),
                        color: (rep.ip_type_label?.contains("家宽") == true || rep.meets_native_residential) ? .green : .orange
                    )

                    Text(rep.displayExitSummaryLine)
                        .font(.callout.weight(.medium))

                    Text("ASN：\(rep.asn ?? "未知") · 网段：\(rep.prefix ?? "未知") · \(rep.speedSummaryText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !rep.displayAnomalies.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(rep.displayAnomalies, id: \.self) { item in
                        Label(item, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(rep.isHardBlocked || !rep.region_matched ? .red : .orange)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            Text(rep.displayConclusion)
                .font(.caption)
                .foregroundStyle(rep.riskSourcesUnavailable ? CSColor.warn : .primary)

            // Mandatory User-Specified Disclaimer Banner
            HStack(spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(.orange)
                Text(rep.disclaimer)
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func scoreColor(_ s: Int) -> Color {
        if s >= 85 { return .green }
        if s >= 70 { return .orange }
        return .red
    }
}

// MARK: - Mode B: Seamless Embedded Isolated Desktop Workspace (0 Password Popups!)
