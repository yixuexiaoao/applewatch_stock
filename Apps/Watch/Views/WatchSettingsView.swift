import MarketCore
import MarketUI
import SwiftUI

/// Standalone Watch settings screen covering appearance, timezone, complication customization,
/// widget diagnostics, provider mode, opt-in reminders, WatchConnectivity sync status, calendar coverage,
/// cache cleanup, and sanitized diagnostics.
public struct WatchSettingsView: View {
    @EnvironmentObject private var appState: WatchAppState

    @State private var serverURLDraft: String = ""
    @State private var secretDraft: String = ""
    @State private var isShowingLogs: Bool = false

    public init() {}

    public var body: some View {
        List {
            Section("显示与表盘") {
                Picker("涨跌配色", selection: colorConventionBinding) {
                    Text("红涨绿跌").tag(ColorConvention.chinaRedUp)
                    Text("绿涨红跌").tag(ColorConvention.internationalGreenUp)
                }

                Picker("显示时区", selection: timezoneBinding) {
                    Text("北京时间").tag(TimezoneDisplayMode.beijing)
                    Text("设备时区").tag(TimezoneDisplayMode.device)
                    Text("交易所当地").tag(TimezoneDisplayMode.exchange)
                }

                Picker("置顶市场", selection: pinnedMarketBinding) {
                    Text("自动接力").tag(Optional<MarketID>.none)
                    ForEach(MarketID.allCases) { market in
                        Text(market.shortCode).tag(Optional(market))
                    }
                }

                Toggle("显示现价", isOn: showPriceBinding)
                Toggle("倒计时显示秒", isOn: showSecondsBinding)
                Toggle("精简字号布局", isOn: compactLayoutBinding)
                Toggle("低数据模式降频", isOn: lowDataAwareBinding)
            }

            Section("表盘复杂功能定制") {
                Picker("表盘风格", selection: complicationStyleBinding) {
                    ForEach(ComplicationStyle.allCases, id: \.self) { style in
                        Text(style.localizedTitleZh).tag(style)
                    }
                }

                Text(appState.config.complicationStyle.shortDescriptionZh)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)

                Picker("表盘市场", selection: complicationMarketBinding) {
                    ForEach(MarketID.allCases) { market in
                        Text(market.shortCode).tag(market)
                    }
                }

                Toggle("美股夜盘 (21:00–04:00 ET)", isOn: usIncludeOvernightBinding)
                Toggle("表盘显示市场当地时间", isOn: complicationShowExchangeTimeBinding)

                Picker("表盘股票条数", selection: complicationStockCountBinding) {
                    Text("仅显示时钟 (0只)").tag(0)
                    Text("显示 1 只股票").tag(1)
                    Text("显示 2 只股票").tag(2)
                }

                if appState.config.complicationStockCount >= 1 {
                    Picker("股票 1", selection: complicationStockSlotBinding(0)) {
                        ForEach(complicationCandidateInstruments) { meta in
                            Text("\(meta.displayNameZh) (\(meta.symbol))").tag(meta.id)
                        }
                    }
                }

                if appState.config.complicationStockCount >= 2 {
                    Picker("股票 2", selection: complicationStockSlotBinding(1)) {
                        ForEach(complicationCandidateInstruments) { meta in
                            Text("\(meta.displayNameZh) (\(meta.symbol))").tag(meta.id)
                        }
                    }
                }

                Picker("涨跌显示", selection: complicationChangeFormatBinding) {
                    ForEach(ChangeDisplayFormat.allCases, id: \.self) { fmt in
                        Text(fmt.localizedTitleZh).tag(fmt)
                    }
                }
            }

            Section("表盘组件状态与体检") {
                Text(appState.complicationDiagnosticsText)
                    .font(.caption2)
                    .foregroundStyle(.primary)

                if !appState.widgetExtensionHealthLines.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(appState.widgetExtensionHealthLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Text("提示：本版为纯静态小组件（无 AppIntents 依赖）。安装后先打开本 App，再长按表盘滑到 M → MarketWrist 或上滑智能叠放点 + 添加。")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)

                Button("重新体检并刷新组件") {
                    appState.reloadWidgetsNow()
                }
                .font(.caption)
            }

            Section("数据源模式") {
                Picker("行情模式", selection: providerModeBinding) {
                    Text("纯时钟（离线）").tag(ProviderMode.clockOnly)
                    Text("演示预览").tag(ProviderMode.demoPreview)
                    Text("自建服务端").tag(ProviderMode.serverBridge)
                    Text("Twelve Data").tag(ProviderMode.twelveData)
                    Text("Finnhub").tag(ProviderMode.finnhub)
                }

                if appState.config.providerMode == .serverBridge {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("服务端地址")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        TextField("https://your-server.example", text: $serverURLDraft)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("保存服务端地址") {
                            appState.setServerBaseURL(serverURLDraft)
                        }
                        .font(.caption2)
                    }
                    credentialEditorRow(key: .serverToken, title: "只读 Token")
                } else if appState.config.providerMode == .twelveData {
                    credentialEditorRow(key: .twelveDataAPIKey, title: "Twelve Data Key")
                } else if appState.config.providerMode == .finnhub {
                    credentialEditorRow(key: .finnhubAPIKey, title: "Finnhub Key")
                }
            }

