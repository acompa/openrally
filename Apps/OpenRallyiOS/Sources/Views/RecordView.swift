import OpenRallyCore
import SwiftUI

/// Capture-first recording screen: live viewfinder, thermal/battery/Watch HUD, live score strip,
/// sun-safe OLED dimmed scrim, and zero-ML 60-second segmented recording controls.
public struct RecordView: View {
    @Bindable public var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var isSunSafeDimmed: Bool = false

    public init(appState: AppState) {
        self.appState = appState
    }

    private var palette: OpenRallyPalette {
        OpenRallyPalette(colorScheme: colorScheme)
    }

    public var body: some View {
        ZStack {
            mainCaptureContent

            if isSunSafeDimmed {
                sunSafeDimmedOverlay
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isSunSafeDimmed)
        .task {
            await appState.recorder.preparePreview(settings: appState.captureSettings)
        }
        .onDisappear {
            if !appState.recorder.state.isRecording {
                appState.recorder.stopPreview()
            }
        }
    }

    private var mainCaptureContent: some View {
        ZStack {
            CameraPreviewView(recorder: appState.recorder, palette: palette)
                .ignoresSafeArea(edges: .top)

            // Subtle top/bottom gradient scrims for crisp legibility over sunlit court video.
            VStack {
                LinearGradient(
                    colors: [Color(token: OpenRallyColors.darkBackground).opacity(0.82), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 140)
                Spacer()
                LinearGradient(
                    colors: [.clear, Color(token: OpenRallyColors.darkBackground).opacity(0.92)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 280)
            }
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)

            VStack(spacing: 12) {
                topStatusBar

                if let banner = appState.statusBannerMessage {
                    Text(banner)
                        .font(OpenRallyFont.caption())
                        .foregroundStyle(Color(token: OpenRallyColors.darkTextPrimary))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color(token: OpenRallyColors.darkSurfaceElevated).opacity(0.92)))
                        .overlay(Capsule().strokeBorder(Color.tennisBall.opacity(0.45), lineWidth: 1))
                }

                if let err = appState.lastErrorMessage {
                    Text(err)
                        .font(OpenRallyFont.caption())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.flameRed.opacity(0.88)))
                }

                Spacer()

                // Live score strip + optional watchless quick-tap controls
                liveScorePanel

                // Capture controls + sun-safe scrim toggle + simulator demo shortcut
                bottomControlDeck
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .background(palette.background)
    }

    // MARK: - Top Telemetry HUD

    private var topStatusBar: some View {
        HStack(spacing: 8) {
            OpenRallyLogoMark(size: 32, style: .whiteOnDeepIconBadge)

            StatusPillView(
                icon: "applewatch",
                label: appState.watchManager.connectionStatus.label,
                tone: appState.watchManager.connectionStatus.isConnected ? .activeBall : .neutral,
                palette: darkHUDPalette
            )

            Spacer(minLength: 4)

            StatusPillView(
                icon: "thermometer.medium",
                label: thermalLabel(appState.recorder.thermalState),
                tone: thermalTone(appState.recorder.thermalState),
                palette: darkHUDPalette
            )

            StatusPillView(
                icon: "battery.75percent",
                label: "\(Int(round(appState.batteryLevel * 100)))%",
                tone: appState.batteryLevel < 0.2 ? .warningAmber : .neutral,
                palette: darkHUDPalette
            )
        }
    }

    // MARK: - Score Strip

    private var liveScorePanel: some View {
        VStack(spacing: 8) {
            ScoreboardStripView(
                snapshot: appState.watchManager.scoreSnapshot,
                palette: darkHUDPalette
            )

            HStack(spacing: 10) {
                Button {
                    appState.watchManager.scoreLocalPoint(for: .me)
                } label: {
                    Label("+ ME", systemImage: "plus.circle.fill")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(FlamePrimaryButtonStyle(palette: darkHUDPalette, isFullWidth: true))

                Button {
                    appState.watchManager.scoreLocalPoint(for: .opponent)
                } label: {
                    Label("+ OPP", systemImage: "plus.circle")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(SurfaceSecondaryButtonStyle(palette: darkHUDPalette, isFullWidth: true))

                Button {
                    appState.watchManager.undoLocalPoint()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 14, weight: .semibold))
                }
                .buttonStyle(SurfaceSecondaryButtonStyle(palette: darkHUDPalette))
                .disabled(!appState.watchManager.scoreSnapshot.canUndo)
                .opacity(appState.watchManager.scoreSnapshot.canUndo ? 1.0 : 0.45)
                .accessibilityLabel("Undo last point")
            }
        }
    }

    // MARK: - Recording Deck

