import Foundation
import MarketCore
import SwiftUI

public enum CompanionTab: String, CaseIterable, Hashable, Identifiable {
    case overview
    case watchlist
    case preview
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .overview: return "市场"
        case .watchlist: return "自选"
        case .preview: return "表盘预览"
        case .settings: return "设置"
        }
    }

    public var systemImage: String {
        switch self {
        case .overview: return "globe.asia.australia.fill"
        case .watchlist: return "chart.line.uptrend.xyaxis"
        case .preview: return "applewatch"
        case .settings: return "gearshape.fill"
        }
    }
}

public enum WatchlistSortOrder: String, CaseIterable, Identifiable {
    case custom
    case changeDesc
    case changeAsc

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .custom: return "默认排序"
        case .changeDesc: return "涨幅降序"
        case .changeAsc: return "跌幅降序"
        }
    }
}

public enum CredentialKind: String, CaseIterable, Sendable {
    case twelveDataAPIKey
    case finnhubAPIKey
    case serverReadToken
    case serverWriteToken

    var storageKey: String {
        switch self {
        case .twelveDataAPIKey: return KeychainKey.twelveDataAPIKey.rawValue
        case .finnhubAPIKey: return KeychainKey.finnhubAPIKey.rawValue
        case .serverReadToken: return KeychainKey.serverToken.rawValue
        case .serverWriteToken: return "server_write_token"
        }
    }

    var displayName: String {
        switch self {
        case .twelveDataAPIKey: return "Twelve Data API Key"
        case .finnhubAPIKey: return "Finnhub API Key"
        case .serverReadToken: return "Server Read Token"
        case .serverWriteToken: return "Server Write Token"
        }
    }
}

/// Central `@MainActor` state coordinator for the iOS Companion app.
@MainActor
public final class CompanionAppState: ObservableObject {
    // MARK: - Navigation
    @Published public var selectedTab: CompanionTab = .overview
    @Published public var overviewPath: [MarketID] = []
    @Published public var watchlistPath: [InstrumentID] = []

    // MARK: - Domain State
    @Published public private(set) var config: UserConfig
    @Published public private(set) var evaluations: [MarketID: MarketEvaluation] = [:]
    @Published public private(set) var calendars: [MarketID: MarketCalendarFile] = [:]
    @Published public private(set) var calendarSources: [MarketID: CalendarSource] = [:]
    @Published public private(set) var snapshots: [InstrumentID: QuoteSnapshot] = [:]
    @Published public private(set) var intradayByID: [InstrumentID: IntradaySeries] = [:]
    @Published public private(set) var customCatalogEntries: [InstrumentMetadata] = []

    // MARK: - Connectivity & Diagnostics
    @Published public private(set) var isNetworkConnected: Bool = true
    @Published public private(set) var isLowDataMode: Bool = false
    @Published public private(set) var isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    @Published public private(set) var isRefreshingQuotes: Bool = false
    @Published public private(set) var quoteBannerMessage: String?
    @Published public private(set) var lastQuoteSyncAt: Date?

    @Published public private(set) var watchSyncStatus: WatchConnectivityStatus = WatchConnectivityStatus()
    @Published public private(set) var serverHealthStatus: ServerHealthReport?
    @Published public private(set) var lastServerConfigETag: String?
    @Published public private(set) var lastServerConfigSyncMessage: String?
    @Published public private(set) var lastCalendarRefreshMessage: String?
    @Published public private(set) var isRunningDiagnostics: Bool = false
    @Published public private(set) var diagnosticLogText: String = ""

    // MARK: - Masked Credential Status (never holds plaintext secrets in published state)
    @Published public private(set) var hasTwelveDataKey: Bool = false
    @Published public private(set) var hasFinnhubKey: Bool = false
    @Published public private(set) var hasServerReadToken: Bool = false
    @Published public private(set) var hasServerWriteToken: Bool = false

    // MARK: - Reminders
    @Published public private(set) var reminderAuthState: ReminderAuthorizationState = .notDetermined
    @Published public private(set) var plannedReminderCount: Int = 0
    @Published public private(set) var reminderStatusMessage: String?

    // MARK: - Services
    public let logger: DiagnosticLogger
    public let calendarRepository: CalendarRepository
    public let sessionEngine: SessionEngine
    public let quoteCacheStore: QuoteCacheStore
    public let secretStore: any SecretStore
    public let pollingController: AdaptivePollingController
    public let reminderScheduler: MarketReminderScheduler

    private let watchConnectivity: PhoneWatchConnectivityManager
    private let serverClient: ServerBridgeClient
    private let configFileURL: URL
    private let customInstrumentsFileURL: URL

    #if canImport(Network)
    private let networkObserver = NetworkPathObserver()
    private var networkObserverStarted = false
    #endif

    private let teardownBag = TeardownBag()
    private var isForegroundActive = false

    public init(
        secretStore: any SecretStore = KeychainStore(),
        logger: DiagnosticLogger = DiagnosticLogger(),
        pollingController: AdaptivePollingController = AdaptivePollingController(),
        reminderScheduler: MarketReminderScheduler = MarketReminderScheduler()
    ) {
        self.logger = logger
        self.calendarRepository = CalendarRepository(logger: logger)
        self.sessionEngine = SessionEngine(repository: calendarRepository)
        self.quoteCacheStore = QuoteCacheStore()
        self.secretStore = secretStore
        self.pollingController = pollingController
        self.reminderScheduler = reminderScheduler
        self.watchConnectivity = PhoneWatchConnectivityManager(logger: logger)
        self.serverClient = ServerBridgeClient()

        let containerURL = SharedContainerResolver.resolveContainer().url
        self.configFileURL = SharedContainerResolver.configFileURL()
        self.customInstrumentsFileURL = containerURL.appendingPathComponent("custom_instruments.json", isDirectory: false)

        self.config = Self.loadPersistedConfig(from: configFileURL, logger: logger)
        self.customCatalogEntries = Self.loadCustomInstruments(from: customInstrumentsFileURL)

        loadCachedQuotesAndCalendars()
        refreshCredentialStatus()
        refreshMarketEvaluations()
        setupObservers()
        activateWatchConnectivity()
        refreshDiagnosticLogText()

        Task { [weak self] in
            await self?.refreshReminderState()
        }
    }

