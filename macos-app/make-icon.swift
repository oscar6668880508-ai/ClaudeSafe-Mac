import AppKit
import SwiftUI

// User-approved v2 macOS App Icon design
struct AppIconCanvas: View {
    var body: some View {
        ZStack {
            ZStack {
                RoundedRectangle(cornerRadius: 186, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.96, green: 0.54, blue: 0.37),
                                Color(red: 0.85, green: 0.38, blue: 0.24),
                                Color(red: 0.62, green: 0.22, blue: 0.15)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                RoundedRectangle(cornerRadius: 186, style: .continuous)
                    .fill(
                        RadialGradient(
                            colors: [
                                Color(red: 1.0, green: 0.88, blue: 0.74).opacity(0.45),
                                Color.clear
                            ],
                            center: .topLeading,
                            startRadius: 10,
                            endRadius: 540
                        )
                    )

                RoundedRectangle(cornerRadius: 142, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.24), Color.white.opacity(0.05)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 2.5
                    )
                    .padding(48)

                VStack(spacing: 0) {
                    HStack(spacing: 14) {
                        Circle().fill(Color(red: 0.95, green: 0.42, blue: 0.36)).frame(width: 20, height: 20)
                        Circle().fill(Color(red: 0.96, green: 0.72, blue: 0.31)).frame(width: 20, height: 20)
                        Circle().fill(Color(red: 0.32, green: 0.78, blue: 0.46)).frame(width: 20, height: 20)

                        Spacer()

                        HStack(spacing: 7) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(Color(red: 0.78, green: 0.34, blue: 0.21))
                            Capsule()
                                .fill(Color(red: 0.80, green: 0.75, blue: 0.71).opacity(0.65))
                                .frame(width: 96, height: 11)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.75), in: Capsule())

                        Spacer()
                        Color.clear.frame(width: 88, height: 20)
                    }
                    .padding(.horizontal, 34)
                    .frame(height: 76)
                    .background(Color(red: 0.94, green: 0.91, blue: 0.88).opacity(0.85))

                    Rectangle()
                        .fill(Color(red: 0.84, green: 0.79, blue: 0.75).opacity(0.7))
                        .frame(height: 2)

                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 16) {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color(red: 0.87, green: 0.42, blue: 0.27).opacity(0.22))
                                .frame(height: 26)
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.black.opacity(0.06))
                                .frame(width: 78, height: 16)
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.black.opacity(0.05))
                                .frame(width: 64, height: 16)
                            Spacer()
                            HStack(spacing: 6) {
                                Circle().fill(Color(red: 0.24, green: 0.74, blue: 0.42)).frame(width: 12, height: 12)
                                Capsule().fill(Color.black.opacity(0.08)).frame(width: 56, height: 11)
                            }
                        }
                        .padding(22)
                        .frame(width: 136)
                        .background(Color(red: 0.96, green: 0.94, blue: 0.91).opacity(0.8))

                        Rectangle()
                            .fill(Color(red: 0.86, green: 0.82, blue: 0.78).opacity(0.6))
                            .frame(width: 2)

                        ZStack {
                            Circle()
                                .fill(
                                    RadialGradient(
                                        colors: [
                                            Color(red: 0.95, green: 0.50, blue: 0.33).opacity(0.20),
                                            Color.clear
                                        ],
                                        center: .center,
                                        startRadius: 10,
                                        endRadius: 175
                                    )
                                )
                                .frame(width: 340, height: 340)

                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 215, weight: .semibold))
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: [
                                            Color(red: 0.95, green: 0.48, blue: 0.31),
                                            Color(red: 0.77, green: 0.27, blue: 0.17)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .shadow(color: Color(red: 0.75, green: 0.28, blue: 0.17).opacity(0.32), radius: 18, x: 0, y: 12)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(width: 604, height: 548)
                .background(
                    LinearGradient(
                        colors: [
                            Color(red: 0.996, green: 0.990, blue: 0.982),
                            Color(red: 0.965, green: 0.948, blue: 0.928)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 62, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 62, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.9), lineWidth: 3)
                )
                .shadow(color: Color(red: 0.25, green: 0.06, blue: 0.02).opacity(0.36), radius: 34, x: 0, y: 22)

                RoundedRectangle(cornerRadius: 186, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.50),
                                Color.white.opacity(0.12),
                                Color.black.opacity(0.18)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 4
                    )
            }
            .frame(width: 824, height: 824)
            .shadow(color: Color.black.opacity(0.28), radius: 28, x: 0, y: 16)
        }
        .frame(width: 1024, height: 1024)
    }
}

@MainActor
func renderIcon() {
    let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/icon_preview_1024.png"
    let renderer = ImageRenderer(content: AppIconCanvas())
    renderer.scale = 1.0
    guard let nsImage = renderer.nsImage,
          let tiff = nsImage.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else {
        fatalError("Failed to render SwiftUI AppIconCanvas")
    }
    try! png.write(to: URL(fileURLWithPath: outPath))
    print("Rendered HIG icon to \(outPath)")
}

MainActor.assumeIsolated {
    renderIcon()
}
