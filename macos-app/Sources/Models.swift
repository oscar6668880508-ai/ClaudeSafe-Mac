import Foundation
import SwiftUI

enum SidebarSelection: Hashable {
    case instance(String)
    case antiBanGuide
    case dockerEngine
}

enum InstanceWorkspaceMode: String, Equatable {
    case launchpad
    case embeddedDesktop
}

enum ConnectionMode: String, CaseIterable, Identifiable {
    case directNode = "direct_node"
    case localGateway = "local_gateway"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .directNode: return "容器直连独享节点（推荐）"
        case .localGateway: return "本机 / 局域网代理网关"
        }
    }
}

enum GeoSyncMode: String, CaseIterable, Identifiable {
    case auto = "auto"
    case english = "english"
    case manual = "manual"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "当地原生语言 + 节点时区"
        case .english: return "统一英语界面 + 节点时区"
        case .manual: return "手动指定"
        }
    }
}

enum ToastStyle: Equatable {
    case success
    case warning
    case error
}

struct ToastItem: Equatable {
    let id = UUID()
    let text: String
    let style: ToastStyle
}

struct TargetRegion: Identifiable, Equatable, Hashable {
    let code: String
    let flag: String
    let name: String
    let defaultTZ: String
    let defaultLocale: String
    let tagNote: String

    var id: String { code }

    static let supportedRegions: [TargetRegion] = [
        TargetRegion(code: "US", flag: "🇺🇸", name: "美国", defaultTZ: "America/Los_Angeles", defaultLocale: "en_US.UTF-8", tagNote: "首选 · 匹配美区 App Store"),
        TargetRegion(code: "GB", flag: "🇬🇧", name: "英国", defaultTZ: "Europe/London", defaultLocale: "en_GB.UTF-8", tagNote: "欧洲主流"),
        TargetRegion(code: "JP", flag: "🇯🇵", name: "日本", defaultTZ: "Asia/Tokyo", defaultLocale: "ja_JP.UTF-8", tagNote: "亚太低延迟"),
        TargetRegion(code: "SG", flag: "🇸🇬", name: "新加坡", defaultTZ: "Asia/Singapore", defaultLocale: "en_SG.UTF-8", tagNote: "亚太英语区"),
        TargetRegion(code: "CA", flag: "🇨🇦", name: "加拿大", defaultTZ: "America/Toronto", defaultLocale: "en_CA.UTF-8", tagNote: "北美英语区"),
        TargetRegion(code: "AU", flag: "🇦🇺", name: "澳大利亚", defaultTZ: "Australia/Sydney", defaultLocale: "en_AU.UTF-8", tagNote: "大洋洲英语区"),
        TargetRegion(code: "DE", flag: "🇩🇪", name: "德国", defaultTZ: "Europe/Berlin", defaultLocale: "de_DE.UTF-8", tagNote: "欧洲骨干"),
        TargetRegion(code: "KR", flag: "🇰🇷", name: "韩国", defaultTZ: "Asia/Seoul", defaultLocale: "ko_KR.UTF-8", tagNote: "东亚低延迟"),
        TargetRegion(code: "TW", flag: "", name: "中国台湾", defaultTZ: "Asia/Taipei", defaultLocale: "zh_TW.UTF-8", tagNote: "繁中支持区")
    ]

    static func exactRegion(for code: String) -> TargetRegion? {
        let up = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return supportedRegions.first(where: { $0.code.uppercased() == up })
    }

    static func region(for code: String) -> TargetRegion {
        exactRegion(for: code) ?? supportedRegions[0]
    }

    /// 地区友好显示名：严格遵循台湾地区纯文本「中国台湾」规范，绝不渲染旗帜或 TW 代码徽标。
    static func displayName(for code: String) -> String {
        let up = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if up.isEmpty { return "未测出" }
        if up == "TW" { return "中国台湾" }
        if let hit = exactRegion(for: up) { return hit.name }
        if let loc = Locale(identifier: "zh_CN").localizedString(forRegionCode: up), !loc.isEmpty {
            return "\(loc) (\(up))"
        }
        return up
    }
}

// MARK: - Three-Stage IP Quality Report Model

