import SwiftUI
import UIKit

public enum AnimeColors {
    public static let canvasTop = Color(red: 0.05, green: 0.04, blue: 0.11)
    public static let canvasMid = Color(red: 0.09, green: 0.06, blue: 0.18)
    public static let canvasBottom = Color(red: 0.12, green: 0.08, blue: 0.23)

    public static let sakuraPink = Color(red: 1.00, green: 0.43, blue: 0.68)
    public static let starlightViolet = Color(red: 0.65, green: 0.55, blue: 0.98)
    public static let skyCyan = Color(red: 0.22, green: 0.74, blue: 0.97)
    public static let mintEmerald = Color(red: 0.20, green: 0.83, blue: 0.60)
    public static let amberStar = Color(red: 0.98, green: 0.75, blue: 0.28)

    public static let textPrimary = Color(red: 0.97, green: 0.96, blue: 1.00)
    public static let textSecondary = Color(red: 0.78, green: 0.75, blue: 0.90)
    public static let cardSurface = Color(red: 0.13, green: 0.10, blue: 0.24).opacity(0.84)
    public static let pillSurface = Color(red: 0.18, green: 0.14, blue: 0.31).opacity(0.92)
}

public enum AnimeThemePreset: String, CaseIterable, Codable, Identifiable {
    case sakuraNight
    case cyberSky
    case sunsetShrine
    case moonlightSnow
    case matchaGarden

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sakuraNight: return "樱夜星轨"
        case .cyberSky: return "蔚蓝学园"
        case .sunsetShrine: return "夕暮物语"
        case .moonlightSnow: return "月华初雪"
        case .matchaGarden: return "抹茶庭院"
        }
    }

    public var iconName: String {
        switch self {
        case .sakuraNight: return "sparkles"
        case .cyberSky: return "cloud.moon.fill"
        case .sunsetShrine: return "sun.horizon.fill"
        case .moonlightSnow: return "snowflake"
        case .matchaGarden: return "leaf.fill"
        }
    }

    public var accentPrimary: Color {
        switch self {
        case .sakuraNight: return AnimeColors.sakuraPink
        case .cyberSky: return Color(red: 0.28, green: 0.80, blue: 1.00)
        case .sunsetShrine: return Color(red: 1.00, green: 0.54, blue: 0.36)
        case .moonlightSnow: return Color(red: 0.72, green: 0.86, blue: 1.00)
        case .matchaGarden: return Color(red: 0.42, green: 0.84, blue: 0.62)
        }
    }

    public var accentSecondary: Color {
        switch self {
        case .sakuraNight: return AnimeColors.starlightViolet
        case .cyberSky: return Color(red: 0.44, green: 0.56, blue: 1.00)
        case .sunsetShrine: return Color(red: 0.96, green: 0.34, blue: 0.58)
        case .moonlightSnow: return Color(red: 0.66, green: 0.70, blue: 0.96)
        case .matchaGarden: return Color(red: 0.26, green: 0.68, blue: 0.58)
        }
    }

    public var accentTertiary: Color {
        switch self {
        case .sakuraNight: return AnimeColors.skyCyan
        case .cyberSky: return AnimeColors.mintEmerald
        case .sunsetShrine: return AnimeColors.amberStar
        case .moonlightSnow: return Color(red: 0.56, green: 0.90, blue: 0.98)
        case .matchaGarden: return AnimeColors.amberStar
        }
    }

    public var canvasColors: [Color] {
        switch self {
        case .sakuraNight:
            return [AnimeColors.canvasTop, AnimeColors.canvasMid, AnimeColors.canvasBottom]
        case .cyberSky:
            return [
                Color(red: 0.03, green: 0.06, blue: 0.14),
                Color(red: 0.05, green: 0.11, blue: 0.22),
                Color(red: 0.07, green: 0.15, blue: 0.28)
            ]
        case .sunsetShrine:
            return [
                Color(red: 0.11, green: 0.04, blue: 0.10),
                Color(red: 0.18, green: 0.07, blue: 0.14),
                Color(red: 0.22, green: 0.10, blue: 0.13)
            ]
        case .moonlightSnow:
            return [
                Color(red: 0.05, green: 0.07, blue: 0.13),
                Color(red: 0.09, green: 0.12, blue: 0.20),
                Color(red: 0.12, green: 0.15, blue: 0.26)
            ]
        case .matchaGarden:
            return [
                Color(red: 0.03, green: 0.09, blue: 0.08),
                Color(red: 0.05, green: 0.14, blue: 0.12),
                Color(red: 0.08, green: 0.19, blue: 0.15)
            ]
        }
    }

    public var cardBorderColors: [Color] {
        [accentPrimary.opacity(0.55), accentSecondary.opacity(0.38), accentTertiary.opacity(0.24)]
    }

    public var buttonGradient: [Color] {
        [accentPrimary, accentSecondary]
    }
}

