import Foundation

/// Resolved storage container describing whether a real App Group container was available.
public struct ResolvedContainer: Sendable, Equatable {
    public let url: URL
    public let isAppGroup: Bool

    public init(url: URL, isAppGroup: Bool) {
        self.url = url
        self.isAppGroup = isAppGroup
    }
}

/// Safely probes an App Group shared container and falls back with zero errors
/// to local `Application Support/MarketWrist` when Personal Team or re-signing lacks entitlements.
public enum SharedContainerResolver {
    public static var defaultAppGroupID: String {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "MWAppGroupID") as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty,
               trimmed != "$(MW_APP_GROUP_ID)",
               !trimmed.hasPrefix("$(") {
                return trimmed
            }
        }
        return derivedCompanionAppGroupID(from: Bundle.main.bundleIdentifier) ?? ""
    }

    /// Derives the WatchBridge / re-signing auto-assigned App Group ID (`group.<main_bundle_id>`)
    /// from the runtime `CFBundleIdentifier` of the iOS app, Watch app, or Watch widget extension.
    public static func derivedCompanionAppGroupID(from bundleIdentifier: String?) -> String? {
        guard let raw = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }

        let lower = raw.lowercased()
        let isWatchHierarchy = lower.hasSuffix(".watchkitapp.widgets")
            || lower.hasSuffix(".watchkitapp")
            || lower.contains("marketwrist")
        guard isWatchHierarchy else {
            return nil
        }

        let rootID: String
        if let range = raw.range(of: ".watchkitapp.widgets", options: [.caseInsensitive, .anchored, .backwards]) {
            rootID = String(raw[..<range.lowerBound])
        } else if let range = raw.range(of: ".watchkitapp", options: [.caseInsensitive, .anchored, .backwards]) {
            rootID = String(raw[..<range.lowerBound])
        } else {
            rootID = raw
        }

        let dotCount = rootID.filter { $0 == "." }.count
        guard !rootID.isEmpty, dotCount >= 2 else {
            return nil
        }
        return "group.\(rootID)"
    }

    public static func resolveContainer(
        appGroupID: String = defaultAppGroupID,
        fileManager: FileManager = .default,
        fallbackRootDirectory: URL? = nil
    ) -> ResolvedContainer {
        if !appGroupID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let groupURL = fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            let candidate = groupURL.appendingPathComponent("MarketWrist", isDirectory: true)
            if ensureWritableDirectory(candidate, fileManager: fileManager) {
                return ResolvedContainer(url: candidate, isAppGroup: true)
            }
        }

        let fallbackBase: URL
        if let fallbackRootDirectory {
            fallbackBase = fallbackRootDirectory.appendingPathComponent("MarketWrist", isDirectory: true)
        } else if let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            fallbackBase = appSupport.appendingPathComponent("MarketWrist", isDirectory: true)
        } else {
            fallbackBase = fileManager.temporaryDirectory.appendingPathComponent("MarketWrist", isDirectory: true)
        }

        _ = ensureWritableDirectory(fallbackBase, fileManager: fileManager)
        return ResolvedContainer(url: fallbackBase, isAppGroup: false)
    }

    public static func calendarsCacheDirectory(
        appGroupID: String = defaultAppGroupID,
        fileManager: FileManager = .default,
        fallbackRootDirectory: URL? = nil
    ) -> URL {
        resolveContainer(
            appGroupID: appGroupID,
            fileManager: fileManager,
            fallbackRootDirectory: fallbackRootDirectory
        ).url.appendingPathComponent("Calendars", isDirectory: true)
    }

    public static func quotesCacheDirectory(
        appGroupID: String = defaultAppGroupID,
        fileManager: FileManager = .default,
        fallbackRootDirectory: URL? = nil
    ) -> URL {
        resolveContainer(
            appGroupID: appGroupID,
            fileManager: fileManager,
            fallbackRootDirectory: fallbackRootDirectory
        ).url.appendingPathComponent("Quotes", isDirectory: true)
    }

    public static func configFileURL(
        appGroupID: String = defaultAppGroupID,
        fileManager: FileManager = .default,
        fallbackRootDirectory: URL? = nil
    ) -> URL {
        resolveContainer(
            appGroupID: appGroupID,
            fileManager: fileManager,
            fallbackRootDirectory: fallbackRootDirectory
        ).url.appendingPathComponent("user_config.json", isDirectory: false)
    }

    public static func diagnosticsDirectory(
        appGroupID: String = defaultAppGroupID,
        fileManager: FileManager = .default,
        fallbackRootDirectory: URL? = nil
    ) -> URL {
        resolveContainer(
            appGroupID: appGroupID,
            fileManager: fileManager,
            fallbackRootDirectory: fallbackRootDirectory
        ).url.appendingPathComponent("Diagnostics", isDirectory: true)
    }

    private static func ensureWritableDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        do {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
            return fileManager.isWritableFile(atPath: url.path)
        } catch {
            return false
        }
    }
}
