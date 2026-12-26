import SwiftUI

@main
public struct OpenRallyiOSApp: App {
    @State private var appState = AppState()

    public init() {}

    public var body: some Scene {
        WindowGroup {
            MainTabView(appState: appState)
                .preferredColorScheme(appState.themePreference.colorScheme)
                .task {
                    await appState.performStartupCheck()
                }
        }
    }
}
