import Foundation
import MarketCore
import SwiftUI
import WidgetKit

// MARK: - Timeline Entries

@available(watchOS 10.0, iOS 17.0, *)
public struct MarketCountdownEntry: TimelineEntry {
    public let date: Date
    public let evaluation: MarketEvaluation
    public let primaryIndex: InstrumentMetadata?
    public let primarySnapshot: QuoteSnapshot?
    public let showPrimaryIndex: Bool
    public let trackedStocks: [WatchlistSummaryEntry.ItemSummary]
    public let changeFormat: ChangeDisplayFormat
    public let showExchangeLocalTime: Bool
    public let config: UserConfig
    public let relevance: TimelineEntryRelevance?

    public init(
        date: Date,
        evaluation: MarketEvaluation,
        primaryIndex: InstrumentMetadata?,
        primarySnapshot: QuoteSnapshot?,
        showPrimaryIndex: Bool,
        trackedStocks: [WatchlistSummaryEntry.ItemSummary] = [],
        changeFormat: ChangeDisplayFormat = .percent,
        showExchangeLocalTime: Bool = true,
        config: UserConfig,
        relevance: TimelineEntryRelevance?
    ) {
        self.date = date
        self.evaluation = evaluation
        self.primaryIndex = primaryIndex
        self.primarySnapshot = primarySnapshot
        self.showPrimaryIndex = showPrimaryIndex
        self.trackedStocks = trackedStocks
        self.changeFormat = changeFormat
        self.showExchangeLocalTime = showExchangeLocalTime
        self.config = config
        self.relevance = relevance
    }

    public var deepLinkURL: URL {
        DeepLinkRoute.market(evaluation.marketId).url
    }
}

@available(watchOS 10.0, iOS 17.0, *)
public struct IndexChangeEntry: TimelineEntry {
    public let date: Date
    public let metadata: InstrumentMetadata
    public let evaluation: MarketEvaluation
    public let snapshot: QuoteSnapshot?
    public let changeFormat: ChangeDisplayFormat
    public let showExchangeLocalTime: Bool
    public let config: UserConfig
    public let relevance: TimelineEntryRelevance?

    public init(
        date: Date,
        metadata: InstrumentMetadata,
        evaluation: MarketEvaluation,
        snapshot: QuoteSnapshot?,
        changeFormat: ChangeDisplayFormat = .percent,
        showExchangeLocalTime: Bool = true,
        config: UserConfig,
        relevance: TimelineEntryRelevance?
    ) {
        self.date = date
        self.metadata = metadata
        self.evaluation = evaluation
        self.snapshot = snapshot
        self.changeFormat = changeFormat
        self.showExchangeLocalTime = showExchangeLocalTime
        self.config = config
        self.relevance = relevance
    }

    public var deepLinkURL: URL {
        DeepLinkRoute.instrument(metadata.id).url
    }
}

@available(watchOS 10.0, iOS 17.0, *)
public struct WatchlistSummaryEntry: TimelineEntry {
    public struct ItemSummary: Sendable, Hashable, Identifiable {
        public let metadata: InstrumentMetadata
        public let snapshot: QuoteSnapshot?
        public var id: InstrumentID { metadata.id }

        public init(metadata: InstrumentMetadata, snapshot: QuoteSnapshot?) {
            self.metadata = metadata
            self.snapshot = snapshot
        }
    }

    public let date: Date
    public let relayEvaluations: [MarketEvaluation]
    public let items: [ItemSummary]
    public let filterMarket: MarketID?
    public let changeFormat: ChangeDisplayFormat
    public let showExchangeLocalTime: Bool
    public let config: UserConfig
    public let relevance: TimelineEntryRelevance?

    public init(
        date: Date,
        relayEvaluations: [MarketEvaluation],
        items: [ItemSummary],
        filterMarket: MarketID?,
        changeFormat: ChangeDisplayFormat = .percent,
        showExchangeLocalTime: Bool = true,
        config: UserConfig,
        relevance: TimelineEntryRelevance?
    ) {
        self.date = date
        self.relayEvaluations = relayEvaluations
        self.items = items
        self.filterMarket = filterMarket
        self.changeFormat = changeFormat
        self.showExchangeLocalTime = showExchangeLocalTime
        self.config = config
        self.relevance = relevance
    }

    public var deepLinkURL: URL {
        if let filterMarket {
            return DeepLinkRoute.market(filterMarket).url
        }
        return DeepLinkRoute.watchlist.url
    }
}

// MARK: - Providers

/// Zero-configuration static timeline provider driven by `UserConfig`, guaranteeing immediate
/// watch-face visibility even under Personal Team / WatchBridge re-signing.
@available(watchOS 10.0, iOS 17.0, *)
public struct MarketClockQuickProvider: TimelineProvider {
    public typealias Entry = MarketCountdownEntry

    public init() {}

    public func placeholder(in context: Context) -> MarketCountdownEntry {
        WidgetPlaceholderFactory.marketCountdownEntry()
    }

    public func getSnapshot(in context: Context, completion: @escaping (MarketCountdownEntry) -> Void) {
        let box = SendableCompletionBox(completion)
        let isPreview = context.isPreview
        Task {
            let entry = await Self.buildSnapshotEntry(isPreview: isPreview)
            box.call(entry)
        }
    }

