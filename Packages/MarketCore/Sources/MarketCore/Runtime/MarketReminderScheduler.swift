import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif

/// Authorization status summary independent of Apple framework availability.
public enum ReminderAuthorizationState: String, Sendable, Equatable {
    case notDetermined
    case denied
    case authorized
    case provisional
    case unsupported
}

/// Concrete local notification request derived solely from `SessionEngine` exchange schedules.
public struct PlannedReminder: Sendable, Equatable, Identifiable {
    public let id: String
    public let marketId: MarketID
    public let fireDate: Date
    public let title: String
    public let body: String
    public let tradeDate: String

    public init(
        id: String,
        marketId: MarketID,
        fireDate: Date,
        title: String,
        body: String,
        tradeDate: String
    ) {
        self.id = id
        self.marketId = marketId
        self.fireDate = fireDate
        self.title = title
        self.body = body
        self.tradeDate = tradeDate
    }
}

/// Notification center abstraction enabling deterministic testing without OS prompts.
public protocol ReminderNotificationClient: Sendable {
    func authorizationState() async -> ReminderAuthorizationState
    func requestAuthorization() async throws -> Bool
    func removeAllPendingMarketReminders() async
    func schedule(_ reminders: [PlannedReminder]) async throws
}

/// Production `UNUserNotificationCenter` adapter guarded against non-app CLI test bundles.
public final class SystemReminderNotificationClient: ReminderNotificationClient, @unchecked Sendable {
    public static let identifierPrefix = "com.marketwrist.reminder."

    public init() {}

    public func authorizationState() async -> ReminderAuthorizationState {
        #if canImport(UserNotifications)
        guard Self.isRunningInsideAppBundle else { return .unsupported }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .authorized: return .authorized
        case .provisional: return .provisional
        default: return .authorized
        }
        #else
        return .unsupported
        #endif
    }

    public func requestAuthorization() async throws -> Bool {
        #if canImport(UserNotifications)
        guard Self.isRunningInsideAppBundle else { return false }
        return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        #else
        return false
        #endif
    }

    public func removeAllPendingMarketReminders() async {
        #if canImport(UserNotifications)
        guard Self.isRunningInsideAppBundle else { return }
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let ours = pending.map(\.identifier).filter { $0.hasPrefix(Self.identifierPrefix) }
        if !ours.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: ours)
        }
        #endif
    }

    /// Builds timezone-explicit Gregorian UTC date components so `UNCalendarNotificationTrigger`
    /// never reinterprets GMT components in the device's local timezone.
    public static func triggerDateComponents(for fireDate: Date) -> DateComponents {
        let gmt = TimeZone(secondsFromGMT: 0) ?? .gmt
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = gmt
        var comps = calendar.dateComponents(
            [.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second],
            from: fireDate
        )
        comps.calendar = calendar
        comps.timeZone = gmt
        return comps
    }

    public func schedule(_ reminders: [PlannedReminder]) async throws {
        #if canImport(UserNotifications)
        guard Self.isRunningInsideAppBundle else { return }
        let center = UNUserNotificationCenter.current()

        for reminder in reminders {
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.body
            content.sound = .default

            let comps = Self.triggerDateComponents(for: reminder.fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            let request = UNNotificationRequest(
                identifier: "\(Self.identifierPrefix)\(reminder.id)",
                content: content,
                trigger: trigger
            )
            try await center.add(request)
        }
        #endif
    }

    private static var isRunningInsideAppBundle: Bool {
        let ext = Bundle.main.bundleURL.pathExtension.lowercased()
        return Bundle.main.bundleIdentifier != nil && (ext == "app" || ext == "appex")
    }
}

/// Schedules optional market open/close reminders strictly from `SessionEngine` output.
/// Disabled by default (`remindersEnabled == false`); never requests permissions unless explicitly enabled,
/// caps pending requests at 48 within a 7-day horizon, and clears all pending reminders when turned off.
public struct MarketReminderScheduler: Sendable {
    public static let maxScheduledNotifications = 48
    public static let defaultHorizonDays = 7

    private let client: any ReminderNotificationClient

    public init(client: any ReminderNotificationClient = SystemReminderNotificationClient()) {
        self.client = client
    }

