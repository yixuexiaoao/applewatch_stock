import Foundation
import MarketCore

/// Deterministic, thread-safe formatting utilities for market timestamps, countdowns, and prices.
public enum MarketFormatters {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let cache = FormatterCache()

    /// Formats a UTC `Date` as wall-clock time (`HH:mm` or `HH:mm:ss`) in the resolved display timezone.
    public static func timeString(
        _ date: Date,
        mode: TimezoneDisplayMode,
        exchangeTimeZone: TimeZone,
        includeSeconds: Bool = false
    ) -> String {
        let timeZone = mode.resolveTimeZone(exchangeTimeZone: exchangeTimeZone)
        let format = includeSeconds ? "HH:mm:ss" : "HH:mm"
        return cache.formatDate(date, format: format, timeZone: timeZone)
    }

    /// Formats a UTC `Date` as compact date and time (`MM/dd HH:mm`) in the resolved display timezone.
    public static func dateTimeShortString(
        _ date: Date,
        mode: TimezoneDisplayMode,
        exchangeTimeZone: TimeZone
    ) -> String {
        let timeZone = mode.resolveTimeZone(exchangeTimeZone: exchangeTimeZone)
        return cache.formatDate(date, format: "MM/dd HH:mm", timeZone: timeZone)
    }

    /// Formats a non-negative remaining duration between `now` and `target`.
    /// Intervals > 24 hours render as `Xd Yh`; shorter intervals render as `HH:mm:ss` or `Xh Ym`/`Ym`.
    public static func countdownString(
        from now: Date,
        to target: Date,
        includeSeconds: Bool = true
    ) -> String {
        let rawSeconds = target.timeIntervalSince(now)
        guard rawSeconds.isFinite, rawSeconds > 0 else {
            return includeSeconds ? "00:00:00" : "0m"
        }

        if rawSeconds > 86_400 {
            let totalHours = Int(rawSeconds) / 3600
            let days = totalHours / 24
            let hours = totalHours % 24
            return "\(days)d \(hours)h"
        }

        let totalSeconds = Int(rawSeconds)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60

        if includeSeconds {
            return String(format: "%02d:%02d:%02d", locale: posixLocale, hours, minutes, seconds)
        }

        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        if minutes > 0 {
            return "\(minutes)m"
        }
        return "<1m"
    }

    /// Ultra-compact zero-space countdown string tailored for narrow watchOS rings, corners, and inline slots
    /// (e.g. `"56m"`, `"1h25"`, `"12h"`, `"2d3h"`).
    public static func compactCountdownString(
        from now: Date,
        to target: Date
    ) -> String {
        let rawSeconds = target.timeIntervalSince(now)
        guard rawSeconds.isFinite, rawSeconds > 0 else {
            return "0m"
        }

        if rawSeconds >= 86_400 {
            let totalHours = Int(rawSeconds) / 3600
            let days = totalHours / 24
            let hours = totalHours % 24
            return hours > 0 ? "\(days)d\(hours)h" : "\(days)d"
        }

        let totalMinutes = Int(rawSeconds) / 60
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours >= 10 {
            return "\(hours)h"
        }
        if hours > 0 {
            return minutes > 0 ? String(format: "%dh%02d", locale: posixLocale, hours, minutes) : "\(hours)h"
        }
        if minutes > 0 {
            return "\(minutes)m"
        }
        return "<1m"
    }

    /// Strictly <= 3-character countdown string tailored for watchOS Infograph corner gauge caps
    /// and circular ring centers (e.g. `"24m"`, `"2h"`, `"12h"`, `"2d"`, `"<1m"`), never truncating.
    public static func ultraCompactCountdownString(
        from now: Date,
        to target: Date
    ) -> String {
        let rawSeconds = target.timeIntervalSince(now)
        guard rawSeconds.isFinite, rawSeconds > 0 else {
            return "0m"
        }

        if rawSeconds >= 86_400 {
            let days = Int(rawSeconds / 86_400)
            return days >= 10 ? "9d+" : "\(days)d"
        }

        let totalMinutes = Int(rawSeconds) / 60
        let hours = totalMinutes / 60
        if hours > 0 {
            let roundedHours = (totalMinutes % 60 >= 30 && hours < 23) ? (hours + 1) : hours
            return "\(roundedHours)h"
        }
        if totalMinutes > 0 {
            return "\(totalMinutes)m"
        }
        return "<1m"
    }

    /// Formats a price or index level with grouping separators.
    /// Returns `"••••"` when `hidden` is true, and `"--"` when `value` is `nil` or non-finite.
    public static func priceString(
        _ value: Double?,
        isIndex: Bool = false,
        hidden: Bool = false
    ) -> String {
        if hidden {
            return "••••"
        }
        guard let value, value.isFinite else {
            return "--"
        }

        let normalized = abs(value) < 1e-9 ? 0.0 : value
        let maxFractionDigits = (!isIndex && abs(normalized) > 0 && abs(normalized) < 1.0) ? 4 : 2
        return cache.formatDecimal(
            normalized,
            minFractionDigits: 2,
            maxFractionDigits: maxFractionDigits,
            alwaysShowPlusSign: false
        )
    }

