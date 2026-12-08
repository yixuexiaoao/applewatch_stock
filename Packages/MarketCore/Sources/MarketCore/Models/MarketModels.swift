import Foundation

/// Supported global equity markets with ISO 10383 MIC identifiers.
public enum MarketID: String, CaseIterable, Codable, Sendable, Hashable, Identifiable {
    case xshg = "XSHG"
    case xhkg = "XHKG"
    case xnas = "XNAS"
    case xtks = "XTKS"
    case xkrx = "XKRX"

    public var id: String { rawValue }

    /// Default sort order for display lists when no market is pinned.
    public var defaultOrder: Int {
        switch self {
        case .xshg: return 0
        case .xhkg: return 1
        case .xnas: return 2
        case .xtks: return 3
        case .xkrx: return 4
        }
    }

    public var displayNameZh: String {
        switch self {
        case .xshg: return "A股（沪深）"
        case .xhkg: return "港股（HKEX）"
        case .xnas: return "美股（NYSE/Nasdaq）"
        case .xtks: return "日股（JPX/TSE）"
        case .xkrx: return "韩股（KRX）"
        }
    }

    public var displayNameEn: String {
        switch self {
        case .xshg: return "China A-Shares (SSE/SZSE)"
        case .xhkg: return "Hong Kong (HKEX)"
        case .xnas: return "US Equities (NYSE/Nasdaq)"
        case .xtks: return "Japan (JPX/TSE)"
        case .xkrx: return "South Korea (KRX)"
        }
    }

    public var shortCode: String {
        switch self {
        case .xshg: return "A股"
        case .xhkg: return "港股"
        case .xnas: return "美股"
        case .xtks: return "日股"
        case .xkrx: return "韩股"
        }
    }

    /// Single-character compact badge for tight circular rings, corners, and inline complications.
    public var singleCharTag: String {
        switch self {
        case .xshg: return "A"
        case .xhkg: return "港"
        case .xnas: return "美"
        case .xtks: return "日"
        case .xkrx: return "韩"
        }
    }

    public var defaultTimezoneIdentifier: String {
        switch self {
        case .xshg: return "Asia/Shanghai"
        case .xhkg: return "Asia/Hong_Kong"
        case .xnas: return "America/New_York"
        case .xtks: return "Asia/Tokyo"
        case .xkrx: return "Asia/Seoul"
        }
    }

    public var defaultCurrency: String {
        switch self {
        case .xshg: return "CNY"
        case .xhkg: return "HKD"
        case .xnas: return "USD"
        case .xtks: return "JPY"
        case .xkrx: return "KRW"
        }
    }

    /// Associated exchange MIC codes grouped under this market calendar.
    public var venueMICs: [String] {
        switch self {
        case .xshg: return ["XSHG", "XSHE", "BJSE"]
        case .xhkg: return ["XHKG"]
        case .xnas: return ["XNAS", "XNYS", "ARCX", "BATS", "IEXG"]
        case .xtks: return ["XTKS", "XJPX"]
        case .xkrx: return ["XKRX", "XKOS"]
        }
    }

    /// Resolves a MarketID from any associated ISO MIC code (case-insensitive).
    public static func from(venueMIC: String) -> MarketID? {
        let normalized = venueMIC.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if let direct = MarketID(rawValue: normalized) {
            return direct
        }
        for market in allCases where market.venueMICs.contains(normalized) {
            return market
        }
        return nil
    }

    /// Extensible metadata descriptor for this built-in market.
    public var descriptor: MarketDescriptor {
        MarketDescriptor(
            id: rawValue,
            marketId: self,
            displayNameZh: displayNameZh,
            displayNameEn: displayNameEn,
            shortCode: shortCode,
            timezoneIdentifier: defaultTimezoneIdentifier,
            currency: defaultCurrency,
            isBuiltIn: true
        )
    }
}

