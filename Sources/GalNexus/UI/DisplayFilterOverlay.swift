import SwiftUI

public struct DisplayFilterOverlay: View {
    public let filter: DisplayVisualFilter

    public init(filter: DisplayVisualFilter) {
        self.filter = filter
    }

    public var body: some View {
        switch filter {
        case .none:
            EmptyView()
        case .crtScanlines:
            ZStack {
                Canvas { context, size in
                    var lines = Path()
                    var y: CGFloat = 0
                    while y < size.height {
                        lines.addRect(CGRect(x: 0, y: y, width: size.width, height: 1.2))
                        y += 3.5
                    }
                    context.fill(lines, with: .color(Color.black.opacity(0.24)))
                }
                RadialGradient(
                    colors: [.clear, Color.black.opacity(0.32)],
                    center: .center,
                    startRadius: 160,
                    endRadius: 560
                )
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        case .lcdGrid:
            Canvas { context, size in
                var grid = Path()
                var x: CGFloat = 0
                while x < size.width {
                    grid.addRect(CGRect(x: x, y: 0, width: 0.75, height: size.height))
                    x += 4.0
                }
                var y: CGFloat = 0
                while y < size.height {
                    grid.addRect(CGRect(x: 0, y: y, width: size.width, height: 0.75))
                    y += 4.0
                }
                context.fill(grid, with: .color(Color.black.opacity(0.16)))
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        case .warmNight:
            Color(red: 1.0, green: 0.68, blue: 0.30)
                .opacity(0.14)
                .blendMode(.multiply)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }
}

public struct EmulatorPerformanceBadgeView: View {
    public let fps: Double
    public let speed: EmulationSpeedMultiplier
    public let availableMemoryMB: UInt64
    public let controllerConnected: Bool

    public init(
        fps: Double,
        speed: EmulationSpeedMultiplier,
        availableMemoryMB: UInt64,
        controllerConnected: Bool
    ) {
        self.fps = fps
        self.speed = speed
        self.availableMemoryMB = availableMemoryMB
        self.controllerConnected = controllerConnected
    }

    public var body: some View {
        HStack(spacing: 10) {
            if fps > 0 {
                Text(String(format: "%.0f FPS", fps))
                    .foregroundColor(AnimeColors.mintEmerald)
            }
            Text(speed.displayLabel)
                .foregroundColor(speed == .x1 ? AnimeColors.skyCyan : AnimeColors.amberStar)
            Text("\(availableMemoryMB) MB")
                .foregroundColor(availableMemoryMB < 280 ? AnimeColors.amberStar : AnimeColors.textSecondary)
            if controllerConnected {
                Image(systemName: "gamecontroller.fill")
                    .foregroundColor(AnimeColors.sakuraPink)
            }
        }
        .font(AnimeFont.badge)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(AnimeColors.cardSurface, in: Capsule())
        .overlay(Capsule().strokeBorder(AnimeColors.starlightViolet.opacity(0.5), lineWidth: 1))
        .allowsHitTesting(false)
    }
}
