import OpenRallyCore
import SwiftUI

/// Native SwiftUI rendering of the OpenRally 45°-rotated 6-stripe tennis racket mark.
public struct OpenRallyLogoMark: View {
    public enum Style: Sendable {
        case whiteOnDeepIconBadge
        case flameGradient
        case monochrome(Color)
    }

    public let size: CGFloat
    public let style: Style
    public let showBallAccent: Bool

    public init(
        size: CGFloat = 44,
        style: Style = .whiteOnDeepIconBadge,
        showBallAccent: Bool = true
    ) {
        self.size = size
        self.style = style
        self.showBallAccent = showBallAccent
    }

    public var body: some View {
        ZStack {
            if case .whiteOnDeepIconBadge = style {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: OpenRallyColors.iconGradientStops.map { Color(token: $0) },
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }

            racketCanvas
                .padding(isBadged ? size * 0.14 : 0)
        }
        .frame(width: size, height: size)
        .accessibilityLabel("OpenRally mark")
    }

    private var isBadged: Bool {
        if case .whiteOnDeepIconBadge = style { return true }
        return false
    }

    private var racketCanvas: some View {
        Canvas { context, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height
            let minDim = min(w, h)
            let center = CGPoint(x: w * 0.5, y: h * 0.5)

            let primaryShading: GraphicsContext.Shading
            switch style {
            case .whiteOnDeepIconBadge:
                primaryShading = .color(.white)
            case .flameGradient:
                primaryShading = .linearGradient(
                    Gradient(colors: [.clayAmber, .clayOrange, .flameRed]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: w, y: h)
                )
            case let .monochrome(color):
                primaryShading = .color(color)
            }

            // Draw the 45°-rotated 6-stripe tennis racket centered in the canvas.
            context.drawLayer { layer in
                layer.translateBy(x: center.x, y: center.y)
                layer.rotate(by: .degrees(45))

                let headRx = minDim * OpenRallyLogoGeometry.racketHeadRadiusX * 1.15
                let headRy = minDim * OpenRallyLogoGeometry.racketHeadRadiusY * 1.12
                let headCenterY = -minDim * 0.14
                let headRect = CGRect(
                    x: -headRx,
                    y: headCenterY - headRy,
                    width: headRx * 2,
                    height: headRy * 2
                )

                let frameLineWidth = max(1.6, minDim * OpenRallyLogoGeometry.racketFrameStrokeFraction * 1.15)
                let ovalPath = Path(ellipseIn: headRect)

                // 6 diagonal/parallel speed-slice stripes clipped cleanly inside the racket head.
                layer.drawLayer { stripeLayer in
                    stripeLayer.clip(to: ovalPath)
                    let stripeCount = 6
                    let stripeThickness = max(1.0, minDim * 0.026)
                    let insetSpan = headRy * 1.56
                    let startY = headCenterY - insetSpan * 0.5
                    let step = insetSpan / CGFloat(stripeCount - 1)

                    for i in 0..<stripeCount {
                        let y = startY + CGFloat(i) * step
                        var line = Path()
                        line.move(to: CGPoint(x: -headRx * 1.2, y: y - headRx * 0.14))
                        line.addLine(to: CGPoint(x: headRx * 1.2, y: y + headRx * 0.14))
                        stripeLayer.stroke(
                            line,
                            with: primaryShading,
                            style: StrokeStyle(lineWidth: stripeThickness, lineCap: .round)
                        )
                    }
                }

                // Racket head outer rim.
                layer.stroke(
                    ovalPath,
                    with: primaryShading,
                    style: StrokeStyle(lineWidth: frameLineWidth, lineCap: .round, lineJoin: .round)
                )

                // V-throat connecting the lower oval rim to the shaft.
                let throatTopY = headCenterY + headRy * 0.92
                let throatJoinY = headCenterY + headRy + minDim * 0.14
                var throat = Path()
                throat.move(to: CGPoint(x: -headRx * 0.44, y: throatTopY))
                throat.addLine(to: CGPoint(x: 0, y: throatJoinY))
                throat.addLine(to: CGPoint(x: headRx * 0.44, y: throatTopY))
                layer.stroke(
                    throat,
                    with: primaryShading,
                    style: StrokeStyle(lineWidth: frameLineWidth * 0.85, lineCap: .round, lineJoin: .round)
                )

                // Handle / grip extending below throat.
                let handleWidth = max(2.0, minDim * OpenRallyLogoGeometry.handleWidthFraction * 1.25)
                let handleLength = minDim * OpenRallyLogoGeometry.handleLengthFraction * 1.15
                let handleRect = CGRect(
                    x: -handleWidth * 0.5,
                    y: throatJoinY - frameLineWidth * 0.25,
                    width: handleWidth,
                    height: handleLength
                )
                let handlePath = Path(roundedRect: handleRect, cornerRadius: handleWidth * 0.45)
                layer.fill(handlePath, with: primaryShading)
            }

            // Optic tennis ball accent in the upper-left strike zone.
            if showBallAccent {
                let ballR = minDim * OpenRallyLogoGeometry.ballRadiusFraction * 0.92
                let bx = w * OpenRallyLogoGeometry.ballCenter.x
                let by = h * OpenRallyLogoGeometry.ballCenter.y
                let ballRect = CGRect(x: bx - ballR, y: by - ballR, width: ballR * 2, height: ballR * 2)
                context.fill(Path(ellipseIn: ballRect), with: .color(.tennisBall))
            }
        }
    }
}

/// Bold/light split OpenRally wordmark (**Open**Rally).
public struct OpenRallyWordmark: View {
    public let size: CGFloat
    public let palette: OpenRallyPalette
    public let showMark: Bool

