import SwiftUI

/// Root 3-tab shell: Record, Matches, Settings.
public struct MainTabView: View {
    @Bindable public var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

    public init(appState: AppState) {
        self.appState = appState
    }

    private var palette: OpenRallyPalette {
        OpenRallyPalette(colorScheme: colorScheme)
    }

    public var body: some View {
        TabView(selection: $appState.selectedTab) {
            RecordView(appState: appState)
                .tabItem {
                    Label("Record", systemImage: "record.circle")
                }
                .tag(MainTab.record)

            MatchesListView(appState: appState)
                .tabItem {
                    Label("Matches", systemImage: "film.stack")
                }
                .tag(MainTab.matches)
                .badge(appState.recoveryCandidates.count)

            SettingsView(appState: appState)
                .tabItem {
                    Label("Settings", systemImage: "slider.horizontal.3")
                }
                .tag(MainTab.settings)
        }
        .tint(.rallyOrange)
        .background(palette.background)
    }
}
