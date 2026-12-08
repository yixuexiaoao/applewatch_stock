import Foundation

/// Standard API v1 error payload returned by MarketWrist server bridge.
public struct APIErrorPayload: Codable, Sendable, Equatable {
    public let code: String
    public let message: String
    public let retryAfter: TimeInterval?
    public let requestId: String?

    public init(code: String, message: String, retryAfter: TimeInterval? = nil, requestId: String? = nil) {
        self.code = code
        self.message = message
        self.retryAfter = retryAfter
        self.requestId = requestId
    }

    private enum CodingKeys: String, CodingKey {
        case code, message, retryAfter, requestId, requestID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.code = try c.decode(String.self, forKey: .code)
        self.message = try c.decode(String.self, forKey: .message)
        self.retryAfter = try c.decodeIfPresent(TimeInterval.self, forKey: .retryAfter)
        self.requestId = try c.decodeIfPresent(String.self, forKey: .requestId)
            ?? (try c.decodeIfPresent(String.self, forKey: .requestID))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(code, forKey: .code)
        try c.encode(message, forKey: .message)
        try c.encodeIfPresent(retryAfter, forKey: .retryAfter)
        try c.encodeIfPresent(requestId, forKey: .requestId)
    }
}

/// Errors emitted by `QuoteProvider` implementations.
public enum QuoteProviderError: Error, Sendable, Equatable {
    case unauthorized
    case forbidden
    case notFound
    case rateLimited(retryAfterSeconds: TimeInterval?)
    case serviceUnavailable(retryAfterSeconds: TimeInterval?)
    case networkError(String)
    case invalidResponse(String)
    case notModified
    case missingCredentials
    case invalidConfiguration(String)
}

/// Asynchronous market quote and intraday history adapter contract.
public protocol QuoteProvider: Sendable {
    var providerID: String { get }
    var mode: ProviderMode { get }

    func fetchQuotes(
        for instruments: [InstrumentMetadata],
        clock: any ClockProtocol
    ) async throws -> [QuoteSnapshot]

    func fetchIntraday(
        for instrument: InstrumentMetadata,
        clock: any ClockProtocol
    ) async throws -> IntradaySeries?
}

public extension QuoteProvider {
    func fetchQuotes(for instruments: [InstrumentMetadata]) async throws -> [QuoteSnapshot] {
        try await fetchQuotes(for: instruments, clock: SystemClock())
    }

    func fetchIntraday(for instrument: InstrumentMetadata, clock: any ClockProtocol = SystemClock()) async throws -> IntradaySeries? {
        nil
    }
}

/// Pure offline clock provider returning no fabricated quotes.
public struct ClockOnlyQuoteProvider: QuoteProvider {
    public let providerID = "clock-only"
    public let mode: ProviderMode = .clockOnly

    public init() {}

    public func fetchQuotes(
        for instruments: [InstrumentMetadata],
        clock: any ClockProtocol
    ) async throws -> [QuoteSnapshot] {
        []
    }
}

/// Clearly labeled preview provider for UI validation without live API keys.
/// Every generated snapshot carries `.demoPreview` quality and `"demo-preview"` provider attribution.
public struct DemoPreviewQuoteProvider: QuoteProvider {
    public let providerID = "demo-preview"
    public let mode: ProviderMode = .demoPreview

    public init() {}

    public func fetchQuotes(
        for instruments: [InstrumentMetadata],
        clock: any ClockProtocol
    ) async throws -> [QuoteSnapshot] {
        let now = clock.now
        return instruments.compactMap { meta in
            let baseline = Self.referenceBaseline(for: meta.id)
            // Deterministic subtle wave seeded by symbol hash and minute bucket so values stay realistic without random noise.
            let minuteBucket = Int(now.timeIntervalSince1970 / 60.0)
            let seed = abs(meta.id.rawValue.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) })
            let deltaRatio = Double(((minuteBucket + seed) % 21) - 10) * 0.0012
            let price = (baseline * (1.0 + deltaRatio) * 100.0).rounded() / 100.0

