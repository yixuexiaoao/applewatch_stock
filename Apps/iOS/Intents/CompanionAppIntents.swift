import AppIntents
import Foundation
import MarketCore
import MarketUI

// MARK: - AppEntities for Siri & Shortcuts (F17)

public struct CompanionMarketEntity: AppEntity, Sendable, Hashable {
    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "交易所市场"
    public static let defaultQuery = CompanionMarketEntityQuery()

    public let id: String
    public let displayName: String

    public init(marketId: MarketID) {
        self.id = marketId.rawValue
        self.displayName = marketId.displayNameZh
    }

    public var marketId: MarketID? {
        MarketID(rawValue: id)
    }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(displayName)", subtitle: "\(id)")
    }
}

public struct CompanionMarketEntityQuery: EntityStringQuery, Sendable {
    public init() {}

    public func entities(for identifiers: [String]) async throws -> [CompanionMarketEntity] {
        let wanted = Set(identifiers.map { $0.uppercased() })
        return MarketID.allCases
            .filter { wanted.contains($0.rawValue) }
            .map(CompanionMarketEntity.init(marketId:))
    }

    public func entities(matching string: String) async throws -> [CompanionMarketEntity] {
        let q = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return try await suggestedEntities() }
        return MarketID.allCases
            .filter {
                $0.rawValue.lowercased().contains(q)
                    || $0.shortCode.lowercased().contains(q)
                    || $0.displayNameZh.lowercased().contains(q)
                    || $0.displayNameEn.lowercased().contains(q)
            }
            .map(CompanionMarketEntity.init(marketId:))
    }

    public func suggestedEntities() async throws -> [CompanionMarketEntity] {
        MarketID.allCases.map(CompanionMarketEntity.init(marketId:))
    }
}

public struct CompanionInstrumentEntity: AppEntity, Sendable, Hashable {
    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "自选标的或指数"
    public static let defaultQuery = CompanionInstrumentEntityQuery()

    public let id: String
    public let displayNameZh: String
    public let venueMIC: String

    public init(metadata: InstrumentMetadata) {
        self.id = metadata.id.rawValue
        self.displayNameZh = metadata.displayNameZh
        self.venueMIC = metadata.id.venueMIC
    }

    public var instrumentID: InstrumentID? {
        InstrumentID(rawValue: id)
    }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(displayNameZh)", subtitle: "\(id)")
    }
}

public struct CompanionInstrumentEntityQuery: EntityStringQuery, Sendable {
    public init() {}

    public func entities(for identifiers: [String]) async throws -> [CompanionInstrumentEntity] {
        let wanted = Set(identifiers.map { $0.uppercased() })
        return Self.knownInstruments()
            .filter { wanted.contains($0.id.rawValue.uppercased()) }
            .map(CompanionInstrumentEntity.init(metadata:))
    }

    public func entities(matching string: String) async throws -> [CompanionInstrumentEntity] {
        let q = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pool = Self.knownInstruments()
        guard !q.isEmpty else {
            return pool.map(CompanionInstrumentEntity.init(metadata:))
        }
        return pool.filter {
            $0.id.rawValue.lowercased().contains(q)
                || $0.id.symbol.lowercased().contains(q)
                || $0.displayNameZh.lowercased().contains(q)
                || $0.displayNameEn.lowercased().contains(q)
        }.map(CompanionInstrumentEntity.init(metadata:))
    }

    public func suggestedEntities() async throws -> [CompanionInstrumentEntity] {
        Self.knownInstruments().map(CompanionInstrumentEntity.init(metadata:))
    }

    private static func knownInstruments() -> [InstrumentMetadata] {
        var combined = DefaultCatalog.allInstruments
        var seen = Set(combined.map(\.id))

        let config = CompanionIntentSupport.loadUserConfig()
        for id in config.indexList + config.watchlist where seen.insert(id).inserted {
            let market = id.marketId ?? .xnas
            combined.append(
                InstrumentMetadata(
                    id: id,
                    displayNameZh: id.symbol,
                    displayNameEn: id.symbol,
                    marketId: market,
                    currency: market.defaultCurrency,
                    isIndex: id.type == .index
                )
            )
        }
        return combined
    }
}

