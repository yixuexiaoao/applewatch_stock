import Foundation
import MarketCore
import MarketUI
import SwiftUI
import XCTest

final class MarketUITests: XCTestCase {
    private func isoDate(_ raw: String) throws -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return try XCTUnwrap(formatter.date(from: raw), "Invalid ISO8601 date: \(raw)")
    }

    // MARK: - MarketTheme Tests

    func testTrendColorAndSymbolRespectConventionAndHandleNonFiniteValues() {
        XCTAssertEqual(MarketTheme.trendColor(for: 1.25, convention: .chinaRedUp), .red)
        XCTAssertEqual(MarketTheme.trendColor(for: -0.5, convention: .chinaRedUp), .green)
        XCTAssertEqual(MarketTheme.trendColor(for: 1.25, convention: .internationalGreenUp), .green)
        XCTAssertEqual(MarketTheme.trendColor(for: -0.5, convention: .internationalGreenUp), .red)

        XCTAssertEqual(MarketTheme.trendColor(for: nil, convention: .chinaRedUp), .secondary)
        XCTAssertEqual(MarketTheme.trendColor(for: 0.0, convention: .chinaRedUp), .secondary)
        XCTAssertEqual(MarketTheme.trendColor(for: -0.0, convention: .internationalGreenUp), .secondary)
        XCTAssertEqual(MarketTheme.trendColor(for: .nan, convention: .chinaRedUp), .secondary)
        XCTAssertEqual(MarketTheme.trendColor(for: .infinity, convention: .chinaRedUp), .secondary)
        XCTAssertEqual(MarketTheme.trendColor(for: -.infinity, convention: .internationalGreenUp), .secondary)

        XCTAssertEqual(MarketTheme.trendSymbol(for: 0.01), "▲")
        XCTAssertEqual(MarketTheme.trendSymbol(for: -0.01), "▼")
        XCTAssertEqual(MarketTheme.trendSymbol(for: 0.0), "—")
        XCTAssertEqual(MarketTheme.trendSymbol(for: -0.0), "—")
        XCTAssertEqual(MarketTheme.trendSymbol(for: nil), "—")
        XCTAssertEqual(MarketTheme.trendSymbol(for: .nan), "—")
        XCTAssertEqual(MarketTheme.trendSymbol(for: .infinity), "—")
    }

    func testStatusMetadataCoversAllMarketStatuses() {
        for status in MarketStatus.allCases {
            _ = MarketTheme.statusColor(for: status)
            let symbol = MarketTheme.statusSystemImage(for: status)
            XCTAssertFalse(symbol.isEmpty)
        }
    }

    // MARK: - MarketFormatters Tests

    func testTimeAndDateFormattingAcrossTimezonesAndDST() throws {
        let nyTimeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        // 2026-12-07 09:30 EST = 14:30 UTC = 22:30 Beijing
        let winterOpen = try isoDate("2026-12-07T14:30:00Z")

        XCTAssertEqual(
            MarketFormatters.timeString(winterOpen, mode: .beijing, exchangeTimeZone: nyTimeZone),
            "22:30"
        )
        XCTAssertEqual(
            MarketFormatters.timeString(winterOpen, mode: .exchange, exchangeTimeZone: nyTimeZone, includeSeconds: true),
            "09:30:00"
        )
        XCTAssertEqual(
            MarketFormatters.dateTimeShortString(winterOpen, mode: .beijing, exchangeTimeZone: nyTimeZone),
            "12/07 22:30"
        )

        // 2026-07-06 09:30 EDT = 13:30 UTC = 21:30 Beijing
        let summerOpen = try isoDate("2026-07-06T13:30:00Z")
        XCTAssertEqual(
            MarketFormatters.timeString(summerOpen, mode: .beijing, exchangeTimeZone: nyTimeZone),
            "21:30"
        )
        XCTAssertEqual(
            MarketFormatters.timeString(summerOpen, mode: .exchange, exchangeTimeZone: nyTimeZone),
            "09:30"
        )
    }

    func testCountdownFormattingBoundaries() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        // Expired / negative clamped to zero
        XCTAssertEqual(MarketFormatters.countdownString(from: now, to: now.addingTimeInterval(-30), includeSeconds: true), "00:00:00")
        XCTAssertEqual(MarketFormatters.countdownString(from: now, to: now, includeSeconds: false), "0m")

        // Under 1 minute
        XCTAssertEqual(MarketFormatters.countdownString(from: now, to: now.addingTimeInterval(45), includeSeconds: true), "00:00:45")
        XCTAssertEqual(MarketFormatters.countdownString(from: now, to: now.addingTimeInterval(45), includeSeconds: false), "<1m")

        // Hours & minutes
        XCTAssertEqual(MarketFormatters.countdownString(from: now, to: now.addingTimeInterval(5076), includeSeconds: true), "01:24:36")
        XCTAssertEqual(MarketFormatters.countdownString(from: now, to: now.addingTimeInterval(5076), includeSeconds: false), "1h 24m")

        // Over 24 hours
        XCTAssertEqual(MarketFormatters.countdownString(from: now, to: now.addingTimeInterval(52 * 3600 + 600), includeSeconds: true), "2d 4h")
        XCTAssertEqual(MarketFormatters.countdownString(from: now, to: now.addingTimeInterval(52 * 3600 + 600), includeSeconds: false), "2d 4h")
    }

    func testPriceChangeAndDeltaFormatting() {
        XCTAssertEqual(MarketFormatters.priceString(3404.08, isIndex: true), "3,404.08")
        XCTAssertEqual(MarketFormatters.priceString(242.84, isIndex: false), "242.84")
        XCTAssertEqual(MarketFormatters.priceString(0.4567, isIndex: false), "0.4567")
        XCTAssertEqual(MarketFormatters.priceString(242.84, hidden: true), "••••")
        XCTAssertEqual(MarketFormatters.priceString(nil, hidden: true), "••••")
        XCTAssertEqual(MarketFormatters.priceString(nil), "--")
        XCTAssertEqual(MarketFormatters.priceString(.nan), "--")
        XCTAssertEqual(MarketFormatters.priceString(.infinity), "--")

        XCTAssertEqual(MarketFormatters.changePercentString(0.834), "+0.83%")
        XCTAssertEqual(MarketFormatters.changePercentString(-0.214), "-0.21%")
        XCTAssertEqual(MarketFormatters.changePercentString(0.0), "0.00%")
        XCTAssertEqual(MarketFormatters.changePercentString(-0.001), "0.00%")
        XCTAssertEqual(MarketFormatters.changePercentString(nil), "--")
        XCTAssertEqual(MarketFormatters.changePercentString(.nan), "--")

        XCTAssertEqual(MarketFormatters.signedDeltaString(1234.5, isIndex: true), "+1,234.50")
        XCTAssertEqual(MarketFormatters.signedDeltaString(-12.3, isIndex: false), "-12.30")
        XCTAssertEqual(MarketFormatters.signedDeltaString(0.0), "0.00")
        XCTAssertEqual(MarketFormatters.signedDeltaString(nil), "--")
    }

    func testRandomWindowAndTimezoneLabelFormatting() throws {
        let hkTimeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Hong_Kong"))
        let earliest = try isoDate("2026-12-07T08:08:00Z") // 16:08 HKT
        let latest = try isoDate("2026-12-07T08:10:00Z")   // 16:10 HKT
        let window = RandomCloseWindow(earliestEnd: earliest, latestEnd: latest)

        XCTAssertEqual(
            MarketFormatters.randomWindowString(window, mode: .exchange, exchangeTimeZone: hkTimeZone),
            "16:08–16:10"
        )
        XCTAssertEqual(
            MarketFormatters.timezoneLabel(mode: .beijing, exchangeTimeZone: hkTimeZone),
            "北京时间"
        )
        XCTAssertEqual(
            MarketFormatters.timezoneLabel(mode: .exchange, exchangeTimeZone: hkTimeZone),
            "香港时间"
        )
    }

    // MARK: - SwiftUI Component Instantiation Tests

    @MainActor
    private func assertBodyBuilds<V: View>(_ view: V) {
        let body = view.body
        XCTAssertFalse(String(describing: type(of: body)).isEmpty)
    }

    @MainActor
    func testSwiftUIComponentsInitializeWithValidAndEmptyStates() throws {
        let now = try isoDate("2026-12-07T06:00:00Z")
        let future = now.addingTimeInterval(3600)

        let badge = SessionStatusBadge(status: .regularAM, compact: true, calendarStale: false)
        let staleBadge = SessionStatusBadge(status: .closed, compact: false, calendarStale: true)
        assertBodyBuilds(badge)
        assertBodyBuilds(staleBadge)

        let countdownActive = SafeCountdownText(
            startDate: now,
            targetDate: future,
            pausedFallbackText: "13:00",
            showSeconds: true,
            isLuminanceReduced: false
        )
        let countdownAOD = SafeCountdownText(
            startDate: now,
            targetDate: future,
            pausedFallbackText: "13:00",
            showSeconds: true,
            isLuminanceReduced: true
        )
        let countdownExpired = SafeCountdownText(
            startDate: future,
            targetDate: now,
            pausedFallbackText: "已开盘",
            showSeconds: true,
            isLuminanceReduced: false
        )
        assertBodyBuilds(countdownActive)
        assertBodyBuilds(countdownAOD)
        assertBodyBuilds(countdownExpired)

        let instrument = InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "AAPL")
        let snapshot = QuoteSnapshot(
            instrumentID: instrument,
            displayName: "苹果",
            price: 242.84,
            currency: "USD",
            previousRegularClose: 240.00,
            change: 2.84,
            changePercent: 1.18,
            session: .regular,
            sourceTimestamp: now,
            receivedAt: now,
            provider: "demo-preview",
            quality: .demoPreview
        )
        let priceView = PriceChangeView(
            snapshot: snapshot,
            isIndex: false,
            convention: .chinaRedUp,
            showPrice: true,
            compact: false
        )
        let missingPriceView = PriceChangeView(
            snapshot: nil,
            isIndex: false,
            convention: .internationalGreenUp,
            showPrice: true,
            compact: true
        )
        assertBodyBuilds(priceView)
        assertBodyBuilds(missingPriceView)

        let singlePointSeries = IntradaySeries(
            instrumentID: instrument,
            currency: "USD",
            previousRegularClose: 240.0,
            points: [IntradayPoint(timestamp: now, price: 242.84)],
            provider: "demo-preview",
            quality: .demoPreview,
            sampledAt: now
        )
        let emptySparkline = IntradaySparklineView(series: singlePointSeries, convention: .chinaRedUp)
        let populatedSparkline = IntradaySparklineView(
            series: IntradaySeries(
                instrumentID: instrument,
                currency: "USD",
                previousRegularClose: 240.0,
                points: [
                    IntradayPoint(timestamp: now, price: 240.5),
                    IntradayPoint(timestamp: now.addingTimeInterval(600), price: 242.84)
                ],
                provider: "demo-preview",
                quality: .demoPreview,
                sampledAt: now
            ),
            convention: .chinaRedUp,
            showBaseline: true,
            height: 44
        )
        assertBodyBuilds(emptySparkline)
        assertBodyBuilds(populatedSparkline)

        let eval = MarketEvaluation(
            marketId: .xshg,
            displayNameZh: "A股（沪深）",
            shortCode: "A股",
            timezoneIdentifier: "Asia/Shanghai",
            evaluatedAt: now,
            status: .regularPM,
            currentSession: ResolvedSession(
                id: "XSHG:2026-12-07:REGULAR_PM:13:00",
                type: .regularPM,
                tradeDate: "2026-12-07",
                start: now.addingTimeInterval(-3600),
                end: now.addingTimeInterval(3600)
            ),
            nextSession: nil,
            nextRegularOpen: nil,
            currentPhaseEnd: now.addingTimeInterval(3600),
            finalRegularClose: now.addingTimeInterval(3600),
            daySessions: [
                ResolvedSession(
                    id: "XSHG:2026-12-07:REGULAR_AM:09:30",
                    type: .regularAM,
                    tradeDate: "2026-12-07",
                    start: now.addingTimeInterval(-16200),
                    end: now.addingTimeInterval(-9000)
                ),
                ResolvedSession(
                    id: "XSHG:2026-12-07:LUNCH_BREAK:11:30",
                    type: .lunchBreak,
                    tradeDate: "2026-12-07",
                    start: now.addingTimeInterval(-9000),
                    end: now.addingTimeInterval(-3600)
                ),
                ResolvedSession(
                    id: "XSHG:2026-12-07:REGULAR_PM:13:00",
                    type: .regularPM,
                    tradeDate: "2026-12-07",
                    start: now.addingTimeInterval(-3600),
                    end: now.addingTimeInterval(3600)
                )
            ],
            tradeDate: "2026-12-07",
            earlyClose: false,
            specialSchedule: false,
            specialReason: nil,
            calendarStale: false,
            calendarExpiringSoon: false,
            coverageEnd: "2027-12-31",
            phaseProgress: 0.5,
            nextHolidayOrSpecial: nil
        )
        let timelineBar = SessionTimelineBar(evaluation: eval)
        assertBodyBuilds(timelineBar)
    }

    // MARK: - v1.1.0 Exchange Clock & ChangeDisplayFormat Tests

    func testExchangeLocalClockAndTimeZoneShortNames() throws {
        let nyTZ = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let shTZ = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let hkTZ = try XCTUnwrap(TimeZone(identifier: "Asia/Hong_Kong"))
        let jpTZ = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let krTZ = try XCTUnwrap(TimeZone(identifier: "Asia/Seoul"))

        let winterInstant = try isoDate("2026-12-07T21:05:00+08:00") // 08:05 EST
        XCTAssertEqual(MarketFormatters.marketTimeZoneShortName(for: .xnas, at: winterInstant, timeZone: nyTZ), "美东")
        XCTAssertEqual(MarketFormatters.marketTimeZoneShortName(for: .xshg, at: winterInstant, timeZone: shTZ), "北京")
        XCTAssertEqual(MarketFormatters.marketTimeZoneShortName(for: .xhkg, at: winterInstant, timeZone: hkTZ), "香港")
        XCTAssertEqual(MarketFormatters.marketTimeZoneShortName(for: .xtks, at: winterInstant, timeZone: jpTZ), "东京")
        XCTAssertEqual(MarketFormatters.marketTimeZoneShortName(for: .xkrx, at: winterInstant, timeZone: krTZ), "首尔")

        XCTAssertEqual(
            MarketFormatters.exchangeLocalClockString(date: winterInstant, marketId: .xnas, exchangeTimeZone: nyTZ),
            "美东 08:05"
        )
        let summerOpen = try isoDate("2026-07-06T13:30:00Z") // 09:30 EDT
        XCTAssertEqual(
            MarketFormatters.exchangeLocalClockString(date: summerOpen, marketId: .xnas, exchangeTimeZone: nyTZ),
            "美东 09:30"
        )
        XCTAssertEqual(
            MarketFormatters.exchangeLocalClockString(date: winterInstant, marketId: .xshg, exchangeTimeZone: shTZ),
            "北京 21:05"
        )
    }

    @MainActor
    func testCompactAmountDeltaAndChangeDisplayFormats() throws {
        let now = try isoDate("2026-12-07T15:00:00Z")

        XCTAssertEqual(MarketFormatters.compactAmountDeltaString(4.40), "+4.40")
        XCTAssertEqual(MarketFormatters.compactAmountDeltaString(-2.15, currency: "USD"), "-$2.15")
        XCTAssertEqual(MarketFormatters.compactAmountDeltaString(120, isIndex: true), "+120")
        XCTAssertEqual(MarketFormatters.compactAmountDeltaString(120, currency: "USD", isIndex: true), "+120")
        XCTAssertEqual(MarketFormatters.compactAmountDeltaString(nil), "--")
        XCTAssertEqual(MarketFormatters.compactAmountDeltaString(.nan), "--")
        XCTAssertEqual(MarketFormatters.compactAmountDeltaString(.infinity), "--")

        let stockSnap = QuoteSnapshot(
            instrumentID: InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "AAPL"),
            displayName: "苹果",
            price: 242.40,
            currency: "USD",
            previousRegularClose: 238.00,
            change: 4.40,
            changePercent: 1.85,
            session: .regular,
            sourceTimestamp: now,
            receivedAt: now,
            provider: "demo-preview",
            quality: .demoPreview
        )
        XCTAssertEqual(
            MarketFormatters.changeDisplayString(snapshot: stockSnap, isIndex: false, format: .percent),
            "+1.85%"
        )
        XCTAssertEqual(
            MarketFormatters.changeDisplayString(snapshot: stockSnap, isIndex: false, format: .amount),
            "+$4.40"
        )
        XCTAssertEqual(
            MarketFormatters.changeDisplayString(snapshot: stockSnap, isIndex: false, format: .both),
            "+4.40 +1.85%"
        )

        let indexSnap = QuoteSnapshot(
            instrumentID: InstrumentID(venueMIC: "XTKS", type: .index, symbol: "N225"),
            displayName: "日经225",
            price: 39120.0,
            currency: "JPY",
            previousRegularClose: 39000.0,
            change: 120.0,
            changePercent: 0.31,
            session: .regularPM,
            sourceTimestamp: now,
            receivedAt: now,
            provider: "demo-preview",
            quality: .demoPreview
        )
        XCTAssertEqual(
            MarketFormatters.changeDisplayString(snapshot: indexSnap, isIndex: true, format: .amount),
            "+120"
        )
        XCTAssertEqual(
            MarketFormatters.changeDisplayString(snapshot: indexSnap, isIndex: true, format: .both),
            "+120 +0.31%"
        )

        let amountView = PriceChangeView(
            snapshot: stockSnap,
            isIndex: false,
            convention: .chinaRedUp,
            showPrice: true,
            compact: true,
            changeFormat: .amount
        )
        let bothView = PriceChangeView(
            snapshot: stockSnap,
            isIndex: false,
            convention: .internationalGreenUp,
            showPrice: false,
            compact: false,
            changeFormat: .both
        )
        assertBodyBuilds(amountView)
        assertBodyBuilds(bothView)
    }

    func testCompactCountdownFormatting() throws {
        let now = try isoDate("2026-12-07T08:04:00Z")
        XCTAssertEqual(MarketFormatters.compactCountdownString(from: now, to: now.addingTimeInterval(56 * 60)), "56m")
        XCTAssertEqual(MarketFormatters.compactCountdownString(from: now, to: now.addingTimeInterval(85 * 60)), "1h25")
        XCTAssertEqual(MarketFormatters.compactCountdownString(from: now, to: now.addingTimeInterval(12 * 3600)), "12h")
        XCTAssertEqual(MarketFormatters.compactCountdownString(from: now, to: now.addingTimeInterval(51 * 3600)), "2d3h")
        XCTAssertEqual(MarketFormatters.compactCountdownString(from: now, to: now.addingTimeInterval(20)), "<1m")
        XCTAssertEqual(MarketFormatters.compactCountdownString(from: now, to: now), "0m")

        XCTAssertEqual(MarketFormatters.ultraCompactCountdownString(from: now, to: now.addingTimeInterval(24 * 60)), "24m")
        XCTAssertEqual(MarketFormatters.ultraCompactCountdownString(from: now, to: now.addingTimeInterval(85 * 60)), "1h")
        XCTAssertEqual(MarketFormatters.ultraCompactCountdownString(from: now, to: now.addingTimeInterval(95 * 60)), "2h")
        XCTAssertEqual(MarketFormatters.ultraCompactCountdownString(from: now, to: now.addingTimeInterval(12 * 3600)), "12h")
        XCTAssertEqual(MarketFormatters.ultraCompactCountdownString(from: now, to: now.addingTimeInterval(51 * 3600)), "2d")
        XCTAssertEqual(MarketFormatters.ultraCompactCountdownString(from: now, to: now.addingTimeInterval(20)), "<1m")
    }
}