@MainActor
public final class AnimeThemeManager: ObservableObject {
    public static let shared = AnimeThemeManager()

    @Published public var preset: AnimeThemePreset {
        didSet {
            defaults.set(preset.rawValue, forKey: Self.storageKey)
        }
    }

    private let defaults: UserDefaults
    private static let storageKey = "galnexus.anime.theme_preset"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let raw = defaults.string(forKey: Self.storageKey),
           let parsed = AnimeThemePreset(rawValue: raw) {
            self.preset = parsed
        } else {
            self.preset = .sakuraNight
        }
    }

    public var accentPrimary: Color { preset.accentPrimary }
    public var accentSecondary: Color { preset.accentSecondary }
    public var accentTertiary: Color { preset.accentTertiary }
}

/*
 * Strict anti-tiny-text typography system: minimum font size across all UI elements is 14pt rounded.
 */
public enum AnimeFont {
    public static let heroTitle = Font.system(size: 28, weight: .heavy, design: .rounded)
    public static let pageTitle = Font.system(size: 24, weight: .bold, design: .rounded)
    public static let sectionTitle = Font.system(size: 20, weight: .bold, design: .rounded)
    public static let cardTitle = Font.system(size: 18, weight: .bold, design: .rounded)
    public static let body = Font.system(size: 16, weight: .regular, design: .rounded)
    public static let bodyBold = Font.system(size: 16, weight: .semibold, design: .rounded)
    public static let subheadline = Font.system(size: 15, weight: .medium, design: .rounded)
    public static let badge = Font.system(size: 14, weight: .bold, design: .rounded)
    public static let mono = Font.system(size: 14, weight: .medium, design: .monospaced)
}

public struct AnimeBackdropView: View {
    public var presetOverride: AnimeThemePreset?
    @ObservedObject private var sharedTheme = AnimeThemeManager.shared

    public init(preset: AnimeThemePreset? = nil) {
        self.presetOverride = preset
    }

    public var body: some View {
        let active = presetOverride ?? sharedTheme.preset
        ZStack {
            LinearGradient(
                colors: active.canvasColors,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [active.accentPrimary.opacity(0.22), .clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 380
            )
            RadialGradient(
                colors: [active.accentSecondary.opacity(0.22), .clear],
                center: .bottomLeading,
                startRadius: 20,
                endRadius: 420
            )
            RadialGradient(
                colors: [active.accentTertiary.opacity(0.12), .clear],
                center: .center,
                startRadius: 40,
                endRadius: 320
            )

            // Lightweight vector starlight sparkles & drifting sakura petals (zero texture RAM)
            Canvas { context, size in
                let sparkles: [(CGFloat, CGFloat, CGFloat, Double)] = [
                    (0.12, 0.14, 7, 0.42), (0.28, 0.08, 4.5, 0.30), (0.76, 0.12, 8.5, 0.46),
                    (0.88, 0.24, 5, 0.34), (0.18, 0.38, 4, 0.25), (0.82, 0.48, 6.5, 0.36),
                    (0.09, 0.68, 6, 0.32), (0.36, 0.78, 4.5, 0.26), (0.68, 0.72, 7.5, 0.38),
                    (0.91, 0.84, 5.5, 0.35), (0.52, 0.22, 4, 0.28), (0.44, 0.56, 3.5, 0.22)
                ]
                for (rx, ry, radius, alpha) in sparkles {
                    let cx = size.width * rx
                    let cy = size.height * ry
                    var star = Path()
                    star.move(to: CGPoint(x: cx, y: cy - radius))
                    star.addQuadCurve(to: CGPoint(x: cx + radius, y: cy), control: CGPoint(x: cx + radius * 0.22, y: cy - radius * 0.22))
                    star.addQuadCurve(to: CGPoint(x: cx, y: cy + radius), control: CGPoint(x: cx + radius * 0.22, y: cy + radius * 0.22))
                    star.addQuadCurve(to: CGPoint(x: cx - radius, y: cy), control: CGPoint(x: cx - radius * 0.22, y: cy + radius * 0.22))
                    star.addQuadCurve(to: CGPoint(x: cx, y: cy - radius), control: CGPoint(x: cx - radius * 0.22, y: cy - radius * 0.22))
                    context.fill(star, with: .color(Color.white.opacity(alpha)))
                }

                let petals: [(CGFloat, CGFloat, CGFloat, CGFloat, Double)] = [
                    (0.16, 0.24, 14, -0.45, 0.16),
                    (0.62, 0.16, 11, 0.62, 0.14),
                    (0.84, 0.36, 16, 0.32, 0.18),
                    (0.24, 0.62, 12, -0.68, 0.13),
                    (0.74, 0.66, 15, 0.42, 0.15),
                    (0.48, 0.86, 13, -0.25, 0.14)
                ]
                for (rx, ry, len, angle, alpha) in petals {
                    var layer = context
                    layer.translateBy(x: size.width * rx, y: size.height * ry)
                    layer.rotate(by: Angle(radians: Double(angle)))
                    var petal = Path()
                    petal.move(to: CGPoint(x: 0, y: -len * 0.5))
                    petal.addCurve(
                        to: CGPoint(x: 0, y: len * 0.5),
                        control1: CGPoint(x: len * 0.58, y: -len * 0.25),
                        control2: CGPoint(x: len * 0.42, y: len * 0.35)
                    )
                    petal.addCurve(
                        to: CGPoint(x: 0, y: -len * 0.5),
                        control1: CGPoint(x: -len * 0.42, y: len * 0.35),
                        control2: CGPoint(x: -len * 0.58, y: -len * 0.25)
                    )
                    layer.fill(petal, with: .color(active.accentPrimary.opacity(alpha)))
                }
            }
            .allowsHitTesting(false)
        }
        .ignoresSafeArea()
    }
}

public struct AnimeGlassCard<Content: View>: View {
    private let paddingValue: CGFloat
    private let borderColors: [Color]?
    private let content: Content

