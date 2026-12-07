import Foundation

/// Indicates where an active calendar was loaded from.
public enum CalendarSource: String, Sendable, Equatable {
    case cachedUpdate
    case bundled
}

/// Result returned when checking or updating a calendar from the optional server bridge.
public struct CalendarUpdateResult: Sendable, Equatable {
    public let marketId: MarketID
    public let updated: Bool
    public let calendar: MarketCalendarFile
    public let source: CalendarSource

    public init(marketId: MarketID, updated: Bool, calendar: MarketCalendarFile, source: CalendarSource) {
        self.marketId = marketId
        self.updated = updated
        self.calendar = calendar
        self.source = source
    }
}

/// Errors thrown by `CalendarRepository` during lookup or remote synchronization.
public enum CalendarRepositoryError: Error, Sendable, Equatable {
    case calendarNotFound(MarketID)
    case invalidServerResponse(String)
    case networkError(String)
    case validationFailed(CalendarValidationError)
    case downgradeRejected(existingCoverageEnd: String, incomingCoverageEnd: String)
}

/// Loads, validates, caches, and rolls back exchange trading calendars.
/// Cached updates take precedence over `Bundle.module` only when valid and non-regressing;
/// corrupted cached files are automatically discarded with seamless rollback to bundled data.
public final class CalendarRepository: @unchecked Sendable {
    private let lock = NSLock()
    private let cacheDirectory: URL
    private let bundle: Bundle
    private let fileManager: FileManager
    private let urlSession: URLSession
    private let logger: DiagnosticLogger?
    private let verifyEmbeddedSHA256: Bool

    private var calendars: [MarketID: MarketCalendarFile] = [:]
    private var sources: [MarketID: CalendarSource] = [:]
    private var etags: [MarketID: String] = [:]

    public init(
        cacheDirectory: URL? = nil,
        bundle: Bundle? = nil,
        fileManager: FileManager = .default,
        urlSession: URLSession = .shared,
        logger: DiagnosticLogger? = nil,
        verifyEmbeddedSHA256: Bool = true
    ) {
        self.cacheDirectory = cacheDirectory ?? SharedContainerResolver.calendarsCacheDirectory(fileManager: fileManager)
        self.bundle = bundle ?? Bundle.module
        self.fileManager = fileManager
        self.urlSession = urlSession
        self.logger = logger
        self.verifyEmbeddedSHA256 = verifyEmbeddedSHA256

        ensureDirectoryExists()
        reloadFromDisk()
    }

    /// Reloads all five built-in markets from writable cache and `Bundle.module`.
    public func reloadFromDisk() {
        var loadedCalendars: [MarketID: MarketCalendarFile] = [:]
        var loadedSources: [MarketID: CalendarSource] = [:]

        for market in MarketID.allCases {
            let bundled = loadBundledCalendar(for: market)
            let cached = loadCachedCalendar(for: market)

            switch (cached, bundled) {
            case (.some(let cachedFile), .some(let bundledFile)):
                // Prefer bundled file if app shipped newer coverage or version than stale disk cache.
                if bundledFile.coverageEnd > cachedFile.coverageEnd
                    || (bundledFile.coverageEnd == cachedFile.coverageEnd && bundledFile.calendarVersion > cachedFile.calendarVersion) {
                    removeCachedFile(for: market)
                    loadedCalendars[market] = bundledFile
                    loadedSources[market] = .bundled
                } else {
                    loadedCalendars[market] = cachedFile
                    loadedSources[market] = .cachedUpdate
                }
            case (.some(let cachedFile), .none):
                loadedCalendars[market] = cachedFile
                loadedSources[market] = .cachedUpdate
            case (.none, .some(let bundledFile)):
                loadedCalendars[market] = bundledFile
                loadedSources[market] = .bundled
            case (.none, .none):
                logger?.error(category: "CalendarRepository", "Missing valid calendar for \(market.rawValue)")
            }
        }

        lock.lock()
        self.calendars = loadedCalendars
        self.sources = loadedSources
        lock.unlock()
    }

    public func calendar(for marketId: MarketID) throws -> MarketCalendarFile {
        lock.lock()
        let cal = calendars[marketId]
        lock.unlock()
        guard let cal else {
            throw CalendarRepositoryError.calendarNotFound(marketId)
        }
        return cal
    }

    public func loadedCalendar(for marketId: MarketID) -> MarketCalendarFile? {
        lock.lock()
        defer { lock.unlock() }
        return calendars[marketId]
    }

    public func allCalendars() -> [MarketID: MarketCalendarFile] {
        lock.lock()
        defer { lock.unlock() }
        return calendars
    }

    public func source(for marketId: MarketID) -> CalendarSource? {
        lock.lock()
        defer { lock.unlock() }
        return sources[marketId]
    }