/// Extensible metadata structure supporting both built-in markets and future P2 market expansions.
public struct MarketDescriptor: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let marketId: MarketID?
    public let displayNameZh: String
    public let displayNameEn: String
    public let shortCode: String
    public let timezoneIdentifier: String
    public let currency: String
    public let isBuiltIn: Bool

    public init(
        id: String,
        marketId: MarketID? = nil,
        displayNameZh: String,
        displayNameEn: String,
        shortCode: String,
        timezoneIdentifier: String,
        currency: String,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.marketId = marketId
        self.displayNameZh = displayNameZh
        self.displayNameEn = displayNameEn
        self.shortCode = shortCode
        self.timezoneIdentifier = timezoneIdentifier
        self.currency = currency
        self.isBuiltIn = isBuiltIn
    }

    public static var builtInMarkets: [MarketDescriptor] {
        MarketID.allCases.map(\.descriptor)
    }
}

/// Scheduled trading status of a market at an evaluation timestamp.
public enum MarketStatus: String, CaseIterable, Codable, Sendable, Hashable {
    case closedWeekend = "CLOSED_WEEKEND"
    case closedHoliday = "CLOSED_HOLIDAY"
    case closedOther = "CLOSED_OTHER"
    case preMarket = "PRE_MARKET"
    case openingAuction = "OPENING_AUCTION"
    case regularAM = "REGULAR_AM"
    case lunchBreak = "LUNCH_BREAK"
    case regularPM = "REGULAR_PM"
    case regular = "REGULAR"
    case closingAuction = "CLOSING_AUCTION"
    case afterHours = "AFTER_HOURS"
    case overnight = "OVERNIGHT"
    case closed = "CLOSED"
    case unknown = "UNKNOWN"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = MarketStatus(rawValue: raw.uppercased()) ?? .unknown
    }

    /// True whenever active order matching or extended-hours trading is underway.
    public var isTradingActive: Bool {
        switch self {
        case .preMarket, .openingAuction, .regularAM, .regularPM, .regular,
             .closingAuction, .afterHours, .overnight:
            return true
        case .lunchBreak, .closed, .closedWeekend, .closedHoliday, .closedOther, .unknown:
            return false
        }
    }

    /// True only during continuous regular-hours trading (excluding auctions, lunch break, and extended hours).
    public var isRegularSession: Bool {
        switch self {
        case .regularAM, .regularPM, .regular:
            return true
        default:
            return false
        }
    }

    /// True during pre-market, after-hours, or overnight extended sessions.
    public var isExtendedSession: Bool {
        switch self {
        case .preMarket, .afterHours, .overnight:
            return true
        default:
            return false
        }
    }

    /// True when the market is not currently in an active or lunch-break intraday phase.
    public var isClosed: Bool {
        switch self {
        case .closed, .closedWeekend, .closedHoliday, .closedOther:
            return true
        default:
            return false
        }
    }

    public var localizedTitleZh: String {
        switch self {
        case .closedWeekend: return "周末休市"
        case .closedHoliday: return "节假日休市"
        case .closedOther: return "临时休市"
        case .preMarket: return "盘前"
        case .openingAuction: return "集合竞价"
        case .regularAM: return "早盘交易"
        case .lunchBreak: return "午休"
        case .regularPM: return "午盘交易"
        case .regular: return "交易中"
        case .closingAuction: return "收盘竞价"
        case .afterHours: return "盘后"
        case .overnight: return "夜盘"
        case .closed: return "已闭市"
        case .unknown: return "日历待更新"
        }
    }

    public var shortTitleZh: String {
        switch self {
        case .regularAM, .regularPM, .regular: return "交易中"
        case .preMarket: return "盘前"
        case .openingAuction: return "竞价"
        case .lunchBreak: return "午休"
        case .closingAuction: return "收盘竞价"
        case .afterHours: return "盘后"
        case .overnight: return "夜盘"
        case .closedWeekend: return "周末休市"
        case .closedHoliday: return "节假日"
        case .closedOther: return "休市"
        case .closed: return "已闭市"
        case .unknown: return "未知"
        }
    }

    public var localizedTitleEn: String {
        switch self {
        case .closedWeekend: return "Weekend Closed"
        case .closedHoliday: return "Holiday Closed"
        case .closedOther: return "Closed"
        case .preMarket: return "Pre-Market"
        case .openingAuction: return "Opening Auction"
        case .regularAM: return "Morning Session"
        case .lunchBreak: return "Lunch Break"
        case .regularPM: return "Afternoon Session"
        case .regular: return "Regular Trading"
        case .closingAuction: return "Closing Auction"
        case .afterHours: return "After-Hours"
        case .overnight: return "Overnight"
        case .closed: return "Closed"
        case .unknown: return "Unknown"
        }
    }
}

