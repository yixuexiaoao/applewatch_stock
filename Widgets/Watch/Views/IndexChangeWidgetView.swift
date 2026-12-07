import MarketCore
import MarketUI
import SwiftUI
import WidgetKit

/// Renders `IndexChangeWidget` across circular, rectangular (including Smart Stack), inline, and corner families.
@available(watchOS 10.0, *)
public struct IndexChangeWidgetView: View {
    @Environment(\.widgetFamily) private var family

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
        if let snap = validSnapshot {
            let trend = snap.changePercent ?? snap.change
            let color = MarketTheme.trendColor(for: trend, convention: entry.config.colorConvention)
            VStack(spacing: 1) {
                Text(compactTitle(meta))
                    .font(.system(size: 10, weight: .bold))
                    .lineLimit(1)
                Text(MarketTheme.trendSymbol(for: trend))
                    .font(.system(size: 9))
                    .foregroundStyle(color)
                    .widgetAccentable()
                Text(MarketFormatters.changePercentString(snap.changePercent))
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(color)
                    .minimumScaleFactor(0.65)
                    .lineLimit(1)
            }
        } else {
            VStack(spacing: 1) {
                Text(compactTitle(meta))
                    .font(.system(size: 10, weight: .bold))
                    .lineLimit(1)
                Text("--")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var cornerView: some View {
        let meta = entry.metadata
        Group {
            if let snap = validSnapshot {
                let trend = snap.changePercent ?? snap.change
                Text(MarketFormatters.changePercentString(snap.changePercent))
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(MarketTheme.trendColor(for: trend, convention: entry.config.colorConvention))
                    .widgetAccentable()
                    .minimumScaleFactor(0.7)
            } else {
                Text("--")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .widgetLabel {
            if let snap = validSnapshot {
                let priceText = MarketFormatters.priceString(snap.price, isIndex: meta.isIndex, hidden: !entry.config.showPrice)
                Text("\(meta.displayNameZh) \(priceText)")
            } else {
                Text("\(meta.displayNameZh) \(entry.evaluation.status.shortTitleZh)")
            }
        }
    }

    @ViewBuilder
    private var inlineView: some View {
        let meta = entry.metadata
        if let snap = validSnapshot {
            let trend = snap.changePercent ?? snap.change
            let symbol = MarketTheme.trendSymbol(for: trend)
            let pct = MarketFormatters.changePercentString(snap.changePercent)
            Text("\(meta.displayNameZh) \(symbol)\(pct)")
        } else {
            Text("\(meta.displayNameZh) \(entry.evaluation.status.shortTitleZh)")
        }
    }

    @ViewBuilder
    private var rectangularView: some View {
        let meta = entry.metadata
        let eval = entry.evaluation

        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(meta.displayNameZh)
                    .font(.headline.weight(.bold))
                    .lineLimit(1)
                Text(meta.marketId.shortCode)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                SessionStatusBadge(
                    status: eval.status,
                    compact: true,
                    calendarStale: eval.calendarStale
                )
            }

            if let snap = validSnapshot {
                let trend = snap.changePercent ?? snap.change
                let color = MarketTheme.trendColor(for: trend, convention: entry.config.colorConvention)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(
                        MarketFormatters.priceString(
                            snap.price,
                            isIndex: meta.isIndex,
                            hidden: !entry.config.showPrice
                        )
                    )
                    .font(.callout.weight(.bold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                    Spacer(minLength: 2)

                    Text("\(MarketTheme.trendSymbol(for: trend)) \(MarketFormatters.changePercentString(snap.changePercent))")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(color)
                        .widgetAccentable()
                        .lineLimit(1)
                }

                HStack(spacing: 4) {
                    Text(
                        "行情 " + MarketFormatters.timeString(
                            snap.sourceTimestamp,
                            mode: entry.config.displayTimezone,
                            exchangeTimeZone: eval.timeZone
                        )
                    )
                    .monospacedDigit()
                    Text("·")
                    Text(snap.quality.localizedLabelZh(delaySeconds: snap.delaySeconds))
                        .foregroundStyle(MarketTheme.qualityColor(for: snap.quality))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            } else {
                Text("-- · \(entry.config.providerMode == .clockOnly ? "纯时钟模式" : "暂无行情")")
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Text("\(meta.id.venueMIC):\(meta.symbol)")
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

    private func compactTitle(_ meta: InstrumentMetadata) -> String {
        if meta.symbol.count <= 5 {
            return meta.symbol
        }
        return String(meta.displayNameZh.prefix(4))
    }
}