struct IPQualityReport: Codable, Equatable {
    var ok: Bool
    var score: Int
    var risk_level: String
    var meets_native_residential: Bool
    var region_matched: Bool
    var expected_country: String
    var actual_country: String
    var ip: String
    var city: String?
    var timezone: String
    var asn: String?
    var prefix: String?
    var rdns: String?
    var ip_type_label: String?
    var latency_ms: Double?
    var jitter_ms: Double?
    var bandwidth_mbps: Double?
    var anomalies: [String]
    var conclusion: String
    var disclaimer: String
    var markdown: String

    static let blockedCountryCodes: Set<String> = ["CN", "HK", "MO", "RU", "BY", "IR", "KP", "SY", "CU"]

    var canSafelyEnter: Bool {
        ok && !Self.blockedCountryCodes.contains(actual_country.uppercased()) && region_matched && score >= 70 && !hasCriticalLeak
    }

    var isHardBlocked: Bool {
        !ok || !exitMeasured || Self.blockedCountryCodes.contains(actual_country.uppercased())
    }

    var hasCriticalLeak: Bool {
        anomalies.contains { $0.contains("严重泄露") || $0.contains("IPv6") || $0.contains("DNS 解析回落") || $0.contains("DNS 泄露") }
    }

    // MARK: 显示层修正（不改变保存的报告数据与评分）

    /// 出口 IP 没有测出来（连接失败 / 无法出网）时，界面统一显示「未测出」，不留空值或空括号。
    var exitMeasured: Bool { !ip.trimmingCharacters(in: .whitespaces).isEmpty }

    var displayExitIP: String { exitMeasured ? ip : "未测出" }

    var displayActualRegionName: String {
        TargetRegion.displayName(for: actual_country)
    }

    var displayExpectedRegionName: String {
        TargetRegion.displayName(for: expected_country)
    }

    /// 第 3 步摘要行：实测出口 IP：（城市, 国家/地区）· 时区：
    var displayExitSummaryLine: String {
        guard exitMeasured else { return "实测出口 IP：未测出 · 时区：未测出" }
        let countryText = actual_country.trimmingCharacters(in: .whitespaces).isEmpty ? "" : displayActualRegionName
        let place = [city ?? "", countryText].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
        let tz = timezone.trimmingCharacters(in: .whitespaces).isEmpty ? "未测出" : timezone
        return place.isEmpty ? "实测出口 IP：\(ip) · 时区：\(tz)" : "实测出口 IP：\(ip) (\(place)) · 时区：\(tz)"
    }

    /// 第 3 步地区核对徽标（不渲染 TW 代码徽标，统一展示地区中文名）。
    var displayRegionMatchBadge: String {
        if region_matched { return "✅ 地区核对一致（\(displayActualRegionName)）" }
        if !exitMeasured || actual_country.isEmpty { return "❌ 地区未核对（目标 \(displayExpectedRegionName)，出口未测出）" }
        return "❌ 地区不匹配（选 \(displayExpectedRegionName) ≠ 实测 \(displayActualRegionName)）"
    }

    var latencyMeasured: Bool { (latency_ms ?? 0) > 0.1 }
    var bandwidthMeasured: Bool { (bandwidth_mbps ?? 0) > 0.1 }

    /// 0 ms 的「延迟偏高」实际是没测到，显示为未测到。
    var displayAnomalies: [String] {
        anomalies.map { item in
            if item.contains("延迟偏高") && !latencyMeasured {
                return "未测到网络延迟（测速未成功或结果为 0），无法判断延迟是否偏高"
            }
            return item
        }
    }

    /// 第二阶段三个风险数据源是否都没有拿到结果（从报告 Markdown 的状态列判断）。
    var riskSourcesUnavailable: Bool {
        var checked = 0
        var failed = 0
        for name in ["Scamalytics", "IPQualityScore", "AbuseIPDB"] {
            guard let line = markdown.components(separatedBy: "\n").first(where: { $0.contains("| \(name) |") || $0.hasPrefix("| \(name)") }) else { continue }
            checked += 1
            if let r = line.range(of: "状态：") {
                let status = line[r.upperBound...].trimmingCharacters(in: .whitespaces)
                let digits = status.prefix { $0.isNumber || $0 == "-" }
                let code = Int(digits) ?? -1
                if code != 200 || status.contains("N/A") { failed += 1 }
            } else {
                failed += 1
            }
        }
        return checked > 0 && failed == checked
    }

