import AVFoundation
import OpenRallyCore
import SwiftUI

/// Lean match review player: AVPlayer with Auto-Skip Dead Time, Prev/Next Rally navigation,
/// live score overlay, toggleable ball-trail & 4-corner CourtROI overlay, simple rally inclusion
/// checkboxes (NO trim handles), side-by-side Ablation Runner, Photos export, and Sidecar ShareLink.
public struct MatchReviewView: View {
    @Bindable public var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

    private let matchID: UUID

    @State private var sidecar: MatchSidecar
    @State private var intervals: [RallyInterval] = []
    @State private var selectedTrackBackend: BallTrackingBackendID = .classicalMotionColor
    @State private var observations: [BallObservation] = []

    @State private var player: AVPlayer?
    @State private var isPlaying: Bool = false
    @State private var currentTimeSeconds: Double = 0.0
    @State private var totalDurationSeconds: Double = 0.0

    @State private var autoSkipDeadTime: Bool = true
    @State private var showScoreOverlay: Bool = true
    @State private var showBallTrailOverlay: Bool = true
    @State private var showCourtROIOverlay: Bool = false

    @State private var isShowingAblationSheet: Bool = false
    @State private var isExporting: Bool = false
    @State private var exportStatusMessage: String?
    @State private var shareSidecarURL: URL?
    @State private var playbackPollingTask: Task<Void, Never>?

    public init(appState: AppState, initialMatch: StoredMatch) {
        self.appState = appState
        self.matchID = initialMatch.sidecar.matchID
        _sidecar = State(initialValue: initialMatch.sidecar)
        _intervals = State(initialValue: initialMatch.latestSlicingRun?.intervals ?? [])
        _selectedTrackBackend = State(initialValue: initialMatch.latestTrackingRun?.backendID ?? .classicalMotionColor)
    }

    private var palette: OpenRallyPalette {
        OpenRallyPalette(colorScheme: colorScheme)
    }

    private var storedMatch: StoredMatch? {
        appState.matches.first(where: { $0.sidecar.matchID == matchID })
    }

    private var includedIntervals: [RallyInterval] {
        intervals.filter(\.isIncluded).sorted { $0.startSeconds < $1.startSeconds }
    }

    private var currentStats: SlicingStats {
        RallyIntervalFuser.computeStats(
            intervals: intervals,
            videoDurationSeconds: max(totalDurationSeconds, sidecar.totalVideoDurationSeconds)
        )
    }

    /// Score snapshot reconciled up to the current playback timestamp.
    private var livePlaybackScore: ScoreSnapshot {
        let startTS = sidecar.createdAt.timeIntervalSince1970
        let elapsedEvents = sidecar.watchEvents.filter { event in
            let offset = (event.watchTimestamp + sidecar.clockOffsetSeconds) - startTS
            return offset <= currentTimeSeconds + 0.2
        }
        var engine = TennisMatchEngine(matchID: sidecar.matchID, config: sidecar.scoringConfig)
        return engine.replay(watchEvents: elapsedEvents)
    }

