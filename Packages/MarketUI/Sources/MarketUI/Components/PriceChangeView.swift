import MarketCore
import SwiftUI

/// Colorblind-safe price and delta display combining color polarity, `▲/▼` markers, and `+/-` signs.
/// Never fabricates placeholder numbers when quote data is missing or `.unavailable`.
public struct PriceChangeView: View {
    private let snapshot: QuoteSnapshot?
    private let isIndex: Bool
    private let convention: ColorConvention
    private let showPrice: Bool
    private let compact: Bool
    private let changeFormat: ChangeDisplayFormat

    public init(
        snapshot: QuoteSnapshot?,
        isIndex: Bool = false,
        convention: ColorConvention,
        showPrice: Bool = true,
        compact: Bool = false,
        changeFormat: ChangeDisplayFormat = .percent
    ) {
        self.snapshot = snapshot
        self.isIndex = isIndex
        self.convention = convention
        self.showPrice = showPrice
        self.compact = compact
        self.changeFormat = changeFormat
    }

    public var body: some View {
        if let validSnapshot {
            validView(for: validSnapshot)
        } else {
            unavailableView
        }
    }

    private var validSnapshot: QuoteSnapshot? {
        guard let snapshot,
              snapshot.quality != .unavailable,
              snapshot.price.isFinite,
              snapshot.price > 0 else {
            return nil
        }
        return snapshot
    }

    @ViewBuilder
    private func validView(for item: QuoteSnapshot) -> some View {
        let trendValue = (changeFormat == .amount) ? (item.change ?? item.changePercent) : (item.changePercent ?? item.change)
        let trendColor = MarketTheme.trendColor(for: trendValue, convention: convention)
        let symbol = MarketTheme.trendSymbol(for: trendValue)
        let priceText = MarketFormatters.priceString(item.price, isIndex: isIndex, hidden: false)
        let percentText = MarketFormatters.changePercentString(item.changePercent)
        let deltaText = MarketFormatters.signedDeltaString(item.change, isIndex: isIndex)
        let formattedChangeText = MarketFormatters.changeDisplayString(
            snapshot: item,
            isIndex: isIndex,
            format: changeFormat
        )
        let qualityText = item.quality.localizedLabelZh(delaySeconds: item.delaySeconds)

        if compact {
            VStack(alignment: .trailing, spacing: 2) {
                if showPrice {
                    Text(priceText)
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                HStack(spacing: 3) {
                    Text(symbol)
                    Text(formattedChangeText)
                }
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(trendColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilitySummary(
                priceText: showPrice ? priceText : nil,
                deltaText: deltaText,
                percentText: percentText,
                qualityText: qualityText
            ))
        } else {
            VStack(alignment: .leading, spacing: 4) {
                if showPrice {
                    Text(priceText)
                        .font(.title2.weight(.bold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                HStack(spacing: 6) {
                    HStack(spacing: 3) {
                        Text(symbol)
                        switch changeFormat {
                        case .percent, .both:
                            if item.change != nil {
                                Text(deltaText)
                                Text("(\(percentText))")
                            } else {
                                Text(percentText)
                            }
                        case .amount:
                            Text(formattedChangeText)
                        }
                    }
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(trendColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                    Text(qualityText)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(MarketTheme.qualityColor(for: item.quality))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            MarketTheme.qualityColor(for: item.quality).opacity(0.14),
                            in: Capsule()
                        )
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilitySummary(
                priceText: showPrice ? priceText : nil,
                deltaText: deltaText,
                percentText: percentText,
                qualityText: qualityText
            ))
        }
    }

    private var unavailableView: some View {
        VStack(alignment: compact ? .trailing : .leading, spacing: 2) {
            if showPrice {
                Text("--")
                    .font(compact ? .callout.weight(.semibold).monospacedDigit() : .title2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 3) {
                Text("—")
                Text("--")
                if !compact {
                    Text(QuoteQuality.unavailable.localizedLabelZh())
                }
            }
            .font(compact ? .caption.monospacedDigit() : .subheadline.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)

            if compact {
                Text(QuoteQuality.unavailable.localizedLabelZh())
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("暂无行情")
    }

    private func accessibilitySummary(
        priceText: String?,
        deltaText: String,
        percentText: String,
        qualityText: String
    ) -> String {
        var parts: [String] = []
        if let priceText {
            parts.append("现价 \(priceText)")
        }
        if deltaText != "--" {
            parts.append("涨跌 \(deltaText)")
        }
        parts.append("涨跌幅 \(percentText)")
        parts.append(qualityText)
        return parts.joined(separator: "，")
    }
}
