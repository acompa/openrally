import OpenRallyCore
import SwiftUI

struct ScoringView: View {
    let session: WatchSessionManager

    var body: some View {
        ZStack {
            WatchTheme.background
                .ignoresSafeArea()

            if let winner = session.snapshot.winner {
                matchCompleteContent(winner: winner)
            } else {
                activeMatchContent
            }
        }
    }

    // MARK: - Active Match HUD

    private var activeMatchContent: some View {
        VStack(spacing: 6) {
            topStatusBar

            Spacer(minLength: 2)

            centerScoreboard

            Spacer(minLength: 2)

            pointButtonsRow

            undoButton
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private var topStatusBar: some View {
        HStack(spacing: 5) {
            OpenRallyWatchMark(size: 15)

            Text(formattedSetSummary)
                .font(WatchTheme.compactMonoFont(size: 12, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(WatchTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            Spacer(minLength: 4)

            syncIndicatorBadge
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(WatchTheme.surface)
                .overlay(
                    Capsule()
                        .stroke(WatchTheme.border, lineWidth: 1)
                )
        )
    }

    private var syncIndicatorBadge: some View {
        HStack(spacing: 3) {
            Circle()
                .fill(syncDotColor)
                .frame(width: 7, height: 7)

            if session.pendingEventCount > 0 {
                Text("\(session.pendingEventCount)")
                    .font(WatchTheme.compactMonoFont(size: 10, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(WatchTheme.clayAmber)
            }
        }
        .accessibilityLabel(syncAccessibilityLabel)
    }

    private var centerScoreboard: some View {
        VStack(spacing: 2) {
            if let badge = pointStateBadge {
                Text(badge)
                    .font(WatchTheme.compactMonoFont(size: 9, weight: .bold))
                    .foregroundStyle(WatchTheme.paletteAGold)
                    .tracking(0.8)
            }

            HStack(alignment: .center, spacing: 6) {
                scoreColumn(
                    value: session.snapshot.mePointDisplay,
                    isServing: session.snapshot.server == .me,
                    isMe: true
                )

                Text("—")
                    .font(WatchTheme.compactMonoFont(size: 16, weight: .medium))
                    .foregroundStyle(WatchTheme.textMuted)

                scoreColumn(
                    value: session.snapshot.opponentPointDisplay,
                    isServing: session.snapshot.server == .opponent,
                    isMe: false
                )
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 4)
    }

    private func scoreColumn(value: String, isServing: Bool, isMe: Bool) -> some View {
        HStack(spacing: 4) {
            if isMe {
                serverDot(active: isServing)
            }

            Text(value)
                .font(WatchTheme.scoreFont())
                .monospacedDigit()
                .foregroundStyle(WatchTheme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)

            if !isMe {
                serverDot(active: isServing)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func serverDot(active: Bool) -> some View {
        Circle()
            .fill(active ? WatchTheme.tennisBall : Color.clear)
            .frame(width: 7, height: 7)
            .accessibilityLabel(active ? "Serving" : "")
    }

    private var pointButtonsRow: some View {
        HStack(spacing: 8) {
            Button {
                session.scorePoint(for: .me)
            } label: {
                Text(PlayerSide.me.shortLabel)
                    .tracking(0.5)
            }
            .buttonStyle(PrimaryScoreButtonStyle(minHeight: 50, cornerRadius: 14))
            .accessibilityLabel("Point for Me")

            Button {
                session.scorePoint(for: .opponent)
            } label: {
                Text(PlayerSide.opponent.shortLabel)
                    .tracking(0.5)
            }
            .buttonStyle(OpponentScoreButtonStyle(minHeight: 50, cornerRadius: 14))
            .accessibilityLabel("Point for Opponent")
        }
    }

    private var undoButton: some View {
        Button {
            session.undoLastPoint()
        } label: {
            Label("Undo", systemImage: "arrow.uturn.backward")
        }
        .buttonStyle(CompactActionButtonStyle())
        .disabled(!session.snapshot.canUndo)
        .accessibilityLabel("Undo last point")
    }

    // MARK: - Match Complete View

    private func matchCompleteContent(winner: PlayerSide) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                OpenRallyWatchMark(size: 20, showBadgeBackground: true)
                Text("FINAL")
                    .font(WatchTheme.compactMonoFont(size: 11, weight: .bold))
                    .foregroundStyle(WatchTheme.textSecondary)
                    .tracking(1.0)
                Spacer(minLength: 0)
                syncIndicatorBadge
            }

            Spacer(minLength: 2)

            VStack(spacing: 4) {
                Text(winner == .me ? "ME WINS" : "OPP WINS")
                    .font(.system(size: 22, weight: .heavy, design: .rounded))
                    .foregroundStyle(
                        winner == .me
                            ? AnyShapeStyle(WatchTheme.flameGradient)
                            : AnyShapeStyle(WatchTheme.textPrimary)
                    )

                Text(session.snapshot.setHistoryString)
                    .font(WatchTheme.compactMonoFont(size: 15, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(WatchTheme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }

            Spacer(minLength: 2)

            Button {
                session.startNewMatch(config: session.scoringConfig)
            } label: {
                Text("New Match")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
            }
            .buttonStyle(PrimaryScoreButtonStyle(minHeight: 40, cornerRadius: 12))

            undoButton
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    // MARK: - Formatting Helpers

    private var formattedSetSummary: String {
        let snap = session.snapshot
        var parts = snap.completedSets.map(\.formatted)
        if snap.winner == nil {
            if snap.isMatchTiebreak {
                parts.append("MTB")
            } else {
                parts.append("\(snap.currentSetMeGames)-\(snap.currentSetOpponentGames)")
            }
        }
        return parts.joined(separator: " · ")
    }

    private var pointStateBadge: String? {
        let snap = session.snapshot
        if snap.isMatchTiebreak {
            return "MATCH TB"
        }
        if snap.isInTiebreak {
            return "TIEBREAK"
        }
        if snap.isSuddenDeathPoint {
            return "DECIDING PT"
        }
        if snap.isDeuce {
            return "DEUCE"
        }
        return nil
    }

    private var syncDotColor: Color {
        if session.pendingEventCount > 0 || session.simulateOfflineMode {
            return WatchTheme.clayAmber
        }
        if session.isEffectivelyReachable {
            return WatchTheme.tennisBall
        }
        return WatchTheme.textMuted
    }

    private var syncAccessibilityLabel: String {
        if session.pendingEventCount > 0 {
            return "\(session.pendingEventCount) events queued offline"
        }
        if session.simulateOfflineMode {
            return "Simulated offline mode"
        }
        return session.isEffectivelyReachable ? "Live synced with iPhone" : "Offline standby"
    }
}
