import AppKit
import Foundation
import SwiftUI

struct DesktopWindowRequest: Identifiable, Equatable {
    let id = UUID()
    let instanceName: String
}

struct QuickIPCheckResult: Codable {
    var ok: Bool
    var ip: String
    var country: String
    var city: String
    var timezone: String
    var ipv6_leaked: Bool
    var dns_leak: Bool
    var dns_colo_info: String
}

struct PassedNodeAuditRecord: Codable, Equatable {
    var report: IPQualityReport
    var passedAt: Date
}

enum MockAuditScenario: String, CaseIterable, Identifiable {
    case nativeUS97 = "97分 · 美国原生家宽 (US == US 核对通过)"
    case idcUS88 = "88分 · 美国独享商业机房 (US == US 核对通过)"
    case mismatchJP68 = "68分 · 地区不匹配拦截 (选 US 实测为 JP)"
    case blockedHK15 = "15分 · 高危不支持地区阻断 (实测为 HK/CN)"

    var id: String { rawValue }
}

@MainActor
final class EngineController: ObservableObject {
    @Published var workspaceURL: URL
    @Published var dockerInfo = DockerRuntimeInfo()
    @Published var instances: [CageInstance] = []
    @Published var selection: SidebarSelection = .instance("default") {
        didSet {
            if case .instance(let name) = selection {
                lastSelectedInstanceName = name
            }
        }
    }
    @Published var lastSelectedInstanceName: String = "default"

    @Published var hasConfirmedAntiBanPledge: Bool
    @Published var showAntiBanPledgeSheet: Bool = false
    @Published var hasConfirmedTestingStageRules: Bool
    @Published var developerMode: Bool

    @Published var isBusy: Bool = false
    @Published var busyTitle: String = ""
    @Published var buildStage = BuildStageInfo()
    @Published var buildingInstanceName: String?
    @Published var consoleLog: String = ""
    @Published var showConsole: Bool = false
    @Published var toastItem: ToastItem?
    var toastMessage: String? { toastItem?.text }
    @Published var completedSteps: Set<String> = []
    @Published var desktopReloadToken = UUID()
    @Published var desktopReloadTokens: [String: UUID] = [:]
    @Published var verifyingInstanceNames: Set<String> = []
    @Published var auditingInstanceNames: Set<String> = []
    var isVerifyingEntry: Bool { !verifyingInstanceNames.isEmpty }
    var isAuditingIP: Bool { !auditingInstanceNames.isEmpty }
    @Published var isFileTransferBusy = false
    static let macDropContainerPath = "/config/Desktop/MacDrop"
    /// 请求在独立 macOS 窗口中打开指定实例的隔离桌面
    @Published var pendingDesktopWindowRequest: DesktopWindowRequest?
    /// 请求关闭指定实例已打开的独立隔离桌面窗口
    @Published var pendingCloseDesktopInstanceName: String?
    /// 记录当前运行中的 net 容器实际加载的节点配置指纹，切换节点时强制重建 net 容器与 iptables 白名单
    var appliedNetFingerprintByInstance: [String: String] = [:]
    var cachedUseDMIOverride: Bool?
    /// 运行期出口 IP 守护基准（记录进入桌面时通过校验的出口 IP 与国家，用于检测 IP 跳动）
    var baselineExitByInstance: [String: (ip: String, country: String)] = [:]
    /// 每个活跃桌面实例的运行期断连/IP跳动守护协程
    var watchdogTasks: [String: Task<Void, Never>] = [:]
    /// 正在运行 IP 跳动与断连守护的实例集合（驱动桌面顶栏绿色「IP 守护中」指示）
    @Published var activeWatchdogInstances: Set<String> = []
    /// 运行期熔断触发后保留在主窗口的醒目红色告警说明（按实例）
    @Published var runtimeKillSwitchAlertByInstance: [String: String] = [:]
    /// 最近一次 Docker 检测是否因为命令超时而没有拿到结果
    @Published var dockerStatusTimedOut = false
    /// 是否已完成至少一次本地容器引擎检测（用于避免启动瞬间闪现「未安装」引导卡）
    @Published var hasCheckedDocker = false
    /// 是否正在主动扫描本机容器引擎
    @Published var isScanningDocker = false
    /// 用户手动指定或 Spotlight 扫描到的自定义 docker 可执行文件路径
    @Published var customDockerBinaryPath: String = ""
    /// 本地 .env / nodes.json 读取超过时限仍未返回时的提示；读取最终完成后清空
    @Published var localFilesWarning: String?
    /// 本地配置读取超时，且工作目录位于「下载 / 桌面 / 文稿」等受 macOS 保护的目录
    @Published var localFilesWarningIsProtectedDir = false
    /// 运行中容器挂载的 sing-box 配置与当前 App 工作目录不一致时的提醒
    @Published var mountMismatchWarning: String?
    /// 占位的「默认桌面」是否还没有被真实本地数据替换
    private var showingPlaceholderInstances = true
    private var localLoadGeneration = 0
    /// 工作目录是否已在后台解析完成；完成前不读取本地配置
    private var workspaceResolved = false
    private var workspaceResolveGeneration = 0

