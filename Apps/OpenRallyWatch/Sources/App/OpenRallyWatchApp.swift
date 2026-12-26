import SwiftUI

@main
struct OpenRallyWatchApp: App {
    @State private var sessionManager = WatchSessionManager()
    @State private var selectedTab: Int = 0

    var body: some Scene {
        WindowGroup {
            TabView(selection: $selectedTab) {
                ScoringView(session: sessionManager)
                    .tag(0)

                SyncStatusView(session: sessionManager)
                    .tag(1)

                MatchSetupView(session: sessionManager, selectedTab: $selectedTab)
                    .tag(2)
            }
            .tabViewStyle(.page)
            .background(WatchTheme.background.ignoresSafeArea())
            .tint(WatchTheme.paletteAOrange)
            .preferredColorScheme(.dark)
            .task {
                sessionManager.activate()
                await sessionManager.runPeriodicClockSyncLoop()
            }
        }
    }
}
