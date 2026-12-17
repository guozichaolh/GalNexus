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
    public init() {}

    public var body: some View {
        ZStack {
            LinearGradient(
                colors: [AnimeColors.canvasTop, AnimeColors.canvasMid, AnimeColors.canvasBottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [AnimeColors.sakuraPink.opacity(0.18), .clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 380
            )
            RadialGradient(
                colors: [AnimeColors.starlightViolet.opacity(0.20), .clear],
                center: .bottomLeading,
                startRadius: 20,
                endRadius: 420
            )
        }
        .ignoresSafeArea()
    }
}

public struct AnimeGlassCard<Content: View>: View {
    private let paddingValue: CGFloat
    private let content: Content

    public init(padding: CGFloat = 16, @ViewBuilder content: () -> Content) {
        self.paddingValue = padding
        self.content = content()
    }

    public var body: some View {
        content
            .padding(paddingValue)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(AnimeColors.cardSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        AnimeColors.sakuraPink.opacity(0.45),
                                        AnimeColors.starlightViolet.opacity(0.32),
                                        AnimeColors.skyCyan.opacity(0.22)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1.2
                            )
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
        .background(tint.opacity(0.28), in: Capsule())
        .overlay(
            Capsule().strokeBorder(tint.opacity(0.65), lineWidth: 1)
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
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .opacity(configuration.isPressed ? 0.9 : 1.0)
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
                    Image(systemName: "sparkles.tv.fill")
                        .font(.system(size: 32, weight: .bold))
                        .foregroundColor(.white.opacity(0.88))
                    Text(game.effectiveEngine.shortBadge)
                        .font(AnimeFont.cardTitle)
                        .foregroundColor(.white)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            LinearGradient(
                colors: [.clear, Color.black.opacity(0.65)],
                startPoint: .center,
                endPoint: .bottom
            )

            AnimePillBadge(
                game.effectiveEngine.shortBadge,
                tint: game.effectiveEngine.isPlayableInCurrentBuild ? AnimeColors.mintEmerald : AnimeColors.amberStar
            )
            .padding(10)
        }
        .clipped()
        .task(id: game.id) {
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

    private func gradientForEngine(_ engine: EngineType) -> [Color] {
        switch engine.camp {
        case .campA: return [Color(red: 0.92, green: 0.34, blue: 0.62), Color(red: 0.42, green: 0.28, blue: 0.78)]
        case .campB: return [Color(red: 0.36, green: 0.44, blue: 0.92), Color(red: 0.22, green: 0.72, blue: 0.88)]
        case .campC: return [Color(red: 0.64, green: 0.32, blue: 0.86), Color(red: 0.95, green: 0.46, blue: 0.56)]
        case .campD: return [Color(red: 0.22, green: 0.68, blue: 0.64), Color(red: 0.32, green: 0.42, blue: 0.86)]
        case .campE: return [Color(red: 0.88, green: 0.42, blue: 0.32), Color(red: 0.56, green: 0.24, blue: 0.68)]
        default: return [AnimeColors.starlightViolet.opacity(0.8), AnimeColors.canvasBottom]
        }
    }
}
