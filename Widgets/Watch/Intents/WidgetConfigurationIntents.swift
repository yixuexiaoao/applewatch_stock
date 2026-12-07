import AppIntents
import Foundation
import MarketCore

/// AppEntity representing one of the supported global equity markets for independent Widget configuration.
@available(watchOS 10.0, iOS 17.0, *)
public struct MarketAppEntity: AppEntity, Sendable, Hashable {
    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "市场"
    public static let defaultQuery = MarketEntityQuery()

    public let id: String
    public let marketId: MarketID
    public let displayName: String
    public let shortCode: String

    public init(marketId: MarketID) {
        self.id = marketId.rawValue
        self.marketId = marketId
        self.displayName = marketId.displayNameZh
        self.shortCode = marketId.shortCode
    }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(displayName)",
            subtitle: "\(shortCode) · \(marketId.rawValue)"
        )
    }

    public static let allBuiltIn: [MarketAppEntity] = MarketID.allCases.map { MarketAppEntity(marketId: $0) }
}

/// Static + local-aware query allowing multiple Widget instances to select distinct markets even without App Group.
@available(watchOS 10.0, iOS 17.0, *)
public struct MarketEntityQuery: EntityQuery, Sendable {
    public init() {}

    public func entities(for identifiers: [MarketAppEntity.ID]) async throws -> [MarketAppEntity] {
        let lookup = Dictionary(uniqueKeysWithValues: MarketAppEntity.allBuiltIn.map { ($0.id, $0) })
        return identifiers.compactMap { id in
            if let found = lookup[id] {
                return found
            }
            if let market = MarketID(rawValue: id.uppercased()) {
                return MarketAppEntity(marketId: market)
            }
            return nil
        }
    }

    public func suggestedEntities() async throws -> [MarketAppEntity] {
        MarketAppEntity.allBuiltIn
    }

    public func defaultResult() async -> MarketAppEntity? {
        MarketAppEntity(marketId: .xnas)
    }
}

/// AppEntity representing a single index or stock qualified by `MIC:TYPE:SYMBOL`.
@available(watchOS 10.0, iOS 17.0, *)
public struct InstrumentAppEntity: AppEntity, Sendable, Hashable {
    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "指数或自选标的"
    public static let defaultQuery = InstrumentEntityQuery()

    public let id: String
    public let displayName: String
    public let symbol: String
    public let marketShortCode: String
    public let venueMIC: String
    public let isIndex: Bool

    public init(metadata: InstrumentMetadata) {
        self.id = metadata.id.rawValue
        self.displayName = metadata.displayNameZh
        self.symbol = metadata.symbol
        self.marketShortCode = metadata.marketId.shortCode
        self.venueMIC = metadata.id.venueMIC
        self.isIndex = metadata.isIndex
    }

    public init?(instrumentID: InstrumentID) {
        if let meta = DefaultCatalog.metadata(for: instrumentID) {
            self.init(metadata: meta)
            return
        }
        let market = instrumentID.marketId ?? .xnas
        let fallback = InstrumentMetadata(
            id: instrumentID,
            displayNameZh: instrumentID.symbol,
            displayNameEn: instrumentID.symbol,
            marketId: market,
            currency: market.defaultCurrency,
            isIndex: instrumentID.type == .index
        )
        self.init(metadata: fallback)
    }

    public var instrumentID: InstrumentID? {
        InstrumentID(rawValue: id)
    }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(displayName)",
            subtitle: "\(marketShortCode) · \(symbol) (\(venueMIC))"
        )
    }

    public static let allBuiltIn: [InstrumentAppEntity] = DefaultCatalog.allInstruments.map {
        InstrumentAppEntity(metadata: $0)
    }
}

/// Static catalog + optional local UserConfig query ensuring multi-instance instrument selection works without App Group.
@available(watchOS 10.0, iOS 17.0, *)
public struct InstrumentEntityQuery: EntityQuery, Sendable {
    public init() {}

    public func entities(for identifiers: [InstrumentAppEntity.ID]) async throws -> [InstrumentAppEntity] {
        let pool = mergedCandidateEntities()
        let lookup = Dictionary(uniqueKeysWithValues: pool.map { ($0.id, $0) })
        return identifiers.compactMap { raw in
            if let hit = lookup[raw] {
                return hit
            }
            if let parsed = InstrumentID(rawValue: raw) {
                return InstrumentAppEntity(instrumentID: parsed)
            }
            return nil
        }
    }

    public func suggestedEntities() async throws -> [InstrumentAppEntity] {
        mergedCandidateEntities()
    }

    public func defaultResult() async -> InstrumentAppEntity? {
        InstrumentAppEntity.allBuiltIn.first { $0.id == "XNAS:INDEX:SPX" } ?? InstrumentAppEntity.allBuiltIn.first
    }

    private func mergedCandidateEntities() -> [InstrumentAppEntity] {
        var result = InstrumentAppEntity.allBuiltIn
        var seen = Set(result.map(\.id))

        let configURL = SharedContainerResolver.configFileURL()
        if let data = try? Data(contentsOf: configURL) {
            let iso = JSONDecoder()
            iso.dateDecodingStrategy = .iso8601
            if let config = (try? iso.decode(UserConfig.self, from: data))
                ?? (try? JSONDecoder().decode(UserConfig.self, from: data)) {
                for id in config.indexList + config.watchlist where seen.insert(id.rawValue).inserted {
                    if let entity = InstrumentAppEntity(instrumentID: id) {
                        result.append(entity)
                    }
                }
            }
        }
        return result
    }
}

/// Configuration intent for `MarketCountdownWidget`.
@available(watchOS 10.0, iOS 17.0, *)
public struct SelectMarketIntent: WidgetConfigurationIntent, Sendable {
    public static let title: LocalizedStringResource = "选择市场"
    public static let description = IntentDescription("选择该表盘组件追踪的全球证券市场。")

    @Parameter(title: "市场")
    public var market: MarketAppEntity?

    @Parameter(title: "显示主要指数", default: true)
    public var showPrimaryIndex: Bool

    public init() {}
}

/// Configuration intent for `IndexChangeWidget`.
@available(watchOS 10.0, iOS 17.0, *)
public struct SelectInstrumentIntent: WidgetConfigurationIntent, Sendable {
    public static let title: LocalizedStringResource = "选择标的"
    public static let description = IntentDescription("选择该表盘组件展示的指数或自选标的。")

    @Parameter(title: "指数或自选")
    public var instrument: InstrumentAppEntity?

    public init() {}
}

/// Configuration intent for `WatchlistSummaryWidget`.
@available(watchOS 10.0, iOS 17.0, *)
public struct WatchlistSummaryIntent: WidgetConfigurationIntent, Sendable {
    public static let title: LocalizedStringResource = "自选摘要设置"
    public static let description = IntentDescription("配置表盘多市场接力与自选涨跌摘要的筛选范围。")

    @Parameter(title: "限定市场")
    public var marketFilter: MarketAppEntity?

    @Parameter(title: "优先展示指数", default: false)
    public var preferIndices: Bool

    public init() {}
}
