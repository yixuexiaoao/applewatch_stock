import Foundation

/// Classification of tradable or tracked financial instruments.
public enum InstrumentType: String, CaseIterable, Codable, Sendable, Hashable {
    case stock = "STOCK"
    case index = "INDEX"
    case etf = "ETF"
    case future = "FUTURE"
    case fx = "FX"
    case crypto = "CRYPTO"
    case unknown = "UNKNOWN"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = InstrumentType(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()) ?? .unknown
    }
}

/// Errors raised when parsing a canonical `InstrumentID`.
public enum InstrumentIDError: Error, Sendable, Equatable {
    case invalidFormat(String)
    case invalidVenueMIC(String)
    case invalidType(String)
    case invalidSymbol(String)
}

/// Exchange-qualified unique instrument identifier formatted as `MIC:TYPE:SYMBOL`.
/// Prevents cross-market collisions such as `XSHG:INDEX:000001` vs `XSHE:STOCK:000001`.
public struct InstrumentID: Codable, Sendable, Equatable, Hashable, Identifiable, CustomStringConvertible {
    public let venueMIC: String
    public let type: InstrumentType
    public let symbol: String

    public var rawValue: String {
        "\(venueMIC):\(type.rawValue):\(symbol)"
    }

    public var id: String { rawValue }
    public var description: String { rawValue }

    /// Resolves the associated built-in `MarketID` when this MIC belongs to a supported calendar.
    public var marketId: MarketID? {
        MarketID.from(venueMIC: venueMIC)
    }

