import OpenRallyCore
import SwiftUI

/// Clean settings screen for Appearance, Tennis Rules, Capture Reliability, Slicing/Tracking Defaults,
/// and WASB CoreML model installation status.
public struct SettingsView: View {
    @Bindable public var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

    public init(appState: AppState) {
        self.appState = appState
    }

    private var palette: OpenRallyPalette {
        OpenRallyPalette(colorScheme: colorScheme)
    }

    private var installedWASBURL: URL? {
        appState.repository.installedWASBModelURL()
    }

    public var body: some View {
        NavigationStack {
            List {
                appearanceSection
                scoringSection
                captureSection
                processingDefaultsSection
                wasbModelSection
                aboutSection
            }
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
        }
    }

    // MARK: - Appearance

    private var appearanceSection: some View {
        Section {
            Picker("Theme", selection: $appState.themePreference) {
                ForEach(AppThemePreference.allCases) { pref in
                    Text(pref.displayName).tag(pref)
                }
            }
            .pickerStyle(.segmented)
            .listRowBackground(palette.surface)

            HStack(spacing: 12) {
                OpenRallyWordmark(size: 18, palette: palette)
                Spacer()
                StatusPillView(
                    label: palette.isDark ? "Warm Dark" : "Warm Light",
                    tone: .activeBall,
                    palette: palette
                )
            }
            .listRowBackground(palette.surface)
        } header: {
            Text("Appearance")
        }
    }

    // MARK: - Tennis Scoring Config

    private var scoringSection: some View {
        Section {
            Picker("Format", selection: setsToWinBinding) {
                Text("1 Set").tag(1)
                Text("Best of 3").tag(2)
                Text("Best of 5").tag(3)
            }
            .listRowBackground(palette.surface)

            Toggle("Advantage Scoring (Deuce / Ad)", isOn: advantageBinding)
                .tint(.rallyOrange)
                .listRowBackground(palette.surface)

            Picker("Standard Set Tiebreak", selection: standardTiebreakBinding) {
                Text("7-Point").tag(TiebreakFormat.sevenPoint)
                Text("10-Point").tag(TiebreakFormat.tenPoint)
            }
            .listRowBackground(palette.surface)

            Toggle("Final Set as Match Tiebreak", isOn: finalSetMatchTiebreakBinding)
                .tint(.rallyOrange)
                .listRowBackground(palette.surface)

            Picker("Final Set Tiebreak", selection: finalTiebreakBinding) {
                Text("7-Point").tag(TiebreakFormat.sevenPoint)
                Text("10-Point Super").tag(TiebreakFormat.tenPoint)
            }
            .listRowBackground(palette.surface)

            Picker("Initial Server", selection: initialServerBinding) {
                Text("Me").tag(PlayerSide.me)
                Text("Opponent").tag(PlayerSide.opponent)
            }
            .pickerStyle(.segmented)
            .listRowBackground(palette.surface)
        } header: {
            Text("Tennis Scoring Rules")
        } footer: {
            Text("Shared directly with the Apple Watch companion scorer via OpenRallyCore.")
        }
    }

    // MARK: - Capture Configuration

    private var captureSection: some View {
        Section {
            Picker("Resolution", selection: $appState.captureSettings.resolution) {
                ForEach(CaptureResolutionPreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }
            .listRowBackground(palette.surface)

            Picker("Frame Rate", selection: $appState.captureSettings.fps) {
                Text("30 fps").tag(30)
                Text("60 fps (Recommended)").tag(60)
            }
            .listRowBackground(palette.surface)

            Toggle("10-bit HDR HEVC", isOn: $appState.captureSettings.enable10BitHDR)
                .tint(.rallyOrange)
                .listRowBackground(palette.surface)

            Picker("Crash-Safe Segment Length", selection: $appState.captureSettings.segmentDurationSeconds) {
                Text("30 seconds").tag(30.0)
                Text("60 seconds (Default)").tag(60.0)
                Text("120 seconds").tag(120.0)
            }
            .listRowBackground(palette.surface)

            Toggle("Auto-Save Raw Match to OpenRally Album", isOn: $appState.captureSettings.autoSaveRawToPhotos)
                .tint(.rallyOrange)
                .listRowBackground(palette.surface)
        } header: {
            Text("Capture & Storage Reliability")
        } footer: {
            Text("Zero ML runs during recording. Finalized .mov chunks are written every segment so crashes or heat never lose completed play.")
        }
    }

    // MARK: - Default Slicing & Tracking

    private var processingDefaultsSection: some View {
        Section {
            Picker("Default Slicing Preset", selection: $appState.defaultSlicingPreset) {
                ForEach(SlicingPreset.allCases, id: \.self) { preset in
                    Text(preset.rawValue).tag(preset)
                }
            }
            .listRowBackground(palette.surface)

            Picker("Default Ball Tracker", selection: $appState.defaultTrackerBackend) {
                ForEach(BallTrackingBackendID.allCases, id: \.self) { backend in
                    Text(backend.displayName).tag(backend)
                }
            }
            .listRowBackground(palette.surface)
        } header: {
            Text("Post-Match Slicing & Tracking Defaults")
        }
    }

    // MARK: - WASB CoreML Status

    private var wasbModelSection: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("BallTracker.mlpackage")
                        .font(OpenRallyFont.headline())
                        .foregroundStyle(palette.textPrimary)
                    Text(installedWASBURL != nil ? "Installed (ANE Ready)" : "Not Installed Yet")
                        .font(OpenRallyFont.caption())
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
                StatusPillView(
                    label: installedWASBURL != nil ? "READY" : "MISSING",
                    tone: installedWASBURL != nil ? .activeBall : .warningAmber,
                    palette: palette
                )
            }
            .listRowBackground(palette.surface)

