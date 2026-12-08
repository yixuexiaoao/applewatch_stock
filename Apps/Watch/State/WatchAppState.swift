import Foundation
import MarketCore
import SwiftUI
#if canImport(Network)
import Network
#endif
#if canImport(WatchConnectivity)
import WatchConnectivity
#endif
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Top-level Watch application tabs.
public enum WatchTab: Hashable, Sendable {
    case relay
    case watchlist
    case settings
}

/// Push navigation destinations within Watch tabs.
public enum WatchRoute: Hashable, Sendable {
    case market(MarketID)
    case instrument(InstrumentID)
}

/// Quick filter options for the Watchlist screen (F13).
public enum WatchlistFilterOption: Hashable, Sendable, Identifiable {
    case all
    case market(MarketID)
    case group(String)

    public var id: String {
        switch self {
        case .all:
            return "all"
        case .market(let marketId):
            return "market:\(marketId.rawValue)"
        case .group(let groupID):
            return "group:\(groupID)"
        }
    }

    public var label: String {
        switch self {
        case .all:
            return "全部"
        case .market(let marketId):
            return marketId.shortCode
        case .group:
            return "分组"
        }
    }
}

/// Sort modes for the Watchlist screen.
public enum WatchlistSortOption: String, CaseIterable, Sendable, Identifiable {
    case defaultOrder = "默认"
    case changePercentDesc = "涨幅↓"
    case changePercentAsc = "跌幅↓"

    public var id: String { rawValue }
}

/// Runtime connectivity and quote-fetch status surfaced honestly to the user.
public enum QuoteConnectionState: Equatable, Sendable {
    case clockOnly
    case idle
    case loading
    case ok(updatedAt: Date)
    case offline
    case rateLimited(retryAfterSeconds: TimeInterval?)
    case configurationMissing(String)
    case error(String)

    public var bannerText: String? {
        switch self {
        case .clockOnly, .idle, .loading, .ok:
            return nil
        case .offline:
            return "网络已断开：离线计时正常，行情显示缓存"
        case .rateLimited(let retryAfter):
            if let retryAfter, retryAfter > 0 {
                return "请求受限(429)，约 \(Int(ceil(retryAfter)))s 后重试"
            }
            return "请求受限(429)，已自动退避等待"
        case .configurationMissing(let detail):
            return detail
        case .error(let message):
            return "行情暂不可用：\(message)"
        }
    }
}

/// WatchConnectivity sync status summary for Watch Settings.
public struct WatchConnectivityStatus: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case unsupported
        case inactive
        case activated(reachable: Bool, companionInstalled: Bool)
        case failed(String)
    }

    public var phase: Phase
    public var lastSyncedAt: Date?
    public var lastSyncNote: String?

    public init(phase: Phase = .inactive, lastSyncedAt: Date? = nil, lastSyncNote: String? = nil) {
        self.phase = phase
        self.lastSyncedAt = lastSyncedAt
        self.lastSyncNote = lastSyncNote
    }

    public var summaryText: String {
        switch phase {
        case .unsupported:
            return "当前环境不支持 WatchConnectivity（独立模式）"
        case .inactive:
            return "正在连接 iPhone…"
        case .activated(let reachable, let installed):
            if !installed {
                return "未检测到 iPhone 配对端（可独立运行）"
            }
            return reachable ? "iPhone 已连接（实时可达）" : "iPhone 后台同步就绪"
        case .failed(let message):
            return "同步异常：\(message)"
        }
    }
}

/// Observable coordinator for the watchOS app: offline market clock, WatchConnectivity sync,
/// adaptive foreground polling, local cache, notifications, and sanitized diagnostics.
@MainActor
public final class WatchAppState: ObservableObject {
    @Published public var selectedTab: WatchTab = .relay
    @Published public var relayPath: [WatchRoute] = []
    @Published public var watchlistPath: [WatchRoute] = []

    @Published public private(set) var config: UserConfig
    @Published public private(set) var currentDate: Date
    @Published public private(set) var evaluations: [MarketEvaluation] = []
    @Published public private(set) var snapshotsByID: [InstrumentID: QuoteSnapshot] = [:]
    @Published public private(set) var intradayByID: [InstrumentID: IntradaySeries] = [:]

    @Published public var watchlistFilter: WatchlistFilterOption = .all
    @Published public var watchlistSort: WatchlistSortOption = .defaultOrder

    @Published public private(set) var isNetworkAvailable: Bool = true
    @Published public private(set) var isLowDataMode: Bool = false
    @Published public private(set) var isRefreshingQuotes: Bool = false
    @Published public private(set) var quoteConnectionState: QuoteConnectionState = .clockOnly
    @Published public private(set) var connectivityStatus: WatchConnectivityStatus = WatchConnectivityStatus()
    @Published public private(set) var reminderAuthState: ReminderAuthorizationState = .notDetermined
    @Published public private(set) var statusHint: String?
    @Published public private(set) var lastCalendarRefreshMessage: String?
    @Published public private(set) var complicationDiagnosticsText: String = "尚未检测表盘组件"
    @Published public private(set) var widgetExtensionHealthLines: [String] = []

    public let calendarRepository: CalendarRepository
    public let quoteCacheStore: QuoteCacheStore
    public let logger: DiagnosticLogger
    public let secretStore: any SecretStore
    public let reminderScheduler: MarketReminderScheduler

    private let clock: any ClockProtocol
    private let sessionEngine: SessionEngine
    private let pollingController: AdaptivePollingController
    private let configFileURL: URL
    private let providerFactory: @Sendable (UserConfig, any SecretStore) -> any QuoteProvider

    #if canImport(Network)
    private let networkObserver: NetworkPathObserver
    #endif
    #if canImport(WatchConnectivity)
    private let connectivityBridge: WatchConnectivityBridge
    #endif

    private var isSceneActive: Bool = false
    private let clockTickBox = TaskBox()
    private var activePollingGeneration: Int = 0
    private var activeDetailInstrumentID: InstrumentID?