/// Trading session phase type stored in market calendars and quote snapshots.
public enum SessionType: String, CaseIterable, Codable, Sendable, Hashable {
    case preMarket = "PRE_MARKET"
    case openingAuction = "OPENING_AUCTION"
    case regularAM = "REGULAR_AM"
    case lunchBreak = "LUNCH_BREAK"
    case regularPM = "REGULAR_PM"
    case regular = "REGULAR"
    case closingAuction = "CLOSING_AUCTION"
    case afterHours = "AFTER_HOURS"
    case overnight = "OVERNIGHT"
    case unknown = "UNKNOWN"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = SessionType(rawValue: raw.uppercased()) ?? .unknown
    }

    public var marketStatus: MarketStatus {
        switch self {
        case .preMarket: return .preMarket
        case .openingAuction: return .openingAuction
        case .regularAM: return .regularAM
        case .lunchBreak: return .lunchBreak
        case .regularPM: return .regularPM
        case .regular: return .regular
        case .closingAuction: return .closingAuction
        case .afterHours: return .afterHours
        case .overnight: return .overnight
        case .unknown: return .unknown
        }
    }

    public var isRegularSession: Bool {
        switch self {
        case .regularAM, .regularPM, .regular:
            return true
        default:
            return false
        }
    }

    public var isTradingSession: Bool {
        switch self {
        case .lunchBreak, .unknown:
            return false
        default:
            return true
        }
    }

    public var localizedTitleZh: String {
        marketStatus.localizedTitleZh
    }

    public var localizedTitleEn: String {
        marketStatus.localizedTitleEn
    }
}

/// Classification of a calendar daily override entry.
public enum OverrideKind: String, CaseIterable, Codable, Sendable, Hashable {
    case closedHoliday = "CLOSED_HOLIDAY"
    case earlyClose = "EARLY_CLOSE"
    case delayedOpen = "DELAYED_OPEN"
    case adjustedWeekendClosed = "ADJUSTED_WEEKEND_CLOSED"
    case closedOther = "CLOSED_OTHER"
    case specialSession = "SPECIAL_SESSION"
    case unknown = "UNKNOWN"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = OverrideKind(rawValue: raw.uppercased()) ?? .unknown
    }

    public var isClosedDay: Bool {
        switch self {
        case .closedHoliday, .adjustedWeekendClosed, .closedOther:
            return true
        default:
            return false
        }
    }
}

/// Template describing a session window in exchange-local HH:mm coordinates.
public struct SessionTemplate: Codable, Sendable, Equatable, Hashable {
    public let type: SessionType
    public let startLocal: String
    public let endLocal: String
    public let crossesMidnight: Bool?
    public let randomCloseEarliestLocal: String?
    public let randomCloseLatestLocal: String?

    public init(
        type: SessionType,
        startLocal: String,
        endLocal: String,
        crossesMidnight: Bool? = nil,
        randomCloseEarliestLocal: String? = nil,
        randomCloseLatestLocal: String? = nil
    ) {
        self.type = type
        self.startLocal = startLocal
        self.endLocal = endLocal
        self.crossesMidnight = crossesMidnight
        self.randomCloseEarliestLocal = randomCloseEarliestLocal
        self.randomCloseLatestLocal = randomCloseLatestLocal
    }
}

