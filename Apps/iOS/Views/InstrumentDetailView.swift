import MarketCore
import MarketUI
import SwiftUI

struct InstrumentDetailView: View {
    @EnvironmentObject private var appState: CompanionAppState
    let instrumentID: InstrumentID

    private var metadata: InstrumentMetadata {
        appState.metadata(for: instrumentID)
    }

    private var evaluation: MarketEvaluation? {
        appState.evaluations[metadata.marketId]
    }

    private var snapshot: QuoteSnapshot? {
        appState.snapshots[instrumentID]
    }

    private var intradaySeries: IntradaySeries? {
        appState.intradayByID[instrumentID]
    }

    private var isInWatchlist: Bool {
        appState.config.watchlist.contains(instrumentID)
    }

    private var isTrackedIndex: Bool {
        appState.config.indexList.contains(instrumentID)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                headerCard
                quoteOverviewCard
                intradayCard
                keyMetricsCard
                extendedHoursCard
                provenanceCard
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(metadata.displayNameZh)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    if metadata.isIndex {
                        appState.toggleIndexTracked(metadata)
                    } else if isInWatchlist {
                        appState.removeWatchlistInstrument(instrumentID)
                    } else {
                        appState.addWatchlistInstrument(metadata)
                    }
                } label: {
                    let active = metadata.isIndex ? isTrackedIndex : isInWatchlist
                    Image(systemName: active ? "star.fill" : "star")
                        .foregroundStyle(active ? .yellow : .secondary)
                }
                .accessibilityLabel(metadata.isIndex ? "切换跟踪指数" : "切换自选股")
            }
        }
        .task(id: instrumentID) {
            await appState.loadIntraday(for: instrumentID)
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(metadata.displayNameZh)
                        .font(.title3.bold())
                    Text(metadata.displayNameEn)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let eval = evaluation {
                    SessionStatusBadge(status: eval.status, compact: false, calendarStale: eval.calendarStale)
                }
            }

            HStack(spacing: 8) {
                tagPill(metadata.id.rawValue, color: .accentColor)
                tagPill(metadata.marketId.shortCode, color: .secondary)
                tagPill(metadata.isIndex ? "指数" : metadata.id.type.rawValue, color: .indigo)
                tagPill(metadata.currency, color: .teal)
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var quoteOverviewCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("当前行情")
                    .font(.headline)
                Spacer()
                Button {
                    Task {
                        await appState.manualRefreshQuotes()
                        await appState.loadIntraday(for: instrumentID)
                    }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.medium))
                }
                .disabled(appState.config.providerMode == .clockOnly || appState.isRefreshingQuotes)
            }

            if appState.config.showPrice {
                PriceChangeView(
                    snapshot: snapshot,
                    isIndex: metadata.isIndex,
                    convention: appState.config.colorConvention,
                    showPrice: true,
                    compact: false
                )
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("••••")
                        .font(.title2.bold().monospacedDigit())
                    PriceChangeView(
                        snapshot: snapshot,
                        isIndex: metadata.isIndex,
                        convention: appState.config.colorConvention,
                        showPrice: false,
                        compact: false
                    )
                }
            }

            if appState.config.providerMode == .clockOnly {
                Text("当前处于纯时钟模式（CLOCK_ONLY），不请求外部实时价格，仅展示离线日历状态。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var intradayCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("日内走势")
                    .font(.headline)
                Spacer()
                if let series = intradaySeries {
                    Text("\(series.points.count) 点 · \(series.quality.localizedLabelZh(delaySeconds: series.delaySeconds))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            IntradaySparklineView(
                series: intradaySeries,
                convention: appState.config.colorConvention,
                showBaseline: true,
                height: 132
            )

            Text("注：仅在数据源返回 ≥2 个有效采样点时绘制真实日内折线与昨收虚线基线，绝不合成虚假曲线。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var keyMetricsCard: some View {
        let hidden = !appState.config.showPrice
        return VStack(alignment: .leading, spacing: 10) {
            Text("关键指标")
                .font(.headline)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                metricCell(
                    title: "昨收 (Prev Close)",
                    value: MarketFormatters.priceString(snapshot?.previousRegularClose, isIndex: metadata.isIndex, hidden: hidden)
                )
                metricCell(
                    title: "当日最高",
                    value: MarketFormatters.priceString(snapshot?.dayHigh, isIndex: metadata.isIndex, hidden: hidden)
                )
                metricCell(
                    title: "当日最低",
                    value: MarketFormatters.priceString(snapshot?.dayLow, isIndex: metadata.isIndex, hidden: hidden)
                )
                metricCell(
                    title: "成交量",
                    value: formattedVolume(snapshot?.volume, hidden: hidden)
                )
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var extendedHoursCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("延长时段说明")
                .font(.headline)

            if let snap = snapshot, let extPrice = snap.extendedPrice, extPrice.isFinite, extPrice > 0 {
                let basis = snap.extendedBasisLabel ?? "相对最近常规收盘"
                let trendColor = MarketTheme.trendColor(for: snap.extendedChangePercent ?? snap.extendedChange, convention: appState.config.colorConvention)
                let symbol = MarketTheme.trendSymbol(for: snap.extendedChangePercent ?? snap.extendedChange)

                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(MarketFormatters.priceString(extPrice, isIndex: metadata.isIndex, hidden: !appState.config.showPrice))
                            .font(.title3.bold().monospacedDigit())
                        Text("计算基准：\(basis)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HStack(spacing: 4) {
                        Text(symbol)
                        Text(MarketFormatters.signedDeltaString(snap.extendedChange, isIndex: metadata.isIndex))
                        Text("(\(MarketFormatters.changePercentString(snap.extendedChangePercent)))")
                    }
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(trendColor)
                }

                Text("延长时段（盘前/盘后）独立于常规时段展示，不替代正式常规收盘价。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text("当前无延长时段报价数据。盘前、盘后及夜盘价格取决于交易所规则与行情源授权范围，且始终与常规时段独立计算并标注基准，不将盘后价混同为正式收盘价。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var provenanceCard: some View {
        let exchangeTZ = evaluation?.timeZone ?? TimeZone(identifier: metadata.marketId.defaultTimezoneIdentifier) ?? .gmt
        let tzMode = appState.config.displayTimezone
        return VStack(alignment: .leading, spacing: 8) {
            Text("数据来源与时间戳")
                .font(.headline)

            if let snap = snapshot {
                detailRow(label: "数据质量", value: snap.quality.localizedLabelZh(delaySeconds: snap.delaySeconds))
                detailRow(label: "行情源", value: snap.provider)
                detailRow(label: "对应时段", value: snap.session.localizedTitleZh)
                detailRow(
                    label: "行情时间 (\(MarketFormatters.timezoneLabel(mode: tzMode, exchangeTimeZone: exchangeTZ)))",
                    value: MarketFormatters.dateTimeShortString(snap.sourceTimestamp, mode: tzMode, exchangeTimeZone: exchangeTZ)
                )
                detailRow(
                    label: "本地接收时间",
                    value: MarketFormatters.dateTimeShortString(snap.receivedAt, mode: tzMode, exchangeTimeZone: exchangeTZ)
                )
            } else {
                Text("尚无缓存快照。真实行情时间仅在成功接收有效行情响应后记录，绝不以当前系统时间冒充行情时间。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func metricCell(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func detailRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.weight(.medium).monospacedDigit())
        }
    }

    private func tagPill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
    }

    private func formattedVolume(_ volume: Double?, hidden: Bool) -> String {
        if hidden { return "••••" }
        guard let volume, volume.isFinite, volume >= 0 else { return "--" }
        if volume >= 100_000_000 {
            return String(format: "%.2f 亿", volume / 100_000_000)
        }
        if volume >= 10_000 {
            return String(format: "%.2f 万", volume / 10_000)
        }
        return String(format: "%.0f", volume)
    }
}