// MARK: - AppIntents

public struct QueryMarketStatusIntent: AppIntent, Sendable {
    public static let title: LocalizedStringResource = "查询全球市场交易状态"
    public static let description = IntentDescription("使用离线交易日历引擎查询指定市场或全部市场的开闭市状态及距下一节点时间。")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "市场（可选，不选则播报主要市场）")
    public var market: CompanionMarketEntity?

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let config = CompanionIntentSupport.loadUserConfig()
        let repo = CalendarRepository()
        let engine = SessionEngine(repository: repo)
        let now = Date()

        if let targetMarket = market?.marketId {
            let eval = try engine.evaluate(
                marketId: targetMarket,
                at: now,
                includeOvernight: config.usIncludeOvernight
            )
            let summary = Self.formatSummary(for: eval, timezoneMode: config.displayTimezone, now: now)
            return .result(dialog: IntentDialog(stringLiteral: summary))
        }

        let selected = config.selectedMarkets.isEmpty ? MarketID.allCases : config.selectedMarkets
        let evaluations = engine.relaySorted(
            engine.evaluateAll(marketIds: selected, at: now, includeOvernight: config.usIncludeOvernight),
            pinnedMarket: config.pinnedMarket
        )
        guard !evaluations.isEmpty else {
            return .result(dialog: "暂无可用的市场交易日历。")
        }

        let lines = evaluations.prefix(3).map { eval in
            Self.formatSummary(for: eval, timezoneMode: config.displayTimezone, now: now)
        }
        return .result(dialog: IntentDialog(stringLiteral: lines.joined(separator: "；")))
    }

    private static func formatSummary(
        for eval: MarketEvaluation,
        timezoneMode: TimezoneDisplayMode,
        now: Date
    ) -> String {
        if eval.calendarStale {
            return "\(eval.shortCode)日历已超过覆盖日期（\(eval.coverageEnd)），请更新日历"
        }
        let guidance = eval.phaseGuidance
        if let target = guidance.nextEventDate ?? eval.primaryCountdownTarget {
            let countdown = MarketFormatters.countdownString(from: now, to: target, includeSeconds: false)
            let targetTime = MarketFormatters.dateTimeShortString(target, mode: timezoneMode, exchangeTimeZone: eval.timeZone)
            return "\(eval.shortCode)\(guidance.phaseBadgeZh)，\(guidance.nextEventLabelZh)还有 \(countdown)（\(targetTime)）"
        }
        return "\(eval.shortCode)\(guidance.phaseBadgeZh)"
    }
}

public struct QueryWatchlistQuoteIntent: AppIntent, Sendable {
    public static let title: LocalizedStringResource = "查询自选或指数行情"
    public static let description = IntentDescription("查看指定自选股/指数或自选摘要的最新缓存涨跌幅与行情时间。")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "标的（可选，不选则播报前 3 个自选）")
    public var instrument: CompanionInstrumentEntity?

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let config = CompanionIntentSupport.loadUserConfig()
        let cache = QuoteCacheStore()

        if let targetID = instrument?.instrumentID {
            let meta = DefaultCatalog.metadata(for: targetID)
            let name = meta?.displayNameZh ?? targetID.symbol
            guard let snap = cache.snapshot(for: targetID), snap.quality != .unavailable else {
                let hint = config.providerMode == .clockOnly ? "当前为纯时钟模式" : "暂无缓存行情"
                return .result(dialog: IntentDialog(stringLiteral: "\(name)（\(targetID.venueMIC)）\(hint)。"))
            }
            return .result(dialog: IntentDialog(stringLiteral: Self.formatSnapshot(snap, isIndex: meta?.isIndex ?? (targetID.type == .index), showPrice: config.showPrice)))
        }

        let tracked = Array((config.indexList.prefix(2) + config.watchlist.prefix(2)).prefix(3))
        var summaries: [String] = []
        for id in tracked {
            let meta = DefaultCatalog.metadata(for: id)
            if let snap = cache.snapshot(for: id), snap.quality != .unavailable {
                summaries.append(Self.formatSnapshot(snap, isIndex: meta?.isIndex ?? (id.type == .index), showPrice: config.showPrice))
            }
        }

        if summaries.isEmpty {
            let hint = config.providerMode == .clockOnly
                ? "当前处于纯时钟模式，仅计算市场交易时钟。"
                : "本地尚无缓存行情，可先在 App 内或通过快捷指令刷新行情。"
            return .result(dialog: IntentDialog(stringLiteral: hint))
        }
        return .result(dialog: IntentDialog(stringLiteral: summaries.joined(separator: "；")))
    }

    private static func formatSnapshot(_ snap: QuoteSnapshot, isIndex: Bool, showPrice: Bool) -> String {
        let pricePart = MarketFormatters.priceString(snap.price, isIndex: isIndex, hidden: !showPrice)
        let pctPart = MarketFormatters.changePercentString(snap.changePercent)
        let qualityPart = snap.quality.localizedLabelZh(delaySeconds: snap.delaySeconds)
        return "\(snap.displayName) \(pricePart)（\(pctPart)，\(qualityPart)）"
    }
}

