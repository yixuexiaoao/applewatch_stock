import MarketCore
import MarketUI
import SwiftUI
import WidgetKit

/// Renders `MarketClockQuickWidget`, `MarketSplitDashboardWidget`, and `MarketCountdownWidget`
/// across circular, rectangular (including Smart Stack), inline, and corner families with
/// zero duplicate timestamps and 4 selectable visual styles.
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

    // MARK: - Circular Complication (Native Phase Ring Gauge)

    @ViewBuilder
    private var circularView: some View {
        let eval = entry.evaluation
        let guidance = eval.phaseGuidance
        let statusColor = eval.calendarStale ? Color.orange : MarketTheme.statusColor(for: eval.status)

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
                  entry.layoutStyle != .ringStocks,
                  let item = entry.trackedStocks.first,
                  let snap = validSnapshot(item.snapshot) {
            let trend = trendValue(for: snap)
            let trendColor = MarketTheme.trendColor(for: trend, convention: entry.config.colorConvention)
            let compactFmt: ChangeDisplayFormat = (entry.changeFormat == .both) ? .percent : entry.changeFormat
            let changeText = MarketFormatters.changeDisplayString(
                snapshot: snap,
                isIndex: item.metadata.isIndex,
                format: compactFmt
            )
            Gauge(value: eval.ringProgress, in: 0.0...1.0) {
                Text(eval.marketId.singleCharTag)
                    .font(.system(size: 9, weight: .bold))
            } currentValueLabel: {
                VStack(spacing: -1) {
                    Text(compactStockLabel(item.metadata))
                        .font(.system(size: 9, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                    Text(changeText)
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(trendColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            .gaugeStyle(.accessoryCircular)
            .tint(trendColor)
            .widgetAccentable()
        } else {
            let remaining = ultraCompactRemainingString(eval: eval, guidance: guidance)

            Gauge(value: eval.ringProgress, in: 0.0...1.0) {
                Text(eval.marketId.singleCharTag)
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(brightCornerAccent(for: eval))
            } currentValueLabel: {
                VStack(spacing: -1) {
                    Text(guidance.compactPhaseBadgeZh)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(statusColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(remaining)
                        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .gaugeStyle(.accessoryCircular)
            .tint(statusColor)
            .widgetAccentable()
        }
    }

    // MARK: - Corner Complication (Zero Duplicate Time, Zero "04..." Truncation, Crisp OLED Contrast)

    @ViewBuilder
    private var cornerView: some View {
        let eval = entry.evaluation
        let guidance = eval.phaseGuidance
        let statusColor = eval.calendarStale ? Color.orange : MarketTheme.statusColor(for: eval.status)
        let cornerAccent = brightCornerAccent(for: eval)
        let localHHmm = exchangeHHmm(eval: eval)
        let ultraRemaining = ultraCompactRemainingString(eval: eval, guidance: guidance)
        let compactBadge = guidance.compactPhaseBadgeZh

        VStack(spacing: -1) {
            if eval.calendarStale {
                Text(eval.marketId.singleCharTag)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.orange)
                    .widgetAccentable()
                Text("--:--")
                    .font(.system(size: 11).monospacedDigit())
            } else if entry.showExchangeLocalTime {
                Text(eval.marketId.singleCharTag)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(cornerAccent)
                    .widgetAccentable()
                    .lineLimit(1)
                Text(localHHmm)
                    .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            } else {
                Text(eval.shortCode)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(cornerAccent)
                    .widgetAccentable()
                    .lineLimit(1)
                Text(ultraRemaining)
                    .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }
        }
        .widgetLabel {
            if eval.calendarStale {
                Text("日历待更新")
            } else if guidance.nextEventDate != nil,
                      (entry.layoutStyle == .ringStocks || entry.layoutStyle == .timelineBar) {
                Gauge(value: eval.ringProgress, in: 0.0...1.0) {
                    Text(eval.shortCode)
                } currentValueLabel: {
                    Text(ultraRemaining)
                } minimumValueLabel: {
                    Text(compactBadge)
                } maximumValueLabel: {
                    Text(ultraRemaining)
                }
                .tint(statusColor)
            } else if guidance.nextEventDate != nil {
                Text("\(compactBadge)·\(guidance.nextEventLabelZh)\(ultraRemaining)")
            } else {
                Text("\(eval.shortCode)·\(compactBadge)")
            }
        }
    }

    // MARK: - Inline Complication (Concise <= 15 Visual Chars, Never Truncates)

    @ViewBuilder
    private var inlineView: some View {
        let eval = entry.evaluation
        let guidance = eval.phaseGuidance

        if eval.calendarStale {
            Text("\(eval.shortCode) 日历待更新")
        } else {
            let remaining = compactRemainingString(eval: eval, guidance: guidance)
            if entry.showExchangeLocalTime {
                let localHHmm = exchangeHHmm(eval: eval)
                if guidance.nextEventDate != nil {
                    Text("\(eval.marketId.singleCharTag)\(guidance.phaseBadgeZh) \(localHHmm) \(guidance.nextEventLabelZh)\(remaining)")
                } else {
                    Text("\(eval.shortCode)\(guidance.phaseBadgeZh) \(localHHmm)")
                }
            } else if let first = entry.trackedStocks.first, let snap = validSnapshot(first.snapshot) {
                let compactFmt: ChangeDisplayFormat = (entry.changeFormat == .both) ? .percent : entry.changeFormat
                let chg = MarketFormatters.changeDisplayString(
                    snapshot: snap,
                    isIndex: first.metadata.isIndex,
                    format: compactFmt
                )
                Text("\(eval.marketId.singleCharTag)\(guidance.phaseBadgeZh)\(remaining) \(compactStockLabel(first.metadata))\(chg)")
            } else if guidance.nextEventDate != nil {
                Text("\(eval.shortCode)\(guidance.phaseBadgeZh) \(guidance.nextEventLabelZh)\(remaining)")
            } else {
                Text("\(eval.shortCode) \(guidance.phaseBadgeZh)")
            }
        }
    }

    // MARK: - Rectangular Complication (4 Selectable Zero-Truncation Layouts)

    @ViewBuilder
    private var rectangularView: some View {
        let eval = entry.evaluation
        let guidance = eval.phaseGuidance

        if eval.calendarStale {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(eval.shortCode)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.orange)
                    Text("日历待更新")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                Text("覆盖至 \(eval.coverageEnd)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            switch entry.layoutStyle {
            case .ringStocks:
                ringStocksRectangular(eval: eval, guidance: guidance)
            case .splitClockStocks:
                splitClockStocksRectangular(eval: eval, guidance: guidance)
            case .timelineBar:
                timelineBarRectangular(eval: eval, guidance: guidance)
            case .classicCompact:
                classicCompactRectangular(eval: eval, guidance: guidance)
            }
        }
    }

    /// Style 1 (Default): Left circular phase ring (phase + remaining + market badge) + right live time, end time & 0–2 stocks.
    @ViewBuilder
    private func ringStocksRectangular(eval: MarketEvaluation, guidance: PhaseGuidance) -> some View {
        let statusColor = MarketTheme.statusColor(for: eval.status)
        let localHHmm = exchangeHHmm(eval: eval)
        let endHHmm = targetClockHHmm(eval: eval, guidance: guidance)
        let remaining = compactRemainingString(eval: eval, guidance: guidance)
        let ultraRemaining = ultraCompactRemainingString(eval: eval, guidance: guidance)

        HStack(alignment: .center, spacing: 7) {
            Gauge(value: eval.ringProgress, in: 0.0...1.0) {
                Text(eval.marketId.singleCharTag)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(brightCornerAccent(for: eval))
            } currentValueLabel: {
                VStack(spacing: -1) {
                    Text(guidance.compactPhaseBadgeZh)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(statusColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                    Text(ultraRemaining)
                        .font(.system(size: 8.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .gaugeStyle(.accessoryCircular)
            .tint(statusColor)
            .widgetAccentable()
            .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if entry.showExchangeLocalTime {
                        Text(localHHmm)
                            .font(.system(size: 13.5, weight: .bold, design: .rounded).monospacedDigit())
                            .lineLimit(1)
                        if let endHHmm {
                            Text("→\(endHHmm)")
                                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .foregroundStyle(statusColor)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        } else {
                            Text(eval.shortCode)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(statusColor)
                                .lineLimit(1)
                        }
                    } else {
                        Text(eval.shortCode)
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(statusColor)
                            .lineLimit(1)
                        if let endHHmm {
                            Text("→\(endHHmm)")
                                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }

                if shouldRenderStockRows {
                    if entry.trackedStocks.count >= 2 {
                        ForEach(Array(entry.trackedStocks.prefix(2))) { item in
                            compactStockRow(item)
                        }
                    } else if let single = entry.trackedStocks.first {
                        Text("\(guidance.nextEventLabelZh) \(remaining)")
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        compactStockRow(single)
                    }
                } else {
                    Text("\(eval.shortCode)·\(guidance.nextEventLabelZh)\(remaining)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                    Text(compactScheduleHint(eval: eval, guidance: guidance))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Style 2: Left digital time + market phase + countdown; right 1–2 tracked stocks (or schedule).
    @ViewBuilder
    private func splitClockStocksRectangular(eval: MarketEvaluation, guidance: PhaseGuidance) -> some View {
        let statusColor = MarketTheme.statusColor(for: eval.status)
        let localHHmm = exchangeHHmm(eval: eval)
        let endHHmm = targetClockHHmm(eval: eval, guidance: guidance)
        let remaining = compactRemainingString(eval: eval, guidance: guidance)

        HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.showExchangeLocalTime ? localHHmm : remaining)
                    .font(.system(size: 16, weight: .bold, design: .rounded).monospacedDigit())
                    .widgetAccentable()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                Text("\(eval.marketId.singleCharTag)·\(guidance.phaseBadgeZh)")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(statusColor)
                    .lineLimit(1)

                Text("\(guidance.nextEventLabelZh)\(remaining)")
                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            .frame(width: 58, alignment: .leading)

            Rectangle()
                .fill(Color.secondary.opacity(0.32))
                .frame(width: 1)
                .padding(.vertical, 3)

            VStack(alignment: .leading, spacing: 2) {
                if shouldRenderStockRows {
                    ForEach(Array(entry.trackedStocks.prefix(2))) { item in
                        compactStockRow(item)
                    }
                    if entry.trackedStocks.count == 1, let endHHmm {
                        Text("→\(endHHmm) \(nextBoundaryShortTitle(guidance: guidance))")
                            .font(.system(size: 9.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else {
                    if let endHHmm {
                        Text("→\(endHHmm) \(nextBoundaryShortTitle(guidance: guidance))")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    Text(compactScheduleHint(eval: eval, guidance: guidance))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                    Text(MarketFormatters.marketTimeZoneShortName(for: eval.marketId, timeZone: eval.timeZone) + "时间")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Style 3: Full-width linear progress bar with crisp single-instance time and compact stock/schedule strip.
    @ViewBuilder
    private func timelineBarRectangular(eval: MarketEvaluation, guidance: PhaseGuidance) -> some View {
        let statusColor = MarketTheme.statusColor(for: eval.status)
        let localHHmm = exchangeHHmm(eval: eval)
        let endHHmm = targetClockHHmm(eval: eval, guidance: guidance)
        let remaining = compactRemainingString(eval: eval, guidance: guidance)

        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text("\(eval.shortCode)·\(guidance.phaseBadgeZh)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(statusColor)
                    .widgetAccentable()
                    .lineLimit(1)
                Spacer(minLength: 4)
                if entry.showExchangeLocalTime {
                    Text(localHHmm)
                        .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                        .lineLimit(1)
                } else if let endHHmm {
                    Text("→\(endHHmm)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            HStack(spacing: 5) {
                ProgressView(value: eval.ringProgress, total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(statusColor)
                Text("\(guidance.nextEventLabelZh)\(remaining)")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .layoutPriority(1)
            }

            if shouldRenderStockRows {
                inlineStockStrip(items: Array(entry.trackedStocks.prefix(2)))
            } else {
                HStack(spacing: 4) {
                    if let endHHmm {
                        Text("切段 \(endHHmm)")
                            .monospacedDigit()
                        Text("·")
                    }
                    Text(compactScheduleHint(eval: eval, guidance: guidance))
                        .monospacedDigit()
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Style 4: Refined classic compact rows with zero duplicate market/time labels and zero truncation.
    @ViewBuilder
    private func classicCompactRectangular(eval: MarketEvaluation, guidance: PhaseGuidance) -> some View {
        let statusColor = MarketTheme.statusColor(for: eval.status)
        let localHHmm = exchangeHHmm(eval: eval)
        let remaining = compactRemainingString(eval: eval, guidance: guidance)

        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text("\(eval.shortCode)·\(guidance.phaseBadgeZh)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(statusColor)
                    .widgetAccentable()
                    .lineLimit(1)
                    .layoutPriority(1)

                if entry.showExchangeLocalTime {
                    Text(localHHmm)
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 2)

                if let target = guidance.nextEventDate ?? eval.primaryCountdownTarget {
                    SafeCountdownText(
                        startDate: entry.date,
                        targetDate: target,
                        pausedFallbackText: remaining,
                        showSeconds: entry.config.showSeconds && target.timeIntervalSince(entry.date) <= 3600,
                        isLuminanceReduced: isLuminanceReduced
                    )
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                }
            }

            if shouldRenderStockRows {
                if entry.trackedStocks.count >= 2 {
                    ForEach(Array(entry.trackedStocks.prefix(2))) { item in
                        compactStockRow(item)
                    }
                } else if let single = entry.trackedStocks.first {
                    Text("\(guidance.nextEventLabelZh) \(remaining) · \(compactScheduleHint(eval: eval, guidance: guidance))")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                    compactStockRow(single)
                }
            } else {
                Text("\(guidance.nextEventLabelZh) \(remaining)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                Text(compactScheduleHint(eval: eval, guidance: guidance))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Reusable Subviews

    @ViewBuilder
    private func compactStockRow(_ item: WatchlistSummaryEntry.ItemSummary) -> some View {
        let snap = validSnapshot(item.snapshot)
        HStack(spacing: 3) {
            Text(compactStockLabel(item.metadata))
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.78)

            Spacer(minLength: 2)

            if let snap {
                let trend = trendValue(for: snap)
                let trendColor = MarketTheme.trendColor(for: trend, convention: entry.config.colorConvention)
                let effectiveFormat: ChangeDisplayFormat = (entry.changeFormat == .both) ? .percent : entry.changeFormat
                let changeText = MarketFormatters.changeDisplayString(
                    snapshot: snap,
                    isIndex: item.metadata.isIndex,
                    format: effectiveFormat
                )

                Text("\(MarketTheme.trendSymbol(for: trend))\(changeText)")
                    .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(trendColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            } else {
                Text("--")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func inlineStockStrip(items: [WatchlistSummaryEntry.ItemSummary]) -> some View {
        HStack(spacing: 6) {
            ForEach(items) { item in
                let snap = validSnapshot(item.snapshot)
                HStack(spacing: 2) {
                    Text(compactStockLabel(item.metadata))
                        .fontWeight(.semibold)
                    if let snap {
                        let trend = trendValue(for: snap)
                        let color = MarketTheme.trendColor(for: trend, convention: entry.config.colorConvention)
                        let compactFmt: ChangeDisplayFormat = (entry.changeFormat == .both) ? .percent : entry.changeFormat
                        Text(
                            MarketFormatters.changeDisplayString(
                                snapshot: snap,
                                isIndex: item.metadata.isIndex,
                                format: compactFmt
                            )
                        )
                        .fontWeight(.bold)
                        .foregroundStyle(color)
                    } else {
                        Text("--")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 10).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Formatting & Display Helpers

    private var shouldRenderStockRows: Bool {
        guard !entry.trackedStocks.isEmpty else { return false }
        if entry.config.providerMode != .clockOnly {
            return true
        }
        return entry.trackedStocks.contains { validSnapshot($0.snapshot) != nil }
    }

    private func exchangeHHmm(eval: MarketEvaluation) -> String {
        MarketFormatters.timeString(
            entry.date,
            mode: .exchange,
            exchangeTimeZone: eval.timeZone,
            includeSeconds: false
        )
    }

    private func targetClockHHmm(eval: MarketEvaluation, guidance: PhaseGuidance) -> String? {
        guard let target = guidance.nextEventDate ?? eval.primaryCountdownTarget else {
            return nil
        }
        return MarketFormatters.timeString(
            target,
            mode: entry.showExchangeLocalTime ? .exchange : entry.config.displayTimezone,
            exchangeTimeZone: eval.timeZone,
            includeSeconds: false
        )
    }

    private func compactRemainingString(eval: MarketEvaluation, guidance: PhaseGuidance) -> String {
        guard let target = guidance.nextEventDate ?? eval.primaryCountdownTarget else {
            return "--"
        }
        return MarketFormatters.compactCountdownString(from: entry.date, to: target)
    }

    private func ultraCompactRemainingString(eval: MarketEvaluation, guidance: PhaseGuidance) -> String {
        guard let target = guidance.nextEventDate ?? eval.primaryCountdownTarget else {
            return "--"
        }
        return MarketFormatters.ultraCompactCountdownString(from: entry.date, to: target)
    }

    private func brightCornerAccent(for eval: MarketEvaluation) -> Color {
        if eval.calendarStale {
            return .orange
        }
        if eval.status.isClosed {
            return .white.opacity(0.85)
        }
        return MarketTheme.statusColor(for: eval.status)
    }

    private func nextBoundaryShortTitle(guidance: PhaseGuidance) -> String {
        let label = guidance.nextEventLabelZh
        if label.hasPrefix("距") && label.count > 1 {
            return String(label.dropFirst())
        }
        return label
    }

    private func compactScheduleHint(eval: MarketEvaluation, guidance: PhaseGuidance) -> String {
        let mode: TimezoneDisplayMode = entry.showExchangeLocalTime ? .exchange : entry.config.displayTimezone
        if let secLabel = guidance.secondaryEventLabelZh, let secDate = guidance.secondaryEventDate {
            let t = MarketFormatters.timeString(secDate, mode: mode, exchangeTimeZone: eval.timeZone)
            return "\(secLabel) \(t)"
        }
        if let firstReg = eval.daySessions.first(where: { $0.type.isRegularSession }),
           let lastReg = eval.daySessions.last(where: { $0.type.isRegularSession }) {
            let o = MarketFormatters.timeString(firstReg.start, mode: mode, exchangeTimeZone: eval.timeZone)
            let c = MarketFormatters.timeString(lastReg.end, mode: mode, exchangeTimeZone: eval.timeZone)
            return "正盘 \(o)–\(c)"
        }
        if let nextOpen = eval.nextRegularOpen {
            let t = MarketFormatters.dateTimeShortString(nextOpen, mode: mode, exchangeTimeZone: eval.timeZone)
            return "开盘 \(t)"
        }
        return eval.specialReason ?? eval.status.localizedTitleZh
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
