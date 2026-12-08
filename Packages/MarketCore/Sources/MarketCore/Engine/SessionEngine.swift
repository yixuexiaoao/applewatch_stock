import Foundation

/// Abstraction over current wall-clock time so all schedule calculations are deterministic in tests.
public protocol ClockProtocol: Sendable {
    var now: Date { get }
}

/// Live system UTC clock.
public struct SystemClock: ClockProtocol {
    public init() {}
    public var now: Date { Date() }
}

/// Deterministic fixed clock for reproducible unit and UI tests.
public struct FixedClock: ClockProtocol {
    public let now: Date
    public init(now: Date) {
        self.now = now
    }
}

/// Pure UTC market schedule evaluation engine driven by exchange calendars and IANA timezones.
public struct SessionEngine: Sendable {
    private let repository: CalendarRepository?
    private let clock: any ClockProtocol

    public init(repository: CalendarRepository = CalendarRepository(), clock: any ClockProtocol = SystemClock()) {
        self.repository = repository
        self.clock = clock
    }

    /// Initializes a stateless engine when callers evaluate directly from explicit `MarketCalendarFile` values.
    public init(statelessClock clock: any ClockProtocol = SystemClock()) {
        self.repository = nil
        self.clock = clock
    }

    /// Evaluates a single market using the configured `CalendarRepository`.
    public func evaluate(
        marketId: MarketID,
        at date: Date? = nil,
        includeOvernight: Bool = false
    ) throws -> MarketEvaluation {
        guard let repository else {
            throw CalendarRepositoryError.calendarNotFound(marketId)
        }
        let calendarFile = try repository.calendar(for: marketId)
        return Self.evaluate(calendar: calendarFile, at: date ?? clock.now, includeOvernight: includeOvernight)
    }

    /// Evaluates multiple markets, omitting any that cannot be loaded from the repository.
    public func evaluateAll(
        marketIds: [MarketID] = MarketID.allCases,
        at date: Date? = nil,
        includeOvernight: Bool = false
    ) -> [MarketEvaluation] {
        let targetDate = date ?? clock.now
        return marketIds.compactMap { try? evaluate(marketId: $0, at: targetDate, includeOvernight: includeOvernight) }
    }