    deinit {
        teardownBag.cancelAll()
        #if canImport(Network)
        networkObserver.stop()
        #endif
    }

    // MARK: - Lifecycle & Polling

    public func onBecomeActive() {
        isForegroundActive = true
        isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        refreshMarketEvaluations()
        startClockTicker()
        watchConnectivity.refreshStatus()
        watchSyncStatus = watchConnectivity.status

        Task { [weak self] in
            guard let self else { return }
            await self.pollingController.setLowPowerMode(self.isLowPowerMode)
            await self.pollingController.setLowDataMode(self.config.lowDataModeAware && self.isLowDataMode)
            await self.pollingController.setNetworkAvailable(self.isNetworkConnected)
            await self.refreshReminderState()
            self.configureQuotePolling()
        }
    }

    public func onEnterBackground() {
        isForegroundActive = false
        teardownBag.setClockTickTask(nil)

        Task { [weak self] in
            await self?.pollingController.enterBackground()
        }
    }

    public func handleDeepLink(_ route: DeepLinkRoute) {
        logger.info(category: "DeepLink", "Navigating to route: \(route.url.absoluteString)")
        switch route {
        case .home:
            selectedTab = .overview
            overviewPath = []
        case .market(let marketId):
            selectedTab = .overview
            overviewPath = [marketId]
        case .watchlist:
            selectedTab = .watchlist
            watchlistPath = []
        case .instrument(let instrumentID):
            selectedTab = .watchlist
            watchlistPath = [instrumentID]
        case .settings:
            selectedTab = .settings
        }
    }

    // MARK: - Evaluations & Catalog Helpers

    public func refreshMarketEvaluations(at date: Date = Date()) {
        let evals = sessionEngine.evaluateAll(
            marketIds: MarketID.allCases,
            at: date,
            includeOvernight: config.usIncludeOvernight
        )
        var evalMap: [MarketID: MarketEvaluation] = [:]
        for eval in evals {
            evalMap[eval.marketId] = eval
        }
        self.evaluations = evalMap
        self.calendars = calendarRepository.allCalendars()

        var sourceMap: [MarketID: CalendarSource] = [:]
        for market in MarketID.allCases {
            if let source = calendarRepository.source(for: market) {
                sourceMap[market] = source
            }
        }
        self.calendarSources = sourceMap

        // Mark cached intraday/live quotes stale if needed during active sessions or EOD on closure.
        var updatedSnapshots = snapshots
        var changed = false
        for (id, snap) in snapshots {
            let marketId = id.marketId ?? .xnas
            if let status = evalMap[marketId]?.status {
                let evaluatedSnap = QuoteSanitizer.markStaleIfNeeded(snap, marketStatus: status, now: date)
                if evaluatedSnap != snap {
                    updatedSnapshots[id] = evaluatedSnap
                    changed = true
                }
            }
        }
        if changed {
            self.snapshots = updatedSnapshots
        }
    }

    public func relayEvaluations(includeDisabled: Bool = false) -> [MarketEvaluation] {
        let pool: [MarketEvaluation]
        if includeDisabled {
            pool = MarketID.allCases.compactMap { evaluations[$0] }
        } else {
            let enabledSet = Set(config.selectedMarkets)
            pool = MarketID.allCases
                .filter { enabledSet.contains($0) }
                .compactMap { evaluations[$0] }
        }
        return sessionEngine.relaySorted(pool, pinnedMarket: config.pinnedMarket)
    }

    public func evaluateMarket(_ marketId: MarketID, at date: Date, includeOvernight: Bool) -> MarketEvaluation? {
        try? sessionEngine.evaluate(marketId: marketId, at: date, includeOvernight: includeOvernight)
    }

    public func metadata(for id: InstrumentID) -> InstrumentMetadata {
        if let builtin = DefaultCatalog.metadata(for: id) {
            return builtin
        }
        if let custom = customCatalogEntries.first(where: { $0.id == id }) {
            return custom
        }
        let market = id.marketId ?? .xnas
        return InstrumentMetadata(
            id: id,
            displayNameZh: id.symbol,
            displayNameEn: id.symbol,
            marketId: market,
            currency: market.defaultCurrency,
            isIndex: id.type == .index
        )
    }

    public func allKnownInstruments() -> [InstrumentMetadata] {
        var seen = Set<InstrumentID>()
        var combined: [InstrumentMetadata] = []
        for item in DefaultCatalog.allInstruments + customCatalogEntries {
            if seen.insert(item.id).inserted {
                combined.append(item)
            }
        }
        return combined
    }

    // MARK: - Config Mutations

    public func toggleMarketEnabled(_ marketId: MarketID) {
        mutateConfig { cfg in
            if cfg.selectedMarkets.contains(marketId) {
                if cfg.selectedMarkets.count > 1 {
                    cfg.selectedMarkets.removeAll { $0 == marketId }
                    if cfg.pinnedMarket == marketId {
                        cfg.pinnedMarket = nil
                    }
                }
            } else {
                cfg.selectedMarkets.append(marketId)
            }
        }
    }

