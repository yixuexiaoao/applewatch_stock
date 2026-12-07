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
        let guidance = evaluation.phaseGuidance
        let primaryIndex = DefaultCatalog.indices(for: evaluation.marketId).first
        let primarySnapshot = primaryIndex.flatMap { appState.snapshot(for: $0.id) }
        let localClock = MarketFormatters.exchangeLocalClockString(
            date: appState.currentDate,
            marketId: evaluation.marketId,
            exchangeTimeZone: evaluation.timeZone
        )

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

                Text(localClock)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Spacer(minLength: 4)

                phaseBadge(evaluation: evaluation, guidance: guidance)
            }

            if evaluation.calendarStale {
                Text("日历覆盖至 \(evaluation.coverageEnd)")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            } else if let target = guidance.nextEventDate ?? evaluation.primaryCountdownTarget {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(guidance.nextEventLabelZh)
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
                        target.timeIntervalSince(appState.currentDate) > 86_400
                            ? MarketFormatters.dateTimeShortString(
                                target,
                                mode: appState.config.displayTimezone,
                                exchangeTimeZone: evaluation.timeZone
                            )
                            : MarketFormatters.timeString(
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

            if !isCompact {
                HStack(spacing: 4) {
                    if let primaryIndex, let primarySnapshot, primarySnapshot.quality != .unavailable {
                        Text(primaryIndex.displayNameZh)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        let trend = appState.config.complicationChangeFormat == .amount
                            ? (primarySnapshot.change ?? primarySnapshot.changePercent)
                            : (primarySnapshot.changePercent ?? primarySnapshot.change)
                        let changeStr = MarketFormatters.changeDisplayString(
                            snapshot: primarySnapshot,
                            isIndex: true,
                            format: appState.config.complicationChangeFormat == .both ? .percent : appState.config.complicationChangeFormat
                        )
                        Text("\(MarketTheme.trendSymbol(for: trend)) \(changeStr)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(MarketTheme.trendColor(for: trend, convention: appState.config.colorConvention))
                            .lineLimit(1)
                    } else if let reason = evaluation.specialReason, evaluation.earlyClose || evaluation.specialSchedule {
                        Text(primaryIndex?.displayNameZh ?? evaluation.tradeDate)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(reason)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    } else {
                        if let secLabel = guidance.secondaryEventLabelZh, let secDate = guidance.secondaryEventDate {
                            let secTime = MarketFormatters.timeString(
                                secDate,
                                mode: appState.config.displayTimezone,
                                exchangeTimeZone: evaluation.timeZone
                            )
                            Text("\(secLabel) \(secTime)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else if let primaryIndex {
                            Text(primaryIndex.displayNameZh)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text(userTimezoneClockLabel(evaluation: evaluation))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func phaseBadge(evaluation: MarketEvaluation, guidance: PhaseGuidance) -> some View {
        let tint: Color = evaluation.calendarStale ? .orange : MarketTheme.statusColor(for: evaluation.status)
        let icon: String = evaluation.calendarStale
            ? "exclamationmark.triangle.fill"
            : MarketTheme.statusSystemImage(for: evaluation.status)

        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.caption2)
            Text(guidance.phaseBadgeZh)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.16), in: Capsule())
    }

    private func userTimezoneClockLabel(evaluation: MarketEvaluation) -> String {
        let mode = appState.config.displayTimezone
        if mode == .exchange {
            return "交易所当地"
        }
        let tzName = MarketFormatters.timezoneLabel(mode: mode, exchangeTimeZone: evaluation.timeZone)
        let clock = MarketFormatters.timeString(
            appState.currentDate,
            mode: mode,
            exchangeTimeZone: evaluation.timeZone,
            includeSeconds: false
        )
        return "\(tzName) \(clock)"
    }
}