    public func getTimeline(in context: Context, completion: @escaping (Timeline<MarketCountdownEntry>) -> Void) {
        let box = SendableCompletionBox(completion)
        Task {
            let timeline = await Self.buildTimeline()
            box.call(timeline)
        }
    }

    private static func buildSnapshotEntry(isPreview: Bool) async -> MarketCountdownEntry {
        let now = Date()
        let loader = WidgetDataLoader()
        let cfg = loader.config
        let marketId = cfg.complicationMarket
        let eval = loader.evaluateMarket(marketId, at: now)
        let primaryIndex = DefaultCatalog.indices(for: marketId).first
        let trackedMetas = loader.resolveQuickTrackedStocks(marketId: marketId)

        var fetchList = trackedMetas
        if let primaryIndex, !fetchList.contains(where: { $0.id == primaryIndex.id }) {
            fetchList.append(primaryIndex)
        }

        let snapshots = await loader.loadQuotesIfAppropriate(
            for: fetchList,
            allowNetworkFetch: !isPreview,
            anyMarketActive: eval.status.isTradingActive,
            now: now
        )

        let primarySnap = primaryIndex
            .flatMap { snapshots[$0.id] }
            .map { QuoteSanitizer.markStaleIfNeeded($0, marketStatus: eval.status, now: now) }

        let trackedItems = loader.buildTrackedItems(
            instruments: trackedMetas,
            snapshots: snapshots,
            primaryEvaluation: eval,
            at: now
        )

        return MarketCountdownEntry(
            date: now,
            evaluation: eval,
            primaryIndex: primaryIndex,
            primarySnapshot: primarySnap,
            showPrimaryIndex: trackedItems.isEmpty,
            trackedStocks: trackedItems,
            changeFormat: cfg.complicationChangeFormat,
            showExchangeLocalTime: cfg.complicationShowExchangeTime,
            config: cfg,
            relevance: WidgetRelevanceHelper.relevance(for: eval, at: now)
        )
    }

    private static func buildTimeline() async -> Timeline<MarketCountdownEntry> {
        let now = Date()
        let loader = WidgetDataLoader()
        let cfg = loader.config
        let marketId = cfg.complicationMarket
        let initialEval = loader.evaluateMarket(marketId, at: now)
        let primaryIndex = DefaultCatalog.indices(for: marketId).first
        let trackedMetas = loader.resolveQuickTrackedStocks(marketId: marketId)

        var fetchList = trackedMetas
        if let primaryIndex, !fetchList.contains(where: { $0.id == primaryIndex.id }) {
            fetchList.append(primaryIndex)
        }

        let anyTrackedActive = initialEval.status.isTradingActive || trackedMetas.contains {
            $0.marketId != marketId && loader.evaluateMarket($0.marketId, at: now).status.isTradingActive
        }

        let snapshots = await loader.loadQuotesIfAppropriate(
            for: fetchList,
            allowNetworkFetch: true,
            anyMarketActive: anyTrackedActive,
            now: now
        )

        let boundaryDates = loader.boundaryDates(for: marketId, from: now, limit: 16)
        let dates = boundaryDates.isEmpty ? [now] : boundaryDates

        let entries: [MarketCountdownEntry] = dates.map { entryDate in
            let eval = loader.evaluateMarket(marketId, at: entryDate)
            let primarySnap = primaryIndex
                .flatMap { snapshots[$0.id] }
                .map { QuoteSanitizer.markStaleIfNeeded($0, marketStatus: eval.status, now: entryDate) }
            let trackedItems = loader.buildTrackedItems(
                instruments: trackedMetas,
                snapshots: snapshots,
                primaryEvaluation: eval,
                at: entryDate
            )
            return MarketCountdownEntry(
                date: entryDate,
                evaluation: eval,
                primaryIndex: primaryIndex,
                primarySnapshot: primarySnap,
                showPrimaryIndex: trackedItems.isEmpty,
                trackedStocks: trackedItems,
                changeFormat: cfg.complicationChangeFormat,
                showExchangeLocalTime: cfg.complicationShowExchangeTime,
                config: cfg,
                relevance: WidgetRelevanceHelper.relevance(for: eval, at: entryDate)
            )
        }

        let policy = WidgetTimelinePolicyHelper.reloadPolicy(
            mode: cfg.providerMode,
            anyMarketActive: anyTrackedActive,
            now: now
        )
        return Timeline(entries: entries, policy: policy)
    }
}

@available(watchOS 10.0, iOS 17.0, *)
public struct MarketCountdownProvider: AppIntentTimelineProvider {
    public init() {}

    public func recommendations() -> [AppIntentRecommendation<SelectMarketIntent>] {
        MarketID.allCases.map { marketId in
            var intent = SelectMarketIntent()
            intent.market = MarketAppEntity(marketId: marketId)
            intent.showPrimaryIndex = true
            intent.showExchangeLocalTime = true
            intent.stockCount = .two
            intent.changeFormat = .percent
            return AppIntentRecommendation(intent: intent, description: "\(marketId.shortCode) 时钟与自选")
        }
    }