            let raw = RawQuotePayload(
                instrumentID: meta.id,
                displayName: meta.displayNameZh,
                price: price,
                currency: meta.isIndex ? "points" : meta.currency,
                previousRegularClose: baseline,
                session: .regular,
                sourceTimestamp: now,
                receivedAt: now,
                provider: providerID,
                quality: .demoPreview,
                delaySeconds: nil
            )
            return QuoteSanitizer.sanitizeOrNil(raw, expectedInstrument: meta)
        }
    }

    public func fetchIntraday(
        for instrument: InstrumentMetadata,
        clock: any ClockProtocol
    ) async throws -> IntradaySeries? {
        let now = clock.now
        let baseline = Self.referenceBaseline(for: instrument.id)
        let seed = Double(abs(instrument.id.rawValue.unicodeScalars.reduce(0) { $0 + Int($1.value) }) % 17)
        let count = 24
        var points: [IntradayPoint] = []
        points.reserveCapacity(count)

        for idx in 0..<count {
            let t = now.addingTimeInterval(Double(idx - count + 1) * 300.0)
            let wave = sin(Double(idx) * 0.45 + seed) * 0.006 + Double(idx - count / 2) * 0.0004
            let price = (baseline * (1.0 + wave) * 100.0).rounded() / 100.0
            points.append(IntradayPoint(timestamp: t, price: price))
        }

        let series = IntradaySeries(
            instrumentID: instrument.id,
            currency: instrument.isIndex ? "points" : instrument.currency,
            previousRegularClose: baseline,
            points: points,
            provider: providerID,
            quality: .demoPreview,
            delaySeconds: nil,
            sampledAt: now
        )
        return QuoteSanitizer.sanitizeIntraday(series)
    }

    private static func referenceBaseline(for id: InstrumentID) -> Double {
        switch id.rawValue {
        case "XSHG:INDEX:000001": return 3395.0
        case "XSHE:INDEX:399001": return 10780.0
        case "XSHE:INDEX:399006": return 2260.0
        case "XSHG:INDEX:000300": return 3960.0
        case "XHKG:INDEX:HSI": return 19860.0
        case "XHKG:INDEX:HSTECH": return 4460.0
        case "XHKG:INDEX:HSCEI": return 7120.0
        case "XNAS:INDEX:SPX": return 6085.0
        case "XNAS:INDEX:IXIC": return 19820.0
        case "XNAS:INDEX:NDX": return 21610.0
        case "XNYS:INDEX:DJI": return 44650.0
        case "XTKS:INDEX:N225": return 39120.0
        case "XTKS:INDEX:TOPIX": return 2735.0
        case "XKRX:INDEX:KS11": return 2445.0
        case "XKRX:INDEX:KQ11": return 672.0
        case "XNAS:STOCK:AAPL": return 242.5
        case "XNAS:STOCK:MSFT": return 443.2
        case "XNAS:STOCK:NVDA": return 142.8
        case "XHKG:STOCK:0700.HK": return 412.6
        case "XHKG:STOCK:9988.HK": return 86.4
        case "XSHG:STOCK:600519": return 1528.0
        case "XSHE:STOCK:000001": return 11.68
        case "XTKS:STOCK:7203.T": return 2795.0
        case "XKRX:STOCK:005930.KS": return 54200.0
        default: return 100.0
        }
    }
}

/// Connects to the optional MarketWrist FastAPI Server Bridge (API v1).
public final class MarketWristServerQuoteProvider: QuoteProvider, @unchecked Sendable {
    public let providerID = "marketwrist-server"
    public let mode: ProviderMode = .serverBridge

    private let baseURL: URL
    private let tokenProvider: @Sendable () -> String?
    private let urlSession: URLSession
    private let timeoutInterval: TimeInterval
    private let maxBatchSize: Int
    private let lock = NSLock()
    private var etagsByBatchKey: [String: String] = [:]

