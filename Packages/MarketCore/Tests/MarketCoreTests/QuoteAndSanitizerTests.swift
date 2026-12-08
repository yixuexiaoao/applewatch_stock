import Foundation
import XCTest
import MarketCore

final class QuoteAndSanitizerTests: XCTestCase {
    private var tempDir: URL!
    private var cacheStore: QuoteCacheStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MarketCoreQuoteTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        cacheStore = QuoteCacheStore(cacheDirectory: tempDir, maxCacheBytes: 1024 * 1024)
    }

    override func tearDownWithError() throws {
        MockQuoteURLProtocol.reset()
        try? FileManager.default.removeItem(at: tempDir)
        try super.tearDownWithError()
    }

    // MARK: - T12: Sanitizer Rejects NaN, <=0, Missing PrevClose, Wrong Currency & Stale Payloads

    func testT12_SanitizerRejectsInvalidPricesAndComputesMissingPreviousCloseSafely() throws {
        let now = Date(timeIntervalSince1970: 1_796_650_000)
        let aaplMeta = try XCTUnwrap(DefaultCatalog.metadata(for: InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "AAPL")))

        // Reject NaN
        let nanPayload = RawQuotePayload(
            instrumentID: aaplMeta.id,
            price: .nan,
            currency: "USD",
            previousRegularClose: 240.0,
            sourceTimestamp: now,
            receivedAt: now,
            provider: "test",
            quality: .realtime
        )
        XCTAssertEqual(QuoteSanitizer.sanitize(nanPayload, expectedInstrument: aaplMeta), .rejected(.nonFiniteOrNonPositivePrice))

        // Reject 0 and negative price
        let zeroPayload = RawQuotePayload(
            instrumentID: aaplMeta.id,
            price: 0,
            currency: "USD",
            sourceTimestamp: now,
            receivedAt: now,
            provider: "test",
            quality: .realtime
        )
        XCTAssertEqual(QuoteSanitizer.sanitize(zeroPayload, expectedInstrument: aaplMeta), .rejected(.nonFiniteOrNonPositivePrice))

        // Reject missing timestamp
        let missingTS = RawQuotePayload(
            instrumentID: aaplMeta.id,
            price: 242.5,
            currency: "USD",
            sourceTimestamp: nil,
            receivedAt: now,
            provider: "test",
            quality: .realtime
        )
        XCTAssertEqual(QuoteSanitizer.sanitize(missingTS, expectedInstrument: aaplMeta), .rejected(.missingOrInvalidTimestamp))

        // Reject wrong currency
        let wrongCurrency = RawQuotePayload(
            instrumentID: aaplMeta.id,
            price: 242.5,
            currency: "CNY",
            sourceTimestamp: now,
            receivedAt: now,
            provider: "test",
            quality: .realtime
        )
        XCTAssertEqual(QuoteSanitizer.sanitize(wrongCurrency, expectedInstrument: aaplMeta), .rejected(.currencyMismatch))

        // Missing or zero previousRegularClose -> accepted snapshot MUST have changePercent == nil
        let noPrevClose = RawQuotePayload(
            instrumentID: aaplMeta.id,
            price: 242.5,
            currency: "USD",
            previousRegularClose: 0,
            changePercent: 1.5,
            sourceTimestamp: now,
            receivedAt: now,
            provider: "test",
            quality: .delayed,
            delaySeconds: 900
        )
        let accepted = try XCTUnwrap(QuoteSanitizer.sanitizeOrNil(noPrevClose, expectedInstrument: aaplMeta))
        XCTAssertNil(accepted.previousRegularClose)
        XCTAssertNil(accepted.change)
        XCTAssertNil(accepted.changePercent)
        XCTAssertEqual(accepted.quality.localizedLabelZh(delaySeconds: accepted.delaySeconds), "延迟15分")

        // Stale response with receivedAt earlier than existing sourceTimestamp MUST NOT overwrite newer quote
        let newer = try XCTUnwrap(QuoteSanitizer.sanitizeOrNil(
            RawQuotePayload(
                instrumentID: aaplMeta.id,
                price: 245.0,
                currency: "USD",
                previousRegularClose: 240.0,
                sourceTimestamp: now,
                receivedAt: now,
                provider: "test",
                quality: .realtime
            ),
            expectedInstrument: aaplMeta
        ))
        cacheStore.upsert([newer])

        let staleIncoming = RawQuotePayload(
            instrumentID: aaplMeta.id,
            price: 239.0,
            currency: "USD",
            previousRegularClose: 240.0,
            sourceTimestamp: now.addingTimeInterval(-120),
            receivedAt: now.addingTimeInterval(-60),
            provider: "test",
            quality: .delayed
        )
        XCTAssertEqual(
            QuoteSanitizer.sanitize(staleIncoming, expectedInstrument: aaplMeta, existingCached: cacheStore.snapshot(for: aaplMeta.id)),
            .rejected(.staleOutOfOrderResponse)
        )
        XCTAssertEqual(cacheStore.snapshot(for: aaplMeta.id)?.price, 245.0)

        // Natural market close preserves EOD rather than marking stale error
        let closedPreserved = QuoteSanitizer.markStaleIfNeeded(
            newer,
            marketStatus: .closed,
            now: now.addingTimeInterval(36000)
        )
        XCTAssertEqual(closedPreserved.quality, .eod)
    }

    // MARK: - T13: Same Symbol Across Different Exchanges Strictly Isolated

    func testT13_SameSymbolDifferentExchangesStrictlyIsolated() throws {
        let sseIndexID = try InstrumentID(parsing: "XSHG:INDEX:000001")
        let pingAnStockID = try InstrumentID(parsing: "XSHE:STOCK:000001")
        XCTAssertNotEqual(sseIndexID, pingAnStockID)
        XCTAssertEqual(sseIndexID.symbol, pingAnStockID.symbol)

        let sseMeta = try XCTUnwrap(DefaultCatalog.metadata(for: sseIndexID))
        let pingAnMeta = try XCTUnwrap(DefaultCatalog.metadata(for: pingAnStockID))
        XCTAssertTrue(sseMeta.isIndex)
        XCTAssertFalse(pingAnMeta.isIndex)

        // Mismatched instrument rejected by sanitizer
        let now = Date(timeIntervalSince1970: 1_796_650_000)
        let crossRouted = RawQuotePayload(
            instrumentID: pingAnStockID,
            price: 11.8,
            currency: "CNY",
            sourceTimestamp: now,
            receivedAt: now,
            provider: "test",
            quality: .realtime
        )
        XCTAssertEqual(
            QuoteSanitizer.sanitize(crossRouted, expectedInstrument: sseMeta),
            .rejected(.instrumentMismatch)
        )

        // Cache stores both cleanly under separate keys
        let sseSnap = try XCTUnwrap(QuoteSanitizer.sanitizeOrNil(
            RawQuotePayload(
                instrumentID: sseIndexID,
                price: 3400.0,
                currency: "points",
                previousRegularClose: 3380.0,
                sourceTimestamp: now,
                receivedAt: now,
                provider: "test",
                quality: .realtime
            ),
            expectedInstrument: sseMeta
        ))
        let pingAnSnap = try XCTUnwrap(QuoteSanitizer.sanitizeOrNil(
            RawQuotePayload(
                instrumentID: pingAnStockID,
                price: 11.68,
                currency: "CNY",
                previousRegularClose: 11.50,
                sourceTimestamp: now,
                receivedAt: now,
                provider: "test",
                quality: .realtime
            ),
            expectedInstrument: pingAnMeta
        ))
        cacheStore.upsert([sseSnap, pingAnSnap])
        XCTAssertEqual(cacheStore.snapshot(for: sseIndexID)?.price, 3400.0)
        XCTAssertEqual(cacheStore.snapshot(for: pingAnStockID)?.price, 11.68)

        // DefaultCatalog search finds Ping An by 000001.SZ alias too
        let hits = DefaultCatalog.search("000001.SZ")
        XCTAssertTrue(hits.contains(where: { $0.id == pingAnStockID }))
    }

    // MARK: - Providers & Mocked Network

    func testClockOnlyAndDemoPreviewProviders() async throws {
        let clock = FixedClock(now: Date(timeIntervalSince1970: 1_796_650_000))
        let clockOnly = ClockOnlyQuoteProvider()
        let empty = try await clockOnly.fetchQuotes(for: DefaultCatalog.defaultWatchlist, clock: clock)
        XCTAssertTrue(empty.isEmpty)

        let demo = DemoPreviewQuoteProvider()
        let demoQuotes = try await demo.fetchQuotes(for: DefaultCatalog.defaultWatchlist, clock: clock)
        XCTAssertEqual(demoQuotes.count, DefaultCatalog.defaultWatchlist.count)
        XCTAssertTrue(demoQuotes.allSatisfy { $0.quality == .demoPreview && $0.provider == "demo-preview" })
    }

    func testT11_ServerProviderHandles429RetryAfterAnd304ETag() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockQuoteURLProtocol.self]
        let session = URLSession(configuration: config)
        let provider = MarketWristServerQuoteProvider(
            baseURL: URL(string: "https://example.invalid")!,
            authToken: "secret-token",
            urlSession: session
        )
        let aapl = try XCTUnwrap(DefaultCatalog.metadata(for: InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "AAPL")))
        let clock = FixedClock(now: Date(timeIntervalSince1970: 1_796_650_000))

        // 1. 429 with Retry-After header
        MockQuoteURLProtocol.setHandler { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret-token")
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 429,
                httpVersion: nil,
                headerFields: ["Retry-After": "45"]
            )!
            return (response, Data("{\"code\":\"RATE_LIMITED\",\"message\":\"Slow down\",\"retryAfter\":45}".utf8))
        }

        do {
            _ = try await provider.fetchQuotes(for: [aapl], clock: clock)
            XCTFail("Expected rateLimited error")
        } catch let error as QuoteProviderError {
            XCTAssertEqual(error, .rateLimited(retryAfterSeconds: 45))
        }

        // 2. 200 with ETag followed by 304 Not Modified
        MockQuoteURLProtocol.setHandler { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["ETag": "\"v1-etag\""]
            )!
            let body = """
            {
              "quotes": [{
                "instrumentID": "XNAS:STOCK:AAPL",
                "price": 243.5,
                "currency": "USD",
                "previousRegularClose": 240.0,
                "sourceTimestamp": "2026-12-07T13:08:20Z",
                "provider": "marketwrist-server",
                "quality": "DELAYED",
                "delaySeconds": 900
              }]
            }
            """
            return (response, Data(body.utf8))
        }

        let quotes = try await provider.fetchQuotes(for: [aapl], clock: clock)
        XCTAssertEqual(quotes.count, 1)
        XCTAssertEqual(quotes.first?.price, 243.5)

        MockQuoteURLProtocol.setHandler { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "\"v1-etag\"")
            let response = HTTPURLResponse(url: request.url!, statusCode: 304, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        do {
            _ = try await provider.fetchQuotes(for: [aapl], clock: clock)
            XCTFail("Expected notModified")
        } catch let error as QuoteProviderError {
            XCTAssertEqual(error, .notModified)
        }
    }

    func testTwelveDataDuplicateProviderSymbolAndFinnhubSingleSymbolDecodeResilience() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockQuoteURLProtocol.self]
        let session = URLSession(configuration: config)
        let clock = FixedClock(now: Date(timeIntervalSince1970: 1_796_650_000))

        let dupA = InstrumentMetadata(
            id: try InstrumentID(parsing: "XNAS:STOCK:AAPL"),
            displayNameZh: "苹果A",
            displayNameEn: "Apple A",
            marketId: .xnas,
            currency: "USD",
            isIndex: false,
            defaultProviderSymbols: ["twelveData": "AAPL"]
        )
        let dupB = InstrumentMetadata(
            id: try InstrumentID(parsing: "XNYS:STOCK:AAPL"),
            displayNameZh: "苹果B",
            displayNameEn: "Apple B",
            marketId: .xnas,
            currency: "USD",
            isIndex: false,
            defaultProviderSymbols: ["twelveData": "AAPL"]
        )

        let tdProvider = TwelveDataQuoteProvider(
            apiKey: "placeholder-td-key",
            baseURL: URL(string: "https://example.invalid")!,
            urlSession: session
        )

        // Duplicate provider symbols must not crash and must deduplicate query symbols
        MockQuoteURLProtocol.setHandler { request in
            let query = request.url?.query ?? ""
            XCTAssertTrue(query.contains("symbol=AAPL"))
            XCTAssertFalse(query.contains("AAPL,AAPL"))
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = """
            {
              "currency": "USD",
              "timestamp": 1796649990,
              "close": "243.25",
              "previous_close": "240.00"
            }
            """
            return (response, Data(body.utf8))
        }
        let tdQuotes = try await tdProvider.fetchQuotes(for: [dupA, dupB], clock: clock)
        XCTAssertEqual(tdQuotes.count, 1)
        XCTAssertEqual(tdQuotes.first?.instrumentID, dupA.id)

        // Network failure maps to QuoteProviderError.networkError
        MockQuoteURLProtocol.setHandler { _ in
            throw URLError(.timedOut)
        }
        do {
            _ = try await tdProvider.fetchQuotes(for: [dupA], clock: clock)
            XCTFail("Expected networkError")
        } catch QuoteProviderError.networkError {
            // Expected
        }

        // HTTP 503 maps to QuoteProviderError.serviceUnavailable
        MockQuoteURLProtocol.setHandler { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 503,
                httpVersion: nil,
                headerFields: ["Retry-After": "12"]
            )!
            return (response, Data())
        }
        do {
            _ = try await tdProvider.fetchQuotes(for: [dupA], clock: clock)
            XCTFail("Expected serviceUnavailable")
        } catch let error as QuoteProviderError {
            XCTAssertEqual(error, .serviceUnavailable(retryAfterSeconds: 12))
        }

        // Finnhub: malformed JSON for one ticker skips only that ticker instead of failing whole batch
        let nvda = try XCTUnwrap(DefaultCatalog.metadata(for: InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "NVDA")))
        let fhProvider = FinnhubQuoteProvider(
            apiKey: "placeholder-fh-key",
            baseURL: URL(string: "https://example.invalid")!,
            urlSession: session
        )
        MockQuoteURLProtocol.setHandler { request in
            let query = request.url?.query ?? ""
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if query.contains("symbol=AAPL") {
                return (response, Data("{invalid-json".utf8))
            }
            let body = """
            {"c": 144.0, "pc": 140.0, "d": 4.0, "dp": 2.857, "h": 145.0, "l": 139.5, "t": 1796649995}
            """
            return (response, Data(body.utf8))
        }
        let fhQuotes = try await fhProvider.fetchQuotes(for: [dupA, nvda], clock: clock)
        XCTAssertEqual(fhQuotes.count, 1)
        XCTAssertEqual(fhQuotes.first?.instrumentID, nvda.id)
    }
}

private final class MockQuoteURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    static func setHandler(_ block: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.lock()
        handler = block
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        handler = nil
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let current = Self.handler
        Self.lock.unlock()

        guard let current else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try current(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