    static func placeholderInstance(name: String) -> CageInstance {
        CageInstance(
            name: name, port: 3000, hostname: "workstation", macAddress: "00:1b:21:8a:4c:2e",
            webUser: "desktop", webPassword: "",
            dataVolume: name == "default" ? "desktop_config" : "desktop-\(name)_config",
            targetCountry: "US", directNodeURI: "", buildProxyURL: "", geoAutoSync: true,
            geoLangMode: .auto, manualTZ: TargetRegion.region(for: "US").defaultTZ,
            manualLang: TargetRegion.region(for: "US").defaultLocale, boxScale: 2, memLimit: "6g",
            enableHostrun: false, codeDir: "", skillsDir: "", downloadsDir: "",
            nodeSummary: NodeSummary(), importedNodes: [], selectedNodeID: "",
            isRunning: false, geoState: GeoState()
        )
    }

    var activeProcess: Process?
    let pledgeKey = "ClaudeSafe.ConfirmedAntiBanPledge.v2"
    let testingStageRulesKey = "ClaudeSafe.ConfirmedTestingStageRules.v1"
    let checklistKey = "ClaudeSafe.CompletedAntiBanSteps"
    let devModeKey = "ClaudeSafe.DeveloperMode"
    let customDockerPathKey = "ClaudeSafe.CustomDockerBinaryPath"
    let passedAuditsKey = "ClaudeSafe.PassedNodeAuditHistory.v1"
    @Published var passedNodeAudits: [String: PassedNodeAuditRecord] = [:]

    func isAuditing(_ instanceName: String) -> Bool {
        auditingInstanceNames.contains(instanceName)
    }

    func isVerifying(_ instanceName: String) -> Bool {
        verifyingInstanceNames.contains(instanceName)
    }

    func reloadToken(for instanceName: String) -> UUID {
        desktopReloadTokens[instanceName] ?? desktopReloadToken
    }

    func reloadDesktopWebView(for instanceName: String) {
        desktopReloadTokens[instanceName] = UUID()
    }

    func bumpMutationEpoch(for instanceName: String) {
        if let idx = instances.firstIndex(where: { $0.name == instanceName }) {
            instances[idx].mutationEpoch += 1
        }
    }

    init() {
        // 工作目录的判断要访问磁盘（可能卡在受保护目录的授权上），放到后台解析；解析完成前先用 bundle 所在目录占位
        self.workspaceURL = Bundle.main.bundleURL.deletingLastPathComponent()
        let confirmed = UserDefaults.standard.bool(forKey: pledgeKey)
        self.hasConfirmedAntiBanPledge = confirmed
        self.showAntiBanPledgeSheet = !confirmed
        self.hasConfirmedTestingStageRules = UserDefaults.standard.bool(forKey: testingStageRulesKey)
        self.developerMode = UserDefaults.standard.bool(forKey: devModeKey)
        self.customDockerBinaryPath = UserDefaults.standard.string(forKey: customDockerPathKey) ?? ""
        if let raw = UserDefaults.standard.data(forKey: passedAuditsKey),
           let decoded = try? JSONDecoder().decode([String: PassedNodeAuditRecord].self, from: raw) {
            self.passedNodeAudits = decoded
        }

        if let saved = UserDefaults.standard.array(forKey: checklistKey) as? [String] {
            self.completedSteps = Set(saved)
        }
        // 先放一个「默认桌面」占位，侧栏不会是空的；本地文件在后台读取，不阻塞主线程
        instances = [Self.placeholderInstance(name: "default")]
        Task {
            await refreshAll()
        }
    }

    func setDeveloperMode(_ enabled: Bool) {
        developerMode = enabled
        UserDefaults.standard.set(enabled, forKey: devModeKey)
        if enabled && !hasConfirmedAntiBanPledge {
            showAntiBanPledgeSheet = true
            showToast("已开启开发者模式：请先阅读并确认防封核心规范再开始测试")
        } else {
            showToast(enabled ? "已开启开发者模式：可直接一键进入内嵌桌面测试，无需等待 Docker 或拦截门禁" : "已关闭开发者模式：恢复严格安全门禁与真实容器模式")
        }
    }

    func cancelActiveBuild() {
        if let proc = activeProcess, proc.isRunning {
            proc.terminate()
        }
        activeProcess = nil
        isBusy = false
        buildStage.isActive = false
        showToast("已中止当前构建/启动任务")
    }

    // MARK: - First-Launch Anti-Ban Pledge

    func confirmAntiBanPledge() {
        hasConfirmedAntiBanPledge = true
        UserDefaults.standard.set(true, forKey: pledgeKey)
        showAntiBanPledgeSheet = false
        // 提示让用户去选地区，所以确认后切到实例的配置页，而不是停在清单或 Docker 页
        if case .instance = selection {} else {
            selection = .instance(instances.first?.name ?? "default")
        }
        showToast("已确认防封规范与免责声明，请您选择目标地区并配置独享直连节点")
    }