    public func setPinnedMarket(_ marketId: MarketID?) {
        mutateConfig { cfg in
            cfg.pinnedMarket = marketId
            if let marketId, !cfg.selectedMarkets.contains(marketId) {
                cfg.selectedMarkets.append(marketId)
            }
        }
    }

    public func setDisplayTimezone(_ mode: TimezoneDisplayMode) {
        mutateConfig { $0.displayTimezone = mode }
    }

    public func setColorConvention(_ convention: ColorConvention) {
        mutateConfig { $0.colorConvention = convention }
    }

    public func setShowPrice(_ showPrice: Bool) {
        mutateConfig { $0.showPrice = showPrice }
    }

    public func setShowSeconds(_ showSeconds: Bool) {
        mutateConfig { $0.showSeconds = showSeconds }
        if isForegroundActive {
            startClockTicker()
        }
    }

    public func setCompactWatchLayout(_ compact: Bool) {
        mutateConfig { $0.compactWatchLayout = compact }
    }

    public func setUSIncludeOvernight(_ include: Bool) {
        mutateConfig { $0.usIncludeOvernight = include }
        refreshMarketEvaluations()
    }

    public func setComplicationMarket(_ marketId: MarketID) {
        mutateConfig { $0.complicationMarket = marketId }
    }

    public func setComplicationStockCount(_ count: Int) {
        let clamped = max(0, min(2, count))
        mutateConfig { $0.complicationStockCount = clamped }
    }

    public func setComplicationStocks(_ stocks: [InstrumentID]) {
        mutateConfig { $0.complicationStocks = stocks }
    }

    public func setComplicationChangeFormat(_ format: ChangeDisplayFormat) {
        mutateConfig { $0.complicationChangeFormat = format }
    }

    public func setComplicationShowExchangeTime(_ show: Bool) {
        mutateConfig { $0.complicationShowExchangeTime = show }
    }

    public func setComplicationStyle(_ style: ComplicationStyle) {
        mutateConfig { $0.complicationStyle = style }
    }

    @discardableResult
    public func saveAndSyncComplicationPreferences(
        marketId: MarketID,
        includeOvernight: Bool,
        showExchangeTime: Bool,
        stockCount: Int,
        stocks: [InstrumentID],
        changeFormat: ChangeDisplayFormat,
        complicationStyle: ComplicationStyle? = nil,
        colorConvention: ColorConvention? = nil
    ) async -> String {
        let clampedCount = max(0, min(2, stockCount))
        mutateConfig({ cfg in
            cfg.complicationMarket = marketId
            cfg.usIncludeOvernight = includeOvernight
            cfg.complicationShowExchangeTime = showExchangeTime
            cfg.complicationStockCount = clampedCount
            cfg.complicationStocks = stocks
            cfg.complicationChangeFormat = changeFormat
            if let complicationStyle {
                cfg.complicationStyle = complicationStyle
            }
            if let colorConvention {
                cfg.colorConvention = colorConvention
            }
        }, triggerAutoModeBSync: false)
        refreshMarketEvaluations()

        let wcPushed = watchConnectivity.sendConfig(config, userInitiated: true)
        watchSyncStatus = watchConnectivity.status

        if validServerURL() != nil && (hasServerWriteToken || hasServerReadToken) {
            await performServerConfigSync(updateBusyFlag: true)
            let serverStatus = lastServerConfigSyncMessage ?? "已完成服务端同步"
            return wcPushed
                ? "已保存 v\(config.revision)，已推送至 Watch 并同步 1Panel（\(serverStatus)）"
                : "已保存 v\(config.revision)，\(serverStatus)"
        }

        if wcPushed {
            return "已保存 v\(config.revision) 并推送至 Apple Watch"
        }
        return "已保存 v\(config.revision)（WatchConnectivity 当前不可用或未配对，已在本地生效）"
    }

    public func setLowDataModeAware(_ aware: Bool) {
        mutateConfig { $0.lowDataModeAware = aware }
        Task { [weak self] in
            guard let self else { return }
            await self.pollingController.setLowDataMode(aware && self.isLowDataMode)
        }
    }

    public func setProviderMode(_ mode: ProviderMode) {
        mutateConfig { $0.providerMode = mode }
        quoteBannerMessage = nil
        configureQuotePolling()
    }

    public func setServerBaseURL(_ rawURL: String) {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        mutateConfig { $0.serverBaseURL = trimmed.isEmpty ? nil : trimmed }
        if config.providerMode == .serverBridge {
            configureQuotePolling()
        }
    }

    // MARK: - Watchlist, Indices & Custom Groups (F06, F13)

    public func addInstrument(_ metadata: InstrumentMetadata, toGroupID groupID: String? = nil) {
        saveCustomInstrumentIfNeeded(metadata)
        mutateConfig { cfg in
            if metadata.isIndex {
                if !cfg.indexList.contains(metadata.id) {
                    cfg.indexList.append(metadata.id)
                }
            } else {
                if !cfg.watchlist.contains(metadata.id) {
                    cfg.watchlist.append(metadata.id)
                }
            }
            if let groupID,
               let idx = cfg.watchlistGroups.firstIndex(where: { $0.id == groupID }),
               !cfg.watchlistGroups[idx].instrumentIDs.contains(metadata.id) {
                cfg.watchlistGroups[idx].instrumentIDs.append(metadata.id)
            }
        }
        Task { await performQuoteFetchCycle() }
    }

