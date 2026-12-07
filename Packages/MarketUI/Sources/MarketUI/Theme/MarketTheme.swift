import MarketCore
import SwiftUI

/// Shared cross-platform color, symbol, and visual conventions for MarketWrist UI components.
public enum MarketTheme {
    /// Returns the trend color for a delta value according to the user's red/green polarity convention.
    /// Returns `.secondary` when `delta` is `nil`, `0`, or non-finite (`NaN`/`Infinity`).
    public static func trendColor(for delta: Double?, convention: ColorConvention) -> Color {
        guard let delta, delta.isFinite, delta != 0 else {
            return .secondary
        }
        let isPositive = delta > 0
        switch convention {
        case .chinaRedUp:
            return isPositive ? .red : .green
        case .internationalGreenUp:
            return isPositive ? .green : .red
        }
    }

    /// Returns a colorblind-safe directional marker for a delta value (`"▲"`, `"▼"`, or `"—"`).
    public static func trendSymbol(for delta: Double?) -> String {
        guard let delta, delta.isFinite, delta != 0 else {
            return "—"
        }
        return delta > 0 ? "▲" : "▼"
    }

    /// Returns the semantic tint color associated with a market scheduling status.
    public static func statusColor(for status: MarketStatus) -> Color {
        switch status {
        case .regularAM, .regularPM, .regular:
            return .green
        case .openingAuction, .closingAuction:
            return .orange
        case .preMarket, .afterHours:
            return .blue
        case .overnight:
            return .indigo
        case .lunchBreak:
            return .teal
        case .closed, .closedWeekend, .closedHoliday, .closedOther:
            return .secondary
        case .unknown:
            return .orange
        }
    }

    /// Returns an SF Symbol name representing the current market scheduling status across iOS, watchOS, and macOS.
    public static func statusSystemImage(for status: MarketStatus) -> String {
        switch status {
        case .regularAM, .regularPM, .regular:
            return "play.circle.fill"
        case .openingAuction, .closingAuction:
            return "hourglass"
        case .preMarket:
            return "sunrise.fill"
        case .afterHours:
            return "sunset.fill"
        case .overnight:
            return "moon.stars.fill"
        case .lunchBreak:
            return "pause.circle.fill"
        case .closedWeekend:
            return "moon.zzz.fill"
        case .closedHoliday:
            return "calendar"
        case .closedOther:
            return "minus.circle.fill"
        case .closed:
            return "stop.circle.fill"
        case .unknown:
            return "exclamationmark.triangle.fill"
        }
    }

    /// Returns the semantic tint color for quote freshness and provenance tags.
    public static func qualityColor(for quality: QuoteQuality) -> Color {
        switch quality {
        case .realtime:
            return .green
        case .delayed, .stale:
            return .orange
        case .eod, .unavailable:
            return .secondary
        case .demoPreview:
            return .purple
        }
    }

    /// Returns the semantic tint color for an individual session timeline segment.
    public static func sessionColor(for type: SessionType, accentColor: Color = .accentColor) -> Color {
        switch type {
        case .regularAM, .regularPM, .regular:
            return accentColor
        case .openingAuction, .closingAuction:
            return .orange
        case .preMarket, .afterHours:
            return .blue
        case .overnight:
            return .indigo
        case .lunchBreak:
            return .teal
        case .unknown:
            return .secondary
        }
    }
}
