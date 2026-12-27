import AppKit
import SwiftUI

// MARK: - Full 3-Stage Structured Report Modal & Advanced Settings Sheet

struct FullIPReportSheet: View {
    let report: IPQualityReport
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var viewMode: Int = 0
    @State private var copiedFeedback: Bool = false

    private var filteredAnomalies: [String] {
        report.displayAnomalies
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("三阶段 IP 质量检测报告")
                        .font(.title3.weight(.bold))
                    Text(report.exitMeasured ? "出口 IP：\(report.ip) · 实测地区：\(report.displayActualRegionName) · 时区：\(report.timezone.isEmpty ? "未测出" : report.timezone)" : "出口 IP：未测出 · 实测地区：未测出 · 时区：未测出")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report.markdown, forType: .string)
                    copiedFeedback = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { copiedFeedback = false }
                } label: {
                    Label(copiedFeedback ? "已复制" : "复制 Markdown", systemImage: copiedFeedback ? "checkmark" : "doc.on.doc")
                }
                .controlSize(.small)
                Button("关闭") {
                    if let onClose {
                        onClose()
                    } else {
                        dismiss()
                    }
                }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.small)
            }

            Picker("", selection: $viewMode) {
                Text("结构化视图").tag(0)
                Text("原始 Markdown").tag(1)
            }
            .pickerStyle(.segmented)

            if viewMode == 0 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        // Score & Conclusion Card
                        HStack(spacing: 16) {
                            VStack(spacing: 2) {
                                Text("\(report.score)")
                                    .font(.system(size: 32, weight: .bold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(report.score >= 85 ? CSColor.good : (report.score >= 70 ? CSColor.warn : CSColor.danger))
                                Text("综合评分")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(width: 78)

                            Divider().frame(height: 44)

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(report.displayRiskLevel)
                                        .font(.callout.weight(.semibold))
                                    Text(report.region_matched ? "地区核对一致" : "地区不一致（预期 \(report.displayExpectedRegionName) / 实测 \(report.displayActualRegionName)）")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(report.region_matched ? CSColor.good : CSColor.warn)
                                }
                                Text(report.displayConclusion)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                        }
                        .padding(14)
                        .background(CSColor.subtleFill, in: RoundedRectangle(cornerRadius: CSRadius.md, style: .continuous))

                        // Network & Identity Details Grid
                        VStack(alignment: .leading, spacing: 8) {
                            Text("网络归属与基础特征")
                                .font(.callout.weight(.semibold))
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 10) {
                                reportKV("出口 IP", report.displayExitIP)
                                reportKV("地区 / 城市", [report.displayActualRegionName, report.city].compactMap { $0 }.filter { !$0.isEmpty && $0 != "未测出" }.joined(separator: " · "))
                                reportKV("时区", report.timezone)
                                reportKV("IP 类型", report.ip_type_label ?? "未识别")
                                reportKV("ASN", report.asn ?? "未获取")
                                reportKV("网段 Prefix", report.prefix ?? "未获取")
                                reportKV("测速延迟", (report.latency_ms ?? 0) > 0.1 ? String(format: "%.1f ms", report.latency_ms ?? 0) : "未测出")
                                reportKV("下载带宽", (report.bandwidth_mbps ?? 0) > 0.1 ? String(format: "%.1f Mbps", report.bandwidth_mbps ?? 0) : "未测出")
                            }
                        }
                        .padding(14)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: CSRadius.md, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: CSRadius.md, style: .continuous).strokeBorder(CSColor.hairlineBorder, lineWidth: 0.75))

                        // Anomalies / Notes
                        if !filteredAnomalies.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Label("风险提示与异常项", systemImage: "exclamationmark.triangle.fill")
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(CSColor.warn)
                                ForEach(filteredAnomalies, id: \.self) { item in
                                    Text("• \(item)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(CSColor.warn.opacity(0.08), in: RoundedRectangle(cornerRadius: CSRadius.md, style: .continuous))
                        }
                    }
                }
            } else {
                ScrollView {
                    Text(report.markdown)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                }
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: CSRadius.md))
            }

            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.shield.fill")
                    .foregroundStyle(CSColor.warn)
                Text(report.disclaimer)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(22)
        .frame(width: 720, height: 560)
    }

    private func reportKV(_ key: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(key)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value.isEmpty ? "—" : value)
                .font(.callout.weight(.medium).monospaced())
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

