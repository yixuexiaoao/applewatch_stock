import MarketCore
import SwiftUI

@main
struct MarketWristiOSApp: App {
    @StateObject private var appState = CompanionAppState()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            TabView(selection: $appState.selectedTab) {
                MarketsOverviewView()
                    .tabItem {
                        Label(CompanionTab.overview.title, systemImage: CompanionTab.overview.systemImage)
                    }
                    .tag(CompanionTab.overview)

                WatchlistManagementView()
                    .tabItem {
                        Label(CompanionTab.watchlist.title, systemImage: CompanionTab.watchlist.systemImage)
                    }
                    .tag(CompanionTab.watchlist)

                ComplicationPreviewView()
                    .tabItem {
                        Label(CompanionTab.preview.title, systemImage: CompanionTab.preview.systemImage)
                    }
                    .tag(CompanionTab.preview)

                SettingsView()
                    .tabItem {
                        Label(CompanionTab.settings.title, systemImage: CompanionTab.settings.systemImage)
                    }
                    .tag(CompanionTab.settings)
            }
            .environmentObject(appState)
            .onOpenURL { url in
                appState.handleDeepLink(DeepLinkRoute.parse(url))
            }
            .onChange(of: scenePhase, initial: true) { _, newPhase in
                switch newPhase {
                case .active:
                    appState.onBecomeActive()
                case .inactive, .background:
                    appState.onEnterBackground()
                @unknown default:
                    break
                }
            }
        }
    }
}
