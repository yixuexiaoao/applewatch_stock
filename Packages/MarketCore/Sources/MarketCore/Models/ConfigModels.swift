import Foundation

/// Color polarity preference for positive and negative price movements.
public enum ColorConvention: String, CaseIterable, Codable, Sendable, Hashable {
    case chinaRedUp = "CHINA_RED_UP"
    case internationalGreenUp = "INTERNATIONAL_GREEN_UP"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = ColorConvention(rawValue: raw.uppercased()) ?? .chinaRedUp
    }
}

/// Timezone used when rendering timestamps on screen.
public enum TimezoneDisplayMode: String, CaseIterable, Codable, Sendable, Hashable {
    case beijing = "BEIJING"
    case device = "DEVICE"
    case exchange = "EXCHANGE"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = TimezoneDisplayMode(rawValue: raw.uppercased()) ?? .beijing
    }

    /// Resolves the TimeZone to use for formatting a market's timestamps.
    public func resolveTimeZone(exchangeTimeZone: TimeZone, deviceTimeZone: TimeZone = .current) -> TimeZone {
        switch self {
        case .beijing:
            return TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600) ?? .gmt
        case .device:
            return deviceTimeZone
        case .exchange:
            return exchangeTimeZone
        }
    }
}

/// Display format for price changes on compact widgets and watchOS complications.
public enum ChangeDisplayFormat: String, CaseIterable, Codable, Sendable, Hashable {
    case percent = "PERCENT"
    case amount = "AMOUNT"
    case both = "BOTH"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = ChangeDisplayFormat(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()) ?? .percent
    }

    public var localizedTitleZh: String {
        switch self {
        case .percent: return "涨跌幅"
        case .amount: return "涨跌额"
        case .both: return "涨跌额+涨跌幅"
        }
    }
}

/// Visual layout preset for watchOS complications across rectangular, circular, and corner slots.
public enum ComplicationStyle: String, CaseIterable, Codable, Sendable, Hashable {
    case ringStocks = "RING_STOCKS"
    case splitClockStocks = "SPLIT_CLOCK_STOCKS"
    case timelineBar = "TIMELINE_BAR"
    case classicCompact = "CLASSIC_COMPACT"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = ComplicationStyle(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()) ?? .ringStocks
    }

    public var localizedTitleZh: String {
        switch self {
        case .ringStocks: return "圆环+自选"
        case .splitClockStocks: return "左时钟右自选"
        case .timelineBar: return "时段进度条"
        case .classicCompact: return "经典紧凑"
        }
    }

    public var shortDescriptionZh: String {
        switch self {
        case .ringStocks: return "左侧圆环显示时段与结束时间，右侧显示当地时间与自选"
        case .splitClockStocks: return "左侧大号数字时间与倒计时，右侧展示自选涨跌"
        case .timelineBar: return "顶栏时间、中栏阶段进度条、底栏股票速览"
        case .classicCompact: return "去冗余经典行排布，信息简洁完整不截断"
        }
    }
}

/// Quote data source mode configured by the user.
public enum ProviderMode: String, CaseIterable, Codable, Sendable, Hashable {
    case clockOnly = "CLOCK_ONLY"
    case demoPreview = "DEMO_PREVIEW"
    case serverBridge = "SERVER_BRIDGE"
    case twelveData = "TWELVE_DATA"
    case finnhub = "FINNHUB"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = ProviderMode(rawValue: raw.uppercased()) ?? .clockOnly
    }
}

/// Named grouping of watchlist instruments (P1 feature).
public struct WatchlistGroup: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public var name: String
    public var instrumentIDs: [InstrumentID]
    public var marketFilter: MarketID?

    public init(
        id: String = UUID().uuidString,
        name: String,
        instrumentIDs: [InstrumentID] = [],
        marketFilter: MarketID? = nil
    ) {
        self.id = id
        self.name = name
        self.instrumentIDs = instrumentIDs
        self.marketFilter = marketFilter
    }
}

