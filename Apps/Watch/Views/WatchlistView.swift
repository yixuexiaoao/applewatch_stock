import MarketCore
import MarketUI
import SwiftUI

/// Watchlist view with quick market/group filters, change% sorting, Digital Crown scrolling,
/// price-privacy toggle, and explicit quote latency/staleness tags.
public struct WatchlistView: View {
    @EnvironmentObject private var appState: WatchAppState

    public init() {}

    public var body: some View {
        List {
            if let banner = appState.topBannerMessage {
                Section {
                    HStack(spacing: 6) {
                        Image(systemName: appState.isNetworkAvailable ? "info.circle.fill" : "wifi.slash")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                        Text(banner)
                            .font(.caption2)
                            .lineLimit(2)
                    }
                }
            }

            Section {
                filterBar
                    .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                    .listRowBackground(Color.clear)

                sortAndRefreshRow
                    .listRowInsets(EdgeInsets(top: 2, leading: 4, bottom: 2, trailing: 4))
                    .listRowBackground(Color.clear)
            }

            let items = appState.filteredSortedWatchlist
            if items.isEmpty {
                Section {
                    VStack(alignment: .center, spacing: 6) {
                        Text("当前筛选下暂无标的")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("查看全部") {
                            appState.watchlistFilter = .all
                        }
                        .font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
            } else {
                Section {
                    ForEach(items) { meta in
                        NavigationLink(value: WatchRoute.instrument(meta.id)) {
                            watchlistRow(meta)
                        }
                    }
                }
            }
        }
        .navigationTitle("自选")
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                filterChip(title: "全部", option: .all)

                ForEach(MarketID.allCases) { market in
                    filterChip(title: market.shortCode, option: .market(market))
                }

                ForEach(appState.config.watchlistGroups) { group in
                    filterChip(title: group.name, option: .group(group.id))
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private func filterChip(title: String, option: WatchlistFilterOption) -> some View {
        let selected = appState.watchlistFilter == option
        return Button {
            appState.watchlistFilter = option
        } label: {
            Text(title)
                .font(.caption2.weight(selected ? .bold : .medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(selected ? Color.accentColor : Color.secondary.opacity(0.22), in: Capsule())
                .foregroundStyle(selected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private var sortAndRefreshRow: some View {
        HStack(spacing: 6) {
            Button {
                cycleSortOrder()
            } label: {
                Label("排序：\(appState.watchlistSort.rawValue)", systemImage: "arrow.up.arrow.down")
                    .font(.caption2)
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)

            Spacer(minLength: 4)

            if appState.config.providerMode != .clockOnly {
                Button {
                    Task {
                        await appState.refreshQuotesManually()
                    }
                } label: {
                    if appState.isRefreshingQuotes {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption2)
                    }
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("手动刷新行情")
            }
        }
    }

    @ViewBuilder
    private func watchlistRow(_ meta: InstrumentMetadata) -> some View {
        let snapshot = appState.snapshot(for: meta.id)
        let isCompact = appState.config.compactWatchLayout
        let marketEval = appState.evaluation(for: meta.marketId)
        let marketTimeZone = marketEval?.timeZone ?? (TimeZone(identifier: meta.marketId.defaultTimezoneIdentifier) ?? .gmt)

        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(meta.displayNameZh)
                        .font(isCompact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                        .lineLimit(1)
                    if meta.isIndex {
                        Text("指")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 3)
                            .background(Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 3))
                    }
                }

                Text("\(meta.marketId.shortCode) · \(meta.symbol) (\(meta.id.venueMIC))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    if let snapshot, snapshot.quality != .unavailable {
                        Text(snapshot.quality.localizedLabelZh(delaySeconds: snapshot.delaySeconds))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(MarketTheme.qualityColor(for: snapshot.quality))
                        Text(
                            MarketFormatters.timeString(
                                snapshot.sourceTimestamp,
                                mode: appState.config.displayTimezone,
                                exchangeTimeZone: marketTimeZone,
                                includeSeconds: false
                            )
                        )
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                    } else {
                        Text(appState.config.providerMode == .clockOnly ? "纯时钟模式" : QuoteQuality.unavailable.localizedLabelZh())
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
            }

            Spacer(minLength: 4)

            if !appState.config.showPrice, let snapshot, snapshot.quality != .unavailable {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("••••")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    PriceChangeView(
                        snapshot: snapshot,
                        isIndex: meta.isIndex,
                        convention: appState.config.colorConvention,
                        showPrice: false,
                        compact: true
                    )
                }
            } else {
                PriceChangeView(
                    snapshot: snapshot,
                    isIndex: meta.isIndex,
                    convention: appState.config.colorConvention,
                    showPrice: appState.config.showPrice,
                    compact: true
                )
            }
        }
        .padding(.vertical, 2)
    }

    private func cycleSortOrder() {
        let all = WatchlistSortOption.allCases
        guard let idx = all.firstIndex(of: appState.watchlistSort) else {
            appState.watchlistSort = .defaultOrder
            return
        }
        appState.watchlistSort = all[(idx + 1) % all.count]
    }
}
