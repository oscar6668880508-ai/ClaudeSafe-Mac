import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Independent Isolated Desktop Window Container

struct IsolatedDesktopWindowContainer: View {
    @ObservedObject var engine: EngineController
    let instanceName: String?
    @Environment(\.dismiss) private var dismissWindow

    private var instance: CageInstance? {
        guard let name = instanceName else { return nil }
        return engine.instances.first(where: { $0.name == name })
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if let inst = instance, inst.workspaceMode == .embeddedDesktop {
                    EmbeddedDesktopWorkspaceView(engine: engine, instance: inst)
                        .navigationTitle("ClaudeSafe · \(inst.displayTitle)")
                        .onDisappear {
                            engine.exitEmbeddedDesktopView(for: inst.name)
                        }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "desktopcomputer")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("当前没有活跃的隔离桌面会话，请您从主配置窗口核对 IP 后进入。")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onAppear {
                        // 若为 macOS 重启时自动恢复的幽灵空窗口，直接自动关闭，避免报错页停留
                        DispatchQueue.main.async {
                            dismissWindow()
                        }
                    }
                }
            }

            if let toast = engine.toastItem {
                ToastBanner(item: toast)
                    .padding(.bottom, 20)
            }
        }
        .frame(minWidth: 920, minHeight: 620)
        .onChange(of: engine.pendingCloseDesktopInstanceName) { _, target in
            guard let target, target == instanceName else { return }
            engine.pendingCloseDesktopInstanceName = nil
            dismissWindow()
        }
    }
}

// MARK: - Embedded Desktop Workspace (Refined Native macOS Light Chrome)

struct EmbeddedDesktopWorkspaceView: View {
    @ObservedObject var engine: EngineController
    let instance: CageInstance
    @Environment(\.dismiss) private var dismissWindow
    @Environment(\.openWindow) private var openWindow

    @State private var showingReportPopover = false
    @State private var showingComplianceSheet = false
    @State private var showingFirstTestStageRules = false
    @State private var isFileDropTargeted = false
    @State private var connectionState: DesktopConnectionState = .connecting
    @State private var connectionAttempt = 0
    @State private var viewportSyncToken = UUID()

    private var ipDisplay: String {
        instance.ipReport?.ip ?? instance.desktopURL
    }

    private var timezoneDisplay: String {
        instance.ipReport?.timezone ?? (instance.geoState.timezone.isEmpty ? instance.targetRegionInfo.defaultTZ : instance.geoState.timezone)
    }

