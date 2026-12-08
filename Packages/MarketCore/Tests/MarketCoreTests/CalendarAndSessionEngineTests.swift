import Foundation
import XCTest
import MarketCore

final class CalendarAndSessionEngineTests: XCTestCase {
    private var tempDir: URL!
    private var repository: CalendarRepository!
    private var engine: SessionEngine!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MarketCoreCalendarTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        repository = CalendarRepository(cacheDirectory: tempDir)
        engine = SessionEngine(repository: repository)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
        try super.tearDownWithError()
    }

    private func isoDate(_ raw: String) throws -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return try XCTUnwrap(formatter.date(from: raw), "Invalid ISO8601 date: \(raw)")
    }

    private func beijingClockString(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    // MARK: - Bundled Calendars Integrity

    func testAllFiveBundledCalendarsLoadAndPassSHA256Validation() throws {
        for market in MarketID.allCases {
            let cal = try repository.calendar(for: market)
            XCTAssertEqual(cal.marketId, market)
            XCTAssertEqual(cal.schemaVersion, 1)
            XCTAssertEqual(cal.coverageStart, "2026-01-01")
            XCTAssertEqual(cal.coverageEnd, "2027-12-31")
            XCTAssertEqual(repository.source(for: market), .bundled)
        }
    }

    // MARK: - T01 & T02: US DST & Winter Time vs Beijing Time

    func testT01_USMarketDSTSummerVsWinterRegularOpenInBeijingTime() throws {
        // Summer EDT (July 2026): 09:30 EDT = 13:30 UTC = 21:30 Beijing
        let summerOpen = try isoDate("2026-07-06T13:30:00Z")
        let summerEval = try engine.evaluate(marketId: .xnas, at: summerOpen)
        XCTAssertEqual(summerEval.status, .regular)
        XCTAssertEqual(summerEval.tradeDate, "2026-07-06")
        XCTAssertEqual(beijingClockString(from: try XCTUnwrap(summerEval.currentSession?.start)), "2026-07-06 21:30")
        XCTAssertEqual(beijingClockString(from: try XCTUnwrap(summerEval.finalRegularClose)), "2026-07-07 04:00")

        // Winter EST (Dec 2026): 09:30 EST = 14:30 UTC = 22:30 Beijing
        let winterOpen = try isoDate("2026-12-07T14:30:00Z")
        let winterEval = try engine.evaluate(marketId: .xnas, at: winterOpen)
        XCTAssertEqual(winterEval.status, .regular)
        XCTAssertEqual(winterEval.tradeDate, "2026-12-07")
        XCTAssertEqual(beijingClockString(from: try XCTUnwrap(winterEval.currentSession?.start)), "2026-12-07 22:30")
        XCTAssertEqual(beijingClockString(from: try XCTUnwrap(winterEval.finalRegularClose)), "2026-12-08 05:00")
    }

    func testT02_Dec07_2026_USRegularHoursAndPreMarketCountdown() throws {
        // 2026-12-07 21:05 Beijing = 08:05 EST (Pre-market)
        let preMarketBeijing = try isoDate("2026-12-07T21:05:00+08:00")
        let eval = try engine.evaluate(marketId: .xnas, at: preMarketBeijing)
        XCTAssertEqual(eval.status, .preMarket)
        XCTAssertEqual(eval.tradeDate, "2026-12-07")
        XCTAssertEqual(beijingClockString(from: try XCTUnwrap(eval.nextRegularOpen)), "2026-12-07 22:30")
        XCTAssertEqual(beijingClockString(from: try XCTUnwrap(eval.finalRegularClose)), "2026-12-08 05:00")
    }

    // MARK: - T03: Beijing Saturday Early Morning Is Still Friday US Trading

    func testT03_BeijingSaturdayMorningUSFridayRegularAndAfterHours() throws {
        // Beijing Saturday 2026-12-12 03:00 CST = New York Friday 2026-12-11 14:00 EST
        let beijingSat0300 = try isoDate("2026-12-12T03:00:00+08:00")
        let regularEval = try engine.evaluate(marketId: .xnas, at: beijingSat0300)
        XCTAssertEqual(regularEval.status, .regular)
        XCTAssertTrue(regularEval.status.isTradingActive)
        XCTAssertEqual(regularEval.tradeDate, "2026-12-11")

        // Beijing Saturday 2026-12-12 06:30 CST = New York Friday 2026-12-11 17:30 EST (After-Hours)
        let beijingSat0630 = try isoDate("2026-12-12T06:30:00+08:00")
        let afterHoursEval = try engine.evaluate(marketId: .xnas, at: beijingSat0630)
        XCTAssertEqual(afterHoursEval.status, .afterHours)
        XCTAssertEqual(afterHoursEval.tradeDate, "2026-12-11")
    }

    // MARK: - T04: Weekend & Holiday Skip

    func testT04_USHolidayAndWeekendSkipToNextOfficialTradingDay() throws {
        // Friday 2026-07-03 is Independence Day Observed (closed holiday) followed by Sat/Sun.
        // Next trading day must be Monday 2026-07-06 (04:00 EDT pre-market, 09:30 EDT regular).
        let july3NoonET = try isoDate("2026-07-03T12:00:00-04:00")
        let eval = try engine.evaluate(marketId: .xnas, at: july3NoonET)
        XCTAssertEqual(eval.status, .closedHoliday)
        XCTAssertTrue(eval.specialSchedule)
        XCTAssertEqual(eval.nextSession?.tradeDate, "2026-07-06")
        XCTAssertEqual(eval.nextSession?.type, .preMarket)
        XCTAssertEqual(eval.nextRegularOpen, try isoDate("2026-07-06T09:30:00-04:00"))
    }

    // MARK: - T05: NYSE Early Close

    func testT05_USEarlyCloseNov27_2026_EndsAt1300ETRegularAnd1700ETAfterHours() throws {
        let regularMidday = try isoDate("2026-11-27T12:30:00-05:00")
        let evalRegular = try engine.evaluate(marketId: .xnas, at: regularMidday)
        XCTAssertEqual(evalRegular.status, .regular)
        XCTAssertTrue(evalRegular.earlyClose)
        XCTAssertTrue(evalRegular.specialSchedule)
        XCTAssertEqual(evalRegular.finalRegularClose, try isoDate("2026-11-27T13:00:00-05:00"))
        XCTAssertEqual(evalRegular.currentPhaseEnd, try isoDate("2026-11-27T13:00:00-05:00"))

        // 13:15 ET must already be AFTER_HOURS (not REGULAR), ending at 17:00 ET
        let afterHours = try isoDate("2026-11-27T13:15:00-05:00")
        let evalAH = try engine.evaluate(marketId: .xnas, at: afterHours)
        XCTAssertEqual(evalAH.status, .afterHours)
        XCTAssertEqual(evalAH.currentPhaseEnd, try isoDate("2026-11-27T17:00:00-05:00"))

        // 17:30 ET must be CLOSED (not 20:00 ET regular day)
        let evening = try isoDate("2026-11-27T17:30:00-05:00")
        let evalClosed = try engine.evaluate(marketId: .xnas, at: evening)
        XCTAssertEqual(evalClosed.status, .closed)
        XCTAssertEqual(evalClosed.nextRegularOpen, try isoDate("2026-11-30T09:30:00-05:00"))
    }

    // MARK: - T06: Lunch Breaks (A-Share / JPX) vs Continuous Session (KRX)

    func testT06_LunchBreakInASharesAndJPXVsContinuousKRX() throws {
        // 2026-12-07 Monday 12:00 CST = 13:00 JST = 13:00 KST (WAIT: 12:00 CST is 13:00 JST/KST!)
        // Test A-share lunch at 12:00 CST (11:30-13:00 CST)
        let aShareLunch = try isoDate("2026-12-07T12:00:00+08:00")
        let xshgEval = try engine.evaluate(marketId: .xshg, at: aShareLunch)
        XCTAssertEqual(xshgEval.status, .lunchBreak)
        XCTAssertFalse(xshgEval.status.isTradingActive)
        XCTAssertEqual(xshgEval.currentPhaseEnd, try isoDate("2026-12-07T13:00:00+08:00"))
        XCTAssertEqual(xshgEval.nextRegularOpen, try isoDate("2026-12-07T13:00:00+08:00"))

        // Test JPX lunch at 12:00 JST vs KRX regular at 12:00 KST (same UTC instant!)
        let tokyoSeoulNoon = try isoDate("2026-12-07T12:00:00+09:00")
        let xtksEval = try engine.evaluate(marketId: .xtks, at: tokyoSeoulNoon)
        XCTAssertEqual(xtksEval.status, .lunchBreak)
        XCTAssertEqual(xtksEval.nextRegularOpen, try isoDate("2026-12-07T12:30:00+09:00"))

        let xkrxEval = try engine.evaluate(marketId: .xkrx, at: tokyoSeoulNoon)
        XCTAssertEqual(xkrxEval.status, .regular)
        XCTAssertTrue(xkrxEval.status.isTradingActive)
        XCTAssertEqual(xkrxEval.finalRegularClose, try isoDate("2026-12-07T15:30:00+09:00"))
    }

    // MARK: - T07: HKEX CAS Random Window & Half-Day Trading

    func testT07_HKEXClosingAuctionRandomWindowAndHalfDay() throws {
        // Normal day CAS: 2026-12-07 16:05 HKT
        let normalCAS = try isoDate("2026-12-07T16:05:00+08:00")
        let normalEval = try engine.evaluate(marketId: .xhkg, at: normalCAS)
        XCTAssertEqual(normalEval.status, .closingAuction)
        let casWindow = try XCTUnwrap(normalEval.currentSession?.randomCloseWindow)
        XCTAssertEqual(casWindow.earliestEnd, try isoDate("2026-12-07T16:08:00+08:00"))
        XCTAssertEqual(casWindow.latestEnd, try isoDate("2026-12-07T16:10:00+08:00"))

        // Half-day (Christmas Eve 2026-12-24): Regular AM 09:30-12:00, CAS 12:00-12:10 (12:08-12:10)
        let halfDayCAS = try isoDate("2026-12-24T12:05:00+08:00")
        let halfEval = try engine.evaluate(marketId: .xhkg, at: halfDayCAS)
        XCTAssertEqual(halfEval.status, .closingAuction)
        XCTAssertTrue(halfEval.earlyClose)
        XCTAssertEqual(halfEval.finalRegularClose, try isoDate("2026-12-24T12:00:00+08:00"))
        let halfWindow = try XCTUnwrap(halfEval.currentSession?.randomCloseWindow)
        XCTAssertEqual(halfWindow.earliestEnd, try isoDate("2026-12-24T12:08:00+08:00"))
        XCTAssertEqual(halfWindow.latestEnd, try isoDate("2026-12-24T12:10:00+08:00"))

        // 13:30 HKT on 2026-12-24 must be closed (no afternoon session)
        let halfDayAfternoon = try isoDate("2026-12-24T13:30:00+08:00")
        let afterHalf = try engine.evaluate(marketId: .xhkg, at: halfDayAfternoon)
        XCTAssertEqual(afterHalf.status, .closed)
    }

    // MARK: - T08: China Adjusted Weekend Closed & Korea CSAT Delayed Open

    func testT08_AdjustedWeekendClosedAndKoreaCSATDelayedOpen() throws {
        // A-shares 2026-10-10 is an official Chinese working Saturday, exchange MUST stay closed.
        let oct10Morning = try isoDate("2026-10-10T10:00:00+08:00")
        let xshgEval = try engine.evaluate(marketId: .xshg, at: oct10Morning)
        XCTAssertEqual(xshgEval.status, .closedWeekend)
        XCTAssertFalse(xshgEval.status.isTradingActive)
        XCTAssertTrue(xshgEval.specialSchedule)
        XCTAssertEqual(xshgEval.nextRegularOpen, try isoDate("2026-10-12T09:30:00+08:00"))

        // Korea CSAT 2026-11-19: delayed open 10:00-16:30 KST
        let csat0930 = try isoDate("2026-11-19T09:30:00+09:00")
        let ksxBefore = try engine.evaluate(marketId: .xkrx, at: csat0930)
        XCTAssertEqual(ksxBefore.status, .closed)
        XCTAssertTrue(ksxBefore.specialSchedule)
        XCTAssertEqual(ksxBefore.nextRegularOpen, try isoDate("2026-11-19T10:00:00+09:00"))

        let csat1600 = try isoDate("2026-11-19T16:00:00+09:00")
        let ksxOpen = try engine.evaluate(marketId: .xkrx, at: csat1600)
        XCTAssertEqual(ksxOpen.status, .regular)
        XCTAssertEqual(ksxOpen.finalRegularClose, try isoDate("2026-11-19T16:30:00+09:00"))
    }

    // MARK: - T09 & T10: Timezone Display, Left-Closed Right-Open Boundaries & Timeline

    func testT09_T10_TimezoneResolutionAndSessionBoundaries() throws {
        let nyTZ = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        XCTAssertEqual(TimezoneDisplayMode.beijing.resolveTimeZone(exchangeTimeZone: nyTZ).identifier, "Asia/Shanghai")
        XCTAssertEqual(TimezoneDisplayMode.exchange.resolveTimeZone(exchangeTimeZone: nyTZ).identifier, "America/New_York")

        // Exact boundary 09:30:00 ET must transition cleanly from PRE_MARKET to REGULAR
        let exactOpen = try isoDate("2026-12-07T09:30:00-05:00")
        let openEval = try engine.evaluate(marketId: .xnas, at: exactOpen)
        XCTAssertEqual(openEval.status, .regular)
        XCTAssertEqual(openEval.phaseProgress ?? -1, 0.0, accuracy: 0.0001)

        // A-share 09:27 CST between 09:15-09:25 OPENING_AUCTION and 09:30 REGULAR_AM
        let aShareMatchPause = try isoDate("2026-12-07T09:27:00+08:00")
        let pauseEval = try engine.evaluate(marketId: .xshg, at: aShareMatchPause)
        XCTAssertEqual(pauseEval.status, .preMarket)
        XCTAssertEqual(pauseEval.currentPhaseEnd, try isoDate("2026-12-07T09:30:00+08:00"))

        // Timeline boundary dates are strictly increasing (no backward countdown triggers)
        let boundaries = engine.timelineBoundaryDates(for: .xnas, from: exactOpen, limit: 8)
        XCTAssertGreaterThan(boundaries.count, 3)
        for i in 1..<boundaries.count {
            XCTAssertGreaterThan(boundaries[i], boundaries[i - 1])
        }
    }

    // MARK: - T17: Calendar Expiration & Corrupted Cache Rollback

    func testT17_ExpiredCalendarAndCorruptedCacheRollback() throws {
        // Expiring soon (within 14 days of 2027-12-31)
        let dec20_2027 = try isoDate("2027-12-20T10:00:00-05:00")
        let soonEval = try engine.evaluate(marketId: .xnas, at: dec20_2027)
        XCTAssertFalse(soonEval.calendarStale)
        XCTAssertTrue(soonEval.calendarExpiringSoon)

        // Beyond coverageEnd -> stale & unknown without guessing holidays
        let jan5_2028 = try isoDate("2028-01-05T10:00:00-05:00")
        let staleEval = try engine.evaluate(marketId: .xnas, at: jan5_2028)
        XCTAssertTrue(staleEval.calendarStale)
        XCTAssertEqual(staleEval.status, .unknown)
        XCTAssertNil(staleEval.nextRegularOpen)

        // Corrupted cached file must be rejected by saveValidatedCalendarData AND rolled back on disk reload
        let corruptBytes = Data("{\"marketId\":\"XNAS\",\"sha256\":\"deadbeef\"}".utf8)
        XCTAssertThrowsError(try repository.saveValidatedCalendarData(corruptBytes, for: .xnas))

        // Write tampered file directly to cache directory simulating partial/corrupt disk file
        let cachedPath = tempDir.appendingPathComponent("XNAS.json")
        try Data("{not-valid-json".utf8).write(to: cachedPath)
        let recoveredRepo = CalendarRepository(cacheDirectory: tempDir)
        let recoveredCal = try recoveredRepo.calendar(for: .xnas)
        XCTAssertEqual(recoveredCal.marketId, .xnas)
        XCTAssertEqual(recoveredRepo.source(for: .xnas), .bundled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cachedPath.path))

        // Tampered JSON field with old sha256 must fail SHA-256 verification
        let bundledXNAS = try repository.calendar(for: .xnas)
        let tampered = MarketCalendarFile(
            schemaVersion: bundledXNAS.schemaVersion,
            marketId: bundledXNAS.marketId,
            displayNameZh: "TAMPERED",
            displayNameEn: bundledXNAS.displayNameEn,
            shortCode: bundledXNAS.shortCode,
            timezone: bundledXNAS.timezone,
            currency: bundledXNAS.currency,
            calendarVersion: bundledXNAS.calendarVersion,
            coverageStart: bundledXNAS.coverageStart,
            coverageEnd: bundledXNAS.coverageEnd,
            verifiedUntil: bundledXNAS.verifiedUntil,
            source: bundledXNAS.source,
            notes: bundledXNAS.notes,
            defaultWeekdays: bundledXNAS.defaultWeekdays,
            defaultSessions: bundledXNAS.defaultSessions,
            dailyOverrides: bundledXNAS.dailyOverrides,
            defaultIndices: bundledXNAS.defaultIndices,
            sha256: bundledXNAS.sha256
        )
        let tamperedData = try JSONEncoder().encode(tampered)
        XCTAssertThrowsError(try CalendarValidator.validate(data: tamperedData))
    }

    // MARK: - US Overnight Sessions (Nasdaq 23/5: 21:00-04:00 ET, Pause 20:00-21:00 ET), PhaseGuidance & Config Migration

    func testUSOvernightSundayOpenAndFourPhaseSeamlessTransitions() throws {
        // Sunday 2026-12-06 20:30 EST (Monday 09:30 UTC+8): still weekend closed until 21:00 EST (10:00 UTC+8)
        let sundayBeforeOvernight = try isoDate("2026-12-06T20:30:00-05:00")
        let sunWaitEval = try engine.evaluate(marketId: .xnas, at: sundayBeforeOvernight, includeOvernight: true)
        XCTAssertEqual(sunWaitEval.status, .closedWeekend)
        XCTAssertEqual(sunWaitEval.nextSession?.type, .overnight)
        XCTAssertEqual(sunWaitEval.nextSession?.start, try isoDate("2026-12-06T21:00:00-05:00"))
        XCTAssertEqual(sunWaitEval.phaseGuidance.nextEventLabelZh, "距夜盘")

        // Sunday 2026-12-06 21:00 EST (Monday 10:00 UTC+8) starts Monday 2026-12-07 overnight session
        let sundayOvernightStart = try isoDate("2026-12-06T21:00:00-05:00")
        let sunEval = try engine.evaluate(marketId: .xnas, at: sundayOvernightStart, includeOvernight: true)
        XCTAssertTrue(sunEval.includeOvernight)
        XCTAssertEqual(sunEval.status, .overnight)
        XCTAssertEqual(sunEval.tradeDate, "2026-12-07")
        XCTAssertEqual(sunEval.currentPhaseEnd, try isoDate("2026-12-07T04:00:00-05:00"))
        XCTAssertEqual(sunEval.nextRegularOpen, try isoDate("2026-12-07T09:30:00-05:00"))
        XCTAssertEqual(sunEval.phaseGuidance.phaseBadgeZh, "夜盘")
        XCTAssertEqual(sunEval.phaseGuidance.nextEventLabelZh, "距早盘")
        XCTAssertEqual(sunEval.phaseGuidance.nextEventDate, try isoDate("2026-12-07T04:00:00-05:00"))
        XCTAssertEqual(sunEval.phaseGuidance.secondaryEventLabelZh, "正盘")
        XCTAssertEqual(sunEval.phaseGuidance.secondaryEventDate, try isoDate("2026-12-07T09:30:00-05:00"))

        // Legacy default includeOvernight == false remains closed on Sunday night
        let sunDefaultEval = try engine.evaluate(marketId: .xnas, at: sundayOvernightStart)
        XCTAssertFalse(sunDefaultEval.includeOvernight)
        XCTAssertEqual(sunDefaultEval.status, .closedWeekend)

        // Post-midnight Monday 01:00 EST belongs to Monday's 4-segment daySessions
        let monPostMidnight = try isoDate("2026-12-07T01:00:00-05:00")
        let midnightEval = try engine.evaluate(marketId: .xnas, at: monPostMidnight, includeOvernight: true)
        XCTAssertEqual(midnightEval.status, .overnight)
        XCTAssertEqual(midnightEval.tradeDate, "2026-12-07")
        XCTAssertEqual(midnightEval.daySessions.map(\.type), [.overnight, .preMarket, .regular, .afterHours])

        // Monday 05:00 EST -> Pre-Market
        let monPreMarket = try isoDate("2026-12-07T05:00:00-05:00")
        let preEval = try engine.evaluate(marketId: .xnas, at: monPreMarket, includeOvernight: true)
        XCTAssertEqual(preEval.status, .preMarket)
        XCTAssertEqual(preEval.phaseGuidance.phaseBadgeZh, "早盘")
        XCTAssertEqual(preEval.phaseGuidance.nextEventLabelZh, "距开盘")
        XCTAssertEqual(preEval.phaseGuidance.nextEventDate, try isoDate("2026-12-07T09:30:00-05:00"))
        XCTAssertEqual(preEval.phaseGuidance.secondaryEventLabelZh, "收盘")
        XCTAssertEqual(preEval.phaseGuidance.secondaryEventDate, try isoDate("2026-12-07T16:00:00-05:00"))

        // Monday 09:30 EST -> Regular
        let monRegular = try isoDate("2026-12-07T09:30:00-05:00")
        let regEval = try engine.evaluate(marketId: .xnas, at: monRegular, includeOvernight: true)
        XCTAssertEqual(regEval.status, .regular)
        XCTAssertEqual(regEval.phaseGuidance.phaseBadgeZh, "盘中")
        XCTAssertEqual(regEval.phaseGuidance.nextEventLabelZh, "距收盘")
        XCTAssertEqual(regEval.phaseGuidance.nextEventDate, try isoDate("2026-12-07T16:00:00-05:00"))
        XCTAssertEqual(regEval.phaseGuidance.secondaryEventLabelZh, "盘后")
        XCTAssertEqual(regEval.phaseGuidance.secondaryEventDate, try isoDate("2026-12-07T16:00:00-05:00"))

        // Monday 16:30 EST -> After-Hours pointing next to 20:00 EST pause, secondary to 21:00 EST overnight
        let monAfterHours = try isoDate("2026-12-07T16:30:00-05:00")
        let ahEval = try engine.evaluate(marketId: .xnas, at: monAfterHours, includeOvernight: true)
        XCTAssertEqual(ahEval.status, .afterHours)
        XCTAssertEqual(ahEval.nextSession?.type, .overnight)
        XCTAssertEqual(ahEval.phaseGuidance.phaseBadgeZh, "盘后")
        XCTAssertEqual(ahEval.phaseGuidance.nextEventLabelZh, "距暂停")
        XCTAssertEqual(ahEval.phaseGuidance.nextEventDate, try isoDate("2026-12-07T20:00:00-05:00"))
        XCTAssertEqual(ahEval.phaseGuidance.secondaryEventLabelZh, "夜盘")
        XCTAssertEqual(ahEval.phaseGuidance.secondaryEventDate, try isoDate("2026-12-07T21:00:00-05:00"))

        // Monday 20:30 EST (Tuesday 09:30 UTC+8 winter) -> Mandatory 1-hour daily trading pause (20:00-21:00 EST)
        let monDailyPause = try isoDate("2026-12-07T20:30:00-05:00")
        let pauseEval = try engine.evaluate(marketId: .xnas, at: monDailyPause, includeOvernight: true)
        XCTAssertEqual(pauseEval.status, .closed)
        XCTAssertEqual(pauseEval.nextSession?.type, .overnight)
        XCTAssertEqual(pauseEval.nextSession?.start, try isoDate("2026-12-07T21:00:00-05:00"))
        XCTAssertEqual(pauseEval.currentPhaseEnd, try isoDate("2026-12-07T21:00:00-05:00"))
        XCTAssertEqual(pauseEval.phaseProgress ?? -1, 0.5, accuracy: 0.001)
        XCTAssertEqual(pauseEval.phaseGuidance.phaseBadgeZh, "暂停")
        XCTAssertEqual(pauseEval.phaseGuidance.compactPhaseBadgeZh, "暂停")
        XCTAssertEqual(pauseEval.phaseGuidance.nextEventLabelZh, "距夜盘")
        XCTAssertEqual(pauseEval.phaseGuidance.nextEventDate, try isoDate("2026-12-07T21:00:00-05:00"))

        // Monday 21:00 EST (Tuesday 10:00 UTC+8 winter) -> Tuesday overnight starts
        let monEveningOvernight = try isoDate("2026-12-07T21:00:00-05:00")
        let tueOvernightEval = try engine.evaluate(marketId: .xnas, at: monEveningOvernight, includeOvernight: true)
        XCTAssertEqual(tueOvernightEval.status, .overnight)
        XCTAssertEqual(tueOvernightEval.tradeDate, "2026-12-08")
        XCTAssertEqual(tueOvernightEval.phaseGuidance.phaseBadgeZh, "夜盘")
        XCTAssertEqual(tueOvernightEval.phaseGuidance.nextEventLabelZh, "距早盘")

        // Timeline boundaries with overnight remain strictly monotonic
        let overnightBoundaries = engine.timelineBoundaryDates(for: .xnas, from: sundayOvernightStart, limit: 10, includeOvernight: true)
        XCTAssertGreaterThan(overnightBoundaries.count, 5)
        for i in 1..<overnightBoundaries.count {
            XCTAssertGreaterThan(overnightBoundaries[i], overnightBoundaries[i - 1])
        }
    }

    func testUSWeekendAndHolidaySkipAvoidsSpuriousOvernightSession() throws {
        // Friday 2026-12-11 20:05 EST: closed for weekend, next event jumps to Sunday 2026-12-13 21:00 EST overnight
        let fridayNight = try isoDate("2026-12-11T20:05:00-05:00")
        let friClosed = try engine.evaluate(marketId: .xnas, at: fridayNight, includeOvernight: true)
        XCTAssertEqual(friClosed.status, .closed)
        XCTAssertEqual(friClosed.nextSession?.type, .overnight)
        XCTAssertEqual(friClosed.nextSession?.start, try isoDate("2026-12-13T21:00:00-05:00"))
        XCTAssertEqual(friClosed.nextRegularOpen, try isoDate("2026-12-14T09:30:00-05:00"))
        XCTAssertEqual(friClosed.phaseGuidance.phaseBadgeZh, "已闭市")
        XCTAssertEqual(friClosed.phaseGuidance.nextEventLabelZh, "距夜盘")
        XCTAssertEqual(friClosed.phaseGuidance.nextEventDate, try isoDate("2026-12-13T21:00:00-05:00"))

        // Memorial Day Monday 2026-05-25 is a holiday: Sunday night 21:00 EDT must NOT start a fake overnight session
        let sunBeforeMemorialDay = try isoDate("2026-05-24T21:00:00-04:00")
        let sunHolidayWait = try engine.evaluate(marketId: .xnas, at: sunBeforeMemorialDay, includeOvernight: true)
        XCTAssertEqual(sunHolidayWait.status, .closedWeekend)
        XCTAssertEqual(sunHolidayWait.nextSession?.type, .overnight)
        XCTAssertEqual(sunHolidayWait.nextSession?.tradeDate, "2026-05-26")
        XCTAssertEqual(sunHolidayWait.nextSession?.start, try isoDate("2026-05-25T21:00:00-04:00"))
        XCTAssertEqual(sunHolidayWait.nextRegularOpen, try isoDate("2026-05-26T09:30:00-04:00"))
        XCTAssertEqual(sunHolidayWait.phaseGuidance.phaseBadgeZh, "周末休市")
        XCTAssertEqual(sunHolidayWait.phaseGuidance.nextEventLabelZh, "距夜盘")
        XCTAssertEqual(sunHolidayWait.phaseGuidance.nextEventDate, try isoDate("2026-05-25T21:00:00-04:00"))

        // On Memorial Day Monday 21:00 EDT, Tuesday's overnight session opens normally
        let monHolidayEvening = try isoDate("2026-05-25T21:00:00-04:00")
        let tueOvernight = try engine.evaluate(marketId: .xnas, at: monHolidayEvening, includeOvernight: true)
        XCTAssertEqual(tueOvernight.status, .overnight)
        XCTAssertEqual(tueOvernight.tradeDate, "2026-05-26")
        XCTAssertEqual(tueOvernight.phaseGuidance.phaseBadgeZh, "夜盘")

        // US DST transition day check: Sunday 2026-03-08 21:00 EDT -> Monday 2026-03-09 04:00 EDT
        let dstSpringNight = try isoDate("2026-03-08T21:00:00-04:00")
        let dstEval = try engine.evaluate(marketId: .xnas, at: dstSpringNight, includeOvernight: true)
        XCTAssertEqual(dstEval.status, .overnight)
        XCTAssertEqual(dstEval.tradeDate, "2026-03-09")
        XCTAssertEqual(dstEval.currentPhaseEnd, try isoDate("2026-03-09T04:00:00-04:00"))
    }

    func testNonUSAndStalePhaseGuidanceAndLightweightRepository() throws {
        // Lightweight singleton loads all 5 markets cleanly
        for market in MarketID.allCases {
            let cal = try CalendarRepository.sharedLightweight.calendar(for: market)
            XCTAssertEqual(cal.marketId, market)
        }

        // A-share opening auction & lunch break guidance
        let xshgAuction = try engine.evaluate(marketId: .xshg, at: try isoDate("2026-12-07T09:20:00+08:00"))
        XCTAssertEqual(xshgAuction.phaseGuidance.phaseBadgeZh, "竞价")
        XCTAssertEqual(xshgAuction.phaseGuidance.nextEventLabelZh, "距开盘")

        let xshgLunch = try engine.evaluate(marketId: .xshg, at: try isoDate("2026-12-07T12:00:00+08:00"))
        XCTAssertEqual(xshgLunch.phaseGuidance.phaseBadgeZh, "午休")
        XCTAssertEqual(xshgLunch.phaseGuidance.nextEventLabelZh, "距午盘")

        // HKEX regularPM -> closingAuction -> randomClose guidance
        let xhkgPM = try engine.evaluate(marketId: .xhkg, at: try isoDate("2026-12-07T14:00:00+08:00"))
        XCTAssertEqual(xhkgPM.phaseGuidance.phaseBadgeZh, "午盘")
        XCTAssertEqual(xhkgPM.phaseGuidance.nextEventLabelZh, "距竞价")

        let xhkgCAS = try engine.evaluate(marketId: .xhkg, at: try isoDate("2026-12-07T16:05:00+08:00"))
        XCTAssertEqual(xhkgCAS.phaseGuidance.phaseBadgeZh, "收盘竞价")
        XCTAssertEqual(xhkgCAS.phaseGuidance.nextEventLabelZh, "随机收市")

        // KRX closed weekend guidance -> "距开盘"
        let xkrxWeekend = try engine.evaluate(marketId: .xkrx, at: try isoDate("2026-12-06T12:00:00+09:00"))
        XCTAssertEqual(xkrxWeekend.phaseGuidance.phaseBadgeZh, "周末休市")
        XCTAssertEqual(xkrxWeekend.phaseGuidance.nextEventLabelZh, "距开盘")

        // Stale calendar guidance
        let stale = try engine.evaluate(marketId: .xnas, at: try isoDate("2028-02-01T10:00:00-05:00"))
        XCTAssertEqual(stale.phaseGuidance.phaseBadgeZh, "待更新")
        XCTAssertEqual(stale.phaseGuidance.nextEventLabelZh, "请更新日历")
        XCTAssertNil(stale.phaseGuidance.nextEventDate)
    }

    func testUserConfigV100LegacyJSONMigrationToV110Fields() throws {
        let v100JSON = """
        {
          "schemaVersion": 1,
          "revision": 12,
          "originDevice": "iPhone16",
          "selectedMarkets": ["XNAS", "XSHG"],
          "pinnedMarket": "XNAS",
          "watchlist": ["XNAS:STOCK:AAPL", "XSHG:STOCK:600519"],
          "watchlistGroups": [],
          "indexList": ["XNAS:INDEX:SPX"],
          "displayTimezone": "BEIJING",
          "colorConvention": "CHINA_RED_UP",
          "showPrice": true,
          "showSeconds": false,
          "compactWatchLayout": true,
          "remindersEnabled": false,
          "reminderRules": [],
          "providerMode": "DEMO_PREVIEW",
          "lowDataModeAware": true
        }
        """

        let decoded = try JSONDecoder().decode(UserConfig.self, from: Data(v100JSON.utf8))
        XCTAssertEqual(decoded.revision, 12)
        XCTAssertEqual(decoded.pinnedMarket, .xnas)
        XCTAssertTrue(decoded.usIncludeOvernight)
        XCTAssertEqual(decoded.complicationMarket, .xnas)
        XCTAssertEqual(decoded.complicationStockCount, 2)
        XCTAssertEqual(
            decoded.complicationStocks,
            [
                InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "AAPL"),
                InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "NVDA")
            ]
        )
        XCTAssertEqual(decoded.complicationChangeFormat, .percent)
        XCTAssertTrue(decoded.complicationShowExchangeTime)

        var dirty = decoded
        dirty.complicationStockCount = 9
        dirty.complicationStocks = [
            InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "AAPL"),
            InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "AAPL"),
            InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "MSFT")
        ]
        let migrated = ConfigMerger.migrateIfNeeded(dirty)
        XCTAssertEqual(migrated.complicationStockCount, 2)
        XCTAssertEqual(migrated.complicationStocks.count, 2)

        dirty.complicationStockCount = -3
        XCTAssertEqual(ConfigMerger.migrateIfNeeded(dirty).complicationStockCount, 0)

        let unknownFormat = try JSONDecoder().decode(ChangeDisplayFormat.self, from: Data("\"UNKNOWN_FORMAT\"".utf8))
        XCTAssertEqual(unknownFormat, .percent)
    }
}