/// Date-specific exception overriding default weekday trading sessions.
public struct DailyOverride: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { date }
    public let date: String
    public let kind: OverrideKind
    public let reasonZh: String
    public let reasonEn: String
    public let provisional: Bool
    public let sessions: [SessionTemplate]

    public init(
        date: String,
        kind: OverrideKind,
        reasonZh: String,
        reasonEn: String,
        provisional: Bool = false,
        sessions: [SessionTemplate] = []
    ) {
        self.date = date
        self.kind = kind
        self.reasonZh = reasonZh
        self.reasonEn = reasonEn
        self.provisional = provisional
        self.sessions = sessions
    }
}

/// Complete exchange trading calendar JSON schema (schemaVersion 1).
public struct MarketCalendarFile: Codable, Sendable, Equatable, Hashable {
    public let schemaVersion: Int
    public let marketId: MarketID
    public let displayNameZh: String
    public let displayNameEn: String
    public let shortCode: String
    public let timezone: String
    public let currency: String
    public let calendarVersion: String
    public let coverageStart: String
    public let coverageEnd: String
    public let verifiedUntil: String
    public let source: String
    public let notes: String
    public let defaultWeekdays: [Int]
    public let defaultSessions: [SessionTemplate]
    public let dailyOverrides: [DailyOverride]
    public let defaultIndices: [String]
    public let sha256: String

    public init(
        schemaVersion: Int = 1,
        marketId: MarketID,
        displayNameZh: String,
        displayNameEn: String,
        shortCode: String,
        timezone: String,
        currency: String,
        calendarVersion: String,
        coverageStart: String,
        coverageEnd: String,
        verifiedUntil: String,
        source: String,
        notes: String,
        defaultWeekdays: [Int],
        defaultSessions: [SessionTemplate],
        dailyOverrides: [DailyOverride],
        defaultIndices: [String],
        sha256: String
    ) {
        self.schemaVersion = schemaVersion
        self.marketId = marketId
        self.displayNameZh = displayNameZh
        self.displayNameEn = displayNameEn
        self.shortCode = shortCode
        self.timezone = timezone
        self.currency = currency
        self.calendarVersion = calendarVersion
        self.coverageStart = coverageStart
        self.coverageEnd = coverageEnd
        self.verifiedUntil = verifiedUntil
        self.source = source
        self.notes = notes
        self.defaultWeekdays = defaultWeekdays
        self.defaultSessions = defaultSessions
        self.dailyOverrides = dailyOverrides
        self.defaultIndices = defaultIndices
        self.sha256 = sha256
    }
}

/// Bounds of a non-deterministic closing auction window (e.g., HKEX CAS 16:08–16:10).
public struct RandomCloseWindow: Codable, Sendable, Equatable, Hashable {
    public let earliestEnd: Date
    public let latestEnd: Date

    public init(earliestEnd: Date, latestEnd: Date) {
        self.earliestEnd = earliestEnd
        self.latestEnd = latestEnd
    }
}

/// Concrete UTC session interval [start, end) anchored to an exchange trade date.
public struct ResolvedSession: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let type: SessionType
    public let tradeDate: String
    public let start: Date
    public let end: Date
    public let randomCloseWindow: RandomCloseWindow?

    public init(
        id: String,
        type: SessionType,
        tradeDate: String,
        start: Date,
        end: Date,
        randomCloseWindow: RandomCloseWindow? = nil
    ) {
        self.id = id
        self.type = type
        self.tradeDate = tradeDate
        self.start = start
        self.end = end
        self.randomCloseWindow = randomCloseWindow
    }

    /// Left-closed, right-open interval check: start <= date < end.
    public func contains(_ date: Date) -> Bool {
        date >= start && date < end
    }

    /// Fractional progress in [0.0, 1.0] when date falls inside [start, end).
    public func progress(at date: Date) -> Double? {
        let total = end.timeIntervalSince(start)
        guard total > 0, contains(date) else { return nil }
        let elapsed = date.timeIntervalSince(start)
        return min(max(elapsed / total, 0.0), 1.0)
    }
}