    public init(
        calendarRepository: CalendarRepository? = nil,
        quoteCacheStore: QuoteCacheStore? = nil,
        logger: DiagnosticLogger? = nil,
        secretStore: any SecretStore = KeychainStore(),
        reminderScheduler: MarketReminderScheduler = MarketReminderScheduler(),
        clock: any ClockProtocol = SystemClock(),
        configFileURL: URL? = nil,
        providerFactory: (@Sendable (UserConfig, any SecretStore) -> any QuoteProvider)? = nil
    ) {
        let diagLogger = logger ?? DiagnosticLogger()
        let calRepo = calendarRepository ?? CalendarRepository(logger: diagLogger)
        let cacheStore = quoteCacheStore ?? QuoteCacheStore()
        let resolvedConfigURL = configFileURL ?? SharedContainerResolver.configFileURL()

        self.logger = diagLogger
        self.calendarRepository = calRepo
        self.quoteCacheStore = cacheStore
        self.secretStore = secretStore
        self.reminderScheduler = reminderScheduler
        self.clock = clock
        self.configFileURL = resolvedConfigURL
        self.sessionEngine = SessionEngine(repository: calRepo, clock: clock)
        self.pollingController = AdaptivePollingController(clock: clock)
        self.providerFactory = providerFactory ?? { cfg, store in
            QuoteProviderFactory.makeProvider(for: cfg, secretStore: store, urlSession: .shared)
        }

        let loadedConfig = Self.loadStoredConfig(from: resolvedConfigURL)
        self.config = loadedConfig
        self.currentDate = clock.now
        self.quoteConnectionState = loadedConfig.providerMode == .clockOnly ? .clockOnly : .idle

        #if canImport(Network)
        self.networkObserver = NetworkPathObserver()
        #endif
        #if canImport(WatchConnectivity)
        self.connectivityBridge = WatchConnectivityBridge()
        #endif

        loadCachedSnapshotsIntoMemory()
        refreshEvaluations(at: currentDate)
        startObservers()
        reloadWidgetsIfAvailable()
        refreshComplicationDiagnostics()

        diagLogger.info(category: "WatchAppState", "WatchAppState initialized offline-ready (mode=\(loadedConfig.providerMode.rawValue))")
    }

    deinit {
        clockTickBox.cancel()
        #if canImport(Network)
        networkObserver.stop()
        #endif
    }

    // MARK: - Derived Properties

    public var hasCalendarWarning: Bool {
        evaluations.contains { $0.calendarStale || $0.calendarExpiringSoon }
    }

    public var hasStaleCalendar: Bool {
        evaluations.contains { $0.calendarStale }
    }

    public var hasExpiringCalendar: Bool {
        evaluations.contains { !$0.calendarStale && $0.calendarExpiringSoon }
    }

    public var topBannerMessage: String? {
        if hasStaleCalendar {
            return "部分市场日历已过期，请更新日历"
        }
        if config.providerMode == .demoPreview {
            return "演示预览模式：行情均为模拟数据"
        }
        if let quoteBanner = quoteConnectionState.bannerText {
            return quoteBanner
        }
        if hasExpiringCalendar {
            return "内置交易日历即将到期，建议检查更新"
        }
        if let statusHint {
            return statusHint
        }
        return nil
    }

    public var relayEvaluations: [MarketEvaluation] {
        let base = evaluations.isEmpty
            ? sessionEngine.evaluateAll(
                marketIds: MarketID.allCases,
                at: currentDate,
                includeOvernight: config.usIncludeOvernight
            )
            : evaluations
        return sessionEngine.relaySorted(base, pinnedMarket: config.pinnedMarket)
    }

    public var allKnownInstruments: [InstrumentMetadata] {
        var result: [InstrumentMetadata] = []
        var seen = Set<InstrumentID>()
        for meta in DefaultCatalog.allInstruments {
            if seen.insert(meta.id).inserted {
                result.append(meta)
            }
        }
        for id in config.watchlist + config.indexList {
            if seen.insert(id).inserted {
                result.append(fallbackMetadata(for: id))
            }
        }
        return result
    }

    public var filteredSortedWatchlist: [InstrumentMetadata] {
        let baseIDs: [InstrumentID]
        switch watchlistFilter {
        case .all:
            baseIDs = config.watchlist
        case .market(let marketId):
            baseIDs = config.watchlist.filter { metadata(for: $0).marketId == marketId }
        case .group(let groupID):
            if let group = config.watchlistGroups.first(where: { $0.id == groupID }) {
                if let filterMarket = group.marketFilter, group.instrumentIDs.isEmpty {
                    baseIDs = config.watchlist.filter { metadata(for: $0).marketId == filterMarket }
                } else {
                    baseIDs = group.instrumentIDs
                }
            } else {
                baseIDs = config.watchlist
            }
        }

        let items = baseIDs.map { metadata(for: $0) }
        switch watchlistSort {
        case .defaultOrder:
            return items
        case .changePercentDesc:
            return items.enumerated().sorted { lhs, rhs in
                let lVal = snapshotsByID[lhs.element.id]?.changePercent
                let rVal = snapshotsByID[rhs.element.id]?.changePercent
                switch (lVal, rVal) {
                case (.some(let l), .some(let r)):
                    if l != r { return l > r }
                    return lhs.offset < rhs.offset
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                case (.none, .none):
                    return lhs.offset < rhs.offset
                }
            }.map(\.element)
        case .changePercentAsc:
            return items.enumerated().sorted { lhs, rhs in
                let lVal = snapshotsByID[lhs.element.id]?.changePercent
                let rVal = snapshotsByID[rhs.element.id]?.changePercent
                switch (lVal, rVal) {
                case (.some(let l), .some(let r)):
                    if l != r { return l < r }
                    return lhs.offset < rhs.offset
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                case (.none, .none):
                    return lhs.offset < rhs.offset
                }
            }.map(\.element)
        }
    }

    public func evaluation(for marketId: MarketID) -> MarketEvaluation? {
        if let existing = evaluations.first(where: { $0.marketId == marketId }) {
            return existing
        }
        return try? sessionEngine.evaluate(
            marketId: marketId,
            at: currentDate,
            includeOvernight: config.usIncludeOvernight
        )
    }

    public func calendar(for marketId: MarketID) -> MarketCalendarFile? {
        calendarRepository.loadedCalendar(for: marketId)
    }

    public func calendarSource(for marketId: MarketID) -> CalendarSource? {
        calendarRepository.source(for: marketId)
    }