/// Scheduled local notification rule for a specific market.
public struct ReminderRule: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public var marketId: MarketID
    public var minutesBeforeOpen: Int?
    public var notifyOnOpen: Bool
    public var notifyOnClose: Bool
    public var enabled: Bool

    public init(
        id: String = UUID().uuidString,
        marketId: MarketID,
        minutesBeforeOpen: Int? = nil,
        notifyOnOpen: Bool = false,
        notifyOnClose: Bool = false,
        enabled: Bool = true
    ) {
        self.id = id
        self.marketId = marketId
        self.minutesBeforeOpen = minutesBeforeOpen
        self.notifyOnOpen = notifyOnOpen
        self.notifyOnClose = notifyOnClose
        self.enabled = enabled
    }
}

/// Versioned user preferences synchronized across iPhone, Apple Watch, and optional server bridge.
/// Never stores plaintext API keys or credentials.
public struct UserConfig: Codable, Sendable, Equatable, Hashable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var revision: Int
    public var originDevice: String
    public var updatedAt: Date
    public var selectedMarkets: [MarketID]
    public var pinnedMarket: MarketID?
    public var watchlist: [InstrumentID]
    public var watchlistGroups: [WatchlistGroup]
    public var indexList: [InstrumentID]
    public var displayTimezone: TimezoneDisplayMode
    public var colorConvention: ColorConvention
    public var showPrice: Bool
    public var showSeconds: Bool
    public var compactWatchLayout: Bool
    public var remindersEnabled: Bool
    public var reminderRules: [ReminderRule]
    public var providerMode: ProviderMode
    public var serverBaseURL: String?
    public var lowDataModeAware: Bool
    public var usIncludeOvernight: Bool
    public var complicationMarket: MarketID
    public var complicationStockCount: Int
    public var complicationStocks: [InstrumentID]
    public var complicationChangeFormat: ChangeDisplayFormat
    public var complicationShowExchangeTime: Bool
    public var complicationStyle: ComplicationStyle

    public init(
        schemaVersion: Int = UserConfig.currentSchemaVersion,
        revision: Int = 1,
        originDevice: String = "local",
        updatedAt: Date = Date(),
        selectedMarkets: [MarketID] = MarketID.allCases,
        pinnedMarket: MarketID? = nil,
        watchlist: [InstrumentID] = DefaultCatalog.defaultWatchlist.map(\.id),
        watchlistGroups: [WatchlistGroup] = [],
        indexList: [InstrumentID] = DefaultCatalog.defaultIndices.map(\.id),
        displayTimezone: TimezoneDisplayMode = .beijing,
        colorConvention: ColorConvention = .chinaRedUp,
        showPrice: Bool = true,
        showSeconds: Bool = false,
        compactWatchLayout: Bool = false,
        remindersEnabled: Bool = false,
        reminderRules: [ReminderRule] = [],
        providerMode: ProviderMode = .clockOnly,
        serverBaseURL: String? = nil,
        lowDataModeAware: Bool = true,
        usIncludeOvernight: Bool = true,
        complicationMarket: MarketID = .xnas,
        complicationStockCount: Int = 2,
        complicationStocks: [InstrumentID] = [
            InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "AAPL"),
            InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "NVDA")
        ],
        complicationChangeFormat: ChangeDisplayFormat = .percent,
        complicationShowExchangeTime: Bool = true,
        complicationStyle: ComplicationStyle = .ringStocks
    ) {
        self.schemaVersion = schemaVersion
        self.revision = revision
        self.originDevice = originDevice
        self.updatedAt = updatedAt
        self.selectedMarkets = selectedMarkets
        self.pinnedMarket = pinnedMarket
        self.watchlist = watchlist
        self.watchlistGroups = watchlistGroups
        self.indexList = indexList
        self.displayTimezone = displayTimezone
        self.colorConvention = colorConvention
        self.showPrice = showPrice
        self.showSeconds = showSeconds
        self.compactWatchLayout = compactWatchLayout
        self.remindersEnabled = remindersEnabled
        self.reminderRules = reminderRules
        self.providerMode = providerMode
        self.serverBaseURL = serverBaseURL
        self.lowDataModeAware = lowDataModeAware
        self.usIncludeOvernight = usIncludeOvernight
        self.complicationMarket = complicationMarket
        self.complicationStockCount = complicationStockCount
        self.complicationStocks = complicationStocks
        self.complicationChangeFormat = complicationChangeFormat
        self.complicationShowExchangeTime = complicationShowExchangeTime
        self.complicationStyle = complicationStyle
    }

    public static let `default` = UserConfig()

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case revision
        case originDevice
        case updatedAt
        case selectedMarkets
        case pinnedMarket
        case watchlist
        case watchlistGroups
        case indexList
        case displayTimezone
        case colorConvention
        case showPrice
        case showSeconds
        case compactWatchLayout
        case remindersEnabled
        case reminderRules
        case providerMode
        case serverBaseURL
        case lowDataModeAware
        case usIncludeOvernight
        case complicationMarket
        case complicationStockCount
        case complicationStocks
        case complicationChangeFormat
        case complicationShowExchangeTime
        case complicationStyle
    }

    /// Fault-tolerant decoder preserving defaults for fields missing in older schema payloads.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = UserConfig.default

        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? defaults.schemaVersion
        self.revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? defaults.revision
        self.originDevice = try c.decodeIfPresent(String.self, forKey: .originDevice) ?? defaults.originDevice
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? defaults.updatedAt
        self.selectedMarkets = try c.decodeIfPresent([MarketID].self, forKey: .selectedMarkets) ?? defaults.selectedMarkets
        self.pinnedMarket = try c.decodeIfPresent(MarketID.self, forKey: .pinnedMarket)
        self.watchlist = try c.decodeIfPresent([InstrumentID].self, forKey: .watchlist) ?? defaults.watchlist
        self.watchlistGroups = try c.decodeIfPresent([WatchlistGroup].self, forKey: .watchlistGroups) ?? defaults.watchlistGroups
        self.indexList = try c.decodeIfPresent([InstrumentID].self, forKey: .indexList) ?? defaults.indexList
        self.displayTimezone = try c.decodeIfPresent(TimezoneDisplayMode.self, forKey: .displayTimezone) ?? defaults.displayTimezone
        self.colorConvention = try c.decodeIfPresent(ColorConvention.self, forKey: .colorConvention) ?? defaults.colorConvention
        self.showPrice = try c.decodeIfPresent(Bool.self, forKey: .showPrice) ?? defaults.showPrice
        self.showSeconds = try c.decodeIfPresent(Bool.self, forKey: .showSeconds) ?? defaults.showSeconds
        self.compactWatchLayout = try c.decodeIfPresent(Bool.self, forKey: .compactWatchLayout) ?? defaults.compactWatchLayout
        self.remindersEnabled = try c.decodeIfPresent(Bool.self, forKey: .remindersEnabled) ?? false
        self.reminderRules = try c.decodeIfPresent([ReminderRule].self, forKey: .reminderRules) ?? defaults.reminderRules
        self.providerMode = try c.decodeIfPresent(ProviderMode.self, forKey: .providerMode) ?? .clockOnly
        self.serverBaseURL = try c.decodeIfPresent(String.self, forKey: .serverBaseURL)
        self.lowDataModeAware = try c.decodeIfPresent(Bool.self, forKey: .lowDataModeAware) ?? true
        self.usIncludeOvernight = try c.decodeIfPresent(Bool.self, forKey: .usIncludeOvernight) ?? defaults.usIncludeOvernight
        self.complicationMarket = try c.decodeIfPresent(MarketID.self, forKey: .complicationMarket) ?? defaults.complicationMarket
        self.complicationStockCount = try c.decodeIfPresent(Int.self, forKey: .complicationStockCount) ?? defaults.complicationStockCount
        self.complicationStocks = try c.decodeIfPresent([InstrumentID].self, forKey: .complicationStocks) ?? defaults.complicationStocks
        self.complicationChangeFormat = try c.decodeIfPresent(ChangeDisplayFormat.self, forKey: .complicationChangeFormat) ?? defaults.complicationChangeFormat
        self.complicationShowExchangeTime = try c.decodeIfPresent(Bool.self, forKey: .complicationShowExchangeTime) ?? defaults.complicationShowExchangeTime
        self.complicationStyle = try c.decodeIfPresent(ComplicationStyle.self, forKey: .complicationStyle) ?? defaults.complicationStyle
    }
}