    public func addWatchlistInstrument(_ metadata: InstrumentMetadata, toGroupID groupID: String? = nil) {
        saveCustomInstrumentIfNeeded(metadata)
        mutateConfig { cfg in
            if !cfg.watchlist.contains(metadata.id) {
                cfg.watchlist.append(metadata.id)
            }
            if let groupID,
               let idx = cfg.watchlistGroups.firstIndex(where: { $0.id == groupID }),
               !cfg.watchlistGroups[idx].instrumentIDs.contains(metadata.id) {
                cfg.watchlistGroups[idx].instrumentIDs.append(metadata.id)
            }
        }
        Task { await performQuoteFetchCycle() }
    }

    public func removeWatchlistInstruments(at offsets: IndexSet, from displayedIDs: [InstrumentID]) {
        let idsToRemove = Set(offsets.map { displayedIDs[$0] })
        mutateConfig { cfg in
            cfg.watchlist.removeAll { idsToRemove.contains($0) }
            for idx in cfg.watchlistGroups.indices {
                cfg.watchlistGroups[idx].instrumentIDs.removeAll { idsToRemove.contains($0) }
            }
        }
    }

    public func removeWatchlistInstrument(_ id: InstrumentID) {
        mutateConfig { cfg in
            cfg.watchlist.removeAll { $0 == id }
            for idx in cfg.watchlistGroups.indices {
                cfg.watchlistGroups[idx].instrumentIDs.removeAll { $0 == id }
            }
        }
    }

    public func moveWatchlist(from source: IndexSet, to destination: Int) {
        mutateConfig { cfg in
            cfg.watchlist.move(fromOffsets: source, toOffset: destination)
        }
    }

    public func toggleIndexTracked(_ metadata: InstrumentMetadata) {
        saveCustomInstrumentIfNeeded(metadata)
        mutateConfig { cfg in
            if cfg.indexList.contains(metadata.id) {
                cfg.indexList.removeAll { $0 == metadata.id }
            } else {
                cfg.indexList.append(metadata.id)
            }
        }
        Task { await performQuoteFetchCycle() }
    }

    public func moveIndices(from source: IndexSet, to destination: Int) {
        mutateConfig { cfg in
            cfg.indexList.move(fromOffsets: source, toOffset: destination)
        }
    }