            Section("本地提醒（默认关闭）") {
                Toggle("启用开收盘提醒", isOn: remindersToggleBinding)

                HStack {
                    Text("通知权限")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(authStateText(appState.reminderAuthState))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if appState.config.remindersEnabled {
                    ForEach(MarketID.allCases) { market in
                        let enabled = appState.config.reminderRules.first(where: { $0.marketId == market })?.enabled ?? false
                        Button {
                            Task {
                                await appState.toggleReminderRule(for: market)
                            }
                        } label: {
                            HStack {
                                Text("\(market.shortCode) 提醒")
                                    .font(.caption)
                                Spacer()
                                Image(systemName: enabled ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(enabled ? .green : .secondary)
                            }
                        }
                    }
                }
            }

            Section("iPhone 同步") {
                VStack(alignment: .leading, spacing: 3) {
                    Text(appState.connectivityStatus.summaryText)
                        .font(.caption2)
                    Text("配置版本：rev \(appState.config.revision)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if let syncNote = appState.connectivityStatus.lastSyncNote {
                        Text(syncNote)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Button("同步设置到 iPhone") {
                    appState.syncCurrentConfigToPhone()
                }
                .font(.caption)
            }

            Section("交易日历与维护") {
                if let sampleCalendar = appState.calendar(for: .xnas) {
                    let source = appState.calendarSource(for: .xnas)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("版本：\(sampleCalendar.calendarVersion)")
                            .font(.caption2)
                        Text("覆盖：\(sampleCalendar.coverageStart) 至 \(sampleCalendar.coverageEnd)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text("来源：\(source == .cachedUpdate ? "已验证更新缓存" : "App 内置日历")")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                if appState.config.serverBaseURL != nil {
                    Button("检查服务端日历更新") {
                        Task {
                            await appState.refreshCalendarsFromServer()
                        }
                    }
                    .font(.caption)
                }

                if let msg = appState.lastCalendarRefreshMessage {
                    Text(msg)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Button("清除本地行情缓存", role: .destructive) {
                    appState.clearQuoteCache()
                }
                .font(.caption)

                Button("查看脱敏诊断日志") {
                    isShowingLogs = true
                }
                .font(.caption)
            }
        }
        .navigationTitle("设置")
        .onAppear {
            serverURLDraft = appState.config.serverBaseURL ?? ""
            appState.refreshComplicationDiagnostics()
            Task {
                await appState.refreshReminderAuthState()
            }
        }
        .sheet(isPresented: $isShowingLogs) {
            NavigationStack {
                ScrollView {
                    Text(appState.exportDiagnosticLogText())
                        .font(.system(size: 10, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                }
                .navigationTitle("脱敏日志")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") {
                            isShowingLogs = false
                        }
                    }
                }
            }
        }
    }

    private var complicationCandidateInstruments: [InstrumentMetadata] {
        let selectedMarket = appState.config.complicationMarket
        var result: [InstrumentMetadata] = []
        var seen = Set<InstrumentID>()

        let prioritized = appState.allKnownInstruments.sorted { lhs, rhs in
            let lMatch = lhs.marketId == selectedMarket
            let rMatch = rhs.marketId == selectedMarket
            if lMatch != rMatch {
                return lMatch
            }
            if lhs.isIndex != rhs.isIndex {
                return !lhs.isIndex
            }
            return lhs.marketId.defaultOrder < rhs.marketId.defaultOrder
        }

        for id in appState.config.complicationStocks {
            if seen.insert(id).inserted {
                result.append(appState.metadata(for: id))
            }
        }
        for meta in prioritized where seen.insert(meta.id).inserted {
            result.append(meta)
        }
        return result
    }

    @ViewBuilder
    private func credentialEditorRow(key: KeychainKey, title: String) -> some View {
        let configured = appState.hasSecret(for: key)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(configured ? "已配置" : "未配置")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(configured ? .green : .orange)
            }

            SecureField("输入新凭证（不回显）", text: $secretDraft)

            HStack(spacing: 6) {
                Button("存入 Keychain") {
                    appState.saveSecret(secretDraft, for: key)
                    secretDraft = ""
                }
                .font(.caption2)
                .disabled(secretDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if configured {
                    Button("清除", role: .destructive) {
                        appState.saveSecret("", for: key)
                        secretDraft = ""
                    }
                    .font(.caption2)
                }
            }
        }
    }

    private func authStateText(_ state: ReminderAuthorizationState) -> String {
        switch state {
        case .notDetermined: return "未申请"
        case .denied: return "已拒绝"
        case .authorized: return "已授权"
        case .provisional: return "临时授权"
        case .unsupported: return "不支持"
        }
    }

    // MARK: - Bindings

    private var colorConventionBinding: Binding<ColorConvention> {
        Binding(
            get: { appState.config.colorConvention },
            set: { appState.setColorConvention($0) }
        )
    }

    private var timezoneBinding: Binding<TimezoneDisplayMode> {
        Binding(
            get: { appState.config.displayTimezone },
            set: { appState.setDisplayTimezone($0) }
        )
    }

    private var pinnedMarketBinding: Binding<MarketID?> {
        Binding(
            get: { appState.config.pinnedMarket },
            set: { appState.setPinnedMarket($0) }
        )
    }

    private var showPriceBinding: Binding<Bool> {
        Binding(
            get: { appState.config.showPrice },
            set: { appState.setShowPrice($0) }
        )
    }

    private var showSecondsBinding: Binding<Bool> {
        Binding(
            get: { appState.config.showSeconds },
            set: { appState.setShowSeconds($0) }
        )
    }

    private var compactLayoutBinding: Binding<Bool> {
        Binding(
            get: { appState.config.compactWatchLayout },
            set: { appState.setCompactWatchLayout($0) }
        )
    }

    private var lowDataAwareBinding: Binding<Bool> {
        Binding(
            get: { appState.config.lowDataModeAware },
            set: { appState.setLowDataModeAware($0) }
        )
    }

    private var complicationStyleBinding: Binding<ComplicationStyle> {
        Binding(
            get: { appState.config.complicationStyle },
            set: { appState.setComplicationStyle($0) }
        )
    }

    private var complicationMarketBinding: Binding<MarketID> {
        Binding(
            get: { appState.config.complicationMarket },
            set: { appState.setComplicationMarket($0) }
        )
    }

    private var usIncludeOvernightBinding: Binding<Bool> {
        Binding(
            get: { appState.config.usIncludeOvernight },
            set: { appState.setUSIncludeOvernight($0) }
        )
    }

    private var complicationShowExchangeTimeBinding: Binding<Bool> {
        Binding(
            get: { appState.config.complicationShowExchangeTime },
            set: { appState.setComplicationShowExchangeTime($0) }
        )
    }

    private var complicationStockCountBinding: Binding<Int> {
        Binding(
            get: { appState.config.complicationStockCount },
            set: { appState.setComplicationStockCount($0) }
        )
    }

    private func complicationStockSlotBinding(_ slotIndex: Int) -> Binding<InstrumentID> {
        let candidates = complicationCandidateInstruments.map(\.id)
        let currentSlots = appState.config.complicationStocks
        let fallback = candidates.indices.contains(slotIndex)
            ? candidates[slotIndex]
            : (candidates.first ?? InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "AAPL"))
        let currentSelection = currentSlots.indices.contains(slotIndex) ? currentSlots[slotIndex] : fallback

        return Binding(
            get: { currentSelection },
            set: { newValue in
                appState.setComplicationStock(at: slotIndex, to: newValue)
            }
        )
    }

    private var complicationChangeFormatBinding: Binding<ChangeDisplayFormat> {
        Binding(
            get: { appState.config.complicationChangeFormat },
            set: { appState.setComplicationChangeFormat($0) }
        )
    }

    private var providerModeBinding: Binding<ProviderMode> {
        Binding(
            get: { appState.config.providerMode },
            set: { appState.setProviderMode($0) }
        )
    }

    private var remindersToggleBinding: Binding<Bool> {
        Binding(
            get: { appState.config.remindersEnabled },
            set: { newValue in
                Task {
                    await appState.setRemindersEnabled(newValue)
                }
            }
        )
    }
}