    func confirmTestingStageRules() {
        hasConfirmedTestingStageRules = true
        UserDefaults.standard.set(true, forKey: testingStageRulesKey)
    }

    func resetOnboardingPledge() {
        hasConfirmedAntiBanPledge = false
        hasConfirmedTestingStageRules = false
        UserDefaults.standard.set(false, forKey: pledgeKey)
        UserDefaults.standard.set(false, forKey: testingStageRulesKey)
        showAntiBanPledgeSheet = true
    }

    // MARK: - Workspace Resolution (In-folder & /Applications standalone)

    nonisolated static func resolveWorkspaceURL() -> URL {
        let fm = FileManager.default
        let parentDir = Bundle.main.bundleURL.deletingLastPathComponent()

        if fm.fileExists(atPath: parentDir.appendingPathComponent("compose.yaml").path),
           fm.fileExists(atPath: parentDir.appendingPathComponent("desktop/Dockerfile").path) {
            return parentDir
        }

        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ClaudeSafe", isDirectory: true)
        try? fm.createDirectory(at: appSupport, withIntermediateDirectories: true)

        if let bundledEngine = Bundle.main.resourceURL?.appendingPathComponent("engine", isDirectory: true),
           fm.fileExists(atPath: bundledEngine.appendingPathComponent("compose.yaml").path) {
            syncBundledEngine(from: bundledEngine, to: appSupport)
        }
        return appSupport
    }

    private nonisolated static func syncBundledEngine(from src: URL, to dst: URL) {
        let fm = FileManager.default
        for item in ["compose.yaml", "compose.dmi.yaml", ".env.example", "net", "desktop", "mac"] {
            let s = src.appendingPathComponent(item)
            let d = dst.appendingPathComponent(item)
            guard fm.fileExists(atPath: s.path) else { continue }
            if item == "net", fm.fileExists(atPath: d.appendingPathComponent("sing-box.json").path) {
                for sub in ["Dockerfile", "entrypoint.sh", "resolv.conf", "sing-box.json.example", "ip-quality-audit.py"] {
                    let ss = s.appendingPathComponent(sub)
                    let dd = d.appendingPathComponent(sub)
                    if fm.fileExists(atPath: ss.path) {
                        try? fm.removeItem(at: dd)
                        try? fm.copyItem(at: ss, to: dd)
                    }
                }
                continue
            }
            try? fm.removeItem(at: d)
            try? fm.copyItem(at: s, to: d)
        }
    }

    /// 启动时的本地文件准备改为在后台队列执行（见 LocalFileLoader.bootstrap）。

    func toggleChecklistStep(_ id: String) {
        if completedSteps.contains(id) {
            completedSteps.remove(id)
        } else {
            completedSteps.insert(id)
        }
        UserDefaults.standard.set(Array(completedSteps), forKey: checklistKey)
    }

    // MARK: - Refresh State

    var enrichedPATH: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var extra = ""
        if !customDockerBinaryPath.isEmpty {
            let dir = URL(fileURLWithPath: customDockerBinaryPath).deletingLastPathComponent().path
            extra = "\(dir):"
        }
        return "\(extra)/usr/local/bin:/opt/homebrew/bin:\(home)/.orbstack/bin:\(home)/.rd/bin:/Applications/Docker.app/Contents/Resources/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    }

    func refreshAll() async {
        // 本地文件准备与读取都在后台队列进行，并限时等待；超时也继续往下走，界面保持可点击
        guard await resolveWorkspaceIfNeeded() else { return }
        await loadLocalInstancesAtStartup()
        await refreshDockerStatus()
        await reloadInstances()
        await checkNetMountConsistency()
        // 启动时若无桌面窗口打开且无正在进行的测试，确认所有空闲实例处于断联状态
        for inst in instances where inst.isRunning && inst.workspaceMode != .embeddedDesktop {
            await ensureDisconnectedIfIdle(for: inst.name, silent: true)
        }
    }

    private static let localFilesTimeoutMessage = "读取本地节点列表超时：.env 或 nodes.json 暂时没有返回。已先显示「默认桌面」，窗口可以继续操作；读取完成后会自动更新。"

    // MARK: - Running Container Mount Consistency

    private var mountCheckGeneration = 0