    public func createWatchlistGroup(name: String, marketFilter: MarketID? = nil, initialIDs: [InstrumentID] = []) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let group = WatchlistGroup(name: trimmed, instrumentIDs: initialIDs, marketFilter: marketFilter)
        mutateConfig { cfg in
            cfg.watchlistGroups.append(group)
        }
    }

    public func updateWatchlistGroup(_ updated: WatchlistGroup) {
        let trimmed = updated.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var normalized = updated
        normalized.name = trimmed
        mutateConfig { cfg in
            if let idx = cfg.watchlistGroups.firstIndex(where: { $0.id == normalized.id }) {
                cfg.watchlistGroups[idx] = normalized
            }
        }
    }

    public func deleteWatchlistGroup(id: String) {
        mutateConfig { cfg in
            cfg.watchlistGroups.removeAll { $0.id == id }
        }
    }

    public func toggleInstrument(_ instrumentID: InstrumentID, inGroup groupID: String) {
        mutateConfig { cfg in
            guard let idx = cfg.watchlistGroups.firstIndex(where: { $0.id == groupID }) else { return }
            if cfg.watchlistGroups[idx].instrumentIDs.contains(instrumentID) {
                cfg.watchlistGroups[idx].instrumentIDs.removeAll { $0 == instrumentID }
            } else {
                cfg.watchlistGroups[idx].instrumentIDs.append(instrumentID)
            }
        }
    }

    // MARK: - Search (Local + Server Bridge)

    public func searchInstruments(query: String, marketId: MarketID?) async -> [InstrumentMetadata] {
        let local = DefaultCatalog.search(query, marketId: marketId)
        guard config.providerMode == .serverBridge,
              let serverURL = validServerURL() else {
            return local
        }

        let readToken = try? secretStore.load(forKey: CredentialKind.serverReadToken.storageKey)
        let writeToken = try? secretStore.load(forKey: CredentialKind.serverWriteToken.storageKey)
        let token = (readToken?.isEmpty == false) ? readToken : writeToken

        do {
            let remote = try await serverClient.searchInstruments(
                query: query,
                marketId: marketId,
                baseURL: serverURL,
                readToken: token
            )
            var merged = local
            var seen = Set(local.map(\.id))
            for item in remote where seen.insert(item.id).inserted {
                merged.append(item)
            }
            return merged
        } catch {
            logger.warning(category: "CatalogSearch", "Server search failed, falling back to local catalog: \(error.localizedDescription)")
            return local
        }
    }

    // MARK: - Secure Credentials (KeychainStore only)

    public func saveCredential(_ rawValue: String, kind: CredentialKind) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if trimmed.isEmpty {
                try secretStore.delete(forKey: kind.storageKey)
                logger.info(category: "Security", "Cleared credential: \(kind.rawValue)")
            } else {
                try secretStore.save(trimmed, forKey: kind.storageKey)
                logger.info(category: "Security", "Saved credential to Keychain: \(kind.rawValue)")
            }
            refreshCredentialStatus()
            quoteBannerMessage = nil
            if isForegroundActive {
                configureQuotePolling()
            }
        } catch {
            logger.error(category: "Security", "Keychain write failed for \(kind.rawValue): \(error)")
        }
    }

    public func clearCredential(kind: CredentialKind) {
        do {
            try secretStore.delete(forKey: kind.storageKey)
            logger.info(category: "Security", "Removed credential from Keychain: \(kind.rawValue)")
            refreshCredentialStatus()
            if isForegroundActive {
                configureQuotePolling()
            }
        } catch {
            logger.error(category: "Security", "Keychain delete failed for \(kind.rawValue): \(error)")
        }
    }

    public func refreshCredentialStatus() {
        hasTwelveDataKey = ((try? secretStore.load(forKey: CredentialKind.twelveDataAPIKey.storageKey))?.isEmpty == false)
        hasFinnhubKey = ((try? secretStore.load(forKey: CredentialKind.finnhubAPIKey.storageKey))?.isEmpty == false)
        hasServerReadToken = ((try? secretStore.load(forKey: CredentialKind.serverReadToken.storageKey))?.isEmpty == false)
        hasServerWriteToken = ((try? secretStore.load(forKey: CredentialKind.serverWriteToken.storageKey))?.isEmpty == false)
    }

    // MARK: - Quotes & Intraday

    public func manualRefreshQuotes() async {
        guard config.providerMode != .clockOnly else {
            quoteBannerMessage = "当前处于纯时钟模式，仅提供离线交易日历倒计时"
            return
        }
        let allowed = await pollingController.tryConsumeManualRefresh()
        guard allowed else {
            quoteBannerMessage = "刷新过于频繁，请稍后再试"
            return
        }
        await performQuoteFetchCycle()
    }

    public func loadIntraday(for instrumentID: InstrumentID) async {
        if let cached = quoteCacheStore.intraday(for: instrumentID) {
            intradayByID[instrumentID] = cached
        }
        guard config.providerMode == .demoPreview || config.providerMode == .serverBridge else {
            return
        }

        let meta = metadata(for: instrumentID)
        let provider = QuoteProviderFactory.makeProvider(for: config, secretStore: secretStore)
        do {
            if let series = try await provider.fetchIntraday(for: meta, clock: SystemClock()) {
                quoteCacheStore.saveIntraday(series)
                intradayByID[instrumentID] = series
            }
        } catch QuoteProviderError.notModified {
            // Keep cached intraday series intact.
        } catch {
            logger.warning(category: "Intraday", "Intraday fetch failed for \(instrumentID.rawValue): \(error)")
        }
    }

    public func clearQuoteCache() {
        quoteCacheStore.clearAll()
        snapshots = [:]
        intradayByID = [:]
        lastQuoteSyncAt = nil
        quoteBannerMessage = "已清空本地行情缓存"
        logger.info(category: "Quotes", "Cleared local quote cache")
    }

    // MARK: - Reminders (Default Off, Opt-in)

    public func setRemindersEnabled(_ enabled: Bool) async {
        if enabled {
            do {
                let granted = try await reminderScheduler.requestAuthorizationForOptIn()
                await refreshReminderState()
                if !granted && reminderAuthState == .denied {
                    mutateConfig { $0.remindersEnabled = false }
                    reminderStatusMessage = "系统通知权限被拒绝，请在系统设置中允许通知后开启"
                    _ = try? await reminderScheduler.syncReminders(config: config, engine: sessionEngine)
                    await refreshReminderState()
                    return
                }
            } catch {
                reminderStatusMessage = "请求通知权限失败：\(error.localizedDescription)"
                logger.warning(category: "Reminders", "Permission request failed: \(error.localizedDescription)")
            }

            mutateConfig { cfg in
                cfg.remindersEnabled = true
                if cfg.reminderRules.isEmpty {
                    cfg.reminderRules = MarketID.allCases.map {
                        ReminderRule(marketId: $0, minutesBeforeOpen: 15, notifyOnOpen: true, notifyOnClose: false, enabled: true)
                    }
                }
            }
            await syncRemindersNow()
        } else {
            mutateConfig { $0.remindersEnabled = false }
            await syncRemindersNow()
            reminderStatusMessage = "已关闭市场提醒并清空待发送通知"
        }
    }

    public func upsertReminderRule(_ rule: ReminderRule) async {
        mutateConfig { cfg in
            if let idx = cfg.reminderRules.firstIndex(where: { $0.marketId == rule.marketId }) {
                cfg.reminderRules[idx] = rule
            } else {
                cfg.reminderRules.append(rule)
            }
        }
        if config.remindersEnabled {
            await syncRemindersNow()
        }
    }

    public func rule(for marketId: MarketID) -> ReminderRule {
        config.reminderRules.first(where: { $0.marketId == marketId })
            ?? ReminderRule(marketId: marketId, minutesBeforeOpen: 15, notifyOnOpen: true, notifyOnClose: false, enabled: false)
    }

    private func syncRemindersNow() async {
        do {
            let planned = try await reminderScheduler.syncReminders(config: config, engine: sessionEngine)
            plannedReminderCount = planned.count
            if config.remindersEnabled {
                reminderStatusMessage = planned.isEmpty ? "当前未来 7 天暂无可调度节点" : "已按日历调度 \(planned.count) 条提醒（上限 48 条）"
            }
            await refreshReminderState()
        } catch {
            reminderStatusMessage = "调度提醒失败：\(error.localizedDescription)"
            logger.error(category: "Reminders", "syncReminders failed: \(error)")
        }
    }

    private func refreshReminderState() async {
        let client = SystemReminderNotificationClient()
        reminderAuthState = await client.authorizationState()
        plannedReminderCount = reminderScheduler.planNotifications(config: config, engine: sessionEngine).count
    }

    // MARK: - Sync & Diagnostics

    public func syncToWatchNow() {
        _ = watchConnectivity.sendConfig(config, userInitiated: true)
        watchSyncStatus = watchConnectivity.status
    }

    public func syncConfigWithServer() async {
        await performServerConfigSync(updateBusyFlag: true)
    }

    private func performServerConfigSync(updateBusyFlag: Bool) async {
        guard let baseURL = validServerURL() else {
            if updateBusyFlag {
                lastServerConfigSyncMessage = "请先填写合法的 1Panel 服务端 HTTPS 地址"
            }
            return
        }

        let readToken = try? secretStore.load(forKey: CredentialKind.serverReadToken.storageKey)
        let writeToken = try? secretStore.load(forKey: CredentialKind.serverWriteToken.storageKey)
        let effectiveWriteToken = (writeToken?.isEmpty == false) ? writeToken : readToken

        if updateBusyFlag {
            isRunningDiagnostics = true
        }
        defer {
            if updateBusyFlag {
                isRunningDiagnostics = false
            }
        }

        do {
            let result = try await serverClient.syncConfig(
                localConfig: config,
                knownETag: lastServerConfigETag,
                baseURL: baseURL,
                readToken: readToken,
                writeToken: effectiveWriteToken
            )
            lastServerConfigETag = result.etag
            var reconciled = result.config
            if reconciled.serverBaseURL == nil {
                reconciled.serverBaseURL = config.serverBaseURL ?? baseURL.absoluteString
            }
            if reconciled != config {
                applyMergedConfig(reconciled, pushToWatch: true)
            }
            let conflictNote = result.conflictResolved ? "（已自动拉取并合并 409 冲突）" : ""
            lastServerConfigSyncMessage = "已与 1Panel 服务端同步 v\(result.config.revision)\(conflictNote)"
            logger.info(category: "ServerSync", "Config synced revision=\(result.config.revision) conflictResolved=\(result.conflictResolved)")
            refreshDiagnosticLogText()
        } catch {
            if updateBusyFlag {
                lastServerConfigSyncMessage = "同步失败：\(error.localizedDescription)"
            }
            logger.warning(category: "ServerSync", "Config sync failed: \(error.localizedDescription)")
            refreshDiagnosticLogText()
        }
    }

    public func refreshAllCalendarsFromServer() async {
        guard let baseURL = validServerURL() else {
            lastCalendarRefreshMessage = "请先配置 1Panel 服务端地址"
            return
        }

        let readToken = try? secretStore.load(forKey: CredentialKind.serverReadToken.storageKey)
        let writeToken = try? secretStore.load(forKey: CredentialKind.serverWriteToken.storageKey)
        let token = (readToken?.isEmpty == false) ? readToken : writeToken

        isRunningDiagnostics = true
        defer { isRunningDiagnostics = false }

        var updatedMarkets: [String] = []
        var unchangedCount = 0
        var failedMessages: [String] = []

        for market in MarketID.allCases {
            do {
                let res = try await calendarRepository.refreshCalendar(
                    for: market,
                    serverBaseURL: baseURL,
                    authToken: token
                )
                if res.updated {
                    updatedMarkets.append(market.shortCode)
                } else {
                    unchangedCount += 1
                }
            } catch {
                failedMessages.append("\(market.shortCode): \(error)")
                logger.warning(category: "CalendarSync", "Failed updating \(market.rawValue): \(error)")
            }
        }

        refreshMarketEvaluations()
        if config.remindersEnabled {
            await syncRemindersNow()
        }

        if !failedMessages.isEmpty {
            lastCalendarRefreshMessage = "部分失败：\(failedMessages.joined(separator: "；"))"
        } else if !updatedMarkets.isEmpty {
            lastCalendarRefreshMessage = "已更新日历：\(updatedMarkets.joined(separator: "、"))"
        } else {
            lastCalendarRefreshMessage = "全部 \(unchangedCount) 个市场日历已是最新"
        }
        refreshDiagnosticLogText()
    }

    public func runServerHealthDiagnostic() async {
        guard let baseURL = validServerURL() else {
            serverHealthStatus = ServerHealthReport(
                reachable: false,
                status: "unconfigured",
                latencyMs: 0,
                errorMessage: "未配置合法的服务端 URL"
            )
            return
        }

        isRunningDiagnostics = true
        let report = await serverClient.checkHealth(baseURL: baseURL)
        isRunningDiagnostics = false
        serverHealthStatus = report

        if report.reachable {
            logger.info(category: "Diagnostics", "Server /healthz OK latency=\(report.latencyMs)ms mode=\(report.providerMode ?? "unknown")")
        } else {
            logger.warning(category: "Diagnostics", "Server /healthz failed status=\(report.status) err=\(report.errorMessage ?? "-")")
        }
        refreshDiagnosticLogText()
    }

    public func refreshDiagnosticLogText() {
        let text = logger.exportSanitizedText()
        diagnosticLogText = text.isEmpty ? "暂无诊断日志记录" : text
    }

    public func clearDiagnosticLogs() {
        logger.clear()
        refreshDiagnosticLogText()
    }

    public func exportSanitizedLogFileURL() -> URL? {
        refreshDiagnosticLogText()
        return try? logger.exportSanitizedFile()
    }

    // MARK: - Private Machinery

    private func validServerURL() -> URL? {
        guard let raw = config.serverBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              url.host != nil else {
            return nil
        }
        return url
    }

    private func setupObservers() {
        #if canImport(Network)
        if !networkObserverStarted {
            networkObserverStarted = true
            networkObserver.start { [weak self] snapshot in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isNetworkConnected = snapshot.isSatisfied
                    self.isLowDataMode = snapshot.isConstrained
                    await self.pollingController.setNetworkAvailable(snapshot.isSatisfied)
                    await self.pollingController.setLowDataMode(self.config.lowDataModeAware && snapshot.isConstrained)
                }
            }
        }
        #endif

        let observerToken = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                self.isLowPowerMode = lowPower
                await self.pollingController.setLowPowerMode(lowPower)
            }
        }
        teardownBag.setPowerObserver(observerToken)
    }

    private func activateWatchConnectivity() {
        watchConnectivity.activate { [weak self] remoteConfig in
            guard let self else { return }
            let merged = ConfigMerger.merge(local: self.config, remote: remoteConfig)
            if merged != self.config {
                let pushBack = merged.revision > remoteConfig.revision
                self.applyMergedConfig(merged, pushToWatch: pushBack)
                self.logger.info(category: "Sync", "Merged Watch config into revision=\(merged.revision)")
            }
            self.watchSyncStatus = self.watchConnectivity.status
        }
        watchSyncStatus = watchConnectivity.status

        let syncTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, !Task.isCancelled else { break }
                if self.watchSyncStatus != self.watchConnectivity.status {
                    self.watchSyncStatus = self.watchConnectivity.status
                }
            }
        }
        teardownBag.setWCStatusSyncTask(syncTask)
    }

    private func startClockTicker() {
        teardownBag.setClockTickTask(nil)
        guard isForegroundActive else { return }

        let intervalSeconds: TimeInterval = config.showSeconds ? 1.0 : 15.0
        let tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(intervalSeconds * 1_000_000_000))
                guard let self, !Task.isCancelled, self.isForegroundActive else { break }
                self.refreshMarketEvaluations()
            }
        }
        teardownBag.setClockTickTask(tickTask)
    }

    private func configureQuotePolling() {
        guard isForegroundActive else { return }

        if config.providerMode == .clockOnly {
            Task { [weak self] in
                await self?.pollingController.stop()
            }
            quoteBannerMessage = nil
            return
        }

        Task { [weak self] in
            guard let self else { return }
            await self.pollingController.startPolling { [weak self] in
                guard let self else { return .stop }
                return await self.performQuoteFetchCycle()
            }
        }
    }

    @discardableResult
    private func performQuoteFetchCycle() async -> PollingStepOutcome {
        if config.providerMode == .clockOnly {
            return .stop
        }

        if config.providerMode == .serverBridge, validServerURL() == nil {
            quoteBannerMessage = "未配置服务端地址，当前显示缓存或纯时钟"
            return .stop
        }

        if !isNetworkConnected && config.providerMode != .demoPreview {
            quoteBannerMessage = "当前处于离线状态，显示最后已知缓存行情"
            return .failed(retryAfterSeconds: nil)
        }

        let trackedIDs = deduplicatedTrackedIDs()
        guard !trackedIDs.isEmpty else {
            return .success(anyMarketActive: anyTrackedMarketActive())
        }

        let metas = trackedIDs.map { metadata(for: $0) }
        let metaByID = Dictionary(uniqueKeysWithValues: metas.map { ($0.id, $0) })
        let provider = QuoteProviderFactory.makeProvider(for: config, secretStore: secretStore)

        isRefreshingQuotes = true
        defer { isRefreshingQuotes = false }

        do {
            let fetched = try await provider.fetchQuotes(for: metas, clock: SystemClock())
            let accepted = quoteCacheStore.upsert(fetched, metadataByID: metaByID)

            let now = Date()
            var nextMap = snapshots
            for snap in accepted {
                let mId = snap.instrumentID.marketId ?? .xnas
                let status = evaluations[mId]?.status ?? .unknown
                nextMap[snap.instrumentID] = QuoteSanitizer.markStaleIfNeeded(snap, marketStatus: status, now: now)
            }
            snapshots = nextMap
            lastQuoteSyncAt = now
            quoteBannerMessage = config.providerMode == .demoPreview
                ? "当前为演示预览模式（非真实实时市场成交价）"
                : nil
            return .success(anyMarketActive: anyTrackedMarketActive())
        } catch QuoteProviderError.notModified {
            lastQuoteSyncAt = Date()
            quoteBannerMessage = nil
            return .success(anyMarketActive: anyTrackedMarketActive())
        } catch QuoteProviderError.missingCredentials {
            quoteBannerMessage = "尚未配置当前数据源凭据，请前往“设置”录入"
            logger.warning(category: "Quotes", "Missing credentials for \(config.providerMode.rawValue)")
            return .stop
        } catch QuoteProviderError.unauthorized, QuoteProviderError.forbidden {
            quoteBannerMessage = "数据源凭据无效或无权访问（HTTP 401/403）"
            logger.warning(category: "Quotes", "Auth error from provider \(config.providerMode.rawValue)")
            return .failed(retryAfterSeconds: 60)
        } catch QuoteProviderError.rateLimited(let retryAfter) {
            let secText = retryAfter.map { "\(Int(ceil($0))) 秒后重试" } ?? "将自动退避重试"
            quoteBannerMessage = "行情接口限频（429），\(secText)"
            logger.warning(category: "Quotes", "Rate limited (429), retryAfter=\(retryAfter ?? -1)")
            return .failed(retryAfterSeconds: retryAfter)
        } catch QuoteProviderError.serviceUnavailable(let retryAfter) {
            quoteBannerMessage = "行情服务暂不可用（503），已保留缓存"
            return .failed(retryAfterSeconds: retryAfter)
        } catch {
            quoteBannerMessage = "行情获取失败：\(error.localizedDescription)"
            logger.warning(category: "Quotes", "Fetch failed: \(error.localizedDescription)")
            return .failed(retryAfterSeconds: nil)
        }
    }

    private func deduplicatedTrackedIDs() -> [InstrumentID] {
        var seen = Set<InstrumentID>()
        var result: [InstrumentID] = []
        for id in config.complicationStocks + config.indexList + config.watchlist {
            if seen.insert(id).inserted {
                result.append(id)
            }
        }
        return result
    }

    private func anyTrackedMarketActive() -> Bool {
        evaluations.values.contains { $0.status.isTradingActive }
    }

    private func mutateConfig(_ transform: (inout UserConfig) -> Void, triggerAutoModeBSync: Bool = true) {
        var next = config
        transform(&next)
        next.revision = max(1, config.revision) + 1
        next.originDevice = "iPhone"
        next.updatedAt = Date()
        next = ConfigMerger.migrateIfNeeded(next)

        config = next
        persistConfig(next)
        _ = watchConnectivity.sendConfig(next)
        watchSyncStatus = watchConnectivity.status

        if triggerAutoModeBSync {
            scheduleModeBConfigPushIfConfigured()
        }
    }

    private func scheduleModeBConfigPushIfConfigured() {
        guard config.providerMode == .serverBridge,
              validServerURL() != nil,
              (hasServerWriteToken || hasServerReadToken) else {
            return
        }
        let task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self, !Task.isCancelled else { return }
            await self.performServerConfigSync(updateBusyFlag: false)
        }
        teardownBag.setModeBSyncTask(task)
    }

    private func applyMergedConfig(_ merged: UserConfig, pushToWatch: Bool) {
        let normalized = ConfigMerger.migrateIfNeeded(merged)
        config = normalized
        persistConfig(normalized)
        refreshMarketEvaluations()
        if pushToWatch {
            _ = watchConnectivity.sendConfig(normalized)
            watchSyncStatus = watchConnectivity.status
        }
        if isForegroundActive {
            startClockTicker()
            configureQuotePolling()
        }
        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.reminderScheduler.syncReminders(config: self.config, engine: self.sessionEngine)
            await self.refreshReminderState()
        }
    }

    private func persistConfig(_ config: UserConfig) {
        do {
            let data = try CompanionConfigCoding.encode(config)
            try CompanionAtomicStorage.write(data, to: configFileURL)
        } catch {
            logger.error(category: "Persistence", "Failed writing user_config.json: \(error.localizedDescription)")
        }
    }

    private func saveCustomInstrumentIfNeeded(_ metadata: InstrumentMetadata) {
        guard DefaultCatalog.metadata(for: metadata.id) == nil else { return }
        if let idx = customCatalogEntries.firstIndex(where: { $0.id == metadata.id }) {
            customCatalogEntries[idx] = metadata
        } else {
            customCatalogEntries.append(metadata)
        }
        if let data = try? CompanionConfigCoding.makeEncoder().encode(customCatalogEntries) {
            try? CompanionAtomicStorage.write(data, to: customInstrumentsFileURL)
        }
    }

    private func loadCachedQuotesAndCalendars() {
        var map: [InstrumentID: QuoteSnapshot] = [:]
        for snap in quoteCacheStore.allSnapshots() {
            map[snap.instrumentID] = snap
        }
        snapshots = map

        for id in deduplicatedTrackedIDs() {
            if let series = quoteCacheStore.intraday(for: id) {
                intradayByID[id] = series
            }
        }
    }

    private static func loadPersistedConfig(from url: URL, logger: DiagnosticLogger) -> UserConfig {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .default
        }
        do {
            let data = try Data(contentsOf: url)
            return try CompanionConfigCoding.decode(from: data)
        } catch {
            logger.warning(category: "Persistence", "Corrupted user_config.json ignored; falling back to defaults: \(error.localizedDescription)")
            return .default
        }
    }

    private static func loadCustomInstruments(from url: URL) -> [InstrumentMetadata] {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let decoded = try? CompanionConfigCoding.makeDecoder().decode([InstrumentMetadata].self, from: data) else {
            return []
        }
        return decoded
    }
}

