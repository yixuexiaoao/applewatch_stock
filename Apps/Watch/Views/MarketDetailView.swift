import MarketCore
import MarketUI
import SwiftUI

/// Detailed market schedule view: timeline bar, session list, timezone comparison,
/// special holiday / early-close / CAS random close notes, and primary indices.
public struct MarketDetailView: View {
    @EnvironmentObject private var appState: WatchAppState
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    public let marketId: MarketID

    public init(marketId: MarketID) {
        self.marketId = marketId
    }

    public var body: some View {
        let evaluation = appState.evaluation(for: marketId)

        List {
            if let evaluation {
                Section {
                    headerSection(evaluation)
                }

                Section("全天交易进度") {
                    SessionTimelineBar(
                        evaluation: evaluation,
                        accentColor: MarketTheme.statusColor(for: evaluation.status)
                    )
                    .padding(.vertical, 4)
                }

                if evaluation.earlyClose || evaluation.specialSchedule || hasRandomCloseWindow(in: evaluation) || evaluation.nextHolidayOrSpecial != nil {
                    Section("特别时段与休市提示") {
                        specialInfoSection(evaluation)
                    }
                }

                Section("时区与交易日对照") {
                    timezoneComparisonSection(evaluation)
                }

                if !evaluation.daySessions.isEmpty {
                    Section("今日时段节点") {
                        ForEach(evaluation.daySessions) { session in
                            sessionRow(session, evaluation: evaluation)
                        }
                    }
                }

                if marketId == .xnas && (evaluation.daySessions.isEmpty || !appState.config.usIncludeOvernight) {
                    Section("美股四段交易时段") {
                        usFourSessionReferenceSection
                    }
                }

                let indices = marketIndices
                if !indices.isEmpty {
                    Section("主要指数") {
                        ForEach(indices) { meta in
                            NavigationLink(value: WatchRoute.instrument(meta.id)) {
                                HStack(spacing: 6) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(meta.displayNameZh)
                                            .font(.caption.weight(.semibold))
                                            .lineLimit(1)
                                        Text("\(meta.id.venueMIC) · \(meta.symbol)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    PriceChangeView(
                                        snapshot: appState.snapshot(for: meta.id),
                                        isIndex: true,
                                        convention: appState.config.colorConvention,
                                        showPrice: appState.config.showPrice,
                                        compact: true
                                    )
                                }
                            }
                        }
                    }
                }
            } else {
                Text("暂无该市场日历数据")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(marketId.shortCode)
    }

    private var marketIndices: [InstrumentMetadata] {
        var result = DefaultCatalog.indices(for: marketId)
        var seen = Set(result.map(\.id))
        for id in appState.config.indexList {
            let meta = appState.metadata(for: id)
            if meta.marketId == marketId && seen.insert(id).inserted {
                result.append(meta)
            }
        }
        return result
    }

    @ViewBuilder
    private func headerSection(_ evaluation: MarketEvaluation) -> some View {
        let isPinned = appState.config.pinnedMarket == marketId
        let guidance = evaluation.phaseGuidance
        let localClock = MarketFormatters.exchangeLocalClockString(
            date: appState.currentDate,
            marketId: evaluation.marketId,
            exchangeTimeZone: evaluation.timeZone
        )

        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(evaluation.displayNameZh)
                    .font(.headline)
                    .lineLimit(2)
                Spacer(minLength: 4)
                Button {
                    appState.setPinnedMarket(isPinned ? nil : marketId)
                } label: {
                    Image(systemName: isPinned ? "pin.fill" : "pin")
                        .foregroundStyle(isPinned ? .yellow : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isPinned ? "取消置顶" : "置顶该市场")
            }

            HStack(spacing: 6) {
                phasePill(evaluation: evaluation, guidance: guidance)
                Spacer(minLength: 4)
                Text(localClock)
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let target = guidance.nextEventDate ?? evaluation.primaryCountdownTarget, !evaluation.calendarStale {
                HStack(spacing: 4) {
                    Text(guidance.nextEventLabelZh)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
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
                    .font(.callout.weight(.semibold))
                }
            }

            if let secLabel = guidance.secondaryEventLabelZh, let secDate = guidance.secondaryEventDate, !evaluation.calendarStale {
                let secTime = MarketFormatters.timeString(
                    secDate,
                    mode: appState.config.displayTimezone,
                    exchangeTimeZone: evaluation.timeZone,
                    includeSeconds: false
                )
                let tzName = MarketFormatters.timezoneLabel(
                    mode: appState.config.displayTimezone,
                    exchangeTimeZone: evaluation.timeZone
                )
                Text("\(secLabel)：\(secTime)（\(tzName)）")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func phasePill(evaluation: MarketEvaluation, guidance: PhaseGuidance) -> some View {
        let tint: Color = evaluation.calendarStale ? .orange : MarketTheme.statusColor(for: evaluation.status)
        let icon: String = evaluation.calendarStale
            ? "exclamationmark.triangle.fill"
            : MarketTheme.statusSystemImage(for: evaluation.status)

        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption)
            Text(guidance.phaseBadgeZh)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(tint.opacity(0.16), in: Capsule())
    }

    @ViewBuilder
    private func specialInfoSection(_ evaluation: MarketEvaluation) -> some View {
        if let reason = evaluation.specialReason, !reason.isEmpty {
            Label {
                Text(evaluation.earlyClose ? "提前收盘：\(reason)" : reason)
                    .font(.caption2)
            } icon: {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
            }
        }

        if let casSession = evaluation.daySessions.first(where: { $0.randomCloseWindow != nil }),
           let window = casSession.randomCloseWindow {
            let windowText = MarketFormatters.randomWindowString(
                window,
                mode: appState.config.displayTimezone,
                exchangeTimeZone: evaluation.timeZone
            )
            VStack(alignment: .leading, spacing: 2) {
                Text("港股 CAS 随机收市窗口")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.orange)
                Text("随机结束区间：\(windowText)（按交易所规则随机成交，不虚构确切秒数）")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }

        if let nextHoliday = evaluation.nextHolidayOrSpecial {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("近期特别日期")
                        .font(.caption2.weight(.semibold))
                    Spacer()
                    Text(nextHoliday.date)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text(nextHoliday.reasonZh + (nextHoliday.provisional ? "（预计）" : ""))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func timezoneComparisonSection(_ evaluation: MarketEvaluation) -> some View {
        let userMode = appState.config.displayTimezone
        let userLabel = MarketFormatters.timezoneLabel(mode: userMode, exchangeTimeZone: evaluation.timeZone)
        let exchangeShort = MarketFormatters.marketTimeZoneShortName(
            for: evaluation.marketId,
            at: appState.currentDate,
            timeZone: evaluation.timeZone
        )

        labeledRow(
            title: "市场当地时间 (\(exchangeShort))",
            value: MarketFormatters.timeString(
                appState.currentDate,
                mode: .exchange,
                exchangeTimeZone: evaluation.timeZone,
                includeSeconds: appState.config.showSeconds && !isLuminanceReduced
            )
        )

        if userMode != .exchange {
            labeledRow(
                title: "当前显示 (\(userLabel))",
                value: MarketFormatters.timeString(
                    appState.currentDate,
                    mode: userMode,
                    exchangeTimeZone: evaluation.timeZone,
                    includeSeconds: appState.config.showSeconds && !isLuminanceReduced
                )
            )
        }

        labeledRow(title: "归属交易日", value: evaluation.tradeDate.isEmpty ? "--" : evaluation.tradeDate)

        if marketId == .xnas {
            labeledRow(
                title: "美股夜盘时段",
                value: appState.config.usIncludeOvernight ? "已开启 (21:00–04:00)" : "已关闭"
            )
        }

        if let nextOpen = evaluation.nextRegularOpen {
            labeledRow(
                title: "下次常规开盘",
                value: MarketFormatters.dateTimeShortString(
                    nextOpen,
                    mode: userMode,
                    exchangeTimeZone: evaluation.timeZone
                )
            )
        }
    }

    @ViewBuilder
    private func sessionRow(_ session: ResolvedSession, evaluation: MarketEvaluation) -> some View {
        let isCurrent = evaluation.currentSession?.id == session.id
        let isNext = !isCurrent && evaluation.nextSession?.id == session.id
        let mode = appState.config.displayTimezone

        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(sessionTitle(for: session, marketId: evaluation.marketId))
                    .font(.caption.weight(isCurrent ? .bold : .medium))
                    .foregroundStyle(isCurrent ? MarketTheme.sessionColor(for: session.type) : .primary)
                Spacer()
                if isCurrent {
                    Text("进行中")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                } else if isNext {
                    Text("下一时段")
                        .font(.caption2)
                        .foregroundStyle(.blue)
                }
            }

            let startStr = MarketFormatters.timeString(session.start, mode: mode, exchangeTimeZone: evaluation.timeZone)
            let endStr = MarketFormatters.timeString(session.end, mode: mode, exchangeTimeZone: evaluation.timeZone)
            let tzLabel = MarketFormatters.timezoneLabel(mode: mode, exchangeTimeZone: evaluation.timeZone)
            Text("\(startStr) – \(endStr) (\(tzLabel))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)

            if mode != .exchange {
                let exStart = MarketFormatters.timeString(session.start, mode: .exchange, exchangeTimeZone: evaluation.timeZone)
                let exEnd = MarketFormatters.timeString(session.end, mode: .exchange, exchangeTimeZone: evaluation.timeZone)
                let exName = MarketFormatters.marketTimeZoneShortName(
                    for: evaluation.marketId,
                    at: session.start,
                    timeZone: evaluation.timeZone
                )
                Text("\(exName) \(exStart) – \(exEnd)")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let window = session.randomCloseWindow {
                let randomText = MarketFormatters.randomWindowString(window, mode: mode, exchangeTimeZone: evaluation.timeZone)
                Text("随机收市：\(randomText)")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 1)
    }

    @ViewBuilder
    private var usFourSessionReferenceSection: some View {
        labeledRow(
            title: "夜盘",
            value: appState.config.usIncludeOvernight ? "美东 21:00–04:00" : "美东 21:00–04:00 (已关)"
        )
        labeledRow(title: "早盘（盘前）", value: "美东 04:00–09:30")
        labeledRow(title: "常规正盘", value: "美东 09:30–16:00")
        labeledRow(title: "盘后", value: "美东 16:00–20:00")
        labeledRow(title: "每日暂停", value: "美东 20:00–21:00")
    }

    private func sessionTitle(for session: ResolvedSession, marketId: MarketID) -> String {
        if marketId == .xnas {
            switch session.type {
            case .overnight: return "夜盘"
            case .preMarket: return "早盘（盘前）"
            case .regular: return "常规正盘"
            case .afterHours: return "盘后"
            default: break
            }
        }
        return session.type.localizedTitleZh
    }

    private func hasRandomCloseWindow(in evaluation: MarketEvaluation) -> Bool {
        evaluation.daySessions.contains { $0.randomCloseWindow != nil }
    }

    private func labeledRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value)
                .font(.caption.weight(.medium).monospacedDigit())
                .multilineTextAlignment(.trailing)
        }
    }
}
