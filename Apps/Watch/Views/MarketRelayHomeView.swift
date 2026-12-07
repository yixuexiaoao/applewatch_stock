import MarketCore
import MarketUI
import SwiftUI

/// Watch home screen displaying global markets ordered as an active trading relay timeline.
public struct MarketRelayHomeView: View {
    @EnvironmentObject private var appState: WatchAppState
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    public init() {}

    public var body: some View {
        List {
            if let banner = appState.topBannerMessage {
                Section {
                    statusBannerView(banner)
                }
            }

            Section {
                ForEach(appState.relayEvaluations, id: \.marketId) { evaluation in
                    NavigationLink(value: WatchRoute.market(evaluation.marketId)) {
                        marketRelayRow(evaluation)
                    }
                }
            } header: {
                HStack {
                    Text("全球市场接力")
                    Spacer()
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
                        .buttonStyle(.plain)
                        .accessibilityLabel("刷新行情")
                    }
                }
            }

            Section {
                HStack(spacing: 8) {
                    Button {
                        appState.selectedTab = .watchlist
                    } label: {
                        Label("自选", systemImage: "chart.line.uptrend.xyaxis")
                            .font(.caption)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        appState.selectedTab = .settings
                    } label: {
                        Label("设置", systemImage: "gearshape")
                            .font(.caption)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .listRowBackground(Color.clear)
            }
        }
        .navigationTitle("MarketWrist")
    }

    @ViewBuilder
    private func statusBannerView(_ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: bannerIconName)
                .foregroundStyle(bannerTintColor)
                .font(.caption)
            Text(text)
                .font(.caption2)
                .foregroundStyle(.primary)
                .lineLimit(2)
        }
        .padding(.vertical, 2)
    }

    private var bannerIconName: String {
        if appState.hasStaleCalendar {
            return "exclamationmark.triangle.fill"
        }
        if appState.config.providerMode == .demoPreview {
            return "sparkles"
        }
        if !appState.isNetworkAvailable {
            return "wifi.slash"
        }
        return "info.circle.fill"
    }

    private var bannerTintColor: Color {
        if appState.hasStaleCalendar {
            return .orange
        }
        if appState.config.providerMode == .demoPreview {
            return .purple
        }
        if !appState.isNetworkAvailable {
            return .orange
        }
        return .yellow
    }

    @ViewBuilder
    private func marketRelayRow(_ evaluation: MarketEvaluation) -> some View {
        let isCompact = appState.config.compactWatchLayout
        let isPinned = appState.config.pinnedMarket == evaluation.marketId
        let primaryIndex = DefaultCatalog.indices(for: evaluation.marketId).first
        let primarySnapshot = primaryIndex.flatMap { appState.snapshot(for: $0.id) }

        VStack(alignment: .leading, spacing: isCompact ? 3 : 5) {
            HStack(spacing: 4) {
                if isPinned {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(.yellow)
                }
                Text(evaluation.shortCode)
                    .font(isCompact ? .subheadline.weight(.bold) : .headline)
                    .lineLimit(1)

                Spacer(minLength: 4)

                SessionStatusBadge(
                    status: evaluation.status,
                    compact: true,
                    calendarStale: evaluation.calendarStale
                )
            }

            if evaluation.calendarStale {
                Text("日历覆盖至 \(evaluation.coverageEnd)")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            } else if let target = evaluation.primaryCountdownTarget {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(countdownPrefix(for: evaluation))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    SafeCountdownText(
                        startDate: appState.currentDate,
                        targetDate: target,
                        pausedFallbackText: MarketFormatters.timeString(
                            target,
                            mode: appState.config.displayTimezone,
                            exchangeTimeZone: evaluation.timeZone,
                            includeSeconds: false
                        ),
                        showSeconds: appState.config.showSeconds,
                        isLuminanceReduced: isLuminanceReduced
                    )
                    .font(isCompact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                    .foregroundStyle(evaluation.status.isTradingActive ? .primary : .secondary)

                    Spacer(minLength: 2)

                    Text(
                        MarketFormatters.timeString(
                            target,
                            mode: appState.config.displayTimezone,
                            exchangeTimeZone: evaluation.timeZone,
                            includeSeconds: false
                        )
                    )
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }

            if !isCompact, let primaryIndex {
                HStack(spacing: 4) {
                    Text(primaryIndex.displayNameZh)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let primarySnapshot, primarySnapshot.quality != .unavailable {
                        let trend = primarySnapshot.changePercent ?? primarySnapshot.change
                        Text("\(MarketTheme.trendSymbol(for: trend)) \(MarketFormatters.changePercentString(primarySnapshot.changePercent))")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(MarketTheme.trendColor(for: trend, convention: appState.config.colorConvention))
                            .lineLimit(1)
                    } else if let reason = evaluation.specialReason, evaluation.earlyClose || evaluation.specialSchedule {
                        Text(reason)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    } else {
                        Text(MarketFormatters.timezoneLabel(mode: appState.config.displayTimezone, exchangeTimeZone: evaluation.timeZone))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func countdownPrefix(for evaluation: MarketEvaluation) -> String {
        if let current = evaluation.currentSession {
            switch current.type {
            case .lunchBreak:
                return "距午盘"
            case .preMarket, .openingAuction:
                return "距开盘"
            case .regularAM:
                return "距午休"
            case .regularPM, .regular:
                return "距收盘"
            case .closingAuction:
                return "竞价剩"
            case .afterHours, .overnight:
                return "延盘剩"
            case .unknown:
                return "距下节点"
            }
        }
        return "距开盘"
    }
}