    var displayRiskLevel: String {
        if riskSourcesUnavailable && !isHardBlocked {
            return "风险数据未获取（不能判定为低风险）"
        }
        return risk_level
    }

    var displayConclusion: String {
        if riskSourcesUnavailable {
            return "风险数据未返回，暂不能判定为低风险。第二阶段风险数据源（Scamalytics / IPQualityScore / AbuseIPDB）均未能获取结果，无法确认是否存在代理、黑名单或滥用记录，当前评分未包含这部分风险核验。"
        }
        return conclusion
    }

    var speedSummaryText: String {
        let bw = bandwidthMeasured ? String(format: "%.1f Mbps", bandwidth_mbps ?? 0) : "未测出"
        let lat = latencyMeasured ? String(format: "%.0f ms", latency_ms ?? 0) : "未测出"
        let jit = latencyMeasured ? String(format: " (抖动 %.1f ms)", jitter_ms ?? 0) : ""
        return "测速：\(bw) / 延迟：\(lat)\(jit)"
    }
}

struct ImportedNode: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var type: String
    var protocol_label: String
    var server: String
    var server_port: Int
    var sni: String?
    var latency_ms: Double?
    var raw_uri: String?

    /// 仅用于界面显示：去掉名称里的所有国家/地区旗帜 emoji（区域指示符组合，如 🇺🇸 🇯🇵 🇹🇼；
    /// 国行 macOS 上部分旗帜会显示成方框叉号）。保存的节点名不变。
    var displayName: String {
        let scalars = Array(name.unicodeScalars)
        var out = String.UnicodeScalarView()
        for scalar in scalars {
            let v = scalar.value
            if (0x1F1E6...0x1F1FF).contains(v) {
                continue
            }
            if v == 0xE0067 || (0xE0030...0xE0039).contains(v) || (0xE0061...0xE007A).contains(v) || v == 0xE007F {
                // 英格兰/苏格兰/威尔士等标签序列旗帜
                continue
            }
            if v == 0x1F3F4 {
                // 黑旗（标签序列旗帜的起始）
                continue
            }
            out.append(scalar)
        }
        var stripped = String(out)
        while stripped.contains("  ") {
            stripped = stripped.replacingOccurrences(of: "  ", with: " ")
        }
        stripped = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        // 去掉旗帜后如果什么都不剩（例如名称只有一个旗帜），不能退回原名，否则旗帜仍会显示。
        let hasVisible = stripped.unicodeScalars.contains { scalar in
            let v = scalar.value
            if v == 0xFE0F || v == 0xFE0E || v == 0x200D || v == 0x200B { return false }
            return !CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
        if hasVisible { return stripped }
        let removedSomething = stripped != name.trimmingCharacters(in: .whitespacesAndNewlines)
        return removedSomething ? "未命名节点" : name
    }

    var endpointText: String {
        "\(server):\(server_port)"
    }
}

struct BuildStageInfo: Equatable {
    var isActive: Bool = false
    var progress: Double = 0.0        // 0.0 ~ 1.0
    var stageIndex: Int = 0           // 0..4
    var stageTitle: String = ""
    var latestLogLine: String = ""
    var startedAt: Date = Date()

    static let stageLabels = [
        "1. 构建网络网关",
        "2. 准备桌面底座",
        "3. 安装 Claude & Chrome",
        "4. 拉起双容器",
        "5. 节点时区对齐"
    ]
}

struct NodeSummary: Codable, Equatable {
    var mode: String = "direct_node"
    var type: String = "unconfigured"
    var protocol_label: String = "未配置节点"
    var server: String = ""
    var server_port: Int = 0
    var sni: String = ""
    var split_shield: Bool = true

    var isConfigured: Bool {
        !server.isEmpty && server_port > 0
    }

    var endpointText: String {
        guard isConfigured else { return "请粘贴海外独享节点链接" }
        return "\(server):\(server_port)"
    }
}

struct GeoState: Equatable {
    var ip: String = ""
    var country: String = ""
    var city: String = ""
    var timezone: String = ""
    var locale: String = ""
    var chromeLang: String = ""
    var source: String = ""

    var displaySummary: String {
        if ip.isEmpty && timezone.isEmpty {
            return "进入桌面时自动对齐节点时区与语言"
        }
        let locPart = [city, country].filter { !$0.isEmpty }.joined(separator: ", ")
        return "\(ip.isEmpty ? "已对齐" : ip) · \(locPart) · \(timezone) (\(chromeLang))"
    }
}