/// Deterministic schema migration and multi-device conflict resolution for `UserConfig`.
public enum ConfigMerger {
    /// Migrates older schema payloads and normalizes duplicates or invalid field bounds.
    public static func migrateIfNeeded(_ raw: UserConfig) -> UserConfig {
        var config = raw
        config.schemaVersion = UserConfig.currentSchemaVersion
        config.revision = max(1, config.revision)

        if config.originDevice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            config.originDevice = "local"
        }

        config.selectedMarkets = deduplicatePreservingOrder(config.selectedMarkets)
        if config.selectedMarkets.isEmpty {
            config.selectedMarkets = MarketID.allCases
        }

        config.watchlist = deduplicatePreservingOrder(config.watchlist)
        config.indexList = deduplicatePreservingOrder(config.indexList)
        config.complicationStockCount = max(0, min(2, config.complicationStockCount))
        config.complicationStocks = deduplicatePreservingOrder(config.complicationStocks)

        config.watchlistGroups = deduplicateGroups(config.watchlistGroups)
        config.reminderRules = config.reminderRules.map { rule in
            var normalized = rule
            if let mins = normalized.minutesBeforeOpen {
                normalized.minutesBeforeOpen = max(1, min(180, mins))
            }
            return normalized
        }

        if let url = config.serverBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines) {
            config.serverBaseURL = url.isEmpty ? nil : url
        }

        return config
    }

    /// Merges two configs deterministically without accidental data loss.
    /// Higher `revision` wins as authoritative state; equal revisions union-merge lists and advance revision.
    public static func merge(local rawLocal: UserConfig, remote rawRemote: UserConfig) -> UserConfig {
        let local = migrateIfNeeded(rawLocal)
        let remote = migrateIfNeeded(rawRemote)

        if local == remote {
            return local
        }

        if remote.revision > local.revision {
            return remote
        }
        if local.revision > remote.revision {
            return local
        }

        // Equal revision tie: choose scalar preferences deterministically, union-merge lists so nothing is silently lost.
        let remotePreferred: Bool
        if remote.updatedAt != local.updatedAt {
            remotePreferred = remote.updatedAt > local.updatedAt
        } else {
            remotePreferred = remote.originDevice >= local.originDevice
        }

        var merged = remotePreferred ? remote : local
        let secondary = remotePreferred ? local : remote

        merged.selectedMarkets = deduplicatePreservingOrder(merged.selectedMarkets + secondary.selectedMarkets)
        merged.watchlist = deduplicatePreservingOrder(merged.watchlist + secondary.watchlist)
        merged.indexList = deduplicatePreservingOrder(merged.indexList + secondary.indexList)
        merged.watchlistGroups = mergeGroups(primary: merged.watchlistGroups, secondary: secondary.watchlistGroups)
        merged.reminderRules = mergeReminderRules(primary: merged.reminderRules, secondary: secondary.reminderRules)
        merged.revision = max(local.revision, remote.revision) + 1
        merged.updatedAt = max(local.updatedAt, remote.updatedAt)
        return migrateIfNeeded(merged)
    }

    private static func deduplicatePreservingOrder<T: Hashable>(_ items: [T]) -> [T] {
        var seen = Set<T>()
        var result: [T] = []
        result.reserveCapacity(items.count)
        for item in items where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    private static func deduplicateGroups(_ groups: [WatchlistGroup]) -> [WatchlistGroup] {
        var seenIDs = Set<String>()
        var result: [WatchlistGroup] = []
        for var group in groups {
            guard seenIDs.insert(group.id).inserted else { continue }
            group.instrumentIDs = deduplicatePreservingOrder(group.instrumentIDs)
            result.append(group)
        }
        return result
    }

    private static func mergeGroups(primary: [WatchlistGroup], secondary: [WatchlistGroup]) -> [WatchlistGroup] {
        var byID: [String: WatchlistGroup] = [:]
        var orderedIDs: [String] = []

        for group in primary {
            byID[group.id] = group
            orderedIDs.append(group.id)
        }
        for group in secondary {
            if var existing = byID[group.id] {
                existing.instrumentIDs = deduplicatePreservingOrder(existing.instrumentIDs + group.instrumentIDs)
                byID[group.id] = existing
            } else {
                byID[group.id] = group
                orderedIDs.append(group.id)
            }
        }
        return orderedIDs.compactMap { byID[$0] }
    }

    private static func mergeReminderRules(primary: [ReminderRule], secondary: [ReminderRule]) -> [ReminderRule] {
        var seenIDs = Set(primary.map(\.id))
        var result = primary
        for rule in secondary where seenIDs.insert(rule.id).inserted {
            result.append(rule)
        }
        return result
    }
}