    public init(
        baseURL: URL,
        authToken: String? = nil,
        secretStore: (any SecretStore)? = nil,
        urlSession: URLSession = .shared,
        timeoutInterval: TimeInterval = 8.0,
        maxBatchSize: Int = 30
    ) {
        self.baseURL = baseURL
        if let authToken {
            self.tokenProvider = { authToken }
        } else if let secretStore {
            self.tokenProvider = { try? secretStore.load(forKey: KeychainKey.serverToken.rawValue) }
        } else {
            self.tokenProvider = { nil }
        }
        self.urlSession = urlSession
        self.timeoutInterval = min(max(timeoutInterval, 5.0), 10.0)
        self.maxBatchSize = max(1, min(30, maxBatchSize))
    }

    public func fetchQuotes(
        for instruments: [InstrumentMetadata],
        clock: any ClockProtocol
    ) async throws -> [QuoteSnapshot] {
        guard !instruments.isEmpty else { return [] }
        let metadataByID = Dictionary(uniqueKeysWithValues: instruments.map { ($0.id, $0) })
        var allResults: [QuoteSnapshot] = []

        for chunk in instruments.chunked(into: maxBatchSize) {
            let batch = try await fetchBatch(chunk, metadataByID: metadataByID, clock: clock)
            allResults.append(contentsOf: batch)
        }
        return allResults
    }

    public func fetchIntraday(
        for instrument: InstrumentMetadata,
        clock: any ClockProtocol
    ) async throws -> IntradaySeries? {
        var components = URLComponents(
            url: baseURL
                .appendingPathComponent("v1")
                .appendingPathComponent("history")
                .appendingPathComponent(instrument.id.rawValue),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [URLQueryItem(name: "range", value: "1d")]
        guard let url = components?.url else {
            throw QuoteProviderError.invalidConfiguration("Invalid history endpoint URL")
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutInterval)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        applyAuthHeader(to: &request)

        let (data, http) = try await perform(request)
        if http.statusCode == 304 {
            throw QuoteProviderError.notModified
        }
        try validateHTTPStatus(http, data: data)

        let decoder = QuoteJSONCoding.makeDecoder()
        let response = try decode(ServerHistoryResponse.self, from: data, using: decoder)
        let points = response.points.map { IntradayPoint(timestamp: $0.timestamp, price: $0.price) }
        let series = IntradaySeries(
            instrumentID: instrument.id,
            currency: response.currency ?? instrument.currency,
            previousRegularClose: response.previousRegularClose,
            points: points,
            provider: response.provider ?? providerID,
            quality: response.quality ?? .delayed,
            delaySeconds: response.delaySeconds,
            sampledAt: clock.now
        )
        return QuoteSanitizer.sanitizeIntraday(series)
    }

    private func fetchBatch(
        _ chunk: [InstrumentMetadata],
        metadataByID: [InstrumentID: InstrumentMetadata],
        clock: any ClockProtocol
    ) async throws -> [QuoteSnapshot] {
        let url = baseURL.appendingPathComponent("v1").appendingPathComponent("quotes").appendingPathComponent("batch")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutInterval)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        applyAuthHeader(to: &request)

        let ids = chunk.map(\.id.rawValue)
        let batchKey = ids.joined(separator: ",")
        let etag = lock.withLock { etagsByBatchKey[batchKey] }
        if let etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }

        let payload = ServerBatchRequest(instruments: ids)
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, http) = try await perform(request)
        if http.statusCode == 304 {
            throw QuoteProviderError.notModified
        }
        try validateHTTPStatus(http, data: data)

        if let newETag = http.value(forHTTPHeaderField: "ETag") {
            lock.withLock {
                etagsByBatchKey[batchKey] = newETag
            }
        }

        let decoder = QuoteJSONCoding.makeDecoder()
        let decoded = try decode(ServerBatchResponse.self, from: data, using: decoder)
        let receivedAt = clock.now

        return decoded.quotes.compactMap { item in
            guard let id = InstrumentID(rawValue: item.instrumentID),
                  let meta = metadataByID[id] ?? DefaultCatalog.metadata(for: id) else {
                return nil
            }
            let raw = RawQuotePayload(
                instrumentID: id,
                displayName: item.displayName,
                price: item.price,
                currency: item.currency,
                previousRegularClose: item.previousRegularClose,
                change: item.change,
                changePercent: item.changePercent,
                extendedPrice: item.extendedPrice,
                extendedChange: item.extendedChange,
                extendedChangePercent: item.extendedChangePercent,
                extendedBasisLabel: item.extendedBasisLabel,
                session: item.session ?? .unknown,
                sourceTimestamp: item.sourceTimestamp,
                receivedAt: receivedAt,
                provider: item.provider ?? providerID,
                quality: item.quality ?? .delayed,
                delaySeconds: item.delaySeconds,
                dayHigh: item.dayHigh,
                dayLow: item.dayLow,
                volume: item.volume
            )
            return QuoteSanitizer.sanitizeOrNil(raw, expectedInstrument: meta)
        }
    }

    private func applyAuthHeader(to request: inout URLRequest) {
        if let token = tokenProvider(), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await urlSession.data(for: request)
        } catch {
            throw QuoteProviderError.networkError(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw QuoteProviderError.invalidResponse("Non-HTTP response")
        }
        return (data, http)
    }

    private func validateHTTPStatus(_ http: HTTPURLResponse, data: Data) throws {
        guard !(200...299).contains(http.statusCode) else { return }
        let apiError = try? JSONDecoder().decode(APIErrorPayload.self, from: data)
        let retryAfter = QuoteHTTPUtils.parseRetryAfter(http: http, apiError: apiError)

        switch http.statusCode {
        case 401: throw QuoteProviderError.unauthorized
        case 403: throw QuoteProviderError.forbidden
        case 404: throw QuoteProviderError.notFound
        case 429: throw QuoteProviderError.rateLimited(retryAfterSeconds: retryAfter)
        case 503: throw QuoteProviderError.serviceUnavailable(retryAfterSeconds: retryAfter)
        default:
            throw QuoteProviderError.invalidResponse(apiError?.message ?? "HTTP \(http.statusCode)")
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data, using decoder: JSONDecoder) throws -> T {
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw QuoteProviderError.invalidResponse(error.localizedDescription)
        }
    }
}

/// Direct Twelve Data REST adapter (Mode A).
/// Credentials are read from `SecretStore` and never embedded in code or diagnostic logs.
public final class TwelveDataQuoteProvider: QuoteProvider, @unchecked Sendable {
    public let providerID = "twelve-data"
    public let mode: ProviderMode = .twelveData

    private let apiKeyProvider: @Sendable () -> String?
    private let urlSession: URLSession
    private let baseURL: URL
    private let timeoutInterval: TimeInterval

    public init(
        apiKey: String? = nil,
        secretStore: (any SecretStore)? = nil,
        baseURL: URL = URL(string: "https://api.twelvedata.com")!,
        urlSession: URLSession = .shared,
        timeoutInterval: TimeInterval = 8.0
    ) {
        if let apiKey {
            self.apiKeyProvider = { apiKey }
        } else if let secretStore {
            self.apiKeyProvider = { try? secretStore.load(forKey: KeychainKey.twelveDataAPIKey.rawValue) }
        } else {
            self.apiKeyProvider = { nil }
        }
        self.baseURL = baseURL
        self.urlSession = urlSession
        self.timeoutInterval = min(max(timeoutInterval, 5.0), 10.0)
    }