/// Semantic phase badge and localized next-event countdown guidance derived from a `MarketEvaluation`.
public struct PhaseGuidance: Sendable, Equatable, Hashable {
    public let phaseBadgeZh: String
    public let nextEventLabelZh: String
    public let nextEventDate: Date?
    public let secondaryEventLabelZh: String?
    public let secondaryEventDate: Date?

    public init(
        phaseBadgeZh: String,
        nextEventLabelZh: String,
        nextEventDate: Date?,
        secondaryEventLabelZh: String? = nil,
        secondaryEventDate: Date? = nil
    ) {
        self.phaseBadgeZh = phaseBadgeZh
        self.nextEventLabelZh = nextEventLabelZh
        self.nextEventDate = nextEventDate
        self.secondaryEventLabelZh = secondaryEventLabelZh
        self.secondaryEventDate = secondaryEventDate
    }

    /// Guaranteed <= 2 CJK-character phase badge for tight watchOS circular rings and Infograph corner gauge caps.
    public var compactPhaseBadgeZh: String {
        switch phaseBadgeZh {
        case "周末休市", "已闭市", "临时休市":
            return "休市"
        case "节假日":
            return "假日"
        case "收盘竞价":
            return "收竞"
        case "集合竞价":
            return "竞价"
        case "待更新":
            return "待更"
        default:
            if phaseBadgeZh.count <= 2 {
                return phaseBadgeZh
            }
            return String(phaseBadgeZh.prefix(2))
        }
    }
}

/// Full point-in-time evaluation of a market's schedule and countdown targets.
public struct MarketEvaluation: Sendable, Equatable, Hashable {
    public let marketId: MarketID
    public let displayNameZh: String
    public let shortCode: String
    public let timezoneIdentifier: String
    public let evaluatedAt: Date
    public let status: MarketStatus
    public let currentSession: ResolvedSession?
    public let nextSession: ResolvedSession?
    public let nextRegularOpen: Date?
    public let currentPhaseEnd: Date?
    public let finalRegularClose: Date?
    public let daySessions: [ResolvedSession]
    public let tradeDate: String
    public let earlyClose: Bool
    public let specialSchedule: Bool
    public let specialReason: String?
    public let calendarStale: Bool
    public let calendarExpiringSoon: Bool
    public let coverageEnd: String
    public let venueStatus: String
    public let phaseProgress: Double?
    public let nextHolidayOrSpecial: DailyOverride?
    public let includeOvernight: Bool

    public init(
        marketId: MarketID,
        displayNameZh: String,
        shortCode: String,
        timezoneIdentifier: String,
        evaluatedAt: Date,
        status: MarketStatus,
        currentSession: ResolvedSession?,
        nextSession: ResolvedSession?,
        nextRegularOpen: Date?,
        currentPhaseEnd: Date?,
        finalRegularClose: Date?,
        daySessions: [ResolvedSession],
        tradeDate: String,
        earlyClose: Bool,
        specialSchedule: Bool,
        specialReason: String?,
        calendarStale: Bool,
        calendarExpiringSoon: Bool,
        coverageEnd: String,
        venueStatus: String = "SCHEDULED",
        phaseProgress: Double?,
        nextHolidayOrSpecial: DailyOverride?,
        includeOvernight: Bool = false
    ) {
        self.marketId = marketId
        self.displayNameZh = displayNameZh
        self.shortCode = shortCode
        self.timezoneIdentifier = timezoneIdentifier
        self.evaluatedAt = evaluatedAt
        self.status = status
        self.currentSession = currentSession
        self.nextSession = nextSession
        self.nextRegularOpen = nextRegularOpen
        self.currentPhaseEnd = currentPhaseEnd
        self.finalRegularClose = finalRegularClose
        self.daySessions = daySessions
        self.tradeDate = tradeDate
        self.earlyClose = earlyClose
        self.specialSchedule = specialSchedule
        self.specialReason = specialReason
        self.calendarStale = calendarStale
        self.calendarExpiringSoon = calendarExpiringSoon
        self.coverageEnd = coverageEnd
        self.venueStatus = venueStatus
        self.phaseProgress = phaseProgress
        self.nextHolidayOrSpecial = nextHolidayOrSpecial
        self.includeOvernight = includeOvernight
    }