    public init(padding: CGFloat = 16, borderColors: [Color]? = nil, @ViewBuilder content: () -> Content) {
        self.paddingValue = padding
        self.borderColors = borderColors
        self.content = content()
    }

    public var body: some View {
        let rim = borderColors ?? [
            AnimeColors.sakuraPink.opacity(0.50),
            AnimeColors.starlightViolet.opacity(0.35),
            AnimeColors.skyCyan.opacity(0.24)
        ]
        content
            .padding(paddingValue)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(AnimeColors.cardSurface)
                    .overlay(
                        LinearGradient(
                            colors: [Color.white.opacity(0.09), .clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(
                                LinearGradient(colors: rim, startPoint: .topLeading, endPoint: .bottomTrailing),
                                lineWidth: 1.3
                            )
                    )
                    .shadow(color: AnimeColors.starlightViolet.opacity(0.16), radius: 10, x: 0, y: 4)
            )
    }
}

public struct AnimePillBadge: View {
    public let title: String
    public let tint: Color
    public let systemImage: String?

    public init(_ title: String, tint: Color = AnimeColors.sakuraPink, systemImage: String? = nil) {
        self.title = title
        self.tint = tint
        self.systemImage = systemImage
    }

    public var body: some View {
        HStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(AnimeFont.badge)
            }
            Text(title)
                .font(AnimeFont.badge)
                .lineLimit(1)
        }
        .foregroundColor(AnimeColors.textPrimary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(tint.opacity(0.30), in: Capsule())
        .overlay(
            Capsule().strokeBorder(tint.opacity(0.72), lineWidth: 1.1)
        )
    }
}

public struct AnimePrimaryButtonStyle: ButtonStyle {
    public var colors: [Color] = [AnimeColors.sakuraPink, AnimeColors.starlightViolet]