    /// Formats a percentage change such as `"+0.83%"`, `"-0.21%"`, or `"0.00%"`.
    /// Returns `"--"` when `value` is `nil` or non-finite.
    public static func changePercentString(_ value: Double?) -> String {
        guard let value, value.isFinite else {
            return "--"
        }

        let rounded = (value * 100.0).rounded() / 100.0
        if abs(rounded) < 0.005 {
            return "0.00%"
        }

        let formatted = cache.formatDecimal(
            rounded,
            minFractionDigits: 2,
            maxFractionDigits: 2,
            alwaysShowPlusSign: true
        )
        return "\(formatted)%"
    }

    /// Formats a signed point/price delta such as `"+28.15"`, `"-1.20"`, or `"0.00"`.
    /// Returns `"--"` when `value` is `nil` or non-finite.
    public static func signedDeltaString(
        _ value: Double?,
        isIndex: Bool = false
    ) -> String {
        guard let value, value.isFinite else {
            return "--"
        }

        if !isIndex && abs(value) >= 0.00005 && abs(value) < 0.01 {
            return cache.formatDecimal(
                value,
                minFractionDigits: 2,
                maxFractionDigits: 4,
                alwaysShowPlusSign: true
            )
        }
        if abs(value) < 0.005 {
            return "0.00"
        }

        return cache.formatDecimal(
            value,
            minFractionDigits: 2,
            maxFractionDigits: 2,
            alwaysShowPlusSign: true
        )
    }

    /// Formats a non-deterministic closing auction interval (e.g. `"16:08–16:10"`) without fabricating seconds.
    public static func randomWindowString(
        _ window: RandomCloseWindow,
        mode: TimezoneDisplayMode,
        exchangeTimeZone: TimeZone
    ) -> String {
        let startText = timeString(
            window.earliestEnd,
            mode: mode,
            exchangeTimeZone: exchangeTimeZone,
            includeSeconds: false
        )
        let endText = timeString(
            window.latestEnd,
            mode: mode,
            exchangeTimeZone: exchangeTimeZone,
            includeSeconds: false
        )
        return "\(startText)–\(endText)"
    }

    /// Returns a concise Chinese short name for the market's exchange timezone.
    public static func marketTimeZoneShortName(
        for marketId: MarketID,
        at date: Date = Date(),
        timeZone: TimeZone
    ) -> String {
        _ = date
        _ = timeZone
        switch marketId {
        case .xnas: return "美东"
        case .xshg: return "北京"
        case .xhkg: return "香港"
        case .xtks: return "东京"
        case .xkrx: return "首尔"
        }
    }

    /// Formats the exchange-local wall-clock time prefixed with its short Chinese timezone label (e.g. `"美东 08:05"`).
    public static func exchangeLocalClockString(
        date: Date,
        marketId: MarketID,
        exchangeTimeZone: TimeZone
    ) -> String {
        let tzName = marketTimeZoneShortName(for: marketId, at: date, timeZone: exchangeTimeZone)
        let clock = cache.formatDate(date, format: "HH:mm", timeZone: exchangeTimeZone)
        return "\(tzName) \(clock)"
    }

    /// Formats a compact signed price/index amount delta (e.g. `"+4.40"`, `"-$2.15"`, `"+120"`).
    /// Returns `"--"` when `value` is `nil` or non-finite.
    public static func compactAmountDeltaString(
        _ value: Double?,
        currency: String? = nil,
        isIndex: Bool = false
    ) -> String {
        guard let value, value.isFinite else {
            return "--"
        }

        let symbol = isIndex ? "" : currencySymbol(for: currency)
        let normalizedCode = currency?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        let zeroDecimalCurrency = !isIndex && (normalizedCode == "JPY" || normalizedCode == "KRW")
        let absValue = abs(value)

        let fractionDigits: (min: Int, max: Int)
        let zeroThreshold: Double
        let zeroLiteral: String

        if !isIndex && !zeroDecimalCurrency && absValue >= 0.00005 && absValue < 0.01 {
            fractionDigits = (2, 4)
            zeroThreshold = 0.00005
            zeroLiteral = "0.00"
        } else if zeroDecimalCurrency || absValue >= 100.0 {
            fractionDigits = (0, 0)
            zeroThreshold = 0.5
            zeroLiteral = "0"
        } else {
            fractionDigits = (2, 2)
            zeroThreshold = 0.005
            zeroLiteral = "0.00"
        }

        if absValue < zeroThreshold {
            return zeroLiteral
        }

        let sign = value >= 0 ? "+" : "-"
        let formatted = cache.formatDecimal(
            absValue,
            minFractionDigits: fractionDigits.min,
            maxFractionDigits: fractionDigits.max,
            alwaysShowPlusSign: false
        )
        return "\(sign)\(symbol)\(formatted)"
    }

