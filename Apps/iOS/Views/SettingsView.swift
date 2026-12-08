import MarketCore
import MarketUI
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var appState: CompanionAppState

    @State private var serverURLInput = ""
    @State private var serverReadTokenInput = ""
    @State private var serverWriteTokenInput = ""
    @State private var twelveDataKeyInput = ""
    @State private var finnhubKeyInput = ""
    @State private var showProviderNotes = false
    @State private var showingLogSheet = false
    @State private var didLoadServerURL = false

    var body: some View {
        NavigationStack {
            Form {
                displayPreferencesSection
                complicationDefaultsSection
                marketVisibilitySection
                dataSourceSection
                remindersSection
                syncSection
                calendarAndDiagnosticsSection
            }
            .navigationTitle("设置")
            .onAppear {
                if !didLoadServerURL {
                    serverURLInput = appState.config.serverBaseURL ?? ""
                    didLoadServerURL = true
                }
            }
            .onChange(of: appState.config.serverBaseURL) { _, newValue in
                serverURLInput = newValue ?? ""
            }
            .sheet(isPresented: $showingLogSheet) {
                DiagnosticLogsSheet()
                    .environmentObject(appState)
            }
        }
    }

    // MARK: - 1. Display Preferences

    private var displayPreferencesSection: some View {
        Section("显示偏好") {
            Picker("涨跌配色方案", selection: Binding(
                get: { appState.config.colorConvention },
                set: { appState.setColorConvention($0) }
            )) {
                Text("中国红涨绿跌").tag(ColorConvention.chinaRedUp)
                Text("国际绿涨红跌").tag(ColorConvention.internationalGreenUp)
            }

            Picker("时区显示模式", selection: Binding(
                get: { appState.config.displayTimezone },
                set: { appState.setDisplayTimezone($0) }
            )) {
                Text("北京时间 (UTC+8)").tag(TimezoneDisplayMode.beijing)
                Text("设备当前时区").tag(TimezoneDisplayMode.device)
                Text("交易所当地时间").tag(TimezoneDisplayMode.exchange)
            }

            Toggle("隐藏现价（显示为 ••••）", isOn: Binding(
                get: { !appState.config.showPrice },
                set: { appState.setShowPrice(!$0) }
            ))

            Toggle("倒计时与时间显示秒", isOn: Binding(
                get: { appState.config.showSeconds },
                set: { appState.setShowSeconds($0) }
            ))

            Toggle("手表精简布局（小表盘优先大字号）", isOn: Binding(
                get: { appState.config.compactWatchLayout },
                set: { appState.setCompactWatchLayout($0) }
            ))

            Toggle("美股夜盘时段 (21:00–04:00 ET)", isOn: Binding(
                get: { appState.config.usIncludeOvernight },
                set: { appState.setUSIncludeOvernight($0) }
            ))

            Toggle("低数据模式自动降低轮询频率", isOn: Binding(
                get: { appState.config.lowDataModeAware },
                set: { appState.setLowDataModeAware($0) }
            ))
        }
    }

    private var complicationDefaultsSection: some View {
        Section {
            Picker("表盘风格", selection: Binding(
                get: { appState.config.complicationStyle },
                set: { appState.setComplicationStyle($0) }
            )) {
                ForEach(ComplicationStyle.allCases, id: \.self) { style in
                    Text(style.localizedTitleZh).tag(style)
                }
            }

            Text(appState.config.complicationStyle.shortDescriptionZh)
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("表盘默认市场", selection: Binding(
                get: { appState.config.complicationMarket },
                set: { appState.setComplicationMarket($0) }
            )) {
                ForEach(MarketID.allCases) { market in
                    Text(market.displayNameZh).tag(market)
                }
            }

            Picker("表盘涨跌默认格式", selection: Binding(
                get: { appState.config.complicationChangeFormat },
                set: { appState.setComplicationChangeFormat($0) }
            )) {
                ForEach(ChangeDisplayFormat.allCases, id: \.self) { fmt in
                    Text(fmt.localizedTitleZh).tag(fmt)
                }
            }

            Toggle("表盘显示市场当地时间", isOn: Binding(
                get: { appState.config.complicationShowExchangeTime },
                set: { appState.setComplicationShowExchangeTime($0) }
            ))

            Picker("表盘显示股票条数", selection: Binding(
                get: { appState.config.complicationStockCount },
                set: { appState.setComplicationStockCount($0) }
            )) {
                Text("0 只（仅时钟）").tag(0)
                Text("1 只股票").tag(1)
                Text("2 只股票").tag(2)
            }

            Button {
                appState.selectedTab = .preview
            } label: {
                HStack {
                    Label("进入表盘配置与预览实验室", systemImage: "applewatch")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("表盘显示与复杂功能默认配置")
        } footer: {
            Text("修改后将自动本地保存，并通过 WatchConnectivity 或 1Panel 服务端同步至 Apple Watch 表盘组件。")
        }
    }

    private var marketVisibilitySection: some View {
        Section("市场置顶与显示") {
            Picker("置顶市场", selection: Binding(
                get: { appState.config.pinnedMarket },
                set: { appState.setPinnedMarket($0) }
            )) {
                Text("自动按接力排序").tag(MarketID?.none)
                ForEach(MarketID.allCases) { market in
                    Text(market.displayNameZh).tag(MarketID?.some(market))
                }
            }

            ForEach(MarketID.allCases) { market in
                let isEnabled = appState.config.selectedMarkets.contains(market)
                Toggle(market.displayNameZh, isOn: Binding(
                    get: { isEnabled },
                    set: { _ in appState.toggleMarketEnabled(market) }
                ))
                .disabled(isEnabled && appState.config.selectedMarkets.count <= 1)
            }
        }
    }

    // MARK: - 2. Data Source & Secure Credentials

    private var dataSourceSection: some View {
        Section {
            Picker("行情数据源", selection: Binding(
                get: { appState.config.providerMode },
                set: { appState.setProviderMode($0) }
            )) {
                Text("纯时钟模式（仅离线日历）").tag(ProviderMode.clockOnly)
                Text("演示预览（模拟标签数据）").tag(ProviderMode.demoPreview)
                Text("自建 1Panel HTTPS 服务").tag(ProviderMode.serverBridge)
                Text("Twelve Data 直连").tag(ProviderMode.twelveData)
                Text("Finnhub 直连").tag(ProviderMode.finnhub)
            }

            if appState.config.providerMode == .serverBridge || !serverURLInput.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("1Panel 服务端地址")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        TextField("https://your-domain.example.com", text: $serverURLInput)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("保存") {
                            appState.setServerBaseURL(serverURLInput)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 2)
            }

            credentialEditorRow(
                title: "Server Read Token（只读行情/日历）",
                isConfigured: appState.hasServerReadToken,
                placeholder: "输入只读 Token（不回显）",
                input: $serverReadTokenInput,
                onSave: {
                    appState.saveCredential(serverReadTokenInput, kind: .serverReadToken)
                    serverReadTokenInput = ""
                },
                onClear: {
                    appState.clearCredential(kind: .serverReadToken)
                    serverReadTokenInput = ""
                }
            )

            credentialEditorRow(
                title: "Server Write Token（配置同步 PUT）",
                isConfigured: appState.hasServerWriteToken,
                placeholder: "输入写入 Token（不回显）",
                input: $serverWriteTokenInput,
                onSave: {
                    appState.saveCredential(serverWriteTokenInput, kind: .serverWriteToken)
                    serverWriteTokenInput = ""
                },
                onClear: {
                    appState.clearCredential(kind: .serverWriteToken)
                    serverWriteTokenInput = ""
                }
            )

            credentialEditorRow(
                title: "Twelve Data API Key",
                isConfigured: appState.hasTwelveDataKey,
                placeholder: "输入 Twelve Data Key（存入 Keychain）",
                input: $twelveDataKeyInput,
                onSave: {
                    appState.saveCredential(twelveDataKeyInput, kind: .twelveDataAPIKey)
                    twelveDataKeyInput = ""
                },
                onClear: {
                    appState.clearCredential(kind: .twelveDataAPIKey)
                    twelveDataKeyInput = ""
                }
            )

            credentialEditorRow(
                title: "Finnhub API Key",
                isConfigured: appState.hasFinnhubKey,
                placeholder: "输入 Finnhub Key（存入 Keychain）",
                input: $finnhubKeyInput,
                onSave: {
                    appState.saveCredential(finnhubKeyInput, kind: .finnhubAPIKey)
                    finnhubKeyInput = ""
                },
                onClear: {
                    appState.clearCredential(kind: .finnhubAPIKey)
                    finnhubKeyInput = ""
                }
            )

            DisclosureGroup("供应商覆盖范围与限额说明", isExpanded: $showProviderNotes) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("• 纯时钟模式：完全离线运行，不产生网络请求，也不虚构实时行情。")
                    Text("• 演示预览模式：生成带 DEMO_PREVIEW 标记的确定性演示数据，仅用于 UI 与表盘预览。")
                    Text("• 自建 1Panel 服务：由个人服务器统一缓存报价并下发只读快照，可显著降低 API 配额消耗。")
                    Text("• Twelve Data / Finnhub：直连需用户自备授权 Key；A股/港股/日股/韩股及指数实时权限和分钟配额以供应商实际套餐为准，触发 429 自动按 Retry-After 退避。")
                    Text("• 凭据安全：所有 Key / Token 仅保存在本机 Keychain，不写入 UserDefaults、配置同步包或诊断日志。")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
            }
        } header: {
            Text("数据源与凭据安全")
        }
    }

    private func credentialEditorRow(
        title: String,
        isConfigured: Bool,
        placeholder: String,
        input: Binding<String>,
        onSave: @escaping () -> Void,
        onClear: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.caption.weight(.medium))
                Spacer()
                Text(isConfigured ? "已配置" : "未配置")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isConfigured ? .green : .secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((isConfigured ? Color.green : Color.secondary).opacity(0.14), in: Capsule())
            }

            HStack(spacing: 8) {
                SecureField(placeholder, text: input)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("保存", action: onSave)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(input.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if isConfigured {
                    Button("清除", role: .destructive, action: onClear)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 3)
    }

    // MARK: - 3. Reminders (Default Off)

    private var remindersSection: some View {
        Section {
            Toggle("启用开收盘本地提醒", isOn: Binding(
                get: { appState.config.remindersEnabled },
                set: { newValue in
                    Task { await appState.setRemindersEnabled(newValue) }
                }
            ))

            LabeledContent("系统通知权限", value: authStateLabel(appState.reminderAuthState))
            if appState.config.remindersEnabled {
                LabeledContent("未来 7 天已规划", value: "\(appState.plannedReminderCount) / 48 条")
            }

            if let msg = appState.reminderStatusMessage {
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(MarketID.allCases) { market in
                ReminderRuleRow(marketId: market)
            }
        } header: {
            Text("到点提醒（默认关闭）")
        } footer: {
            Text("仅基于本地交易日历与 SessionEngine 调度未来 7 天最多 48 条本地通知；关闭后立即清除所有待触发提醒，不主动产生振动。")
        }
    }

    private func authStateLabel(_ state: ReminderAuthorizationState) -> String {
        switch state {
        case .notDetermined: return "未申请（开启时请求）"
        case .denied: return "已拒绝"
        case .authorized: return "已授权"
        case .provisional: return "临时授权"
        case .unsupported: return "当前环境不支持"
        }
    }

    // MARK: - 4. WatchConnectivity & 1Panel Config Sync

    private var syncSection: some View {
        Section("多端配置同步") {
            let wc = appState.watchSyncStatus
            LabeledContent("WatchConnectivity", value: wc.isSupported ? wc.activationStateLabel : "不可用（独立/LiveContainer模式）")
            if wc.isSupported {
                LabeledContent("Apple Watch 配对", value: wc.isPaired ? "已配对" : "未配对")
                LabeledContent("手表端应用安装", value: wc.isWatchAppInstalled ? "已安装" : "未安装")
                LabeledContent("即时可达", value: wc.isReachable ? "在线" : "后台上下文通道")
            }
            LabeledContent("配置版本号", value: "v\(appState.config.revision) (\(appState.config.originDevice))")
            LabeledContent("Watch 同步状态", value: wc.lastSyncSummary)

            if let err = wc.lastErrorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            Button {
                appState.syncToWatchNow()
            } label: {
                Label("立即同步到手表", systemImage: "applewatch.radiowaves.left.and.right")
            }

            Button {
                Task { await appState.syncConfigWithServer() }
            } label: {
                Label("与 1Panel 服务端同步配置", systemImage: "arrow.triangle.2.circlepath.circle")
            }
            .disabled(appState.isRunningDiagnostics)

            if let syncMsg = appState.lastServerConfigSyncMessage {
                Text(syncMsg)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let etag = appState.lastServerConfigETag {
                LabeledContent("服务端 ETag", value: etag)
                    .font(.caption)
            }
        }
    }

    // MARK: - 5. Calendar Status & Network Diagnostics

    private var calendarAndDiagnosticsSection: some View {
        Section("日历覆盖与系统诊断") {
            ForEach(MarketID.allCases) { market in
                if let cal = appState.calendars[market], let eval = appState.evaluations[market] {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(market.displayNameZh)
                                .font(.subheadline)
                            Text("版本 \(cal.calendarVersion) · 覆盖 \(cal.coverageStart) ~ \(cal.coverageEnd)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(appState.calendarSources[market] == .cachedUpdate ? "缓存更新" : "内置")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                            if eval.calendarStale {
                                Text("已过期")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.red)
                            } else if eval.calendarExpiringSoon {
                                Text("即将到期")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.orange)
                            } else {
                                Text("有效")
                                    .font(.caption2)
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                }
            }

            Button {
                Task { await appState.refreshAllCalendarsFromServer() }
            } label: {
                Label("一键刷新日历", systemImage: "calendar.badge.clock")
            }
            .disabled(appState.isRunningDiagnostics)

            if let calMsg = appState.lastCalendarRefreshMessage {
                Text(calMsg)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            LabeledContent("本机网络状态", value: appState.isNetworkConnected ? "已连接" : "离线")
            LabeledContent("低数据 / 省电", value: "\(appState.isLowDataMode ? "低数据" : "正常") / \(appState.isLowPowerMode ? "低电量" : "正常")")

            if let health = appState.serverHealthStatus {
                LabeledContent("服务端 /healthz", value: health.reachable ? "正常 (\(health.latencyMs) ms)" : "异常 (\(health.status))")
                if let version = health.version, let mode = health.providerMode {
                    LabeledContent("服务端版本/模式", value: "\(version) · \(mode)")
                }
                if let count = health.calendarsLoaded {
                    LabeledContent("服务端已载日历", value: "\(count) 个市场")
                }
                if let err = health.errorMessage {
                    Text("诊断详情：\(err)")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Button {
                Task { await appState.runServerHealthDiagnostic() }
            } label: {
                HStack {
                    Label("网络与服务端 /healthz 一键诊断", systemImage: "stethoscope")
                    if appState.isRunningDiagnostics {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(appState.isRunningDiagnostics)

            Button {
                appState.refreshDiagnosticLogText()
                showingLogSheet = true
            } label: {
                Label("浏览脱敏诊断日志", systemImage: "doc.text.magnifyingglass")
            }

            ShareLink(
                item: appState.diagnosticLogText,
                subject: Text("MarketWrist 脱敏诊断日志"),
                preview: SharePreview("MarketWrist 脱敏诊断日志")
            ) {
                Label("分享导出脱敏日志", systemImage: "square.and.arrow.up")
            }

            Button("清空本地行情缓存", role: .destructive) {
                appState.clearQuoteCache()
            }
        }
    }
}

private struct ReminderRuleRow: View {
    @EnvironmentObject private var appState: CompanionAppState
    let marketId: MarketID

    private var currentRule: ReminderRule {
        appState.rule(for: marketId)
    }

    var body: some View {
        DisclosureGroup {
            Toggle("启用该市场提醒", isOn: Binding(
                get: { currentRule.enabled },
                set: { enabled in
                    var updated = currentRule
                    updated.enabled = enabled
                    Task { await appState.upsertReminderRule(updated) }
                }
            ))

            Toggle("常规开盘时提醒", isOn: Binding(
                get: { currentRule.notifyOnOpen },
                set: { notify in
                    var updated = currentRule
                    updated.notifyOnOpen = notify
                    Task { await appState.upsertReminderRule(updated) }
                }
            ))

            Toggle("常规收盘时提醒", isOn: Binding(
                get: { currentRule.notifyOnClose },
                set: { notify in
                    var updated = currentRule
                    updated.notifyOnClose = notify
                    Task { await appState.upsertReminderRule(updated) }
                }
            ))

            Picker("开盘前提前提醒", selection: Binding(
                get: { currentRule.minutesBeforeOpen ?? 0 },
                set: { mins in
                    var updated = currentRule
                    updated.minutesBeforeOpen = mins > 0 ? mins : nil
                    Task { await appState.upsertReminderRule(updated) }
                }
            )) {
                Text("不提前提醒").tag(0)
                Text("开盘前 5 分钟").tag(5)
                Text("开盘前 15 分钟").tag(15)
                Text("开盘前 30 分钟").tag(30)
            }
        } label: {
            HStack {
                Text(marketId.displayNameZh)
                    .font(.subheadline)
                Spacer()
                Text(ruleSummary(currentRule))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func ruleSummary(_ rule: ReminderRule) -> String {
        guard rule.enabled else { return "已关闭" }
        var tags: [String] = []
        if let mins = rule.minutesBeforeOpen { tags.append("前\(mins)分") }
        if rule.notifyOnOpen { tags.append("开盘") }
        if rule.notifyOnClose { tags.append("收盘") }
        return tags.isEmpty ? "已启用(无规则)" : tags.joined(separator: "·")
    }
}

private struct DiagnosticLogsSheet: View {
    @EnvironmentObject private var appState: CompanionAppState
    @Environment(\.dismiss) private var dismiss
    @State private var exportedFileURL: URL?

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(appState.diagnosticLogText)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("脱敏诊断日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("清空") {
                        appState.clearDiagnosticLogs()
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let exportedFileURL {
                        ShareLink(item: exportedFileURL) {
                            Image(systemName: "square.and.arrow.up")
                        }
                    } else {
                        Button {
                            exportedFileURL = appState.exportSanitizedLogFileURL()
                        } label: {
                            Image(systemName: "doc.badge.arrow.up")
                        }
                        .accessibilityLabel("生成脱敏日志文件")
                    }

                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                appState.refreshDiagnosticLogText()
            }
        }
    }
}
