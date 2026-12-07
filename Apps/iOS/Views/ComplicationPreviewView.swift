import MarketCore
import MarketUI
import SwiftUI

private enum PreviewWidgetKind: String, CaseIterable, Identifiable {
    case marketClockQuick
    case marketCountdown
    case indexChange
    case watchlistSummary

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .marketClockQuick: return "股市时钟"
        case .marketCountdown: return "市场倒计时"
        case .indexChange: return "个股涨跌"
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
        case .mm40: return 58
        case .mm49: return 68
        }
    }

    var rectangularSize: CGSize {
        switch self {
        case .mm40: return CGSize(width: 170, height: 70)
        case .mm49: return CGSize(width: 198, height: 80)
        }
    }

    var inlineWidth: CGFloat {
        switch self {
        case .mm40: return 190
        case .mm49: return 230
        }
    }

    var cornerDiameter: CGFloat {
        switch self {
        case .mm40: return 82
        case .mm49: return 94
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

private enum USPhasePreviewOption: String, CaseIterable, Identifiable {
    case live
    case overnight
    case preMarket
    case regular
    case afterHours

    var id: String { rawValue }

    var label: String {
        switch self {
        case .live: return "实时"
        case .overnight: return "夜盘"
        case .preMarket: return "早盘"
        case .regular: return "盘中"
        case .afterHours: return "盘后"
        }
    }
}

struct ComplicationPreviewView: View {
    @EnvironmentObject private var appState: CompanionAppState

    @State private var widgetKind: PreviewWidgetKind = .marketClockQuick
    @State private var selectedMarket: MarketID = .xnas
    @State private var includeOvernight: Bool = true
    @State private var usPhasePreview: USPhasePreviewOption = .live
    @State private var showExchangeLocalTime: Bool = true
    @State private var stockCount: Int = 2
    @State private var firstStockID: InstrumentID = InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "AAPL")
    @State private var secondStockID: InstrumentID = InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "NVDA")
    @State private var changeFormat: ChangeDisplayFormat = .percent
    @State private var complicationStyle: ComplicationStyle = .ringStocks

    @State private var watchSize: PreviewWatchSize = .mm49
    @State private var faceTheme: PreviewFaceTheme = .dark
    @State private var accentOptionIndex: Int = 0
    @State private var previewColorConvention: ColorConvention = .chinaRedUp
    @State private var simulateAOD: Bool = false
    @State private var previewShowSeconds: Bool = true
    @State private var useDemoQuotesWhenEmpty: Bool = true
    @State private var demoSnapshots: [InstrumentID: QuoteSnapshot] = [:]

    @State private var syncedInitialPreferences = false
    @State private var isSyncingToWatch = false
    @State private var syncFeedbackMessage: String?

    private let accentChoices: [(name: String, color: Color)] = [
        ("琥珀金", .orange),
        ("冰川蓝", .cyan),
        ("翠绿", .green),
        ("朱砂红", .red)
    ]

    private var activeAccent: Color {
        accentChoices[accentOptionIndex % accentChoices.count].color
    }

    private var selectableInstruments: [InstrumentMetadata] {
        let tracked = appState.config.watchlist + appState.config.indexList
        var seen = Set<InstrumentID>()
        var result: [InstrumentMetadata] = []
        for id in tracked where seen.insert(id).inserted {
            result.append(appState.metadata(for: id))
        }
        for fallback in DefaultCatalog.allInstruments where seen.insert(fallback.id).inserted {
            result.append(fallback)
        }
        return result
    }

    private var configuredStockIDs: [InstrumentID] {
        switch max(0, min(2, stockCount)) {
        case 0:
            return []
        case 1:
            return [firstStockID]
        default:
            if firstStockID == secondStockID {
                return [firstStockID]
            }
            return [firstStockID, secondStockID]
        }
    }

    private var configuredStocks: [InstrumentMetadata] {
        configuredStockIDs.map { appState.metadata(for: $0) }
    }

    private var activeInstrument: InstrumentMetadata {
        appState.metadata(for: firstStockID)
    }

    private var activeEvaluation: MarketEvaluation? {
        let now = Date()
        if selectedMarket == .xnas {
            let previewDate = simulatedUSDate(for: usPhasePreview, fallbackNow: now)
            return appState.evaluateMarket(.xnas, at: previewDate, includeOvernight: includeOvernight)
                ?? appState.evaluations[.xnas]
        }
        return appState.evaluateMarket(selectedMarket, at: now, includeOvernight: includeOvernight)
            ?? appState.evaluations[selectedMarket]
    }

    private var isSimulatedPhaseActive: Bool {
        selectedMarket == .xnas && usPhasePreview != .live
    }

    private var availableUSPhaseOptions: [USPhasePreviewOption] {
        includeOvernight
            ? USPhasePreviewOption.allCases
            : [.live, .preMarket, .regular, .afterHours]
    }

    private var hasUnsavedComplicationChanges: Bool {
        let cfg = appState.config
        let targetStocks = configuredStockIDs
        return cfg.complicationMarket != selectedMarket
            || cfg.usIncludeOvernight != includeOvernight
            || cfg.complicationShowExchangeTime != showExchangeLocalTime
            || cfg.complicationStockCount != stockCount
            || Array(cfg.complicationStocks.prefix(targetStocks.count)) != targetStocks
            || cfg.complicationChangeFormat != changeFormat
            || cfg.complicationStyle != complicationStyle
            || cfg.colorConvention != previewColorConvention
    }

    private var hasAnySampleQuoteFallback: Bool {
        guard useDemoQuotesWhenEmpty || appState.config.providerMode == .demoPreview else { return false }
        return configuredStockIDs.contains { appState.snapshots[$0] == nil && demoSnapshots[$0] != nil }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    manualAddNoticeBanner
                    complicationConfigPanel
                    complicationPreviewCanvas
                    labAppearancePanel
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("表盘配置与预览")
            .onAppear {
                if !syncedInitialPreferences {
                    loadFromConfig()
                    syncedInitialPreferences = true
                }
            }
            .task(id: "\(firstStockID.rawValue)|\(secondStockID.rawValue)|\(useDemoQuotesWhenEmpty)") {
                await refreshDemoPreviewQuotesIfNeeded()
            }
            .onChange(of: includeOvernight) { _, newValue in
                if !newValue && usPhasePreview == .overnight {
                    usPhasePreview = .live
                }
            }
            .onChange(of: selectedMarket) { _, newMarket in
                if newMarket != .xnas {
                    usPhasePreview = .live
                }
            }
            .onChange(of: appState.config) { _, _ in
                if !isSyncingToWatch {
                    loadFromConfig()
                }
            }
        }
    }

    // MARK: - Banners & Panels

    private var manualAddNoticeBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "applewatch.watchface")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 3) {
                Text("保存配置后将同步到 Apple Watch 静态组件「股市时钟与自选」。")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("首次安装需先在手表点击打开 MarketWrist App，再长按表盘滑到 M → MarketWrist 手动添加槽位。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var complicationConfigPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("手表表盘配置")
                    .font(.headline)
                Spacer()
                if hasUnsavedComplicationChanges {
                    Text("未同步")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("表盘显示风格")
                    .font(.subheadline)
                Picker("表盘显示风格", selection: $complicationStyle) {
                    ForEach(ComplicationStyle.allCases, id: \.self) { style in
                        Text(style.localizedTitleZh).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                Text(complicationStyle.shortDescriptionZh)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Text("目标市场")
                    .font(.subheadline)
                Spacer()
                Picker("目标市场", selection: $selectedMarket) {
                    ForEach(MarketID.allCases) { market in
                        Text(market.shortCode).tag(market)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 250)
            }

            Toggle("美股夜盘时段 (20:00–04:00 ET)", isOn: $includeOvernight)
                .font(.subheadline)

            if selectedMarket == .xnas {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("美股时段状态预览")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(includeOvernight ? "含夜盘四段" : "三段不含夜盘")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Picker("美股时段状态预览", selection: $usPhasePreview) {
                        ForEach(availableUSPhaseOptions) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            Toggle("表盘显示市场当地时间", isOn: $showExchangeLocalTime)
                .font(.subheadline)

            VStack(alignment: .leading, spacing: 6) {
                Text("表盘显示股票数量")
                    .font(.subheadline)
                Picker("表盘显示股票数量", selection: $stockCount) {
                    Text("0 只（纯时钟）").tag(0)
                    Text("1 只股票").tag(1)
                    Text("2 只股票").tag(2)
                }
                .pickerStyle(.segmented)
            }

            if stockCount >= 1 {
                HStack {
                    Text("股票 1")
                        .font(.subheadline)
                    Spacer()
                    Picker("股票 1", selection: $firstStockID) {
                        ForEach(selectableInstruments) { meta in
                            Text("\(meta.displayNameZh) (\(meta.id.symbol))").tag(meta.id)
                        }
                    }
                    .pickerStyle(.menu)
                }
            }

            if stockCount >= 2 {
                HStack {
                    Text("股票 2")
                        .font(.subheadline)
                    Spacer()
                    Picker("股票 2", selection: $secondStockID) {
                        ForEach(selectableInstruments) { meta in
                            Text("\(meta.displayNameZh) (\(meta.id.symbol))").tag(meta.id)
                        }
                    }
                    .pickerStyle(.menu)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("涨跌显示格式")
                    .font(.subheadline)
                Picker("涨跌显示格式", selection: $changeFormat) {
                    ForEach(ChangeDisplayFormat.allCases, id: \.self) { fmt in
                        Text(fmt.localizedTitleZh).tag(fmt)
                    }
                }
                .pickerStyle(.segmented)
            }

            Button {
                Task { await saveAndSyncConfiguration() }
            } label: {
                HStack(spacing: 8) {
                    if isSyncingToWatch {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: "applewatch.radiowaves.left.and.right")
                    }
                    Text("保存到手表表盘配置并同步")
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isSyncingToWatch)

            if let syncFeedbackMessage {
                Label(syncFeedbackMessage, systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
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
                Text("\(watchSize.label) · \(simulateAOD ? "AOD 低亮" : (isSimulatedPhaseActive ? "真实日历状态模拟" : "常亮交互"))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if hasAnySampleQuoteFallback {
                Text("注：当前为未拉取实盘缓存标的叠加了 DEMO_PREVIEW 样例报价用于格式预览；表盘真实运行按设置的数据源获取。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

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

    private var labAppearancePanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("预览外观与实验室参数")
                .font(.headline)

            Picker("组件类型", selection: $widgetKind) {
                ForEach(PreviewWidgetKind.allCases) { kind in
                    Text(kind.shortTitle).tag(kind)
                }
            }
            .pickerStyle(.segmented)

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

            Toggle("无缓存行情时用样例预览涨跌格式", isOn: $useDemoQuotesWhenEmpty)
                .font(.subheadline)

            Toggle("AOD 低亮度常亮模拟（隐藏秒数、降饱和）", isOn: $simulateAOD)
                .font(.subheadline)

            Toggle("倒计时显示秒数（实时非 AOD 生效）", isOn: $previewShowSeconds)
                .font(.subheadline)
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
        let progress = activeEvaluation?.ringProgress ?? 0.0
        let ringColor: Color = (faceTheme == .accented)
            ? activeAccent
            : (activeEvaluation.map { MarketTheme.statusColor(for: $0.status) } ?? .accentColor)

        ZStack {
            Circle()
                .fill(Color.white.opacity(simulateAOD ? 0.05 : 0.12))

            Circle()
                .stroke(ringColor.opacity(0.25), lineWidth: 4.5)
                .padding(3)

            Circle()
                .trim(from: 0, to: CGFloat(min(max(progress, 0.05), 1.0)))
                .stroke(ringColor, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(3)

            if (widgetKind == .marketClockQuick || widgetKind == .marketCountdown), let eval = activeEvaluation {
                let guidance = eval.phaseGuidance
                let rem = (guidance.nextEventDate ?? eval.primaryCountdownTarget).map {
                    MarketFormatters.ultraCompactCountdownString(from: eval.evaluatedAt, to: $0)
                } ?? "--"

                VStack(spacing: 0) {
                    Text(guidance.compactPhaseBadgeZh)
                        .font(.system(size: watchSize == .mm40 ? 10 : 11, weight: .bold))
                        .foregroundStyle(faceTheme == .accented ? activeAccent : MarketTheme.statusColor(for: eval.status))
                        .lineLimit(1)
                    Text(rem)
                        .font(.system(size: watchSize == .mm40 ? 9 : 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                    Text(eval.marketId.singleCharTag)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(faceTheme == .accented ? activeAccent : MarketTheme.statusColor(for: eval.status))
                        .lineLimit(1)
                }
                .padding(.horizontal, 6)
            } else {
                let snap = previewSnapshot(for: activeInstrument.id)
                let delta = snap?.changePercent ?? snap?.change
                let color = tintedColor(MarketTheme.trendColor(for: delta, convention: previewColorConvention))
                VStack(spacing: 1) {
                    Text(shortInstrumentTag(activeInstrument))
                        .font(.system(size: watchSize == .mm40 ? 9 : 10, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(snap.map { MarketFormatters.changeDisplayString(snapshot: $0, isIndex: activeInstrument.isIndex, format: changeFormat) } ?? "--")
                        .font(.system(size: watchSize == .mm40 ? 9 : 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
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
            case .marketClockQuick, .marketCountdown:
                if let eval = activeEvaluation {
                    let guidance = eval.phaseGuidance
                    let statusColor = faceTheme == .accented ? activeAccent : MarketTheme.statusColor(for: eval.status)
                    let localHHmm = MarketFormatters.timeString(eval.evaluatedAt, mode: .exchange, exchangeTimeZone: eval.timeZone)
                    let endHHmm = (guidance.nextEventDate ?? eval.primaryCountdownTarget).map {
                        MarketFormatters.timeString(
                            $0,
                            mode: showExchangeLocalTime ? .exchange : appState.config.displayTimezone,
                            exchangeTimeZone: eval.timeZone
                        )
                    } ?? "--:--"
                    let rem = (guidance.nextEventDate ?? eval.primaryCountdownTarget).map {
                        MarketFormatters.compactCountdownString(from: eval.evaluatedAt, to: $0)
                    } ?? "--"

                    switch complicationStyle {
                    case .ringStocks:
                        HStack(alignment: .center, spacing: 8) {
                            ZStack {
                                Circle()
                                    .stroke(statusColor.opacity(0.25), lineWidth: 4)
                                Circle()
                                    .trim(from: 0, to: CGFloat(min(max(eval.ringProgress, 0.05), 1.0)))
                                    .stroke(statusColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                                VStack(spacing: -1) {
                                    Text(guidance.compactPhaseBadgeZh)
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(statusColor)
                                    Text(
                                        (guidance.nextEventDate ?? eval.primaryCountdownTarget).map {
                                            MarketFormatters.ultraCompactCountdownString(from: eval.evaluatedAt, to: $0)
                                        } ?? "--"
                                    )
                                    .font(.system(size: 8.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    Text(eval.marketId.singleCharTag)
                                        .font(.system(size: 7.5, weight: .bold))
                                        .foregroundStyle(statusColor)
                                }
                            }
                            .frame(width: 48, height: 48)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    if showExchangeLocalTime {
                                        Text(localHHmm)
                                            .font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
                                            .foregroundStyle(.white)
                                        Text("→\(endHHmm)")
                                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(statusColor)
                                    } else {
                                        Text("\(eval.shortCode) →\(endHHmm)")
                                            .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                                            .foregroundStyle(statusColor)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .lineLimit(1)

                                if configuredStocks.count >= 2 {
                                    ForEach(Array(configuredStocks.prefix(2))) { stock in
                                        rectangularQuoteLine(meta: stock, snap: previewSnapshot(for: stock.id))
                                    }
                                } else if let singleStock = configuredStocks.first {
                                    Text("\(guidance.nextEventLabelZh) \(rem)")
                                        .font(.system(size: 9.5).monospacedDigit())
                                        .foregroundStyle(.white.opacity(0.76))
                                        .lineLimit(1)
                                    rectangularQuoteLine(meta: singleStock, snap: previewSnapshot(for: singleStock.id))
                                } else {
                                    Text("\(guidance.nextEventLabelZh) \(rem)")
                                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text(secondaryPhaseSummary(eval: eval, guidance: guidance))
                                        .font(.system(size: 9.5).monospacedDigit())
                                        .foregroundStyle(.white.opacity(0.75))
                                        .lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                    case .splitClockStocks:
                        HStack(alignment: .center, spacing: 6) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(showExchangeLocalTime ? localHHmm : rem)
                                    .font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text("\(eval.marketId.singleCharTag)·\(guidance.phaseBadgeZh)")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(statusColor)
                                    .lineLimit(1)
                                Text("\(guidance.nextEventLabelZh)\(rem)")
                                    .font(.system(size: 9).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.72))
                                    .lineLimit(1)
                            }
                            .frame(width: 56, alignment: .leading)

                            Rectangle()
                                .fill(Color.white.opacity(0.25))
                                .frame(width: 1)
                                .padding(.vertical, 3)

                            VStack(alignment: .leading, spacing: 2) {
                                if !configuredStocks.isEmpty {
                                    ForEach(Array(configuredStocks.prefix(2))) { stock in
                                        rectangularQuoteLine(meta: stock, snap: previewSnapshot(for: stock.id))
                                    }
                                } else {
                                    Text("→\(endHHmm)")
                                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(.white)
                                    Text(secondaryPhaseSummary(eval: eval, guidance: guidance))
                                        .font(.system(size: 9.5).monospacedDigit())
                                        .foregroundStyle(.white.opacity(0.75))
                                        .lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                    case .timelineBar:
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text("\(eval.shortCode)·\(guidance.phaseBadgeZh)")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(statusColor)
                                Spacer()
                                Text(showExchangeLocalTime ? localHHmm : "→\(endHHmm)")
                                    .font(.system(size: 11.5, weight: .bold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(.white)
                            }
                            HStack(spacing: 5) {
                                ProgressView(value: eval.ringProgress, total: 1.0)
                                    .progressViewStyle(.linear)
                                    .tint(statusColor)
                                Text("\(guidance.nextEventLabelZh)\(rem)")
                                    .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                            }
                            if !configuredStocks.isEmpty {
                                HStack(spacing: 6) {
                                    ForEach(Array(configuredStocks.prefix(2))) { stock in
                                        let snap = previewSnapshot(for: stock.id)
                                        let delta = (changeFormat == .amount) ? (snap?.change ?? snap?.changePercent) : (snap?.changePercent ?? snap?.change)
                                        let compactFmt: ChangeDisplayFormat = (changeFormat == .both) ? .percent : changeFormat
                                        HStack(spacing: 2) {
                                            Text(stock.isIndex ? stock.displayNameZh : stock.id.symbol)
                                                .foregroundStyle(.white.opacity(0.9))
                                            Text(snap.map { MarketFormatters.changeDisplayString(snapshot: $0, isIndex: stock.isIndex, format: compactFmt) } ?? "--")
                                                .foregroundStyle(tintedColor(MarketTheme.trendColor(for: delta, convention: previewColorConvention)))
                                        }
                                        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                        .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                            } else {
                                Text("切段 \(endHHmm) · \(secondaryPhaseSummary(eval: eval, guidance: guidance))")
                                    .font(.system(size: 9.5).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.75))
                                    .lineLimit(1)
                            }
                        }

                    case .classicCompact:
                        HStack(spacing: 4) {
                            Text("\(eval.shortCode)·\(guidance.phaseBadgeZh)")
                                .font(.system(size: watchSize == .mm40 ? 10.5 : 11.5, weight: .bold))
                                .foregroundStyle(statusColor)
                                .lineLimit(1)
                                .layoutPriority(1)

                            if showExchangeLocalTime {
                                Text(localHHmm)
                                    .font(.system(size: watchSize == .mm40 ? 10 : 10.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.84))
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 2)

                            if let target = guidance.nextEventDate ?? eval.primaryCountdownTarget, !eval.calendarStale {
                                countdownView(eval: eval, target: target)
                                    .font(.system(size: watchSize == .mm40 ? 10 : 11, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                            }
                        }

                        if configuredStocks.count >= 2 {
                            ForEach(Array(configuredStocks.prefix(2))) { stock in
                                rectangularQuoteLine(meta: stock, snap: previewSnapshot(for: stock.id))
                            }
                        } else if let singleStock = configuredStocks.first {
                            Text("\(guidance.nextEventLabelZh) \(rem) · \(secondaryPhaseSummary(eval: eval, guidance: guidance))")
                                .font(.system(size: 9.5).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.76))
                                .lineLimit(1)
                            rectangularQuoteLine(meta: singleStock, snap: previewSnapshot(for: singleStock.id))
                        } else {
                            Text("\(guidance.nextEventLabelZh) \(rem)")
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            pureClockFooterView(eval: eval)
                        }
                    }
                }

            case .indexChange:
                let snap = previewSnapshot(for: activeInstrument.id)
                let tz = activeEvaluation?.timeZone ?? TimeZone(identifier: activeInstrument.marketId.defaultTimezoneIdentifier) ?? .gmt
                HStack {
                    Text(activeInstrument.displayNameZh)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(faceTheme == .accented ? activeAccent : .white)
                        .lineLimit(1)
                    Spacer()
                    if showExchangeLocalTime {
                        Text(MarketFormatters.exchangeLocalClockString(date: Date(), marketId: activeInstrument.marketId, exchangeTimeZone: tz))
                            .font(.system(size: 9.5).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.7))
                    } else {
                        Text(activeInstrument.id.venueMIC)
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(MarketFormatters.priceString(snap?.price, isIndex: activeInstrument.isIndex, hidden: !appState.config.showPrice))
                        .font(.system(size: 14, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                    Spacer()
                    let delta = (changeFormat == .amount) ? (snap?.change ?? snap?.changePercent) : (snap?.changePercent ?? snap?.change)
                    let formattedChange = snap.map { MarketFormatters.changeDisplayString(snapshot: $0, isIndex: activeInstrument.isIndex, format: changeFormat) } ?? "--"
                    Text("\(MarketTheme.trendSymbol(for: delta)) \(formattedChange)")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(tintedColor(MarketTheme.trendColor(for: delta, convention: previewColorConvention)))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                Text(quoteFooterLine(snap: snap, exchangeTZ: tz))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)

            case .watchlistSummary:
                let rows = configuredStocks.isEmpty ? Array(selectableInstruments.prefix(2)) : configuredStocks
                if let eval = activeEvaluation {
                    HStack(spacing: 4) {
                        Text("\(eval.shortCode)·\(eval.phaseGuidance.phaseBadgeZh)")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(faceTheme == .accented ? activeAccent : MarketTheme.statusColor(for: eval.status))
                        Spacer()
                        if showExchangeLocalTime {
                            Text(MarketFormatters.exchangeLocalClockString(date: eval.evaluatedAt, marketId: eval.marketId, exchangeTimeZone: eval.timeZone))
                                .font(.system(size: 9.5).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                }
                ForEach(rows) { meta in
                    rectangularQuoteLine(meta: meta, snap: previewSnapshot(for: meta.id))
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(width: size.width, height: size.height, alignment: .leading)
        .background(Color.white.opacity(simulateAOD ? 0.06 : 0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private var inlinePreview: some View {
        let text: String = {
            switch widgetKind {
            case .marketClockQuick, .marketCountdown:
                guard let eval = activeEvaluation else { return "股市时钟" }
                let guidance = eval.phaseGuidance
                let localHHmm = MarketFormatters.timeString(eval.evaluatedAt, mode: .exchange, exchangeTimeZone: eval.timeZone)
                if let target = guidance.nextEventDate ?? eval.primaryCountdownTarget, !eval.calendarStale {
                    let cd = MarketFormatters.compactCountdownString(from: eval.evaluatedAt, to: target)
                    if showExchangeLocalTime {
                        return "\(eval.marketId.singleCharTag)\(guidance.phaseBadgeZh) \(localHHmm) \(guidance.nextEventLabelZh)\(cd)"
                    }
                    return "\(eval.shortCode)\(guidance.phaseBadgeZh) \(guidance.nextEventLabelZh)\(cd)"
                }
                return showExchangeLocalTime ? "\(eval.shortCode)\(guidance.phaseBadgeZh) \(localHHmm)" : "\(eval.shortCode)\(guidance.phaseBadgeZh)"
            case .indexChange, .watchlistSummary:
                let snap = previewSnapshot(for: activeInstrument.id)
                let delta = (changeFormat == .amount) ? (snap?.change ?? snap?.changePercent) : (snap?.changePercent ?? snap?.change)
                let sym = MarketTheme.trendSymbol(for: delta)
                let changeText = snap.map { MarketFormatters.changeDisplayString(snapshot: $0, isIndex: activeInstrument.isIndex, format: changeFormat) } ?? "--"
                return "\(activeInstrument.displayNameZh) \(sym) \(changeText)"
            }
        }()

        HStack(spacing: 5) {
            Image(systemName: (widgetKind == .marketClockQuick || widgetKind == .marketCountdown)
                  ? MarketTheme.statusSystemImage(for: activeEvaluation?.status ?? .unknown)
                  : "chart.line.uptrend.xyaxis")
                .font(.caption2)
                .foregroundStyle(faceTheme == .accented ? activeAccent : .white.opacity(0.85))
            Text(text)
                .font(.system(size: watchSize == .mm40 ? 11 : 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(faceTheme == .accented ? activeAccent : .white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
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
            if (widgetKind == .marketClockQuick || widgetKind == .marketCountdown), let eval = activeEvaluation {
                return eval.marketId.singleCharTag
            }
            return shortInstrumentTag(activeInstrument)
        }()
        let secondaryLabel: String = {
            if (widgetKind == .marketClockQuick || widgetKind == .marketCountdown), let eval = activeEvaluation {
                let guidance = eval.phaseGuidance
                if showExchangeLocalTime {
                    return MarketFormatters.timeString(eval.evaluatedAt, mode: .exchange, exchangeTimeZone: eval.timeZone)
                }
                if let target = guidance.nextEventDate ?? eval.primaryCountdownTarget {
                    return MarketFormatters.ultraCompactCountdownString(from: eval.evaluatedAt, to: target)
                }
                return guidance.compactPhaseBadgeZh
            }
            let snap = previewSnapshot(for: activeInstrument.id)
            return snap.map { MarketFormatters.changeDisplayString(snapshot: $0, isIndex: activeInstrument.isIndex, format: changeFormat) } ?? "--"
        }()
        let arcHint: String = {
            if (widgetKind == .marketClockQuick || widgetKind == .marketCountdown), let eval = activeEvaluation {
                let guidance = eval.phaseGuidance
                if let target = guidance.nextEventDate ?? eval.primaryCountdownTarget, !eval.calendarStale {
                    let cd = MarketFormatters.ultraCompactCountdownString(from: eval.evaluatedAt, to: target)
                    return "\(guidance.compactPhaseBadgeZh) ━━ \(cd)"
                }
                return guidance.compactPhaseBadgeZh
            }
            return activeInstrument.displayNameZh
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
                Text(arcHint)
                    .font(.system(size: 7.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                Text(primaryLabel)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(accent)
                Text(secondaryLabel)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .padding(8)
        }
        .frame(width: diameter, height: diameter * 0.76)
        .clipped()
    }

    // MARK: - Helpers

    @ViewBuilder
    private func countdownView(eval: MarketEvaluation, target: Date) -> some View {
        let shouldTick = !isSimulatedPhaseActive && previewShowSeconds && !simulateAOD && target.timeIntervalSince(eval.evaluatedAt) <= 86_400
        if shouldTick {
            SafeCountdownText(
                startDate: eval.evaluatedAt,
                targetDate: target,
                pausedFallbackText: MarketFormatters.countdownString(from: eval.evaluatedAt, to: target, includeSeconds: false),
                showSeconds: true,
                isLuminanceReduced: simulateAOD
            )
        } else {
            Text(compactDurationClock(from: eval.evaluatedAt, to: target))
        }
    }

    private func compactDurationClock(from now: Date, to target: Date) -> String {
        let seconds = target.timeIntervalSince(now)
        guard seconds.isFinite, seconds > 0 else { return "00:00" }
        if seconds < 86_400 {
            let totalMins = Int(seconds) / 60
            let h = totalMins / 60
            let m = totalMins % 60
            return String(format: "%02d:%02d", h, m)
        }
        return MarketFormatters.countdownString(from: now, to: target, includeSeconds: false)
    }

    private func rectangularQuoteLine(
        meta: InstrumentMetadata,
        snap: QuoteSnapshot?
    ) -> some View {
        let delta = (changeFormat == .amount) ? (snap?.change ?? snap?.changePercent) : (snap?.changePercent ?? snap?.change)
        return HStack(spacing: 4) {
            Text(meta.isIndex ? meta.displayNameZh : meta.id.symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
            Spacer(minLength: 2)
            if let snap, snap.quality != .unavailable {
                if appState.config.showPrice && changeFormat != .both {
                    Text(MarketFormatters.priceString(snap.price, isIndex: meta.isIndex, hidden: false))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                }
                let changeText = MarketFormatters.changeDisplayString(snapshot: snap, isIndex: meta.isIndex, format: changeFormat)
                Text("\(MarketTheme.trendSymbol(for: delta)) \(changeText)")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(tintedColor(MarketTheme.trendColor(for: delta, convention: previewColorConvention)))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            } else {
                Text(appState.config.providerMode == .clockOnly ? "纯时钟" : "暂无行情")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
            }
        }
    }

    private func secondaryPhaseSummary(eval: MarketEvaluation, guidance: PhaseGuidance) -> String {
        if let secLabel = guidance.secondaryEventLabelZh,
           let secDate = guidance.secondaryEventDate {
            let t = MarketFormatters.timeString(secDate, mode: appState.config.displayTimezone, exchangeTimeZone: eval.timeZone)
            let tzLabel = MarketFormatters.timezoneLabel(mode: appState.config.displayTimezone, exchangeTimeZone: eval.timeZone)
            return "\(secLabel) \(t) · \(tzLabel)"
        }
        if let open = eval.nextRegularOpen, let close = eval.finalRegularClose, close > open {
            let o = MarketFormatters.timeString(open, mode: appState.config.displayTimezone, exchangeTimeZone: eval.timeZone)
            let c = MarketFormatters.timeString(close, mode: appState.config.displayTimezone, exchangeTimeZone: eval.timeZone)
            return "开 \(o) · 收 \(c)"
        }
        return eval.specialReason ?? MarketFormatters.timezoneLabel(mode: appState.config.displayTimezone, exchangeTimeZone: eval.timeZone)
    }

    @ViewBuilder
    private func pureClockFooterView(eval: MarketEvaluation) -> some View {
        if let progress = eval.phaseProgress, eval.status.isTradingActive, !eval.calendarStale {
            HStack(spacing: 6) {
                ProgressView(value: min(max(progress, 0), 1))
                    .progressViewStyle(.linear)
                    .tint(faceTheme == .accented ? activeAccent : MarketTheme.statusColor(for: eval.status))
                Text(MarketFormatters.timezoneLabel(mode: appState.config.displayTimezone, exchangeTimeZone: eval.timeZone))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
            }
        } else {
            Text(eval.specialReason ?? "交易日 \(eval.tradeDate.isEmpty ? "--" : eval.tradeDate) · \(MarketFormatters.timezoneLabel(mode: appState.config.displayTimezone, exchangeTimeZone: eval.timeZone))")
                .font(.system(size: 9.5).monospacedDigit())
                .foregroundStyle(.white.opacity(0.65))
                .lineLimit(1)
        }
    }

    private func quoteFooterLine(snap: QuoteSnapshot?, exchangeTZ: TimeZone) -> String {
        guard let snap, snap.quality != .unavailable else {
            return appState.config.providerMode == .clockOnly ? "纯时钟模式 · 无行情请求" : "暂无真实行情"
        }
        let ts = MarketFormatters.timeString(snap.sourceTimestamp, mode: appState.config.displayTimezone, exchangeTimeZone: exchangeTZ)
        return "行情 \(ts) · \(snap.quality.localizedLabelZh(delaySeconds: snap.delaySeconds))"
    }

    private func previewSnapshot(for id: InstrumentID) -> QuoteSnapshot? {
        if let real = appState.snapshots[id] {
            return real
        }
        if useDemoQuotesWhenEmpty || appState.config.providerMode == .demoPreview {
            return demoSnapshots[id]
        }
        return nil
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

    private func loadFromConfig() {
        let cfg = appState.config
        selectedMarket = cfg.complicationMarket
        includeOvernight = cfg.usIncludeOvernight
        showExchangeLocalTime = cfg.complicationShowExchangeTime
        stockCount = max(0, min(2, cfg.complicationStockCount))
        changeFormat = cfg.complicationChangeFormat
        complicationStyle = cfg.complicationStyle
        previewColorConvention = cfg.colorConvention
        previewShowSeconds = cfg.showSeconds

        let pool = selectableInstruments.map(\.id)
        if let first = cfg.complicationStocks.first {
            firstStockID = first
        } else if let fallbackFirst = pool.first {
            firstStockID = fallbackFirst
        }
        if cfg.complicationStocks.count >= 2 {
            secondStockID = cfg.complicationStocks[1]
        } else if let fallbackSecond = pool.first(where: { $0 != firstStockID }) {
            secondStockID = fallbackSecond
        }
    }

    private func saveAndSyncConfiguration() async {
        isSyncingToWatch = true
        defer { isSyncingToWatch = false }

        let persistedStocks: [InstrumentID]
        if firstStockID == secondStockID {
            persistedStocks = [firstStockID]
        } else {
            persistedStocks = [firstStockID, secondStockID]
        }

        let message = await appState.saveAndSyncComplicationPreferences(
            marketId: selectedMarket,
            includeOvernight: includeOvernight,
            showExchangeTime: showExchangeLocalTime,
            stockCount: stockCount,
            stocks: persistedStocks,
            changeFormat: changeFormat,
            complicationStyle: complicationStyle,
            colorConvention: previewColorConvention
        )
        syncFeedbackMessage = message
    }

    private func refreshDemoPreviewQuotesIfNeeded() async {
        guard useDemoQuotesWhenEmpty || appState.config.providerMode == .demoPreview else {
            return
        }
        let targets = configuredStocks.filter { appState.snapshots[$0.id] == nil }
        guard !targets.isEmpty else { return }
        let demoProvider = DemoPreviewQuoteProvider()
        if let fetched = try? await demoProvider.fetchQuotes(for: targets, clock: SystemClock()) {
            var next = demoSnapshots
            for snap in fetched {
                next[snap.instrumentID] = snap
            }
            demoSnapshots = next
        }
    }

    private func simulatedUSDate(for phase: USPhasePreviewOption, fallbackNow: Date) -> Date {
        guard phase != .live else { return fallbackNow }
        guard let nyTZ = TimeZone(identifier: "America/New_York") else { return fallbackNow }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = nyTZ
        cal.locale = Locale(identifier: "en_US_POSIX")

        let xnasCal = appState.calendars[.xnas]
        let closedDates = Set(
            (xnasCal?.dailyOverrides ?? [])
                .filter { $0.kind.isClosedDay || $0.kind == .earlyClose }
                .map(\.date)
        )

        // Pick a real non-holiday trading weekday near today so SessionEngine computes real phase guidance.
        var anchorDateParts: (year: Int, month: Int, day: Int) = (2026, 12, 7)
        for dayOffset in 0...7 {
            guard let candidate = cal.date(byAdding: .day, value: dayOffset, to: fallbackNow) else { continue }
            let comps = cal.dateComponents([.year, .month, .day, .weekday], from: candidate)
            guard let y = comps.year, let m = comps.month, let d = comps.day, let wd = comps.weekday else { continue }
            let isoWeekday = (wd == 1) ? 7 : (wd - 1)
            let dateStr = String(format: "%04d-%02d-%02d", y, m, d)
            if (1...5).contains(isoWeekday) && !closedDates.contains(dateStr) {
                anchorDateParts = (y, m, d)
                break
            }
        }

        let targetTime: (hour: Int, minute: Int)
        switch phase {
        case .live:
            return fallbackNow
        case .overnight:
            targetTime = (1, 30)
        case .preMarket:
            targetTime = (8, 5)
        case .regular:
            targetTime = (11, 15)
        case .afterHours:
            targetTime = (17, 30)
        }

        var dc = DateComponents()
        dc.calendar = cal
        dc.timeZone = nyTZ
        dc.year = anchorDateParts.year
        dc.month = anchorDateParts.month
        dc.day = anchorDateParts.day
        dc.hour = targetTime.hour
        dc.minute = targetTime.minute
        dc.second = 0
        return cal.date(from: dc) ?? fallbackNow
    }
}