    public func placeholder(in context: Context) -> MarketCountdownEntry {
        WidgetPlaceholderFactory.marketCountdownEntry()
    }

    public func snapshot(for configuration: SelectMarketIntent, in context: Context) async -> MarketCountdownEntry {
        let now = Date()
        let loader = WidgetDataLoader()
        let cfg = loader.config
        let marketId = configuration.market?.marketId ?? cfg.pinnedMarket ?? cfg.complicationMarket
        let eval = loader.evaluateMarket(marketId, at: now)
        let primaryIndex = DefaultCatalog.indices(for: marketId).first
        let trackedMetas = loader.resolveMarketCountdownStocks(
            marketId: marketId,
            stockCount: configuration.stockCount.rawValue,
            firstStock: configuration.firstStock,
            secondStock: configuration.secondStock
        )

        var fetchList = trackedMetas
        if configuration.showPrimaryIndex, let primaryIndex, !fetchList.contains(where: { $0.id == primaryIndex.id }) {
            fetchList.append(primaryIndex)
        }

        let snapshots = await loader.loadQuotesIfAppropriate(
            for: fetchList,
            allowNetworkFetch: !context.isPreview && (!trackedMetas.isEmpty || configuration.showPrimaryIndex),
            anyMarketActive: eval.status.isTradingActive,
            now: now
        )
        let primarySnap = primaryIndex
            .flatMap { snapshots[$0.id] }
            .map { QuoteSanitizer.markStaleIfNeeded($0, marketStatus: eval.status, now: now) }
        let trackedItems = loader.buildTrackedItems(
            instruments: trackedMetas,
            snapshots: snapshots,
            primaryEvaluation: eval,
            at: now
        )

        return MarketCountdownEntry(
            date: now,
            evaluation: eval,
            primaryIndex: primaryIndex,
            primarySnapshot: primarySnap,
            showPrimaryIndex: configuration.showPrimaryIndex,
            trackedStocks: trackedItems,
            changeFormat: configuration.changeFormat.toCore,
            showExchangeLocalTime: configuration.showExchangeLocalTime,
            config: cfg,
            relevance: WidgetRelevanceHelper.relevance(for: eval, at: now)
        )
    }

    public func timeline(for configuration: SelectMarketIntent, in context: Context) async -> Timeline<MarketCountdownEntry> {
        let now = Date()
        let loader = WidgetDataLoader()
        let cfg = loader.config
        let marketId = configuration.market?.marketId ?? cfg.pinnedMarket ?? cfg.complicationMarket
        let primaryIndex = DefaultCatalog.indices(for: marketId).first
        let trackedMetas = loader.resolveMarketCountdownStocks(
            marketId: marketId,
            stockCount: configuration.stockCount.rawValue,
            firstStock: configuration.firstStock,
            secondStock: configuration.secondStock
        )

        var fetchList = trackedMetas
        if configuration.showPrimaryIndex, let primaryIndex, !fetchList.contains(where: { $0.id == primaryIndex.id }) {
            fetchList.append(primaryIndex)
        }

        let initialEval = loader.evaluateMarket(marketId, at: now)
        let snapshots = await loader.loadQuotesIfAppropriate(
            for: fetchList,
            allowNetworkFetch: !trackedMetas.isEmpty || configuration.showPrimaryIndex,
            anyMarketActive: initialEval.status.isTradingActive,
            now: now
        )

        let boundaryDates = loader.boundaryDates(for: marketId, from: now, limit: 16)
        let dates = boundaryDates.isEmpty ? [now] : boundaryDates

        let entries: [MarketCountdownEntry] = dates.map { entryDate in
            let eval = loader.evaluateMarket(marketId, at: entryDate)
            let primarySnap = primaryIndex
                .flatMap { snapshots[$0.id] }
                .map { QuoteSanitizer.markStaleIfNeeded($0, marketStatus: eval.status, now: entryDate) }
            let trackedItems = loader.buildTrackedItems(
                instruments: trackedMetas,
                snapshots: snapshots,
                primaryEvaluation: eval,
                at: entryDate
            )
            return MarketCountdownEntry(
                date: entryDate,
                evaluation: eval,
                primaryIndex: primaryIndex,
                primarySnapshot: primarySnap,
                showPrimaryIndex: configuration.showPrimaryIndex,
                trackedStocks: trackedItems,
                changeFormat: configuration.changeFormat.toCore,
                showExchangeLocalTime: configuration.showExchangeLocalTime,
                config: cfg,
                relevance: WidgetRelevanceHelper.relevance(for: eval, at: entryDate)
            )
        }

        let policy = WidgetTimelinePolicyHelper.reloadPolicy(
            mode: cfg.providerMode,
            anyMarketActive: initialEval.status.isTradingActive,
            now: now
        )
        return Timeline(entries: entries, policy: policy)
    }
}

@available(watchOS 10.0, iOS 17.0, *)
public struct IndexChangeProvider: AppIntentTimelineProvider {
    public init() {}