struct AdvancedSettingsSheet: View {
    @ObservedObject var engine: EngineController
    let instance: CageInstance
    @Environment(\.dismiss) private var dismiss

    @State private var geoMode: GeoSyncMode = .auto
    @State private var manualTZ: String = "America/Los_Angeles"
    @State private var manualLang: String = "en_US.UTF-8"
    @State private var boxScale: Int = 2
    @State private var memLimit: String = "6g"
    @State private var enableHostrun: Bool = false
    @State private var showingResetConfirm = false
    @State private var showingDeleteConfirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("\(instance.displayTitle) · 高级设置与维护")
                .font(.title3.weight(.semibold))

            Form {
                Section("界面语言与显示") {
                    Picker("语言匹配策略", selection: $geoMode) {
                        ForEach(GeoSyncMode.allCases) { m in Text(m.title).tag(m) }
                    }
                    if geoMode == .manual {
                        TextField("手动 IANA 时区（如 America/Los_Angeles）", text: $manualTZ)
                            .font(.callout.monospaced())
                        TextField("手动系统语言（如 en_US.UTF-8）", text: $manualLang)
                            .font(.callout.monospaced())
                    }
                    Picker("Retina 清晰度", selection: $boxScale) {
                        Text("2x Retina 高清（推荐）").tag(2)
                        Text("1x 标准（1080p 屏）").tag(1)
                    }
                    Picker("容器内存上限", selection: $memLimit) {
                        Text("4 GB").tag("4g")
                        Text("6 GB（推荐）").tag("6g")
                        Text("8 GB").tag("8g")
                    }
                }

                Section("硬件身份与零路径隔离") {
                    LabeledContent("随机主机名 / MAC") {
                        Text("\(instance.hostname) · \(instance.macAddress)")
                            .font(.caption.monospaced())
                    }
                    LabeledContent("安全文件传输") {
                        Text("已隔离（仅通过桌面 MacDrop 安全拷贝，严禁挂载宿主机 /Users 目录）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Toggle("开启受控宿主机 SSH 算力桥接 (hostrun)", isOn: $enableHostrun)
                }

                if instance.isRunning {
                    Section("容器内组件维护") {
                        Button("一键升级容器内 Claude Desktop / Claude Code / Chrome") {
                            dismiss()
                            Task { await engine.updateClaudeSuite(instance) }
                        }
                        .disabled(engine.isBusy)
                    }
                }

                Section("环境重置与实例管理") {
                    Button("重置桌面环境（清缓存、换新硬件指纹并解除地区锁）", role: .destructive) {
                        showingResetConfirm = true
                    }
                    .disabled(engine.isBusy)

                    if instance.name != "default" {
                        Button("彻底删除隔离桌面「\(instance.name)」", role: .destructive) {
                            showingDeleteConfirm = true
                        }
                        .disabled(engine.isBusy)
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                if instance.isRunning {
                    Text("提示：清晰度、内存或语言策略修改将在下次重新进入桌面时生效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { dismiss() }
                Button("保存设置") {
                    var updated = instance
                    updated.geoLangMode = geoMode
                    updated.manualTZ = manualTZ.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? instance.targetRegionInfo.defaultTZ
                    updated.manualLang = manualLang.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? instance.targetRegionInfo.defaultLocale
                    updated.boxScale = boxScale
                    updated.memLimit = memLimit
                    updated.enableHostrun = enableHostrun
                    updated.codeDir = ""
                    updated.skillsDir = ""
                    Task {
                        await engine.saveInstanceSettings(updated)
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(engine.isBusy)
            }
        }
        .padding(22)
        .frame(width: 580, height: 540)
        .onAppear {
            geoMode = instance.geoLangMode
            manualTZ = instance.manualTZ
            manualLang = instance.manualLang
            boxScale = instance.boxScale
            memLimit = instance.memLimit
            enableHostrun = instance.enableHostrun
        }
        .confirmationDialog(
            "确定彻底重置「\(instance.displayTitle)」隔离环境？",
            isPresented: $showingResetConfirm,
            titleVisibility: .visible
        ) {
            Button("确认重置并清除数据卷", role: .destructive) {
                dismiss()
                Task { await engine.resetInstanceEnvironment(instance) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("该操作会清空该实例内的浏览器登录态与文件、生成全新随机主机名与 MAC 并解除归属地锁（节点列表保留）。适用于 IP 污染或需要全新环境时重建。")
        }
        .confirmationDialog(
            "确定彻底删除隔离桌面「\(instance.name)」？",
            isPresented: $showingDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("确认永久删除", role: .destructive) {
                dismiss()
                Task { await engine.deleteInstance(instance) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除该实例的全部容器、专属数据卷及节点配置，操作不可撤销。")
        }
    }
}

// MARK: - Supporting Views (StepCard, NewInstanceSheet, Docker, Checklist, Console)

// MARK: - Cross-Region Risk Warning & Disclaimer Sheet

struct CrossRegionWarningContext: Identifiable {
    enum Mode {
        case switchRegion(target: TargetRegion)
        case enterDesktop
    }

    let id = UUID()
    let mode: Mode
    let fromRegionName: String
    let toRegionName: String
    let exitIP: String?
}

struct CrossRegionDisclaimerSheet: View {
    let context: CrossRegionWarningContext
    let onCancel: () -> Void
    let onConfirmProceed: () -> Void
    @State private var acknowledgedRisk = false

    private var isEnterAction: Bool {
        if case .enterDesktop = context.mode { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(CSColor.danger.opacity(0.14))
                        .frame(width: 44, height: 44)
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(CSColor.danger)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(isEnterAction ? "禁止随意跨地区进入：高危风控警告" : "禁止同一桌面随意切换国家/地区")
                        .font(.title3.weight(.bold))
                    Text("当前桌面已选定「\(context.fromRegionName)」，检测到目标变更为「\(context.toRegionName)」")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                if let ip = context.exitIP, !ip.isEmpty, ip != "未测出" {
                    Text("• 实测出口 IP：`\(ip)`（\(context.toRegionName)），与当前桌面归属地「\(context.fromRegionName)」不一致。")
                        .font(.callout)
                }
                Text("• **一个隔离桌面应固定使用同一个国家/地区的独享 IP**。例如选中「\(context.fromRegionName)」后随意切换至「\(context.toRegionName)」，极易触发 Claude 异地风控、高级 KYC 或直接封号。")
                    .font(.callout)
                Text("• 如需使用其他国家/地区的节点，强烈建议您点击主界面左下角 **「新建多账号隔离桌面」** 单独隔离，不要在同一个桌面内混用地区。")
                    .font(.callout)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CSColor.subtleFill, in: RoundedRectangle(cornerRadius: CSRadius.md, style: .continuous))

            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(CSColor.danger)
                    .padding(.top, 2)
                Text("免责声明：如您仍执意跨地区切换或继续进入隔离桌面，由此导致的 Claude 账号风控、KYC 验证或封号等一切后果均需由您自行承担，我们不对此负责。")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(CSColor.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CSColor.danger.opacity(0.09), in: RoundedRectangle(cornerRadius: CSRadius.md, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: CSRadius.md, style: .continuous)
                    .strokeBorder(CSColor.danger.opacity(0.28), lineWidth: 1)
            )

            Toggle(isOn: $acknowledgedRisk) {
                Text("我已知晓跨地区使用的封号风险，确认自行承担全部后果，ClaudeSafe 不对此负责")
                    .font(.callout.weight(.medium))
            }
            .toggleStyle(.checkbox)

            HStack {
                Button("取消（保持「\(context.fromRegionName)」）") {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)
                .controlSize(.large)

                Spacer()

                Button {
                    onConfirmProceed()
                } label: {
                    Text(isEnterAction ? "自行负责，执意进入桌面" : "自行负责，仍要切换至「\(context.toRegionName)」")
                        .fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .tint(CSColor.danger)
                .controlSize(.large)
                .disabled(!acknowledgedRisk)
            }
        }
        .padding(24)
        .frame(width: 560)
    }
}

// MARK: - Container Engine Missing / Stopped Onboarding Card (Download or Scan)

struct ContainerEngineOnboardingCard: View {
    @ObservedObject var engine: EngineController

    private var isInstalled: Bool { engine.dockerInfo.isInstalled }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isInstalled ? CSColor.warn.opacity(0.14) : CSColor.brandAccentSoft)
                        .frame(width: 38, height: 38)
                    Image(systemName: isInstalled ? "power.circle.fill" : "shippingbox.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(isInstalled ? CSColor.warn : CSColor.brandAccent)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(isInstalled ? "\(engine.dockerInfo.providerName) 已安装，但当前未启动" : "未检测到本地容器引擎（OrbStack / Docker）")
                        .font(.system(size: 14.5, weight: .semibold))
                    Text(isInstalled
                         ? "启动容器引擎后即可拉起双容器隔离桌面。若已手动启动，可点击右侧重新扫描。"
                         : "运行 ClaudeSafe 隔离桌面需要本地容器引擎（推荐轻量级的 OrbStack，启动仅 2 秒）。如尚未下载可点击下方前往官网下载；若已安装在自定义目录，可点击扫描或手动定位。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)
            }

            HStack(spacing: 10) {
                if isInstalled {
                    Button {
                        Task { await engine.startDockerRuntime() }
                    } label: {
                        Label("启动 \(engine.dockerInfo.providerName)", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(CSColor.brandAccent)
                    .disabled(engine.isBusy)
                } else {
                    Button {
                        if let u = URL(string: "https://orbstack.dev") { NSWorkspace.shared.open(u) }
                    } label: {
                        Label("下载 OrbStack（推荐）", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(CSColor.brandAccent)

                    Button {
                        if let u = URL(string: "https://www.docker.com/products/docker-desktop/") { NSWorkspace.shared.open(u) }
                    } label: {
                        Label("下载 Docker Desktop", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.bordered)
                }

                Button {
                    Task { await engine.scanForContainerEngines() }
                } label: {
                    HStack(spacing: 6) {
                        if engine.isScanningDocker {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "magnifyingglass")
                        }
                        Text(engine.isScanningDocker ? "正在扫描…" : "扫描本机容器")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(engine.isScanningDocker)

                if !isInstalled {
                    Button("手动定位…") {
                        engine.locateDockerEngineManually()
                    }
                    .buttonStyle(.bordered)
                    .disabled(engine.isScanningDocker)
                }

                Spacer()
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CSColor.elevatedCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder((isInstalled ? CSColor.warn : CSColor.brandAccent).opacity(0.35), lineWidth: 1)
        )
    }
}

// MARK: - Determinate Build & Launch Progress Bar Card

struct BuildProgressCard: View {
    @ObservedObject var engine: EngineController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(engine.buildStage.stageTitle)
                        .font(.headline)
                }

                Spacer()

                Text("\(Int(engine.buildStage.progress * 100))%")
                    .font(.title3.weight(.bold).monospacedDigit())
                    .foregroundStyle(Color.accentColor)
            }

            ProgressView(value: engine.buildStage.progress, total: 1.0)
                .progressViewStyle(.linear)
                .tint(Color.accentColor)

            // 5 Stage Milestones
            HStack(spacing: 8) {
                ForEach(Array(BuildStageInfo.stageLabels.enumerated()), id: \.offset) { idx, label in
                    let done = idx < engine.buildStage.stageIndex
                    let current = idx == engine.buildStage.stageIndex
                    HStack(spacing: 4) {
                        Image(systemName: done ? "checkmark.circle.fill" : (current ? "record.circle" : "circle"))
                            .font(.caption2)
                            .foregroundStyle(done ? .green : (current ? Color.accentColor : .secondary))
                        Text(label)
                            .font(.caption2.weight(current ? .semibold : .regular))
                            .foregroundStyle(done || current ? .primary : .secondary)
                            .lineLimit(1)
                    }
                    if idx < BuildStageInfo.stageLabels.count - 1 {
                        Spacer(minLength: 2)
                    }
                }
            }

            HStack(spacing: 10) {
                Text(engine.buildStage.latestLogLine)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer()

                Button(engine.showConsole ? "收起日志" : "查看完整日志") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        engine.showConsole.toggle()
                    }
                }
                .controlSize(.small)

                Button("取消构建") {
                    engine.cancelActiveBuild()
                }
                .controlSize(.small)
                .foregroundStyle(.red)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1.2)
        )
    }
}

struct StepCard<Content: View>: View {
    let stepNumber: String
    let title: String
    let subtitle: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 12) {
                Text(stepNumber)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(CSColor.brandAccent, in: Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            content
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CSColor.elevatedCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(CSColor.hairlineBorder, lineWidth: 0.75)
        )
    }
}

struct ManualNodeCompleteSheet: View {
    @ObservedObject var engine: EngineController
    let instanceName: String
    let prefillServer: String
    @Environment(\.dismiss) private var dismiss

    @State private var proto: String = "vless"
    @State private var server: String = ""
    @State private var port: String = "443"
    @State private var secret: String = ""
    @State private var sni: String = ""
    @State private var method: String = "aes-256-gcm"
    @State private var remark: String = ""
    @State private var errMsg: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("补全直连节点参数")
                .font(.title3.weight(.semibold))
            Text("仅凭服务器域名无法反推出加密密钥（这是代理协议的安全机制）。补填以下端口与密码/UUID 后即可加入节点列表并立即测 IP：")
                .font(.caption)
                .foregroundStyle(.secondary)

            Form {
                Picker("协议类型", selection: $proto) {
                    Text("VLESS (TLS)").tag("vless")
                    Text("Trojan (TLS)").tag("trojan")
                    Text("Shadowsocks (SS)").tag("ss")
                    Text("VMess").tag("vmess")
                    Text("Hysteria2").tag("hysteria2")
                    Text("SOCKS5").tag("socks5")
                }
                TextField("服务器域名或 IP", text: $server)
                TextField("端口号（如 443）", text: $port)
                TextField(proto == "vless" || proto == "vmess" ? "UUID" : (proto == "socks5" ? "可选 用户名:密码" : "连接密码 (Password)"), text: $secret)
                if proto == "ss" {
                    TextField("加密方式（如 aes-256-gcm / 2022-blake3-aes-128-gcm）", text: $method)
                } else if proto != "socks5" {
                    TextField("可选 SNI（留空默认同服务器域名）", text: $sni)
                }
                TextField("可选备注名（如 美国独享-01）", text: $remark)
            }
            .formStyle(.grouped)
            .frame(height: 280)

            if let e = errMsg {
                Text(e).font(.caption).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存节点并测 IP") {
                    Task {
                        let res = await engine.addManualNode(
                            instanceName: instanceName,
                            proto: proto,
                            server: server,
                            port: port,
                            secret: secret,
                            sni: sni,
                            method: method,
                            name: remark
                        )
                        switch res {
                        case .success: dismiss()
                        case .failure(let err): errMsg = err.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(server.trimmingCharacters(in: .whitespaces).isEmpty || port.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 520)
        .onAppear {
            if !prefillServer.isEmpty {
                server = prefillServer
                sni = prefillServer
            }
        }
    }
}

struct NewInstanceSheet: View {
    @ObservedObject var engine: EngineController
    @Environment(\.dismiss) private var dismiss

    @State private var instanceName: String = ""
    @State private var targetCountry: String = "US"
    @State private var directURI: String = ""
    @State private var errorMsg: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("新建多账号独立隔离桌面")
                .font(.title3.weight(.semibold))
            Text("每个账号绑定独立的随机硬件身份、独立数据卷、独立目标地区与独立海外直连节点，彻底防关联。")
                .font(.callout)
                .foregroundStyle(.secondary)

            Form {
                TextField("实例标识（如 work 或 acc2）", text: $instanceName)
                Picker("目标账号地区", selection: $targetCountry) {
                    ForEach(TargetRegion.supportedRegions) { r in
                        Text(r.code == "TW" ? r.name : "\(r.flag) \(r.name) (\(r.code))").tag(r.code)
                    }
                }
                TextField("专属节点链接或订阅地址（支持 vless/trojan/ss/hy2/Clash，可稍后填写）", text: $directURI)
            }
            .formStyle(.grouped)
            .frame(height: 185)

            if let err = errorMsg {
                Text(err).font(.caption).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("创建实例") {
                    Task {
                        let res = await engine.createNewInstance(name: instanceName, targetCountry: targetCountry, directURI: directURI)
                        switch res {
                        case .success: dismiss()
                        case .failure(let err): errorMsg = err.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(instanceName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 500)
    }
}
