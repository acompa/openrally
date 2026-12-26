import OpenRallyCore
import SwiftUI

// MARK: - Color Token Bridge

extension Color {
    /// Creates a SwiftUI `Color` from a pure-Swift `OpenRallyCore.RGBColorToken`.
    init(token: RGBColorToken) {
        self.init(
            .sRGB,
            red: token.red,
            green: token.green,
            blue: token.blue,
            opacity: token.alpha
        )
    }
}

// MARK: - Watch Theme (RallySlice Brand Identity v3.1 — OLED Warm Dark)

enum WatchTheme {
    // Surfaces & Borders
    static let background = Color(token: OpenRallyColors.darkBackground)
    static let surface = Color(token: OpenRallyColors.darkSurface)
    static let surfaceElevated = Color(token: OpenRallyColors.darkSurfaceElevated)
    static let card = Color(token: OpenRallyColors.darkCard)
    static let border = Color(token: OpenRallyColors.darkBorder)
    static let borderStrong = Color(token: OpenRallyColors.darkBorderStrong)

    // Typography Colors
    static let textPrimary = Color(token: OpenRallyColors.darkTextPrimary)
    static let textSecondary = Color(token: OpenRallyColors.darkTextSecondary)
    static let textMuted = Color(token: OpenRallyColors.darkTextMuted)

    // Clay & Flame Palette A
    static let paletteAGold = Color(token: OpenRallyColors.paletteAGold)
    static let paletteAOrange = Color(token: OpenRallyColors.paletteAOrange)
    static let paletteARed = Color(token: OpenRallyColors.paletteARed)
    static let clayAmber = Color(token: OpenRallyColors.clayAmber)

    // Strict Accent: Active Server & Live Synced Indicator ONLY
    static let tennisBall = Color(token: OpenRallyColors.tennisBall)

    static let flameGradient = LinearGradient(
        colors: [paletteAGold, paletteAOrange, paletteARed],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let deepIconGradient = LinearGradient(
        colors: OpenRallyColors.iconGradientStops.map(Color.init(token:)),
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    // Typography Helpers
    static func scoreFont(size: CGFloat = CGFloat(OpenRallyTypography.watchScoreMonoSize)) -> Font {
        .system(size: size, weight: .bold, design: .monospaced)
    }

    static func compactMonoFont(size: CGFloat = 12, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func labelFont(size: CGFloat = 12, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

// MARK: - Compact 45°-Rotated Striped Racket Mark

struct OpenRallyWatchMark: View {
    var size: CGFloat = 18
    var showBadgeBackground: Bool = false

    var body: some View {
        ZStack {
            if showBadgeBackground {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(WatchTheme.deepIconGradient)
            }

            Canvas { context, canvasSize in
                let side = min(canvasSize.width, canvasSize.height)
                let center = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
                let scale = side / 100.0

                // Draw 45-degree rotated striped racket
                context.drawLayer { layer in
                    layer.translateBy(x: center.x, y: center.y)
                    layer.rotate(by: .degrees(45))

                    let headRect = CGRect(
                        x: -18 * scale,
                        y: -36 * scale,
                        width: 36 * scale,
                        height: 46 * scale
                    )
                    let headPath = Path(ellipseIn: headRect)

                    // Six string stripes clipped inside the racket head
                    layer.drawLayer { stripes in
                        stripes.clip(to: headPath)
                        var stripePath = Path()
                        let stripeYs: [CGFloat] = [-27, -20.5, -14, -7.5, -1, 5.5]
                        for y in stripeYs {
                            stripePath.move(to: CGPoint(x: -22 * scale, y: y * scale))
                            stripePath.addLine(to: CGPoint(x: 22 * scale, y: y * scale))
                        }
                        stripes.stroke(
                            stripePath,
                            with: .color(WatchTheme.textPrimary.opacity(0.85)),
                            lineWidth: max(0.8, 1.9 * scale)
                        )
                    }

                    // Racket head outer frame
                    let frameFill: GraphicsContext.Shading = showBadgeBackground
                        ? .color(.white)
                        : .linearGradient(
                            Gradient(colors: [
                                WatchTheme.paletteAGold,
                                WatchTheme.paletteAOrange,
                                WatchTheme.paletteARed,
                            ]),
                            startPoint: CGPoint(x: -20 * scale, y: -36 * scale),
                            endPoint: CGPoint(x: 20 * scale, y: 36 * scale)
                        )

                    layer.stroke(
                        headPath,
                        with: frameFill,
                        lineWidth: max(1.3, 4.4 * scale)
                    )

                    // Throat V + Handle
                    var throatPath = Path()
                    throatPath.move(to: CGPoint(x: -7.5 * scale, y: 9 * scale))
                    throatPath.addLine(to: CGPoint(x: 0, y: 22 * scale))
                    throatPath.addLine(to: CGPoint(x: 7.5 * scale, y: 9 * scale))
                    layer.stroke(
                        throatPath,
                        with: frameFill,
                        style: StrokeStyle(
                            lineWidth: max(1.1, 3.6 * scale),
                            lineCap: .round,
                            lineJoin: .round
                        )
                    )

                    var handlePath = Path()
                    handlePath.move(to: CGPoint(x: 0, y: 21 * scale))
                    handlePath.addLine(to: CGPoint(x: 0, y: 39 * scale))
                    layer.stroke(
                        handlePath,
                        with: frameFill,
                        style: StrokeStyle(
                            lineWidth: max(1.4, 5.0 * scale),
                            lineCap: .round
                        )
                    )
                }

                // Optic Tennis Ball accent dot
                let ballDiameter = 15.0 * scale
                let ballRect = CGRect(
                    x: center.x - 30.0 * scale,
                    y: center.y - 30.0 * scale,
                    width: ballDiameter,
                    height: ballDiameter
                )
                context.fill(Path(ellipseIn: ballRect), with: .color(WatchTheme.tennisBall))
            }
            .padding(showBadgeBackground ? size * 0.12 : 0)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Sweaty-Court High-Contrast Tap Button Styles

struct PrimaryScoreButtonStyle: ButtonStyle {
    var minHeight: CGFloat = 52
    var cornerRadius: CGFloat = 14

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .heavy, design: .rounded))
            .foregroundStyle(WatchTheme.textPrimary)
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(WatchTheme.flameGradient)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(Color.white.opacity(configuration.isPressed ? 0.35 : 0.16), lineWidth: 1)
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .opacity(configuration.isPressed ? 0.9 : 1.0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct OpponentScoreButtonStyle: ButtonStyle {
    var minHeight: CGFloat = 52
    var cornerRadius: CGFloat = 14

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .heavy, design: .rounded))
            .foregroundStyle(WatchTheme.textPrimary)
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(configuration.isPressed ? WatchTheme.card : WatchTheme.surfaceElevated)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(WatchTheme.borderStrong, lineWidth: 1.5)
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct CompactActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundStyle(isEnabled ? WatchTheme.textSecondary : WatchTheme.textMuted)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background(
                Capsule()
                    .fill(configuration.isPressed ? WatchTheme.surfaceElevated : WatchTheme.surface)
                    .overlay(
                        Capsule()
                            .stroke(WatchTheme.border, lineWidth: 1)
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .opacity(isEnabled ? 1.0 : 0.45)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