public struct RefreshCompanionQuotesIntent: AppIntent, Sendable {
    public static let title: LocalizedStringResource = "刷新自选行情快照"
    public static let description = IntentDescription("根据当前配置的数据源刷新一次自选与指数快照并更新本地缓存。")
    public static let openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let config = CompanionIntentSupport.loadUserConfig()
        guard config.providerMode != .clockOnly else {
            return .result(dialog: "当前为纯时钟模式，无需刷新外部行情。")
        }

        let ids = Array((config.indexList + config.watchlist).prefix(30))
        let metas: [InstrumentMetadata] = ids.map { id in
            if let builtin = DefaultCatalog.metadata(for: id) {
                return builtin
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
        let metaByID = Dictionary(uniqueKeysWithValues: metas.map { ($0.id, $0) })

        let provider = QuoteProviderFactory.makeProvider(for: config, secretStore: KeychainStore())
        do {
            let fetched = try await provider.fetchQuotes(for: metas, clock: SystemClock())
            let cache = QuoteCacheStore()
            let accepted = cache.upsert(fetched, metadataByID: metaByID)
            return .result(dialog: IntentDialog(stringLiteral: "已刷新并缓存 \(accepted.count) 条行情快照。"))
        } catch QuoteProviderError.notModified {
            return .result(dialog: "服务端行情无新增变更，本地缓存已是最新。")
        } catch QuoteProviderError.missingCredentials {
            return .result(dialog: "尚未配置行情数据源凭据，请先在 MarketWrist 设置中录入。")
        } catch QuoteProviderError.rateLimited {
            return .result(dialog: "行情接口限频（429），请稍后再试。")
        } catch {
            return .result(dialog: IntentDialog(stringLiteral: "刷新行情失败：\(error.localizedDescription)"))
        }
    }
}

// MARK: - AppShortcutsProvider

public struct MarketWristCompanionShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: QueryMarketStatusIntent(),
            phrases: [
                "用 \(.applicationName) 查询市场状态",
                "在 \(.applicationName) 看下股市开盘了吗"
            ],
            shortTitle: "查询市场状态",
            systemImageName: "clock.badge.checkmark"
        )
        AppShortcut(
            intent: QueryWatchlistQuoteIntent(),
            phrases: [
                "用 \(.applicationName) 查看自选行情",
                "在 \(.applicationName) 看自选涨跌"
            ],
            shortTitle: "查看自选行情",
            systemImageName: "chart.line.uptrend.xyaxis"
        )
        AppShortcut(
            intent: RefreshCompanionQuotesIntent(),
            phrases: [
                "用 \(.applicationName) 刷新行情"
            ],
            shortTitle: "刷新行情",
            systemImageName: "arrow.clockwise"
        )
    }
}

// MARK: - Lightweight Shared Support

private enum CompanionIntentSupport {
    static func loadUserConfig() -> UserConfig {
        let url = SharedContainerResolver.configFileURL()
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let decoded = try? CompanionConfigCoding.decode(from: data) else {
            return .default
        }
        return decoded
    }
}
