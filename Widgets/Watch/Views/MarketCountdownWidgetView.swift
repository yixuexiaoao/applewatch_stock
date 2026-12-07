import MarketCore
import MarketUI
import SwiftUI
import WidgetKit

/// Renders `MarketClockQuickWidget` and `MarketCountdownWidget` across circular,
/// rectangular (including Smart Stack), inline, and corner families.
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
        let guidance = eval.phaseGuidance

        if eval.calendarStale {
            VStack(spacing: 1) {
                Text(eval.shortCode)
                    .font(.caption2.weight(.bold))
                    .widgetAccentable()
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } else if entry.trackedStocks.count == 1,
                  let item = entry.trackedStocks.first,
                  let snap = validSnapshot(item.snapshot) {
            let trend = trendValue(for: snap)
            let compactFmt: ChangeDisplayFormat = (entry.changeFormat == .both) ? .percent : entry.changeFormat
            let changeText = MarketFormatters.changeDisplayString(
                snapshot: snap,
                isIndex: item.metadata.isIndex,
                format: compactFmt
            )
            VStack(spacing: 1) {
                Text(eval.shortCode)
                    .font(.system(size: 12, weight: .bold))
                    .widgetAccentable()
                    .lineLimit(1)
                Text(guidance.phaseBadgeZh)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(MarketTheme.statusColor(for: eval.status))
                    .lineLimit(1)
                Text("\(MarketTheme.trendSymbol(for: trend))\(changeText)")
                    .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(MarketTheme.trendColor(for: trend, convention: entry.config.colorConvention))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
            }
        } else {
            VStack(spacing: 1) {
                Text(eval.shortCode)
                    .font(.system(size: 12, weight: .bold))
                    .widgetAccentable()
                    .lineLimit(1)
                Text(guidance.phaseBadgeZh)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(MarketTheme.statusColor(for: eval.status))
                    .lineLimit(1)
                compactCountdownOrTime(eval: eval, guidance: guidance)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .minimumScaleFactor(0.65)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var cornerView: some View {
        let eval = entry.evaluation
        let guidance = eval.phaseGuidance
        let displayTimeTarget = guidance.nextEventDate ?? eval.primaryCountdownTarget

        VStack(spacing: 0) {
            Text(eval.shortCode)
                .font(.system(size: 12, weight: .bold))
                .widgetAccentable()
                .lineLimit(1)
            if eval.calendarStale {
                Text("--:--")
                    .font(.system(size: 11).monospacedDigit())
            } else if entry.showExchangeLocalTime {
                Text(
                    MarketFormatters.timeString(
                        entry.date,
                        mode: .exchange,
                        exchangeTimeZone: eval.timeZone,
                        includeSeconds: false
                    )
                )
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .lineLimit(1)
            } else if let target = displayTimeTarget {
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
                Text(guidance.phaseBadgeZh)
                    .font(.system(size: 10))
                    .lineLimit(1)
            }
        }
        .widgetLabel {
            if eval.calendarStale {
                Text("日历待更新")
            } else if let target = displayTimeTarget {
                let rem = MarketFormatters.countdownString(from: entry.date, to: target, includeSeconds: false)
                if entry.showExchangeLocalTime {
                    let localClock = MarketFormatters.exchangeLocalClockString(
                        date: entry.date,
                        marketId: eval.marketId,
                        exchangeTimeZone: eval.timeZone
                    )
                    Text("\(localClock) · \(guidance.nextEventLabelZh) \(rem)")
                } else {
                    Text("\(guidance.phaseBadgeZh) \(guidance.nextEventLabelZh) \(rem)")
                }
            } else {
                Text("\(guidance.phaseBadgeZh) · \(eval.status.localizedTitleZh)")
            }
        }
    }

    @ViewBuilder
    private var inlineView: some View {
        let eval = entry.evaluation
        let guidance = eval.phaseGuidance
        let head = "\(eval.shortCode)\(guidance.phaseBadgeZh)"

        if eval.calendarStale {
            Text("\(eval.shortCode) 日历待更新")
        } else if let target = guidance.nextEventDate ?? eval.primaryCountdownTarget {
            let rem = MarketFormatters.countdownString(from: entry.date, to: target, includeSeconds: false)
                .replacingOccurrences(of: " ", with: "")
            if entry.showExchangeLocalTime {
                let localClock = MarketFormatters.exchangeLocalClockString(
                    date: entry.date,
                    marketId: eval.marketId,
                    exchangeTimeZone: eval.timeZone
                )
                .replacingOccurrences(of: " ", with: "")
                Text("\(head) \(localClock) \(guidance.nextEventLabelZh)\(rem)")
            } else if let first = entry.trackedStocks.first, let snap = validSnapshot(first.snapshot) {
                let compactFmt: ChangeDisplayFormat = (entry.changeFormat == .both) ? .percent : entry.changeFormat
                let chg = MarketFormatters.changeDisplayString(
                    snapshot: snap,
                    isIndex: first.metadata.isIndex,
                    format: compactFmt
                )
                Text("\(head) \(guidance.nextEventLabelZh)\(rem) \(compactStockLabel(first.metadata))\(chg)")
            } else {
                Text("\(head) \(guidance.nextEventLabelZh)\(rem)")
            }
        } else {
            Text("\(head) \(eval.status.localizedTitleZh)")
        }
    }

    @ViewBuilder
    private var rectangularView: some View {
        let eval = entry.evaluation
        let guidance = eval.phaseGuidance

        VStack(alignment: .leading, spacing: 2) {
            rectangularHeader(eval: eval, guidance: guidance)

            if entry.trackedStocks.count >= 2 {
                ForEach(Array(entry.trackedStocks.prefix(2))) { item in
                    stockRow(item)
                }
            } else if entry.trackedStocks.count == 1, let single = entry.trackedStocks.first {
                secondaryPhaseLineView(eval: eval, guidance: guidance)
                stockRow(single)
            } else {
                pureClockScheduleLineView(eval: eval)
                pureClockFooterView(eval: eval)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func rectangularHeader(eval: MarketEvaluation, guidance: PhaseGuidance) -> some View {
        HStack(spacing: 3) {
            Text("\(eval.shortCode)·\(guidance.phaseBadgeZh)")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(eval.calendarStale ? .orange : MarketTheme.statusColor(for: eval.status))
                .widgetAccentable()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .layoutPriority(1)

            if entry.showExchangeLocalTime && !eval.calendarStale {
                Text(
                    MarketFormatters.exchangeLocalClockString(
                        date: entry.date,
                        marketId: eval.marketId,
                        exchangeTimeZone: eval.timeZone
                    )
                )
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            }

            Spacer(minLength: 2)

            if eval.calendarStale {
                Text("待更新")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            } else if let target = guidance.nextEventDate ?? eval.primaryCountdownTarget {
                HStack(spacing: 2) {
                    Text(guidance.nextEventLabelZh)
                        .foregroundStyle(.secondary)
                    SafeCountdownText(
                        startDate: entry.date,
                        targetDate: target,
                        pausedFallbackText: MarketFormatters.timeString(
                            target,
                            mode: entry.config.displayTimezone,
                            exchangeTimeZone: eval.timeZone,
                            includeSeconds: false
                        ),
                        showSeconds: entry.config.showSeconds && target.timeIntervalSince(entry.date) <= 3600,
                        isLuminanceReduced: isLuminanceReduced
                    )
                }
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .layoutPriority(1)
            }
        }
    }

    @ViewBuilder
    private func stockRow(_ item: WatchlistSummaryEntry.ItemSummary) -> some View {
        let snap = validSnapshot(item.snapshot)
        HStack(spacing: 4) {
            Text(compactStockLabel(item.metadata))
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Spacer(minLength: 2)

            if let snap {
                let trend = trendValue(for: snap)
                let trendColor = MarketTheme.trendColor(for: trend, convention: entry.config.colorConvention)
                let changeText = MarketFormatters.changeDisplayString(
                    snapshot: snap,
                    isIndex: item.metadata.isIndex,
                    format: entry.changeFormat
                )

                if entry.config.showPrice && entry.changeFormat != .both {
                    Text(MarketFormatters.priceString(snap.price, isIndex: item.metadata.isIndex))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                HStack(spacing: 2) {
                    Text(MarketTheme.trendSymbol(for: trend))
                    Text(changeText)
                }
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(trendColor)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            } else {
                Text(entry.config.providerMode == .clockOnly ? "纯时钟" : "--")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func secondaryPhaseLineView(eval: MarketEvaluation, guidance: PhaseGuidance) -> some View {
        if eval.calendarStale {
            Text("日历覆盖至 \(eval.coverageEnd)")
                .font(.caption2)
                .foregroundStyle(.orange)
                .lineLimit(1)
        } else if let secLabel = guidance.secondaryEventLabelZh, let secDate = guidance.secondaryEventDate {
            let mode = entry.config.displayTimezone
            let timeText = MarketFormatters.timeString(secDate, mode: mode, exchangeTimeZone: eval.timeZone)
            let tzTag = MarketFormatters.timezoneLabel(mode: mode, exchangeTimeZone: eval.timeZone)
            HStack(spacing: 4) {
                Text("\(secLabel) \(timeText)")
                    .monospacedDigit()
                Spacer(minLength: 2)
                Text(tzTag)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        } else {
            Text(scheduleLine(eval))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func pureClockScheduleLineView(eval: MarketEvaluation) -> some View {
        if eval.calendarStale {
            Text("日历覆盖至 \(eval.coverageEnd)")
                .font(.caption2)
                .foregroundStyle(.orange)
                .lineLimit(1)
        } else {
            Text(pureClockScheduleText(eval))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    @ViewBuilder
    private func pureClockFooterView(eval: MarketEvaluation) -> some View {
        if let progress = eval.phaseProgress, eval.status.isTradingActive, !eval.calendarStale {
            HStack(spacing: 6) {
                ProgressView(value: min(max(progress, 0), 1))
                    .progressViewStyle(.linear)
                    .tint(MarketTheme.statusColor(for: eval.status))
                Text(pureClockFooterLabel(eval))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } else {
            HStack(spacing: 4) {
                Text(eval.specialReason ?? (eval.calendarStale ? "请更新日历" : eval.status.localizedTitleZh))
                    .foregroundStyle(eval.calendarStale ? .orange : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(MarketFormatters.timezoneLabel(mode: entry.config.displayTimezone, exchangeTimeZone: eval.timeZone))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .font(.system(size: 10))
        }
    }

    @ViewBuilder
    private func compactCountdownOrTime(eval: MarketEvaluation, guidance: PhaseGuidance) -> some View {
        if let target = guidance.nextEventDate ?? eval.primaryCountdownTarget {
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
            return "\(eval.phaseGuidance.nextEventLabelZh) \(t)"
        }
        return eval.specialReason ?? MarketFormatters.timezoneLabel(mode: mode, exchangeTimeZone: eval.timeZone)
    }

    private func pureClockScheduleText(_ eval: MarketEvaluation) -> String {
        let mode = entry.config.displayTimezone
        if let lunch = eval.daySessions.first(where: { $0.type == .lunchBreak }),
           let firstReg = eval.daySessions.first(where: { $0.type.isRegularSession }),
           let lastReg = eval.daySessions.last(where: { $0.type.isRegularSession }) {
            let s1 = MarketFormatters.timeString(firstReg.start, mode: mode, exchangeTimeZone: eval.timeZone)
            let l1 = MarketFormatters.timeString(lunch.start, mode: mode, exchangeTimeZone: eval.timeZone)
            let l2 = MarketFormatters.timeString(lunch.end, mode: mode, exchangeTimeZone: eval.timeZone)
            let e2 = MarketFormatters.timeString(lastReg.end, mode: mode, exchangeTimeZone: eval.timeZone)
            return "\(s1)-\(l1) · \(l2)-\(e2)"
        }
        if let firstReg = eval.daySessions.first(where: { $0.type.isRegularSession }),
           let lastReg = eval.daySessions.last(where: { $0.type.isRegularSession }) {
            let o = MarketFormatters.timeString(firstReg.start, mode: mode, exchangeTimeZone: eval.timeZone)
            let c = MarketFormatters.timeString(lastReg.end, mode: mode, exchangeTimeZone: eval.timeZone)
            if eval.marketId == .xnas && eval.daySessions.contains(where: { $0.type == .overnight }) {
                return "正盘 \(o)–\(c) · 含夜盘"
            }
            return "正盘 \(o)–\(c)"
        }
        if let nextOpen = eval.nextRegularOpen {
            let t = MarketFormatters.dateTimeShortString(nextOpen, mode: mode, exchangeTimeZone: eval.timeZone)
            return "下次开盘 \(t)"
        }
        return eval.specialReason ?? eval.status.localizedTitleZh
    }

    private func pureClockFooterLabel(_ eval: MarketEvaluation) -> String {
        if eval.earlyClose {
            return "提前收盘"
        }
        if eval.specialSchedule, let reason = eval.specialReason, !reason.isEmpty {
            return reason
        }
        return MarketFormatters.timezoneLabel(mode: entry.config.displayTimezone, exchangeTimeZone: eval.timeZone)
    }

    private func validSnapshot(_ snap: QuoteSnapshot?) -> QuoteSnapshot? {
        guard let snap,
              snap.quality != .unavailable,
              snap.price.isFinite,
              snap.price > 0 else {
            return nil
        }
        return snap
    }

    private func trendValue(for snap: QuoteSnapshot) -> Double? {
        (entry.changeFormat == .amount) ? (snap.change ?? snap.changePercent) : (snap.changePercent ?? snap.change)
    }

    private func compactStockLabel(_ meta: InstrumentMetadata) -> String {
        if !meta.isIndex && meta.marketId == .xnas {
            return meta.symbol
        }
        if meta.displayNameZh.count <= 4 {
            return meta.displayNameZh
        }
        return meta.symbol
    }
}
