import Foundation

/// Thread-safe, atomically persisted quote cache isolating instruments strictly by `InstrumentID`.
/// Enforces a configurable disk budget (default 20 MB) and preserves last valid EOD snapshots across closures.
public final class QuoteCacheStore: @unchecked Sendable {
    public static let defaultMaxCacheBytes: Int = 20 * 1024 * 1024

    private let lock = NSLock()
    private let cacheDirectory: URL
    private let intradayDirectory: URL
    private let snapshotsFileURL: URL
    private let fileManager: FileManager
    private let maxCacheBytes: Int
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    private var snapshotsByID: [String: QuoteSnapshot] = [:]

    public init(
        cacheDirectory: URL? = nil,
        fileManager: FileManager = .default,
        maxCacheBytes: Int = QuoteCacheStore.defaultMaxCacheBytes
    ) {
        let resolvedDir = cacheDirectory ?? SharedContainerResolver.quotesCacheDirectory(fileManager: fileManager)
        self.cacheDirectory = resolvedDir
        self.intradayDirectory = resolvedDir.appendingPathComponent("intraday", isDirectory: true)
        self.snapshotsFileURL = resolvedDir.appendingPathComponent("snapshots.json", isDirectory: false)
        self.fileManager = fileManager
        self.maxCacheBytes = max(64 * 1024, maxCacheBytes)

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec

        try? fileManager.createDirectory(at: resolvedDir, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: intradayDirectory, withIntermediateDirectories: true)
        loadFromDisk()
    }

    public func snapshot(for id: InstrumentID) -> QuoteSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return snapshotsByID[id.rawValue]
    }

    public func snapshots(for ids: [InstrumentID]) -> [InstrumentID: QuoteSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        var result: [InstrumentID: QuoteSnapshot] = [:]
        for id in ids {
            if let snap = snapshotsByID[id.rawValue] {
                result[id] = snap
            }
        }
        return result
    }

    public func allSnapshots() -> [QuoteSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        return Array(snapshotsByID.values)
    }

    /// Validates incoming snapshots against existing cache via `QuoteSanitizer` and atomically persists accepted updates.
    @discardableResult
    public func upsert(
        _ incoming: [QuoteSnapshot],
        metadataByID: [InstrumentID: InstrumentMetadata] = [:]
    ) -> [QuoteSnapshot] {
        lock.lock()
        var accepted: [QuoteSnapshot] = []
        var mutated = false

        for item in incoming {
            let existing = snapshotsByID[item.instrumentID.rawValue]
            let meta = metadataByID[item.instrumentID] ?? DefaultCatalog.metadata(for: item.instrumentID)
            if case .accepted(let sanitized) = QuoteSanitizer.sanitize(
                item,
                expectedInstrument: meta,
                existingCached: existing
            ) {
                snapshotsByID[item.instrumentID.rawValue] = sanitized
                accepted.append(sanitized)
                mutated = true
            }
        }

        let snapshotMapCopy = snapshotsByID
        lock.unlock()

        if mutated {
            persistSnapshots(snapshotMapCopy)
            pruneIfNeeded()
        }

        return accepted
    }

    /// Sanitizes and atomically caches an intraday price series for `series.instrumentID`.
    public func saveIntraday(_ series: IntradaySeries) {
        guard let clean = QuoteSanitizer.sanitizeIntraday(series) else { return }
        let fileURL = intradayFileURL(for: clean.instrumentID)
        do {
            try fileManager.createDirectory(at: intradayDirectory, withIntermediateDirectories: true)
            let data = try encoder.encode(clean)
            try AtomicFileWriter.write(data, to: fileURL, fileManager: fileManager)
            pruneIfNeeded()
        } catch {
            // Non-fatal cache write failure; caller still holds in-memory data.
        }
    }

    public func intraday(for id: InstrumentID) -> IntradaySeries? {
        let fileURL = intradayFileURL(for: id)
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? decoder.decode(IntradaySeries.self, from: data) else {
            return nil
        }
        return QuoteSanitizer.sanitizeIntraday(decoded)
    }

    public func removeSnapshot(for id: InstrumentID) {
        lock.lock()
        let removed = snapshotsByID.removeValue(forKey: id.rawValue) != nil
        let copy = snapshotsByID
        lock.unlock()

        if removed {
            persistSnapshots(copy)
        }
        try? fileManager.removeItem(at: intradayFileURL(for: id))
    }

    public func clearAll() {
        lock.lock()
        snapshotsByID.removeAll()
        lock.unlock()

        try? fileManager.removeItem(at: snapshotsFileURL)
        if let files = try? fileManager.contentsOfDirectory(at: intradayDirectory, includingPropertiesForKeys: nil) {
            for url in files {
                try? fileManager.removeItem(at: url)
            }
        }
    }

    public func currentDiskUsageBytes() -> Int {
        directorySize(at: cacheDirectory)
    }

    /// Enforces `maxCacheBytes` (20 MB default) by evicting oldest intraday files first, then oldest snapshots.
    public func pruneIfNeeded() {
        var totalSize = directorySize(at: cacheDirectory)
        guard totalSize > maxCacheBytes else { return }

        // 1. Evict oldest intraday series files first.
        if let files = try? fileManager.contentsOfDirectory(
            at: intradayDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
        ) {
            let sortedByAge = files.sorted { lhs, rhs in
                let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return lDate < rDate
            }
            for file in sortedByAge where totalSize > maxCacheBytes {
                let fileSize = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                try? fileManager.removeItem(at: file)
                totalSize -= fileSize
            }
        }

        // 2. If still over budget, evict oldest quote snapshots by receivedAt.
        if totalSize > maxCacheBytes {
            lock.lock()
            var entries = snapshotsByID.values.sorted { $0.receivedAt < $1.receivedAt }
            while totalSize > maxCacheBytes && entries.count > 10 {
                let oldest = entries.removeFirst()
                snapshotsByID.removeValue(forKey: oldest.instrumentID.rawValue)
                // Re-estimate roughly by average entry size; persist once outside loop.
                totalSize -= 512
            }
            let copy = snapshotsByID
            lock.unlock()
            persistSnapshots(copy)
        }
    }

    private func loadFromDisk() {
        guard fileManager.fileExists(atPath: snapshotsFileURL.path),
              let data = try? Data(contentsOf: snapshotsFileURL),
              let decoded = try? decoder.decode([String: QuoteSnapshot].self, from: data) else {
            return
        }
        lock.lock()
        self.snapshotsByID = decoded
        lock.unlock()
    }

    private func persistSnapshots(_ map: [String: QuoteSnapshot]) {
        do {
            let data = try encoder.encode(map)
            try AtomicFileWriter.write(data, to: snapshotsFileURL, fileManager: fileManager)
        } catch {
            // Non-fatal persistence failure; in-memory state stays intact.
        }
    }

    private func intradayFileURL(for id: InstrumentID) -> URL {
        let hexKey = Data(id.rawValue.utf8).map { String(format: "%02x", $0) }.joined()
        return intradayDirectory.appendingPathComponent("\(hexKey).json", isDirectory: false)
    }

    private func directorySize(at url: URL) -> Int {
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total = 0
        for case let fileURL as URL in enumerator {
            if let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               vals.isRegularFile == true,
               let size = vals.fileSize {
                total += size
            }
        }
        return total
    }
}