    /// Explicitly requests OS notification authorization only when the user opts into reminders.
    public func requestAuthorizationForOptIn() async throws -> Bool {
        try await client.requestAuthorization()
    }

    /// Synchronizes pending OS notifications with `config`.
    /// When `config.remindersEnabled` is false, immediately clears all pending reminders without requesting permissions.
    @discardableResult
    public func syncReminders(
        config: UserConfig,
        engine: SessionEngine,
        now: Date? = nil
    ) async throws -> [PlannedReminder] {
        await client.removeAllPendingMarketReminders()

        guard config.remindersEnabled else {
            return []
        }

        let authState = await client.authorizationState()
        guard authState == .authorized || authState == .provisional else {
            return []
        }

        let planned = planNotifications(config: config, engine: engine, now: now)
        if !planned.isEmpty {
            try await client.schedule(planned)
        }
        return planned
    }

    /// Pure deterministic planner generating up to `maxCount` (default 48) reminders over the next `horizonDays` (default 7) days.
    public func planNotifications(
        config: UserConfig,
        engine: SessionEngine,
        now: Date? = nil,
        horizonDays: Int = MarketReminderScheduler.defaultHorizonDays,
        maxCount: Int = MarketReminderScheduler.maxScheduledNotifications
    ) -> [PlannedReminder] {
        guard config.remindersEnabled, maxCount > 0, horizonDays > 0 else {
            return []
        }

        let referenceDate = now ?? Date()
        let activeRules = config.reminderRules.filter(\.enabled)
        guard !activeRules.isEmpty else { return [] }

        var candidates: [PlannedReminder] = []

        for rule in activeRules {
            let sessions = engine.upcomingSessions(for: rule.marketId, from: referenceDate, days: horizonDays)
            let groupedByTradeDate = Dictionary(grouping: sessions, by: \.tradeDate)

            for tradeDate in groupedByTradeDate.keys.sorted() {
                let daySessions = (groupedByTradeDate[tradeDate] ?? []).sorted { $0.start < $1.start }
                let regularSessions = daySessions.filter { $0.type.isRegularSession }
                guard let firstRegular = regularSessions.first,
                      let lastRegular = regularSessions.last else {
                    continue
                }

                if let mins = rule.minutesBeforeOpen, mins > 0 {
                    let fireDate = firstRegular.start.addingTimeInterval(-TimeInterval(mins * 60))
                    if fireDate > referenceDate {
                        candidates.append(
                            PlannedReminder(
                                id: "\(rule.marketId.rawValue):\(tradeDate):pre\(mins)",
                                marketId: rule.marketId,
                                fireDate: fireDate,
                                title: "\(rule.marketId.shortCode)即将开盘",
                                body: "距离\(rule.marketId.displayNameZh)常规开盘还有 \(mins) 分钟",
                                tradeDate: tradeDate
                            )
                        )
                    }
                }

                if rule.notifyOnOpen && firstRegular.start > referenceDate {
                    candidates.append(
                        PlannedReminder(
                            id: "\(rule.marketId.rawValue):\(tradeDate):open",
                            marketId: rule.marketId,
                            fireDate: firstRegular.start,
                            title: "\(rule.marketId.shortCode)已开盘",
                            body: "\(rule.marketId.displayNameZh)进入常规交易时段",
                            tradeDate: tradeDate
                        )
                    )
                }

                if rule.notifyOnClose && lastRegular.end > referenceDate {
                    candidates.append(
                        PlannedReminder(
                            id: "\(rule.marketId.rawValue):\(tradeDate):close",
                            marketId: rule.marketId,
                            fireDate: lastRegular.end,
                            title: "\(rule.marketId.shortCode)常规收盘",
                            body: "\(rule.marketId.displayNameZh)常规交易时段已结束",
                            tradeDate: tradeDate
                        )
                    )
                }
            }
        }

        // Deduplicate by identifier and sort chronologically before capping at 48.
        var seen = Set<String>()
        let sorted = candidates
            .sorted { lhs, rhs in
                if lhs.fireDate != rhs.fireDate { return lhs.fireDate < rhs.fireDate }
                return lhs.id < rhs.id
            }
            .filter { seen.insert($0.id).inserted }

        return Array(sorted.prefix(maxCount))
    }
}