    var body: some View {
        VStack(spacing: 0) {
            controlStrip

            Divider()
                .overlay(CSColor.hairlineBorder)

            // Zero-Popup Auto-Fit Embedded Desktop Canvas
            ZStack {
                CSColor.porcelainSurface

                EmbeddedDesktopWebView(
                    url: instance.isMockSandboxDesktop ? nil : URL(string: instance.desktopURL),
                    mockHTML: instance.isMockSandboxDesktop ? engine.mockDesktopHTML(for: instance) : nil,
                    username: instance.webUser,
                    password: instance.webPassword,
                    reloadToken: engine.reloadToken(for: instance.name),
                    viewportSyncToken: viewportSyncToken,
                    onConnectionStateChange: { state in
                        withAnimation(.easeInOut(duration: 0.2)) {
                            connectionState = state
                        }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if case .connecting = connectionState {
                    DesktopConnectingOverlay()
                        .transition(.opacity)
                } else if case .failed(let message) = connectionState {
                    DesktopConnectionErrorView(
                        message: message,
                        onRetry: {
                            connectionState = .connecting
                            engine.reloadDesktopWebView(for: instance.name)
                        },
                        onBack: {
                            engine.exitEmbeddedDesktopView(for: instance.name)
                            openWindow(id: "main")
                            dismissWindow()
                        }
                    )
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if !instance.isMockSandboxDesktop {
                    FileDropCatcherView(isTargeted: $isFileDropTargeted) { urls in
                        Task { await engine.importFilesFromMac(urls, into: instance) }
                    }
                }
            }
            .overlay {
                if isFileDropTargeted {
                    FileDropHintOverlay()
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.16), value: isFileDropTargeted)
            .onAppear {
                connectionAttempt += 1
                // 首次进入隔离桌面测试阶段时展示一次防封规范与订阅流程确认（确认后不再重复弹出）
                if !engine.hasConfirmedTestingStageRules {
                    showingFirstTestStageRules = true
                }
            }
            .onChange(of: showingFirstTestStageRules) { _, isPresented in
                if !isPresented {
                    viewportSyncToken = UUID()
                }
            }
            .onChange(of: showingComplianceSheet) { _, isPresented in
                if !isPresented {
                    viewportSyncToken = UUID()
                }
            }
            .task(id: connectionAttempt) {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                if Task.isCancelled { return }
                if case .connecting = connectionState {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        connectionState = .failed("连接隔离桌面超过 20 秒仍未完成。请确认 OrbStack 与容器正在运行，然后点击重新连接；也可以返回配置检查节点。")
                    }
                }
            }
            .onChange(of: connectionState) { _, newState in
                if case .connecting = newState { connectionAttempt += 1 }
            }
            .onDrop(of: [.fileURL], isTargeted: $isFileDropTargeted) { providers in
                guard !instance.isMockSandboxDesktop else { return false }
                loadDroppedFileURLs(providers) { urls in
                    Task { await engine.importFilesFromMac(urls, into: instance) }
                }
                return true
            }
        }
        .sheet(isPresented: $showingReportPopover) {
            if let rep = instance.ipReport {
                FullIPReportSheet(report: rep, onClose: { showingReportPopover = false })
            }
        }
        .sheet(isPresented: $showingComplianceSheet) {
            AntiBanPledgeOnboardingSheet(engine: engine)
        }
        .sheet(isPresented: $showingFirstTestStageRules) {
            FirstTestStageRulesSheet {
                engine.confirmTestingStageRules()
                showingFirstTestStageRules = false
            }
            .interactiveDismissDisabled(true)
        }
    }

    // MARK: - Unified Porcelain Control Strip (Airy, Single-Line, Progressive Disclosure)

    private var controlStrip: some View {
        HStack(spacing: 10) {
            // Close independent desktop window (container keeps running in background)
            Button {
                engine.exitEmbeddedDesktopView(for: instance.name)
                dismissWindow()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "xmark.circle")
                        .font(.system(size: 11, weight: .semibold))
                    Text("关闭桌面窗口")
                }
            }
            .buttonStyle(CSControlStripButtonStyle())
            .help("关闭独立桌面窗口并自动断开容器网络连接（数据卷完整保留，随时可在主窗口重新进入）")

            // Compact Live Connection Capsule (click to inspect full IP report)
            Button {
                if instance.ipReport != nil {
                    showingReportPopover = true
                }
            } label: {
                HStack(spacing: 7) {
                    Circle()
                        .fill(connectionDotColor)
                        .frame(width: 7, height: 7)

                    Text("目标")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    RegionBadgeView(region: instance.targetRegionInfo, compact: true)
                    if let rep = instance.ipReport, !rep.region_matched, !instance.isMockSandboxDesktop {
                        Text("地区不匹配 · 实测 \(rep.displayActualRegionName)")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(CSColor.danger, in: Capsule())
                            .help("您是在地区不一致的情况下选择「仍进入桌面」的。当前出口实测地区为 \(rep.displayActualRegionName)，与所选目标 \(rep.displayExpectedRegionName) 不一致。")
                    }

                    Text(ipDisplay)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text("·")
                        .foregroundStyle(.tertiary)

                    Text(timezoneDisplay)
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let sc = instance.ipReport?.score {
                        CSScorePill(score: sc, compact: true)
                    }

                    if engine.activeWatchdogInstances.contains(instance.name) {
                        HStack(spacing: 3) {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("IP 守护中")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(CSColor.good)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(CSColor.good.opacity(0.12), in: Capsule())
                        .help("每 15 秒实时监控出口 IP 与网络连通性，网络断连或 IP 突然跳动时立即自动关闭容器并退出桌面")
                    }

                    if instance.isMockSandboxDesktop {
                        Text("沙盒预览 · 模拟数据")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(CSColor.warn)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(CSColor.warn.opacity(0.12), in: Capsule())
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.92), in: Capsule())
                .overlay(Capsule().strokeBorder(CSColor.hairlineBorder, lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .help(instance.ipReport != nil ? "点击查看完整三阶段 IP 质量检测报告" : "当前隔离桌面连接状态")

            Spacer(minLength: 8)

            // High-Frequency Primary Actions (1-click)
            if !instance.isMockSandboxDesktop {
                HStack(spacing: 6) {
                    Button {
                        engine.chooseAndImportFiles(for: instance)
                    } label: {
                        HStack(spacing: 5) {
                            if engine.isFileTransferBusy {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "square.and.arrow.down")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            Text("传入文件")
                        }
                    }
                    .buttonStyle(CSControlStripButtonStyle())
                    .disabled(engine.isFileTransferBusy)
                    .help("选择 Mac 文件传入容器 MacDrop（也可直接拖进下方桌面，零路径泄露）")

                    Button {
                        Task { await engine.exportContainerFiles(for: instance) }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 11.5, weight: .medium))
                            Text("导出文件")
                        }
                    }
                    .buttonStyle(CSControlStripButtonStyle())
                    .disabled(engine.isFileTransferBusy)
                    .help("将容器 MacDrop 中的文件导出到 ~/Downloads/ClaudeSafe-Exports 并在访达打开")
                }
            }

            // 「IP 报告」入口已合并到左侧状态胶囊（点击胶囊查看完整报告），避免重复入口

            // Low-Frequency Utilities (Progressive Disclosure Menu)
            if !instance.isMockSandboxDesktop {
                Menu {
                    Button {
                        Task { await engine.syncNodeGeo(instance) }
                    } label: {
                        Label("重对齐节点时区与语言", systemImage: "clock.arrow.circlepath")
                    }
                    .disabled(engine.isBusy)

                    Button {
                        openWindow(id: "main")
                    } label: {
                        Label("显示主配置窗口", systemImage: "macwindow")
                    }

                    Divider()

                    Button {
                        showingComplianceSheet = true
                    } label: {
                        Label("查看防封核心规范", systemImage: "checkmark.shield")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 26)
                        .background(Color.white.opacity(0.85), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(CSColor.hairlineBorder, lineWidth: 0.75))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("更多桌面操作（重对齐时区、显示主配置窗口、防封规范）")
            }

            // Refresh Canvas
            Button {
                connectionState = .connecting
                engine.reloadDesktopWebView(for: instance.name)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 24)
            }
            .buttonStyle(CSControlStripButtonStyle())
            .help("刷新内嵌桌面画面并重新适配窗口尺寸")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(CSColor.controlBarSurface)
    }

    private var connectionDotColor: Color {
        switch connectionState {
        case .connected: return CSColor.good
        case .connecting: return CSColor.warn
        case .failed: return CSColor.danger
        }
    }
}

// MARK: - Subtle Connecting & Error Overlays (Light Porcelain Surface)

private struct DesktopConnectingOverlay: View {
    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
            Text("正在连接隔离桌面并适配窗口尺寸…")
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .background(
            RoundedRectangle(cornerRadius: CSRadius.lg, style: .continuous)
                .fill(Color.white.opacity(0.90))
                .shadow(color: .black.opacity(0.06), radius: 14, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CSRadius.lg, style: .continuous)
                .strokeBorder(CSColor.hairlineBorder, lineWidth: 0.75)
        )
        .allowsHitTesting(false)
    }
}

private struct DesktopConnectionErrorView: View {
    let message: String
    let onRetry: () -> Void
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 32, weight: .medium))
                .foregroundStyle(CSColor.warn)
            Text("隔离桌面暂时无法连接")
                .font(.headline)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            HStack(spacing: 10) {
                Button("返回配置", action: onBack)
                    .buttonStyle(CSControlStripButtonStyle())
                Button("重新连接", action: onRetry)
                    .buttonStyle(CSControlStripButtonStyle(prominent: true))
            }
            .padding(.top, 4)
        }
        .padding(28)
        .background(
            RoundedRectangle(cornerRadius: CSRadius.lg, style: .continuous)
                .fill(Color.white.opacity(0.95))
                .shadow(color: .black.opacity(0.08), radius: 18, y: 6)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CSRadius.lg, style: .continuous)
                .strokeBorder(CSColor.hairlineBorder, lineWidth: 1)
        )
    }
}

