import SwiftUI

// MARK: - Refined Native macOS Sidebar

struct SidebarView: View {
    @ObservedObject var engine: EngineController
    @Binding var showingNewInstanceSheet: Bool
    @State private var pendingResetInstance: CageInstance?
    @State private var pendingDeleteInstance: CageInstance?

    var body: some View {
        List(selection: $engine.selection) {
            Section("隔离桌面实例") {
                ForEach(engine.instances) { inst in
                    NavigationLink(value: SidebarSelection.instance(inst.name)) {
                        HStack(spacing: 8) {
                            VStack(spacing: 1) {
                                RegionBadgeView(region: inst.targetRegionInfo, compact: true)
                                Text("目标")
                                    .font(.system(size: 8.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                            .fixedSize()

                            VStack(alignment: .leading, spacing: 2.5) {
                                HStack(spacing: 5) {
                                    Text(inst.name == "default" ? "默认桌面" : inst.name)
                                        .font(.system(size: 13, weight: .medium))
                                        .lineLimit(1)
                                    Circle()
                                        .fill(inst.isRunning || inst.isMockSandboxDesktop ? CSColor.good : Color.secondary.opacity(0.28))
                                        .frame(width: 6.5, height: 6.5)
                                }
                                Text(instanceSubtitle(for: inst))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .layoutPriority(1)

                            Spacer(minLength: 4)

                            if let score = inst.ipReport?.score {
                                CSScorePill(score: score, compact: true)
                                    .fixedSize()
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .contextMenu {
                        Button("重置桌面环境…", role: .destructive) {
                            pendingResetInstance = inst
                        }
                        .disabled(engine.isBusy)

                        if inst.name != "default" {
                            Button("删除隔离桌面…", role: .destructive) {
                                pendingDeleteInstance = inst
                            }
                            .disabled(engine.isBusy)
                        }
                    }
                }
            }

            Section("指南与环境") {
                NavigationLink(value: SidebarSelection.antiBanGuide) {
                    HStack(spacing: 8) {
                        Image(systemName: "checklist.checked")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(CSColor.brandAccent)
                            .frame(width: 18)
                        Text("订阅全流程清单")
                            .font(.system(size: 13))
                            .lineLimit(1)
                        Spacer()
                        Text("手动 \(engine.completedSteps.count)/\(AntiBanStep.allSteps.count)")
                            .help("手动勾选的进度，不代表系统已核对完成")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(CSColor.subtleFill, in: Capsule())
                    }
                    .padding(.vertical, 2)
                }

                NavigationLink(value: SidebarSelection.dockerEngine) {
                    HStack(spacing: 8) {
                        Image(systemName: "shippingbox")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(engine.dockerInfo.isRunning ? CSColor.good : CSColor.warn)
                            .frame(width: 18)
                        Text(engine.dockerInfo.isRunning ? "\(engine.dockerInfo.providerName) 就绪" : "Docker 引擎状态")
                            .font(.system(size: 13))
                            .lineLimit(1)
                        Spacer()
                        Circle()
                            .fill(engine.dockerInfo.isRunning ? CSColor.good : CSColor.warn)
                            .frame(width: 6.5, height: 6.5)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Divider()
                    .overlay(CSColor.hairlineBorder)
                Button {
                    showingNewInstanceSheet = true
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(CSColor.brandAccent)
                        Text("新建多账号隔离桌面")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.86))
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(.bar)
            }
        }
        .confirmationDialog(
            "确定彻底重置「\(pendingResetInstance?.displayTitle ?? "")」隔离环境？",
            isPresented: Binding(
                get: { pendingResetInstance != nil },
                set: { if !$0 { pendingResetInstance = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("确认重置并清除数据卷", role: .destructive) {
                if let inst = pendingResetInstance {
                    pendingResetInstance = nil
                    Task { await engine.resetInstanceEnvironment(inst) }
                }
            }
            Button("取消", role: .cancel) { pendingResetInstance = nil }
        } message: {
            Text("将清空该实例的浏览器缓存与容器文件、重新生成随机主机名/MAC 并解除归属地锁（节点列表保留）。")
        }
        .confirmationDialog(
            "确定永久删除隔离桌面「\(pendingDeleteInstance?.name ?? "")」？",
            isPresented: Binding(
                get: { pendingDeleteInstance != nil },
                set: { if !$0 { pendingDeleteInstance = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("确认永久删除", role: .destructive) {
                if let inst = pendingDeleteInstance {
                    pendingDeleteInstance = nil
                    Task { await engine.deleteInstance(inst) }
                }
            }
            Button("取消", role: .cancel) { pendingDeleteInstance = nil }
        } message: {
            Text("将停止并移除该实例的全部容器、专属数据卷和本地配置文件，操作不可撤销。")
        }
    }

    private func instanceSubtitle(for inst: CageInstance) -> String {
        if inst.workspaceMode == .embeddedDesktop {
            return "隔离桌面使用中"
        }
        if inst.isRunning {
            return "后台容器运行中 · \(inst.nodeSummary.protocol_label)"
        }
        if inst.nodeSummary.isConfigured {
            return inst.nodeSummary.protocol_label
        }
        return "待配置直连节点"
    }
}