    public init(size: CGFloat = 22, palette: OpenRallyPalette, showMark: Bool = true) {
        self.size = size
        self.palette = palette
        self.showMark = showMark
    }

    public var body: some View {
        HStack(spacing: size * 0.36) {
            if showMark {
                OpenRallyLogoMark(
                    size: size * 1.35,
                    style: palette.isDark ? .whiteOnDeepIconBadge : .whiteOnDeepIconBadge
                )
            }
            HStack(spacing: 0) {
                Text("Open")
                    .font(.system(size: size, weight: .heavy, design: .rounded))
                    .foregroundStyle(palette.textPrimary)
                Text("Rally")
                    .font(.system(size: size, weight: .light, design: .rounded))
                    .foregroundStyle(palette.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("OpenRally")
    }
}

/// Primary Clay & Flame Palette A button style.
public struct FlamePrimaryButtonStyle: ButtonStyle {
    public let palette: OpenRallyPalette
    public let isFullWidth: Bool

    public init(palette: OpenRallyPalette, isFullWidth: Bool = true) {
        self.palette = palette
        self.isFullWidth = isFullWidth
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(maxWidth: isFullWidth ? .infinity : nil)
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(palette.primaryFlameGradient)
            )
            .opacity(configuration.isPressed ? 0.86 : 1.0)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// Secondary warm-surface bordered button style.
public struct SurfaceSecondaryButtonStyle: ButtonStyle {
    public let palette: OpenRallyPalette
    public let isFullWidth: Bool

    public init(palette: OpenRallyPalette, isFullWidth: Bool = false) {
        self.palette = palette
        self.isFullWidth = isFullWidth
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .foregroundStyle(palette.textPrimary)
            .frame(maxWidth: isFullWidth ? .infinity : nil)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(palette.surface2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(palette.borderStrong, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.8 : 1.0)
    }
}

/// Compact pill for live status, Watch sync, thermal state, or rally-detected badges.
/// Uses Tennis Ball accent (`#C8E64E`) strictly for active/live/synced/rally indicators.
public struct StatusPillView: View {
    public enum Tone: Sendable {
        case activeBall
        case warningAmber
        case criticalRed
        case neutral
    }

    public let icon: String?
    public let label: String
    public let tone: Tone
    public let palette: OpenRallyPalette

    public init(
        icon: String? = nil,
        label: String,
        tone: Tone = .neutral,
        palette: OpenRallyPalette
    ) {
        self.icon = icon
        self.label = label
        self.tone = tone
        self.palette = palette
    }

    public var body: some View {
        HStack(spacing: 5) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(dotColor)
            } else {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
            }
            Text(label)
                .font(OpenRallyFont.monoCaption())
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule(style: .continuous)
                .fill(palette.surface2.opacity(0.92))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(borderColor, lineWidth: 1)
        )
    }

    private var dotColor: Color {
        switch tone {
        case .activeBall:
            return palette.activeBallAccent
        case .warningAmber:
            return .clayAmber
        case .criticalRed:
            return .flameRed
        case .neutral:
            return palette.textSecondary
        }
    }

    private var borderColor: Color {
        switch tone {
        case .activeBall:
            return palette.activeBallAccent.opacity(0.45)
        case .warningAmber:
            return Color.clayAmber.opacity(0.45)
        case .criticalRed:
            return Color.flameRed.opacity(0.55)
        case .neutral:
            return palette.border
        }
    }
}

/// Compact broadcast-style tennis score strip used during capture and match review.
public struct ScoreboardStripView: View {
    public let snapshot: ScoreSnapshot
    public let palette: OpenRallyPalette

    public init(snapshot: ScoreSnapshot, palette: OpenRallyPalette) {
        self.snapshot = snapshot
        self.palette = palette
    }

    public var body: some View {
        HStack(spacing: 12) {
            sideBlock(
                label: "ME",
                sets: snapshot.meSetsWon,
                games: snapshot.currentSetMeGames,
                points: snapshot.mePointDisplay,
                isServing: snapshot.server == .me && snapshot.winner == nil,
                isHighlighted: true
            )

            Rectangle()
                .fill(palette.border)
                .frame(width: 1, height: 34)

            sideBlock(
                label: "OPP",
                sets: snapshot.opponentSetsWon,
                games: snapshot.currentSetOpponentGames,
                points: snapshot.opponentPointDisplay,
                isServing: snapshot.server == .opponent && snapshot.winner == nil,
                isHighlighted: false
            )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .rallyCard(palette, cornerRadius: 14)
    }

    private func sideBlock(
        label: String,
        sets: Int,
        games: Int,
        points: String,
        isServing: Bool,
        isHighlighted: Bool
    ) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Circle()
                    .fill(isServing ? palette.activeBallAccent : Color.clear)
                    .frame(width: 7, height: 7)
                Text(label)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(isHighlighted ? palette.textPrimary : palette.textSecondary)
            }

            Spacer(minLength: 4)

            Text("\(sets)")
                .font(.system(size: 14, weight: .medium, design: .monospaced))
                .foregroundStyle(palette.textSecondary)
                .frame(minWidth: 16)

            Text("\(games)")
                .font(.system(size: 16, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.textPrimary)
                .frame(minWidth: 20)

            Text(points)
                .font(.system(size: 20, weight: .heavy, design: .monospaced))
                .foregroundStyle(isHighlighted ? Color.clayOrange : palette.textPrimary)
                .frame(minWidth: 32, alignment: .trailing)
        }
        .frame(maxWidth: .infinity)
    }
}