    public func recommendations() -> [AppIntentRecommendation<SelectInstrumentIntent>] {
        let featured: [InstrumentMetadata] = [
            DefaultCatalog.indices(for: .xnas).first,
            DefaultCatalog.indices(for: .xshg).first,
            DefaultCatalog.indices(for: .xhkg).first,
            DefaultCatalog.indices(for: .xtks).first,
            DefaultCatalog.indices(for: .xkrx).first
        ].compactMap { $0 }

        return featured.map { meta in
            var intent = SelectInstrumentIntent()
            intent.instrument = InstrumentAppEntity(metadata: meta)
            intent.changeFormat = .percent
            return AppIntentRecommendation(intent: intent, description: "\(meta.displayNameZh) 涨跌")
        }
    }

    public func placeholder(in context: Context) -> IndexChangeEntry {
        WidgetPlaceholderFactory.indexChangeEntry()
    }

    public func snapshot(for configuration: SelectInstrumentIntent, in context: Context) async -> IndexChangeEntry {
        let now = Date()
        let loader = WidgetDataLoader()
        let meta = loader.resolveInstrument(from: configuration.instrument)
        let eval = loader.evaluateMarket(meta.marketId, at: now)
        let snapshots = await loader.loadQuotesIfAppropriate(
            for: [meta],
            allowNetworkFetch: !context.isPreview,
            anyMarketActive: eval.status.isTradingActive,
            now: now
        )
        let adjusted = snapshots[meta.id].map {
            QuoteSanitizer.markStaleIfNeeded($0, marketStatus: eval.status, now: now)
        }
        return IndexChangeEntry(
            date: now,
            metadata: meta,
            evaluation: eval,
            snapshot: adjusted,
            changeFormat: configuration.changeFormat.toCore,
            showExchangeLocalTime: loader.config.complicationShowExchangeTime,
            config: loader.config,
            relevance: WidgetRelevanceHelper.relevance(for: eval, at: now)
        )
    }

    public func timeline(for configuration: SelectInstrumentIntent, in context: Context) async -> Timeline<IndexChangeEntry> {
        let now = Date()
        let loader = WidgetDataLoader()
        let meta = loader.resolveInstrument(from: configuration.instrument)
        let initialEval = loader.evaluateMarket(meta.marketId, at: now)
        let snapshots = await loader.loadQuotesIfAppropriate(
            for: [meta],
            allowNetworkFetch: true,
            anyMarketActive: initialEval.status.isTradingActive,
            now: now
        )
        let rawSnap = snapshots[meta.id]

        let boundaryDates = loader.boundaryDates(for: meta.marketId, from: now, limit: 12)
        let dates = boundaryDates.isEmpty ? [now] : boundaryDates

        let entries: [IndexChangeEntry] = dates.map { entryDate in
            let eval = loader.evaluateMarket(meta.marketId, at: entryDate)
            let adjusted = rawSnap.map {
                QuoteSanitizer.markStaleIfNeeded($0, marketStatus: eval.status, now: entryDate)
            }
            return IndexChangeEntry(
                date: entryDate,
                metadata: meta,
                evaluation: eval,
                snapshot: adjusted,
                changeFormat: configuration.changeFormat.toCore,
                showExchangeLocalTime: loader.config.complicationShowExchangeTime,
                config: loader.config,
                relevance: WidgetRelevanceHelper.relevance(for: eval, at: entryDate)
            )
        }

        let policy = WidgetTimelinePolicyHelper.reloadPolicy(
            mode: loader.config.providerMode,
            anyMarketActive: initialEval.status.isTradingActive,
            now: now
        )
        return Timeline(entries: entries, policy: policy)
    }
}

@available(watchOS 10.0, iOS 17.0, *)
public struct WatchlistSummaryProvider: AppIntentTimelineProvider {
    public init() {}

    public func recommendations() -> [AppIntentRecommendation<WatchlistSummaryIntent>] {
        var allIntent = WatchlistSummaryIntent()
        allIntent.marketFilter = nil
        allIntent.preferIndices = false
        allIntent.changeFormat = .percent

        var indexIntent = WatchlistSummaryIntent()
        indexIntent.marketFilter = nil
        indexIntent.preferIndices = true
        indexIntent.changeFormat = .percent

        return [
            AppIntentRecommendation(intent: allIntent, description: "全球市场与自选摘要"),
            AppIntentRecommendation(intent: indexIntent, description: "全球主要指数摘要")
        ]
    }

    public func placeholder(in context: Context) -> WatchlistSummaryEntry {
        WidgetPlaceholderFactory.watchlistSummaryEntry()
    }

    public func snapshot(for configuration: WatchlistSummaryIntent, in context: Context) async -> WatchlistSummaryEntry {
        let now = Date()
        let loader = WidgetDataLoader()
        let filterMarket = configuration.marketFilter?.marketId
        let evals = loader.relayEvaluations(filterMarket: filterMarket, at: now)
        let instruments = loader.resolveSummaryInstruments(
            filterMarket: filterMarket,
            preferIndices: configuration.preferIndices
        )
        let anyActive = evals.contains { $0.status.isTradingActive }
        let snapshots = await loader.loadQuotesIfAppropriate(
            for: instruments,
            allowNetworkFetch: !context.isPreview,
            anyMarketActive: anyActive,
            now: now
        )
        let items = buildItems(instruments: instruments, snapshots: snapshots, evaluations: evals, at: now)
        return WatchlistSummaryEntry(
            date: now,
            relayEvaluations: evals,
            items: items,
            filterMarket: filterMarket,
            changeFormat: configuration.changeFormat.toCore,
            showExchangeLocalTime: loader.config.complicationShowExchangeTime,
            config: loader.config,
            relevance: WidgetRelevanceHelper.relevance(for: evals, at: now)
        )
    }