    public func metadata(for id: InstrumentID) -> InstrumentMetadata {
        DefaultCatalog.metadata(for: id) ?? fallbackMetadata(for: id)
    }

    public func snapshot(for id: InstrumentID) -> QuoteSnapshot? {
        snapshotsByID[id]
    }

    public func intradaySeries(for id: InstrumentID) -> IntradaySeries? {
        if let cached = intradayByID[id] {
            return cached
        }
        if let disk = quoteCacheStore.intraday(for: id) {
            intradayByID[id] = disk
            return disk
        }
        return nil
    }

    public func isInWatchlist(_ id: InstrumentID) -> Bool {
        config.watchlist.contains(id)
    }

    public func toggleWatchlist(_ id: InstrumentID) {
        updateConfig { cfg in
            if let idx = cfg.watchlist.firstIndex(of: id) {
                cfg.watchlist.remove(at: idx)
            } else {
                cfg.watchlist.append(id)
            }
        }
    }

    // MARK: - Scene Lifecycle & Deep Links

    public func handleScenePhaseChange(_ newPhase: ScenePhase) {
        switch newPhase {
        case .active:
            isSceneActive = true
            refreshEvaluations(at: clock.now)
            refreshComplicationDiagnostics()
            Task { [weak self] in
                await self?.pollingController.refreshLowPowerStateFromSystem()
                await self?.refreshReminderAuthState()
            }
            startForegroundLoops()
        case .inactive, .background:
            isSceneActive = false
            activePollingGeneration += 1
            clockTickBox.cancel()
            isRefreshingQuotes = false
            Task { [pollingController] in
                await pollingController.enterBackground()
            }
        @unknown default:
            break
        }
    }

    public func handleDeepLink(_ route: DeepLinkRoute) {
        switch route {
        case .home:
            selectedTab = .relay
            relayPath = []
        case .watchlist:
            selectedTab = .watchlist
            watchlistPath = []
        case .settings:
            selectedTab = .settings
        case .market(let marketId):
            guard calendarRepository.loadedCalendar(for: marketId) != nil else {
                logger.warning(category: "DeepLink", "Unknown market in deep link: \(marketId.rawValue)")
                selectedTab = .relay
                relayPath = []
                return
            }
            selectedTab = .relay
            relayPath = [.market(marketId)]
        case .instrument(let instrumentID):
            let known = DefaultCatalog.metadata(for: instrumentID) != nil
                || config.watchlist.contains(instrumentID)
                || config.indexList.contains(instrumentID)
                || snapshotsByID[instrumentID] != nil
            guard known else {
                logger.warning(category: "DeepLink", "Invalid or unknown instrument in deep link: \(instrumentID.rawValue)")
                statusHint = "未找到对应标的，已返回首页"
                selectedTab = .relay
                relayPath = []
                return
            }
            selectedTab = .watchlist
            watchlistPath = [.instrument(instrumentID)]
        }
    }

    // MARK: - Evaluation & Polling

    public func refreshEvaluations(at date: Date? = nil) {
        let now = date ?? clock.now
        currentDate = now
        let targetMarkets = config.selectedMarkets.isEmpty ? MarketID.allCases : config.selectedMarkets
        evaluations = sessionEngine.evaluateAll(
            marketIds: targetMarkets,
            at: now,
            includeOvernight: config.usIncludeOvernight
        )
        reconcileSnapshotFreshness(now: now)
    }

    public func refreshQuotesManually(forFocusInstrument focusID: InstrumentID? = nil) async {
        if let focusID {
            activeDetailInstrumentID = focusID
        }
        guard config.providerMode != .clockOnly else {
            refreshEvaluations(at: clock.now)
            quoteConnectionState = .clockOnly
            statusHint = "纯时钟模式已更新时间节点"
            return
        }

        let allowed = await pollingController.tryConsumeManualRefresh()
        guard allowed else {
            statusHint = "刷新过于频繁，请稍后再试"
            return
        }

        statusHint = nil
        isRefreshingQuotes = true
        defer { isRefreshingQuotes = false }

        let outcome = await performQuoteFetch(focusInstrumentID: focusID)
        switch outcome {
        case .success(let anyActive):
            await pollingController.recordSuccess()
            _ = anyActive
        case .failed(let retryAfter):
            await pollingController.recordFailure(retryAfterSeconds: retryAfter)
        case .stop:
            break
        }
    }

    public func setActiveDetailInstrument(_ id: InstrumentID?) {
        activeDetailInstrumentID = id
        guard let id else { return }
        if config.providerMode != .clockOnly {
            Task { [weak self] in
                await self?.fetchIntradayIfNeeded(for: id)
            }
        }
    }

