import SwiftUI
import UIKit

/*
 * Semantic palette aligned with iOS 26 / iOS 27.3 Liquid Glass HIG:
 * - Content surfaces use adaptive Apple system grouped colors (light & dark safe).
 * - Optical accent tones stay desaturated and refined (no neon/AI gradients).
 */
public enum AnimeColors {
    public static let canvasTop = Color(uiColor: .systemGroupedBackground)
    public static let canvasMid = Color(uiColor: .systemGroupedBackground)
    public static let canvasBottom = Color(uiColor: .systemGroupedBackground)

    public static let sakuraPink = Color(red: 0.87, green: 0.34, blue: 0.46)       // Refined Sakura Crimson
    public static let starlightViolet = Color(red: 0.42, green: 0.44, blue: 0.78)  // Soft Slate Indigo
    public static let skyCyan = Color(red: 0.16, green: 0.56, blue: 0.86)          // Optical Clear Blue
    public static let mintEmerald = Color(red: 0.18, green: 0.64, blue: 0.48)      // Natural Jade Green
    public static let amberStar = Color(red: 0.86, green: 0.56, blue: 0.16)        // Warm Brass Amber

    public static let textPrimary = Color.primary
    public static let textSecondary = Color.secondary
    public static let cardSurface = Color(uiColor: .secondarySystemGroupedBackground)
    public static let pillSurface = Color(uiColor: .tertiarySystemFill)
}

public enum AppAppearanceMode: String, CaseIterable, Codable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色琉璃"
        case .dark: return "深色暗夜"
        }
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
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
        case .sakuraNight: return "樱绯"
        case .cyberSky: return "晴岚"
        case .sunsetShrine: return "暖柿"
        case .moonlightSnow: return "霜钛"
        case .matchaGarden: return "若竹"
        }
    }

    public var iconName: String {
        switch self {
        case .sakuraNight: return "camera.macro"
        case .cyberSky: return "drop.fill"
        case .sunsetShrine: return "sun.max.fill"
        case .moonlightSnow: return "snowflake"
        case .matchaGarden: return "leaf.fill"
        }
    }

    public var accentPrimary: Color {
        switch self {
        case .sakuraNight: return Color(red: 0.86, green: 0.34, blue: 0.46)
        case .cyberSky: return Color(red: 0.14, green: 0.54, blue: 0.88)
        case .sunsetShrine: return Color(red: 0.85, green: 0.42, blue: 0.24)
        case .moonlightSnow: return Color(red: 0.42, green: 0.50, blue: 0.64)
        case .matchaGarden: return Color(red: 0.20, green: 0.60, blue: 0.44)
        }
    }

    public var accentSecondary: Color {
        switch self {
        case .sakuraNight: return Color(red: 0.62, green: 0.42, blue: 0.62)
        case .cyberSky: return Color(red: 0.26, green: 0.48, blue: 0.74)
        case .sunsetShrine: return Color(red: 0.76, green: 0.34, blue: 0.38)
        case .moonlightSnow: return Color(red: 0.54, green: 0.60, blue: 0.72)
        case .matchaGarden: return Color(red: 0.30, green: 0.58, blue: 0.54)
        }
    }

    public var accentTertiary: Color {
        switch self {
        case .sakuraNight: return Color(red: 0.26, green: 0.58, blue: 0.74)
        case .cyberSky: return Color(red: 0.20, green: 0.62, blue: 0.54)
        case .sunsetShrine: return Color(red: 0.84, green: 0.58, blue: 0.24)
        case .moonlightSnow: return Color(red: 0.46, green: 0.64, blue: 0.74)
        case .matchaGarden: return Color(red: 0.64, green: 0.58, blue: 0.28)
        }
    }

    public var canvasColors: [Color] {
        [
            Color(uiColor: .systemGroupedBackground),
            Color(uiColor: .systemGroupedBackground)
        ]
    }

    public var cardBorderColors: [Color] {
        [Color.primary.opacity(0.09), Color.primary.opacity(0.05)]
    }

    public var buttonGradient: [Color] {
        [accentPrimary, accentPrimary]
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

    @Published public var appearanceMode: AppAppearanceMode {
        didSet {
            defaults.set(appearanceMode.rawValue, forKey: Self.appearanceKey)
        }
    }

    private let defaults: UserDefaults
    private static let storageKey = "galnexus.anime.theme_preset"
    private static let appearanceKey = "galnexus.anime.appearance_mode"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let raw = defaults.string(forKey: Self.storageKey),
           let parsed = AnimeThemePreset(rawValue: raw) {
            self.preset = parsed
        } else {
            self.preset = .sakuraNight
        }
        if let modeRaw = defaults.string(forKey: Self.appearanceKey),
           let parsedMode = AppAppearanceMode(rawValue: modeRaw) {
            self.appearanceMode = parsedMode
        } else {
            self.appearanceMode = .system
        }
    }

    public var accentPrimary: Color { preset.accentPrimary }
    public var accentSecondary: Color { preset.accentSecondary }
    public var accentTertiary: Color { preset.accentTertiary }
}