    public func timeline(for configuration: WatchlistSummaryIntent, in context: Context) async -> Timeline<WatchlistSummaryEntry> {
        let now = Date()
        let loader = WidgetDataLoader()
        let filterMarket = configuration.marketFilter?.marketId
        let initialEvals = loader.relayEvaluations(filterMarket: filterMarket, at: now)
        let anyActive = initialEvals.contains { $0.status.isTradingActive }

        let instruments = loader.resolveSummaryInstruments(
            filterMarket: filterMarket,
            preferIndices: configuration.preferIndices
        )
        let snapshots = await loader.loadQuotesIfAppropriate(
            for: instruments,
            allowNetworkFetch: true,
            anyMarketActive: anyActive,
            now: now
        )

        let targetMarkets = filterMarket.map { [$0] }
            ?? (loader.config.selectedMarkets.isEmpty ? MarketID.allCases : loader.config.selectedMarkets)
        let dates = loader.mergedBoundaryDates(for: targetMarkets, from: now, limit: 12)

        let entries: [WatchlistSummaryEntry] = dates.map { entryDate in
            let evals = loader.relayEvaluations(filterMarket: filterMarket, at: entryDate)
            let items = buildItems(instruments: instruments, snapshots: snapshots, evaluations: evals, at: entryDate)
            return WatchlistSummaryEntry(
                date: entryDate,
                relayEvaluations: evals,
                items: items,
                filterMarket: filterMarket,
                changeFormat: configuration.changeFormat.toCore,
                showExchangeLocalTime: loader.config.complicationShowExchangeTime,
                config: loader.config,
                relevance: WidgetRelevanceHelper.relevance(for: evals, at: entryDate)
            )
        }

        let policy = WidgetTimelinePolicyHelper.reloadPolicy(
            mode: loader.config.providerMode,
            anyMarketActive: anyActive,
            now: now
        )
        return Timeline(entries: entries, policy: policy)
    }

    private func buildItems(
        instruments: [InstrumentMetadata],
        snapshots: [InstrumentID: QuoteSnapshot],
        evaluations: [MarketEvaluation],
        at date: Date
    ) -> [WatchlistSummaryEntry.ItemSummary] {
        let evalByMarket = Dictionary(uniqueKeysWithValues: evaluations.map { ($0.marketId, $0) })
        return instruments.map { meta in
            let status = evalByMarket[meta.marketId]?.status ?? .unknown
            let adjusted = snapshots[meta.id].map {
                QuoteSanitizer.markStaleIfNeeded($0, marketStatus: status, now: date)
            }
            return WatchlistSummaryEntry.ItemSummary(metadata: meta, snapshot: adjusted)
        }
    }
}

// MARK: - Pure In-Memory Placeholder Factory (Zero Disk / Calendar / Cache I/O)