// MARK: - Drag-and-Drop File Transfer Overlay & Catcher

private func loadDroppedFileURLs(_ providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
    let group = DispatchGroup()
    let lock = NSLock()
    var urls: [URL] = []
    for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
        group.enter()
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            var url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let u = item as? URL {
                url = u
            } else if let u = item as? NSURL {
                url = u as URL
            }
            if let url, url.isFileURL {
                lock.lock(); urls.append(url); lock.unlock()
            }
            group.leave()
        }
    }
    group.notify(queue: .main) { completion(urls) }
}

struct FileDropHintOverlay: View {
    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(CSColor.brandAccent.opacity(0.75), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .padding(18)
            VStack(spacing: 10) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 40, weight: .medium))
                    .foregroundStyle(CSColor.brandAccent)
                Text("松开即可传入容器桌面 MacDrop")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color(nsColor: .labelColor))
                Text("文件将安全复制进隔离桌面的 MacDrop 文件夹，不会暴露 Mac 本地路径")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 30)
            .padding(.vertical, 24)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white.opacity(0.92))
                    .shadow(color: .black.opacity(0.09), radius: 18, y: 6)
            )
        }
        .environment(\.colorScheme, .light)
        .allowsHitTesting(false)
    }
}

struct FileDropCatcherView: NSViewRepresentable {
    @Binding var isTargeted: Bool
    var onDrop: ([URL]) -> Void