    /// Exchange IANA TimeZone resolved from `timezoneIdentifier`.
    public var timeZone: TimeZone {
        TimeZone(identifier: timezoneIdentifier) ?? .gmt
    }

    /// Primary target timestamp for UI countdown display.
    public var primaryCountdownTarget: Date? {
        if let currentPhaseEnd, currentPhaseEnd > evaluatedAt {
            return currentPhaseEnd
        }
        return nextRegularOpen ?? nextSession?.start
    }

    /// Normalized `[0, 1]` ring progress for circular/linear watchOS gauges across active and closed wait states.
    public var ringProgress: Double {
        if let phaseProgress, phaseProgress.isFinite {
            return min(max(phaseProgress, 0.0), 1.0)
        }
        if let target = phaseGuidance.nextEventDate ?? primaryCountdownTarget {
            let remaining = target.timeIntervalSince(evaluatedAt)
            if remaining <= 0 {
                return 1.0
            }
            let referenceWindow: TimeInterval = 12 * 3600
            let progress = 1.0 - min(remaining / referenceWindow, 1.0)
            return min(max(progress, 0.06), 0.96)
        }
        return 0.0
    }

    /// Semantic Chinese phase badge and next-event countdown guidance across all five markets.
    public var phaseGuidance: PhaseGuidance {
        if calendarStale {
            return PhaseGuidance(
                phaseBadgeZh: "待更新",
                nextEventLabelZh: "请更新日历",
                nextEventDate: nil
            )
        }

        if marketId == .xnas {
            switch status {
            case .overnight:
                return PhaseGuidance(
                    phaseBadgeZh: "夜盘",
                    nextEventLabelZh: "距早盘",
                    nextEventDate: currentPhaseEnd,
                    secondaryEventLabelZh: "正盘",
                    secondaryEventDate: nextRegularOpen
                )
            case .preMarket:
                return PhaseGuidance(
                    phaseBadgeZh: "早盘",
                    nextEventLabelZh: "距开盘",
                    nextEventDate: nextRegularOpen ?? currentPhaseEnd,
                    secondaryEventLabelZh: "收盘",
                    secondaryEventDate: finalRegularClose
                )
            case .regular:
                return PhaseGuidance(
                    phaseBadgeZh: "盘中",
                    nextEventLabelZh: "距收盘",
                    nextEventDate: currentPhaseEnd,
                    secondaryEventLabelZh: "盘后",
                    secondaryEventDate: nextSession?.start
                )
            case .afterHours:
                if let nextOvernightStart = nextSession?.start,
                   nextSession?.type == .overnight {
                    let gapAfterClose = currentPhaseEnd.map { nextOvernightStart.timeIntervalSince($0) } ?? .infinity
                    let isFollowedByDailyPause = gapAfterClose > 0 && gapAfterClose <= 2 * 3600
                    return PhaseGuidance(
                        phaseBadgeZh: "盘后",
                        nextEventLabelZh: isFollowedByDailyPause ? "距暂停" : "距闭市",
                        nextEventDate: currentPhaseEnd ?? nextOvernightStart,
                        secondaryEventLabelZh: "夜盘",
                        secondaryEventDate: nextOvernightStart
                    )
                }
                return PhaseGuidance(
                    phaseBadgeZh: "盘后",
                    nextEventLabelZh: "距闭市",
                    nextEventDate: currentPhaseEnd
                )
            case .closed, .closedWeekend, .closedHoliday, .closedOther:
                let isDailyPause = (status == .closed)
                    && (nextSession?.type == .overnight)
                    && (currentPhaseEnd != nil)
                let badge = isDailyPause ? "暂停" : status.shortTitleZh
                if nextSession?.type == .overnight {
                    return PhaseGuidance(
                        phaseBadgeZh: badge,
                        nextEventLabelZh: "距夜盘",
                        nextEventDate: nextSession?.start,
                        secondaryEventLabelZh: "正盘",
                        secondaryEventDate: nextRegularOpen
                    )
                }
                if nextSession?.type == .preMarket {
                    return PhaseGuidance(
                        phaseBadgeZh: badge,
                        nextEventLabelZh: "距早盘",
                        nextEventDate: nextSession?.start,
                        secondaryEventLabelZh: "正盘",
                        secondaryEventDate: nextRegularOpen
                    )
                }
                return PhaseGuidance(
                    phaseBadgeZh: badge,
                    nextEventLabelZh: "距开盘",
                    nextEventDate: nextRegularOpen ?? nextSession?.start
                )
            default:
                return PhaseGuidance(
                    phaseBadgeZh: status.shortTitleZh,
                    nextEventLabelZh: "距开盘",
                    nextEventDate: primaryCountdownTarget
                )
            }
        }

        switch status {
        case .openingAuction:
            return PhaseGuidance(
                phaseBadgeZh: "竞价",
                nextEventLabelZh: "距开盘",
                nextEventDate: nextRegularOpen ?? currentPhaseEnd
            )
        case .preMarket:
            return PhaseGuidance(
                phaseBadgeZh: "盘前",
                nextEventLabelZh: "距开盘",
                nextEventDate: nextRegularOpen ?? currentPhaseEnd
            )
        case .regularAM:
            let hasLunchBreak = daySessions.contains { $0.type == .lunchBreak }
            return PhaseGuidance(
                phaseBadgeZh: "早盘",
                nextEventLabelZh: hasLunchBreak ? "距午休" : "距收盘",
                nextEventDate: currentPhaseEnd
            )
        case .lunchBreak:
            return PhaseGuidance(
                phaseBadgeZh: "午休",
                nextEventLabelZh: "距午盘",
                nextEventDate: nextRegularOpen ?? currentPhaseEnd
            )
        case .regularPM:
            let hasClosingAuction = nextSession?.type == .closingAuction
            return PhaseGuidance(
                phaseBadgeZh: "午盘",
                nextEventLabelZh: hasClosingAuction ? "距竞价" : "距收盘",
                nextEventDate: currentPhaseEnd
            )
        case .regular:
            return PhaseGuidance(
                phaseBadgeZh: "盘中",
                nextEventLabelZh: "距收盘",
                nextEventDate: currentPhaseEnd
            )
        case .closingAuction:
            return PhaseGuidance(
                phaseBadgeZh: "收盘竞价",
                nextEventLabelZh: "随机收市",
                nextEventDate: currentPhaseEnd
            )
        case .closed, .closedWeekend, .closedHoliday, .closedOther:
            let badge = status.shortTitleZh
            if nextSession?.type == .openingAuction {
                return PhaseGuidance(
                    phaseBadgeZh: badge,
                    nextEventLabelZh: "距竞价",
                    nextEventDate: nextSession?.start,
                    secondaryEventLabelZh: "开盘",
                    secondaryEventDate: nextRegularOpen
                )
            }
            let hasMorningAfternoon = (marketId != .xkrx)
            return PhaseGuidance(
                phaseBadgeZh: badge,
                nextEventLabelZh: hasMorningAfternoon ? "距早盘" : "距开盘",
                nextEventDate: nextRegularOpen ?? nextSession?.start
            )
        default:
            return PhaseGuidance(
                phaseBadgeZh: status.shortTitleZh,
                nextEventLabelZh: "距开盘",
                nextEventDate: primaryCountdownTarget
            )
        }
    }
}
