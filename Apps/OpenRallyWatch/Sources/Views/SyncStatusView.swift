import SwiftUI

struct SyncStatusView: View {
    @Bindable var session: WatchSessionManager

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                headerRow

                statusCard

                Button {
                    session.pingAndSyncNow()
                } label: {
                    Label("Ping & Sync Now", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                }
                .buttonStyle(PrimaryScoreButtonStyle(minHeight: 38, cornerRadius: 12))

                offlineDemoCard
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .background(WatchTheme.background.ignoresSafeArea())
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            OpenRallyWatchMark(size: 16)
            Text("SYNC")
                .font(WatchTheme.compactMonoFont(size: 11, weight: .bold))
                .foregroundStyle(WatchTheme.textSecondary)
                .tracking(1.0)
            Spacer(minLength: 0)
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(connectionDotColor)
                    .frame(width: 8, height: 8)

                Text(connectionLabel)
                    .font(WatchTheme.labelFont(size: 13, weight: .bold))
                    .foregroundStyle(WatchTheme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            Divider()
                .overlay(WatchTheme.border)

            metricRow(
                label: "Queued",
                value: "\(session.pendingEventCount)",
                valueColor: session.pendingEventCount > 0 ? WatchTheme.clayAmber : WatchTheme.textPrimary
            )

            metricRow(
                label: "Clock Offset",
                value: clockOffsetText,
                valueColor: WatchTheme.textPrimary
            )

            if let lastSync = session.lastSyncDate {
                metricRow(
                    label: "Last Sync",
                    value: lastSync.formatted(date: .omitted, time: .standard),
                    valueColor: WatchTheme.textSecondary
                )
            }

            Text(session.lastStatusNote)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(WatchTheme.textMuted)
                .lineLimit(2)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(WatchTheme.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(WatchTheme.border, lineWidth: 1)
                )
        )
    }

    private var offlineDemoCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: $session.simulateOfflineMode) {
                Text("Simulate Offline")
                    .font(WatchTheme.labelFont(size: 12, weight: .semibold))
                    .foregroundStyle(WatchTheme.textPrimary)
            }
            .tint(WatchTheme.clayAmber)

            Text("Holds points in local queue; turn off to flush.")
                .font(.system(size: 10, weight: .regular, design: .rounded))
                .foregroundStyle(WatchTheme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(WatchTheme.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(WatchTheme.border, lineWidth: 1)
                )
        )
    }

    private func metricRow(label: String, value: String, valueColor: Color) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(WatchTheme.textSecondary)
            Spacer(minLength: 4)
            Text(value)
                .font(WatchTheme.compactMonoFont(size: 11, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .lineLimit(1)
        }
    }

    private var connectionLabel: String {
        session.isEffectivelyReachable ? "Reachable" : "Offline Queueing"
    }

    private var connectionDotColor: Color {
        if session.isEffectivelyReachable {
            return WatchTheme.tennisBall
        }
        return WatchTheme.clayAmber
    }

    private var clockOffsetText: String {
        guard session.hasClockSyncSample else {
            return "—"
        }
        let ms = session.estimatedClockOffsetMilliseconds
        return ms >= 0 ? "+\(ms) ms" : "\(ms) ms"
    }
}