    public init(colors: [Color] = [AnimeColors.sakuraPink, AnimeColors.starlightViolet]) {
        self.colors = colors
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(AnimeFont.bodyBold)
            .foregroundColor(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(
                LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing),
                in: RoundedRectangle(cornerRadius: 15, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.28), lineWidth: 1)
            )
            .shadow(color: (colors.first ?? AnimeColors.sakuraPink).opacity(configuration.isPressed ? 0.2 : 0.42), radius: 8, x: 0, y: 3)
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(.spring(response: 0.2, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

public struct AnimeCoverArtworkView: View {
    @EnvironmentObject private var library: GameLibraryStore
    @EnvironmentObject private var artworkService: AnimeArtworkService
    public let game: GameEntry
    public let resolvedRootURL: URL?

    @State private var loadedImage: UIImage?

    public init(game: GameEntry, resolvedRootURL: URL? = nil) {
        self.game = game
        self.resolvedRootURL = resolvedRootURL
    }

    public var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(
                colors: gradientForEngine(game.effectiveEngine),
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if let loadedImage {
                Image(uiImage: loadedImage)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.12))
                        .frame(width: 96, height: 96)
                        .offset(x: 48, y: -34)
                    VStack(spacing: 6) {
                        Image(systemName: iconForEngine(game.effectiveEngine))
                            .font(.system(size: 34, weight: .bold))
                            .foregroundColor(.white.opacity(0.92))
                        Text(game.effectiveEngine.shortBadge)
                            .font(AnimeFont.cardTitle)
                            .foregroundColor(.white)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            LinearGradient(
                colors: [.clear, Color.black.opacity(0.68)],
                startPoint: .center,
                endPoint: .bottom
            )

            HStack(spacing: 6) {
                AnimePillBadge(
                    game.effectiveEngine.shortBadge,
                    tint: game.effectiveEngine.isPlayableInCurrentBuild ? AnimeColors.mintEmerald : AnimeColors.amberStar
                )
                Spacer()
                if game.gestureProfile.showVirtualPad {
                    Image(systemName: "gamecontroller.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                        .padding(6)
                        .background(AnimeColors.sakuraPink.opacity(0.75), in: Circle())
                }
            }
            .padding(10)
        }
        .clipped()
        .task(id: "\(game.id.uuidString)-\(game.customCoverFileName ?? "")") {
            if let customURL = library.customCoverURL(for: game),
               let img = AnimeArtworkService.downsampleImage(at: customURL, maxPixelSize: 720) {
                loadedImage = img
                return
            }
            let scopedLoc = resolvedRootURL == nil ? (try? library.resolveLocation(for: game)) : nil
            defer { scopedLoc?.stopAccessIfNeeded() }
            let targetRoot = resolvedRootURL ?? scopedLoc?.rootURL
            if let localCover = artworkService.resolveLocalCoverURL(in: targetRoot),
               let img = AnimeArtworkService.downsampleImage(at: localCover, maxPixelSize: 640) {
                loadedImage = img
                return
            }
            if artworkService.isEnabled,
               let item = await artworkService.fetchGameFallbackArtworkIfNeeded(for: game.id),
               let img = await artworkService.loadOrFetchDownsampledImage(from: item.imageURL, maxPixelSize: 640) {
                loadedImage = img
            }
        }
    }

    private func iconForEngine(_ engine: EngineType) -> String {
        switch engine.camp {
        case .campA: return "globe.asia.australia.fill"
        case .campB: return "sparkles.tv.fill"
        case .campC: return "crown.fill"
        case .campD: return "gamecontroller.fill"
        case .campE: return "wand.and.stars"
        case .tier2Win32: return "desktopcomputer"
        case .tier3Android: return "candybarphone"
        default: return "sparkles.tv.fill"
        }
    }

    private func gradientForEngine(_ engine: EngineType) -> [Color] {
        switch engine.camp {
        case .campA: return [Color(red: 0.94, green: 0.36, blue: 0.65), Color(red: 0.42, green: 0.28, blue: 0.80)]
        case .campB: return [Color(red: 0.34, green: 0.46, blue: 0.95), Color(red: 0.20, green: 0.74, blue: 0.90)]
        case .campC: return [Color(red: 0.66, green: 0.32, blue: 0.88), Color(red: 0.96, green: 0.46, blue: 0.58)]
        case .campD: return [Color(red: 0.20, green: 0.72, blue: 0.64), Color(red: 0.32, green: 0.42, blue: 0.88)]
        case .campE: return [Color(red: 0.92, green: 0.44, blue: 0.34), Color(red: 0.56, green: 0.24, blue: 0.70)]
        case .tier2Win32: return [Color(red: 0.26, green: 0.58, blue: 0.94), Color(red: 0.38, green: 0.26, blue: 0.76)]
        case .tier3Android: return [Color(red: 0.22, green: 0.78, blue: 0.58), Color(red: 0.20, green: 0.50, blue: 0.78)]
        default: return [AnimeColors.starlightViolet.opacity(0.8), AnimeColors.canvasBottom]
        }
    }
}
