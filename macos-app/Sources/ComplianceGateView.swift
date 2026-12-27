import SwiftUI

// MARK: - First-Launch Mandatory Disclaimer & Anti-Ban Compliance Sheet

struct AntiBanPledgeOnboardingSheet: View {
    @ObservedObject var engine: EngineController
    @Environment(\.dismiss) private var dismiss
    @State private var checkedConfirm: Bool = false
    @State private var selectedSection: Int = 0

    private static let disclaimerClauses: [(title: String, body: String)] = [
        (
            "1. 工具定位与合规使用",
            "ClaudeSafe 仅作为本地容器化隔离桌面与网络环境自检辅助工具，不提供任何海外服务器、代理节点、账号代购、代充或身份验证（KYC）服务。请您在使用过程中严格遵守所在地及目标服务商的相关法律法规与服务条款。"
        ),
        (
            "2. 风控与账号安全免责",
            "第三方平台（如 Claude 等）的风控策略会动态调整，涉及出口 IP 历史记录、支付渠道、设备环境及使用行为等多重因素。本软件提供的隔离环境与三阶段 IP 检测结果仅供参考，无法保证绝对不触发风控、KYC 或封号；由此产生的任何账号或资金损失均由您自行承担，本软件及开发者不对此负责。"
        ),
        (
            "3. 单桌面地区锁定与跨区风险",
            "每个隔离桌面建议长期固定在同一国家或地区使用。如您执意在已有桌面内跨国家/地区切换（例如从美国切换至其他地区）或强行进入地区不一致的节点，由此引发的异地风控或封号后果需由您自行承担，我们不对此负责。"
        ),
        (
            "4. 本地隐私与数据保管",
            "您的节点配置、参数密钥及容器数据均保存在您本机的 Mac 磁盘与本地容器中，本软件不会上传、采集您的账号凭据或聊天内容。请您自行妥善保管本地配置与重要文件。"
        )
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(CSColor.brandGradient)
                        .frame(width: 46, height: 46)
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("欢迎使用 ClaudeSafe：免责声明与防封规范")
                        .font(.title3.weight(.bold))
                    Text("在您首次进入本应用前，请先阅读并确认《免责声明》与防封核心规范（确认后后续启动不再重复弹出）：")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Picker("", selection: $selectedSection) {
                Text("免责声明（必读）").tag(0)
                Text("四条防封铁律").tag(1)
                Text("订阅 6 步规范").tag(2)
            }
            .pickerStyle(.segmented)

            ScrollView {
                if selectedSection == 0 {
                    VStack(spacing: 10) {
                        ForEach(Array(Self.disclaimerClauses.enumerated()), id: \.offset) { _, clause in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(clause.title)
                                    .font(.callout.weight(.semibold))
                                Text(clause.body)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(CSColor.subtleFill, in: RoundedRectangle(cornerRadius: CSRadius.md, style: .continuous))
                        }
                    }
                } else if selectedSection == 1 {
                    VStack(spacing: 9) {
                        ForEach(AntiBanPledgeItem.coreRules) { item in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(CSColor.brandAccent)
                                    .frame(width: 26, height: 26)
                                    .background(CSColor.brandAccentSoft, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    .padding(.top, 1)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title)
                                        .font(.callout.weight(.semibold))
                                    Text(item.detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(CSColor.subtleFill, in: RoundedRectangle(cornerRadius: CSRadius.md, style: .continuous))
                        }
                    }
                } else {
                    VStack(spacing: 8) {
                        ForEach(AntiBanStep.allSteps) { step in
                            HStack(alignment: .top, spacing: 10) {
                                Text("\(step.stepNumber)")
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .frame(width: 22, height: 22)
                                    .background(CSColor.brandAccent, in: Circle())
                                    .padding(.top, 1)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(step.title)
                                        .font(.callout.weight(.semibold))
                                    Text(step.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if let warn = step.warningNote {
                                        Label(warn, systemImage: "exclamationmark.triangle.fill")
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(CSColor.warn)
                                            .padding(.top, 1)
                                    }
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(CSColor.subtleFill, in: RoundedRectangle(cornerRadius: CSRadius.md, style: .continuous))
                        }
                    }
                }
            }
            .frame(maxHeight: 330)

            Divider()

            if !engine.hasConfirmedAntiBanPledge {
                Toggle(isOn: $checkedConfirm) {
                    Text("我已仔细阅读并同意以上《免责声明》与防封规范，知晓 IP 检测仅供参考、跨地区使用或环境异常引发的后果由本人自行承担")
                        .font(.callout.weight(.medium))
                }
                .toggleStyle(.checkbox)
            } else {
                Label("您已确认过以上《免责声明》与防封规范", systemImage: "checkmark.seal.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(CSColor.good)
            }

            HStack {
                if engine.hasConfirmedAntiBanPledge {
                    Spacer()
                    Button("关闭") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .tint(CSColor.brandAccent)
                        .controlSize(.large)
                        .keyboardShortcut(.cancelAction)
                } else {
                    Button(selectedSection == 0 ? "查看四条防封铁律 →" : (selectedSection == 1 ? "查看订阅 6 步规范 →" : "← 返回免责声明")) {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            selectedSection = (selectedSection + 1) % 3
                        }
                    }
                    .buttonStyle(.link)
                    .font(.callout)

                    Spacer()

                    Button {
                        engine.confirmAntiBanPledge()
                        dismiss()
                    } label: {
                        Text("同意免责声明并开始使用")
                            .fontWeight(.semibold)
                            .padding(.horizontal, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(CSColor.brandAccent)
                    .controlSize(.large)
                    .disabled(!checkedConfirm)
                }
            }
        }
        .padding(24)
        .frame(width: 680)
        .onAppear {
            checkedConfirm = engine.hasConfirmedAntiBanPledge
        }
    }
}

// MARK: - Inline Compliance Gate for First-Time Testing Stage (Developer Test Window)

struct TestingStageComplianceGate: View {
    @ObservedObject var engine: EngineController
    @State private var acknowledged: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "shield.lefthalf.filled.badge.checkmark")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(CSColor.brandAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("首次使用测试中心：请您先确认免责声明与防封规范")
                        .font(.headline)
                    Text("为避免测试阶段误用脏 IP 或在宿主机点开验证链接导致风控，请您先阅读并确认以下关键规范后再解锁测试功能。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(spacing: 8) {
                ForEach(AntiBanPledgeItem.coreRules) { rule in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: rule.icon)
                            .font(.callout)
                            .foregroundStyle(CSColor.brandAccent)
                            .frame(width: 20)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.title)
                                .font(.callout.weight(.semibold))
                            Text(rule.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(CSColor.subtleFill, in: RoundedRectangle(cornerRadius: CSRadius.md, style: .continuous))
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "checklist")
                    .foregroundStyle(CSColor.brandAccent)
                Text("完整订阅 6 步流程（独享节点 → 三阶段 IP 检测 → 隔离桌面邮箱注册 → 干净真机礼品卡内购 → 卸载手机端）可随时在主窗口左侧「订阅全流程清单」查看。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CSColor.brandAccentSoft, in: RoundedRectangle(cornerRadius: CSRadius.sm, style: .continuous))

            Toggle(isOn: $acknowledged) {
                Text("我已阅读并同意免责声明与防封规范，确认在测试阶段同样遵守环境与 IP 隔离原则")
                    .font(.callout.weight(.medium))
            }
            .toggleStyle(.checkbox)

            HStack {
                Spacer()
                Button {
                    if !engine.hasConfirmedAntiBanPledge {
                        engine.confirmAntiBanPledge()
                    }
                    engine.confirmTestingStageRules()
                } label: {
                    Text("确认并解锁测试中心")
                        .fontWeight(.semibold)
                        .padding(.horizontal, 14)
                }
                .buttonStyle(.borderedProminent)
                .tint(CSColor.brandAccent)
                .controlSize(.large)
                .disabled(!acknowledged)
            }
        }
        .padding(24)
        .frame(maxWidth: 720)
        .background(
            RoundedRectangle(cornerRadius: CSRadius.lg, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.08), radius: 18, y: 6)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CSRadius.lg, style: .continuous)
                .strokeBorder(CSColor.hairlineBorder, lineWidth: 1)
        )
        .padding(24)
    }
}