    private func startForegroundLoops() {
        guard isSceneActive else { return }

        let task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isSceneActive else { break }
                let now = self.clock.now
                self.refreshEvaluations(at: now)
                let sleepSeconds = self.nextClockTickDelay(from: now)
                let ns = UInt64(max(1.0, sleepSeconds) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: ns)
            }
        }
        clockTickBox.replace(with: task)

        restartQuotePollingIfNeeded()
    }

    private func restartQuotePollingIfNeeded() {
        activePollingGeneration += 1
        let generation = activePollingGeneration

        guard isSceneActive else { return }
        if config.providerMode == .clockOnly {
            quoteConnectionState = .clockOnly
            Task { [pollingController] in
                await pollingController.stop()
            }
            return
        }

        if config.providerMode != .demoPreview && !isNetworkAvailable {
            quoteConnectionState = .offline
        }

        Task { [weak self] in
            guard let self else { return }
            await self.pollingController.startPolling { [weak self] in
                guard let self else { return .stop }
                return await self.runPollingStep(expectedGeneration: generation)
            }
        }
    }

    private func runPollingStep(expectedGeneration: Int) async -> PollingStepOutcome {
        guard isSceneActive, activePollingGeneration == expectedGeneration else {
            return .stop
        }
        return await performQuoteFetch(focusInstrumentID: activeDetailInstrumentID)
    }

    private func performQuoteFetch(focusInstrumentID: InstrumentID?) async -> PollingStepOutcome {
        let now = clock.now
        refreshEvaluations(at: now)

        guard config.providerMode != .clockOnly else {
            quoteConnectionState = .clockOnly
            return .stop
        }

        if config.providerMode != .demoPreview && !isNetworkAvailable {
            quoteConnectionState = .offline
            reconcileSnapshotFreshness(now: now)
            return .failed(retryAfterSeconds: nil)
        }

        if config.providerMode == .serverBridge {
            let trimmedURL = config.serverBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmedURL.isEmpty, URL(string: trimmedURL) != nil else {
                quoteConnectionState = .configurationMissing("未配置服务端地址，请在设置或 iPhone 端配置")
                return .stop
            }
        }

        let provider = providerFactory(config, secretStore)
        let tracked = trackedMetadataList()
        guard !tracked.isEmpty else {
            return .success(anyMarketActive: evaluations.contains { $0.status.isTradingActive })
        }

        if snapshotsByID.isEmpty {
            quoteConnectionState = .loading
        }

        do {
            let fetched = try await provider.fetchQuotes(for: tracked, clock: clock)
            let metadataMap = Dictionary(uniqueKeysWithValues: tracked.map { ($0.id, $0) })
            quoteCacheStore.upsert(fetched, metadataByID: metadataMap)
            loadCachedSnapshotsIntoMemory()
            reconcileSnapshotFreshness(now: clock.now)

            if let focusID = focusInstrumentID {
                await fetchIntradayIfNeeded(for: focusID, provider: provider)
            }

            quoteConnectionState = .ok(updatedAt: clock.now)
            let anyActive = evaluations.contains { $0.status.isTradingActive }
            reloadWidgetsIfAvailable()
            return .success(anyMarketActive: anyActive)
        } catch let error as QuoteProviderError {
            return handleProviderError(error, now: clock.now)
        } catch {
            logger.error(category: "QuoteFetch", "Unexpected fetch error: \(error.localizedDescription)")
            quoteConnectionState = .error(error.localizedDescription)
            reconcileSnapshotFreshness(now: clock.now)
            return .failed(retryAfterSeconds: nil)
        }
    }

    private func fetchIntradayIfNeeded(for instrumentID: InstrumentID, provider: (any QuoteProvider)? = nil) async {
        guard config.providerMode != .clockOnly else { return }
        if config.providerMode != .demoPreview && !isNetworkAvailable { return }

        let activeProvider = provider ?? providerFactory(config, secretStore)
        let meta = metadata(for: instrumentID)
        do {
            if let series = try await activeProvider.fetchIntraday(for: meta, clock: clock) {
                quoteCacheStore.saveIntraday(series)
                intradayByID[instrumentID] = series
            }
        } catch {
            logger.debug(category: "Intraday", "Intraday unavailable for \(instrumentID.rawValue): \(error)")
        }
    }

    private func handleProviderError(_ error: QuoteProviderError, now: Date) -> PollingStepOutcome {
        reconcileSnapshotFreshness(now: now)
        let anyActive = evaluations.contains { $0.status.isTradingActive }

        switch error {
        case .notModified:
            quoteConnectionState = .ok(updatedAt: now)
            return .success(anyMarketActive: anyActive)
        case .rateLimited(let retryAfter):
            logger.warning(category: "QuoteFetch", "Rate limited (429), retryAfter=\(retryAfter ?? -1)")
            quoteConnectionState = .rateLimited(retryAfterSeconds: retryAfter)
            return .failed(retryAfterSeconds: retryAfter)
        case .serviceUnavailable(let retryAfter):
            quoteConnectionState = .error("服务繁忙(503)")
            return .failed(retryAfterSeconds: retryAfter)
        case .missingCredentials:
            quoteConnectionState = .configurationMissing("未配置 API 凭证，可在设置或 iPhone 端配置")
            return .stop
        case .unauthorized, .forbidden:
            quoteConnectionState = .error("鉴权失败，请检查凭证")
            return .stop
        case .invalidConfiguration(let detail):
            quoteConnectionState = .configurationMissing(detail)
            return .stop
        case .networkError(let detail):
            logger.warning(category: "QuoteFetch", "Network error: \(detail)")
            quoteConnectionState = isNetworkAvailable ? .error("网络超时") : .offline
            return .failed(retryAfterSeconds: nil)
        case .invalidResponse(let detail):
            quoteConnectionState = .error(detail)
            return .failed(retryAfterSeconds: nil)
        case .notFound:
            quoteConnectionState = .error("接口未找到(404)")
            return .failed(retryAfterSeconds: nil)
        }
    }

    private func nextClockTickDelay(from now: Date) -> TimeInterval {
        let epochSeconds = now.timeIntervalSince1970
        let secondsToNextMinute = 60.0 - epochSeconds.truncatingRemainder(dividingBy: 60.0)
        var minDelay = max(1.0, secondsToNextMinute + 0.05)

        for eval in evaluations {
            if let target = eval.primaryCountdownTarget {
                let delta = target.timeIntervalSince(now)
                if delta > 0 && delta < minDelay {
                    minDelay = max(1.0, delta + 0.1)
                }
            }
        }
        return min(60.0, minDelay)
    }

    private func trackedMetadataList() -> [InstrumentMetadata] {
        var result: [InstrumentMetadata] = []
        var seen = Set<InstrumentID>()
        let orderedIDs = config.complicationStocks + config.watchlist + config.indexList + DefaultCatalog.defaultIndices.map(\.id)
        for id in orderedIDs where seen.insert(id).inserted {
            result.append(metadata(for: id))
        }
        return result
    }

    private func loadCachedSnapshotsIntoMemory() {
        let cached = quoteCacheStore.allSnapshots()
        var map: [InstrumentID: QuoteSnapshot] = [:]
        for item in cached {
            map[item.instrumentID] = item
        }
        snapshotsByID = map
    }

    private func reconcileSnapshotFreshness(now: Date) {
        guard !snapshotsByID.isEmpty else { return }
        let evalByMarket = Dictionary(uniqueKeysWithValues: evaluations.map { ($0.marketId, $0) })
        var updated: [InstrumentID: QuoteSnapshot] = [:]
        updated.reserveCapacity(snapshotsByID.count)

        for (id, snapshot) in snapshotsByID {
            let marketId = metadata(for: id).marketId
            let status = evalByMarket[marketId]?.status ?? .unknown
            var adjusted = QuoteSanitizer.markStaleIfNeeded(snapshot, marketStatus: status, now: now)
            if config.providerMode == .clockOnly && adjusted.quality == .realtime {
                adjusted = adjusted.withQuality(.stale)
            }
            updated[id] = adjusted
        }
        snapshotsByID = updated
    }

    // MARK: - Settings & Sync Mutations

    public func setPinnedMarket(_ marketId: MarketID?) {
        updateConfig { $0.pinnedMarket = marketId }
    }

    public func setColorConvention(_ convention: ColorConvention) {
        updateConfig { $0.colorConvention = convention }
    }

    public func setDisplayTimezone(_ mode: TimezoneDisplayMode) {
        updateConfig { $0.displayTimezone = mode }
    }

    public func setShowPrice(_ show: Bool) {
        updateConfig { $0.showPrice = show }
    }

    public func setShowSeconds(_ show: Bool) {
        updateConfig { $0.showSeconds = show }
    }

    public func setCompactWatchLayout(_ compact: Bool) {
        updateConfig { $0.compactWatchLayout = compact }
    }

    public func setUSIncludeOvernight(_ include: Bool) {
        updateConfig { $0.usIncludeOvernight = include }
    }

    public func setComplicationMarket(_ marketId: MarketID) {
        updateConfig { $0.complicationMarket = marketId }
    }

    public func setComplicationStockCount(_ count: Int) {
        let clamped = max(0, min(2, count))
        updateConfig { $0.complicationStockCount = clamped }
    }

    public func setComplicationStocks(_ stocks: [InstrumentID]) {
        updateConfig { $0.complicationStocks = Array(stocks.prefix(2)) }
    }

    public func setComplicationStock(at slotIndex: Int, to instrumentID: InstrumentID) {
        let clampedIndex = max(0, min(1, slotIndex))
        let candidates = allKnownInstruments.map(\.id)
        updateConfig { cfg in
            var slots = cfg.complicationStocks
            for fallback in candidates where slots.count < 2 {
                if !slots.contains(fallback) {
                    slots.append(fallback)
                }
            }
            if slots.count <= clampedIndex {
                slots.append(instrumentID)
            } else {
                let previous = slots[clampedIndex]
                let otherIndex = clampedIndex == 0 ? 1 : 0
                if slots.indices.contains(otherIndex), slots[otherIndex] == instrumentID {
                    slots[otherIndex] = previous
                }
                slots[clampedIndex] = instrumentID
            }
            cfg.complicationStocks = Array(slots.prefix(2))
        }
    }

    public func setComplicationChangeFormat(_ format: ChangeDisplayFormat) {
        updateConfig { $0.complicationChangeFormat = format }
    }

    public func setComplicationShowExchangeTime(_ show: Bool) {
        updateConfig { $0.complicationShowExchangeTime = show }
    }

    public func setComplicationStyle(_ style: ComplicationStyle) {
        updateConfig { $0.complicationStyle = style }
    }

    public func reloadWidgetsNow() {
        reloadWidgetsIfAvailable()
        refreshComplicationDiagnostics()
        statusHint = "已请求系统刷新表盘组件"
    }

    public func refreshComplicationDiagnostics() {
        widgetExtensionHealthLines = Self.inspectLocalWidgetExtensionHealth()

        #if canImport(WidgetKit)
        WidgetCenter.shared.getCurrentConfigurations { [weak self] result in
            let summary: String
            switch result {
            case .success(let infos):
                if infos.isEmpty {
                    summary = "当前表盘活跃组件：0 个（添加到表盘后会显示在此处）"
                } else {
                    var counts: [String: Int] = [:]
                    for info in infos {
                        counts[info.kind, default: 0] += 1
                    }
                    let details = counts.keys.sorted().map { kind in
                        "\(Self.widgetKindDisplayName(kind))×\(counts[kind] ?? 1)"
                    }.joined(separator: "、")
                    summary = "已激活 \(infos.count) 个表盘组件：\(details)"
                }
            case .failure(let error):
                summary = "表盘组件查询异常：\(error.localizedDescription)"
            }
            Task { @MainActor [weak self] in
                self?.complicationDiagnosticsText = summary
            }
        }
        #else
        complicationDiagnosticsText = "当前环境不支持 WidgetKit"
        #endif
    }

    public func setLowDataModeAware(_ aware: Bool) {
        updateConfig { $0.lowDataModeAware = aware }
        Task { [weak self] in
            guard let self else { return }
            await self.pollingController.setLowDataMode(aware && self.isLowDataMode)
        }
    }

    public func setProviderMode(_ mode: ProviderMode) {
        updateConfig { $0.providerMode = mode }
        statusHint = nil
        restartQuotePollingIfNeeded()
    }

    public func setServerBaseURL(_ rawURL: String) {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        updateConfig { $0.serverBaseURL = trimmed.isEmpty ? nil : trimmed }
        if config.providerMode == .serverBridge {
            restartQuotePollingIfNeeded()
        }
    }

    public func setRemindersEnabled(_ enabled: Bool) async {
        if !enabled {
            updateConfig { $0.remindersEnabled = false }
            do {
                _ = try await reminderScheduler.syncReminders(config: config, engine: sessionEngine, now: clock.now)
                statusHint = "已关闭并清空待发提醒"
            } catch {
                logger.warning(category: "Reminders", "Failed clearing reminders: \(error)")
            }
            return
        }

        do {
            let granted = try await reminderScheduler.requestAuthorizationForOptIn()
            await refreshReminderAuthState()
            if granted {
                updateConfig { cfg in
                    cfg.remindersEnabled = true
                    if cfg.reminderRules.isEmpty {
                        let markets = cfg.selectedMarkets.isEmpty ? MarketID.allCases : cfg.selectedMarkets
                        cfg.reminderRules = markets.map { market in
                            ReminderRule(
                                id: "default:\(market.rawValue)",
                                marketId: market,
                                minutesBeforeOpen: 15,
                                notifyOnOpen: true,
                                notifyOnClose: false,
                                enabled: market == (cfg.pinnedMarket ?? .xnas) || market == .xshg
                            )
                        }
                    }
                }
                let planned = try await reminderScheduler.syncReminders(config: config, engine: sessionEngine, now: clock.now)
                statusHint = "已启用市场提醒（已调度 \(planned.count) 条）"
            } else {
                updateConfig { $0.remindersEnabled = false }
                statusHint = "系统通知权限未授权"
            }
        } catch {
            updateConfig { $0.remindersEnabled = false }
            statusHint = "提醒授权失败：\(error.localizedDescription)"
        }
    }

    public func toggleReminderRule(for marketId: MarketID) async {
        updateConfig { cfg in
            if let idx = cfg.reminderRules.firstIndex(where: { $0.marketId == marketId }) {
                cfg.reminderRules[idx].enabled.toggle()
            } else {
                cfg.reminderRules.append(
                    ReminderRule(
                        id: "default:\(marketId.rawValue)",
                        marketId: marketId,
                        minutesBeforeOpen: 15,
                        notifyOnOpen: true,
                        notifyOnClose: false,
                        enabled: true
                    )
                )
            }
        }
        if config.remindersEnabled {
            _ = try? await reminderScheduler.syncReminders(config: config, engine: sessionEngine, now: clock.now)
        }
    }

    public func syncCurrentConfigToPhone() {
        sendConfigToCompanion(config, includeTransferUserInfo: true)
        statusHint = "已向 iPhone 发送配置 (rev \(config.revision))"
    }

    public func saveSecret(_ value: String, for key: KeychainKey) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if trimmed.isEmpty {
                try secretStore.delete(for: key)
                statusHint = "已清除本地凭证"
            } else {
                try secretStore.save(trimmed, for: key)
                statusHint = "凭证已安全存入 Keychain"
            }
            if config.providerMode != .clockOnly {
                restartQuotePollingIfNeeded()
            }
        } catch {
            statusHint = "凭证保存失败"
            logger.error(category: "Keychain", "Failed saving key \(key.rawValue): \(error)")
        }
    }

    public func hasSecret(for key: KeychainKey) -> Bool {
        guard let value = try? secretStore.load(for: key) else { return false }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func refreshCalendarsFromServer() async {
        guard let rawURL = config.serverBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawURL.isEmpty,
              let baseURL = URL(string: rawURL) else {
            lastCalendarRefreshMessage = "未配置服务端地址，当前使用内置日历"
            return
        }

        let token = try? secretStore.load(for: .serverToken)
        var updatedCount = 0
        var errorCount = 0

        for market in MarketID.allCases {
            do {
                let res = try await calendarRepository.refreshCalendar(
                    for: market,
                    serverBaseURL: baseURL,
                    authToken: token,
                    timeoutInterval: 8.0
                )
                if res.updated {
                    updatedCount += 1
                }
            } catch {
                errorCount += 1
                logger.warning(category: "CalendarRefresh", "Failed \(market.rawValue): \(error)")
            }
        }

        refreshEvaluations(at: clock.now)
        reloadWidgetsIfAvailable()
        if config.remindersEnabled {
            _ = try? await reminderScheduler.syncReminders(config: config, engine: sessionEngine, now: clock.now)
        }

        if errorCount == 0 {
            lastCalendarRefreshMessage = updatedCount > 0 ? "已更新 \(updatedCount) 个市场日历" : "日历已是最新"
        } else {
            lastCalendarRefreshMessage = "更新完成：\(updatedCount) 个更新，\(errorCount) 个保留现有"
        }
    }

    public func clearQuoteCache() {
        quoteCacheStore.clearAll()
        snapshotsByID.removeAll()
        intradayByID.removeAll()
        logger.info(category: "Cache", "Cleared local Watch quote cache")
        statusHint = "已清除本地行情缓存"
        reloadWidgetsIfAvailable()
    }

    public func exportDiagnosticLogText() -> String {
        let formatter = ISO8601DateFormatter()
        let headerLines = [
            "MarketWrist Watch Diagnostics",
            "generatedAt: \(formatter.string(from: clock.now))",
            "providerMode: \(config.providerMode.rawValue)",
            "configRevision: \(config.revision)",
            "usIncludeOvernight: \(config.usIncludeOvernight)",
            "complicationDiagnostics: \(complicationDiagnosticsText)",
            "widgetExtensionHealth: \(widgetExtensionHealthLines.joined(separator: " | "))",
            "networkAvailable: \(isNetworkAvailable)",
            "lowDataMode: \(isLowDataMode)",
            "cacheBytes: \(quoteCacheStore.currentDiskUsageBytes())",
            "---"
        ]
        let logBody = logger.exportSanitizedText()
        if logBody.isEmpty {
            return (headerLines + ["(暂无日志记录)"]).joined(separator: "\n")
        }
        return (headerLines + [logBody]).joined(separator: "\n")
    }

    public func refreshReminderAuthState() async {
        reminderAuthState = await reminderScheduler.authorizationStateForUI()
    }

    private func updateConfig(_ mutate: (inout UserConfig) -> Void) {
        var next = config
        mutate(&next)
        next.revision = max(1, config.revision + 1)
        next.originDevice = "watchOS"
        next.updatedAt = clock.now
        next = ConfigMerger.migrateIfNeeded(next)

        config = next
        Self.persistConfig(next, to: configFileURL, logger: logger)
        refreshEvaluations(at: clock.now)
        sendConfigToCompanion(next, includeTransferUserInfo: true)
        reloadWidgetsIfAvailable()
    }

    private func applyRemoteConfig(_ remote: UserConfig, sourceLabel: String) {
        let previousProvider = config.providerMode
        let previousReminders = config.remindersEnabled
        let previousRules = config.reminderRules

        let merged = ConfigMerger.merge(local: config, remote: remote)
        guard merged != config else {
            connectivityStatus.lastSyncedAt = clock.now
            connectivityStatus.lastSyncNote = "\(sourceLabel) 已是最新 (rev \(merged.revision))"
            return
        }

        config = merged
        Self.persistConfig(merged, to: configFileURL, logger: logger)
        connectivityStatus.lastSyncedAt = clock.now
        connectivityStatus.lastSyncNote = "已合并 \(sourceLabel) 配置 (rev \(merged.revision))"
        refreshEvaluations(at: clock.now)
        reloadWidgetsIfAvailable()

        if merged.providerMode != previousProvider {
            restartQuotePollingIfNeeded()
        }
        if merged.remindersEnabled != previousReminders || merged.reminderRules != previousRules {
            Task { [weak self] in
                guard let self else { return }
                _ = try? await self.reminderScheduler.syncReminders(config: merged, engine: self.sessionEngine, now: self.clock.now)
            }
        }
    }

    // MARK: - Observers & Storage Helpers

    private func startObservers() {
        #if canImport(Network)
        networkObserver.start { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.handleNetworkSnapshot(snapshot)
            }
        }
        #endif

        #if canImport(WatchConnectivity)
        connectivityBridge.configure(
            onRemoteConfigReceived: { [weak self] remoteConfig, sourceLabel in
                Task { @MainActor [weak self] in
                    self?.applyRemoteConfig(remoteConfig, sourceLabel: sourceLabel)
                }
            },
            onStatusChanged: { [weak self] status in
                Task { @MainActor [weak self] in
                    self?.connectivityStatus.phase = status.phase
                    if let note = status.lastSyncNote {
                        self?.connectivityStatus.lastSyncNote = note
                    }
                }
            }
        )
        connectivityBridge.activate()
        #else
        connectivityStatus = WatchConnectivityStatus(phase: .unsupported)
        #endif

        Task { [weak self] in
            await self?.refreshReminderAuthState()
        }
    }

    #if canImport(Network)
    private func handleNetworkSnapshot(_ snapshot: NetworkPathObserver.Snapshot) {
        let wasAvailable = isNetworkAvailable
        isNetworkAvailable = snapshot.isSatisfied
        isLowDataMode = snapshot.isConstrained

        Task { [weak self] in
            guard let self else { return }
            await self.pollingController.setNetworkAvailable(snapshot.isSatisfied)
            await self.pollingController.setLowDataMode(self.config.lowDataModeAware && snapshot.isConstrained)
        }

        if !snapshot.isSatisfied && config.providerMode != .clockOnly && config.providerMode != .demoPreview {
            quoteConnectionState = .offline
        } else if !wasAvailable && snapshot.isSatisfied && isSceneActive && config.providerMode != .clockOnly {
            restartQuotePollingIfNeeded()
        }
    }
    #endif

    private func sendConfigToCompanion(_ cfg: UserConfig, includeTransferUserInfo: Bool) {
        #if canImport(WatchConnectivity)
        connectivityBridge.sendConfig(cfg, useTransferUserInfo: includeTransferUserInfo)
        #endif
    }

    private func reloadWidgetsIfAvailable() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #if os(watchOS)
        WidgetCenter.shared.invalidateConfigurationRecommendations()
        #endif
        #endif
    }

    private static func widgetKindDisplayName(_ kind: String) -> String {
        switch kind {
        case "MarketClockQuick": return "股市圆环与自选"
        case "MarketSplitDashboard": return "左时钟右自选"
        case "MarketCountdown": return "美股全时段时钟"
        case "IndexChange": return "指数与个股涨跌"
        case "WatchlistSummary": return "全球市场与自选摘要"
        default: return kind
        }
    }

    private static func inspectLocalWidgetExtensionHealth() -> [String] {
        let fm = FileManager.default
        let shortVer = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "?"
        let buildVer = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "?"
        let container = SharedContainerResolver.resolveContainer()
        let groupLabel = container.isAppGroup ? "AppGroup共享" : "独立沙箱"

        var lines: [String] = [
            "版本：v\(shortVer) (\(buildVer)) · \(groupLabel)"
        ]

        guard let plugInsURL = Bundle.main.builtInPlugInsURL else {
            lines.append("扩展目录：Bundle.builtInPlugInsURL 不可用")
            return lines
        }

        let entries = (try? fm.contentsOfDirectory(
            at: plugInsURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        let appexList = entries.filter { $0.pathExtension.lowercased() == "appex" }
        guard let extURL = appexList.first(where: { $0.lastPathComponent == "MarketWristWatchWidgets.appex" }) ?? appexList.first else {
            lines.append("扩展包：缺失（PlugIns 下无 .appex）")
            return lines
        }

        let plistURL = extURL.appendingPathComponent("Info.plist")
        let plistDict = (NSDictionary(contentsOf: plistURL) as? [String: Any]) ?? [:]
        let watchID = Bundle.main.bundleIdentifier ?? ""
        let extID = (plistDict["CFBundleIdentifier"] as? String) ?? ""
        let idAligned = !watchID.isEmpty && extID.hasPrefix(watchID + ".")
        let extPoint = ((plistDict["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String) ?? "(空)"
        let execName = (plistDict["CFBundleExecutable"] as? String) ?? "MarketWristWatchWidgets"

        let execURL = extURL.appendingPathComponent(execName)
        let execExists = fm.fileExists(atPath: execURL.path)
        let execRunnable = fm.isExecutableFile(atPath: execURL.path)
        let provURL = extURL.appendingPathComponent("embedded.mobileprovision")
        let provAttrs = try? fm.attributesOfItem(atPath: provURL.path)
        let provSize = (provAttrs?[.size] as? NSNumber)?.intValue ?? 0
        let sigURL = extURL.appendingPathComponent("_CodeSignature/CodeResources")
        let sigExists = fm.fileExists(atPath: sigURL.path)
        let calDir = extURL.appendingPathComponent("Calendars")
        let calCount = ((try? fm.contentsOfDirectory(atPath: calDir.path)) ?? [])
            .filter { $0.hasSuffix(".json") }
            .count
        let hasIntentMeta = fm.fileExists(atPath: extURL.appendingPathComponent("Metadata.appintents").path)

        let extPointLabel = (extPoint == "com.apple.widgetkit-extension") ? "widgetkit 正常" : extPoint
        let execStatus = execExists ? (execRunnable ? "可执行" : "无执行权限") : "缺失"
        let provStatus = provSize > 0 ? "有(\(max(1, provSize / 1024))KB)" : "缺失"

        lines.append("扩展包：存在 · ID层级\(idAligned ? "正常" : "异常")")
        lines.append("扩展点：\(extPointLabel)")
        lines.append("程序：\(execStatus) · 描述文件：\(provStatus)")
        lines.append("签名：\(sigExists ? "有" : "缺失") · 日历：\(calCount)/5 · Intent：\(hasIntentMeta ? "有" : "无")")
        return lines
    }

    private func fallbackMetadata(for id: InstrumentID) -> InstrumentMetadata {
        let marketId = id.marketId ?? .xnas
        return InstrumentMetadata(
            id: id,
            displayNameZh: id.symbol,
            displayNameEn: id.symbol,
            marketId: marketId,
            currency: marketId.defaultCurrency,
            isIndex: id.type == .index
        )
    }

    private static func loadStoredConfig(from url: URL) -> UserConfig {
        guard let data = try? Data(contentsOf: url) else {
            return .default
        }
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601
        if let decoded = try? isoDecoder.decode(UserConfig.self, from: data) {
            return ConfigMerger.migrateIfNeeded(decoded)
        }
        if let decoded = try? JSONDecoder().decode(UserConfig.self, from: data) {
            return ConfigMerger.migrateIfNeeded(decoded)
        }
        return .default
    }

    private static func persistConfig(_ config: UserConfig, to url: URL, logger: DiagnosticLogger) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        do {
            let parent = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let data = try encoder.encode(config)
            try data.write(to: url, options: [.atomic])
        } catch {
            logger.error(category: "ConfigPersistence", "Failed saving config: \(error.localizedDescription)")
        }
    }
}

private extension MarketReminderScheduler {
    func authorizationStateForUI() async -> ReminderAuthorizationState {
        await SystemReminderNotificationClient().authorizationState()
    }
}

private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    func replace(with newTask: Task<Void, Never>?) {
        lock.lock()
        let old = task
        task = newTask
        lock.unlock()
        old?.cancel()
    }

    func cancel() {
        replace(with: nil)
    }
}

// MARK: - WatchConnectivity Bridge

#if canImport(WatchConnectivity)
private final class WatchConnectivityBridge: NSObject, WCSessionDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var onRemoteConfigReceived: (@Sendable (UserConfig, String) -> Void)?
    private var onStatusChanged: (@Sendable (WatchConnectivityStatus) -> Void)?

    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        return enc
    }()

    func configure(
        onRemoteConfigReceived: @escaping @Sendable (UserConfig, String) -> Void,
        onStatusChanged: @escaping @Sendable (WatchConnectivityStatus) -> Void
    ) {
        lock.lock()
        self.onRemoteConfigReceived = onRemoteConfigReceived
        self.onStatusChanged = onStatusChanged
        lock.unlock()
    }

    private func notifyRemoteConfig(_ config: UserConfig, source: String) {
        lock.lock()
        let callback = onRemoteConfigReceived
        lock.unlock()
        callback?(config, source)
    }

    private func notifyStatus(_ status: WatchConnectivityStatus) {
        lock.lock()
        let callback = onStatusChanged
        lock.unlock()
        callback?(status)
    }

    func activate() {
        guard WCSession.isSupported() else {
            notifyStatus(WatchConnectivityStatus(phase: .unsupported))
            return
        }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    func sendConfig(_ config: UserConfig, useTransferUserInfo: Bool) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        guard let data = try? encoder.encode(config) else { return }

        let payload: [String: Any] = [
            "userConfigData": data,
            "schemaVersion": config.schemaVersion,
            "revision": config.revision,
            "originDevice": config.originDevice,
            "sentAt": ISO8601DateFormatter().string(from: Date())
        ]

        try? session.updateApplicationContext(payload)
        if useTransferUserInfo {
            session.transferUserInfo(payload)
        }
    }

    func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        if let error {
            notifyStatus(WatchConnectivityStatus(phase: .failed(error.localizedDescription)))
            return
        }

        let status: WatchConnectivityStatus
        switch activationState {
        case .activated:
            #if os(watchOS)
            let companionInstalled = session.isCompanionAppInstalled
            #else
            let companionInstalled = true
            #endif
            status = WatchConnectivityStatus(
                phase: .activated(reachable: session.isReachable, companionInstalled: companionInstalled)
            )
        case .inactive, .notActivated:
            status = WatchConnectivityStatus(phase: .inactive)
        @unknown default:
            status = WatchConnectivityStatus(phase: .inactive)
        }
        notifyStatus(status)

        if activationState == .activated,
           !session.receivedApplicationContext.isEmpty,
           let parsed = Self.decodeConfig(from: session.receivedApplicationContext) {
            notifyRemoteConfig(parsed, source: "iPhone Context")
        }
    }

    #if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }
    #endif

    func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.activationState == .activated else { return }
        #if os(watchOS)
        let companionInstalled = session.isCompanionAppInstalled
        #else
        let companionInstalled = true
        #endif
        notifyStatus(
            WatchConnectivityStatus(
                phase: .activated(reachable: session.isReachable, companionInstalled: companionInstalled)
            )
        )
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        if let parsed = Self.decodeConfig(from: applicationContext) {
            notifyRemoteConfig(parsed, source: "iPhone Context")
        }
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        if let parsed = Self.decodeConfig(from: userInfo) {
            notifyRemoteConfig(parsed, source: "iPhone UserInfo")
        }
    }

    private static func decodeConfig(from dictionary: [String: Any]) -> UserConfig? {
        let candidateData: Data?
        if let rawData = dictionary["userConfigData"] as? Data {
            candidateData = rawData
        } else if let rawData = dictionary["userConfig"] as? Data {
            candidateData = rawData
        } else if let rawData = dictionary["config"] as? Data {
            candidateData = rawData
        } else if let jsonStr = (dictionary["userConfigJSON"] as? String) ?? (dictionary["userConfig"] as? String),
                  let data = jsonStr.data(using: .utf8) {
            candidateData = data
        } else if let nested = (dictionary["userConfig"] as? [String: Any]) ?? (dictionary["config"] as? [String: Any]),
                  JSONSerialization.isValidJSONObject(nested) {
            candidateData = try? JSONSerialization.data(withJSONObject: nested)
        } else if dictionary["selectedMarkets"] != nil,
                  JSONSerialization.isValidJSONObject(dictionary) {
            candidateData = try? JSONSerialization.data(withJSONObject: dictionary)
        } else {
            candidateData = nil
        }

        guard let data = candidateData else { return nil }

        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601
        if let config = try? isoDecoder.decode(UserConfig.self, from: data) {
            return config
        }
        return try? JSONDecoder().decode(UserConfig.self, from: data)
    }
}
#endif