    /// Validates raw calendar JSON bytes and atomically writes them to the cache directory.
    /// Rejects corrupted or regressing payloads without disturbing the active valid calendar.
    @discardableResult
    public func saveValidatedCalendarData(
        _ data: Data,
        for marketId: MarketID,
        expectedRawSHA256: String? = nil
    ) throws -> MarketCalendarFile {
        let validated: MarketCalendarFile
        do {
            validated = try CalendarValidator.validate(
                data: data,
                expectedRawSHA256: expectedRawSHA256,
                verifyEmbeddedSHA256: verifyEmbeddedSHA256
            )
        } catch let error as CalendarValidationError {
            throw CalendarRepositoryError.validationFailed(error)
        }

        guard validated.marketId == marketId else {
            throw CalendarRepositoryError.invalidServerResponse(
                "Market mismatch: expected \(marketId.rawValue), got \(validated.marketId.rawValue)"
            )
        }

        lock.lock()
        let current = calendars[marketId]
        lock.unlock()

        if let current, validated.coverageEnd < current.coverageEnd {
            throw CalendarRepositoryError.downgradeRejected(
                existingCoverageEnd: current.coverageEnd,
                incomingCoverageEnd: validated.coverageEnd
            )
        }

        ensureDirectoryExists()
        let destination = cacheFileURL(for: marketId)
        try AtomicFileWriter.write(data, to: destination, fileManager: fileManager)

        lock.lock()
        calendars[marketId] = validated
        sources[marketId] = .cachedUpdate
        lock.unlock()

        logger?.info(category: "CalendarRepository", "Updated cached calendar for \(marketId.rawValue) through \(validated.coverageEnd)")
        return validated
    }

    /// Downloads an updated calendar from `/v1/calendars/{market}`, supporting ETag caching and atomic replacement.
    public func refreshCalendar(
        for marketId: MarketID,
        serverBaseURL: URL,
        authToken: String? = nil,
        timeoutInterval: TimeInterval = 8.0
    ) async throws -> CalendarUpdateResult {
        let endpoint = serverBaseURL
            .appendingPathComponent("v1")
            .appendingPathComponent("calendars")
            .appendingPathComponent(marketId.rawValue)

        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutInterval)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let authToken, !authToken.isEmpty {
            request.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        }

        lock.lock()
        let knownETag = etags[marketId]
        lock.unlock()
        if let knownETag {
            request.setValue(knownETag, forHTTPHeaderField: "If-None-Match")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await urlSession.data(for: request)
        } catch {
            throw CalendarRepositoryError.networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw CalendarRepositoryError.invalidServerResponse("Non-HTTP response")
        }

        if http.statusCode == 304 {
            let current = try calendar(for: marketId)
            return CalendarUpdateResult(
                marketId: marketId,
                updated: false,
                calendar: current,
                source: source(for: marketId) ?? .bundled
            )
        }

        guard (200...299).contains(http.statusCode) else {
            throw CalendarRepositoryError.invalidServerResponse("HTTP \(http.statusCode)")
        }

        let headerHash = http.value(forHTTPHeaderField: "X-Calendar-SHA256")
        let saved = try saveValidatedCalendarData(data, for: marketId, expectedRawSHA256: headerHash)

        if let newETag = http.value(forHTTPHeaderField: "ETag") {
            lock.lock()
            etags[marketId] = newETag
            lock.unlock()
        }

        return CalendarUpdateResult(
            marketId: marketId,
            updated: true,
            calendar: saved,
            source: .cachedUpdate
        )
    }

    private func loadBundledCalendar(for marketId: MarketID) -> MarketCalendarFile? {
        let candidateURLs: [URL?] = [
            bundle.url(forResource: marketId.rawValue, withExtension: "json", subdirectory: "Calendars"),
            bundle.url(forResource: marketId.rawValue, withExtension: "json", subdirectory: "Resources/Calendars"),
            bundle.url(forResource: marketId.rawValue, withExtension: "json")
        ]

        guard let fileURL = candidateURLs.compactMap({ $0 }).first else {
            return nil
        }

        do {
            let data = try Data(contentsOf: fileURL)
            let cal = try CalendarValidator.validate(data: data, verifyEmbeddedSHA256: verifyEmbeddedSHA256)
            guard cal.marketId == marketId else { return nil }
            return cal
        } catch {
            logger?.error(category: "CalendarRepository", "Bundled calendar validation failed for \(marketId.rawValue): \(error)")
            return nil
        }
    }

    private func loadCachedCalendar(for marketId: MarketID) -> MarketCalendarFile? {
        let fileURL = cacheFileURL(for: marketId)
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return nil
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let cal = try CalendarValidator.validate(data: data, verifyEmbeddedSHA256: verifyEmbeddedSHA256)
            guard cal.marketId == marketId else {
                removeCachedFile(for: marketId)
                return nil
            }
            return cal
        } catch {
            logger?.warning(category: "CalendarRepository", "Discarding corrupted cached calendar for \(marketId.rawValue) and rolling back to bundle")
            removeCachedFile(for: marketId)
            return nil
        }
    }

    private func cacheFileURL(for marketId: MarketID) -> URL {
        cacheDirectory.appendingPathComponent("\(marketId.rawValue).json", isDirectory: false)
    }

    private func removeCachedFile(for marketId: MarketID) {
        let url = cacheFileURL(for: marketId)
        try? fileManager.removeItem(at: url)
    }

    private func ensureDirectoryExists() {
        try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }
}

/// Shared atomic file writer preventing partial reads during crashes or concurrent widget reads.
enum AtomicFileWriter {
    static func write(_ data: Data, to destination: URL, fileManager: FileManager = .default) throws {
        let parent = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let tempURL = parent.appendingPathComponent(".\(destination.lastPathComponent).tmp-\(UUID().uuidString)")
        do {
            try data.write(to: tempURL, options: [.atomic])
            if fileManager.fileExists(atPath: destination.path) {
                _ = try fileManager.replaceItemAt(destination, withItemAt: tempURL)
            } else {
                try fileManager.moveItem(at: tempURL, to: destination)
            }
        } catch {
            try? fileManager.removeItem(at: tempURL)
            throw error
        }
    }
}