@available(watchOS 10.0, iOS 17.0, *)
private enum WidgetPlaceholderFactory {
    static func marketCountdownEntry() -> MarketCountdownEntry {
        let now = Date()
        let eval = makePlaceholderEvaluation(marketId: .xnas, status: .preMarket, at: now)
        let primaryIndex = DefaultCatalog.indices(for: .xnas).first
        let defaultStocks: [WatchlistSummaryEntry.ItemSummary] = [
            InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "AAPL"),
            InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "NVDA")
        ]
        .compactMap { DefaultCatalog.metadata(for: $0) }
        .map { WatchlistSummaryEntry.ItemSummary(metadata: $0, snapshot: nil) }

        return MarketCountdownEntry(
            date: now,
            evaluation: eval,
            primaryIndex: primaryIndex,
            primarySnapshot: nil,
            showPrimaryIndex: false,
            trackedStocks: defaultStocks,
            changeFormat: .percent,
            showExchangeLocalTime: true,
            config: .default,
            relevance: nil
        )
    }

    static func indexChangeEntry() -> IndexChangeEntry {
        let now = Date()
        let meta = DefaultCatalog.indices(for: .xnas).first ?? DefaultCatalog.allInstruments[0]
        let eval = makePlaceholderEvaluation(marketId: meta.marketId, status: .preMarket, at: now)
        return IndexChangeEntry(
            date: now,
            metadata: meta,
            evaluation: eval,
            snapshot: nil,
            changeFormat: .percent,
            showExchangeLocalTime: true,
            config: .default,
            relevance: nil
        )
    }

    static func watchlistSummaryEntry() -> WatchlistSummaryEntry {
        let now = Date()
        let evals = [
            makePlaceholderEvaluation(marketId: .xnas, status: .preMarket, at: now),
            makePlaceholderEvaluation(marketId: .xshg, status: .closed, at: now),
            makePlaceholderEvaluation(marketId: .xhkg, status: .closed, at: now)
        ]
        let items = DefaultCatalog.defaultWatchlist.prefix(2).map {
            WatchlistSummaryEntry.ItemSummary(metadata: $0, snapshot: nil)
        }
        return WatchlistSummaryEntry(
            date: now,
            relayEvaluations: evals,
            items: items,
            filterMarket: nil,
            changeFormat: .percent,
            showExchangeLocalTime: true,
            config: .default,
            relevance: nil
        )
    }

    private static func makePlaceholderEvaluation(
        marketId: MarketID,
        status: MarketStatus,
        at now: Date
    ) -> MarketEvaluation {
        let preStart = now.addingTimeInterval(-3600)
        let regularOpen = now.addingTimeInterval(5100)
        let regularClose = regularOpen.addingTimeInterval(6.5 * 3600)

        let preSession = ResolvedSession(
            id: "\(marketId.rawValue):placeholder:pre",
            type: .preMarket,
            tradeDate: "2026-12-07",
            start: preStart,
            end: regularOpen
        )
        let regularSession = ResolvedSession(
            id: "\(marketId.rawValue):placeholder:reg",
            type: .regular,
            tradeDate: "2026-12-07",
            start: regularOpen,
            end: regularClose
        )

        let currentSession: ResolvedSession? = (status == .preMarket) ? preSession : nil
        let nextSession: ResolvedSession? = regularSession

        return MarketEvaluation(
            marketId: marketId,
            displayNameZh: marketId.displayNameZh,
            shortCode: marketId.shortCode,
            timezoneIdentifier: marketId.defaultTimezoneIdentifier,
            evaluatedAt: now,
            status: status,
            currentSession: currentSession,
            nextSession: nextSession,
            nextRegularOpen: regularOpen,
            currentPhaseEnd: (status == .preMarket) ? regularOpen : nil,
            finalRegularClose: regularClose,
            daySessions: [preSession, regularSession],
            tradeDate: "2026-12-07",
            earlyClose: false,
            specialSchedule: false,
            specialReason: nil,
            calendarStale: false,
            calendarExpiringSoon: false,
            coverageEnd: "2027-12-31",
            venueStatus: "SCHEDULED",
            phaseProgress: (status == .preMarket) ? 0.42 : nil,
            nextHolidayOrSpecial: nil,
            includeOvernight: true
        )
    }
}

// MARK: - Shared Widget Data Loader & Relevance Helpers

@available(watchOS 10.0, iOS 17.0, *)
private struct WidgetDataLoader {
    let config: UserConfig
    let repository: CalendarRepository

    init() {
        self.config = Self.loadConfig()
        self.repository = CalendarRepository.sharedLightweight
    }

    func evaluateMarket(_ marketId: MarketID, at date: Date) -> MarketEvaluation {
        let engine = SessionEngine(repository: repository, clock: FixedClock(now: date))
        if let eval = try? engine.evaluate(
            marketId: marketId,
            at: date,
            includeOvernight: config.usIncludeOvernight
        ) {
            return eval
        }
        return MarketEvaluation(
            marketId: marketId,
            displayNameZh: marketId.displayNameZh,
            shortCode: marketId.shortCode,
            timezoneIdentifier: marketId.defaultTimezoneIdentifier,
            evaluatedAt: date,
            status: .unknown,
            currentSession: nil,
            nextSession: nil,
            nextRegularOpen: nil,
            currentPhaseEnd: nil,
            finalRegularClose: nil,
            daySessions: [],
            tradeDate: "",
            earlyClose: false,
            specialSchedule: false,
            specialReason: "日历加载异常",
            calendarStale: true,
            calendarExpiringSoon: true,
            coverageEnd: "",
            phaseProgress: nil,
            nextHolidayOrSpecial: nil,
            includeOvernight: config.usIncludeOvernight
        )
    }

    func relayEvaluations(filterMarket: MarketID?, at date: Date) -> [MarketEvaluation] {
        let engine = SessionEngine(repository: repository, clock: FixedClock(now: date))
        let targetMarkets = filterMarket.map { [$0] }
            ?? (config.selectedMarkets.isEmpty ? MarketID.allCases : config.selectedMarkets)
        let evals = engine.evaluateAll(
            marketIds: targetMarkets,
            at: date,
            includeOvernight: config.usIncludeOvernight
        )
        return engine.relaySorted(evals, pinnedMarket: config.pinnedMarket)
    }

    func boundaryDates(for marketId: MarketID, from startDate: Date, limit: Int) -> [Date] {
        let engine = SessionEngine(repository: repository, clock: FixedClock(now: startDate))
        return engine.timelineBoundaryDates(
            for: marketId,
            from: startDate,
            limit: limit,
            includeOvernight: config.usIncludeOvernight
        )
    }

    func mergedBoundaryDates(for markets: [MarketID], from startDate: Date, limit: Int) -> [Date] {
        let engine = SessionEngine(repository: repository, clock: FixedClock(now: startDate))
        var all: [Date] = [startDate]
        for market in markets {
            all.append(contentsOf: engine.timelineBoundaryDates(
                for: market,
                from: startDate,
                limit: 8,
                includeOvernight: config.usIncludeOvernight
            ))
        }
        var deduped: [Date] = []
        for date in all.sorted() {
            if let last = deduped.last, abs(date.timeIntervalSince(last)) < 1.0 {
                continue
            }
            deduped.append(date)
            if deduped.count >= limit {
                break
            }
        }
        return deduped.isEmpty ? [startDate] : deduped
    }

