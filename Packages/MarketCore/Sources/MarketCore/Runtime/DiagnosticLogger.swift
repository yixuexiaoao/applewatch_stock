import Foundation

/// Severity levels recorded by `DiagnosticLogger`.
public enum LogLevel: String, Codable, Sendable, CaseIterable {
    case debug = "DEBUG"
    case info = "INFO"
    case warning = "WARN"
    case error = "ERROR"
}

/// Sanitized diagnostic log line stored in memory and optionally exported to disk.
public struct DiagnosticEntry: Codable, Sendable, Equatable {
    public let timestamp: Date
    public let level: LogLevel
    public let category: String
    public let message: String

    public init(timestamp: Date, level: LogLevel, category: String, message: String) {
        self.timestamp = timestamp
        self.level = level
        self.category = category
        self.message = message
    }
}

/// Regex-based redaction filter ensuring secrets, emails, UDIDs, and long hex tokens never reach diagnostic logs.
public enum LogSanitizer {
    private static let replacements: [(regex: NSRegularExpression, template: String)] = {
        let specs: [(String, String)] = [
            (#"(?i)\bBearer\s+[A-Za-z0-9\-._~+/]+=*"#, "Bearer [REDACTED]"),
            (#"(?i)\bBasic\s+[A-Za-z0-9+/=]+"#, "Basic [REDACTED]"),
            (#"(?i)([?&](?:apikey|api_key|token|secret|access_token|password)=)[^&\s]+"#, "$1[REDACTED]"),
            (#"(?i)\b(api[_-]?key|apikey|token|secret|password|authorization|x-finnhub-token)\b\s*[:=]\s*["']?([^\s"',;&]+)["']?"#, "$1=[REDACTED]"),
            (#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, "[REDACTED_EMAIL]"),
            (#"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"#, "[REDACTED_ID]"),
            (#"\b00008\d{3}-[0-9A-Fa-f]{12,16}\b"#, "[REDACTED_UDID]"),
            (#"\b[0-9a-fA-F]{32,}\b"#, "[REDACTED_HEX]")
        ]
        return specs.compactMap { pattern, template in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
            return (regex, template)
        }
    }()

    public static func sanitize(_ input: String) -> String {
        var current = input
        for rule in replacements {
            let range = NSRange(current.startIndex..<current.endIndex, in: current)
            current = rule.regex.stringByReplacingMatches(in: current, options: [], range: range, withTemplate: rule.template)
        }
        return current
    }
}

/// In-memory circular diagnostic buffer with sanitized text export to disk.
public final class DiagnosticLogger: @unchecked Sendable {
    private let lock = NSLock()
    private let maxEntries: Int
    private let defaultDirectory: URL
    private let fileManager: FileManager
    private let clock: any ClockProtocol
    private var buffer: [DiagnosticEntry] = []

    public init(
        maxEntries: Int = 500,
        directory: URL? = nil,
        fileManager: FileManager = .default,
        clock: any ClockProtocol = SystemClock()
    ) {
        self.maxEntries = max(10, maxEntries)
        self.defaultDirectory = directory ?? SharedContainerResolver.diagnosticsDirectory(fileManager: fileManager)
        self.fileManager = fileManager
        self.clock = clock
    }

    public func log(level: LogLevel, category: String, _ message: String) {
        let entry = DiagnosticEntry(
            timestamp: clock.now,
            level: level,
            category: LogSanitizer.sanitize(category),
            message: LogSanitizer.sanitize(message)
        )
        lock.lock()
        buffer.append(entry)
        if buffer.count > maxEntries {
            buffer.removeFirst(buffer.count - maxEntries)
        }
        lock.unlock()
    }

    public func debug(category: String, _ message: String) {
        log(level: .debug, category: category, message)
    }

    public func info(category: String, _ message: String) {
        log(level: .info, category: category, message)
    }

    public func warning(category: String, _ message: String) {
        log(level: .warning, category: category, message)
    }

    public func error(category: String, _ message: String) {
        log(level: .error, category: category, message)
    }

    public func entries() -> [DiagnosticEntry] {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }

    public func clear() {
        lock.lock()
        buffer.removeAll()
        lock.unlock()
    }

    /// Formats all buffered entries into a sanitized plain-text report safe for user sharing.
    public func exportSanitizedText() -> String {
        let snapshot = entries()
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let lines = snapshot.map { entry in
            let ts = formatter.string(from: entry.timestamp)
            return "\(ts) [\(entry.level.rawValue)] [\(entry.category)] \(LogSanitizer.sanitize(entry.message))"
        }
        return lines.joined(separator: "\n")
    }

    /// Atomically exports sanitized diagnostics to disk and returns the output file URL.
    @discardableResult
    public func exportSanitizedFile(
        fileName: String = "marketwrist-diagnostics.log",
        to directory: URL? = nil
    ) throws -> URL {
        let targetDir = directory ?? defaultDirectory
        try fileManager.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let targetURL = targetDir.appendingPathComponent(fileName, isDirectory: false)
        let text = exportSanitizedText()
        try AtomicFileWriter.write(Data(text.utf8), to: targetURL, fileManager: fileManager)
        return targetURL
    }
}
