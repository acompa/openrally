import OpenRallyCore
import SwiftUI

/// Match library screen displaying crash-recovery alerts, recorded/demo matches with slicing & tracking stats,
/// one-tap demo match generation, and navigation into the lean review player.
public struct MatchesListView: View {
    @Bindable public var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var activeRecoveryAlert: CrashRecoveryCandidate?

    public init(appState: AppState) {
        self.appState = appState
    }

    private var palette: OpenRallyPalette {
        OpenRallyPalette(colorScheme: colorScheme)
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if !appState.recoveryCandidates.isEmpty {
                        crashRecoveryBanner
                    }

                    if appState.isGeneratingDemo || appState.isProcessingMatch {
                        processingBanner
                    }

                    if appState.matches.isEmpty {
                        emptyLibraryView
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(appState.matches) { match in
                                NavigationLink(value: match.id) {
                                    MatchRowCard(match: match, palette: palette)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        Task {
                                            await appState.deleteMatch(matchID: match.sidecar.matchID)
                                        }
                                    } label: {
                                        Label("Delete Match", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(palette.background)
            .navigationTitle("Matches")
            .navigationDestination(for: UUID.self) { matchID in
                if let match = appState.matches.first(where: { $0.sidecar.matchID == matchID }) {
                    MatchReviewView(appState: appState, initialMatch: match)
                } else {
                    Text("Match not found.")
                        .foregroundStyle(palette.textSecondary)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    OpenRallyWordmark(size: 17, palette: palette)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task {
                            await appState.generateDemoMatch()
                        }
                    } label: {
                        Label("Demo Match", systemImage: "sparkles")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .disabled(appState.isGeneratingDemo || appState.isProcessingMatch)
                }
            }
            .refreshable {
                await appState.performStartupCheck()
            }
            .alert(
                "Recover Interrupted Recording?",
                isPresented: Binding(
                    get: { activeRecoveryAlert != nil },
                    set: { if !$0 { activeRecoveryAlert = nil } }
                ),
                presenting: activeRecoveryAlert
            ) { candidate in
                Button("Recover Segments") {
                    Task {
                        await appState.recoverMatch(candidate)
                    }
                }
                Button("Discard", role: .destructive) {
                    Task {
                        await appState.deleteMatch(matchID: candidate.matchID)
                    }
                }
                Button("Later", role: .cancel) {}
            } message: { candidate in
                Text("Found \(candidate.finalizedSegmentCount) finalized chunk(s) and \(candidate.unfinalizedSegmentFiles.count) unfinalized tail file(s). OpenRally can stitch all intact segments cleanly.")
            }
        }
    }

    // MARK: - Subviews

    private var crashRecoveryBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.clayAmber)
                Text("Crash Recovery Available")
                    .font(OpenRallyFont.headline())
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                StatusPillView(
                    label: "\(appState.recoveryCandidates.count) SESSION",
                    tone: .warningAmber,
                    palette: palette
                )
            }

            Text("One or more recordings stopped before finalization. Intact 60-second chunks can be recovered.")
                .font(OpenRallyFont.caption())
                .foregroundStyle(palette.textSecondary)

            if let first = appState.recoveryCandidates.first {
                Button("Review & Recover Match") {
                    activeRecoveryAlert = first
                }
                .buttonStyle(FlamePrimaryButtonStyle(palette: palette))
            }
        }
        .padding(14)
        .rallyCard(palette)
    }

    private var processingBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ProgressView()
                    .tint(.rallyOrange)
                Text(appState.processingProgress?.stage.rawValue ?? "Generating Demo Match...")
                    .font(OpenRallyFont.headline())
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                if let frac = appState.processingProgress?.fractionCompleted {
                    Text("\(Int(frac * 100))%")
                        .font(OpenRallyFont.monoCaption())
                        .foregroundStyle(palette.textSecondary)
                }
            }
            if let detail = appState.processingProgress?.detail {
                Text(detail)
                    .font(OpenRallyFont.caption())
                    .foregroundStyle(palette.textSecondary)
            }
            if let frac = appState.processingProgress?.fractionCompleted {
                ProgressView(value: frac)
                    .tint(.rallyOrange)
            }
        }
        .padding(14)
        .rallyCard(palette)
    }

    private var emptyLibraryView: some View {
        VStack(spacing: 16) {
            OpenRallyLogoMark(size: 72, style: .whiteOnDeepIconBadge)
                .padding(.top, 24)

            Text("No Matches Yet")
                .font(OpenRallyFont.title())
                .foregroundStyle(palette.textPrimary)

            Text("Record a match on court or generate a synthetic tennis match clip to try dead-time slicing, ball-tracking ablation, and Apple Photos export right away.")
                .font(OpenRallyFont.body())
                .foregroundStyle(palette.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)

            Button {
                Task {
                    await appState.generateDemoMatch()
                }
            } label: {
                Label("Generate Demo Match", systemImage: "sparkles")
            }
            .buttonStyle(FlamePrimaryButtonStyle(palette: palette))
            .disabled(appState.isGeneratingDemo)
            .padding(.top, 4)
        }
        .padding(20)
        .rallyCard(palette)
    }
}

// MARK: - Match Card

private struct MatchRowCard: View {
    let match: StoredMatch
    let palette: OpenRallyPalette

    private var replayedScore: ScoreSnapshot {
        var engine = TennisMatchEngine(matchID: match.sidecar.matchID, config: match.sidecar.scoringConfig)
        return engine.replay(watchEvents: match.sidecar.watchEvents)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(match.sidecar.createdAt.formatted(date: .abbreviated, time: .shortened))
                        .font(OpenRallyFont.headline())
                        .foregroundStyle(palette.textPrimary)
                    Text("\(formatDuration(match.sidecar.totalVideoDurationSeconds)) · \(match.sidecar.captureConfig.width)x\(match.sidecar.captureConfig.height) @ \(Int(match.sidecar.captureConfig.fps))fps")
                        .font(OpenRallyFont.caption())
                        .foregroundStyle(palette.textSecondary)
                }

                Spacer()

                if let latestSlicing = match.latestSlicingRun {
                    let pct = Int(round(latestSlicing.summary.deadTimeRemovedRatio * 100))
                    StatusPillView(
                        label: "-\(pct)% DEAD TIME",
                        tone: .activeBall,
                        palette: palette
                    )
                } else {
                    StatusPillView(label: "RAW", tone: .neutral, palette: palette)
                }
            }

            HStack(spacing: 10) {
                Label(replayedScore.compactWatchLine, systemImage: "trophy")
                    .font(OpenRallyFont.monoCaption())
                    .foregroundStyle(palette.textPrimary)

                Spacer()

                if let slicing = match.latestSlicingRun {
                    Text("\(slicing.intervals.filter(\.isIncluded).count) rallies")
                        .font(OpenRallyFont.monoCaption())
                        .foregroundStyle(palette.textSecondary)
                }

                if let tracking = match.latestTrackingRun {
                    Text("· \(tracking.backendID.rawValue)")
                        .font(OpenRallyFont.monoCaption())
                        .foregroundStyle(Color.clayOrange)
                }
            }
        }
        .padding(14)
        .rallyCard(palette)
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(round(seconds)))
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }
}
