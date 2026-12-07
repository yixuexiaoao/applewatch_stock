import MarketCore
import MarketUI
import SwiftUI
import WidgetKit

/// Renders `MarketCountdownWidget` across circular, rectangular (including Smart Stack), inline, and corner families.
@available(watchOS 10.0, *)
public struct MarketCountdownWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    public let entry: MarketCountdownEntry

    public init(entry: MarketCountdownEntry) {
        self.entry = entry
    }

    public var body: some View {
        content
            .containerBackground(.fill.tertiary, for: .widget)
            .widgetURL(entry.deepLinkURL)
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryCircular:
            circularView
        case .accessoryCorner:
            cornerView
        case .accessoryInline:
            inlineView
        case .accessoryRectangular:
            rectangularView
        default:
            rectangularView
        }
    }

    @ViewBuilder
    private var circularView: some View {
        let eval = entry.evaluation
        if eval.calendarStale {
            VStack(spacing: 1) {
                Text(eval.shortCode)
                    .font(.caption2.weight(.bold))
                    .widgetAccentable()
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } else if let progress = eval.phaseProgress, eval.status.isTradingActive {
            Gauge(value: min(max(progress, 0), 1)) {
                Text(eval.shortCode)
                    .font(.system(size: 10, weight: .bold))
            } currentValueLabel: {
                compactCountdownOrTime(eval: eval)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .minimumScaleFactor(0.65)
                    .lineLimit(1)
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .tint(MarketTheme.statusColor(for: eval.status))
            .widgetAccentable()
        } else {
            VStack(spacing: 1) {
                Text(eval.shortCode)
                    .font(.system(size: 11, weight: .bold))
                    .widgetAccentable()
                    .lineLimit(1)
                Text(eval.status.shortTitleZh)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                compactCountdownOrTime(eval: eval)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .minimumScaleFactor(0.65)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var cornerView: some View {
        let eval = entry.evaluation
        VStack(spacing: 0) {
            Text(eval.shortCode)
                .font(.system(size: 12, weight: .bold))
                .widgetAccentable()
                .lineLimit(1)
            if let target = eval.primaryCountdownTarget, !eval.calendarStale {
                Text(
                    MarketFormatters.timeString(
                        target,
                        mode: entry.config.displayTimezone,
                        exchangeTimeZone: eval.timeZone,
                        includeSeconds: false
                    )
                )
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .lineLimit(1)
            } else {
                Text("--:--")
                    .font(.system(size: 11).monospacedDigit())
            }
        }
        .widgetLabel {
            if eval.calendarStale {
                Text("日历待更新")
            } else if let target = eval.primaryCountdownTarget {
                let prefix = eval.status.isTradingActive ? "距结束" : "距开盘"
                let rem = MarketFormatters.countdownString(from: entry.date, to: target, includeSeconds: false)
                Text("\(eval.status.shortTitleZh) \(prefix)\(rem)")
            } else {
                Text(eval.status.localizedTitleZh)
            }
        }
    }

    @ViewBuilder
    private var inlineView: some View {
        let eval = entry.evaluation
        if eval.calendarStale {
            Text("\(eval.shortCode) 日历待更新")
        } else if let target = eval.primaryCountdownTarget {
            let prefix = eval.status.isTradingActive ? "剩" : "开盘"
            let rem = MarketFormatters.countdownString(from: entry.date, to: target, includeSeconds: false)
            Text("\(eval.shortCode) \(eval.status.shortTitleZh) \(prefix)\(rem)")
        } else {
            Text("\(eval.shortCode) \(eval.status.localizedTitleZh)")
        }
    }

    @ViewBuilder
    private var rectangularView: some View {
        let eval = entry.evaluation
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(eval.shortCode)
                    .font(.headline.weight(.bold))
                    .widgetAccentable()
                    .lineLimit(1)
                SessionStatusBadge(
                    status: eval.status,
                    compact: true,
                    calendarStale: eval.calendarStale
                )
                Spacer(minLength: 2)
                if let target = eval.primaryCountdownTarget, !eval.calendarStale {
                    SafeCountdownText(
                        startDate: entry.date,
                        targetDate: target,
                        pausedFallbackText: MarketFormatters.timeString(
                            target,
                            mode: entry.config.displayTimezone,
                            exchangeTimeZone: eval.timeZone,
                            includeSeconds: false
                        ),
                        showSeconds: entry.config.showSeconds && target.timeIntervalSince(entry.date) <= 86_400,
                        isLuminanceReduced: isLuminanceReduced
                    )
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                }
            }

            if eval.calendarStale {
                Text("日历覆盖至 \(eval.coverageEnd)")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            } else {
                Text(scheduleLine(eval))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if entry.showPrimaryIndex, let indexMeta = entry.primaryIndex {
                if let snap = entry.primarySnapshot, snap.quality != .unavailable {
                    let trend = snap.changePercent ?? snap.change
                    HStack(spacing: 4) {
                        Text(indexMeta.displayNameZh)
                            .lineLimit(1)
                        Text("\(MarketTheme.trendSymbol(for: trend)) \(MarketFormatters.changePercentString(snap.changePercent))")
                            .foregroundStyle(MarketTheme.trendColor(for: trend, convention: entry.config.colorConvention))
                            .monospacedDigit()
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Text(
                            MarketFormatters.timeString(
                                snap.sourceTimestamp,
                                mode: entry.config.displayTimezone,
                                exchangeTimeZone: eval.timeZone
                            )
                        )
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    }
                    .font(.caption2)
                } else {
                    HStack(spacing: 4) {
                        Text(indexMeta.displayNameZh)
                        Spacer(minLength: 2)
                        Text(entry.config.providerMode == .clockOnly ? "纯时钟" : "暂无行情")
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption2)
                    .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func compactCountdownOrTime(eval: MarketEvaluation) -> some View {
        if let target = eval.primaryCountdownTarget {
            let delta = target.timeIntervalSince(entry.date)
            if delta > 0 && delta <= 3600 && !isLuminanceReduced && entry.config.showSeconds {
                SafeCountdownText(
                    startDate: entry.date,
                    targetDate: target,
                    pausedFallbackText: MarketFormatters.countdownString(from: entry.date, to: target, includeSeconds: false),
                    showSeconds: true,
                    isLuminanceReduced: isLuminanceReduced
                )
            } else {
                Text(MarketFormatters.countdownString(from: entry.date, to: target, includeSeconds: false))
            }
        } else {
            Text("--")
        }
    }

    private func scheduleLine(_ eval: MarketEvaluation) -> String {
        let mode = entry.config.displayTimezone
        if let open = eval.nextRegularOpen, let close = eval.finalRegularClose, close > open {
            let o = MarketFormatters.timeString(open, mode: mode, exchangeTimeZone: eval.timeZone)
            let c = MarketFormatters.timeString(close, mode: mode, exchangeTimeZone: eval.timeZone)
            return "开 \(o) · 收 \(c)"
        }
        if let target = eval.primaryCountdownTarget {
            let t = MarketFormatters.dateTimeShortString(target, mode: mode, exchangeTimeZone: eval.timeZone)
            let action = eval.status.isTradingActive ? "结束" : "下节点"
            return "\(action) \(t)"
        }
        return eval.specialReason ?? MarketFormatters.timezoneLabel(mode: mode, exchangeTimeZone: eval.timeZone)
    }
}
