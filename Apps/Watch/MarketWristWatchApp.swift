import MarketCore
import SwiftUI

@main
struct MarketWristWatchApp: App {
    @StateObject private var appState = WatchAppState()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            TabView(selection: $appState.selectedTab) {
                NavigationStack(path: $appState.relayPath) {
                    MarketRelayHomeView()
                        .navigationDestination(for: WatchRoute.self) { route in
                            switch route {
                            case .market(let marketId):
                                MarketDetailView(marketId: marketId)
                            case .instrument(let instrumentID):
                                InstrumentDetailView(instrumentID: instrumentID)
                            }
                        }
                }
                .tag(WatchTab.relay)

                NavigationStack(path: $appState.watchlistPath) {
                    WatchlistView()
                        .navigationDestination(for: WatchRoute.self) { route in
                            switch route {
                            case .market(let marketId):
                                MarketDetailView(marketId: marketId)
                            case .instrument(let instrumentID):
                                InstrumentDetailView(instrumentID: instrumentID)
                            }
                        }
                }
                .tag(WatchTab.watchlist)

                NavigationStack {
                    WatchSettingsView()
                }
                .tag(WatchTab.settings)
            }
            .environmentObject(appState)
            .onOpenURL { url in
                appState.handleDeepLink(DeepLinkRoute.parse(url))
            }
            .onChange(of: scenePhase) { _, newPhase in
                appState.handleScenePhaseChange(newPhase)
            }
            .onAppear {
                appState.handleScenePhaseChange(scenePhase)
            }
        }
    }
}