    /// Direct memberwise initializer normalizing MIC to uppercase and trimming whitespace.
    public init(venueMIC: String, type: InstrumentType, symbol: String) {
        self.venueMIC = venueMIC.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.type = type
        self.symbol = symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    /// Strictly parses `MIC:TYPE:SYMBOL`.
    public init(parsing rawValue: String) throws {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3 else {
            throw InstrumentIDError.invalidFormat(rawValue)
        }

        let mic = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard Self.isValidVenueMIC(mic) else {
            throw InstrumentIDError.invalidVenueMIC(String(parts[0]))
        }

        let typeRaw = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let parsedType = InstrumentType(rawValue: typeRaw), parsedType != .unknown else {
            throw InstrumentIDError.invalidType(String(parts[1]))
        }

        let sym = String(parts[2]).trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard Self.isValidSymbol(sym) else {
            throw InstrumentIDError.invalidSymbol(String(parts[2]))
        }

        self.venueMIC = mic
        self.type = parsedType
        self.symbol = sym
    }

    public init?(rawValue: String) {
        try? self.init(parsing: rawValue)
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let rawString = try? single.decode(String.self) {
            try self.init(parsing: rawString)
            return
        }
        enum CodingKeys: String, CodingKey {
            case venueMIC, type, symbol
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let mic = try container.decode(String.self, forKey: .venueMIC)
        let type = try container.decode(InstrumentType.self, forKey: .type)
        let symbol = try container.decode(String.self, forKey: .symbol)
        let reconstructed = "\(mic):\(type.rawValue):\(symbol)"
        try self.init(parsing: reconstructed)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    private static func isValidVenueMIC(_ mic: String) -> Bool {
        guard (3...10).contains(mic.count) else { return false }
        return mic.unicodeScalars.allSatisfy { scalar in
            (scalar >= "A" && scalar <= "Z") || (scalar >= "0" && scalar <= "9")
        }
    }

    private static func isValidSymbol(_ symbol: String) -> Bool {
        guard !symbol.isEmpty, symbol.count <= 32 else { return false }
        return symbol.unicodeScalars.allSatisfy { scalar in
            let isAlnum = (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
            let isAllowedPunctuation = scalar == "." || scalar == "-" || scalar == "_" || scalar == "^"
            return isAlnum || isAllowedPunctuation
        }
    }
}

/// Static catalog metadata and provider symbol mappings for an instrument.
public struct InstrumentMetadata: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: InstrumentID
    public let displayNameZh: String
    public let displayNameEn: String
    public let marketId: MarketID
    public let currency: String
    public let isIndex: Bool
    public let defaultProviderSymbols: [String: String]

    public var symbol: String { id.symbol }

    public init(
        id: InstrumentID,
        displayNameZh: String,
        displayNameEn: String,
        marketId: MarketID,
        currency: String,
        isIndex: Bool,
        defaultProviderSymbols: [String: String] = [:]
    ) {
        self.id = id
        self.displayNameZh = displayNameZh
        self.displayNameEn = displayNameEn
        self.marketId = marketId
        self.currency = currency
        self.isIndex = isIndex
        self.defaultProviderSymbols = defaultProviderSymbols
    }

    /// Returns the provider-specific symbol override if configured, falling back to `id.symbol`.
    public func providerSymbol(for provider: String) -> String {
        defaultProviderSymbols[provider] ?? id.symbol
    }
}

/// Data freshness and trust classification for displayed quotes.
public enum QuoteQuality: String, CaseIterable, Codable, Sendable, Hashable {
    case realtime = "REALTIME"
    case delayed = "DELAYED"
    case eod = "EOD"
    case stale = "STALE"
    case unavailable = "UNAVAILABLE"
    case demoPreview = "DEMO_PREVIEW"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = QuoteQuality(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()) ?? .unavailable
    }

    public func localizedLabelZh(delaySeconds: Int? = nil) -> String {
        switch self {
        case .realtime:
            return "实时"
        case .delayed:
            if let delaySeconds, delaySeconds > 0 {
                let mins = max(1, Int((Double(delaySeconds) / 60.0).rounded()))
                return "延迟\(mins)分"
            }
            return "延迟未知"
        case .eod:
            return "收盘"
        case .stale:
            return "数据陈旧"
        case .unavailable:
            return "暂无行情"
        case .demoPreview:
            return "模拟预览"
        }
    }
}

/// Sanitized market quote snapshot with explicit provenance, timestamps, and extended-hours deltas.
public struct QuoteSnapshot: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: InstrumentID { instrumentID }
    public let instrumentID: InstrumentID
    public let displayName: String
    public let price: Double
    public let currency: String
    public let previousRegularClose: Double?
    public let change: Double?
    public let changePercent: Double?
    public let extendedPrice: Double?
    public let extendedChange: Double?
    public let extendedChangePercent: Double?
    public let extendedBasisLabel: String?
    public let session: SessionType
    public let sourceTimestamp: Date
    public let receivedAt: Date
    public let provider: String
    public let quality: QuoteQuality
    public let delaySeconds: Int?
    public let dayHigh: Double?
    public let dayLow: Double?
    public let volume: Double?

    public init(
        instrumentID: InstrumentID,
        displayName: String,
        price: Double,
        currency: String,
        previousRegularClose: Double? = nil,
        change: Double? = nil,
        changePercent: Double? = nil,
        extendedPrice: Double? = nil,
        extendedChange: Double? = nil,
        extendedChangePercent: Double? = nil,
        extendedBasisLabel: String? = nil,
        session: SessionType = .unknown,
        sourceTimestamp: Date,
        receivedAt: Date,
        provider: String,
        quality: QuoteQuality,
        delaySeconds: Int? = nil,
        dayHigh: Double? = nil,
        dayLow: Double? = nil,
        volume: Double? = nil
    ) {
        self.instrumentID = instrumentID
        self.displayName = displayName
        self.price = price
        self.currency = currency
        self.previousRegularClose = previousRegularClose
        self.change = change
        self.changePercent = changePercent
        self.extendedPrice = extendedPrice
        self.extendedChange = extendedChange
        self.extendedChangePercent = extendedChangePercent
        self.extendedBasisLabel = extendedBasisLabel
        self.session = session
        self.sourceTimestamp = sourceTimestamp
        self.receivedAt = receivedAt
        self.provider = provider
        self.quality = quality
        self.delaySeconds = delaySeconds
        self.dayHigh = dayHigh
        self.dayLow = dayLow
        self.volume = volume
    }

    /// Returns a copy with updated `quality`, preserving all underlying quote measurements.
    public func withQuality(_ newQuality: QuoteQuality) -> QuoteSnapshot {
        QuoteSnapshot(
            instrumentID: instrumentID,
            displayName: displayName,
            price: price,
            currency: currency,
            previousRegularClose: previousRegularClose,
            change: change,
            changePercent: changePercent,
            extendedPrice: extendedPrice,
            extendedChange: extendedChange,
            extendedChangePercent: extendedChangePercent,
            extendedBasisLabel: extendedBasisLabel,
            session: session,
            sourceTimestamp: sourceTimestamp,
            receivedAt: receivedAt,
            provider: provider,
            quality: newQuality,
            delaySeconds: delaySeconds,
            dayHigh: dayHigh,
            dayLow: dayLow,
            volume: volume
        )
    }
}

/// Single price sample on an intraday sparkline series.
public struct IntradayPoint: Codable, Sendable, Equatable, Hashable {
    public let timestamp: Date
    public let price: Double