    func resolveQuickTrackedStocks(marketId: MarketID) -> [InstrumentMetadata] {
        let count = max(0, min(2, config.complicationStockCount))
        guard count > 0 else { return [] }

        var candidateIDs: [InstrumentID] = config.complicationStocks
        if marketId == .xnas {
            candidateIDs.append(contentsOf: [
                InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "AAPL"),
                InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "NVDA")
            ])
        }
        candidateIDs.append(contentsOf: config.watchlist.filter { metadata(for: $0).marketId == marketId })
        candidateIDs.append(contentsOf: DefaultCatalog.stocks(for: marketId).map(\.id))
        candidateIDs.append(contentsOf: DefaultCatalog.indices(for: marketId).map(\.id))
        return takeUniqueMetadata(from: candidateIDs, limit: count)
    }

    func resolveMarketCountdownStocks(
        marketId: MarketID,
        stockCount: Int,
        firstStock: InstrumentAppEntity?,
        secondStock: InstrumentAppEntity?
    ) -> [InstrumentMetadata] {
        let count = max(0, min(2, stockCount))
        guard count > 0 else { return [] }

        var candidateIDs: [InstrumentID] = [
            firstStock?.instrumentID,
            secondStock?.instrumentID
        ].compactMap { $0 }

        candidateIDs.append(contentsOf: config.complicationStocks.filter { metadata(for: $0).marketId == marketId })
        if marketId == .xnas {
            candidateIDs.append(contentsOf: [
                InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "AAPL"),
                InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "NVDA")
            ])
        }
        candidateIDs.append(contentsOf: config.watchlist.filter { metadata(for: $0).marketId == marketId })
        candidateIDs.append(contentsOf: DefaultCatalog.stocks(for: marketId).map(\.id))
        candidateIDs.append(contentsOf: DefaultCatalog.indices(for: marketId).map(\.id))
        return takeUniqueMetadata(from: candidateIDs, limit: count)
    }

    func buildTrackedItems(
        instruments: [InstrumentMetadata],
        snapshots: [InstrumentID: QuoteSnapshot],
        primaryEvaluation: MarketEvaluation,
        at date: Date
    ) -> [WatchlistSummaryEntry.ItemSummary] {
        instruments.map { meta in
            let marketStatus: MarketStatus
            if meta.marketId == primaryEvaluation.marketId {
                marketStatus = primaryEvaluation.status
            } else {
                marketStatus = evaluateMarket(meta.marketId, at: date).status
            }
            let adjusted = snapshots[meta.id].map {
                QuoteSanitizer.markStaleIfNeeded($0, marketStatus: marketStatus, now: date)
            }
            return WatchlistSummaryEntry.ItemSummary(metadata: meta, snapshot: adjusted)
        }
    }

    func resolveInstrument(from entity: InstrumentAppEntity?) -> InstrumentMetadata {
        if let instrumentID = entity?.instrumentID {
            return metadata(for: instrumentID)
        }
        if let firstIndex = config.indexList.first {
            return metadata(for: firstIndex)
        }
        if let firstDefault = DefaultCatalog.defaultIndices.first(where: { $0.id.rawValue == "XNAS:INDEX:SPX" }) ?? DefaultCatalog.defaultIndices.first {
            return firstDefault
        }
        return DefaultCatalog.allInstruments[0]
    }

    func resolveSummaryInstruments(filterMarket: MarketID?, preferIndices: Bool) -> [InstrumentMetadata] {
        let primaryPool = preferIndices
            ? (config.indexList + config.watchlist)
            : (config.watchlist + config.indexList)
        let fallbackPool = preferIndices
            ? DefaultCatalog.defaultIndices.map(\.id)
            : DefaultCatalog.defaultWatchlist.map(\.id)

        var seen = Set<InstrumentID>()
        var result: [InstrumentMetadata] = []
        for id in primaryPool + fallbackPool {
            guard seen.insert(id).inserted else { continue }
            let meta = metadata(for: id)
            if let filterMarket, meta.marketId != filterMarket { continue }
            result.append(meta)
            if result.count >= 4 { break }
        }
        return result
    }

    func loadQuotesIfAppropriate(
        for instruments: [InstrumentMetadata],
        allowNetworkFetch: Bool,
        anyMarketActive: Bool,
        now: Date
    ) async -> [InstrumentID: QuoteSnapshot] {
        guard !instruments.isEmpty else { return [:] }
        if config.providerMode == .clockOnly {
            return [:]
        }

        let cacheStore = QuoteCacheStore()
        let ids = instruments.map(\.id)
        var result = cacheStore.snapshots(for: ids)

        if config.providerMode == .demoPreview {
            let demoProvider = DemoPreviewQuoteProvider()
            if let fetched = try? await demoProvider.fetchQuotes(for: instruments, clock: FixedClock(now: now)) {
                let metaMap = Dictionary(uniqueKeysWithValues: instruments.map { ($0.id, $0) })
                cacheStore.upsert(fetched, metadataByID: metaMap)
                for item in fetched {
                    result[item.instrumentID] = item
                }
            }
            return result
        }

        guard allowNetworkFetch else {
            return result
        }

        // Respect WidgetKit budget: reuse recent cached quotes when fresh enough (15m active / 60m closed).
        let freshnessThreshold: TimeInterval = anyMarketActive ? 14 * 60 : 55 * 60
        let allFresh = ids.allSatisfy { id in
            guard let snap = result[id] else { return false }
            return now.timeIntervalSince(snap.receivedAt) < freshnessThreshold
        }
        if allFresh {
            return result
        }

        let secretStore = KeychainStore()
        let provider: any QuoteProvider
        if config.providerMode == .serverBridge,
           let rawURL = config.serverBaseURL,
           let url = URL(string: rawURL) {
            provider = MarketWristServerQuoteProvider(
                baseURL: url,
                secretStore: secretStore,
                urlSession: Self.widgetURLSession(),
                timeoutInterval: 6.0
            )
        } else {
            provider = QuoteProviderFactory.makeProvider(
                for: config,
                secretStore: secretStore,
                urlSession: Self.widgetURLSession()
            )
        }

        if let fetched = try? await provider.fetchQuotes(for: instruments, clock: FixedClock(now: now)) {
            let metaMap = Dictionary(uniqueKeysWithValues: instruments.map { ($0.id, $0) })
            cacheStore.upsert(fetched, metadataByID: metaMap)
            for item in fetched {
                result[item.instrumentID] = item
            }
        }
        return result
    }

    private func takeUniqueMetadata(from ids: [InstrumentID], limit: Int) -> [InstrumentMetadata] {
        var seen = Set<InstrumentID>()
        var result: [InstrumentMetadata] = []
        for id in ids where seen.insert(id).inserted {
            result.append(metadata(for: id))
            if result.count >= limit { break }
        }
        return result
    }

    private func metadata(for id: InstrumentID) -> InstrumentMetadata {
        if let known = DefaultCatalog.metadata(for: id) {
            return known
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

    private static func widgetURLSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6.0
        cfg.timeoutIntervalForResource = 8.0
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }

    private static func loadConfig() -> UserConfig {
        let url = SharedContainerResolver.configFileURL()
        guard let data = try? Data(contentsOf: url) else {
            return .default
        }
        let iso = JSONDecoder()
        iso.dateDecodingStrategy = .iso8601
        if let decoded = try? iso.decode(UserConfig.self, from: data) {
            return ConfigMerger.migrateIfNeeded(decoded)
        }
        if let decoded = try? JSONDecoder().decode(UserConfig.self, from: data) {
            return ConfigMerger.migrateIfNeeded(decoded)
        }
        return .default
    }
}

