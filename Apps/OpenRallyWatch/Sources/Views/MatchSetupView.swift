import OpenRallyCore
import SwiftUI

struct MatchSetupView: View {
    let session: WatchSessionManager
    @Binding var selectedTab: Int

    @State private var setsToWin: Int
    @State private var useAdvantageScoring: Bool
    @State private var initialServer: PlayerSide

    init(session: WatchSessionManager, selectedTab: Binding<Int>) {
        self.session = session
        self._selectedTab = selectedTab
        let config = session.scoringConfig
        self._setsToWin = State(initialValue: config.setsToWin == 1 ? 1 : 2)
        self._useAdvantageScoring = State(initialValue: config.useAdvantageScoring)
        self._initialServer = State(initialValue: config.initialServer)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                headerRow

                optionSection(title: "FORMAT") {
                    HStack(spacing: 6) {
                        choiceButton(title: "1 Set", isSelected: setsToWin == 1) {
                            setsToWin = 1
                        }
                        choiceButton(title: "Best of 3", isSelected: setsToWin == 2) {
                            setsToWin = 2
                        }
                    }
                }

                optionSection(title: "DEUCE") {
                    HStack(spacing: 6) {
                        choiceButton(title: "Ad", isSelected: useAdvantageScoring) {
                            useAdvantageScoring = true
                        }
                        choiceButton(title: "No-Ad", isSelected: !useAdvantageScoring) {
                            useAdvantageScoring = false
                        }
                    }
                }

                optionSection(title: "FIRST SERVER") {
                    HStack(spacing: 6) {
                        serverChoiceButton(side: .me)
                        serverChoiceButton(side: .opponent)
                    }
                }

                Button {
                    let config = TennisScoringConfig(
                        setsToWin: setsToWin,
                        useAdvantageScoring: useAdvantageScoring,
                        standardSetTiebreak: .sevenPoint,
                        finalSetTiebreak: .sevenPoint,
                        finalSetIsMatchTiebreak: false,
                        initialServer: initialServer
                    )
                    session.startNewMatch(config: config)
                    selectedTab = 0
                } label: {
                    Text("Start New Match")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                }
                .buttonStyle(PrimaryScoreButtonStyle(minHeight: 40, cornerRadius: 12))
                .padding(.top, 2)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .background(WatchTheme.background.ignoresSafeArea())
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            OpenRallyWatchMark(size: 16)
            Text("SETUP")
                .font(WatchTheme.compactMonoFont(size: 11, weight: .bold))
                .foregroundStyle(WatchTheme.textSecondary)
                .tracking(1.0)
            Spacer(minLength: 0)
        }
    }

    private func optionSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(WatchTheme.compactMonoFont(size: 9, weight: .bold))
                .foregroundStyle(WatchTheme.textMuted)
                .tracking(0.8)

            content()
        }
    }

    private func choiceButton(
        title: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(WatchTheme.labelFont(size: 12, weight: .bold))
                .foregroundStyle(WatchTheme.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 32)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isSelected ? AnyShapeStyle(WatchTheme.flameGradient) : AnyShapeStyle(WatchTheme.surfaceElevated))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(isSelected ? Color.white.opacity(0.2) : WatchTheme.border, lineWidth: 1)
                        )
                )
        }
        .buttonStyle(.plain)
    }

    private func serverChoiceButton(side: PlayerSide) -> some View {
        let isSelected = initialServer == side
        return Button {
            initialServer = side
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(isSelected ? WatchTheme.tennisBall : WatchTheme.textMuted.opacity(0.4))
                    .frame(width: 6, height: 6)

                Text(side.displayName)
                    .font(WatchTheme.labelFont(size: 12, weight: .bold))
                    .foregroundStyle(WatchTheme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 32)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? WatchTheme.card : WatchTheme.surfaceElevated)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(isSelected ? WatchTheme.paletteAOrange : WatchTheme.border, lineWidth: 1.2)
                    )
            )
        }
        .buttonStyle(.plain)
    }
}