/*
 * Native SF Pro typography system with strict legibility floor (>= 14pt, zero .caption2).
 */
public enum AnimeFont {
    public static let heroTitle = Font.system(size: 28, weight: .bold, design: .default)
    public static let pageTitle = Font.system(size: 24, weight: .bold, design: .default)
    public static let sectionTitle = Font.system(size: 20, weight: .semibold, design: .default)
    public static let cardTitle = Font.system(size: 17, weight: .semibold, design: .default)
    public static let body = Font.system(size: 16, weight: .regular, design: .default)
    public static let bodyBold = Font.system(size: 16, weight: .semibold, design: .default)
    public static let subheadline = Font.system(size: 15, weight: .regular, design: .default)
    public static let badge = Font.system(size: 14, weight: .semibold, design: .rounded)
    public static let mono = Font.system(size: 14, weight: .regular, design: .monospaced)
}

/*
 * iOS 26 / iOS 27.3 Native Liquid Glass modifier with optical material fallback for iOS 16–25
 * and automatic accessibility Reduce Transparency adaptation.
 */
public struct GalLiquidGlassModifier<S: InsettableShape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    public let shape: S
    public let interactive: Bool
    public let tint: Color?

    public init(shape: S, interactive: Bool = false, tint: Color? = nil) {
        self.shape = shape
        self.interactive = interactive
        self.tint = tint
    }

    @ViewBuilder
    public func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(resolvedGlass(), in: shape)
        } else {
            content
                .background(fallbackSurface)
                .overlay(specularRim)
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08), radius: 10, x: 0, y: 4)
        }
    }

    @available(iOS 26.0, *)
    private func resolvedGlass() -> Glass {
        var glass: Glass = .regular
        if let tint {
            glass = glass.tint(tint)
        }
        if interactive {
            glass = glass.interactive()
        }
        return glass
    }

    @ViewBuilder
    private var fallbackSurface: some View {
        if reduceTransparency {
            shape.fill(Color(uiColor: .secondarySystemBackground))
        } else {
            ZStack {
                shape.fill(.ultraThinMaterial)
                if let tint {
                    shape.fill(tint.opacity(0.16))
                }
            }
        }
    }

    private var specularRim: some View {
        let topHighlight = colorScheme == .dark ? 0.34 : 0.65
        let bottomFade = colorScheme == .dark ? 0.06 : 0.12
        return shape.strokeBorder(
            LinearGradient(
                colors: [
                    Color.white.opacity(topHighlight),
                    Color.white.opacity(bottomFade),
                    Color.primary.opacity(0.06)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            lineWidth: 0.7
        )
    }
}

public extension View {
    func galLiquidGlass<S: InsettableShape>(
        in shape: S,
        interactive: Bool = false,
        tint: Color? = nil
    ) -> some View {
        modifier(GalLiquidGlassModifier(shape: shape, interactive: interactive, tint: tint))
    }
}

/*
 * Groups neighboring Liquid Glass controls so iOS 26 / iOS 27.3 can optically merge & morph them.
 */
public struct GalGlassGroup<Content: View>: View {
    public let spacing: CGFloat
    private let content: Content

    public init(spacing: CGFloat = 10, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    @ViewBuilder
    public var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

/*
 * Clean system-grouped canvas with an extremely restrained ambient corner wash (<= 8% opacity).
 * Zero fake sparkles, zero floating petals, zero neon radial blobs.
 */
public struct AnimeBackdropView: View {
    public var presetOverride: AnimeThemePreset?
    @ObservedObject private var sharedTheme = AnimeThemeManager.shared

    public init(preset: AnimeThemePreset? = nil) {
        self.presetOverride = preset
    }

    public var body: some View {
        let active = presetOverride ?? sharedTheme.preset
        ZStack {
            Color(uiColor: .systemGroupedBackground)
            RadialGradient(
                colors: [active.accentPrimary.opacity(0.075), .clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 420
            )
        }
        .ignoresSafeArea()
    }
}

/*
 * Clean content-layer card following HIG strict separation (no glass-on-glass stacking).
 */
public struct AnimeGlassCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    private let paddingValue: CGFloat
    private let borderColors: [Color]?
    private let content: Content

    public init(padding: CGFloat = 16, borderColors: [Color]? = nil, @ViewBuilder content: () -> Content) {
        self.paddingValue = padding
        self.borderColors = borderColors
        self.content = content()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        content
            .padding(paddingValue)
            .background(
                shape
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.045),
                        radius: colorScheme == .dark ? 8 : 6,
                        x: 0,
                        y: 2
                    )
            )
            .overlay(
                shape.strokeBorder(
                    borderColors.map { LinearGradient(colors: $0, startPoint: .topLeading, endPoint: .bottomTrailing) }
                        ?? LinearGradient(
                            colors: [
                                Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06),
                                Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.03)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                    lineWidth: 0.6
                )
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
        HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(AnimeFont.badge)
            }
            Text(title)
                .font(AnimeFont.badge)
                .lineLimit(1)
        }
        .foregroundColor(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(tint.opacity(0.14), in: Capsule())
        .overlay(
            Capsule().strokeBorder(tint.opacity(0.24), lineWidth: 0.6)
        )
    }
}

public struct AnimePrimaryButtonStyle: ButtonStyle {
    public var colors: [Color]

    public init(colors: [Color] = []) {
        self.colors = colors
    }

    public func makeBody(configuration: Configuration) -> some View {
        ThemedPrimaryButtonBody(configuration: configuration, customBase: colors.first)
    }

    private struct ThemedPrimaryButtonBody: View {
        @ObservedObject private var themeManager = AnimeThemeManager.shared
        let configuration: Configuration
        let customBase: Color?

        var body: some View {
            let base = customBase ?? themeManager.accentPrimary
            configuration.label
                .font(AnimeFont.bodyBold)
                .foregroundColor(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(
                    base,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
                .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
                .opacity(configuration.isPressed ? 0.88 : 1.0)
                .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
        }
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
                VStack(spacing: 6) {
                    Image(systemName: iconForEngine(game.effectiveEngine))
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundColor(.white.opacity(0.92))
                    Text(game.effectiveEngine.shortBadge)
                        .font(AnimeFont.cardTitle)
                        .foregroundColor(.white.opacity(0.95))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            LinearGradient(
                colors: [.clear, Color.black.opacity(0.52)],
                startPoint: .center,
                endPoint: .bottom
            )

            HStack(spacing: 6) {
                Text(game.effectiveEngine.shortBadge)
                    .font(AnimeFont.badge)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.45), in: Capsule())

                Spacer()
                if game.gestureProfile.showVirtualPad {
                    Image(systemName: "gamecontroller.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(6)
                        .background(Color.black.opacity(0.45), in: Circle())
                }
            }
            .padding(10)
        }
        .clipped()
        .task(id: "\(game.id.uuidString)-\(game.customCoverFileName ?? "")") {
            if let customURL = library.customCoverURL(for: game),
               let img = await Task.detached(priority: .utility, operation: {
                   AnimeArtworkService.downsampleImage(at: customURL, maxPixelSize: 720)
               }).value {
                loadedImage = img
                return
            }
            let scopedLoc = resolvedRootURL == nil ? (try? library.resolveLocation(for: game)) : nil
            defer { scopedLoc?.stopAccessIfNeeded() }
            let targetRoot = resolvedRootURL ?? scopedLoc?.rootURL
            if let localCover = artworkService.resolveLocalCoverURL(in: targetRoot),
               let img = await Task.detached(priority: .utility, operation: {
                   AnimeArtworkService.downsampleImage(at: localCover, maxPixelSize: 640)
               }).value {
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
        case .campB: return "rectangle.stack.fill"
        case .campC: return "crown.fill"
        case .campD: return "gamecontroller.fill"
        case .campE: return "film.stack.fill"
        case .tier2Win32: return "desktopcomputer"
        case .tier3Android: return "candybarphone"
        default: return "square.grid.2x2.fill"
        }
    }

    private func gradientForEngine(_ engine: EngineType) -> [Color] {
        switch engine.camp {
        case .campA: return [Color(red: 0.68, green: 0.34, blue: 0.48), Color(red: 0.34, green: 0.32, blue: 0.56)]
        case .campB: return [Color(red: 0.24, green: 0.42, blue: 0.66), Color(red: 0.16, green: 0.54, blue: 0.64)]
        case .campC: return [Color(red: 0.48, green: 0.34, blue: 0.62), Color(red: 0.66, green: 0.38, blue: 0.48)]
        case .campD: return [Color(red: 0.18, green: 0.54, blue: 0.48), Color(red: 0.24, green: 0.38, blue: 0.62)]
        case .campE: return [Color(red: 0.66, green: 0.40, blue: 0.30), Color(red: 0.44, green: 0.28, blue: 0.46)]
        case .tier2Win32: return [Color(red: 0.22, green: 0.46, blue: 0.72), Color(red: 0.26, green: 0.32, blue: 0.54)]
        case .tier3Android: return [Color(red: 0.18, green: 0.56, blue: 0.46), Color(red: 0.18, green: 0.40, blue: 0.58)]
        default: return [Color(red: 0.32, green: 0.34, blue: 0.44), Color(red: 0.22, green: 0.24, blue: 0.30)]
        }
    }
}