    public func fetchQuotes(
        for instruments: [InstrumentMetadata],
        clock: any ClockProtocol
    ) async throws -> [QuoteSnapshot] {
        guard !instruments.isEmpty else { return [] }
        guard let apiKey = apiKeyProvider(), !apiKey.isEmpty else {
            throw QuoteProviderError.missingCredentials
        }

        var results: [QuoteSnapshot] = []
        for chunk in instruments.chunked(into: 8) {
            let pairs = chunk.map { ($0.providerSymbol(for: "twelveData"), $0) }
            let symbolMap = Dictionary(pairs, uniquingKeysWith: { first, _ in first })
            var seenSymbols = Set<String>()
            let symbolsParam = pairs.compactMap { sym, _ in
                seenSymbols.insert(sym).inserted ? sym : nil
            }.joined(separator: ",")

            var components = URLComponents(url: baseURL.appendingPathComponent("quote"), resolvingAgainstBaseURL: false)
            components?.queryItems = [
                URLQueryItem(name: "symbol", value: symbolsParam),
                URLQueryItem(name: "apikey", value: apiKey)
            ]
            guard let url = components?.url else {
                throw QuoteProviderError.invalidConfiguration("Invalid TwelveData URL")
            }

            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutInterval)
            request.httpMethod = "GET"
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await urlSession.data(for: request)
            } catch {
                throw QuoteProviderError.networkError(error.localizedDescription)
            }

            guard let http = response as? HTTPURLResponse else {
                throw QuoteProviderError.invalidResponse("Non-HTTP response")
            }
            if http.statusCode == 429 {
                throw QuoteProviderError.rateLimited(retryAfterSeconds: QuoteHTTPUtils.parseRetryAfter(http: http, apiError: nil))
            }
            if http.statusCode == 503 {
                throw QuoteProviderError.serviceUnavailable(retryAfterSeconds: QuoteHTTPUtils.parseRetryAfter(http: http, apiError: nil))
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                throw QuoteProviderError.unauthorized
            }
            guard (200...299).contains(http.statusCode) else {
                throw QuoteProviderError.invalidResponse("HTTP \(http.statusCode)")
            }

            let receivedAt = clock.now
            let parsedQuotes = try parseTwelveDataResponse(data: data, symbolMap: symbolMap, receivedAt: receivedAt)
            results.append(contentsOf: parsedQuotes)
        }
        return results
    }

    private func parseTwelveDataResponse(
        data: Data,
        symbolMap: [String: InstrumentMetadata],
        receivedAt: Date
    ) throws -> [QuoteSnapshot] {
        let decoder = JSONDecoder()

        if let topLevel = try? decoder.decode(TwelveDataQuoteItem.self, from: data) {
            if topLevel.code == 429 {
                throw QuoteProviderError.rateLimited(retryAfterSeconds: nil)
            }
            if topLevel.code == 401 || topLevel.code == 403 {
                throw QuoteProviderError.unauthorized
            }
            if symbolMap.count == 1, let singleMeta = symbolMap.values.first,
               let snap = topLevel.toSnapshot(metadata: singleMeta, receivedAt: receivedAt, providerID: providerID) {
                return [snap]
            }
            if symbolMap.count == 1 {
                return []
            }
        }

        if let multi = try? decoder.decode([String: TwelveDataQuoteItem].self, from: data) {
            var snapshots: [QuoteSnapshot] = []
            for (symbolKey, item) in multi {
                if item.code == 429 {
                    throw QuoteProviderError.rateLimited(retryAfterSeconds: nil)
                }
                if item.code == 401 || item.code == 403 {
                    throw QuoteProviderError.unauthorized
                }
                guard let meta = symbolMap[symbolKey] else { continue }
                if let snap = item.toSnapshot(metadata: meta, receivedAt: receivedAt, providerID: providerID) {
                    snapshots.append(snap)
                }
            }
            return snapshots
        }

        throw QuoteProviderError.invalidResponse("Unable to parse TwelveData quote payload")
    }
}

/// Direct Finnhub REST adapter (Mode A).
/// Sends token via `X-Finnhub-Token` header rather than query URL parameters.
public final class FinnhubQuoteProvider: QuoteProvider, @unchecked Sendable {
    public let providerID = "finnhub"
    public let mode: ProviderMode = .finnhub

