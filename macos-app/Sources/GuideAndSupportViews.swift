import AppKit
import SwiftUI

struct CSBackToDefaultInstanceButton: View {
    @ObservedObject var engine: EngineController
    var body: some View {
        Button {
            let target = engine.instances.contains(where: { $0.name == engine.lastSelectedInstanceName })
                ? engine.lastSelectedInstanceName
                : (engine.instances.first?.name ?? "default")
            engine.selection = .instance(target)
        } label: {
            Label("返回配置", systemImage: "chevron.left")
        }
        .buttonStyle(.link)
        .help("返回刚才选中的隔离桌面配置页")
    }
}

struct DockerEngineDetailView: View {
    @ObservedObject var engine: EngineController
    @State private var isRecheckingDocker = false
    @State private var dockerRecheckResult: String?

    static func recheckTimeText() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: Date())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CSBackToDefaultInstanceButton(engine: engine)
                .padding(.horizontal, 20)
                .padding(.top, 14)
        Form {
            Section("当前容器运行引擎") {
                LabeledContent("引擎类型") { Text(engine.dockerInfo.providerName).fontWeight(.medium) }
                LabeledContent("状态") {
                    StatusBadge(
                        title: engine.dockerInfo.isRunning ? "运行中 v\(engine.dockerInfo.serverVersion)" : (engine.dockerStatusTimedOut ? "检测超时，状态未知" : (engine.dockerInfo.isInstalled ? "未启动" : "未安装")),
                        color: engine.dockerInfo.isRunning ? .green : .orange
                    )
                }
                HStack(spacing: 10) {
                    if engine.dockerInfo.isInstalled && !engine.dockerInfo.isRunning {
                        Button("启动 \(engine.dockerInfo.providerName)") {
                            Task { await engine.startDockerRuntime() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(CSColor.brandAccent)
                    }
                    Button {
                        isRecheckingDocker = true
                        Task {
                            await engine.scanForContainerEngines()
                            await engine.refreshAll()
                            isRecheckingDocker = false
                            let info = engine.dockerInfo
                            dockerRecheckResult = "\(Self.recheckTimeText()) 扫描完成：" + (engine.dockerStatusTimedOut ? "Docker 检测命令超过 10 秒没有返回，无法确认引擎状态，请稍后再试" : info.isRunning ? "\(info.providerName) 运行中 v\(info.serverVersion)" : (info.isInstalled ? "\(info.providerName) 已安装但未启动" : "未扫描到 OrbStack / Docker"))
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if isRecheckingDocker || engine.isScanningDocker { ProgressView().controlSize(.small) }
                            Text(isRecheckingDocker || engine.isScanningDocker ? "扫描中…" : "扫描本机容器")
                        }
                    }
                    .disabled(isRecheckingDocker || engine.isScanningDocker)

                    Button("手动指定路径…") {
                        engine.locateDockerEngineManually()
                    }
                    .disabled(isRecheckingDocker || engine.isScanningDocker)

                    if let r = dockerRecheckResult {
                        Text(r).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Section("安装推荐") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Apple Silicon Mac 强烈推荐安装 OrbStack")
                        .font(.headline)
                    Text("启动仅需 2 秒、空闲内存占用极低，完美运行 ClaudeSafe 双容器硬熔断隔离环境。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        Button("下载 OrbStack") {
                            if let u = URL(string: "https://orbstack.dev") { NSWorkspace.shared.open(u) }
                        }
                        Button("下载 Docker Desktop") {
                            if let u = URL(string: "https://www.docker.com/products/docker-desktop/") { NSWorkspace.shared.open(u) }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .formStyle(.grouped)
    }
}
    }


struct AntiBanGuideDetailView: View {
    @ObservedObject var engine: EngineController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                CSBackToDefaultInstanceButton(engine: engine)
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Claude 注册到美区内购订阅全流程清单")
                            .font(.title2.weight(.bold))
                        Text("这是手动勾选的进度清单，由您自行勾选记录，不代表系统已核对完成。请确保网络、隔离桌面与移动支付链路零失误：")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("重温四条防封铁律") {
                        engine.showAntiBanPledgeSheet = true
                    }
                }

                ForEach(AntiBanStep.allSteps) { step in
                    let isDone = engine.completedSteps.contains(step.id)
                    HStack(alignment: .top, spacing: 12) {
                        Button {
                            engine.toggleChecklistStep(step.id)
                        } label: {
                            Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                                .font(.title2)
                                .foregroundStyle(isDone ? .green : .secondary)
                        }
                        .buttonStyle(.plain)

                        VStack(alignment: .leading, spacing: 5) {
                            Text("第 \(step.stepNumber) 步 · \(step.title)")
                                .font(.headline)
                                .strikethrough(isDone, color: .secondary)
                            Text(step.subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            ForEach(step.detailPoints, id: \.self) { pt in
                                Text("• \(pt)").font(.callout)
                            }
                            if let warn = step.warningNote {
                                Text("⚠️ \(warn)")
                                    .font(.caption)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
                }
            }
            .padding(24)
        }
    }
}

struct ConsoleDrawerView: View {
    @ObservedObject var engine: EngineController

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("实时运行日志", systemImage: "terminal.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("清空") { engine.consoleLog = "" }.controlSize(.small)
                Button { engine.showConsole = false } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(.bar)

            Divider()

            ScrollView {
                Text(engine.consoleLog.isEmpty ? "暂无日志输出。" : engine.consoleLog)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
    }
}

struct FolderPickerRow: View {
    let label: String
    @Binding var path: String
    let onChange: () -> Void

    var body: some View {
        LabeledContent(label) {
            HStack(spacing: 8) {
                Text(path.isEmpty ? "未挂载（安全空卷）" : path)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("选择…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    if panel.runModal() == .OK, let url = panel.url {
                        path = url.path
                        onChange()
                    }
                }
                .controlSize(.small)
                if !path.isEmpty {
                    Button("清除") { path = ""; onChange() }.controlSize(.small)
                }
            }
        }
    }
}

struct StatusBadge: View {
    let title: String
    let color: Color

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
    }
}

struct ToastBanner: View {
    let item: ToastItem

    private var iconName: String {
        switch item.style {
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    private var iconColor: Color {
        switch item.style {
        case .success: return CSColor.good
        case .warning: return CSColor.warn
        case .error: return CSColor.danger
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: iconName).foregroundStyle(iconColor)
            Text(item.text).font(.callout.weight(.medium))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
    }
}

struct LocalFilesWarningBanner: View {
    let text: String
    @ObservedObject var engine: EngineController
    var showRecoveryActions: Bool = false
    @State private var retrying = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(CSColor.warn)
            Text(text)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if showRecoveryActions {
                Button("打开隐私设置") {
                    engine.openFilesAndFoldersPrivacySettings()
                }
                .controlSize(.small)
                .help("打开 系统设置 → 隐私与安全性 → 文件与文件夹")
                Button(retrying ? "正在重试…" : "重试读取") {
                    retrying = true
                    Task {
                        await engine.retryLocalFilesLoad()
                        retrying = false
                    }
                }
                .controlSize(.small)
                .disabled(retrying)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(CSColor.warn.opacity(0.12))
    }
}

struct MountMismatchBanner: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(text)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.10))
    }
}

struct ContentUnavailablePlaceholder: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "desktopcomputer").font(.largeTitle).foregroundStyle(.secondary)
            Text("请从左侧选择一个隔离实例").foregroundStyle(.secondary)
        }
    }
}

extension String {
    func nonEmptyFallback(_ fallback: String) -> String {
        isEmpty ? fallback : self
    }
}