    /// Ball observations within a 0.65s trailing window behind the playhead for crisp trail rendering.
    private var visibleBallTrail: [BallObservation] {
        observations.filter { obs in
            obs.timestampSeconds >= currentTimeSeconds - 0.65
                && obs.timestampSeconds <= currentTimeSeconds + 0.06
        }
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                videoPlayerCard
                transportAndOverlayBar
                statsSummaryStrip
                exportActionsRow
                ralliesInclusionSection
            }
            .padding(16)
        }
        .background(palette.background)
        .navigationTitle("Match Review")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isShowingAblationSheet = true
                } label: {
                    Label("Ablation", systemImage: "slider.horizontal.below.square.and.square.filled")
                        .font(.system(size: 13, weight: .semibold))
                }
            }
        }
        .sheet(isPresented: $isShowingAblationSheet) {
            AblationRunnerSheet(
                appState: appState,
                matchID: matchID,
                sidecar: $sidecar,
                intervals: $intervals,
                selectedTrackBackend: $selectedTrackBackend,
                onTracksUpdated: {
                    Task { await reloadTracks() }
                }
            )
        }
        .task {
            await setupPlayerAndData()
        }
        .onDisappear {
            playbackPollingTask?.cancel()
            player?.pause()
        }
    }

    // MARK: - Lean Video Player + Overlays

    private var videoPlayerCard: some View {
        ZStack {
            if let player {
                AVPlayerLayerView(player: player)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .background(Color.black)
            } else {
                Rectangle()
                    .fill(Color(token: OpenRallyColors.darkSurface))
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay {
                        VStack(spacing: 8) {
                            Image(systemName: "video.slash")
                                .font(.title2)
                                .foregroundStyle(palette.textSecondary)
                            Text("No video file available")
                                .font(OpenRallyFont.caption())
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
            }

            // Court ROI 4-corner polygon overlay
            if showCourtROIOverlay {
                courtROIOverlayView(roi: sidecar.courtROI ?? .defaultFenceCourt)
                    .allowsHitTesting(false)
            }

            // Ball trail overlay (strictly optic Tennis Ball #C8E64E)
            if showBallTrailOverlay && !visibleBallTrail.isEmpty {
                ballTrailOverlayView(trail: visibleBallTrail)
                    .allowsHitTesting(false)
            }

            // Top-left live score overlay & active rally indicator
            VStack {
                HStack(alignment: .top) {
                    if showScoreOverlay {
                        Text(livePlaybackScore.broadcastOverlayLine)
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color(token: OpenRallyColors.darkBackground).opacity(0.84))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color(token: OpenRallyColors.darkBorderStrong), lineWidth: 1)
                            )
                    }

                    Spacer()

                    if isCurrentlyInIncludedRally {
                        StatusPillView(
                            label: "RALLY",
                            tone: .activeBall,
                            palette: OpenRallyPalette(colorScheme: .dark)
                        )
                    }
                }
                .padding(10)
                Spacer()
            }
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 1)
        )
    }

    private func courtROIOverlayView(roi: CourtROI) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let pts = roi.corners.map { CGPoint(x: $0.x * w, y: $0.y * h) }
            ZStack {
                Path { path in
                    guard let first = pts.first else { return }
                    path.move(to: first)
                    for pt in pts.dropFirst() {
                        path.addLine(to: pt)
                    }
                    path.closeSubpath()
                }
                .stroke(Color.clayOrange, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))

                ForEach(Array(pts.enumerated()), id: \.offset) { _, pt in
                    Circle()
                        .fill(Color.clayAmber)
                        .frame(width: 9, height: 9)
                        .position(pt)
                }
            }
        }
    }

    private func ballTrailOverlayView(trail: [BallObservation]) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            Canvas { context, _ in
                guard !trail.isEmpty else { return }
                let sorted = trail.sorted { $0.timestampSeconds < $1.timestampSeconds }

                if sorted.count >= 2 {
                    var path = Path()
                    for (idx, obs) in sorted.enumerated() {
                        let p = CGPoint(x: obs.normalizedX * w, y: obs.normalizedY * h)
                        if idx == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    }
                    context.stroke(
                        path,
                        with: .color(Color.tennisBall.opacity(0.7)),
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
                    )
                }

                for (idx, obs) in sorted.enumerated() {
                    let frac = Double(idx + 1) / Double(sorted.count)
                    let radius = 2.5 + 4.0 * frac
                    let p = CGPoint(x: obs.normalizedX * w, y: obs.normalizedY * h)
                    let rect = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
                    context.fill(
                        Path(ellipseIn: rect),
                        with: .color(Color.tennisBall.opacity(0.35 + 0.65 * frac))
                    )
                }
            }
        }
    }

    // MARK: - Playback Transport & Overlay Toggles

    private var transportAndOverlayBar: some View {
        VStack(spacing: 12) {
            // Simple scrub slider + time readout
            VStack(spacing: 4) {
                Slider(
                    value: Binding(
                        get: { min(currentTimeSeconds, max(0.01, totalDurationSeconds)) },
                        set: { newTime in
                            seek(to: newTime)
                        }
                    ),
                    in: 0...max(0.1, totalDurationSeconds)
                )
                .tint(.rallyOrange)

                HStack {
                    Text(formatTimestamp(currentTimeSeconds))
                        .font(OpenRallyFont.monoCaption())
                        .foregroundStyle(palette.textSecondary)
                    Spacer()
                    Text(formatTimestamp(totalDurationSeconds))
                        .font(OpenRallyFont.monoCaption())
                        .foregroundStyle(palette.textSecondary)
                }
            }

            // Prev Rally · Play/Pause · Next Rally
            HStack(spacing: 12) {
                Button {
                    jumpToPreviousRally()
                } label: {
                    Label("Prev Rally", systemImage: "backward.end.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(SurfaceSecondaryButtonStyle(palette: palette, isFullWidth: true))
                .disabled(includedIntervals.isEmpty)

                Button {
                    togglePlayback()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 20, weight: .bold))
                        .frame(width: 60, height: 44)
                        .foregroundStyle(.white)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(palette.primaryFlameGradient)
                        )
                }
                .accessibilityLabel(isPlaying ? "Pause" : "Play")

                Button {
                    jumpToNextRally()
                } label: {
                    Label("Next Rally", systemImage: "forward.end.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(SurfaceSecondaryButtonStyle(palette: palette, isFullWidth: true))
                .disabled(includedIntervals.isEmpty)
            }

            // Auto-Skip Dead Time + Overlay Toggles
            Toggle("Auto-Skip Dead Time", isOn: $autoSkipDeadTime)
                .font(.system(size: 14, weight: .semibold))
                .tint(.rallyOrange)

            HStack(spacing: 8) {
                overlayToggleChip(title: "Score", isOn: $showScoreOverlay)
                overlayToggleChip(title: "Ball Trail (\(observations.count))", isOn: $showBallTrailOverlay)
                overlayToggleChip(title: "Court ROI", isOn: $showCourtROIOverlay)
            }
        }
        .padding(14)
        .rallyCard(palette)
    }

    private func overlayToggleChip(title: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isOn.wrappedValue ? palette.textPrimary : palette.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isOn.wrappedValue ? palette.surface2 : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(isOn.wrappedValue ? palette.activeBallAccent.opacity(0.6) : palette.border, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Stats & Export Actions

    private var statsSummaryStrip: some View {
        HStack(spacing: 10) {
            metricTile(
                title: "Active Play",
                value: formatTimestamp(currentStats.activeDurationSeconds)
            )
            metricTile(
                title: "Dead Time Cut",
                value: "\(Int(round(currentStats.deadTimeRemovedRatio * 100)))%"
            )
            metricTile(
                title: "Rallies",
                value: "\(currentStats.includedRallyCount)/\(currentStats.rallyCount)"
            )
        }
    }

    private func metricTile(title: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(OpenRallyFont.monoScore(size: 18))
                .foregroundStyle(palette.textPrimary)
            Text(title)
                .font(OpenRallyFont.caption())
                .foregroundStyle(palette.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .rallyCard(palette, cornerRadius: 12)
    }

    private var exportActionsRow: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    Task { await exportSlicedToPhotos() }
                } label: {
                    if isExporting {
                        ProgressView().tint(.white)
                    } else {
                        Label("Export Sliced to Photos", systemImage: "scissors")
                    }
                }
                .buttonStyle(FlamePrimaryButtonStyle(palette: palette, isFullWidth: true))
                .disabled(isExporting || includedIntervals.isEmpty)
            }

            HStack(spacing: 10) {
                Button {
                    Task { await exportRawToPhotos() }
                } label: {
                    Label("Save Raw to Photos", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(SurfaceSecondaryButtonStyle(palette: palette, isFullWidth: true))
                .disabled(isExporting)

                if let shareSidecarURL {
                    ShareLink(item: shareSidecarURL) {
                        Label("Share Sidecar", systemImage: "square.and.arrow.up")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundStyle(palette.textPrimary)
                            .frame(maxWidth: .infinity)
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
                    }
                }
            }

            if let exportStatusMessage {
                Text(exportStatusMessage)
                    .font(OpenRallyFont.caption())
                    .foregroundStyle(palette.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Simple Rally List (Inclusion Checkboxes ONLY — No Trim Handles)

    private var ralliesInclusionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Detected Rallies")
                    .font(OpenRallyFont.headline())
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Button("Compare Ablations") {
                    isShowingAblationSheet = true
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.clayOrange)
            }

            if intervals.isEmpty {
                Text("No rallies sliced yet. Open Ablation to run Watch, Audio, Motion, or Fused slicing.")
                    .font(OpenRallyFont.caption())
                    .foregroundStyle(palette.textSecondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .rallyCard(palette, cornerRadius: 12)
            } else {
                ForEach(Array(intervals.enumerated()), id: \.element.id) { index, rally in
                    HStack(spacing: 12) {
                        Button {
                            toggleRallyInclusion(rally.id)
                        } label: {
                            Image(systemName: rally.isIncluded ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 22))
                                .foregroundStyle(rally.isIncluded ? palette.activeBallAccent : palette.textMuted)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(rally.isIncluded ? "Exclude rally \(index + 1)" : "Include rally \(index + 1)")

                        Button {
                            seek(to: rally.startSeconds)
                            player?.play()
                            isPlaying = true
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("Rally \(index + 1)")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(rally.isIncluded ? palette.textPrimary : palette.textMuted)
                                    Text("\(formatTimestamp(rally.startSeconds)) – \(formatTimestamp(rally.endSeconds))")
                                        .font(OpenRallyFont.monoCaption())
                                        .foregroundStyle(palette.textSecondary)
                                    Spacer()
                                    Text(String(format: "%.1fs", rally.durationSeconds))
                                        .font(OpenRallyFont.monoCaption())
                                        .foregroundStyle(palette.textSecondary)
                                }

                                HStack(spacing: 6) {
                                    ForEach(rally.contributingSignals, id: \.self) { signal in
                                        Text(signal.displayName)
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(palette.textSecondary)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(palette.surface2))
                                    }
                                    Spacer()
                                    Text("\(Int(round(rally.confidence * 100)))%")
                                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                                        .foregroundStyle(palette.textMuted)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(12)
                    .rallyCard(palette, cornerRadius: 12)
                }
            }
        }
    }

    // MARK: - Playback & Persistence Helpers

    private var isCurrentlyInIncludedRally: Bool {
        includedIntervals.contains { currentTimeSeconds >= $0.startSeconds && currentTimeSeconds <= $0.endSeconds }
    }

    private func setupPlayerAndData() async {
        if let latest = storedMatch {
            sidecar = latest.sidecar
            if intervals.isEmpty {
                intervals = latest.latestSlicingRun?.intervals ?? []
            }
            if let videoURL = latest.preferredPlaybackURL {
                let avPlayer = AVPlayer(url: videoURL)
                self.player = avPlayer
                let asset = AVURLAsset(url: videoURL)
                if let dur = try? await asset.load(.duration), dur.isNumeric {
                    totalDurationSeconds = max(0.1, CMTimeGetSeconds(dur))
                } else {
                    totalDurationSeconds = max(0.1, sidecar.totalVideoDurationSeconds)
                }
                startPlaybackPolling()
            }
        }

        await reloadTracks()
        shareSidecarURL = try? await appState.repository.prepareExportableSidecarFile(matchID: matchID)
    }

    private func reloadTracks() async {
        observations = (try? await appState.repository.loadTracks(matchID: matchID, backend: selectedTrackBackend)) ?? []
    }

    private func startPlaybackPolling() {
        playbackPollingTask?.cancel()
        playbackPollingTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let player else { continue }
                let now = CMTimeGetSeconds(player.currentTime())
                if now.isFinite {
                    currentTimeSeconds = max(0, now)
                }
                let playingNow = player.timeControlStatus == .playing
                isPlaying = playingNow

                if playingNow && autoSkipDeadTime && !includedIntervals.isEmpty {
                    handleAutoSkipDeadTime(at: currentTimeSeconds)
                }
            }
        }
    }

    private func handleAutoSkipDeadTime(at t: Double) {
        // If inside any included rally, let playback proceed normally.
        if includedIntervals.contains(where: { t >= $0.startSeconds - 0.08 && t <= $0.endSeconds }) {
            return
        }
        // Otherwise jump cleanly to the next included rally, or pause at the end.
        if let nextRally = includedIntervals.first(where: { $0.startSeconds > t }) {
            seek(to: nextRally.startSeconds)
        } else if let last = includedIntervals.last, t > last.endSeconds {
            player?.pause()
            isPlaying = false
        }
    }

    private func togglePlayback() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            if autoSkipDeadTime,
               let first = includedIntervals.first,
               let last = includedIntervals.last,
               currentTimeSeconds >= last.endSeconds - 0.1
            {
                seek(to: first.startSeconds)
            }
            player.play()
            isPlaying = true
        }
    }

    private func seek(to seconds: Double) {
        let clamped = max(0, min(seconds, max(0.1, totalDurationSeconds)))
        currentTimeSeconds = clamped
        player?.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    private func jumpToNextRally() {
        guard !includedIntervals.isEmpty else { return }
        if let next = includedIntervals.first(where: { $0.startSeconds > currentTimeSeconds + 0.25 }) {
            seek(to: next.startSeconds)
        } else if let first = includedIntervals.first {
            seek(to: first.startSeconds)
        }
    }

    private func jumpToPreviousRally() {
        guard !includedIntervals.isEmpty else { return }
        if let prev = includedIntervals.last(where: { $0.startSeconds < currentTimeSeconds - 0.5 }) {
            seek(to: prev.startSeconds)
        } else if let first = includedIntervals.first {
            seek(to: first.startSeconds)
        }
    }

    private func toggleRallyInclusion(_ rallyID: UUID) {
        intervals = RallyIntervalFuser.togglingInclusion(of: rallyID, in: intervals)
        sidecar.selectedRallyIDs = intervals.filter(\.isIncluded).map(\.id)
        if !sidecar.slicingRuns.isEmpty {
            let lastIdx = sidecar.slicingRuns.count - 1
            let existing = sidecar.slicingRuns[lastIdx]
            let updatedStats = RallyIntervalFuser.computeStats(
                intervals: intervals,
                videoDurationSeconds: max(totalDurationSeconds, sidecar.totalVideoDurationSeconds)
            )
            let updatedSummary = AblationRunSummary(
                backendID: existing.summary.backendID,
                signalConfig: existing.summary.signalConfig,
                elapsedMilliseconds: existing.summary.elapsedMilliseconds,
                framesProcessed: existing.summary.framesProcessed,
                detectionsCount: intervals.filter(\.isIncluded).count,
                activeDurationSeconds: updatedStats.activeDurationSeconds,
                deadTimeRemovedRatio: updatedStats.deadTimeRemovedRatio
            )
            sidecar.slicingRuns[lastIdx] = SlicingAblationRun(
                id: existing.id,
                createdAt: existing.createdAt,
                config: existing.config,
                intervals: intervals,
                summary: updatedSummary
            )
        }
        let snapshot = sidecar
        Task {
            try? await appState.repository.saveSidecar(snapshot)
            await appState.refreshMatches()
            shareSidecarURL = try? await appState.repository.prepareExportableSidecarFile(matchID: matchID)
        }
    }

    private func exportSlicedToPhotos() async {
        guard let match = storedMatch else { return }
        isExporting = true
        exportStatusMessage = "Exporting sliced highlights to OpenRally Photos album..."
        defer { isExporting = false }

        do {
            _ = try await appState.exportSlicedVideoToPhotos(for: match, intervals: intervals)
            exportStatusMessage = "Saved sliced highlight reel to the OpenRally Photos album."
        } catch {
            exportStatusMessage = error.localizedDescription
        }
    }

    private func exportRawToPhotos() async {
        guard let match = storedMatch else { return }
        isExporting = true
        exportStatusMessage = "Saving raw match video to OpenRally Photos album..."
        defer { isExporting = false }

        do {
            try await appState.exportRawVideoToPhotos(for: match)
            exportStatusMessage = "Saved raw match video to the OpenRally Photos album."
        } catch {
            exportStatusMessage = error.localizedDescription
        }
    }

    private func formatTimestamp(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Side-by-Side Ablation Runner Sheet

private struct AblationRunnerSheet: View {
    @Bindable var appState: AppState
    let matchID: UUID
    @Binding var sidecar: MatchSidecar
    @Binding var intervals: [RallyInterval]
    @Binding var selectedTrackBackend: BallTrackingBackendID
    let onTracksUpdated: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var chosenPreset: SlicingPreset = .fused
    @State private var chosenBackend: BallTrackingBackendID = .classicalMotionColor
    @State private var warnings: [String] = []

    private var palette: OpenRallyPalette {
        OpenRallyPalette(colorScheme: colorScheme)
    }

    private var storedMatch: StoredMatch? {
        appState.matches.first(where: { $0.sidecar.matchID == matchID })
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Controls
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Run Ablation Configuration")
                            .font(OpenRallyFont.headline())
                            .foregroundStyle(palette.textPrimary)

                        Picker("Slicing Preset", selection: $chosenPreset) {
                            ForEach(SlicingPreset.allCases, id: \.self) { preset in
                                Text(preset.rawValue).tag(preset)
                            }
                        }
                        .pickerStyle(.segmented)

                        Picker("Ball Tracker Backend", selection: $chosenBackend) {
                            ForEach(BallTrackingBackendID.allCases, id: \.self) { backend in
                                Text(backend.displayName).tag(backend)
                            }
                        }
                        .pickerStyle(.menu)

                        HStack(spacing: 10) {
                            Button {
                                Task { await runSingle() }
                            } label: {
                                Text("Run Selected")
                            }
                            .buttonStyle(FlamePrimaryButtonStyle(palette: palette, isFullWidth: true))
                            .disabled(appState.isProcessingMatch)

                            Button {
                                Task { await runCompareAll() }
                            } label: {
                                Text("Compare All")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(SurfaceSecondaryButtonStyle(palette: palette, isFullWidth: true))
                            .disabled(appState.isProcessingMatch)
                        }

                        if appState.isProcessingMatch, let progress = appState.processingProgress {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(progress.detail)
                                    .font(OpenRallyFont.caption())
                                    .foregroundStyle(palette.textSecondary)
                                ProgressView(value: progress.fractionCompleted)
                                    .tint(.rallyOrange)
                            }
                        }

                        ForEach(warnings, id: \.self) { warning in
                            Text(warning)
                                .font(OpenRallyFont.caption())
                                .foregroundStyle(Color.clayAmber)
                        }
                    }
                    .padding(14)
                    .rallyCard(palette)

                    // Slicing Ablation Table
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Slicing Runs (Tap to Load in Player)")
                            .font(OpenRallyFont.headline())
                            .foregroundStyle(palette.textPrimary)

                        ForEach(sidecar.slicingRuns.reversed()) { run in
                            Button {
                                intervals = run.intervals
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(run.config.presetName)
                                            .font(OpenRallyFont.monoCaption())
                                            .foregroundStyle(palette.textPrimary)
                                        Text("\(run.intervals.count) rallies · \(String(format: "%.1fs", run.summary.activeDurationSeconds)) active")
                                            .font(OpenRallyFont.caption())
                                            .foregroundStyle(palette.textSecondary)
                                    }
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 3) {
                                        Text("-\(Int(round(run.summary.deadTimeRemovedRatio * 100)))% dead")
                                            .font(OpenRallyFont.monoCaption())
                                            .foregroundStyle(palette.activeBallAccent)
                                        Text(String(format: "%.1f ms", run.summary.elapsedMilliseconds))
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(palette.textMuted)
                                    }
                                }
                                .padding(12)
                                .rallyCard(palette, cornerRadius: 12)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    // Tracking Ablation Table
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Tracking Backends (Tap to Overlay)")
                            .font(OpenRallyFont.headline())
                            .foregroundStyle(palette.textPrimary)

                        ForEach(sidecar.trackingRuns.reversed()) { run in
                            Button {
                                selectedTrackBackend = run.backendID
                                onTracksUpdated()
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(run.backendID.displayName)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(palette.textPrimary)
                                        Text("\(run.summary.detectionsCount) detections / \(run.summary.framesProcessed) frames")
                                            .font(OpenRallyFont.caption())
                                            .foregroundStyle(palette.textSecondary)
                                    }
                                    Spacer()
                                    let msPerFrame = run.summary.framesProcessed > 0
                                        ? run.summary.elapsedMilliseconds / Double(run.summary.framesProcessed)
                                        : 0.0
                                    VStack(alignment: .trailing, spacing: 3) {
                                        Text(String(format: "%.1f ms", run.summary.elapsedMilliseconds))
                                            .font(OpenRallyFont.monoCaption())
                                            .foregroundStyle(Color.clayOrange)
                                        Text(String(format: "%.2f ms/f", msPerFrame))
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(palette.textMuted)
                                    }
                                }
                                .padding(12)
                                .rallyCard(palette, cornerRadius: 12)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(16)
            }
            .background(palette.background)
            .navigationTitle("Ablation Runner")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func runSingle() async {
        guard let match = storedMatch else { return }
        warnings = []
        let (updated, runWarnings) = await appState.runAblationSweep(
            for: match,
            presets: [chosenPreset],
            backends: [chosenBackend]
        )
        warnings = runWarnings
        if let updated {
            sidecar = updated
            if let latest = updated.slicingRuns.last {
                intervals = latest.intervals
            }
            selectedTrackBackend = chosenBackend
            onTracksUpdated()
        }
    }

    private func runCompareAll() async {
        guard let match = storedMatch else { return }
        warnings = []
        let (updated, runWarnings) = await appState.runAblationSweep(
            for: match,
            presets: SlicingPreset.allCases,
            backends: BallTrackingBackendID.allCases
        )
        warnings = runWarnings
        if let updated {
            sidecar = updated
            if let latest = updated.slicingRuns.last {
                intervals = latest.intervals
            }
            selectedTrackBackend = .classicalMotionColor
            onTracksUpdated()
        }
    }
}

// MARK: - Clean AVPlayerLayer UIViewRepresentable

private struct AVPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }

    final class PlayerContainerView: UIView {
        override class var layerClass: AnyClass {
            AVPlayerLayer.self
        }

        var playerLayer: AVPlayerLayer {
            layer as! AVPlayerLayer
        }
    }
}