    private let apiKeyProvider: @Sendable () -> String?
    private let urlSession: URLSession
    private let baseURL: URL
    private let timeoutInterval: TimeInterval

    public init(
        apiKey: String? = nil,
        secretStore: (any SecretStore)? = nil,
        baseURL: URL = URL(string: "https://finnhub.io/api/v1")!,
        urlSession: URLSession = .shared,
        timeoutInterval: TimeInterval = 8.0
    ) {
        if let apiKey {
            self.apiKeyProvider = { apiKey }
        } else if let secretStore {
            self.apiKeyProvider = { try? secretStore.load(forKey: KeychainKey.finnhubAPIKey.rawValue) }
        } else {
            self.apiKeyProvider = { nil }
        }
        self.baseURL = baseURL
        self.urlSession = urlSession
        self.timeoutInterval = min(max(timeoutInterval, 5.0), 10.0)
    }

    public func fetchQuotes(
        for instruments: [InstrumentMetadata],
        clock: any ClockProtocol
    ) async throws -> [QuoteSnapshot] {
        guard !instruments.isEmpty else { return [] }
        guard let apiKey = apiKeyProvider(), !apiKey.isEmpty else {
            throw QuoteProviderError.missingCredentials
        }

        var snapshots: [QuoteSnapshot] = []
        for meta in instruments {
            let symbol = meta.providerSymbol(for: "finnhub")
            var components = URLComponents(url: baseURL.appendingPathComponent("quote"), resolvingAgainstBaseURL: false)
            components?.queryItems = [URLQueryItem(name: "symbol", value: symbol)]
            guard let url = components?.url else { continue }

            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutInterval)
            request.httpMethod = "GET"
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(apiKey, forHTTPHeaderField: "X-Finnhub-Token")

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await urlSession.data(for: request)
            } catch {
                throw QuoteProviderError.networkError(error.localizedDescription)
            }

            guard let http = response as? HTTPURLResponse else {
                throw QuoteProviderError.invalidResponse("Non-HTTP response")
            }
            if http.statusCode == 429 {
                throw QuoteProviderError.rateLimited(retryAfterSeconds: QuoteHTTPUtils.parseRetryAfter(http: http, apiError: nil))
            }
            if http.statusCode == 503 {
                throw QuoteProviderError.serviceUnavailable(retryAfterSeconds: QuoteHTTPUtils.parseRetryAfter(http: http, apiError: nil))
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                throw QuoteProviderError.unauthorized
            }
            guard (200...299).contains(http.statusCode) else { continue }

            guard let payload = try? JSONDecoder().decode(FinnhubQuoteResponse.self, from: data) else { continue }
            let timestamp: Date? = (payload.t ?? 0) > 0 ? Date(timeIntervalSince1970: TimeInterval(payload.t ?? 0)) : nil
            let raw = RawQuotePayload(
                instrumentID: meta.id,
                displayName: meta.displayNameZh,
                price: payload.c,
                currency: meta.isIndex ? "points" : meta.currency,
                previousRegularClose: payload.pc,
                change: payload.d,
                changePercent: payload.dp,
                session: .unknown,
                sourceTimestamp: timestamp,
                receivedAt: clock.now,
                provider: providerID,
                quality: .delayed,
                delaySeconds: nil,
                dayHigh: payload.h,
                dayLow: payload.l
            )
            if let clean = QuoteSanitizer.sanitizeOrNil(raw, expectedInstrument: meta) {
                snapshots.append(clean)
            }
        }
        return snapshots
    }
}

