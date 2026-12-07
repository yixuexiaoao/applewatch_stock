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
}