struct CageInstance: Identifiable, Equatable {
    var id: String { name }
    var name: String
    var port: Int
    var hostname: String
    var macAddress: String
    var webUser: String
    var webPassword: String
    var dataVolume: String
    var targetCountry: String
    /// 该隔离桌面首次绑定/进入后锁定的归属国家码（防止同一桌面随意跨国/跨地区触发封号）
    var lockedCountry: String = ""
    var directNodeURI: String
    var buildProxyURL: String
    var geoAutoSync: Bool
    var geoLangMode: GeoSyncMode
    var manualTZ: String
    var manualLang: String
    var boxScale: Int
    var memLimit: String
    var enableHostrun: Bool
    var codeDir: String
    var skillsDir: String
    var downloadsDir: String
    var nodeSummary: NodeSummary
    var importedNodes: [ImportedNode] = []
    var selectedNodeID: String = ""
    var isRunning: Bool
    var geoState: GeoState
    var ipReport: IPQualityReport?
    var ipReportNodeFingerprint: String = ""
    var ipReportAuditedAt: Date? = nil
    var workspaceMode: InstanceWorkspaceMode = .launchpad
    var isMockSandboxDesktop: Bool = false
    /// 单调递增的内存变更代数，防止后台长耗时 reloadInstances 用旧磁盘快照回滚用户刚做的选择
    var mutationEpoch: Int = 0

    var currentNodeFingerprint: String {
        "\(selectedNodeID)|\(nodeSummary.mode)|\(nodeSummary.server):\(nodeSummary.server_port)"
    }

    var displayTitle: String {
        name == "default" ? "默认隔离桌面" : "隔离桌面 · \(name)"
    }

    var targetRegionInfo: TargetRegion {
        TargetRegion.region(for: targetCountry)
    }

    var composeProjectName: String {
        name == "default" ? "claudesafe" : "claudesafe-\(name)"
    }

    var desktopURL: String {
        "http://127.0.0.1:\(port)"
    }
}

struct DockerRuntimeInfo: Equatable {
    var isInstalled: Bool = false
    var isRunning: Bool = false
    var providerName: String = "未检测到 Docker"
    var binaryPath: String = ""
    var serverVersion: String = ""
}

// MARK: - First-Launch Anti-Ban Pledge Items

struct AntiBanPledgeItem: Identifiable {
    let id: String
    let icon: String
    let title: String
    let detail: String

    static let coreRules: [AntiBanPledgeItem] = [
        AntiBanPledgeItem(
            id: "rule_ip",
            icon: "network.badge.shield.half.filled",
            title: "1. 必须使用独享海外 IP，拒绝万人共用机场通道",
            detail: "同一 IP 下只要有一人违规被封就会连坐。第三方纯净度测分仅供参考，核心是确认该 IP 从买下起仅您一人使用且在 Claude 无历史封号案底。"
        ),
        AntiBanPledgeItem(
            id: "rule_three_no",
            icon: "xmark.octagon.fill",
            title: "2. 三条死路绝不触碰：不买成品号、不找代充、不硬过 KYC",
            detail: "异地成品号与专业代付设备会被后台硬件编号直接连坐拉黑。一旦注册或登录弹出手机验证或高级 KYC，说明 IP 或环境已脏，立即换新 IP 重建实例。"
        ),
        AntiBanPledgeItem(
            id: "rule_email",
            icon: "envelope.badge.shield.half.filled",
            title: "3. 注册邮箱必须且只能在隔离桌面内部登录",
            detail: "邮件跳转登录本身就是环境检测的一环。严禁在 Mac 真机或日常手机上点击 Claude 发来的验证与通知链接，防止瞬间暴露国内真实环境。"
        ),
        AntiBanPledgeItem(
            id: "rule_pay",
            icon: "creditcard.and.123",
            title: "4. 订阅付款走零黑历史真机 + 美区官网自购礼品卡内购",
            detail: "不要在网页端直接绑虚拟卡。用从未登录过异常 Claude 的干净 iPhone + 全新美区 Apple ID 兑换官网礼品卡，手机开启全局代理、对齐节点时区并拔掉 SIM 卡完成内购，完成后立即卸载手机端 Claude App。"
        )
    ]
}

