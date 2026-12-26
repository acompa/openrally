import OpenRallyCore
import SwiftUI

/// User-selectable color scheme override for OpenRally iOS.
public enum AppThemePreference: String, Codable, CaseIterable, Sendable, Identifiable {
    case system
    case dark
    case light

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "System"
        case .dark: return "Warm Dark"
        case .light: return "Warm Light"
        }
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }
}

public extension Color {
    /// Creates a SwiftUI `Color` from a platform-agnostic `OpenRallyCore.RGBColorToken`.
    init(token: RGBColorToken) {
        self.init(
            .sRGB,
            red: token.red,
            green: token.green,
            blue: token.blue,
            opacity: token.alpha
        )
    }

    // MARK: - Brand Flame Tokens (Palette A & Original Clay & Flame)
    static let rallyGold = Color(token: OpenRallyColors.paletteAGold)
    static let rallyOrange = Color(token: OpenRallyColors.paletteAOrange)
    static let rallyRed = Color(token: OpenRallyColors.paletteARed)

    static let clayAmber = Color(token: OpenRallyColors.clayAmber)
    static let clayLightOrange = Color(token: OpenRallyColors.clayLightOrange)
    static let clayOrange = Color(token: OpenRallyColors.clayOrange)
    static let flameRed = Color(token: OpenRallyColors.flameRed)
    static let deepFlameRed = Color(token: OpenRallyColors.deepFlameRed)

    // MARK: - Deep Icon Gradient Tokens
    static let iconGradientStart = Color(token: OpenRallyColors.iconGradientStart)
    static let iconGradientMid = Color(token: OpenRallyColors.iconGradientMid)
    static let iconGradientEnd = Color(token: OpenRallyColors.iconGradientEnd)

    // MARK: - Tennis Ball Accent (Strictly active indicators, badges, live/synced, ball overlay)
    static let tennisBall = Color(token: OpenRallyColors.tennisBall)
    static let tennisBallDark = Color(token: OpenRallyColors.tennisBallDark)
    static let tennisBallHighlight = Color(token: OpenRallyColors.tennisBallHighlight)
}

/// Adaptive Warm Dark / Warm Light surface and semantic palette following RallySlice Brand Identity v3.1.
public struct OpenRallyPalette: Sendable {
    public let colorScheme: ColorScheme

    public init(colorScheme: ColorScheme) {
        self.colorScheme = colorScheme
    }

    public var isDark: Bool {
        colorScheme == .dark
    }

    public var background: Color {
        Color(token: isDark ? OpenRallyColors.darkBackground : OpenRallyColors.lightBackground)
    }

    public var surface: Color {
        Color(token: isDark ? OpenRallyColors.darkSurface : OpenRallyColors.lightSurface)
    }

    public var surface2: Color {
        Color(token: isDark ? OpenRallyColors.darkSurfaceElevated : OpenRallyColors.lightSurfaceElevated)
    }

    public var card: Color {
        isDark
            ? Color(token: OpenRallyColors.darkCard)
            : Color(token: OpenRallyColors.lightSurface)
    }

    public var border: Color {
        Color(token: isDark ? OpenRallyColors.darkBorder : OpenRallyColors.lightBorder)
    }

    public var borderStrong: Color {
        Color(token: isDark ? OpenRallyColors.darkBorderStrong : OpenRallyColors.lightBorderStrong)
    }

    public var textPrimary: Color {
        Color(token: isDark ? OpenRallyColors.darkTextPrimary : OpenRallyColors.lightTextPrimary)
    }

    public var textSecondary: Color {
        Color(token: isDark ? OpenRallyColors.darkTextSecondary : OpenRallyColors.lightTextSecondary)
    }

    public var textMuted: Color {
        isDark
            ? Color(token: OpenRallyColors.darkTextMuted)
            : Color(token: OpenRallyColors.lightTextSecondary).opacity(0.75)
    }

    /// Tennis Ball accent adapted slightly darker on Warm Light for crisp active badges.
    public var activeBallAccent: Color {
        isDark ? .tennisBall : .tennisBallDark
    }

    /// Primary Palette A Clay & Flame gradient (`#E5A80E` -> `#E56210` -> `#D93636`).
    public var primaryFlameGradient: LinearGradient {
        LinearGradient(
            colors: [.rallyGold, .rallyOrange, .rallyRed],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// Original Clay & Flame gradient (`#FBBF24` -> `#F97316` -> `#EF4444`) for dark hero/logo highlights.
    public var heroFlameGradient: LinearGradient {
        LinearGradient(
            colors: [.clayAmber, .clayOrange, .flameRed],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// Deep Icon Gradient (`#D97706` -> `#DC2626` -> `#991B1B`) behind white racket mark.
    public var deepIconGradient: LinearGradient {
        LinearGradient(
            colors: OpenRallyColors.iconGradientStops.map { Color(token: $0) },
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

/// Brand typography helpers leveraging `OpenRallyTypography` scale constants.
public enum OpenRallyFont {
    public static func hero() -> Font {
        .system(size: OpenRallyTypography.heroSize, weight: .bold, design: .rounded)
    }

    public static func title() -> Font {
        .system(size: OpenRallyTypography.titleSize, weight: .bold, design: .rounded)
    }

    public static func headline() -> Font {
        .system(size: OpenRallyTypography.headlineSize, weight: .semibold, design: .default)
    }

    public static func body() -> Font {
        .system(size: OpenRallyTypography.bodySize, weight: .regular, design: .default)
    }

    public static func caption() -> Font {
        .system(size: OpenRallyTypography.captionSize, weight: .medium, design: .default)
    }

    public static func monoScore(size: CGFloat = OpenRallyTypography.scoreboardMonoSize) -> Font {
        .system(size: size, weight: .bold, design: .monospaced)
    }

    public static func monoCaption() -> Font {
        .system(size: OpenRallyTypography.captionSize, weight: .semibold, design: .monospaced)
    }
}

public extension View {
    /// Applies a warm surface card with hairline border matching the active theme.
    func rallyCard(_ palette: OpenRallyPalette, cornerRadius: CGFloat = 16) -> some View {
        self
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(palette.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: 1)
            )
    }
}