    func makeNSView(context: Context) -> FileDropCatcherNSView {
        let v = FileDropCatcherNSView()
        v.registerForDraggedTypes([.fileURL])
        v.onTargeted = { targeted in isTargeted = targeted }
        v.onDrop = onDrop
        return v
    }

    func updateNSView(_ nsView: FileDropCatcherNSView, context: Context) {
        nsView.onTargeted = { targeted in isTargeted = targeted }
        nsView.onDrop = onDrop
    }
}

final class FileDropCatcherNSView: NSView {
    var onTargeted: ((Bool) -> Void)?
    var onDrop: (([URL]) -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent else { return nil }
        switch event.type {
        case .leftMouseDragged, .otherMouseDragged, .mouseEntered, .mouseExited:
            let pb = NSPasteboard(name: .drag)
            if pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
                return super.hitTest(point)
            }
            return nil
        default:
            return nil
        }
    }

    private func fileURLs(_ sender: NSDraggingInfo) -> [URL] {
        (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !fileURLs(sender).isEmpty else { return [] }
        onTargeted?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        fileURLs(sender).isEmpty ? [] : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onTargeted?(false)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        !fileURLs(sender).isEmpty
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onTargeted?(false)
        let urls = fileURLs(sender)
        guard !urls.isEmpty else { return false }
        onDrop?(urls)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        onTargeted?(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onTargeted?(false)
    }
}


// MARK: - First Testing Stage Rules (shown once on first entry into the isolated desktop)

struct FirstTestStageRulesSheet: View {
    let onAcknowledge: () -> Void
    @State private var checked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "shield.lefthalf.filled.badge.checkmark")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(CSColor.brandAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("第一次进入测试阶段：请阅读防封规范")
                        .font(.headline)
                    Text("即使启动时已经确认过，第一次进入隔离桌面测试前也请再看一遍以下规范。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(AntiBanPledgeItem.coreRules) { rule in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.title).font(.callout.weight(.semibold))
                            Text(rule.detail).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(CSColor.subtleFill, in: RoundedRectangle(cornerRadius: CSRadius.md, style: .continuous))
                    }
                    Text("订阅全流程 6 步规范")
                        .font(.callout.weight(.semibold))
                        .padding(.top, 4)
                    ForEach(AntiBanStep.allSteps) { step in
                        HStack(alignment: .top, spacing: 8) {
                            Text("\(step.stepNumber)")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .frame(width: 20, height: 20)
                                .background(CSColor.brandAccent, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(step.title).font(.caption.weight(.semibold))
                                Text(step.subtitle).font(.caption2).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 420)

            Toggle(isOn: $checked) {
                Text("我已阅读并知晓以上防封规范")
                    .font(.callout.weight(.medium))
            }
            .toggleStyle(.checkbox)

            HStack {
                Spacer()
                Button {
                    onAcknowledge()
                } label: {
                    Text("我已阅读，继续测试")
                        .fontWeight(.semibold)
                        .padding(.horizontal, 14)
                }
                .buttonStyle(.borderedProminent)
                .tint(CSColor.brandAccent)
                .controlSize(.large)
                .disabled(!checked)
            }
        }
        .padding(24)
        .frame(width: 640)
    }
}
