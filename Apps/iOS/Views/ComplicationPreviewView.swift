import MarketCore
import MarketUI
import SwiftUI

private enum PreviewWidgetKind: String, CaseIterable, Identifiable {
    case marketCountdown
    case indexChange
    case watchlistSummary

    var id: String { rawValue }

    var title: String {
        switch self {
        case .marketCountdown: return "MarketCountdown（市场倒计时）"
        case .indexChange: return "IndexChange（指数涨跌）"
        case .watchlistSummary: return "WatchlistSummary（自选摘要）"
        }
    }

    var shortTitle: String {
        switch self {
        case .marketCountdown: return "市场倒计时"
        case .indexChange: return "指数涨跌"
        case .watchlistSummary: return "自选摘要"
        }
    }
}

private enum PreviewWatchSize: String, CaseIterable, Identifiable {
    case mm40
    case mm49

    var id: String { rawValue }

    var label: String {
        switch self {
        case .mm40: return "40mm"
        case .mm49: return "49mm Ultra"
        }
    }

    var circularDiameter: CGFloat {
        switch self {
        case .mm40: return 54
        case .mm49: return 64
        }
    }

    var rectangularSize: CGSize {
        switch self {
        case .mm40: return CGSize(width: 158, height: 66)
        case .mm49: return CGSize(width: 186, height: 76)
        }
    }

    var inlineWidth: CGFloat {
        switch self {
        case .mm40: return 170
        case .mm49: return 208
        }
    }

    var cornerDiameter: CGFloat {
        switch self {
        case .mm40: return 74
        case .mm49: return 86
        }
    }
}

private enum PreviewFaceTheme: String, CaseIterable, Identifiable {
    case dark
    case accented

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dark: return "深色原生"
        case .accented: return "表盘着色"
        }
    }
}

struct ComplicationPreviewView: View {
    @EnvironmentObject private var appState: CompanionAppState

    @State private var widgetKind: PreviewWidgetKind = .marketCountdown
    @State private var selectedMarket: MarketID = .xnas
    @State private var selectedInstrumentID: InstrumentID = DefaultCatalog.defaultIndices.first?.id
        ?? InstrumentID(venueMIC: "XNAS", type: .index, symbol: "SPX")
    @State private var watchSize: PreviewWatchSize = .mm49
    @State private var faceTheme: PreviewFaceTheme = .dark
    @State private var accentOptionIndex: Int = 0
    @State private var previewColorConvention: ColorConvention = .chinaRedUp
    @State private var simulateAOD: Bool = false
    @State private var previewShowSeconds: Bool = true
    @State private var syncedInitialPreferences = false

    private let accentChoices: [(name: String, color: Color)] = [
        ("琥珀金", .orange),
        ("冰川蓝", .cyan),
        ("翠绿", .green),
        ("朱砂红", .red)
    ]

    private var activeAccent: Color {
        accentChoices[accentOptionIndex % accentChoices.count].color
    }

    private var activeEvaluation: MarketEvaluation? {
        appState.evaluations[selectedMarket]
    }

    private var selectableInstruments: [InstrumentMetadata] {
        let tracked = (appState.config.indexList + appState.config.watchlist)
        var seen = Set<InstrumentID>()
        var result: [InstrumentMetadata] = []
        for id in tracked where seen.insert(id).inserted {
            result.append(appState.metadata(for: id))
        }
        return result.isEmpty ? DefaultCatalog.allInstruments : result
    }

    private var activeInstrument: InstrumentMetadata {
        appState.metadata(for: selectedInstrumentID)
    }

    private var activeSnapshot: QuoteSnapshot? {
        appState.snapshots[selectedInstrumentID]
    }