/// Resolves the appropriate `QuoteProvider` for a given `UserConfig`.
public enum QuoteProviderFactory {
    public static func makeProvider(
        for config: UserConfig,
        secretStore: any SecretStore = KeychainStore(),
        urlSession: URLSession = .shared
    ) -> any QuoteProvider {
        switch config.providerMode {
        case .clockOnly:
            return ClockOnlyQuoteProvider()
        case .demoPreview:
            return DemoPreviewQuoteProvider()
        case .serverBridge:
            guard let rawURL = config.serverBaseURL, let url = URL(string: rawURL) else {
                return ClockOnlyQuoteProvider()
            }
            return MarketWristServerQuoteProvider(baseURL: url, secretStore: secretStore, urlSession: urlSession)
        case .twelveData:
            return TwelveDataQuoteProvider(secretStore: secretStore, urlSession: urlSession)
        case .finnhub:
            return FinnhubQuoteProvider(secretStore: secretStore, urlSession: urlSession)
        }
    }
}

// MARK: - Wire DTOs & Utilities

private struct ServerBatchRequest: Encodable {
    let instruments: [String]
}

private struct ServerBatchResponse: Decodable {
    let quotes: [ServerQuoteDTO]
}

private struct ServerQuoteDTO: Decodable {
    let instrumentID: String
    let displayName: String?
    let price: Double?
    let currency: String?
    let previousRegularClose: Double?
    let change: Double?
    let changePercent: Double?
    let extendedPrice: Double?
    let extendedChange: Double?
    let extendedChangePercent: Double?
    let extendedBasisLabel: String?
    let session: SessionType?
    let sourceTimestamp: Date?
    let provider: String?
    let quality: QuoteQuality?
    let delaySeconds: Int?
    let dayHigh: Double?
    let dayLow: Double?
    let volume: Double?

    private enum CodingKeys: String, CodingKey {
        case instrumentID, instrumentId, displayName, price, currency
        case previousRegularClose, change, changePercent
        case extendedPrice, extendedChange, extendedChangePercent, extendedBasisLabel
        case session, sourceTimestamp, provider, quality, delaySeconds
        case dayHigh, dayLow, volume
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let upper = try c.decodeIfPresent(String.self, forKey: .instrumentID) {
            self.instrumentID = upper
        } else {
            self.instrumentID = try c.decode(String.self, forKey: .instrumentId)
        }
        self.displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        self.price = try c.decodeIfPresent(Double.self, forKey: .price)
        self.currency = try c.decodeIfPresent(String.self, forKey: .currency)
        self.previousRegularClose = try c.decodeIfPresent(Double.self, forKey: .previousRegularClose)
        self.change = try c.decodeIfPresent(Double.self, forKey: .change)
        self.changePercent = try c.decodeIfPresent(Double.self, forKey: .changePercent)
        self.extendedPrice = try c.decodeIfPresent(Double.self, forKey: .extendedPrice)
        self.extendedChange = try c.decodeIfPresent(Double.self, forKey: .extendedChange)
        self.extendedChangePercent = try c.decodeIfPresent(Double.self, forKey: .extendedChangePercent)
        self.extendedBasisLabel = try c.decodeIfPresent(String.self, forKey: .extendedBasisLabel)
        self.session = try c.decodeIfPresent(SessionType.self, forKey: .session)
        self.sourceTimestamp = try c.decodeIfPresent(Date.self, forKey: .sourceTimestamp)
        self.provider = try c.decodeIfPresent(String.self, forKey: .provider)
        self.quality = try c.decodeIfPresent(QuoteQuality.self, forKey: .quality)
        self.delaySeconds = try c.decodeIfPresent(Int.self, forKey: .delaySeconds)
        self.dayHigh = try c.decodeIfPresent(Double.self, forKey: .dayHigh)
        self.dayLow = try c.decodeIfPresent(Double.self, forKey: .dayLow)
        self.volume = try c.decodeIfPresent(Double.self, forKey: .volume)
    }
}

private struct ServerHistoryResponse: Decodable {
    let currency: String?
    let previousRegularClose: Double?
    let provider: String?
    let quality: QuoteQuality?
    let delaySeconds: Int?
    let points: [ServerHistoryPointDTO]
}

private struct ServerHistoryPointDTO: Decodable {
    let timestamp: Date
    let price: Double
}