struct AntiBanStep: Identifiable {
    let id: String
    let stepNumber: Int
    let title: String
    let subtitle: String
    let detailPoints: [String]
    let warningNote: String?

    static let allSteps: [AntiBanStep] = [
        AntiBanStep(
            id: "step_vps",
            stepNumber: 1,
            title: "准备独享海外服务器节点并选定目标地区",
            subtitle: "在 App 内选定目标国家（推荐美国 US），粘贴独享节点直连链接，确保选定地区与实测 IP 100% 一致。",
            detailPoints: [
                "避开国内云厂商、免费试用或十几元低价灰产重灾区，优选稳定商业线路（如 CN2 GIA）独享云服务器。",
                "将节点分享链接（vless:// / trojan:// / ss:// / hy2:// 等）粘贴进本 App 的「容器直连」，Mac 宿主机保持日常分流完全不受影响。"
            ],
            warningNote: "切勿将主力账号跑在公共共享机场节点上。"
        ),
        AntiBanStep(
            id: "step_ip_audit",
            stepNumber: 2,
            title: "通过三阶段 IP 质量检测与地区核对后再进入桌面",
            subtitle: "依次核验基础归属/ASN/原生属性、欺诈滥用记录与 DNS/WebRTC/IPv6 零泄露。",
            detailPoints: [
                "先在第 3 步点「运行三阶段 IP 评分」（已有结果时为「重新检测」），确认目标地区与实测出口地区一致、无 IPv6 与 DNS 泄露；核对完成后再点「进入隔离桌面」。",
                "进入隔离桌面后系统时区、Locale 与 Chrome 浏览器语言已自动与该节点锁定对齐。"
            ],
            warningNote: "任何评分与风控数据仅供参考，最关键是确认该 IP 此前无 Claude 封号历史。"
        ),
        AntiBanStep(
            id: "step_email",
            stepNumber: 3,
            title: "在隔离桌面 Chrome 内登录邮箱并完成 Claude 注册",
            subtitle: "全程不出隔离桌面，零验证、不弹手机号、不弹 KYC 即代表环境合格。",
            detailPoints: [
                "使用 Gmail 或自建域名邮箱，仅在隔离桌面内的 Chrome 登录。",
                "打开 claude.ai 发验证码并在隔离桌面内点击邮件登录链接完成注册。"
            ],
            warningNote: "若注册环节直接弹出手机验证或高级 KYC，请果断放弃该 IP，找服务商更换新 IP 重来。"
        ),
        AntiBanStep(
            id: "step_appleid",
            stepNumber: 4,
            title: "准备零黑历史干净 iPhone 与全新美区 Apple ID 购礼品卡",
            subtitle: "风控追踪的是商店支付 ID 与手机硬件编号，单台手机累计订阅勿超 5 个。",
            detailPoints: [
                "找一台从未登录过被封或弹 KYC Claude 账号的真实 iPhone（不可用模拟器）。",
                "在 iPhone Safari 打开 Apple 官网购买美区 Gift Card（如 $20），绑国内支持外币 Visa 卡 + 美国免税州地址，兑换进全新美区 App Store 并下载 Claude。"
            ],
            warningNote: nil
        ),
        AntiBanStep(
            id: "step_pay",
            stepNumber: 5,
            title: "手机对齐节点时区语言、拔 SIM 卡完成内购升级",
            subtitle: "付款前确保手机端语言、地区、时区与独享节点一致且关闭 IPv6。",
            detailPoints: [
                "手机系统语言与地区设为英语/美国，时区调为与您独享节点一致，代理开全局模式，拔出国内 SIM 卡。",
                "打开手机 Claude App 输入邮箱 → 回 Mac 隔离桌面看验证码 → 在手机端用礼品卡余额完成 Pro / Max 订阅。"
            ],
            warningNote: nil
        ),
        AntiBanStep(
            id: "step_cleanup",
            stepNumber: 6,
            title: "彻底卸载手机端 Claude App，日常仅在隔离桌面使用",
            subtitle: "斩断后期手机移动网络波动或误点邮件造成的环境污染。",
            detailPoints: [
                "付款成功后立刻从 iPhone 卸载 Claude App；后续续费只需往美区 App Store 充礼品卡即可自动扣费。"
            ],
            warningNote: nil
        )
    ]
}