private final class TeardownBag: @unchecked Sendable {
    private let lock = NSLock()
    private var clockTickTask: Task<Void, Never>?
    private var wcStatusSyncTask: Task<Void, Never>?
    private var modeBSyncTask: Task<Void, Never>?
    private var powerObserver: NSObjectProtocol?

    func setClockTickTask(_ task: Task<Void, Never>?) {
        lock.lock()
        clockTickTask?.cancel()
        clockTickTask = task
        lock.unlock()
    }

    func setWCStatusSyncTask(_ task: Task<Void, Never>?) {
        lock.lock()
        wcStatusSyncTask?.cancel()
        wcStatusSyncTask = task
        lock.unlock()
    }

    func setModeBSyncTask(_ task: Task<Void, Never>?) {
        lock.lock()
        modeBSyncTask?.cancel()
        modeBSyncTask = task
        lock.unlock()
    }

    func setPowerObserver(_ observer: NSObjectProtocol?) {
        lock.lock()
        if let existing = powerObserver {
            NotificationCenter.default.removeObserver(existing)
        }
        powerObserver = observer
        lock.unlock()
    }

    func cancelAll() {
        lock.lock()
        clockTickTask?.cancel()
        clockTickTask = nil
        wcStatusSyncTask?.cancel()
        wcStatusSyncTask = nil
        modeBSyncTask?.cancel()
        modeBSyncTask = nil
        if let existing = powerObserver {
            NotificationCenter.default.removeObserver(existing)
            powerObserver = nil
        }
        lock.unlock()
    }
}