private struct TwelveDataQuoteItem: Decodable {
    let code: Int?
    let currency: String?
    let datetime: String?
    let timestamp: TimeInterval?
    let close: String?
    let previous_close: String?
    let change: String?
    let percent_change: String?
    let high: String?
    let low: String?
    let volume: String?
    let is_market_open: Bool?

    func toSnapshot(metadata: InstrumentMetadata, receivedAt: Date, providerID: String) -> QuoteSnapshot? {
        let priceVal = close.flatMap(Double.init)
        let prevVal = previous_close.flatMap(Double.init)
        let changeVal = change.flatMap(Double.init)
        let pctVal = percent_change.flatMap(Double.init)
        let highVal = high.flatMap(Double.init)
        let lowVal = low.flatMap(Double.init)
        let volVal = volume.flatMap(Double.init)

        let sourceDate: Date?
        if let ts = timestamp, ts > 0 {
            sourceDate = Date(timeIntervalSince1970: ts)
        } else if let dt = datetime {
            sourceDate = QuoteJSONCoding.parseLooseDate(dt, timeZoneIdentifier: metadata.marketId.defaultTimezoneIdentifier)
        } else {
            sourceDate = nil
        }

        let quality: QuoteQuality = (is_market_open == false) ? .eod : .delayed
        let raw = RawQuotePayload(
            instrumentID: metadata.id,
            displayName: metadata.displayNameZh,
            price: priceVal,
            currency: metadata.isIndex ? (currency ?? "points") : (currency ?? metadata.currency),
            previousRegularClose: prevVal,
            change: changeVal,
            changePercent: pctVal,
            session: (is_market_open == true) ? .regular : .unknown,
            sourceTimestamp: sourceDate,
            receivedAt: receivedAt,
            provider: providerID,
            quality: quality,
            delaySeconds: nil,
            dayHigh: highVal,
            dayLow: lowVal,
            volume: volVal
        )
        return QuoteSanitizer.sanitizeOrNil(raw, expectedInstrument: metadata)
    }
}

private struct FinnhubQuoteResponse: Decodable {
    let c: Double?
    let d: Double?
    let dp: Double?
    let h: Double?
    let l: Double?
    let pc: Double?
    let t: Int64?
}

private enum QuoteHTTPUtils {
    static func parseRetryAfter(http: HTTPURLResponse, apiError: APIErrorPayload?) -> TimeInterval? {
        if let retryAfter = apiError?.retryAfter, retryAfter > 0 {
            return retryAfter
        }
        guard let header = http.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !header.isEmpty else {
            return nil
        }
        if let seconds = TimeInterval(header), seconds > 0 {
            return seconds
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let target = formatter.date(from: header) {
            let delta = target.timeIntervalSinceNow
            return delta > 0 ? delta : nil
        }
        return nil
    }
}

private enum QuoteJSONCoding {
    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let seconds = try? container.decode(Double.self) {
                return Date(timeIntervalSince1970: seconds)
            }
            let str = try container.decode(String.self)
            let isoFrac = ISO8601DateFormatter()
            isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = isoFrac.date(from: str) {
                return d
            }
            let isoBasic = ISO8601DateFormatter()
            isoBasic.formatOptions = [.withInternetDateTime]
            if let d = isoBasic.date(from: str) {
                return d
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date format: \(str)")
        }
        return decoder
    }

    static func parseLooseDate(_ string: String, timeZoneIdentifier: String) -> Date? {
        let formats = ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"]
        let tz = TimeZone(identifier: timeZoneIdentifier) ?? .gmt
        for format in formats {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = tz
            f.dateFormat = format
            if let d = f.date(from: string) {
                return d
            }
        }
        return nil
    }
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0, !isEmpty else { return isEmpty ? [] : [self] }
        var result: [[Element]] = []
        result.reserveCapacity((count + size - 1) / size)
        var idx = 0
        while idx < count {
            let end = Swift.min(idx + size, count)
            result.append(Array(self[idx..<end]))
            idx = end
        }
        return result
    }
}