    private var primaryMarketIndex: (meta: InstrumentMetadata, snapshot: QuoteSnapshot?)? {
        guard let idx = DefaultCatalog.indices(for: selectedMarket).first else { return nil }
        return (idx, appState.snapshots[idx.id])
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    manualAddNoticeBanner
                    controlsPanel
                    complicationPreviewCanvas
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("表盘预览实验室")
            .onAppear {
                if !syncedInitialPreferences {
                    previewColorConvention = appState.config.colorConvention
                    previewShowSeconds = appState.config.showSeconds
                    if let pinned = appState.config.pinnedMarket {
                        selectedMarket = pinned
                    }
                    if let first = selectableInstruments.first {
                        selectedInstrumentID = first.id
                    }
                    syncedInitialPreferences = true
                }
            }
        }
    }

    private var manualAddNoticeBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "applewatch.watchface")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
            Text("此页面用于预览展示效果，Apple Watch 表盘复杂功能需由用户在手表表盘编辑中手动添加。")
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var controlsPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("实验室参数")
                .font(.headline)

            Picker("组件类型", selection: $widgetKind) {
                ForEach(PreviewWidgetKind.allCases) { kind in
                    Text(kind.shortTitle).tag(kind)
                }
            }
            .pickerStyle(.segmented)

            if widgetKind == .marketCountdown {
                Picker("预览市场", selection: $selectedMarket) {
                    ForEach(MarketID.allCases) { market in
                        Text(market.displayNameZh).tag(market)
                    }
                }
                .pickerStyle(.menu)
            } else {
                Picker("预览标的", selection: $selectedInstrumentID) {
                    ForEach(selectableInstruments) { meta in
                        Text("\(meta.displayNameZh) (\(meta.id.venueMIC):\(meta.id.symbol))").tag(meta.id)
                    }
                }
                .pickerStyle(.menu)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("表盘尺寸")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("表盘尺寸", selection: $watchSize) {
                        ForEach(PreviewWatchSize.allCases) { size in
                            Text(size.label).tag(size)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("模拟主题")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("模拟主题", selection: $faceTheme) {
                        ForEach(PreviewFaceTheme.allCases) { theme in
                            Text(theme.label).tag(theme)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            if faceTheme == .accented {
                HStack(spacing: 10) {
                    Text("表盘着色")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    ForEach(accentChoices.indices, id: \.self) { idx in
                        Button {
                            accentOptionIndex = idx
                        } label: {
                            Circle()
                                .fill(accentChoices[idx].color)
                                .frame(width: 22, height: 22)
                                .overlay {
                                    if accentOptionIndex == idx {
                                        Circle().stroke(Color.primary, lineWidth: 2)
                                    }
                                }
                        }
                        .accessibilityLabel(accentChoices[idx].name)
                    }
                }
            }

            HStack {
                Text("红绿配色")
                    .font(.subheadline)
                Spacer()
                Picker("红绿配色", selection: $previewColorConvention) {
                    Text("红涨绿跌").tag(ColorConvention.chinaRedUp)
                    Text("绿涨红跌").tag(ColorConvention.internationalGreenUp)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 190)
            }

            if previewColorConvention != appState.config.colorConvention {
                Button("将此红绿配色保存为全局设置") {
                    appState.setColorConvention(previewColorConvention)
                }
                .font(.caption)
                .buttonStyle(.bordered)
            }

            Toggle("AOD 低亮度常亮模拟（隐藏秒数、降饱和）", isOn: $simulateAOD)
                .font(.subheadline)

            Toggle("倒计时显示秒数（非 AOD 时生效）", isOn: $previewShowSeconds)
                .font(.subheadline)
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var complicationPreviewCanvas: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("四种表盘形态实时模拟")
                    .font(.headline)
                Spacer()
                Text("\(watchSize.label) · \(simulateAOD ? "AOD 低亮" : "常亮交互")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            // Watch dark bezel preview stage
            VStack(spacing: 18) {
                HStack(spacing: 16) {
                    previewSlot(title: "圆形 Circular") {
                        circularPreview
                    }
                    previewSlot(title: "角落 Corner") {
                        cornerPreview
                    }
                }

                previewSlot(title: "矩形 Rectangular") {
                    rectangularPreview
                }

                previewSlot(title: "行内 Inline") {
                    inlinePreview
                }
            }
            .padding()
            .frame(maxWidth: .infinity)
            .background(Color.black, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 1)
            }
            .opacity(simulateAOD ? 0.62 : 1.0)
            .animation(.easeInOut(duration: 0.2), value: simulateAOD)
            .animation(.easeInOut(duration: 0.2), value: watchSize)
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func previewSlot<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.72))
            content()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Four Families

    @ViewBuilder
    private var circularPreview: some View {
        let diameter = watchSize.circularDiameter
        let progress = activeEvaluation?.phaseProgress ?? 0.0
        let ringColor: Color = (faceTheme == .accented)
            ? activeAccent
            : (activeEvaluation.map { MarketTheme.statusColor(for: $0.status) } ?? .accentColor)

        ZStack {
            Circle()
                .fill(Color.white.opacity(simulateAOD ? 0.05 : 0.12))

            Circle()
                .stroke(ringColor.opacity(0.25), lineWidth: 4)
                .padding(3)

            Circle()
                .trim(from: 0, to: CGFloat(min(max(progress, 0.05), 1.0)))
                .stroke(ringColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(3)

            if widgetKind == .marketCountdown, let eval = activeEvaluation {
                VStack(spacing: 1) {
                    Text(eval.shortCode)
                        .font(.system(size: watchSize == .mm40 ? 10 : 11, weight: .bold))
                        .foregroundStyle(faceTheme == .accented ? activeAccent : .white)
                    if let target = eval.primaryCountdownTarget, !eval.calendarStale {
                        SafeCountdownText(
                            startDate: eval.evaluatedAt,
                            targetDate: target,
                            pausedFallbackText: MarketFormatters.countdownString(from: eval.evaluatedAt, to: target, includeSeconds: false),
                            showSeconds: previewShowSeconds,
                            isLuminanceReduced: simulateAOD
                        )
                        .font(.system(size: watchSize == .mm40 ? 9 : 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    } else {
                        Text(eval.status.shortTitleZh)
                            .font(.system(size: 9))
                            .foregroundStyle(.orange)
                    }
                }
                .padding(.horizontal, 6)
            } else {
                let delta = activeSnapshot?.changePercent ?? activeSnapshot?.change
                let color = tintedColor(MarketTheme.trendColor(for: delta, convention: previewColorConvention))
                VStack(spacing: 1) {
                    Text(shortInstrumentTag(activeInstrument))
                        .font(.system(size: watchSize == .mm40 ? 9 : 10, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(MarketFormatters.changePercentString(activeSnapshot?.changePercent))
                        .font(.system(size: watchSize == .mm40 ? 9 : 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .padding(.horizontal, 6)
            }
        }
        .frame(width: diameter, height: diameter)
    }

    @ViewBuilder
    private var rectangularPreview: some View {
        let size = watchSize.rectangularSize
        VStack(alignment: .leading, spacing: 3) {
            switch widgetKind {
            case .marketCountdown:
                if let eval = activeEvaluation {
                    HStack {
                        Text("\(eval.shortCode) · \(eval.status.shortTitleZh)")
                            .font(.system(size: watchSize == .mm40 ? 11 : 12, weight: .bold))
                            .foregroundStyle(faceTheme == .accented ? activeAccent : MarketTheme.statusColor(for: eval.status))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let target = eval.primaryCountdownTarget, !eval.calendarStale {
                            SafeCountdownText(
                                startDate: eval.evaluatedAt,
                                targetDate: target,
                                pausedFallbackText: MarketFormatters.countdownString(from: eval.evaluatedAt, to: target, includeSeconds: false),
                                showSeconds: previewShowSeconds,
                                isLuminanceReduced: simulateAOD
                            )
                            .font(.system(size: watchSize == .mm40 ? 11 : 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                        }
                    }

                    if let session = eval.currentSession {
                        let openStr = MarketFormatters.timeString(session.start, mode: appState.config.displayTimezone, exchangeTimeZone: eval.timeZone)
                        let closeStr = MarketFormatters.timeString(session.end, mode: appState.config.displayTimezone, exchangeTimeZone: eval.timeZone)
                        Text("时段 \(openStr)–\(closeStr) (\(MarketFormatters.timezoneLabel(mode: appState.config.displayTimezone, exchangeTimeZone: eval.timeZone)))")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)
                    } else if let nextOpen = eval.nextRegularOpen {
                        Text("下次开盘 \(MarketFormatters.dateTimeShortString(nextOpen, mode: appState.config.displayTimezone, exchangeTimeZone: eval.timeZone))")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)
                    }

                    if let idx = primaryMarketIndex {
                        rectangularQuoteLine(meta: idx.meta, snap: idx.snapshot, exchangeTZ: eval.timeZone)
                    }
                }

            case .indexChange:
                let tz = activeEvaluation?.timeZone ?? TimeZone(identifier: activeInstrument.marketId.defaultTimezoneIdentifier) ?? .gmt
                HStack {
                    Text(activeInstrument.displayNameZh)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(faceTheme == .accented ? activeAccent : .white)
                        .lineLimit(1)
                    Spacer()
                    Text(activeInstrument.id.venueMIC)
                        .font(.system(size: 9))
                        .foregroundStyle(.white.opacity(0.6))
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(MarketFormatters.priceString(activeSnapshot?.price, isIndex: activeInstrument.isIndex, hidden: !appState.config.showPrice))
                        .font(.system(size: 15, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                    Spacer()
                    let delta = activeSnapshot?.changePercent ?? activeSnapshot?.change
                    Text("\(MarketTheme.trendSymbol(for: delta)) \(MarketFormatters.changePercentString(activeSnapshot?.changePercent))")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(tintedColor(MarketTheme.trendColor(for: delta, convention: previewColorConvention)))
                }
                Text(quoteFooterLine(snap: activeSnapshot, exchangeTZ: tz))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)

            case .watchlistSummary:
                let rows = Array(selectableInstruments.prefix(3))
                ForEach(rows) { meta in
                    let snap = appState.snapshots[meta.id]
                    let delta = snap?.changePercent ?? snap?.change
                    HStack(spacing: 4) {
                        Text(meta.displayNameZh)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        if appState.config.showPrice {
                            Text(MarketFormatters.priceString(snap?.price, isIndex: meta.isIndex, hidden: false))
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1)
                        }
                        Text("\(MarketTheme.trendSymbol(for: delta)) \(MarketFormatters.changePercentString(snap?.changePercent))")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(tintedColor(MarketTheme.trendColor(for: delta, convention: previewColorConvention)))
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(width: size.width, height: size.height, alignment: .leading)
        .background(Color.white.opacity(simulateAOD ? 0.06 : 0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private var inlinePreview: some View {
        let text: String = {
            switch widgetKind {
            case .marketCountdown:
                guard let eval = activeEvaluation else { return "市场时钟" }
                if let target = eval.primaryCountdownTarget, !eval.calendarStale {
                    let cd = MarketFormatters.countdownString(
                        from: eval.evaluatedAt,
                        to: target,
                        includeSeconds: previewShowSeconds && !simulateAOD
                    )
                    return "\(eval.shortCode) \(eval.status.shortTitleZh) \(cd)"
                }
                return "\(eval.shortCode) \(eval.status.shortTitleZh)"
            case .indexChange, .watchlistSummary:
                let delta = activeSnapshot?.changePercent ?? activeSnapshot?.change
                let sym = MarketTheme.trendSymbol(for: delta)
                let pct = MarketFormatters.changePercentString(activeSnapshot?.changePercent)
                return "\(activeInstrument.displayNameZh) \(sym) \(pct)"
            }
        }()

        HStack(spacing: 5) {
            Image(systemName: widgetKind == .marketCountdown
                  ? MarketTheme.statusSystemImage(for: activeEvaluation?.status ?? .unknown)
                  : "chart.line.uptrend.xyaxis")
                .font(.caption2)
                .foregroundStyle(faceTheme == .accented ? activeAccent : .white.opacity(0.85))
            Text(text)
                .font(.system(size: watchSize == .mm40 ? 11.5 : 12.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(faceTheme == .accented ? activeAccent : .white)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: watchSize.inlineWidth)
        .background(Color.white.opacity(simulateAOD ? 0.05 : 0.11), in: Capsule())
    }

    @ViewBuilder
    private var cornerPreview: some View {
        let diameter = watchSize.cornerDiameter
        let accent = faceTheme == .accented ? activeAccent : Color.orange
        let primaryLabel: String = {
            if widgetKind == .marketCountdown, let eval = activeEvaluation {
                return eval.shortCode
            }
            return shortInstrumentTag(activeInstrument)
        }()
        let secondaryLabel: String = {
            if widgetKind == .marketCountdown, let eval = activeEvaluation {
                if let target = eval.primaryCountdownTarget, !eval.calendarStale {
                    return MarketFormatters.countdownString(from: eval.evaluatedAt, to: target, includeSeconds: false)
                }
                return eval.status.shortTitleZh
            }
            return MarketFormatters.changePercentString(activeSnapshot?.changePercent)
        }()

        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(simulateAOD ? 0.05 : 0.10))

            Circle()
                .trim(from: 0.05, to: 0.28)
                .stroke(accent.opacity(0.85), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .frame(width: diameter * 1.1, height: diameter * 1.1)
                .offset(x: diameter * 0.25, y: diameter * 0.25)

            VStack(alignment: .trailing, spacing: 1) {
                Text(primaryLabel)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(accent)
                Text(secondaryLabel)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .padding(10)
        }
        .frame(width: diameter, height: diameter * 0.72)
        .clipped()
    }

    // MARK: - Helpers

    private func rectangularQuoteLine(
        meta: InstrumentMetadata,
        snap: QuoteSnapshot?,
        exchangeTZ: TimeZone
    ) -> some View {
        let delta = snap?.changePercent ?? snap?.change
        return HStack(spacing: 4) {
            Text(meta.displayNameZh)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
            if let snap, snap.quality != .unavailable {
                Text("\(MarketTheme.trendSymbol(for: delta)) \(MarketFormatters.changePercentString(snap.changePercent))")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(tintedColor(MarketTheme.trendColor(for: delta, convention: previewColorConvention)))
                Spacer(minLength: 2)
                Text(MarketFormatters.timeString(snap.sourceTimestamp, mode: appState.config.displayTimezone, exchangeTimeZone: exchangeTZ))
                    .font(.system(size: 9).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.6))
            } else {
                Spacer(minLength: 2)
                Text(appState.config.providerMode == .clockOnly ? "纯时钟模式" : "暂无行情")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
    }

    private func quoteFooterLine(snap: QuoteSnapshot?, exchangeTZ: TimeZone) -> String {
        guard let snap, snap.quality != .unavailable else {
            return appState.config.providerMode == .clockOnly ? "纯时钟模式 · 无行情请求" : "暂无真实行情"
        }
        let ts = MarketFormatters.timeString(snap.sourceTimestamp, mode: appState.config.displayTimezone, exchangeTimeZone: exchangeTZ)
        return "行情 \(ts) · \(snap.quality.localizedLabelZh(delaySeconds: snap.delaySeconds))"
    }

    private func tintedColor(_ base: Color) -> Color {
        if faceTheme == .accented {
            return activeAccent
        }
        return base
    }

    private func shortInstrumentTag(_ meta: InstrumentMetadata) -> String {
        if meta.isIndex {
            return String(meta.displayNameZh.prefix(3))
        }
        return meta.id.symbol
    }
}