            VStack(alignment: .leading, spacing: 6) {
                Text("Install Instructions (MIT WASB-SBDT)")
                    .font(OpenRallyFont.caption())
                    .foregroundStyle(palette.textPrimary)
                Text("1. Run `uv run python ml/convert_wasb.py --checkpoint <path> --wasb-repo <path> --output BallTracker.mlpackage`")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(palette.textSecondary)
                Text("2. Copy `BallTracker.mlpackage` into `Documents/Models/` (or bundle it in Xcode) to enable `wasb-coreml` ablation.")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.textSecondary)
            }
            .padding(.vertical, 4)
            .listRowBackground(palette.surface)
        } header: {
            Text("CoreML Neural Tracker (WASB-SBDT)")
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        Section {
            HStack {
                Text("License")
                Spacer()
                Text("MIT Open Source")
                    .foregroundStyle(palette.textSecondary)
            }
            .listRowBackground(palette.surface)

            HStack {
                Text("Sidecar Schema")
                Spacer()
                Text("v\(MatchSidecar.currentSchemaVersion)")
                    .font(OpenRallyFont.monoCaption())
                    .foregroundStyle(palette.textSecondary)
            }
            .listRowBackground(palette.surface)
        } header: {
            Text("About OpenRally")
        }
    }

    // MARK: - Scoring Config Bindings

    private var setsToWinBinding: Binding<Int> {
        Binding(
            get: { appState.scoringConfig.setsToWin },
            set: { newValue in
                let c = appState.scoringConfig
                appState.scoringConfig = TennisScoringConfig(
                    setsToWin: newValue,
                    useAdvantageScoring: c.useAdvantageScoring,
                    standardSetTiebreak: c.standardSetTiebreak,
                    finalSetTiebreak: c.finalSetTiebreak,
                    finalSetIsMatchTiebreak: c.finalSetIsMatchTiebreak,
                    initialServer: c.initialServer
                )
            }
        )
    }

    private var advantageBinding: Binding<Bool> {
        Binding(
            get: { appState.scoringConfig.useAdvantageScoring },
            set: { newValue in
                let c = appState.scoringConfig
                appState.scoringConfig = TennisScoringConfig(
                    setsToWin: c.setsToWin,
                    useAdvantageScoring: newValue,
                    standardSetTiebreak: c.standardSetTiebreak,
                    finalSetTiebreak: c.finalSetTiebreak,
                    finalSetIsMatchTiebreak: c.finalSetIsMatchTiebreak,
                    initialServer: c.initialServer
                )
            }
        )
    }

    private var standardTiebreakBinding: Binding<TiebreakFormat> {
        Binding(
            get: { appState.scoringConfig.standardSetTiebreak },
            set: { newValue in
                let c = appState.scoringConfig
                appState.scoringConfig = TennisScoringConfig(
                    setsToWin: c.setsToWin,
                    useAdvantageScoring: c.useAdvantageScoring,
                    standardSetTiebreak: newValue,
                    finalSetTiebreak: c.finalSetTiebreak,
                    finalSetIsMatchTiebreak: c.finalSetIsMatchTiebreak,
                    initialServer: c.initialServer
                )
            }
        )
    }

    private var finalTiebreakBinding: Binding<TiebreakFormat> {
        Binding(
            get: { appState.scoringConfig.finalSetTiebreak },
            set: { newValue in
                let c = appState.scoringConfig
                appState.scoringConfig = TennisScoringConfig(
                    setsToWin: c.setsToWin,
                    useAdvantageScoring: c.useAdvantageScoring,
                    standardSetTiebreak: c.standardSetTiebreak,
                    finalSetTiebreak: newValue,
                    finalSetIsMatchTiebreak: c.finalSetIsMatchTiebreak,
                    initialServer: c.initialServer
                )
            }
        )
    }

    private var finalSetMatchTiebreakBinding: Binding<Bool> {
        Binding(
            get: { appState.scoringConfig.finalSetIsMatchTiebreak },
            set: { newValue in
                let c = appState.scoringConfig
                appState.scoringConfig = TennisScoringConfig(
                    setsToWin: c.setsToWin,
                    useAdvantageScoring: c.useAdvantageScoring,
                    standardSetTiebreak: c.standardSetTiebreak,
                    finalSetTiebreak: c.finalSetTiebreak,
                    finalSetIsMatchTiebreak: newValue,
                    initialServer: c.initialServer
                )
            }
        )
    }

    private var initialServerBinding: Binding<PlayerSide> {
        Binding(
            get: { appState.scoringConfig.initialServer },
            set: { newValue in
                let c = appState.scoringConfig
                appState.scoringConfig = TennisScoringConfig(
                    setsToWin: c.setsToWin,
                    useAdvantageScoring: c.useAdvantageScoring,
                    standardSetTiebreak: c.standardSetTiebreak,
                    finalSetTiebreak: c.finalSetTiebreak,
                    finalSetIsMatchTiebreak: c.finalSetIsMatchTiebreak,
                    initialServer: newValue
                )
            }
        )
    }
}