    /// Docker 可用且任一实例的 net 容器在运行时，比较容器 /etc/sing-box/config.json 的宿主机挂载源与当前工作目录配置路径。
    func checkNetMountConsistency() async {
        guard dockerInfo.isRunning, workspaceResolved else {
            mountMismatchWarning = nil
            return
        }
        mountCheckGeneration += 1
        let gen = mountCheckGeneration
        let ws = workspaceURL
        let pathEnv = enrichedPATH
        let instanceNames = instances.map(\.name)
        let outcome: MountCheckOutcome? = await withCheckedContinuation { (cont: CheckedContinuation<MountCheckOutcome?, Never>) in
            let gate = MountCheckGate()
            DispatchQueue.global(qos: .utility).async {
                let o = Self.inspectNetMount(workspace: ws, pathEnv: pathEnv, instanceNames: instanceNames)
                if gate.claim() { cont.resume(returning: o) }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10) {
                if gate.claim() { cont.resume(returning: nil) }
            }
        }
        guard let outcome else {
            appendConsole("[挂载核对] 检查容器挂载路径超时，暂不判断是否一致。\n")
            return
        }
        guard self.mountCheckGeneration == gen else { return }
        applyMountCheck(outcome)
    }

    private func applyMountCheck(_ o: MountCheckOutcome) {
        switch o {
        case .notRunning, .unknown:
            if case .notRunning = o { mountMismatchWarning = nil }
        case .match:
            if mountMismatchWarning != nil {
                appendConsole("[挂载核对] 运行中容器挂载的配置已与当前工作目录一致。\n")
            }
            mountMismatchWarning = nil
        case .mismatch(let mounted, let expected):
            let msg = "配置不同步：运行中的隔离网关容器挂载的是「\(mounted)」，而当前 App 修改的是「\(expected)」。在这里选择节点、切换地区或测试 IP，不会作用到正在运行的容器。请从容器实际使用的项目目录打开 ClaudeSafe，或停止后在当前目录重新进入。"
            if mountMismatchWarning != msg {
                appendConsole("[挂载核对] " + msg + "\n")
            }
            mountMismatchWarning = msg
        }
    }

