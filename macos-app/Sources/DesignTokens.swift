import AppKit
import SwiftUI

// MARK: - ClaudeSafe Native macOS Light-Mode Design System

enum CSColor {
    static let brandAccent = Color(red: 0.85, green: 0.36, blue: 0.22)
    static let brandAccentSoft = Color(red: 0.85, green: 0.36, blue: 0.22).opacity(0.11)
    static let brandGradient = LinearGradient(
        colors: [Color(red: 0.93, green: 0.49, blue: 0.33), Color(red: 0.77, green: 0.29, blue: 0.18)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let porcelainSurface = Color(nsColor: NSColor(srgbRed: 0.968, green: 0.973, blue: 0.982, alpha: 1.0))
    static let controlBarSurface = Color(nsColor: NSColor(srgbRed: 0.978, green: 0.981, blue: 0.987, alpha: 1.0))
    static let elevatedCard = Color(nsColor: .controlBackgroundColor)
    static let subtleFill = Color.primary.opacity(0.045)
    static let hoverFill = Color.primary.opacity(0.075)
    static let hairlineBorder = Color.primary.opacity(0.085)

    static let good = Color(red: 0.12, green: 0.62, blue: 0.34)
    static let warn = Color(red: 0.86, green: 0.52, blue: 0.10)
    static let danger = Color(red: 0.82, green: 0.22, blue: 0.22)
}

enum CSSpacing {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 22
}

enum CSRadius {
    static let sm: CGFloat = 6
    static let md: CGFloat = 10
    static let lg: CGFloat = 14
    static let pill: CGFloat = 999
}

// MARK: - Clean Region Label / Badge (Honors Text-Only "中国台湾" Without Flag Emoji)

struct RegionBadgeView: View {
    let region: TargetRegion
    var compact: Bool = false

    private var isTaiwan: Bool {
        region.code.uppercased() == "TW"
    }

    var body: some View {
        if isTaiwan {
            Text(region.name)
                .font(.system(size: compact ? 10.5 : 11.5, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.78))
                .padding(.horizontal, compact ? 6 : 7)
                .padding(.vertical, compact ? 2 : 3)
                .background(CSColor.subtleFill, in: RoundedRectangle(cornerRadius: compact ? 5 : 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: compact ? 5 : 6, style: .continuous)
                        .strokeBorder(CSColor.hairlineBorder, lineWidth: 0.75)
                )
        } else if !region.flag.isEmpty {
            Text(region.flag)
                .font(.system(size: compact ? 14 : 16))
        } else {
            Text(region.name)
                .font(.system(size: compact ? 10.5 : 11.5, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.78))
                .padding(.horizontal, compact ? 6 : 7)
                .padding(.vertical, compact ? 2 : 3)
                .background(CSColor.subtleFill, in: RoundedRectangle(cornerRadius: compact ? 5 : 6, style: .continuous))
        }
    }
}

// MARK: - Level Breadcrumb (配置 › 隔离桌面)

enum CSLevel {
    case config
    case desktop
}

struct CSLevelBreadcrumb: View {
    let current: CSLevel

    var body: some View {
        HStack(spacing: 6) {
            Text("配置")
                .fontWeight(current == .config ? .bold : .regular)
                .foregroundStyle(current == .config ? Color.primary : Color.secondary)
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)
            Text("隔离桌面")
                .fontWeight(current == .desktop ? .bold : .regular)
                .foregroundStyle(current == .desktop ? Color.primary : Color.secondary)
            Text(current == .config ? "配置页" : "配置页 › 隔离桌面")
                .foregroundStyle(.secondary)
                .padding(.leading, 6)
        }
        .font(.system(size: 11.5))
        .accessibilityLabel(current == .config ? "当前位置：配置" : "当前位置：隔离桌面")
    }
}

// MARK: - Subtle Score Pill

struct CSScorePill: View {
    let score: Int
    var compact: Bool = false

    private var color: Color {
        if score >= 85 { return CSColor.good }
        if score >= 70 { return CSColor.warn }
        return CSColor.danger
    }

    var body: some View {
        Text("\(score)分")
            .font(.system(size: compact ? 10.5 : 11.5, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(color)
            .padding(.horizontal, compact ? 6 : 7)
            .padding(.vertical, compact ? 2 : 3)
            .background(color.opacity(0.12), in: Capsule())
    }
}

// MARK: - Subtle Control Strip Button Style

struct CSControlStripButtonStyle: ButtonStyle {
    var prominent: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: prominent ? .semibold : .medium))
            .foregroundStyle(prominent ? Color.white : Color.primary.opacity(0.88))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(backgroundColor(isPressed: configuration.isPressed))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        prominent ? Color.clear : CSColor.hairlineBorder,
                        lineWidth: 0.75
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        if prominent {
            return isPressed ? CSColor.brandAccent.opacity(0.85) : CSColor.brandAccent
        }
        return isPressed ? CSColor.hoverFill : Color.white.opacity(0.85)
    }
}
