import MarketCore
import MarketUI
import SwiftUI
import WidgetKit

/// Renders `WatchlistSummaryWidget` across circular, rectangular (including Smart Stack), inline, and corner families.
@available(watchOS 10.0, *)
public struct WatchlistSummaryWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    public let entry: WatchlistSummaryEntry

    public init(entry: WatchlistSummaryEntry) {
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
        if let first = entry.items.first, let snap = validSnapshot(first.snapshot) {
            let trend = trendValue(for: snap)
            let color = MarketTheme.trendColor(for: trend, convention: entry.config.colorConvention)
            let compactFmt: ChangeDisplayFormat = (entry.changeFormat == .both) ? .percent : entry.changeFormat
            VStack(spacing: 1) {
                Text(compactSymbol(first.metadata))
                    .font(.system(size: 10, weight: .bold))
                    .lineLimit(1)
                Text(MarketTheme.trendSymbol(for: trend))
                    .font(.system(size: 9))
                    .foregroundStyle(color)
                    .widgetAccentable()
                Text(MarketFormatters.changeDisplayString(snapshot: snap, isIndex: first.metadata.isIndex, format: compactFmt))
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(color)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
            }
        } else {
            let activeCount = entry.relayEvaluations.filter { $0.status.isTradingActive }.count
            VStack(spacing: 1) {
                Text("自选")
                    .font(.system(size: 10, weight: .bold))
                    .widgetAccentable()
                Text("\(activeCount)/\(entry.relayEvaluations.count)")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                Text("开市")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var cornerView: some View {
        let activeCount = entry.relayEvaluations.filter { $0.status.isTradingActive }.count
        Group {
            if let first = entry.items.first, let snap = validSnapshot(first.snapshot) {
                let trend = trendValue(for: snap)
                let compactFmt: ChangeDisplayFormat = (entry.changeFormat == .both) ? .percent : entry.changeFormat
                Text(MarketFormatters.changeDisplayString(snapshot: snap, isIndex: first.metadata.isIndex, format: compactFmt))
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(MarketTheme.trendColor(for: trend, convention: entry.config.colorConvention))
                    .widgetAccentable()
                    .minimumScaleFactor(0.65)
            } else {
                Text("\(activeCount)开")
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .widgetAccentable()
            }
        }
        .widgetLabel {
            if let first = entry.items.first, validSnapshot(first.snapshot) != nil {
                Text("\(first.metadata.displayNameZh) · 交易中 \(activeCount)市")
            } else if let lead = entry.relayEvaluations.first {
                let localClock = MarketFormatters.exchangeLocalClockString(
                    date: entry.date,
                    marketId: lead.marketId,
                    exchangeTimeZone: lead.timeZone
                )
                Text("\(lead.shortCode)\(lead.phaseGuidance.phaseBadgeZh) \(localClock)")
            } else {
                Text("全球 \(activeCount)/\(entry.relayEvaluations.count) 交易中")
            }
        }
    }

    @ViewBuilder
    private var inlineView: some View {
        if let first = entry.items.first, let snap = validSnapshot(first.snapshot) {
            let trend = trendValue(for: snap)
            let changeStr = MarketFormatters.changeDisplayString(
                snapshot: snap,
                isIndex: first.metadata.isIndex,
                format: entry.changeFormat
            )
            Text("\(first.metadata.displayNameZh) \(MarketTheme.trendSymbol(for: trend))\(changeStr)")
        } else {
            let summary = entry.relayEvaluations.prefix(2).map { "\($0.shortCode)\($0.phaseGuidance.phaseBadgeZh)" }.joined(separator: " ")
            Text(summary.isEmpty ? "MarketWrist 自选" : summary)
        }
    }

    @ViewBuilder
    private var rectangularView: some View {
        VStack(alignment: .leading, spacing: 2) {
            relayHeaderBar

            let visibleItems = Array(entry.items.prefix(2))
            if visibleItems.isEmpty {
                Text("暂无自选标的")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(visibleItems) { item in
                    itemRow(item)
                }
            }

            footerLine
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var relayHeaderBar: some View {
        let previewEvals = Array(entry.relayEvaluations.prefix(2))
        return HStack(spacing: 6) {
            ForEach(previewEvals, id: \.marketId) { eval in
                HStack(spacing: 2) {
                    Text(eval.shortCode)
                        .fontWeight(.bold)
                        .widgetAccentable()
                    Text(eval.phaseGuidance.phaseBadgeZh)
                        .foregroundStyle(MarketTheme.statusColor(for: eval.status))
                }
                .font(.caption2)
                .lineLimit(1)
            }
            Spacer(minLength: 2)
            if entry.showExchangeLocalTime, let lead = previewEvals.first {
                Text(
                    MarketFormatters.exchangeLocalClockString(
                        date: entry.date,
                        marketId: lead.marketId,
                        exchangeTimeZone: lead.timeZone
                    )
                )
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func itemRow(_ item: WatchlistSummaryEntry.ItemSummary) -> some View {
        let snap = validSnapshot(item.snapshot)
        HStack(spacing: 4) {
            Text(item.metadata.displayNameZh)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Spacer(minLength: 2)

            if let snap {
                let trend = trendValue(for: snap)
                let color = MarketTheme.trendColor(for: trend, convention: entry.config.colorConvention)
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
                }
                Text("\(MarketTheme.trendSymbol(for: trend)) \(changeText)")
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            } else {
                Text(entry.config.providerMode == .clockOnly ? "纯时钟" : "--")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var footerLine: some View {
        if let latestSnap = entry.items.compactMap({ validSnapshot($0.snapshot) }).max(by: { $0.sourceTimestamp < $1.sourceTimestamp }) {
            let marketTZ = TimeZone(identifier: (latestSnap.instrumentID.marketId ?? .xnas).defaultTimezoneIdentifier) ?? .gmt
            let ts = MarketFormatters.timeString(
                latestSnap.sourceTimestamp,
                mode: entry.config.displayTimezone,
                exchangeTimeZone: marketTZ
            )
            HStack(spacing: 4) {
                Text("行情 \(ts)")
                    .monospacedDigit()
                Text("·")
                Text(latestSnap.quality.localizedLabelZh(delaySeconds: latestSnap.delaySeconds))
                    .foregroundStyle(MarketTheme.qualityColor(for: latestSnap.quality))
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        } else if let lead = entry.relayEvaluations.first,
                  let target = lead.phaseGuidance.nextEventDate,
                  !isLuminanceReduced {
            let rem = MarketFormatters.countdownString(from: entry.date, to: target, includeSeconds: false)
            Text("\(lead.shortCode) \(lead.phaseGuidance.nextEventLabelZh) \(rem)")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else {
            Text(entry.config.providerMode == .clockOnly ? "纯时钟模式 · 离线可用" : "点击查看自选详情")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func validSnapshot(_ snap: QuoteSnapshot?) -> QuoteSnapshot? {
        guard let snap, snap.quality != .unavailable, snap.price.isFinite, snap.price > 0 else {
            return nil
        }
        return snap
    }

    private func trendValue(for snap: QuoteSnapshot) -> Double? {
        (entry.changeFormat == .amount) ? (snap.change ?? snap.changePercent) : (snap.changePercent ?? snap.change)
    }

    private func compactSymbol(_ meta: InstrumentMetadata) -> String {
        if meta.symbol.count <= 5 {
            return meta.symbol
        }
        return String(meta.displayNameZh.prefix(4))
    }
}