    /// Formats a snapshot's price change according to `ChangeDisplayFormat`.
    public static func changeDisplayString(
        snapshot: QuoteSnapshot,
        isIndex: Bool = false,
        format: ChangeDisplayFormat
    ) -> String {
        switch format {
        case .percent:
            return changePercentString(snapshot.changePercent)
        case .amount:
            return compactAmountDeltaString(
                snapshot.change,
                currency: isIndex ? nil : snapshot.currency,
                isIndex: isIndex
            )
        case .both:
            let amountText = compactAmountDeltaString(snapshot.change, currency: nil, isIndex: isIndex)
            let percentText = changePercentString(snapshot.changePercent)
            if amountText != "--" && percentText != "--" {
                return "\(amountText) \(percentText)"
            }
            if percentText != "--" {
                return percentText
            }
            return amountText
        }
    }

    /// Returns a concise Chinese label describing the active display timezone.
    public static func timezoneLabel(
        mode: TimezoneDisplayMode,
        exchangeTimeZone: TimeZone
    ) -> String {
        let resolved = mode.resolveTimeZone(exchangeTimeZone: exchangeTimeZone)
        switch mode {
        case .beijing:
            return "北京时间"
        case .device:
            return "设备 \(utcOffsetLabel(for: resolved))"
        case .exchange:
            return exchangeDisplayLabel(for: resolved)
        }
    }

    // MARK: - Private Helpers

    private static func currencySymbol(for code: String?) -> String {
        guard let raw = code?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              !raw.isEmpty else {
            return ""
        }
        switch raw {
        case "USD": return "$"
        case "HKD": return "HK$"
        case "CNY", "RMB", "CNH": return "¥"
        case "JPY": return "¥"
        case "KRW": return "₩"
        case "EUR": return "€"
        case "GBP": return "£"
        default: return ""
        }
    }

    private static func exchangeDisplayLabel(for timeZone: TimeZone) -> String {
        switch timeZone.identifier {
        case "Asia/Shanghai":
            return "北京时间"
        case "Asia/Hong_Kong":
            return "香港时间"
        case "Asia/Tokyo":
            return "东京时间"
        case "Asia/Seoul":
            return "首尔时间"
        case "America/New_York":
            return timeZone.isDaylightSavingTime() ? "美东 EDT" : "美东 EST"
        default:
            if let abbr = timeZone.abbreviation(), !abbr.isEmpty {
                return abbr
            }
            return utcOffsetLabel(for: timeZone)
        }
    }

    private static func utcOffsetLabel(for timeZone: TimeZone) -> String {
        let totalMinutes = timeZone.secondsFromGMT() / 60
        let sign = totalMinutes >= 0 ? "+" : "-"
        let absMinutes = abs(totalMinutes)
        let hours = absMinutes / 60
        let mins = absMinutes % 60
        if mins == 0 {
            return "UTC\(sign)\(hours)"
        }
        return String(format: "UTC%@%d:%02d", locale: posixLocale, sign, hours, mins)
    }

    /// Lock-protected cache ensuring `DateFormatter` and `NumberFormatter` reuse stays thread-safe under Swift 5.10.
    private final class FormatterCache: @unchecked Sendable {
        private struct DateKey: Hashable {
            let format: String
            let timeZoneIdentifier: String
            let offsetSeconds: Int
        }

        private struct NumberKey: Hashable {
            let minFractionDigits: Int
            let maxFractionDigits: Int
            let alwaysShowPlusSign: Bool
        }

        private let lock = NSLock()
        private var dateFormatters: [DateKey: DateFormatter] = [:]
        private var numberFormatters: [NumberKey: NumberFormatter] = [:]

        func formatDate(_ date: Date, format: String, timeZone: TimeZone) -> String {
            let key = DateKey(
                format: format,
                timeZoneIdentifier: timeZone.identifier,
                offsetSeconds: timeZone.secondsFromGMT(for: date)
            )
            lock.lock()
            defer { lock.unlock() }

            let formatter: DateFormatter
            if let existing = dateFormatters[key] {
                formatter = existing
            } else {
                let created = DateFormatter()
                created.locale = MarketFormatters.posixLocale
                created.calendar = Calendar(identifier: .gregorian)
                created.timeZone = timeZone
                created.dateFormat = format
                dateFormatters[key] = created
                formatter = created
            }
            return formatter.string(from: date)
        }

        func formatDecimal(
            _ value: Double,
            minFractionDigits: Int,
            maxFractionDigits: Int,
            alwaysShowPlusSign: Bool
        ) -> String {
            let key = NumberKey(
                minFractionDigits: minFractionDigits,
                maxFractionDigits: maxFractionDigits,
                alwaysShowPlusSign: alwaysShowPlusSign
            )
            lock.lock()
            defer { lock.unlock() }

            let formatter: NumberFormatter
            if let existing = numberFormatters[key] {
                formatter = existing
            } else {
                let created = NumberFormatter()
                created.locale = MarketFormatters.posixLocale
                created.numberStyle = .decimal
                created.usesGroupingSeparator = true
                created.minimumFractionDigits = minFractionDigits
                created.maximumFractionDigits = maxFractionDigits
                created.positivePrefix = alwaysShowPlusSign ? "+" : ""
                created.negativePrefix = "-"
                numberFormatters[key] = created
                formatter = created
            }
            return formatter.string(from: NSNumber(value: value)) ?? "--"
        }
    }
}
