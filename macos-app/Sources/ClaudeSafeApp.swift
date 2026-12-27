import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var engine: EngineController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine?.stopAllContainersOnTerminate()
    }
}

@main
struct ClaudeSafeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var engine = EngineController()

    var body: some Scene {
        Window("ClaudeSafe 隔离桌面", id: "main") {
            MainWindowView(engine: engine)
                .onAppear {
                    appDelegate.engine = engine
                }
        }
        .defaultSize(width: 1060, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {}

            CommandMenu("隔离桌面") {
                OpenMainWindowMenuButton()

                Divider()

                Button(enterMenuTitle) {
                    if let inst = currentSelectedInstance {
                        Task { await engine.requestEnterFromMenu(inst) }
                    }
                }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(currentSelectedInstance == nil || engine.isBusy)

                Button("仅运行三阶段 IP 质量检测") {
                    if let inst = currentSelectedInstance {
                        Task { _ = await engine.runThreeStageIPAudit(for: inst) }
                    }
                }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(currentSelectedInstance == nil || engine.isBusy)

                Button("查看防封规范与免责声明") {
                    engine.showAntiBanPledgeSheet = true
                }

                Divider()

                Button(engine.showConsole ? "隐藏实时控制台" : "显示实时控制台") {
                    engine.showConsole.toggle()
                }
                .keyboardShortcut("j", modifiers: [.command])
            }

            if engine.developerMode {
                CommandMenu("开发调试") {
                    DevWindowMenuButton(engine: engine)
                }
            }
        }

        // 独立隔离桌面操作窗口（默认画布对应主流 1280×800 / Retina 2560×1600 比例，支持任意动态缩放）
        WindowGroup("ClaudeSafe 隔离桌面窗口", id: "isolated-desktop", for: String.self) { $instanceName in
            IsolatedDesktopWindowContainer(engine: engine, instanceName: instanceName)
        }
        .defaultSize(width: 1280, height: 842)
        .commandsRemoved()

        // 独立开发者测试与三阶段 IP 实测窗口
        Window("ClaudeSafe 开发者测试中心", id: "developer-test") {
            DeveloperTestWindowView(engine: engine)
        }
        .defaultSize(width: 860, height: 620)
        .commandsRemoved()
    }

    private var enterMenuTitle: String {
        if let inst = currentSelectedInstance, !engine.developerMode, let rep = inst.ipReport,
           !rep.region_matched, !rep.isHardBlocked {
            return "核对 IP 评分（地区不一致，⌘R 不会跳过；如仍要进入请点界面上的「仍进入桌面」）"
        }
        return "核对 IP 评分并进入隔离桌面"
    }

    private var currentSelectedInstance: CageInstance? {
        if case .instance(let name) = engine.selection {
            return engine.instances.first(where: { $0.name == name })
        }
        return nil
    }
}

private struct OpenMainWindowMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("显示主配置窗口") {
            openWindow(id: "main")
        }
        .keyboardShortcut("0", modifiers: [.command])
    }
}

private struct DevWindowMenuButton: View {
    @ObservedObject var engine: EngineController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("打开开发者测试窗口") {
            openWindow(id: "developer-test")
        }
        .keyboardShortcut("d", modifiers: [.command, .shift])

        Divider()

        Button("重置并弹出首次防封确认向导") {
            engine.resetOnboardingPledge()
        }

        Button("直接进入内嵌桌面沙盒预览") {
            if case .instance(let name) = engine.selection {
                engine.enterSandboxDesktopPreview(for: name)
            } else {
                engine.showToast("请先在侧栏选择一个隔离桌面实例，再进入沙盒预览", style: .warning)
            }
        }
        .disabled({ if case .instance = engine.selection { return false } else { return true } }())
    }
}
