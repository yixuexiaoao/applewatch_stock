import MarketCore
import MarketUI
import SwiftUI

struct MarketsOverviewView: View {
    @EnvironmentObject private var appState: CompanionAppState

    private var enabledEvaluations: [MarketEvaluation] {
        appState.relayEvaluations(includeDisabled: false)
    }

    private var disabledMarkets: [MarketID] {
        let enabled = Set(appState.config.selectedMarkets)
        return MarketID.allCases.filter { !enabled.contains($0) }
    }

    var body: some View {
        NavigationStack(path: $appState.overviewPath) {
            List {
                if let banner = statusBannerText {
                    Section {
                        HStack(spacing: 10) {
                            Image(systemName: bannerIcon)
                                .foregroundStyle(bannerColor)
                            Text(banner)
                                .font(.caption)
                                .foregroundStyle(.primary)
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section {
                    ForEach(enabledEvaluations, id: \.marketId) { evaluation in
                        NavigationLink(value: evaluation.marketId) {
                            MarketRelayCard(
                                evaluation: evaluation,
                                isPinned: appState.config.pinnedMarket == evaluation.marketId,
                                primaryIndex: primaryIndexPreview(for: evaluation.marketId)
                            )
                        }
                        .contextMenu {
                            Button {
                                let nextPin: MarketID? = (appState.config.pinnedMarket == evaluation.marketId) ? nil : evaluation.marketId
                                appState.setPinnedMarket(nextPin)
                            } label: {
                                Label(
                                    appState.config.pinnedMarket == evaluation.marketId ? "取消置顶" : "置顶该市场",
                                    systemImage: appState.config.pinnedMarket == evaluation.marketId ? "pin.slash" : "pin"
                                )
                            }

                            if appState.config.selectedMarkets.count > 1 {
                                Button(role: .destructive) {
                                    appState.toggleMarketEnabled(evaluation.marketId)
                                } label: {
                                    Label("在总览中隐藏", systemImage: "eye.slash")
                                }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("全球市场实时接力")
                        Spacer()
                        Text(timezoneHeaderNote)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                if !disabledMarkets.isEmpty {
                    Section("已隐藏市场") {
                        ForEach(disabledMarkets) { market in
                            HStack {
                                Text(market.displayNameZh)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("恢复显示") {
                                    appState.toggleMarketEnabled(market)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("市场总览")
            .navigationDestination(for: MarketID.self) { marketId in
                MarketDetailView(marketId: marketId)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Section("显示/隐藏市场") {
                            ForEach(MarketID.allCases) { market in
                                let enabled = appState.config.selectedMarkets.contains(market)
                                Button {
                                    appState.toggleMarketEnabled(market)
                                } label: {
                                    Label(
                                        market.displayNameZh,
                                        systemImage: enabled ? "checkmark.circle.fill" : "circle"
                                    )
                                }
                                .disabled(enabled && appState.config.selectedMarkets.count <= 1)
                            }
                        }
                        Section("置顶市场") {
                            Button {
                                appState.setPinnedMarket(nil)
                            } label: {
                                if appState.config.pinnedMarket == nil {
                                    Label("按接力时间自动排序", systemImage: "checkmark")
                                } else {
                                    Text("按接力时间自动排序")
                                }
                            }
                            ForEach(MarketID.allCases) { market in
                                Button {
                                    appState.setPinnedMarket(market)
                                } label: {
                                    Label(
                                        market.shortCode,
                                        systemImage: appState.config.pinnedMarket == market ? "pin.fill" : "pin"
                                    )
                                }
                            }
                        }
                    } label: {
                        Label("筛选", systemImage: "line.3.horizontal.decrease.circle")
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    if appState.config.providerMode != .clockOnly {
                        Button {
                            Task { await appState.manualRefreshQuotes() }
                        } label: {
                            if appState.isRefreshingQuotes {
                                ProgressView()
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .accessibilityLabel("手动刷新行情")
                    }
                }
            }
        }
    }

    private var statusBannerText: String? {
        if let msg = appState.quoteBannerMessage {
            return msg
        }
        if appState.evaluations.values.contains(where: \.calendarStale) {
            return "部分市场交易日历已超出覆盖范围，请前往“设置”刷新日历"
        }
        if appState.config.providerMode == .clockOnly {
            return "纯时钟模式运行中：离线精确计算交易时段，不拉取外部价格"
        }
        return nil
    }

    private var bannerIcon: String {
        if appState.evaluations.values.contains(where: \.calendarStale) {
            return "exclamationmark.triangle.fill"
        }
        if appState.config.providerMode == .demoPreview {
            return "sparkles"
        }
        if !appState.isNetworkConnected {
            return "wifi.slash"
        }
        return "clock.badge.checkmark"
    }

    private var bannerColor: Color {
        if appState.evaluations.values.contains(where: \.calendarStale) {
            return .orange
        }
        if appState.config.providerMode == .demoPreview {
            return .purple
        }
        if !appState.isNetworkConnected {
            return .orange
        }
        return .accentColor
    }

    private var timezoneHeaderNote: String {
        switch appState.config.displayTimezone {
        case .beijing: return "基准：北京时间"
        case .device: return "基准：设备时间"
        case .exchange: return "基准：交易所当地"
        }
    }

    private func primaryIndexPreview(for marketId: MarketID) -> (meta: InstrumentMetadata, snapshot: QuoteSnapshot?)? {
        guard let meta = DefaultCatalog.indices(for: marketId).first else { return nil }
        return (meta, appState.snapshots[meta.id])
    }
}

private struct MarketRelayCard: View {
    @EnvironmentObject private var appState: CompanionAppState

    let evaluation: MarketEvaluation
    let isPinned: Bool
    let primaryIndex: (meta: InstrumentMetadata, snapshot: QuoteSnapshot?)?

    var body: some View {
        let guidance = evaluation.phaseGuidance
        let countdownTarget = guidance.nextEventDate ?? evaluation.primaryCountdownTarget
        let localClock = MarketFormatters.exchangeLocalClockString(
            date: evaluation.evaluatedAt,
            marketId: evaluation.marketId,
            exchangeTimeZone: evaluation.timeZone
        )

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(evaluation.displayNameZh)
                            .font(.headline)
                        if isPinned {
                            Image(systemName: "pin.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                    Text("\(evaluation.marketId.rawValue) · 交易日 \(evaluation.tradeDate.isEmpty ? "--" : evaluation.tradeDate)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                PhaseGuidanceBadge(
                    badgeText: guidance.phaseBadgeZh,
                    status: evaluation.status,
                    calendarStale: evaluation.calendarStale
                )
            }

            HStack(spacing: 12) {
                timeBadge(
                    title: "交易所当地 (\(MarketFormatters.timezoneLabel(mode: .exchange, exchangeTimeZone: evaluation.timeZone)))",
                    time: localClock
                )

                Divider()
                    .frame(height: 28)

                timeBadge(
                    title: "北京时间 (UTC+8)",
                    time: MarketFormatters.timeString(
                        evaluation.evaluatedAt,
                        mode: .beijing,
                        exchangeTimeZone: evaluation.timeZone,
                        includeSeconds: appState.config.showSeconds
                    )
                )

                Spacer(minLength: 0)
            }

            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(guidance.nextEventLabelZh)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    if let secLabel = guidance.secondaryEventLabelZh,
                       let secDate = guidance.secondaryEventDate,
                       !evaluation.calendarStale {
                        Text("\(secLabel) \(MarketFormatters.timeString(secDate, mode: appState.config.displayTimezone, exchangeTimeZone: evaluation.timeZone))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if let target = countdownTarget, !evaluation.calendarStale {
                    SafeCountdownText(
                        startDate: evaluation.evaluatedAt,
                        targetDate: target,
                        pausedFallbackText: MarketFormatters.countdownString(
                            from: evaluation.evaluatedAt,
                            to: target,
                            includeSeconds: false
                        ),
                        showSeconds: appState.config.showSeconds
                    )
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)
                } else {
                    Text(evaluation.calendarStale ? "日历待更新" : "--")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.orange)
                }
            }

            SessionTimelineBar(
                evaluation: evaluation,
                accentColor: MarketTheme.statusColor(for: evaluation.status)
            )

            if let window = evaluation.currentSession?.randomCloseWindow {
                HStack(spacing: 4) {
                    Image(systemName: "shuffle")
                    Text("CAS 随机收盘窗口：\(MarketFormatters.randomWindowString(window, mode: appState.config.displayTimezone, exchangeTimeZone: evaluation.timeZone))")
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(.orange)
            }

            if evaluation.calendarStale {
                Label("已超出日历覆盖日期（\(evaluation.coverageEnd)），不猜测节假日", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            } else if evaluation.calendarExpiringSoon {
                Label("日历即将到期（覆盖至 \(evaluation.coverageEnd)）", systemImage: "calendar.badge.exclamationmark")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }

            if let reason = evaluation.specialReason, !reason.isEmpty, !evaluation.calendarStale {
                HStack(spacing: 6) {
                    Text(evaluation.earlyClose ? "提前收盘" : (evaluation.status.isClosed ? "休市原因" : "特殊日程"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                    Text(reason)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if let primaryIndex, appState.config.providerMode != .clockOnly || primaryIndex.snapshot != nil {
                Divider()
                HStack {
                    Text(primaryIndex.meta.displayNameZh)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    PriceChangeView(
                        snapshot: primaryIndex.snapshot,
                        isIndex: true,
                        convention: appState.config.colorConvention,
                        showPrice: appState.config.showPrice,
                        compact: true
                    )
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func timeBadge(title: String, time: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(time)
                .font(.subheadline.weight(.semibold).monospacedDigit())
        }
    }
}

struct MarketDetailView: View {
    @EnvironmentObject private var appState: CompanionAppState
    let marketId: MarketID

    private var evaluation: MarketEvaluation? {
        appState.evaluations[marketId]
    }

    private var calendarFile: MarketCalendarFile? {
        appState.calendars[marketId]
    }

    private var indices: [InstrumentMetadata] {
        DefaultCatalog.indices(for: marketId)
    }

    var body: some View {
        List {
            if let eval = evaluation {
                let guidance = eval.phaseGuidance
                let countdownTarget = guidance.nextEventDate ?? eval.primaryCountdownTarget

                Section("实时时钟与时间带") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .center) {
                            PhaseGuidanceBadge(
                                badgeText: guidance.phaseBadgeZh,
                                status: eval.status,
                                calendarStale: eval.calendarStale
                            )
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(guidance.nextEventLabelZh)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                if let target = countdownTarget, !eval.calendarStale {
                                    SafeCountdownText(
                                        startDate: eval.evaluatedAt,
                                        targetDate: target,
                                        pausedFallbackText: MarketFormatters.countdownString(from: eval.evaluatedAt, to: target, includeSeconds: false),
                                        showSeconds: appState.config.showSeconds
                                    )
                                    .font(.title3.weight(.bold))
                                } else {
                                    Text(eval.calendarStale ? "待更新" : "--")
                                        .font(.title3.weight(.bold))
                                        .foregroundStyle(.orange)
                                }
                            }
                        }

                        if let secLabel = guidance.secondaryEventLabelZh,
                           let secDate = guidance.secondaryEventDate,
                           !eval.calendarStale {
                            HStack {
                                Text("次级节点：\(secLabel)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(MarketFormatters.dateTimeShortString(secDate, mode: appState.config.displayTimezone, exchangeTimeZone: eval.timeZone))
                                    .font(.caption.weight(.medium).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }

                        SessionTimelineBar(
                            evaluation: eval,
                            accentColor: MarketTheme.statusColor(for: eval.status)
                        )

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("交易所当地")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(MarketFormatters.exchangeLocalClockString(date: eval.evaluatedAt, marketId: eval.marketId, exchangeTimeZone: eval.timeZone))
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("北京时间")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(MarketFormatters.dateTimeShortString(eval.evaluatedAt, mode: .beijing, exchangeTimeZone: eval.timeZone))
                                    .font(.subheadline.monospacedDigit())
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("显示控制") {
                    Toggle("置顶此市场到接力首位", isOn: Binding(
                        get: { appState.config.pinnedMarket == marketId },
                        set: { pinned in appState.setPinnedMarket(pinned ? marketId : nil) }
                    ))

                    let isEnabled = appState.config.selectedMarkets.contains(marketId)
                    Toggle("在市场总览中显示", isOn: Binding(
                        get: { isEnabled },
                        set: { _ in appState.toggleMarketEnabled(marketId) }
                    ))
                    .disabled(isEnabled && appState.config.selectedMarkets.count <= 1)

                    if marketId == .xnas {
                        Toggle("美股夜盘时段 (21:00–04:00 ET)", isOn: Binding(
                            get: { appState.config.usIncludeOvernight },
                            set: { appState.setUSIncludeOvernight($0) }
                        ))
                    }
                }

                Section(marketId == .xnas ? "今日会话节点（美股四段全天时段）" : "今日会话节点 (\(eval.tradeDate.isEmpty ? "--" : eval.tradeDate))") {
                    if eval.daySessions.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(eval.specialReason ?? eval.status.localizedTitleZh)
                                .font(.subheadline.weight(.medium))
                            if let nextOpen = eval.nextRegularOpen {
                                Text("下一次常规开盘：\(MarketFormatters.dateTimeShortString(nextOpen, mode: .beijing, exchangeTimeZone: eval.timeZone))（北京时间） / \(MarketFormatters.dateTimeShortString(nextOpen, mode: .exchange, exchangeTimeZone: eval.timeZone))（当地）")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)

                        if marketId == .xnas {
                            usStandardFourPhasesRows(exchangeTimeZone: eval.timeZone)
                        }
                    } else {
                        if marketId == .xnas && !eval.daySessions.contains(where: { $0.type == .overnight }) {
                            usOvernightReferenceRow(exchangeTimeZone: eval.timeZone, at: eval.evaluatedAt)
                        }

                        ForEach(eval.daySessions) { session in
                            let isCurrent = eval.currentSession?.id == session.id
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(sessionDisplayTitle(for: session.type, marketId: marketId))
                                        .font(.subheadline.weight(isCurrent ? .bold : .medium))
                                    if isCurrent {
                                        Text("进行中")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.green)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.green.opacity(0.14), in: Capsule())
                                    }
                                    Spacer()
                                    Text("\(MarketFormatters.timeString(session.start, mode: .exchange, exchangeTimeZone: eval.timeZone))–\(MarketFormatters.timeString(session.end, mode: .exchange, exchangeTimeZone: eval.timeZone))")
                                        .font(.subheadline.monospacedDigit())
                                }

                                Text("北京时间 \(MarketFormatters.timeString(session.start, mode: .beijing, exchangeTimeZone: eval.timeZone))–\(MarketFormatters.timeString(session.end, mode: .beijing, exchangeTimeZone: eval.timeZone))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)

                                if let randomWindow = session.randomCloseWindow {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("CAS 随机收盘窗口：\(MarketFormatters.randomWindowString(randomWindow, mode: .exchange, exchangeTimeZone: eval.timeZone))（当地）")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.orange)
                                        Text("说明：港股收盘竞价时段（CAS）会在随机窗口内任一时刻收市，因此不预测或展示精确收市秒数。")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.top, 2)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                if let nextSpecial = eval.nextHolidayOrSpecial {
                    Section("近期休市 / 特殊安排") {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(nextSpecial.date)
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                Spacer()
                                if nextSpecial.provisional {
                                    Text("预计安排")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }
                            Text("\(nextSpecial.reasonZh) (\(nextSpecial.reasonEn))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section("默认指数与日内曲线") {
                ForEach(indices) { indexMeta in
                    NavigationLink {
                        InstrumentDetailView(instrumentID: indexMeta.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(indexMeta.displayNameZh)
                                        .font(.subheadline.weight(.semibold))
                                    Text(indexMeta.id.rawValue)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                PriceChangeView(
                                    snapshot: appState.snapshots[indexMeta.id],
                                    isIndex: true,
                                    convention: appState.config.colorConvention,
                                    showPrice: appState.config.showPrice,
                                    compact: true
                                )
                            }
                            IntradaySparklineView(
                                series: appState.intradayByID[indexMeta.id],
                                convention: appState.config.colorConvention,
                                showBaseline: true,
                                height: 38
                            )
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            if let cal = calendarFile {
                Section("交易日历元数据") {
                    LabeledContent("日历版本", value: cal.calendarVersion)
                    LabeledContent("覆盖起止", value: "\(cal.coverageStart) ~ \(cal.coverageEnd)")
                    LabeledContent("官方核实至", value: cal.verifiedUntil)
                    LabeledContent("加载来源", value: appState.calendarSources[marketId] == .cachedUpdate ? "服务端缓存更新" : "App 内置")
                    VStack(alignment: .leading, spacing: 4) {
                        Text("规则备注")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(cal.notes)
                            .font(.caption2)
                    }
                }
            }
        }
        .navigationTitle(evaluation?.displayNameZh ?? marketId.displayNameZh)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: marketId) {
            for indexMeta in indices {
                await appState.loadIntraday(for: indexMeta.id)
            }
        }
    }

    private func sessionDisplayTitle(for type: SessionType, marketId: MarketID) -> String {
        guard marketId == .xnas else {
            return type.localizedTitleZh
        }
        switch type {
        case .overnight: return "夜盘"
        case .preMarket: return "早盘（盘前）"
        case .regular: return "正盘（常规交易）"
        case .afterHours: return "盘后"
        default: return type.localizedTitleZh
        }
    }

    @ViewBuilder
    private func usOvernightReferenceRow(exchangeTimeZone: TimeZone, at date: Date) -> some View {
        let isDST = exchangeTimeZone.isDaylightSavingTime(for: date)
        let beijingRange = isDST ? "09:00–16:00" : "10:00–17:00"
        let pauseBeijing = isDST ? "08:00–09:00" : "09:00–10:00"
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("夜盘（未开启）")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("21:00–04:00 ET")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text("北京时间 \(beijingRange)（\(pauseBeijing) 例行暂停）· 可在上方或设置开启")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func usStandardFourPhasesRows(exchangeTimeZone: TimeZone) -> some View {
        let now = Date()
        let isDST = exchangeTimeZone.isDaylightSavingTime(for: now)
        let rows: [(name: String, et: String, bj: String)] = isDST
            ? [
                ("夜盘", "21:00–04:00", "09:00–16:00"),
                ("早盘（盘前）", "04:00–09:30", "16:00–21:30"),
                ("正盘（常规交易）", "09:30–16:00", "21:30–04:00"),
                ("盘后", "16:00–20:00", "04:00–08:00"),
                ("每日暂停", "20:00–21:00", "08:00–09:00")
            ]
            : [
                ("夜盘", "21:00–04:00", "10:00–17:00"),
                ("早盘（盘前）", "04:00–09:30", "17:00–22:30"),
                ("正盘（常规交易）", "09:30–16:00", "22:30–05:00"),
                ("盘后", "16:00–20:00", "05:00–09:00"),
                ("每日暂停", "20:00–21:00", "09:00–10:00")
            ]

        ForEach(rows, id: \.name) { row in
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(row.name)
                        .font(.subheadline.weight(.medium))
                    if row.name == "夜盘" && !appState.config.usIncludeOvernight {
                        Text("未开启")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(row.et) ET")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text("北京时间参考 \(row.bj)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }
    }
}

private struct PhaseGuidanceBadge: View {
    let badgeText: String
    let status: MarketStatus
    let calendarStale: Bool

    var body: some View {
        let color = calendarStale ? Color.orange : MarketTheme.statusColor(for: status)
        let icon = calendarStale ? "exclamationmark.triangle.fill" : MarketTheme.statusSystemImage(for: status)
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption)
            Text(badgeText)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.16), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("市场状态：\(badgeText)")
    }
}