    public init(timestamp: Date, price: Double) {
        self.timestamp = timestamp
        self.price = price
    }
}

/// Intraday price series for sparkline rendering (never fabricated when unavailable).
public struct IntradaySeries: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: InstrumentID { instrumentID }
    public let instrumentID: InstrumentID
    public let currency: String
    public let previousRegularClose: Double?
    public let points: [IntradayPoint]
    public let provider: String
    public let quality: QuoteQuality
    public let delaySeconds: Int?
    public let sampledAt: Date

    public init(
        instrumentID: InstrumentID,
        currency: String,
        previousRegularClose: Double? = nil,
        points: [IntradayPoint],
        provider: String,
        quality: QuoteQuality,
        delaySeconds: Int? = nil,
        sampledAt: Date
    ) {
        self.instrumentID = instrumentID
        self.currency = currency
        self.previousRegularClose = previousRegularClose
        self.points = points
        self.provider = provider
        self.quality = quality
        self.delaySeconds = delaySeconds
        self.sampledAt = sampledAt
    }
}

/// Built-in default catalog covering all five markets' benchmark indices and representative equities.
public enum DefaultCatalog {
    public static let defaultIndices: [InstrumentMetadata] = [
        // A-Shares
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XSHG", type: .index, symbol: "000001"),
            displayNameZh: "上证指数",
            displayNameEn: "SSE Composite Index",
            marketId: .xshg,
            currency: "CNY",
            isIndex: true,
            defaultProviderSymbols: ["twelveData": "000001.SS", "finnhub": "000001.SS", "serverBridge": "XSHG:INDEX:000001"]
        ),
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XSHE", type: .index, symbol: "399001"),
            displayNameZh: "深证成指",
            displayNameEn: "SZSE Component Index",
            marketId: .xshg,
            currency: "CNY",
            isIndex: true,
            defaultProviderSymbols: ["twelveData": "399001.SZ", "finnhub": "399001.SZ", "serverBridge": "XSHE:INDEX:399001"]
        ),
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XSHE", type: .index, symbol: "399006"),
            displayNameZh: "创业板指",
            displayNameEn: "ChiNext Index",
            marketId: .xshg,
            currency: "CNY",
            isIndex: true,
            defaultProviderSymbols: ["twelveData": "399006.SZ", "finnhub": "399006.SZ", "serverBridge": "XSHE:INDEX:399006"]
        ),
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XSHG", type: .index, symbol: "000300"),
            displayNameZh: "沪深300",
            displayNameEn: "CSI 300 Index",
            marketId: .xshg,
            currency: "CNY",
            isIndex: true,
            defaultProviderSymbols: ["twelveData": "000300.SS", "finnhub": "000300.SS", "serverBridge": "XSHG:INDEX:000300"]
        ),
        // Hong Kong
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XHKG", type: .index, symbol: "HSI"),
            displayNameZh: "恒生指数",
            displayNameEn: "Hang Seng Index",
            marketId: .xhkg,
            currency: "HKD",
            isIndex: true,
            defaultProviderSymbols: ["twelveData": "HSI", "finnhub": "^HSI", "serverBridge": "XHKG:INDEX:HSI"]
        ),
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XHKG", type: .index, symbol: "HSTECH"),
            displayNameZh: "恒生科技",
            displayNameEn: "Hang Seng TECH Index",
            marketId: .xhkg,
            currency: "HKD",
            isIndex: true,
            defaultProviderSymbols: ["twelveData": "HSTECH", "finnhub": "^HSTECH", "serverBridge": "XHKG:INDEX:HSTECH"]
        ),
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XHKG", type: .index, symbol: "HSCEI"),
            displayNameZh: "国企指数",
            displayNameEn: "Hang Seng China Enterprises",
            marketId: .xhkg,
            currency: "HKD",
            isIndex: true,
            defaultProviderSymbols: ["twelveData": "HSCEI", "finnhub": "^HSCE", "serverBridge": "XHKG:INDEX:HSCEI"]
        ),
        // US Equities
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XNAS", type: .index, symbol: "SPX"),
            displayNameZh: "标普500",
            displayNameEn: "S&P 500",
            marketId: .xnas,
            currency: "USD",
            isIndex: true,
            defaultProviderSymbols: ["twelveData": "SPX", "finnhub": "^GSPC", "serverBridge": "XNAS:INDEX:SPX"]
        ),
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XNAS", type: .index, symbol: "IXIC"),
            displayNameZh: "纳斯达克",
            displayNameEn: "Nasdaq Composite",
            marketId: .xnas,
            currency: "USD",
            isIndex: true,
            defaultProviderSymbols: ["twelveData": "IXIC", "finnhub": "^IXIC", "serverBridge": "XNAS:INDEX:IXIC"]
        ),
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XNAS", type: .index, symbol: "NDX"),
            displayNameZh: "纳指100",
            displayNameEn: "Nasdaq 100",
            marketId: .xnas,
            currency: "USD",
            isIndex: true,
            defaultProviderSymbols: ["twelveData": "NDX", "finnhub": "^NDX", "serverBridge": "XNAS:INDEX:NDX"]
        ),
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XNYS", type: .index, symbol: "DJI"),
            displayNameZh: "道琼斯",
            displayNameEn: "Dow Jones Industrial Average",
            marketId: .xnas,
            currency: "USD",
            isIndex: true,
            defaultProviderSymbols: ["twelveData": "DJI", "finnhub": "^DJI", "serverBridge": "XNYS:INDEX:DJI"]
        ),
        // Japan
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XTKS", type: .index, symbol: "N225"),
            displayNameZh: "日经225",
            displayNameEn: "Nikkei 225",
            marketId: .xtks,
            currency: "JPY",
            isIndex: true,
            defaultProviderSymbols: ["twelveData": "N225", "finnhub": "^N225", "serverBridge": "XTKS:INDEX:N225"]
        ),
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XTKS", type: .index, symbol: "TOPIX"),
            displayNameZh: "东证指数",
            displayNameEn: "TOPIX",
            marketId: .xtks,
            currency: "JPY",
            isIndex: true,
            defaultProviderSymbols: ["twelveData": "TOPIX", "finnhub": "^TOPX", "serverBridge": "XTKS:INDEX:TOPIX"]
        ),
        // Korea
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XKRX", type: .index, symbol: "KS11"),
            displayNameZh: "韩国综合",
            displayNameEn: "KOSPI",
            marketId: .xkrx,
            currency: "KRW",
            isIndex: true,
            defaultProviderSymbols: ["twelveData": "KS11", "finnhub": "^KS11", "serverBridge": "XKRX:INDEX:KS11"]
        ),
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XKRX", type: .index, symbol: "KQ11"),
            displayNameZh: "科斯达克",
            displayNameEn: "KOSDAQ",
            marketId: .xkrx,
            currency: "KRW",
            isIndex: true,
            defaultProviderSymbols: ["twelveData": "KQ11", "finnhub": "^KQ11", "serverBridge": "XKRX:INDEX:KQ11"]
        )
    ]

    public static let defaultWatchlist: [InstrumentMetadata] = [
        // US Representative Stocks
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "AAPL"),
            displayNameZh: "苹果",
            displayNameEn: "Apple Inc.",
            marketId: .xnas,
            currency: "USD",
            isIndex: false,
            defaultProviderSymbols: ["twelveData": "AAPL", "finnhub": "AAPL", "serverBridge": "XNAS:STOCK:AAPL"]
        ),
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "MSFT"),
            displayNameZh: "微软",
            displayNameEn: "Microsoft Corp.",
            marketId: .xnas,
            currency: "USD",
            isIndex: false,
            defaultProviderSymbols: ["twelveData": "MSFT", "finnhub": "MSFT", "serverBridge": "XNAS:STOCK:MSFT"]
        ),
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "NVDA"),
            displayNameZh: "英伟达",
            displayNameEn: "NVIDIA Corp.",
            marketId: .xnas,
            currency: "USD",
            isIndex: false,
            defaultProviderSymbols: ["twelveData": "NVDA", "finnhub": "NVDA", "serverBridge": "XNAS:STOCK:NVDA"]
        ),
        // Hong Kong Representative Stocks
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XHKG", type: .stock, symbol: "0700.HK"),
            displayNameZh: "腾讯控股",
            displayNameEn: "Tencent Holdings",
            marketId: .xhkg,
            currency: "HKD",
            isIndex: false,
            defaultProviderSymbols: ["twelveData": "0700:HKEX", "finnhub": "0700.HK", "serverBridge": "XHKG:STOCK:0700.HK"]
        ),
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XHKG", type: .stock, symbol: "9988.HK"),
            displayNameZh: "阿里巴巴-W",
            displayNameEn: "Alibaba Group",
            marketId: .xhkg,
            currency: "HKD",
            isIndex: false,
            defaultProviderSymbols: ["twelveData": "9988:HKEX", "finnhub": "9988.HK", "serverBridge": "XHKG:STOCK:9988.HK"]
        ),
        // A-Shares Representative Stocks (note 000001 on XSHE isolated from XSHG:INDEX:000001)
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XSHG", type: .stock, symbol: "600519"),
            displayNameZh: "贵州茅台",
            displayNameEn: "Kweichow Moutai",
            marketId: .xshg,
            currency: "CNY",
            isIndex: false,
            defaultProviderSymbols: ["twelveData": "600519:SS", "finnhub": "600519.SS", "alias": "600519.SS", "serverBridge": "XSHG:STOCK:600519"]
        ),
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XSHE", type: .stock, symbol: "000001"),
            displayNameZh: "平安银行",
            displayNameEn: "Ping An Bank",
            marketId: .xshg,
            currency: "CNY",
            isIndex: false,
            defaultProviderSymbols: ["twelveData": "000001:SZ", "finnhub": "000001.SZ", "alias": "000001.SZ", "serverBridge": "XSHE:STOCK:000001"]
        ),
        // Japan Representative Stock
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XTKS", type: .stock, symbol: "7203.T"),
            displayNameZh: "丰田汽车",
            displayNameEn: "Toyota Motor Corp.",
            marketId: .xtks,
            currency: "JPY",
            isIndex: false,
            defaultProviderSymbols: ["twelveData": "7203:TSE", "finnhub": "7203.T", "serverBridge": "XTKS:STOCK:7203.T"]
        ),
        // Korea Representative Stock
        InstrumentMetadata(
            id: InstrumentID(venueMIC: "XKRX", type: .stock, symbol: "005930.KS"),
            displayNameZh: "三星电子",
            displayNameEn: "Samsung Electronics",
            marketId: .xkrx,
            currency: "KRW",
            isIndex: false,
            defaultProviderSymbols: ["twelveData": "005930:KRX", "finnhub": "005930.KS", "serverBridge": "XKRX:STOCK:005930.KS"]
        )
    ]

    public static let allInstruments: [InstrumentMetadata] = defaultIndices + defaultWatchlist

    private static let byID: [InstrumentID: InstrumentMetadata] = {
        Dictionary(uniqueKeysWithValues: allInstruments.map { ($0.id, $0) })
    }()

    public static func metadata(for id: InstrumentID) -> InstrumentMetadata? {
        byID[id]
    }

    public static func indices(for marketId: MarketID) -> [InstrumentMetadata] {
        defaultIndices.filter { $0.marketId == marketId }
    }

    public static func stocks(for marketId: MarketID) -> [InstrumentMetadata] {
        defaultWatchlist.filter { $0.marketId == marketId }
    }

    public static func search(_ query: String, marketId: MarketID? = nil) -> [InstrumentMetadata] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pool = marketId.map { m in allInstruments.filter { $0.marketId == m } } ?? allInstruments
        guard !q.isEmpty else { return pool }

        return pool.filter { item in
            item.id.rawValue.lowercased().contains(q)
                || item.id.symbol.lowercased().contains(q)
                || item.displayNameZh.lowercased().contains(q)
                || item.displayNameEn.lowercased().contains(q)
                || item.defaultProviderSymbols.values.contains { $0.lowercased().contains(q) }
        }
    }
}