    /// Evaluates a market calendar purely from `calendar` and a UTC `Date`.
    public static func evaluate(
        calendar calendarFile: MarketCalendarFile,
        at evaluatedAt: Date,
        includeOvernight: Bool = false
    ) -> MarketEvaluation {
        guard let timeZone = TimeZone(identifier: calendarFile.timezone),
              let coverageStartParts = CalendarValidator.parseLocalDate(calendarFile.coverageStart),
              let coverageEndParts = CalendarValidator.parseLocalDate(calendarFile.coverageEnd) else {
            return staleEvaluation(
                calendarFile: calendarFile,
                evaluatedAt: evaluatedAt,
                reason: "日历配置无效",
                includeOvernight: includeOvernight
            )
        }

        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = timeZone
        gregorian.locale = Locale(identifier: "en_US_POSIX")

        let localComponents = gregorian.dateComponents([.year, .month, .day], from: evaluatedAt)
        guard let localYear = localComponents.year,
              let localMonth = localComponents.month,
              let localDay = localComponents.day else {
            return staleEvaluation(
                calendarFile: calendarFile,
                evaluatedAt: evaluatedAt,
                reason: "无法解析当地时间",
                includeOvernight: includeOvernight
            )
        }
        let localDateString = formatDate(year: localYear, month: localMonth, day: localDay)

        guard let coverageStartDate = makeZonedDate(
            year: coverageStartParts.year,
            month: coverageStartParts.month,
            day: coverageStartParts.day,
            hour: 0,
            minute: 0,
            in: gregorian
        ),
        let coverageEndDayStart = makeZonedDate(
            year: coverageEndParts.year,
            month: coverageEndParts.month,
            day: coverageEndParts.day,
            hour: 0,
            minute: 0,
            in: gregorian
        ),
        let coverageEndExclusive = gregorian.date(byAdding: .day, value: 1, to: coverageEndDayStart),
        let localDayStart = makeZonedDate(
            year: localYear,
            month: localMonth,
            day: localDay,
            hour: 0,
            minute: 0,
            in: gregorian
        ) else {
            return staleEvaluation(
                calendarFile: calendarFile,
                evaluatedAt: evaluatedAt,
                reason: "日历范围解析失败",
                includeOvernight: includeOvernight
            )
        }

        // Strict boundary: beyond coverage range, mark calendarStale = true and status = .unknown without guessing holidays.
        if evaluatedAt < coverageStartDate || evaluatedAt >= coverageEndExclusive {
            return staleEvaluation(
                calendarFile: calendarFile,
                evaluatedAt: evaluatedAt,
                tradeDate: localDateString,
                reason: "日历已超出覆盖范围（至 \(calendarFile.coverageEnd)），请更新日历",
                includeOvernight: includeOvernight
            )
        }

        let daysUntilExpiry = gregorian.dateComponents([.day], from: localDayStart, to: coverageEndDayStart).day ?? Int.max
        let expiringSoon = daysUntilExpiry <= 14

        let overridesByDate = Dictionary(uniqueKeysWithValues: calendarFile.dailyOverrides.map { ($0.date, $0) })
        let nextHolidayOrSpecial = calendarFile.dailyOverrides.first {
            $0.date >= localDateString && $0.kind != .adjustedWeekendClosed
        } ?? calendarFile.dailyOverrides.first {
            $0.date >= localDateString
        }

        // Scan [localDate - 1, localDate, localDate + 1, localDate + 2] so cross-midnight sessions,
        // US overnight sessions (starting D-1 20:00 ET for trade date D), and TZ offsets are exact.
        let prevDate = stepLocalDate(from: localDayStart, byDays: -1, in: gregorian)
        let currDate: (year: Int, month: Int, day: Int, string: String)? = (
            year: localYear,
            month: localMonth,
            day: localDay,
            string: localDateString
        )
        let nextDate = stepLocalDate(from: localDayStart, byDays: 1, in: gregorian)
        let nextNextDate = stepLocalDate(from: localDayStart, byDays: 2, in: gregorian)

        let candidateDays = [prevDate, currDate, nextDate, nextNextDate]
            .compactMap { $0 }
            .filter { $0.string >= calendarFile.coverageStart && $0.string <= calendarFile.coverageEnd }
        let candidateSchedules = candidateDays.map { day in
            resolveDay(
                year: day.year,
                month: day.month,
                day: day.day,
                dateString: day.string,
                calendarFile: calendarFile,
                overridesByDate: overridesByDate,
                gregorian: gregorian,
                includeOvernight: includeOvernight
            )
        }

        // Locate active session [start, end).
        var activePair: (schedule: ResolvedDaySchedule, session: ResolvedSession)?
        for schedule in candidateSchedules {
            if let hit = schedule.sessions.first(where: { $0.contains(evaluatedAt) }) {
                activePair = (schedule, hit)
                break
            }
        }

        if let active = activePair {
            let daySessions = active.schedule.sessions
            let sameDayNext = daySessions.first { $0.start > evaluatedAt }
            let nextSession = sameDayNext ?? findFirstFutureSession(
                afterLocalDate: active.schedule.dateString,
                afterTime: evaluatedAt,
                coverageEnd: calendarFile.coverageEnd,
                calendarFile: calendarFile,
                overridesByDate: overridesByDate,
                gregorian: gregorian,
                regularOnly: false,
                includeOvernight: includeOvernight
            )

            let sameDayNextRegular = daySessions.first { $0.type.isRegularSession && $0.start > evaluatedAt }
            let nextRegularOpen = sameDayNextRegular?.start ?? findFirstFutureSession(
                afterLocalDate: active.schedule.dateString,
                afterTime: evaluatedAt,
                coverageEnd: calendarFile.coverageEnd,
                calendarFile: calendarFile,
                overridesByDate: overridesByDate,
                gregorian: gregorian,
                regularOnly: true,
                includeOvernight: includeOvernight
            )?.start

            let finalRegularClose = daySessions.last(where: { $0.type.isRegularSession })?.end

            return MarketEvaluation(
                marketId: calendarFile.marketId,
                displayNameZh: calendarFile.displayNameZh,
                shortCode: calendarFile.shortCode,
                timezoneIdentifier: calendarFile.timezone,
                evaluatedAt: evaluatedAt,
                status: active.session.type.marketStatus,
                currentSession: active.session,
                nextSession: nextSession,
                nextRegularOpen: nextRegularOpen,
                currentPhaseEnd: active.session.end,
                finalRegularClose: finalRegularClose,
                daySessions: daySessions,
                tradeDate: active.schedule.dateString,
                earlyClose: active.schedule.earlyClose,
                specialSchedule: active.schedule.specialSchedule,
                specialReason: active.schedule.specialReason,
                calendarStale: false,
                calendarExpiringSoon: expiringSoon,
                coverageEnd: calendarFile.coverageEnd,
                venueStatus: "SCHEDULED",
                phaseProgress: active.session.progress(at: evaluatedAt),
                nextHolidayOrSpecial: nextHolidayOrSpecial,
                includeOvernight: includeOvernight
            )
        }

        // Not inside any active session; evaluate localDate's schedule.
        let localSchedule = candidateSchedules.first(where: { $0.dateString == localDateString })
            ?? resolveDay(
                year: localYear,
                month: localMonth,
                day: localDay,
                dateString: localDateString,
                calendarFile: calendarFile,
                overridesByDate: overridesByDate,
                gregorian: gregorian,
                includeOvernight: includeOvernight
            )

        let daySessions = localSchedule.sessions
        let finalRegularClose = daySessions.last(where: { $0.type.isRegularSession })?.end

        if !daySessions.isEmpty {
            let previousToday = daySessions.last { $0.end <= evaluatedAt }
            let nextToday = daySessions.first { $0.start > evaluatedAt }

            if let prev = previousToday, let next = nextToday {
                // Intra-day transition gap (e.g., A-share 09:25-09:30 between opening auction and regular open).
                let status: MarketStatus = (prev.type == .openingAuction && next.type.isRegularSession) ? .preMarket : .closed
                let gapDuration = next.start.timeIntervalSince(prev.end)
                let progress: Double? = gapDuration > 0
                    ? min(max(evaluatedAt.timeIntervalSince(prev.end) / gapDuration, 0.0), 1.0)
                    : nil
                let nextRegular = daySessions.first(where: { $0.type.isRegularSession && $0.start > evaluatedAt })?.start
                    ?? findFirstFutureSession(
                        afterLocalDate: localDateString,
                        afterTime: evaluatedAt,
                        coverageEnd: calendarFile.coverageEnd,
                        calendarFile: calendarFile,
                        overridesByDate: overridesByDate,
                        gregorian: gregorian,
                        regularOnly: true,
                        includeOvernight: includeOvernight
                    )?.start

                return MarketEvaluation(
                    marketId: calendarFile.marketId,
                    displayNameZh: calendarFile.displayNameZh,
                    shortCode: calendarFile.shortCode,
                    timezoneIdentifier: calendarFile.timezone,
                    evaluatedAt: evaluatedAt,
                    status: status,
                    currentSession: nil,
                    nextSession: next,
                    nextRegularOpen: nextRegular,
                    currentPhaseEnd: next.start,
                    finalRegularClose: finalRegularClose,
                    daySessions: daySessions,
                    tradeDate: localDateString,
                    earlyClose: localSchedule.earlyClose,
                    specialSchedule: localSchedule.specialSchedule,
                    specialReason: localSchedule.specialReason,
                    calendarStale: false,
                    calendarExpiringSoon: expiringSoon,
                    coverageEnd: calendarFile.coverageEnd,
                    venueStatus: "SCHEDULED",
                    phaseProgress: progress,
                    nextHolidayOrSpecial: nextHolidayOrSpecial,
                    includeOvernight: includeOvernight
                )
            }

            if let nextToday {
                // Before first session of today.
                let nextRegular = daySessions.first(where: { $0.type.isRegularSession && $0.start > evaluatedAt })?.start
                    ?? findFirstFutureSession(
                        afterLocalDate: localDateString,
                        afterTime: evaluatedAt,
                        coverageEnd: calendarFile.coverageEnd,
                        calendarFile: calendarFile,
                        overridesByDate: overridesByDate,
                        gregorian: gregorian,
                        regularOnly: true,
                        includeOvernight: includeOvernight
                    )?.start

                return MarketEvaluation(
                    marketId: calendarFile.marketId,
                    displayNameZh: calendarFile.displayNameZh,
                    shortCode: calendarFile.shortCode,
                    timezoneIdentifier: calendarFile.timezone,
                    evaluatedAt: evaluatedAt,
                    status: .closed,
                    currentSession: nil,
                    nextSession: nextToday,
                    nextRegularOpen: nextRegular,
                    currentPhaseEnd: nil,
                    finalRegularClose: finalRegularClose,
                    daySessions: daySessions,
                    tradeDate: localDateString,
                    earlyClose: localSchedule.earlyClose,
                    specialSchedule: localSchedule.specialSchedule,
                    specialReason: localSchedule.specialReason,
                    calendarStale: false,
                    calendarExpiringSoon: expiringSoon,
                    coverageEnd: calendarFile.coverageEnd,
                    venueStatus: "SCHEDULED",
                    phaseProgress: nil,
                    nextHolidayOrSpecial: nextHolidayOrSpecial,
                    includeOvernight: includeOvernight
                )
            }

            // After the last session of today -> look forward to future trading days.
            let futureSession = findFirstFutureSession(
                afterLocalDate: localDateString,
                afterTime: evaluatedAt,
                coverageEnd: calendarFile.coverageEnd,
                calendarFile: calendarFile,
                overridesByDate: overridesByDate,
                gregorian: gregorian,
                regularOnly: false,
                includeOvernight: includeOvernight
            )
            let futureRegular = findFirstFutureSession(
                afterLocalDate: localDateString,
                afterTime: evaluatedAt,
                coverageEnd: calendarFile.coverageEnd,
                calendarFile: calendarFile,
                overridesByDate: overridesByDate,
                gregorian: gregorian,
                regularOnly: true,
                includeOvernight: includeOvernight
            )?.start

            // Detect Nasdaq 23/5 mandatory 1-hour daily trading pause (20:00-21:00 ET) between
            // today's after-hours close and the next trade date's 21:00 ET overnight open.
            let isDailyOvernightPause: Bool
            let pauseProgress: Double?
            let pauseEnd: Date?
            if calendarFile.marketId == .xnas,
               let prevEnd = daySessions.last?.end,
               let nextSess = futureSession,
               nextSess.type == .overnight {
                let gap = nextSess.start.timeIntervalSince(prevEnd)
                if gap > 0 && gap <= 2 * 3600 {
                    isDailyOvernightPause = true
                    pauseEnd = nextSess.start
                    pauseProgress = min(max(evaluatedAt.timeIntervalSince(prevEnd) / gap, 0.0), 1.0)
                } else {
                    isDailyOvernightPause = false
                    pauseEnd = nil
                    pauseProgress = nil
                }
            } else {
                isDailyOvernightPause = false
                pauseEnd = nil
                pauseProgress = nil
            }

            return MarketEvaluation(
                marketId: calendarFile.marketId,
                displayNameZh: calendarFile.displayNameZh,
                shortCode: calendarFile.shortCode,
                timezoneIdentifier: calendarFile.timezone,
                evaluatedAt: evaluatedAt,
                status: .closed,
                currentSession: nil,
                nextSession: futureSession,
                nextRegularOpen: futureRegular,
                currentPhaseEnd: pauseEnd,
                finalRegularClose: finalRegularClose,
                daySessions: daySessions,
                tradeDate: localDateString,
                earlyClose: localSchedule.earlyClose,
                specialSchedule: localSchedule.specialSchedule,
                specialReason: isDailyOvernightPause ? (localSchedule.specialReason ?? "美股 20:00–21:00 ET 例行暂停") : localSchedule.specialReason,
                calendarStale: false,
                calendarExpiringSoon: expiringSoon,
                coverageEnd: calendarFile.coverageEnd,
                venueStatus: "SCHEDULED",
                phaseProgress: pauseProgress,
                nextHolidayOrSpecial: nextHolidayOrSpecial,
                includeOvernight: includeOvernight
            )
        }

        // Closed day (weekend, holiday, or adjusted closed weekend).
        let closedStatus: MarketStatus
        switch localSchedule.closedKind {
        case .closedHoliday:
            closedStatus = .closedHoliday
        case .adjustedWeekendClosed:
            closedStatus = .closedWeekend
        case .closedOther:
            closedStatus = .closedOther
        default:
            closedStatus = .closedWeekend
        }

        let futureSession = findFirstFutureSession(
            afterLocalDate: localDateString,
            afterTime: evaluatedAt,
            coverageEnd: calendarFile.coverageEnd,
            calendarFile: calendarFile,
            overridesByDate: overridesByDate,
            gregorian: gregorian,
            regularOnly: false,
            includeOvernight: includeOvernight
        )
        let futureRegular = findFirstFutureSession(
            afterLocalDate: localDateString,
            afterTime: evaluatedAt,
            coverageEnd: calendarFile.coverageEnd,
            calendarFile: calendarFile,
            overridesByDate: overridesByDate,
            gregorian: gregorian,
            regularOnly: true,
            includeOvernight: includeOvernight
        )?.start

        return MarketEvaluation(
            marketId: calendarFile.marketId,
            displayNameZh: calendarFile.displayNameZh,
            shortCode: calendarFile.shortCode,
            timezoneIdentifier: calendarFile.timezone,
            evaluatedAt: evaluatedAt,
            status: closedStatus,
            currentSession: nil,
            nextSession: futureSession,
            nextRegularOpen: futureRegular,
            currentPhaseEnd: nil,
            finalRegularClose: nil,
            daySessions: [],
            tradeDate: localDateString,
            earlyClose: false,
            specialSchedule: localSchedule.specialSchedule,
            specialReason: localSchedule.specialReason,
            calendarStale: false,
            calendarExpiringSoon: expiringSoon,
            coverageEnd: calendarFile.coverageEnd,
            venueStatus: "SCHEDULED",
            phaseProgress: nil,
            nextHolidayOrSpecial: nextHolidayOrSpecial,
            includeOvernight: includeOvernight
        )
    }

