import AppKit
import SwiftUI

// Renders a bright, airy 2560x1600 macOS Light Mode Studio Wallpaper (Porcelain Ivory + Soft Sky & Warm Peach Silk)
struct WallpaperCanvas: View {
    var body: some View {
        ZStack {
            // Clean warm alabaster / porcelain light base
            LinearGradient(
                colors: [
                    Color(red: 0.975, green: 0.968, blue: 0.955),
                    Color(red: 0.945, green: 0.952, blue: 0.975),
                    Color(red: 0.968, green: 0.948, blue: 0.935)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Soft sunlit morning sky-blue mist (top-left)
            RadialGradient(
                colors: [
                    Color(red: 0.68, green: 0.82, blue: 0.98).opacity(0.55),
                    Color(red: 0.78, green: 0.87, blue: 0.99).opacity(0.25),
                    Color.clear
                ],
                center: UnitPoint(x: 0.18, y: 0.20),
                startRadius: 40,
                endRadius: 1150
            )

            // Soft Claude warm peach-apricot sunlit glow (bottom-right)
            RadialGradient(
                colors: [
                    Color(red: 0.98, green: 0.72, blue: 0.58).opacity(0.58),
                    Color(red: 0.99, green: 0.83, blue: 0.72).opacity(0.28),
                    Color.clear
                ],
                center: UnitPoint(x: 0.82, y: 0.76),
                startRadius: 30,
                endRadius: 1100
            )

            // Delicate lavender-pearl silk bridge (center)
            RadialGradient(
                colors: [
                    Color(red: 0.88, green: 0.82, blue: 0.96).opacity(0.40),
                    Color.clear
                ],
                center: UnitPoint(x: 0.52, y: 0.45),
                startRadius: 20,
                endRadius: 900
            )

            // Bright crisp architectural silk wave
            Ellipse()
                .fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.75),
                            Color(red: 0.99, green: 0.92, blue: 0.87).opacity(0.35),
                            Color.clear
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 2400, height: 860)
                .rotationEffect(.degrees(-14))
                .offset(x: 180, y: 240)
                .blur(radius: 40)

            Ellipse()
                .fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.65),
                            Color(red: 0.84, green: 0.92, blue: 1.0).opacity(0.30),
                            Color.clear
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 2200, height: 760)
                .rotationEffect(.degrees(12))
                .offset(x: -320, y: -260)
                .blur(radius: 50)
        }
        .frame(width: 2560, height: 1600)
    }
}

@MainActor
func renderWallpaper() {
    let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/claudesafe-wallpaper.png"
    let renderer = ImageRenderer(content: WallpaperCanvas())
    renderer.scale = 1.0
    guard let nsImage = renderer.nsImage,
          let tiff = nsImage.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else {
        fatalError("Failed to render wallpaper")
    }
    try! png.write(to: URL(fileURLWithPath: outPath))
    print("Rendered 2560x1600 light wallpaper to \(outPath)")
}

MainActor.assumeIsolated {
    renderWallpaper()
}