    private var bottomControlDeck: some View {
        VStack(spacing: 12) {
            // Elapsed timer & 60s segment reliability bar
            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(appState.recorder.state.isRecording ? Color.flameRed : Color.tennisBall)
                        .frame(width: 8, height: 8)
                    Text(appState.recorder.state.isRecording ? "REC \(formatClock(appState.recorder.elapsedSeconds))" : "READY · \(appState.captureSettings.resolution.rawValue)\(appState.captureSettings.fps)")
                        .font(OpenRallyFont.monoCaption())
                        .foregroundStyle(Color(token: OpenRallyColors.darkTextPrimary))
                }

                Spacer()

                Text(appState.recorder.state.isRecording
                     ? "Seg #\(appState.recorder.currentSegmentIndex + 1) · \(appState.recorder.finalizedSegments.count) saved"
                     : "\(Int(appState.captureSettings.segmentDurationSeconds))s crash-safe chunks")
                    .font(OpenRallyFont.monoCaption())
                    .foregroundStyle(Color(token: OpenRallyColors.darkTextSecondary))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(token: OpenRallyColors.darkSurface).opacity(0.92))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color(token: OpenRallyColors.darkBorder), lineWidth: 1)
            )

            HStack(spacing: 14) {
                // Sun-safe OLED dimmed screen toggle
                Button {
                    isSunSafeDimmed = true
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "sun.min.fill")
                            .font(.system(size: 18))
                        Text("Sun-Safe")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Color(token: OpenRallyColors.darkTextPrimary))
                    .frame(width: 72, height: 56)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(token: OpenRallyColors.darkSurfaceElevated))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color(token: OpenRallyColors.darkBorderStrong), lineWidth: 1)
                    )
                }

                // Primary Start / Stop Capture Button
                Button {
                    Task {
                        if appState.recorder.state.isRecording {
                            await appState.stopMatchRecording()
                        } else {
                            await appState.startMatchRecording()
                        }
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: appState.recorder.state.isRecording ? "stop.fill" : "record.circle.fill")
                            .font(.system(size: 20, weight: .bold))
                        Text(appState.recorder.state.isRecording ? "Stop & Slice Match" : "Start Match")
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 56)
                    .foregroundStyle(.white)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(
                                appState.recorder.state.isRecording
                                    ? LinearGradient(colors: [.flameRed, .deepFlameRed], startPoint: .leading, endPoint: .trailing)
                                    : palette.primaryFlameGradient
                            )
                    )
                }
                .disabled(appState.recorder.state == .starting || appState.recorder.state == .stopping)

                // One-tap Demo Match button for Simulator / instant testing
                Button {
                    Task {
                        await appState.generateDemoMatch()
                    }
                } label: {
                    VStack(spacing: 4) {
                        if appState.isGeneratingDemo {
                            ProgressView()
                                .tint(.tennisBall)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.system(size: 18))
                                .foregroundStyle(Color.tennisBall)
                        }
                        Text("Demo")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color(token: OpenRallyColors.darkTextPrimary))
                    }
                    .frame(width: 64, height: 56)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(token: OpenRallyColors.darkSurfaceElevated))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.tennisBall.opacity(0.4), lineWidth: 1)
                    )
                }
                .disabled(appState.isGeneratingDemo || appState.recorder.state.isRecording)
            }
        }
    }

    // MARK: - Sun-Safe Dimmed OLED Overlay

    private var sunSafeDimmedOverlay: some View {
        ZStack {
            Color(token: OpenRallyColors.darkBackground)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                Spacer()

                HStack(spacing: 8) {
                    Circle()
                        .fill(appState.recorder.state.isRecording ? Color.flameRed.opacity(0.7) : Color.tennisBall.opacity(0.6))
                        .frame(width: 10, height: 10)
                    Text(appState.recorder.state.isRecording ? "RECORDING · SUN-SAFE OLED" : "STANDBY · SUN-SAFE OLED")
                        .font(OpenRallyFont.monoCaption())
                        .foregroundStyle(Color(token: OpenRallyColors.darkTextMuted))
                }

                Text(formatClock(appState.recorder.elapsedSeconds))
                    .font(.system(size: 42, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(token: OpenRallyColors.darkTextSecondary).opacity(0.7))

                Text(appState.watchManager.scoreSnapshot.compactWatchLine)
                    .font(OpenRallyFont.monoScore(size: 20))
                    .foregroundStyle(Color(token: OpenRallyColors.darkTextMuted))

                Text("Segments finalized: \(appState.recorder.finalizedSegments.count) · Thermal: \(thermalLabel(appState.recorder.thermalState))")
                    .font(OpenRallyFont.caption())
                    .foregroundStyle(Color(token: OpenRallyColors.darkTextMuted))

                Spacer()

                Button {
                    isSunSafeDimmed = false
                } label: {
                    Label("Exit Sun-Safe Screen", systemImage: "sun.max")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(token: OpenRallyColors.darkTextSecondary))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .background(
                            Capsule()
                                .strokeBorder(Color(token: OpenRallyColors.darkBorder), lineWidth: 1)
                        )
                }
                .padding(.bottom, 32)
            }
        }
    }

    // MARK: - Helpers

    private var darkHUDPalette: OpenRallyPalette {
        OpenRallyPalette(colorScheme: .dark)
    }

    private func thermalLabel(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "Cool"
        case .fair: return "Warm"
        case .serious: return "Hot"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }

    private func thermalTone(_ state: ProcessInfo.ThermalState) -> StatusPillView.Tone {
        switch state {
        case .nominal: return .activeBall
        case .fair: return .neutral
        case .serious: return .warningAmber
        case .critical: return .criticalRed
        @unknown default: return .neutral
        }
    }

    private func formatClock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}