private final class SendableCompletionBox<Value>: @unchecked Sendable {
    private let block: (Value) -> Void

    init(_ block: @escaping (Value) -> Void) {
        self.block = block
    }

    func call(_ value: Value) {
        block(value)
    }
}

@available(watchOS 10.0, iOS 17.0, *)
private enum WidgetTimelinePolicyHelper {
    static func reloadPolicy(
        mode: ProviderMode,
        anyMarketActive: Bool,
        now: Date
    ) -> TimelineReloadPolicy {
        if mode == .clockOnly {
            return .atEnd
        }
        let interval: TimeInterval = anyMarketActive ? 15 * 60 : 60 * 60
        return .after(now.addingTimeInterval(interval))
    }
}

@available(watchOS 10.0, iOS 17.0, *)
private enum WidgetRelevanceHelper {
    static func relevance(for evaluation: MarketEvaluation, at date: Date) -> TimelineEntryRelevance {
        if evaluation.calendarStale || evaluation.status == .unknown {
            return TimelineEntryRelevance(score: 10, duration: 3600)
        }
        if evaluation.status.isRegularSession {
            if let end = evaluation.currentPhaseEnd, end.timeIntervalSince(date) <= 1800 {
                return TimelineEntryRelevance(score: 95, duration: max(300, end.timeIntervalSince(date)))
            }
            return TimelineEntryRelevance(score: 88, duration: 1800)
        }
        if evaluation.status.isTradingActive {
            return TimelineEntryRelevance(score: 72, duration: 1200)
        }
        if evaluation.status == .lunchBreak {
            return TimelineEntryRelevance(score: 52, duration: 1200)
        }
        if let nextOpen = evaluation.nextRegularOpen ?? evaluation.nextSession?.start {
            let untilOpen = nextOpen.timeIntervalSince(date)
            if untilOpen > 0 && untilOpen <= 1800 {
                return TimelineEntryRelevance(score: 85, duration: untilOpen)
            }
            if untilOpen > 0 && untilOpen <= 7200 {
                return TimelineEntryRelevance(score: 42, duration: 1800)
            }
        }
        return TimelineEntryRelevance(score: 15, duration: 3600)
    }

    static func relevance(for evaluations: [MarketEvaluation], at date: Date) -> TimelineEntryRelevance {
        let best = evaluations.map { relevance(for: $0, at: date) }.max { $0.score < $1.score }
        return best ?? TimelineEntryRelevance(score: 15, duration: 3600)
    }
}