    nonisolated static func inspectNetMount(workspace: URL, pathEnv: String, instanceNames: [String]) -> MountCheckOutcome {
        func docker(_ args: [String]) -> (Int32, String)? {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = ["docker"] + args
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = pathEnv
            p.environment = env
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return nil }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        }
        func canon(_ path: String) -> String {
            URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        }
        var sawAnyRunning = false
        let names = instanceNames.isEmpty ? ["default"] : instanceNames
        for name in names {
            let container = name == "default" ? "claudesafe-net-1" : "claudesafe-\(name)-net-1"
            guard let running = docker(["inspect", "-f", "{{.State.Running}}", container]),
                  running.0 == 0,
                  running.1.trimmingCharacters(in: .whitespacesAndNewlines) == "true" else {
                continue
            }
            sawAnyRunning = true
            guard let mounts = docker(["inspect", "-f", "{{range .Mounts}}{{.Source}}\t{{.Destination}}\n{{end}}", container]),
                  mounts.0 == 0 else { continue }
            var source: String?
            for line in mounts.1.components(separatedBy: "\n") {
                let parts = line.components(separatedBy: "\t")
                if parts.count == 2, parts[1] == "/etc/sing-box/config.json" { source = parts[0] }
            }
            guard let source, !source.isEmpty else { continue }
            let env = LocalFileLoader.readEnv(workspace: workspace, name: name)
            var expected = name == "default"
                ? workspace.appendingPathComponent("net/sing-box.json")
                : workspace.appendingPathComponent("instances/\(name)/sing-box.json")
            if let custom = env["SINGBOX_CONFIG"], !custom.isEmpty {
                let clean = custom.hasPrefix("./") ? String(custom.dropFirst(2)) : custom
                expected = custom.hasPrefix("/") ? URL(fileURLWithPath: custom) : workspace.appendingPathComponent(clean)
            }
            let a = canon(source)
            let b = canon(expected.path)
            if a != b {
                return .mismatch(mounted: a, expected: b)
            }
        }
        return sawAnyRunning ? .match : .notRunning
    }

    /// 在后台解析工作目录（原来在 init 里主线程同步判断）。超时返回 false，解析最终完成后自动刷新。
    private func resolveWorkspaceIfNeeded() async -> Bool {
        if workspaceResolved { return true }
        workspaceResolveGeneration += 1
        let gen = workspaceResolveGeneration
        let resolved = await LocalFileLoader.run(onLate: { [weak self] (url: URL) in
            guard let self, !self.workspaceResolved, self.workspaceResolveGeneration >= gen else { return }
            self.workspaceURL = url
            self.workspaceResolved = true
            Task { await self.refreshAll() }
        }) {
            Self.resolveWorkspaceURL()
        }
        if workspaceResolved { return true }
        guard let resolved else {
            setLocalFilesTimeoutWarning()
            appendConsole("[启动] 判断工作目录超时，本地配置暂未读取。\n")
            return false
        }
        workspaceURL = resolved
        workspaceResolved = true
        return true
    }

    /// 在后台文件队列执行一次本地文件操作并限时等待；超时返回 nil 并提示，操作最终完成后在主线程回调 onLate。
    func localFileOp<T: Sendable>(
        _ action: String,
        onLate: @escaping @MainActor @Sendable (T) -> Void = { _ in },
        _ work: @escaping @Sendable () -> T
    ) async -> T? {
        let result = await LocalFileLoader.run(onLate: onLate, work)
        if result == nil {
            setLocalFilesTimeoutWarning()
            appendConsole("[\(action)] 本地配置文件操作超时，界面未被阻塞；操作完成后会自动更新。\n")
            showToast("\(action)超时：本地配置文件暂时没有响应，请稍后重试")
        }
        return result
    }

    private func loadLocalInstancesAtStartup() async {
        let ws = workspaceURL
        localLoadGeneration += 1
        let gen = localLoadGeneration
        let snaps = await LocalFileLoader.run(onLate: { [weak self] late in
            guard let self, self.localLoadGeneration >= gen else { return }
            self.applyLocalSnapshots(late, keepRuntimeState: true)
            self.clearLocalFilesWarning(note: "本地节点列表读取已完成，实例信息已更新。")
        }) {
            LocalFileLoader.bootstrap(workspace: ws)
            return LocalFileLoader.snapshots(workspace: ws, ensureIdentityFirst: false)
        }
        if let snaps {
            applyLocalSnapshots(snaps, keepRuntimeState: true)
        } else {
            setLocalFilesTimeoutWarning()
            appendConsole("[启动] " + Self.localFilesTimeoutMessage + "\n")
            if instances.isEmpty {
                instances = [Self.placeholderInstance(name: "default")]
            }
        }
    }

    /// 受 macOS 隐私保护（需用户授权文件夹访问）的目录
    nonisolated static func isInProtectedFolder(_ url: URL) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        for name in ["Downloads", "Desktop", "Documents"] {
            let dir = home + "/" + name
            if path == dir || path.hasPrefix(dir + "/") { return true }
        }
        return false
    }

    static let protectedFolderHint = "当前工作目录位于「下载」「桌面」或「文稿」等受 macOS 保护的文件夹，这可能是 macOS 正在等待文件夹访问授权，导致读取一直没有返回。可到「系统设置 → 隐私与安全性 → 文件与文件夹」允许 ClaudeSafe 访问该文件夹，或把项目移出「下载」目录后再打开。"

    /// 统一设置本地文件超时提示；位于受保护目录时附上授权说明
    private func setLocalFilesTimeoutWarning() {
        let protected = Self.isInProtectedFolder(workspaceURL)
        localFilesWarningIsProtectedDir = protected
        localFilesWarning = protected ? Self.localFilesTimeoutMessage + "\n" + Self.protectedFolderHint : Self.localFilesTimeoutMessage
    }

    /// 「重试读取」：重新在后台解析工作目录并加载配置与节点列表
    func retryLocalFilesLoad() async {
        appendConsole("[重试] 重新读取本地配置与节点列表…\n")
        await refreshAll()
        if localFilesWarning == nil {
            showToast("本地配置与节点列表已重新读取")
        }
    }

    /// 「打开隐私设置」：打开 系统设置 → 隐私与安全性 → 文件与文件夹（只打开页面，不修改任何设置）
    func openFilesAndFoldersPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
            NSWorkspace.shared.open(url)
        }
    }

    private func clearLocalFilesWarning(note: String) {
        if localFilesWarning != nil {
            localFilesWarning = nil
            localFilesWarningIsProtectedDir = false
            appendConsole("[启动] " + note + "\n")
        }
    }

    /// 用后台读到的本地数据更新实例列表，保留已有的运行状态、IP 报告和桌面模式。
    private func applyLocalSnapshots(_ snaps: [LocalInstanceSnapshot], keepRuntimeState: Bool) {
        guard !snaps.isEmpty else { return }
        let wasPlaceholder = showingPlaceholderInstances
        instances = snaps.map { snap in
            let prev = wasPlaceholder ? nil : instances.first(where: { $0.name == snap.name })
            return makeInstance(name: snap.name, envMap: snap.envMap, savedNodes: snap.nodes,
                                summary: prev?.nodeSummary ?? NodeSummary(),
                                running: prev?.isRunning ?? false,
                                geo: prev?.geoState ?? GeoState(),
                                prev: prev)
        }
        showingPlaceholderInstances = false
    }

    private func makeInstance(name: String, envMap: [String: String], savedNodes: [ImportedNode],
                              summary: NodeSummary, running: Bool, geo: GeoState,
                              prev: CageInstance?) -> CageInstance {
        let targetCC = envMap["TARGET_COUNTRY"]?.nonEmpty ?? "US"
        let lockedCC = envMap["LOCKED_COUNTRY"]?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        let selNodeID = envMap["SELECTED_NODE_ID"]?.nonEmpty ?? prev?.selectedNodeID ?? savedNodes.first?.id ?? ""
        let port = Int(envMap["DESKTOP_PORT"] ?? "3000") ?? 3000
        return CageInstance(
            name: name,
            port: port,
            hostname: envMap["BOX_HOSTNAME"] ?? "workstation",
            macAddress: envMap["NET_MAC_ADDRESS"] ?? "00:1b:21:8a:4c:2e",
            webUser: envMap["WEB_USER"]?.nonEmpty ?? "desktop",
            webPassword: envMap["WEB_PASSWORD"] ?? "",
            dataVolume: envMap["DATA_VOLUME"]?.nonEmpty ?? (name == "default" ? "desktop_config" : "desktop-\(name)_config"),
            targetCountry: targetCC,
            lockedCountry: lockedCC.isEmpty ? (prev?.lockedCountry ?? "") : lockedCC,
            directNodeURI: envMap["DIRECT_NODE_URI"] ?? "",
            buildProxyURL: envMap["PROXY_URL"] ?? "",
            geoAutoSync: (envMap["GEO_AUTO_SYNC"] ?? "true") != "false",
            geoLangMode: GeoSyncMode(rawValue: envMap["GEO_LANG_MODE"] ?? "auto") ?? .auto,
            manualTZ: envMap["MANUAL_TZ"]?.nonEmpty ?? TargetRegion.region(for: targetCC).defaultTZ,
            manualLang: envMap["MANUAL_LANG"]?.nonEmpty ?? TargetRegion.region(for: targetCC).defaultLocale,
            boxScale: Int(envMap["BOX_SCALE"] ?? "2") ?? 2,
            memLimit: envMap["MEM_LIMIT"]?.nonEmpty ?? "6g",
            enableHostrun: (envMap["ENABLE_HOSTRUN"] ?? "false") == "true",
            codeDir: envMap["CODE_DIR"] ?? "",
            skillsDir: envMap["SKILLS_DIR"] ?? "",
            downloadsDir: envMap["DOWNLOADS_DIR"] ?? "",
            nodeSummary: summary,
            importedNodes: savedNodes,
            selectedNodeID: selNodeID,
            isRunning: running,
            geoState: geo,
            ipReport: prev?.ipReport,
            ipReportNodeFingerprint: prev?.ipReportNodeFingerprint ?? "",
            ipReportAuditedAt: prev?.ipReportAuditedAt,
            workspaceMode: prev?.workspaceMode ?? .launchpad,
            isMockSandboxDesktop: prev?.isMockSandboxDesktop ?? false,
            mutationEpoch: prev?.mutationEpoch ?? 0
        )
    }

    func refreshDockerStatus() async {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var candidates: [String] = []
        if !customDockerBinaryPath.isEmpty {
            candidates.append(customDockerBinaryPath)
        }
        candidates.append(contentsOf: [
            "\(home)/.orbstack/bin/docker",
            "/opt/homebrew/bin/docker",
            "/usr/local/bin/docker",
            "/Applications/Docker.app/Contents/Resources/bin/docker",
            "\(home)/Applications/Docker.app/Contents/Resources/bin/docker",
            "\(home)/.rd/bin/docker"
        ])
        let bin = candidates.first { fm.isExecutableFile(atPath: $0) } ?? ""
        let hasOrb = fm.fileExists(atPath: "/Applications/OrbStack.app") || fm.fileExists(atPath: "\(home)/Applications/OrbStack.app")
        let hasDockerApp = fm.fileExists(atPath: "/Applications/Docker.app") || fm.fileExists(atPath: "\(home)/Applications/Docker.app")
        let hasRancher = fm.fileExists(atPath: "/Applications/Rancher Desktop.app") || fm.fileExists(atPath: "\(home)/Applications/Rancher Desktop.app")

        defer { hasCheckedDocker = true }

        if bin.isEmpty && !hasOrb && !hasDockerApp && !hasRancher {
            dockerInfo = DockerRuntimeInfo(isInstalled: false, isRunning: false, providerName: "未安装 OrbStack / Docker", binaryPath: "", serverVersion: "")
            return
        }
        let provider = hasOrb ? "OrbStack" : (hasDockerApp ? "Docker Desktop" : (hasRancher ? "Rancher Desktop" : "Docker Engine"))
        let res = await runQuickCommand(["docker", "info", "--format", "{{.ServerVersion}}"], timeout: 10)
        if res.exitCode == -2 {
            // 命令超时不等于没装：保留已安装的判断，标为未启动/无响应，避免显示「未安装」误导用户
            dockerInfo = DockerRuntimeInfo(isInstalled: true, isRunning: false, providerName: provider, binaryPath: bin, serverVersion: "")
            dockerStatusTimedOut = true
            return
        }
        dockerStatusTimedOut = false
        if res.exitCode == 0 {
            dockerInfo = DockerRuntimeInfo(isInstalled: true, isRunning: true, providerName: provider, binaryPath: bin, serverVersion: res.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            dockerInfo = DockerRuntimeInfo(isInstalled: true, isRunning: false, providerName: provider, binaryPath: bin, serverVersion: "")
        }
    }

    /// 深度扫描本机已安装的容器引擎（含常见安装路径 + macOS Spotlight 检索非标准目录的 OrbStack / Docker.app）
    func scanForContainerEngines() async {
        guard !isScanningDocker else { return }
        isScanningDocker = true
        defer { isScanningDocker = false }

        let fm = FileManager.default
        // 先跑一轮常规路径检测
        await refreshDockerStatus()
        if dockerInfo.isInstalled {
            if dockerInfo.isRunning {
                showToast("已扫描到 \(dockerInfo.providerName)（运行中 v\(dockerInfo.serverVersion)）")
            } else {
                showToast("已扫描到 \(dockerInfo.providerName)（已安装，未启动）")
            }
            return
        }

        // 若常规目录未找到，使用 macOS Spotlight (mdfind) 搜索自定义安装路径下的 OrbStack / Docker.app
        let orbFind = await runQuickCommand(["/usr/bin/mdfind", "kMDItemCFBundleIdentifier == 'dev.kdrag0n.MacVirt'"], timeout: 6)
        let dockerFind = await runQuickCommand(["/usr/bin/mdfind", "kMDItemCFBundleIdentifier == 'com.docker.docker'"], timeout: 6)

        let orbApp = orbFind.stdout.components(separatedBy: .newlines).first(where: { $0.hasSuffix(".app") && fm.fileExists(atPath: $0) })
        let dockerApp = dockerFind.stdout.components(separatedBy: .newlines).first(where: { $0.hasSuffix(".app") && fm.fileExists(atPath: $0) })

        if let app = orbApp {
            let embeddedBin = "\(app)/Contents/MacOS/bin/docker"
            if fm.isExecutableFile(atPath: embeddedBin) {
                customDockerBinaryPath = embeddedBin
                UserDefaults.standard.set(embeddedBin, forKey: customDockerPathKey)
            }
            await refreshDockerStatus()
            if !dockerInfo.isInstalled {
                dockerInfo = DockerRuntimeInfo(isInstalled: true, isRunning: false, providerName: "OrbStack", binaryPath: customDockerBinaryPath, serverVersion: "")
            }
            showToast("扫描成功：在 \(app) 发现 OrbStack")
            return
        }

        if let app = dockerApp {
            let embeddedBin = "\(app)/Contents/Resources/bin/docker"
            if fm.isExecutableFile(atPath: embeddedBin) {
                customDockerBinaryPath = embeddedBin
                UserDefaults.standard.set(embeddedBin, forKey: customDockerPathKey)
            }
            await refreshDockerStatus()
            if !dockerInfo.isInstalled {
                dockerInfo = DockerRuntimeInfo(isInstalled: true, isRunning: false, providerName: "Docker Desktop", binaryPath: customDockerBinaryPath, serverVersion: "")
            }
            showToast("扫描成功：在 \(app) 发现 Docker Desktop")
            return
        }

        showToast("未扫描到已安装的 OrbStack 或 Docker，请点击上方按钮下载安装")
    }

    /// 让用户手动指定已安装的 OrbStack.app / Docker.app 或 docker 可执行文件
    func locateDockerEngineManually() {
        let panel = NSOpenPanel()
        panel.title = "选择已安装的 OrbStack / Docker 应用或 docker 可执行文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let fm = FileManager.default
        let path = url.path
        var resolvedBin = ""
        if path.hasSuffix(".app") {
            let candidates = [
                "\(path)/Contents/Resources/bin/docker",
                "\(path)/Contents/MacOS/bin/docker",
                "\(fm.homeDirectoryForCurrentUser.path)/.orbstack/bin/docker"
            ]
            resolvedBin = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) ?? ""
        } else if fm.isExecutableFile(atPath: path) {
            resolvedBin = path
        }

        if !resolvedBin.isEmpty {
            customDockerBinaryPath = resolvedBin
            UserDefaults.standard.set(resolvedBin, forKey: customDockerPathKey)
        }

        Task {
            await refreshDockerStatus()
            if !dockerInfo.isInstalled && path.hasSuffix(".app") {
                let name = url.deletingPathExtension().lastPathComponent
                dockerInfo = DockerRuntimeInfo(isInstalled: true, isRunning: false, providerName: name, binaryPath: resolvedBin, serverVersion: "")
            }
            showToast(dockerInfo.isInstalled ? "已定位容器引擎：\(dockerInfo.providerName)" : "所选文件不是有效的 Docker / OrbStack 引擎")
        }
    }

    func reloadInstances() async {
        // .env / nodes.json 在后台读取并限时；超时则保留当前列表（至少是「默认桌面」）并提示
        let ws = workspaceURL
        localLoadGeneration += 1
        let gen = localLoadGeneration
        guard let snaps = await LocalFileLoader.run(onLate: { [weak self] (_: [LocalInstanceSnapshot]) in
            guard let self, self.localLoadGeneration == gen else { return }
            self.clearLocalFilesWarning(note: "本地节点列表读取已完成，正在刷新实例。")
            Task { await self.reloadInstances() }
        }, {
            LocalFileLoader.snapshots(workspace: ws, ensureIdentityFirst: true)
        }) else {
            setLocalFilesTimeoutWarning()
            appendConsole("[刷新] " + Self.localFilesTimeoutMessage + "\n")
            if instances.isEmpty {
                instances = [Self.placeholderInstance(name: "default")]
            }
            return
        }
        clearLocalFilesWarning(note: "本地节点列表读取已完成，实例信息已更新。")
        var snapByName: [String: LocalInstanceSnapshot] = [:]
        for sn in snaps { snapByName[sn.name] = sn }
        let names = snaps.map { $0.name }
        let startEpochs: [String: Int] = Dictionary(uniqueKeysWithValues: instances.map { ($0.name, $0.mutationEpoch) })

        var loaded: [CageInstance] = []
        for name in names {
            let envMap = snapByName[name]?.envMap ?? [:]
            let sbURL = singBoxURL(for: name, envMap: envMap)
            let summary = await inspectSingBox(at: sbURL, timeout: 10)
            let proj = name == "default" ? "claudesafe" : "claudesafe-\(name)"
            let running = dockerInfo.isRunning ? await hasRunningProjectContainers(projectName: proj) : false
            var geo = GeoState()
            if running && dockerInfo.isRunning {
                let desktopName = "\(proj)-desktop-1"
                if await isSpecificContainerRunning(desktopName) {
                    geo = await readLiveGeoState(instanceName: name)
                }
            }
            let latestPrev = instances.first(where: { $0.name == name })
            let savedNodes = snapByName[name]?.nodes ?? []
            var inst = makeInstance(
                name: name,
                envMap: envMap,
                savedNodes: savedNodes,
                summary: summary,
                running: running,
                geo: geo,
                prev: latestPrev
            )
            // 若在上方 await 期间用户在界面上修改了该实例配置，保留最新的内存配置字段，防止旧快照回滚覆盖
            if let latestPrev, let startEpoch = startEpochs[name], latestPrev.mutationEpoch != startEpoch {
                inst.targetCountry = latestPrev.targetCountry
                inst.lockedCountry = latestPrev.lockedCountry
                inst.importedNodes = latestPrev.importedNodes
                inst.selectedNodeID = latestPrev.selectedNodeID
                inst.nodeSummary = latestPrev.nodeSummary
                inst.ipReport = latestPrev.ipReport
                inst.ipReportNodeFingerprint = latestPrev.ipReportNodeFingerprint
                inst.ipReportAuditedAt = latestPrev.ipReportAuditedAt
                inst.workspaceMode = latestPrev.workspaceMode
                inst.isMockSandboxDesktop = latestPrev.isMockSandboxDesktop
                inst.mutationEpoch = latestPrev.mutationEpoch
            }
            loaded.append(inst)
        }
        self.instances = loaded.isEmpty ? [Self.placeholderInstance(name: "default")] : loaded
        showingPlaceholderInstances = loaded.isEmpty
    }

    // MARK: - Env & Identity

    func envURL(for name: String) -> URL {
        name == "default"
            ? workspaceURL.appendingPathComponent(".env")
            : workspaceURL.appendingPathComponent("instances/\(name)/.env")
    }

    /// 只按传入的 env 计算路径，不读磁盘（兼容绝对路径与相对路径）。
    func singBoxURL(for name: String, envMap: [String: String]) -> URL {
        let map = envMap
        if let custom = map["SINGBOX_CONFIG"], !custom.isEmpty {
            if custom.hasPrefix("/") {
                return URL(fileURLWithPath: custom)
            }
            let clean = custom.hasPrefix("./") ? String(custom.dropFirst(2)) : custom
            return workspaceURL.appendingPathComponent(clean)
        }
        return name == "default"
            ? workspaceURL.appendingPathComponent("net/sing-box.json")
            : workspaceURL.appendingPathComponent("instances/\(name)/sing-box.json")
    }

    /// 后台读取 .env；超时返回 nil。
    func readEnvFile(for name: String) async -> [String: String]? {
        let ws = workspaceURL
        return await localFileOp("读取本地配置") { LocalFileLoader.readEnv(workspace: ws, name: name) }
    }

    /// 后台合并写入 .env；超时返回 false（写入仍在后台排队，完成后会刷新实例）。
    @discardableResult
    func updateEnvValues(for name: String, updates: [String: String]) async -> Bool {
        let ws = workspaceURL
        let ok = await localFileOp("保存本地配置", onLate: { [weak self] (_: Bool) in
            guard let self else { return }
            Task { await self.reloadInstances() }
        }) { () -> Bool in
            LocalFileLoader.writeEnv(workspace: ws, name: name, updates: updates)
            return true
        }
        return ok ?? false
    }

    /// 后台读取该实例的 env，再算出 sing-box 配置路径；超时返回 nil。
    func resolvedSingBoxURL(for name: String) async -> URL? {
        guard let env = await readEnvFile(for: name) else { return nil }
        return singBoxURL(for: name, envMap: env)
    }
}
