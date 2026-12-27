import AppKit
import SwiftUI

// MARK: - Dedicated Developer Testing & Diagnostics Window (⇧⌘D)

struct DeveloperTestWindowView: View {
    @ObservedObject var engine: EngineController
    @State private var selectedTab: Int = 0

    // Tab 1: Live 3-Stage IP Audit
    @State private var testExpectedCC: String = "US"
    @State private var testTargetIP: String = ""
    @State private var testProxyURL: String = ""
    @State private var isRunningAudit: Bool = false
    @State private var devReport: IPQualityReport?
    @State private var devAuditError: String?
    @State private var showRawJSON: Bool = false
    @State private var showingComplianceSheet: Bool = false
    @State private var isDemoBuilding: Bool = false

    // Tab 2: UI State Simulator
    @State private var targetInstanceName: String = "default"

    // Tab 3: URI Parser
    @State private var sampleURI: String = "vless://11111111-2222-3333-4444-555555555555@la-cn2gia.example.com:443?security=reality&sni=www.apple.com&fp=chrome&pbk=testPublicKey123&sid=01ab#US-Dedicated"
    @State private var parsedOutput: String = "点击「测试解析」查看生成的 sing-box 直连出站配置..."

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                // Header
                HStack(spacing: 12) {
                    Image(systemName: "hammer.circle.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("ClaudeSafe 开发者测试与诊断中心")
                            .font(.headline)
                        Text("无需启动重型容器即可独立实测三阶段 IP 质量评分、模拟前端拦截/进入流程、调试直连协议与引擎状态")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        showingComplianceSheet = true
                    } label: {
                        Label(engine.hasConfirmedTestingStageRules ? "已确认防封规范" : "必读防封规范", systemImage: engine.hasConfirmedTestingStageRules ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(engine.hasConfirmedTestingStageRules ? CSColor.good : CSColor.brandAccent)
                    .controlSize(.small)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .background(.bar)

                Divider()

                if !engine.hasConfirmedTestingStageRules {
                    ScrollView {
                        TestingStageComplianceGate(engine: engine)
                            .frame(maxWidth: .infinity)
                    }
                    .background(CSColor.porcelainSurface)
                } else {
                TabView(selection: $selectedTab) {
                    liveIPAuditTab
                        .tabItem { Label("三阶段 IP 质量实测", systemImage: "network.badge.shield.half.filled") }
                        .tag(0)

                    uiFlowSimulatorTab
                        .tabItem { Label("前端流程与桌面沙盒", systemImage: "slider.horizontal.2.square.on.square") }
                        .tag(1)

                    nodeParserTab
                        .tabItem { Label("直连协议解析器", systemImage: "curlybraces") }
                        .tag(2)

                    engineDiagnosticsTab
                        .tabItem { Label("底层引擎诊断", systemImage: "cpu") }
                        .tag(3)
                }
                .padding(16)
                }
            }

            if let toast = engine.toastItem {
                ToastBanner(item: toast)
                    .padding(.bottom, 18)
            }
        }
        .frame(minWidth: 780, minHeight: 560)
        .sheet(isPresented: $showingComplianceSheet) {
            AntiBanPledgeOnboardingSheet(engine: engine)
        }
    }

    // MARK: Tab 1 — Live 3-Stage IP Quality Audit Runner

