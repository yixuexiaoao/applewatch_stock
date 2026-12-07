import MarketCore
import MarketUI
import SwiftUI
import WidgetKit

/// Renders `IndexChangeWidget` across circular, rectangular (including Smart Stack), inline, and corner families.
@available(watchOS 10.0, *)
public struct IndexChangeWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    public let entry: IndexChangeEntry

    public init(entry: IndexChangeEntry) {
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
        let meta = entry.metadata
        let eval = entry.evaluation
        let statusColor = MarketTheme.statusColor(for: eval.status)
        if let snap = validSnapshot {
            let trend = trendValue(for: snap)
            let color = MarketTheme.trendColor(for: trend, convention: entry.config.colorConvention)
            let compactFmt: ChangeDisplayFormat = (entry.changeFormat == .both) ? .percent : entry.changeFormat
            Gauge(value: eval.ringProgress, in: 0.0...1.0) {
                Text(eval.marketId.singleCharTag)
                    .font(.system(size: 8.5, weight: .bold))
            } currentValueLabel: {
                VStack(spacing: -1) {
                    Text(compactTitle(meta))
                        .font(.system(size: 9, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                    Text(formattedChange(snap: snap, isIndex: meta.isIndex, format: compactFmt))
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(color)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                }
            }
            .gaugeStyle(.accessoryCircular)
            .tint(color)
            .widgetAccentable()
        } else {
            Gauge(value: eval.ringProgress, in: 0.0...1.0) {
                Text(eval.marketId.singleCharTag)
                    .font(.system(size: 8.5, weight: .bold))
            } currentValueLabel: {
                VStack(spacing: -1) {
                    Text(compactTitle(meta))
                        .font(.system(size: 9, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                    Text(eval.phaseGuidance.compactPhaseBadgeZh)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(statusColor)
                        .lineLimit(1)
                }
            }
            .gaugeStyle(.accessoryCircular)
            .tint(statusColor)
            .widgetAccentable()
        }
    }

    @ViewBuilder
    private var cornerView: some View {
        let meta = entry.metadata
        let eval = entry.evaluation
        let localHHmm = MarketFormatters.timeString(entry.date, mode: .exchange, exchangeTimeZone: eval.timeZone)
        Group {
            if let snap = validSnapshot {
                let trend = trendValue(for: snap)
                let compactFmt: ChangeDisplayFormat = (entry.changeFormat == .both) ? .percent : entry.changeFormat
                Text(formattedChange(snap: snap, isIndex: meta.isIndex, format: compactFmt))
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(MarketTheme.trendColor(for: trend, convention: entry.config.colorConvention))
                    .widgetAccentable()
                    .minimumScaleFactor(0.65)
            } else {
                Text(eval.phaseGuidance.compactPhaseBadgeZh)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(eval.status.isClosed ? .white.opacity(0.85) : MarketTheme.statusColor(for: eval.status))
            }
        }
        .widgetLabel {
            if let snap = validSnapshot {
                let priceText = MarketFormatters.priceString(snap.price, isIndex: meta.isIndex, hidden: !entry.config.showPrice)
                Text("\(compactTitle(meta)) \(priceText)")
            } else if entry.showExchangeLocalTime {
                Text("\(compactTitle(meta)) · \(localHHmm)")
            } else {
                Text("\(compactTitle(meta)) · \(eval.shortCode)")
            }
        }
    }

    @ViewBuilder
    private var inlineView: some View {
        let meta = entry.metadata
        let eval = entry.evaluation
        if let snap = validSnapshot {
            let trend = trendValue(for: snap)
            let symbol = MarketTheme.trendSymbol(for: trend)
            let compactFmt: ChangeDisplayFormat = (entry.changeFormat == .both) ? .percent : entry.changeFormat
            let changeStr = formattedChange(snap: snap, isIndex: meta.isIndex, format: compactFmt)
            Text("\(compactTitle(meta)) \(symbol)\(changeStr)")
        } else if entry.showExchangeLocalTime {
            let localHHmm = MarketFormatters.timeString(entry.date, mode: .exchange, exchangeTimeZone: eval.timeZone)
            Text("\(compactTitle(meta)) \(eval.phaseGuidance.phaseBadgeZh) \(localHHmm)")
        } else {
            Text("\(compactTitle(meta)) \(eval.phaseGuidance.phaseBadgeZh)")
        }
    }

    @ViewBuilder
    private var rectangularView: some View {
        let meta = entry.metadata
        let eval = entry.evaluation
        let guidance = eval.phaseGuidance

        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(meta.displayNameZh)
                    .font(.headline.weight(.bold))
                    .lineLimit(1)
                Text(eval.shortCode)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(eval.calendarStale ? "待更新" : guidance.phaseBadgeZh)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(eval.calendarStale ? .orange : MarketTheme.statusColor(for: eval.status))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        (eval.calendarStale ? Color.orange : MarketTheme.statusColor(for: eval.status)).opacity(0.16),
                        in: Capsule()
                    )
                    .lineLimit(1)
            }

            if let snap = validSnapshot {
                let trend = trendValue(for: snap)
                let color = MarketTheme.trendColor(for: trend, convention: entry.config.colorConvention)
                let changeText = formattedChange(snap: snap, isIndex: meta.isIndex, format: entry.changeFormat)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if entry.config.showPrice && entry.changeFormat != .both {
                        Text(
                            MarketFormatters.priceString(
                                snap.price,
                                isIndex: meta.isIndex,
                                hidden: false
                            )
                        )
                        .font(.callout.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    } else if !entry.config.showPrice {
                        Text("••••")
                            .font(.callout.weight(.bold).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 2)

                    Text("\(MarketTheme.trendSymbol(for: trend)) \(changeText)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(color)
                        .widgetAccentable()
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                }

                HStack(spacing: 4) {
                    if entry.showExchangeLocalTime && !isLuminanceReduced {
                        Text(
                            MarketFormatters.exchangeLocalClockString(
                                date: entry.date,
                                marketId: eval.marketId,
                                exchangeTimeZone: eval.timeZone
                            )
                        )
                        .monospacedDigit()
                        Text("·")
                    } else {
                        Text(
                            "行情 " + MarketFormatters.timeString(
                                snap.sourceTimestamp,
                                mode: entry.config.displayTimezone,
                                exchangeTimeZone: eval.timeZone
                            )
                        )
                        .monospacedDigit()
                        Text("·")
                    }
                    Text(snap.quality.localizedLabelZh(delaySeconds: snap.delaySeconds))
                        .foregroundStyle(MarketTheme.qualityColor(for: snap.quality))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            } else {
                HStack(spacing: 4) {
                    Text(entry.config.providerMode == .clockOnly ? "纯时钟模式" : "暂无行情")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                    if let target = guidance.nextEventDate {
                        Text("\(guidance.nextEventLabelZh) \(MarketFormatters.countdownString(from: entry.date, to: target, includeSeconds: false))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)

                HStack(spacing: 4) {
                    Text("\(meta.id.venueMIC):\(meta.symbol)")
                    if entry.showExchangeLocalTime {
                        Spacer(minLength: 2)
                        Text(
                            MarketFormatters.exchangeLocalClockString(
                                date: entry.date,
                                marketId: eval.marketId,
                                exchangeTimeZone: eval.timeZone
                            )
                        )
                        .monospacedDigit()
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var validSnapshot: QuoteSnapshot? {
        guard let snap = entry.snapshot,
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

    private func formattedChange(snap: QuoteSnapshot, isIndex: Bool, format: ChangeDisplayFormat) -> String {
        MarketFormatters.changeDisplayString(snapshot: snap, isIndex: isIndex, format: format)
    }

    private func compactTitle(_ meta: InstrumentMetadata) -> String {
        if meta.symbol.count <= 5 {
            return meta.symbol
        }
        return String(meta.displayNameZh.prefix(4))
    }
}
