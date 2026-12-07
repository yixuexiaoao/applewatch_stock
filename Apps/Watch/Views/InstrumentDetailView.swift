import MarketCore
import MarketUI
import SwiftUI

/// Detailed instrument page showing intraday sparkline, regular & extended session metrics,
/// high/low/volume, explicit quote timestamp/provider provenance, and watchlist membership toggle.
public struct InstrumentDetailView: View {
    @EnvironmentObject private var appState: WatchAppState

    public let instrumentID: InstrumentID

    public init(instrumentID: InstrumentID) {
        self.instrumentID = instrumentID
    }

    public var body: some View {
        let meta = appState.metadata(for: instrumentID)
        let snapshot = appState.snapshot(for: instrumentID)
        let series = appState.intradaySeries(for: instrumentID)
        let evaluation = appState.evaluation(for: meta.marketId)
        let marketTZ = evaluation?.timeZone ?? (TimeZone(identifier: meta.marketId.defaultTimezoneIdentifier) ?? .gmt)

        List {
            Section {
                headerBlock(meta: meta, snapshot: snapshot, evaluation: evaluation)
            }

            Section("日内走势") {
                IntradaySparklineView(
                    series: series,
                    convention: appState.config.colorConvention,
                    showBaseline: true,
                    height: 52
                )
                .padding(.vertical, 4)
            }

            if let snapshot, let extPrice = snapshot.extendedPrice, extPrice.isFinite, extPrice > 0 {
                Section("延长时段") {
                    extendedHoursBlock(snapshot: snapshot, isIndex: meta.isIndex)
                }
            }

            Section("盘口与基础数据") {
                if let snapshot, snapshot.quality != .unavailable {
                    metricRow(
                        title: "昨收",
                        value: MarketFormatters.priceString(
                            snapshot.previousRegularClose,
                            isIndex: meta.isIndex,
                            hidden: !appState.config.showPrice
                        )
                    )
                    metricRow(
                        title: "涨跌点",
                        value: MarketFormatters.signedDeltaString(snapshot.change, isIndex: meta.isIndex),
                        valueColor: MarketTheme.trendColor(for: snapshot.change, convention: appState.config.colorConvention)
                    )
                    metricRow(
                        title: "涨跌幅",
                        value: MarketFormatters.changePercentString(snapshot.changePercent),
                        valueColor: MarketTheme.trendColor(for: snapshot.changePercent, convention: appState.config.colorConvention)
                    )
                    metricRow(
                        title: "当日最高",
                        value: MarketFormatters.priceString(
                            snapshot.dayHigh,
                            isIndex: meta.isIndex,
                            hidden: !appState.config.showPrice
                        )
                    )
                    metricRow(
                        title: "当日最低",
                        value: MarketFormatters.priceString(
                            snapshot.dayLow,
                            isIndex: meta.isIndex,
                            hidden: !appState.config.showPrice
                        )
                    )
                    metricRow(title: "成交量", value: formatVolume(snapshot.volume))
                } else {
                    Text(appState.config.providerMode == .clockOnly ? "当前为纯时钟模式，仅展示市场状态" : "暂无可信行情快照")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Section("数据来源与时效") {
                if let snapshot {
                    metricRow(
                        title: "行情质量",
                        value: snapshot.quality.localizedLabelZh(delaySeconds: snapshot.delaySeconds),
                        valueColor: MarketTheme.qualityColor(for: snapshot.quality)
                    )
                    metricRow(title: "数据来源", value: snapshot.provider)
                    metricRow(title: "所属时段", value: snapshot.session.localizedTitleZh)
                    metricRow(
                        title: "行情时间",
                        value: MarketFormatters.dateTimeShortString(
                            snapshot.sourceTimestamp,
                            mode: appState.config.displayTimezone,
                            exchangeTimeZone: marketTZ
                        )
                    )
                } else {
                    metricRow(title: "数据模式", value: providerLabel(appState.config.providerMode))
                }

                if appState.config.providerMode != .clockOnly {
                    Button {
                        Task {
                            await appState.refreshQuotesManually(forFocusInstrument: instrumentID)
                        }
                    } label: {
                        HStack {
                            Text("刷新当前标的")
                            Spacer()
                            if appState.isRefreshingQuotes {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(meta.symbol)
        .onAppear {
            appState.setActiveDetailInstrument(instrumentID)
        }
        .onDisappear {
            appState.setActiveDetailInstrument(nil)
        }
    }

    @ViewBuilder
    private func headerBlock(
        meta: InstrumentMetadata,
        snapshot: QuoteSnapshot?,
        evaluation: MarketEvaluation?
    ) -> some View {
        let inWatchlist = appState.isInWatchlist(instrumentID)

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(meta.displayNameZh)
                        .font(.headline)
                        .lineLimit(2)
                    Text(meta.id.rawValue)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button {
                    appState.toggleWatchlist(instrumentID)
                } label: {
                    Image(systemName: inWatchlist ? "star.fill" : "star")
                        .foregroundStyle(inWatchlist ? .yellow : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(inWatchlist ? "移出自选" : "加入自选")
            }

            if let evaluation {
                SessionStatusBadge(
                    status: evaluation.status,
                    compact: true,
                    calendarStale: evaluation.calendarStale
                )
            }

            if !appState.config.showPrice {
                Text("•••• \(meta.isIndex ? "点" : meta.currency)")
                    .font(.title3.weight(.bold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            PriceChangeView(
                snapshot: snapshot,
                isIndex: meta.isIndex,
                convention: appState.config.colorConvention,
                showPrice: appState.config.showPrice,
                compact: false
            )
        }
    }

    @ViewBuilder
    private func extendedHoursBlock(snapshot: QuoteSnapshot, isIndex: Bool) -> some View {
        let basis = snapshot.extendedBasisLabel ?? "相对最近常规收盘"
        let trendValue = snapshot.extendedChangePercent ?? snapshot.extendedChange
        let color = MarketTheme.trendColor(for: trendValue, convention: appState.config.colorConvention)

        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(snapshot.session.isTradingSession ? snapshot.session.localizedTitleZh : "盘前/盘后")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.blue)
                Spacer()
                Text(basis)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Text(
                    MarketFormatters.priceString(
                        snapshot.extendedPrice,
                        isIndex: isIndex,
                        hidden: !appState.config.showPrice
                    )
                )
                .font(.callout.weight(.semibold).monospacedDigit())

                Spacer()

                Text("\(MarketTheme.trendSymbol(for: trendValue)) \(MarketFormatters.changePercentString(snapshot.extendedChangePercent))")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(color)
            }

            Text("注：延长时段价格不替代常规收盘价")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }

    private func metricRow(title: String, value: String, valueColor: Color = .primary) -> some View {
        HStack {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value)
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private func formatVolume(_ volume: Double?) -> String {
        guard let volume, volume.isFinite, volume >= 0 else { return "--" }
        if volume >= 100_000_000 {
            return String(format: "%.2f亿", volume / 100_000_000.0)
        }
        if volume >= 10_000 {
            return String(format: "%.1f万", volume / 10_000.0)
        }
        return String(format: "%.0f", volume)
    }

    private func providerLabel(_ mode: ProviderMode) -> String {
        switch mode {
        case .clockOnly: return "纯时钟模式"
        case .demoPreview: return "演示预览"
        case .serverBridge: return "自建服务端"
        case .twelveData: return "Twelve Data"
        case .finnhub: return "Finnhub"
        }
    }
}
