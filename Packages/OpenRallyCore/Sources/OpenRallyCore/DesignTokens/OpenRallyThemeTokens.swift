import Foundation

/// Pure-Swift color token (no UIKit/AppKit/SwiftUI dependency) parsed from `#RRGGBB` hex.
public struct RGBColorToken: Codable, Sendable, Hashable {
    public let hex: String
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double

    public init(hex: String, alpha: Double = 1.0) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
            .uppercased()

        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)

        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0

        self.hex = "#\(cleaned)"
        self.red = r
        self.green = g
        self.blue = b
        self.alpha = min(1.0, max(0.0, alpha))
    }
}

/// Brand color tokens adapted from RallySlice Brand Identity v3.1 for OpenRally.
public enum OpenRallyColors: Sendable {
    // MARK: - Palette A (Primary Brand Flame)
    public static let paletteAGold = RGBColorToken(hex: "#E5A80E")
    public static let paletteAOrange = RGBColorToken(hex: "#E56210")
    public static let paletteARed = RGBColorToken(hex: "#D93636")

    // MARK: - Original Clay & Flame
    public static let clayAmber = RGBColorToken(hex: "#FBBF24")
    public static let clayLightOrange = RGBColorToken(hex: "#FB923C")
    public static let clayOrange = RGBColorToken(hex: "#F97316")
    public static let flameRed = RGBColorToken(hex: "#EF4444")
    public static let deepFlameRed = RGBColorToken(hex: "#DC2626")

    // MARK: - Deep Icon Gradient
    public static let iconGradientStart = RGBColorToken(hex: "#D97706")
    public static let iconGradientMid = RGBColorToken(hex: "#DC2626")
    public static let iconGradientEnd = RGBColorToken(hex: "#991B1B")

    public static let iconGradientStops: [RGBColorToken] = [
        iconGradientStart,
        iconGradientMid,
        iconGradientEnd,
    ]

    // MARK: - Tennis Ball Accent
    public static let tennisBall = RGBColorToken(hex: "#C8E64E")
    public static let tennisBallDark = RGBColorToken(hex: "#9ABF30")
    public static let tennisBallHighlight = RGBColorToken(hex: "#D4F060")

    // MARK: - Warm Dark Neutrals (Default Court/Watch Surface)
    public static let darkBackground = RGBColorToken(hex: "#0B0A08")
    public static let darkSurface = RGBColorToken(hex: "#13120F")
    public static let darkSurfaceElevated = RGBColorToken(hex: "#1C1A16")
    public static let darkCard = RGBColorToken(hex: "#242019")
    public static let darkBorder = RGBColorToken(hex: "#2E2A24")
    public static let darkBorderStrong = RGBColorToken(hex: "#3D3228")
    public static let darkTextMuted = RGBColorToken(hex: "#655D54")
    public static let darkTextSecondary = RGBColorToken(hex: "#9A9088")
    public static let darkTextPrimary = RGBColorToken(hex: "#F2EDE8")

    // MARK: - Warm Light Neutrals
    public static let lightBackground = RGBColorToken(hex: "#FBF8F4")
    public static let lightSurface = RGBColorToken(hex: "#F0EBE3")
    public static let lightSurfaceElevated = RGBColorToken(hex: "#E6DFD5")
    public static let lightBorder = RGBColorToken(hex: "#DDD5CA")
    public static let lightBorderStrong = RGBColorToken(hex: "#CEC4B6")
    public static let lightTextSecondary = RGBColorToken(hex: "#6B6358")
    public static let lightTextPrimary = RGBColorToken(hex: "#1C1A16")
}

/// Brand typography family names and scale constants.
public enum OpenRallyTypography: Sendable {
    public static let displayFontFamily = "Cabinet Grotesk"
    public static let bodyFontFamily = "DM Sans"
    public static let monoFontFamily = "JetBrains Mono"

    public static let heroSize: Double = 36.0
    public static let titleSize: Double = 24.0
    public static let headlineSize: Double = 18.0
    public static let bodySize: Double = 15.0
    public static let captionSize: Double = 12.0
    public static let scoreboardMonoSize: Double = 28.0
    public static let watchScoreMonoSize: Double = 34.0
}

/// Shared geometric proportions (normalized to a 100x100 viewBox) for the OpenRally racket & ball mark.
public enum OpenRallyLogoGeometry: Sendable {
    public static let viewBoxSize: Double = 100.0
    /// Racket head oval center and semi-axes in normalized `[0, 1]` coordinates.
    public static let racketHeadCenter = NormalizedPoint(x: 0.56, y: 0.40)
    public static let racketHeadRadiusX: Double = 0.21
    public static let racketHeadRadiusY: Double = 0.27
    public static let racketFrameStrokeFraction: Double = 0.055
    /// Clockwise tilt angle (degrees) for the racket axis.
    public static let racketTiltDegrees: Double = 38.0
    public static let handleWidthFraction: Double = 0.065
    public static let handleLengthFraction: Double = 0.26
    public static let throatSplitAngleDegrees: Double = 26.0
    /// Optic tennis ball accent nestled near the upper-left strike zone.
    public static let ballCenter = NormalizedPoint(x: 0.27, y: 0.30)
    public static let ballRadiusFraction: Double = 0.095
    /// Diagonal rally-slice cut line across the lower mark.
    public static let sliceLineStart = NormalizedPoint(x: 0.16, y: 0.80)
    public static let sliceLineEnd = NormalizedPoint(x: 0.86, y: 0.22)
}