    private var liveIPAuditTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("实测参数（留空 IP 与代理则直接测当前本机出口）") {
                HStack(spacing: 12) {
                    Picker("期望核对地区", selection: $testExpectedCC) {
                        ForEach(TargetRegion.supportedRegions) { r in
                            Text(r.code == "TW" ? r.name : "\(r.flag) \(r.name) (\(r.code))").tag(r.code)
                        }
                    }
                    .frame(width: 190)

                    TextField("可选：指定测试 IP（如 1.1.1.1 或您的 VPS IP）", text: $testTargetIP)
                        .textFieldStyle(.roundedBorder)

                    TextField("可选：代理 (如 socks5h://127.0.0.1:7890)", text: $testProxyURL)
                        .textFieldStyle(.roundedBorder)

                    Button {
                        isRunningAudit = true
                        devAuditError = nil
                        Task {
                            let res = await engine.runCustomDevIPAudit(
                                expectedCountry: testExpectedCC,
                                targetIP: testTargetIP,
                                proxyURL: testProxyURL
                            )
                            devReport = res.report
                            devAuditError = res.errorText
                            isRunningAudit = false
                        }
                    } label: {
                        if isRunningAudit {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("执行三阶段实测", systemImage: "play.fill")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isRunningAudit)
                }
                .padding(8)
            }

            if let err = devAuditError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(CSColor.danger)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(CSColor.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if let rep = devReport {
                HStack {
                    StatusBadge(title: "综合评分 \(rep.score)/100", color: rep.score >= 85 ? .green : (rep.score >= 70 ? .orange : .red))
                    StatusBadge(title: rep.risk_level, color: rep.canSafelyEnter ? .blue : .red)
                    StatusBadge(title: rep.meets_native_residential ? "✅ 满足低风险原生家宽" : "ℹ️ 非原生家宽 / 存在提示项", color: rep.meets_native_residential ? .green : .orange)
                    Spacer()
                    Toggle("显示原始 JSON", isOn: $showRawJSON)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    Button("复制报告") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(rep.markdown, forType: .string)
                        engine.showToast("已复制三阶段结构化 Markdown 报告")
                    }
                    .controlSize(.small)
                }

                ScrollView {
                    if showRawJSON,
                       let data = try? JSONEncoder.pretty.encode(rep),
                       let str = String(data: data, encoding: .utf8) {
                        Text(str)
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    } else {
                        Text(rep.markdown)
                            .font(.system(size: 12.5, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                }
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            } else {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text("点击上方「执行三阶段实测」将真实访问 ipinfo.io、bgp.he.net/RIPE、ping0.cc、Scamalytics、IPQS、AbuseIPDB、BrowserLeaks 与 Cloudflare Speed Test 输出完整报告。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 560)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(8)
    }

    // MARK: Tab 2 — UI Flow & Embedded Desktop Sandbox Simulator

    private var uiFlowSimulatorTab: some View {
        Form {
            Section("目标测试实例") {
                Picker("作用于实例", selection: $targetInstanceName) {
                    ForEach(engine.instances) { inst in
                        Text("\(inst.displayTitle) (:\(String(inst.port)))").tag(inst.name)
                    }
                }
            }

            Section("1. 首次启动防封确认流程测试") {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("重置并立即弹出「首次进入防封核心准则确认窗口」")
                        Text("当前状态：\(engine.hasConfirmedAntiBanPledge ? "已确认" : "待确认")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("重弹防封确认向导") {
                        engine.resetOnboardingPledge()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            Section("2. 地区核对与三阶段评分门禁模拟（一键注入主窗口测试前端状态）") {
                ForEach(MockAuditScenario.allCases) { sc in
                    HStack {
                        Text(sc.rawValue)
                            .font(.callout)
                        Spacer()
                        Button("注入此场景") {
                            engine.injectMockScenario(sc, for: targetInstanceName)
                        }
                    }
                }
            }

            Section("3. 内嵌隔离桌面（WKWebView 零弹窗视图）沙盒测试") {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("无需启动 Docker 立即体验 App 内嵌桌面交互与顶部极简控制栏")
                        Text("用于在未安装 OrbStack/Docker 的机器上直接验证内嵌桌面切换、全屏、查看报告与返回配置流程")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("进入内嵌桌面沙盒预览") {
                        engine.enterSandboxDesktopPreview(for: targetInstanceName)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("演示桌面镜像构建进度条动画（5 阶段 0% → 100%）")
                        Text("在主窗口顶部演示真实构建时的分阶段进度条、百分比与日志流效果")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(isDemoBuilding ? "演示中…" : "演示构建进度条") {
                        guard !isDemoBuilding else { return }
                        isDemoBuilding = true
                        Task {
                            defer { isDemoBuilding = false }
                            engine.selection = .instance(targetInstanceName)
                            engine.buildingInstanceName = targetInstanceName
                            let stages: [(Int, Double, String, String)] = [
                                (0, 0.16, "阶段 1/5 · 正在构建 sing-box 硬熔断网络网关...", "=> [net 2/4] RUN apk add --no-cache iptables ip6tables curl python3"),
                                (1, 0.36, "阶段 2/5 · 正在拉取桌面底座并编译 GTK 防丢字模块...", "=> [imsync-builder 3/3] RUN gcc -shared -fPIC -O2 -o /src/im-sync.so"),
                                (2, 0.62, "阶段 3/5 · 正在安装官方 Claude Desktop 与 Google Chrome...", "=> [desktop 4/6] Setting up claude-desktop & google-chrome-stable..."),
                                (3, 0.84, "阶段 4/5 · 正在启动双容器并激活 iptables 硬熔断...", "Container claudesafe-net-1 Healthy · claudesafe-desktop-1 Started"),
                                (4, 1.00, "阶段 5/5 · 节点时区与 Chrome 语言对齐完成！", "[geo-sync] TZ=America/Los_Angeles LANG=en_US.UTF-8 ready")
                            ]
                            engine.buildStage = BuildStageInfo(isActive: true, progress: 0.05, stageIndex: 0, stageTitle: "准备构建隔离环境...", latestLogLine: "Initializing Docker BuildKit...", startedAt: Date())
                            for (idx, prog, title, log) in stages {
                                try? await Task.sleep(nanoseconds: 700_000_000)
                                guard engine.buildStage.isActive else { return }
                                engine.buildStage.stageIndex = idx
                                engine.buildStage.progress = prog
                                engine.buildStage.stageTitle = title
                                engine.buildStage.latestLogLine = log
                            }
                            try? await Task.sleep(nanoseconds: 600_000_000)
                            engine.buildStage.isActive = false
                            engine.buildingInstanceName = nil
                            engine.showToast("构建进度条演示完成", style: .success)
                        }
                    }
                    .disabled(isDemoBuilding)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Tab 3 — Direct Node URI Parser Debugger

    private var nodeParserTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("输入任意直连节点分享链接（支持 vless / vmess / trojan / ss / hysteria2 / hy2 / tuic / socks5），验证生成的 sing-box 出站结构：")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack {
                TextField("节点链接", text: $sampleURI)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))

                Button("测试解析") {
                    Task {
                        parsedOutput = await engine.previewParseNodeURI(sampleURI)
                    }
                }
                .buttonStyle(.borderedProminent)
            }

            ScrollView {
                Text(parsedOutput)
                    .font(.system(size: 12.5, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(12)
    }

    // MARK: Tab 4 — Engine Diagnostics

    private var engineDiagnosticsTab: some View {
        Form {
            Section("运行路径与引擎状态") {
                LabeledContent("工作区路径") {
                    Text(engine.workspaceURL.path)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                LabeledContent("App Bundle 路径") {
                    Text(Bundle.main.bundleURL.path)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                LabeledContent("Docker 引擎检测") {
                    Text("\(engine.dockerInfo.providerName) · \(engine.dockerInfo.isRunning ? "运行中 v\(engine.dockerInfo.serverVersion)" : "未运行")")
                }
                HStack {
                    Button("在访达中打开工作区") {
                        NSWorkspace.shared.activateFileViewerSelecting([engine.workspaceURL])
                    }
                    Button("重新扫描系统环境") {
                        Task { await engine.refreshAll() }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private extension JSONEncoder {
    static var pretty: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }
}