    /// Sorts market evaluations for Watch relay timeline display:
    /// pinned market first, then actively trading markets by soonest phase end,
    /// then resting/closed markets by next regular open, then stale markets last.
    public func relaySorted(_ evaluations: [MarketEvaluation], pinnedMarket: MarketID? = nil) -> [MarketEvaluation] {
        evaluations.sorted { lhs, rhs in
            if let pinnedMarket {
                if lhs.marketId == pinnedMarket && rhs.marketId != pinnedMarket { return true }
                if rhs.marketId == pinnedMarket && lhs.marketId != pinnedMarket { return false }
            }

            let lhsRank = sortRank(lhs)
            let rhsRank = sortRank(rhs)
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }

            if lhs.status.isTradingActive && rhs.status.isTradingActive {
                let lEnd = lhs.currentPhaseEnd ?? .distantFuture
                let rEnd = rhs.currentPhaseEnd ?? .distantFuture
                if lEnd != rEnd { return lEnd < rEnd }
            }

            let lNext = lhs.nextRegularOpen ?? lhs.nextSession?.start ?? .distantFuture
            let rNext = rhs.nextRegularOpen ?? rhs.nextSession?.start ?? .distantFuture
            if lNext != rNext { return lNext < rNext }

            return lhs.marketId.defaultOrder < rhs.marketId.defaultOrder
        }
    }

    /// Generates upcoming phase transition `Date`s for WidgetKit timeline entries without exceeding calendar coverage.
    public func timelineBoundaryDates(
        for marketId: MarketID,
        from startDate: Date? = nil,
        limit: Int = 24,
        includeOvernight: Bool = false
    ) -> [Date] {
        guard let calendarFile = repository?.loadedCalendar(for: marketId) else { return [] }
        return Self.timelineBoundaryDates(
            for: calendarFile,
            from: startDate ?? clock.now,
            limit: limit,
            includeOvernight: includeOvernight
        )
    }

    public static func timelineBoundaryDates(
        for calendarFile: MarketCalendarFile,
        from startDate: Date,
        limit: Int = 24,
        includeOvernight: Bool = false
    ) -> [Date] {
        guard limit > 0 else { return [] }
        var boundaries: [Date] = [startDate]
        var cursor = startDate

        for _ in 0..<limit {
            let eval = evaluate(calendar: calendarFile, at: cursor, includeOvernight: includeOvernight)
            if eval.calendarStale {
                break
            }
            var candidates: [Date] = []
            if let end = eval.currentPhaseEnd, end > cursor {
                candidates.append(end)
            }
            if let nextStart = eval.nextSession?.start, nextStart > cursor {
                candidates.append(nextStart)
            }
            if let nextOpen = eval.nextRegularOpen, nextOpen > cursor {
                candidates.append(nextOpen)
            }
            guard let earliest = candidates.min() else { break }
            boundaries.append(earliest)
            cursor = earliest.addingTimeInterval(0.001)
        }
        return boundaries
    }

    /// Collects resolved sessions within the upcoming `days` window (capped at `coverageEnd`), useful for reminders.
    public func upcomingSessions(
        for marketId: MarketID,
        from startDate: Date? = nil,
        days: Int = 7,
        includeOvernight: Bool = false
    ) -> [ResolvedSession] {
        guard let calendarFile = repository?.loadedCalendar(for: marketId) else { return [] }
        return Self.upcomingSessions(
            for: calendarFile,
            from: startDate ?? clock.now,
            days: days,
            includeOvernight: includeOvernight
        )
    }

    public static func upcomingSessions(
        for calendarFile: MarketCalendarFile,
        from startDate: Date,
        days: Int = 7,
        includeOvernight: Bool = false
    ) -> [ResolvedSession] {
        guard days > 0,
              let timeZone = TimeZone(identifier: calendarFile.timezone),
              let coverageEndParts = CalendarValidator.parseLocalDate(calendarFile.coverageEnd) else {
            return []
        }

        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = timeZone
        gregorian.locale = Locale(identifier: "en_US_POSIX")

        let comps = gregorian.dateComponents([.year, .month, .day], from: startDate)
        guard let y = comps.year, let m = comps.month, let d = comps.day,
              let baseStart = makeZonedDate(year: y, month: m, day: d, hour: 0, minute: 0, in: gregorian) else {
            return []
        }

        let overridesByDate = Dictionary(uniqueKeysWithValues: calendarFile.dailyOverrides.map { ($0.date, $0) })
        let coverageEndString = formatDate(
            year: coverageEndParts.year,
            month: coverageEndParts.month,
            day: coverageEndParts.day
        )

        var collected: [ResolvedSession] = []
        for offset in 0...days {
            guard let stepped = stepLocalDate(from: baseStart, byDays: offset, in: gregorian) else { continue }
            if stepped.string > coverageEndString { break }
            let daySchedule = resolveDay(
                year: stepped.year,
                month: stepped.month,
                day: stepped.day,
                dateString: stepped.string,
                calendarFile: calendarFile,
                overridesByDate: overridesByDate,
                gregorian: gregorian,
                includeOvernight: includeOvernight
            )
            for session in daySchedule.sessions where session.end > startDate {
                collected.append(session)
            }
        }
        return collected
    }

    // MARK: - Private Helpers

    private struct ResolvedDaySchedule {
        let dateString: String
        let sessions: [ResolvedSession]
        let closedKind: OverrideKind?
        let earlyClose: Bool
        let specialSchedule: Bool
        let specialReason: String?
    }

    private func sortRank(_ eval: MarketEvaluation) -> Int {
        if eval.calendarStale || eval.status == .unknown { return 4 }
        if eval.status.isRegularSession { return 0 }
        if eval.status.isTradingActive { return 1 }
        if eval.status == .lunchBreak { return 2 }
        return 3
    }

    private static func staleEvaluation(
        calendarFile: MarketCalendarFile,
        evaluatedAt: Date,
        tradeDate: String = "",
        reason: String,
        includeOvernight: Bool = false
    ) -> MarketEvaluation {
        MarketEvaluation(
            marketId: calendarFile.marketId,
            displayNameZh: calendarFile.displayNameZh,
            shortCode: calendarFile.shortCode,
            timezoneIdentifier: calendarFile.timezone,
            evaluatedAt: evaluatedAt,
            status: .unknown,
            currentSession: nil,
            nextSession: nil,
            nextRegularOpen: nil,
            currentPhaseEnd: nil,
            finalRegularClose: nil,
            daySessions: [],
            tradeDate: tradeDate,
            earlyClose: false,
            specialSchedule: false,
            specialReason: reason,
            calendarStale: true,
            calendarExpiringSoon: true,
            coverageEnd: calendarFile.coverageEnd,
            venueStatus: "CALENDAR_STALE",
            phaseProgress: nil,
            nextHolidayOrSpecial: nil,
            includeOvernight: includeOvernight
        )
    }

    private static func resolveDay(
        year: Int,
        month: Int,
        day: Int,
        dateString: String,
        calendarFile: MarketCalendarFile,
        overridesByDate: [String: DailyOverride],
        gregorian: Calendar,
        includeOvernight: Bool = false
    ) -> ResolvedDaySchedule {
        guard let noon = makeZonedDate(year: year, month: month, day: day, hour: 12, minute: 0, in: gregorian) else {
            return ResolvedDaySchedule(
                dateString: dateString,
                sessions: [],
                closedKind: nil,
                earlyClose: false,
                specialSchedule: false,
                specialReason: nil
            )
        }

        let gregorianWeekday = gregorian.component(.weekday, from: noon)
        // Convert Gregorian weekday (1=Sun .. 7=Sat) to ISO weekday (1=Mon .. 7=Sun).
        let isoWeekday = gregorianWeekday == 1 ? 7 : (gregorianWeekday - 1)
        let isTradingWeekday = calendarFile.defaultWeekdays.contains(isoWeekday)

        let templates: [SessionTemplate]
        let closedKind: OverrideKind?
        let earlyClose: Bool
        let specialSchedule: Bool
        let specialReason: String?

        if let override = overridesByDate[dateString] {
            if override.kind.isClosedDay {
                templates = []
                closedKind = override.kind
                earlyClose = false
                specialSchedule = true
                specialReason = override.reasonZh
            } else {
                templates = override.sessions
                closedKind = nil
                earlyClose = (override.kind == .earlyClose)
                specialSchedule = true
                specialReason = override.reasonZh
            }
        } else if isTradingWeekday {
            templates = calendarFile.defaultSessions
            closedKind = nil
            earlyClose = false
            specialSchedule = false
            specialReason = nil
        } else {
            templates = []
            closedKind = nil
            earlyClose = false
            specialSchedule = false
            specialReason = nil
        }

        var resolvedSessions: [ResolvedSession] = templates.compactMap { template in
            guard let startParsed = CalendarValidator.parseLocalTime(template.startLocal),
                  let endParsed = CalendarValidator.parseLocalTime(template.endLocal),
                  let startDate = makeZonedDate(
                    year: year,
                    month: month,
                    day: day,
                    hour: startParsed.hour,
                    minute: startParsed.minute,
                    in: gregorian
                  ) else {
                return nil
            }

            let startMinutes = startParsed.hour * 60 + startParsed.minute
            let endMinutes = endParsed.hour * 60 + endParsed.minute
            let crossesMidnight = (template.crossesMidnight == true) || (endMinutes <= startMinutes)

            let endDate: Date?
            if endParsed.hour == 24 && endParsed.minute == 0 {
                if let nextDay = stepLocalDate(from: noon, byDays: 1, in: gregorian) {
                    endDate = makeZonedDate(
                        year: nextDay.year,
                        month: nextDay.month,
                        day: nextDay.day,
                        hour: 0,
                        minute: 0,
                        in: gregorian
                    )
                } else {
                    endDate = nil
                }
            } else if crossesMidnight {
                if let nextDay = stepLocalDate(from: noon, byDays: 1, in: gregorian) {
                    endDate = makeZonedDate(
                        year: nextDay.year,
                        month: nextDay.month,
                        day: nextDay.day,
                        hour: endParsed.hour,
                        minute: endParsed.minute,
                        in: gregorian
                    )
                } else {
                    endDate = nil
                }
            } else {
                endDate = makeZonedDate(
                    year: year,
                    month: month,
                    day: day,
                    hour: endParsed.hour,
                    minute: endParsed.minute,
                    in: gregorian
                )
            }

            guard let validEnd = endDate, validEnd > startDate else { return nil }

            let randomWindow: RandomCloseWindow?
            if let earliestStr = template.randomCloseEarliestLocal,
               let latestStr = template.randomCloseLatestLocal,
               let eParsed = CalendarValidator.parseLocalTime(earliestStr),
               let lParsed = CalendarValidator.parseLocalTime(latestStr),
               let eDate = makeZonedDate(
                year: year,
                month: month,
                day: day,
                hour: eParsed.hour,
                minute: eParsed.minute,
                in: gregorian
               ),
               let lDate = makeZonedDate(
                year: year,
                month: month,
                day: day,
                hour: lParsed.hour,
                minute: lParsed.minute,
                in: gregorian
               ) {
                randomWindow = RandomCloseWindow(earliestEnd: eDate, latestEnd: lDate)
            } else {
                randomWindow = nil
            }

            return ResolvedSession(
                id: "\(calendarFile.marketId.rawValue):\(dateString):\(template.type.rawValue):\(template.startLocal)",
                type: template.type,
                tradeDate: dateString,
                start: startDate,
                end: validEnd,
                randomCloseWindow: randomWindow
            )
        }

        // Nasdaq 23/5 schedule (ETA2026-77, effective Dec 6, 2026):
        // Overnight runs 21:00 ET (D-1) -> 04:00 ET (D), following the mandatory 20:00-21:00 ET daily pause.
        if includeOvernight,
           calendarFile.marketId == .xnas,
           let preMarket = resolvedSessions.first(where: { $0.type == .preMarket }),
           let prevDay = stepLocalDate(from: noon, byDays: -1, in: gregorian),
           let overnightStart = makeZonedDate(
            year: prevDay.year,
            month: prevDay.month,
            day: prevDay.day,
            hour: 21,
            minute: 0,
            in: gregorian
           ),
           preMarket.start > overnightStart {
            let overnightSession = ResolvedSession(
                id: "\(calendarFile.marketId.rawValue):\(dateString):\(SessionType.overnight.rawValue):21:00",
                type: .overnight,
                tradeDate: dateString,
                start: overnightStart,
                end: preMarket.start,
                randomCloseWindow: nil
            )
            resolvedSessions.insert(overnightSession, at: 0)
        }

        return ResolvedDaySchedule(
            dateString: dateString,
            sessions: resolvedSessions,
            closedKind: closedKind,
            earlyClose: earlyClose,
            specialSchedule: specialSchedule,
            specialReason: specialReason
        )
    }

    private static func findFirstFutureSession(
        afterLocalDate localDateString: String,
        afterTime evaluatedAt: Date,
        coverageEnd: String,
        calendarFile: MarketCalendarFile,
        overridesByDate: [String: DailyOverride],
        gregorian: Calendar,
        regularOnly: Bool,
        includeOvernight: Bool = false
    ) -> ResolvedSession? {
        guard let parts = CalendarValidator.parseLocalDate(localDateString),
              let noon = makeZonedDate(year: parts.year, month: parts.month, day: parts.day, hour: 12, minute: 0, in: gregorian) else {
            return nil
        }

        // Scan day-by-day strictly up to coverageEnd (capped at 1000 days safety bound).
        for offset in 1...1000 {
            guard let stepped = stepLocalDate(from: noon, byDays: offset, in: gregorian) else { break }
            if stepped.string > coverageEnd {
                break
            }
            let schedule = resolveDay(
                year: stepped.year,
                month: stepped.month,
                day: stepped.day,
                dateString: stepped.string,
                calendarFile: calendarFile,
                overridesByDate: overridesByDate,
                gregorian: gregorian,
                includeOvernight: includeOvernight
            )
            if let found = schedule.sessions.first(where: { session in
                session.start > evaluatedAt && (!regularOnly || session.type.isRegularSession)
            }) {
                return found
            }
        }
        return nil
    }

    private static func stepLocalDate(
        from referenceDate: Date,
        byDays offset: Int,
        in gregorian: Calendar
    ) -> (year: Int, month: Int, day: Int, string: String)? {
        // Anchor at local noon before adding days to eliminate midnight DST edge cases.
        let baseComps = gregorian.dateComponents([.year, .month, .day], from: referenceDate)
        guard let y = baseComps.year, let m = baseComps.month, let d = baseComps.day,
              let noon = makeZonedDate(year: y, month: m, day: d, hour: 12, minute: 0, in: gregorian),
              let shifted = gregorian.date(byAdding: .day, value: offset, to: noon) else {
            return nil
        }
        let c = gregorian.dateComponents([.year, .month, .day], from: shifted)
        guard let sy = c.year, let sm = c.month, let sd = c.day else { return nil }
        return (sy, sm, sd, formatDate(year: sy, month: sm, day: sd))
    }

    private static func makeZonedDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int,
        in gregorian: Calendar
    ) -> Date? {
        var comps = DateComponents()
        comps.calendar = gregorian
        comps.timeZone = gregorian.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        return gregorian.date(from: comps)
    }

    private static func formatDate(year: Int, month: Int, day: Int) -> String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }
}
