import MarketCore
import MarketUI
import SwiftUI

private enum WatchlistScope: String, CaseIterable, Identifiable {
    case watchlist
    case indices

    var id: String { rawValue }
    var title: String {
        switch self {
        case .watchlist: return "自选标的"
        case .indices: return "全球指数"
        }
    }
}

private enum WatchlistFilter: Hashable, Identifiable {
    case all
    case market(MarketID)
    case group(String)

    var id: String {
        switch self {
        case .all: return "all"
        case .market(let m): return "market_\(m.rawValue)"
        case .group(let g): return "group_\(g)"
        }
    }
}

struct WatchlistManagementView: View {
    @EnvironmentObject private var appState: CompanionAppState

    @State private var scope: WatchlistScope = .watchlist
    @State private var filter: WatchlistFilter = .all
    @State private var sortOrder: WatchlistSortOrder = .custom
    @State private var showingSearchSheet = false
    @State private var showingCustomAddSheet = false
    @State private var showingGroupManagerSheet = false

    private var displayedIDs: [InstrumentID] {
        let base: [InstrumentID] = (scope == .watchlist) ? appState.config.watchlist : appState.config.indexList

        let filtered: [InstrumentID]
        switch filter {
        case .all:
            filtered = base
        case .market(let marketId):
            filtered = base.filter { appState.metadata(for: $0).marketId == marketId }
        case .group(let groupID):
            if let group = appState.config.watchlistGroups.first(where: { $0.id == groupID }) {
                let groupSet = Set(group.instrumentIDs)
                filtered = base.filter { id in
                    let inGroup = groupSet.contains(id)
                    if let mf = group.marketFilter {
                        return inGroup || appState.metadata(for: id).marketId == mf
                    }
                    return inGroup
                }
            } else {
                filtered = base
            }
        }

        switch sortOrder {
        case .custom:
            return filtered
        case .changeDesc:
            return filtered.sorted { lhs, rhs in
                let lVal = appState.snapshots[lhs]?.changePercent ?? -Double.greatestFiniteMagnitude
                let rVal = appState.snapshots[rhs]?.changePercent ?? -Double.greatestFiniteMagnitude
                return lVal > rVal
            }
        case .changeAsc:
            return filtered.sorted { lhs, rhs in
                let lVal = appState.snapshots[lhs]?.changePercent ?? Double.greatestFiniteMagnitude
                let rVal = appState.snapshots[rhs]?.changePercent ?? Double.greatestFiniteMagnitude
                return lVal < rVal
            }
        }
    }

    private var canReorderDirectly: Bool {
        filter == .all && sortOrder == .custom
    }

    var body: some View {
        NavigationStack(path: $appState.watchlistPath) {
            VStack(spacing: 0) {
                controlsHeader

                List {
                    if let banner = appState.quoteBannerMessage {
                        Section {
                            Label(banner, systemImage: "info.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if displayedIDs.isEmpty {
                        Section {
                            ContentUnavailableView(
                                "暂无匹配的标的",
                                systemImage: "magnifyingglass",
                                description: Text("点击右上角“+”搜索添加标的或手动录入 MIC:TYPE:SYMBOL。")
                            )
                        }
                    } else {
                        Section {
                            ForEach(displayedIDs, id: \.self) { id in
                                let meta = appState.metadata(for: id)
                                NavigationLink(value: id) {
                                    WatchlistRowView(
                                        metadata: meta,
                                        snapshot: appState.snapshots[id],
                                        evaluation: appState.evaluations[meta.marketId],
                                        convention: appState.config.colorConvention,
                                        showPrice: appState.config.showPrice,
                                        timezoneMode: appState.config.displayTimezone
                                    )
                                }
                                .contextMenu {
                                    if scope == .watchlist && !appState.config.watchlistGroups.isEmpty {
                                        Menu("加入/移出分组") {
                                            ForEach(appState.config.watchlistGroups) { group in
                                                let member = group.instrumentIDs.contains(id)
                                                Button {
                                                    appState.toggleInstrument(id, inGroup: group.id)
                                                } label: {
                                                    Label(group.name, systemImage: member ? "checkmark.circle.fill" : "circle")
                                                }
                                            }
                                        }
                                    }

                                    Button(role: .destructive) {
                                        if scope == .watchlist {
                                            appState.removeWatchlistInstrument(id)
                                        } else {
                                            appState.toggleIndexTracked(meta)
                                        }
                                    } label: {
                                        Label("移除", systemImage: "trash")
                                    }
                                }
                            }
                            .onDelete { offsets in
                                if scope == .watchlist {
                                    appState.removeWatchlistInstruments(at: offsets, from: displayedIDs)
                                } else {
                                    for idx in offsets {
                                        let meta = appState.metadata(for: displayedIDs[idx])
                                        appState.toggleIndexTracked(meta)
                                    }
                                }
                            }
                            .onMove(perform: canReorderDirectly ? { source, dest in
                                if scope == .watchlist {
                                    appState.moveWatchlist(from: source, to: dest)
                                } else {
                                    appState.moveIndices(from: source, to: dest)
                                }
                            } : nil)
                        } header: {
                            HStack {
                                Text("共 \(displayedIDs.count) 项")
                                Spacer()
                                if !canReorderDirectly {
                                    Text("切回“全部 + 默认排序”可拖动排序")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
            .navigationTitle("自选管理")
            .navigationDestination(for: InstrumentID.self) { id in
                InstrumentDetailView(instrumentID: id)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if canReorderDirectly {
                        EditButton()
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Picker("排序方式", selection: $sortOrder) {
                            ForEach(WatchlistSortOrder.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                    } label: {
                        Label("排序", systemImage: "arrow.up.arrow.down")
                    }

                    Menu {
                        Button {
                            showingSearchSheet = true
                        } label: {
                            Label("搜索证券与指数", systemImage: "magnifyingglass")
                        }
                        Button {
                            showingCustomAddSheet = true
                        } label: {
                            Label("手动添加 MIC:TYPE:SYMBOL", systemImage: "plus.square")
                        }
                        Divider()
                        Button {
                            showingGroupManagerSheet = true
                        } label: {
                            Label("管理自定义分组", systemImage: "folder.badge.gearshape")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("添加或管理分组")
                }
            }
            .sheet(isPresented: $showingSearchSheet) {
                InstrumentSearchSheet()
                    .environmentObject(appState)
            }
            .sheet(isPresented: $showingCustomAddSheet) {
                CustomInstrumentSheet()
                    .environmentObject(appState)
            }
            .sheet(isPresented: $showingGroupManagerSheet) {
                GroupManagerSheet()
                    .environmentObject(appState)
            }
        }
    }

    private var controlsHeader: some View {
        VStack(spacing: 8) {
            Picker("清单类型", selection: $scope) {
                ForEach(WatchlistScope.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.top, 8)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    filterChip(title: "全部", target: .all)

                    ForEach(MarketID.allCases) { market in
                        filterChip(title: market.shortCode, target: .market(market))
                    }

                    if scope == .watchlist {
                        ForEach(appState.config.watchlistGroups) { group in
                            filterChip(title: group.name, target: .group(group.id), icon: "folder")
                        }

                        Button {
                            showingGroupManagerSheet = true
                        } label: {
                            Label("分组", systemImage: "folder.badge.plus")
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color(.tertiarySystemFill), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
        }
        .background(Color(.systemGroupedBackground))
    }

    private func filterChip(title: String, target: WatchlistFilter, icon: String? = nil) -> some View {
        let selected = (filter == target)
        return Button {
            filter = target
        } label: {
            HStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon)
                        .font(.caption2)
                }
                Text(title)
                    .font(.caption.weight(selected ? .semibold : .regular))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(selected ? .white : .primary)
            .background(selected ? Color.accentColor : Color(.secondarySystemGroupedBackground), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct WatchlistRowView: View {
    let metadata: InstrumentMetadata
    let snapshot: QuoteSnapshot?
    let evaluation: MarketEvaluation?
    let convention: ColorConvention
    let showPrice: Bool
    let timezoneMode: TimezoneDisplayMode

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(metadata.displayNameZh)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(metadata.id.venueMIC)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    if metadata.isIndex {
                        Text("指数")
                            .font(.caption2)
                            .foregroundStyle(.indigo)
                    }
                }

                HStack(spacing: 6) {
                    Text(metadata.id.rawValue)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if let snap = snapshot {
                        let tz = evaluation?.timeZone ?? TimeZone(identifier: metadata.marketId.defaultTimezoneIdentifier) ?? .gmt
                        Text("· \(snap.quality.localizedLabelZh(delaySeconds: snap.delaySeconds)) \(MarketFormatters.timeString(snap.sourceTimestamp, mode: timezoneMode, exchangeTimeZone: tz))")
                            .font(.caption2)
                            .foregroundStyle(MarketTheme.qualityColor(for: snap.quality))
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                if !showPrice {
                    Text("••••")
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                }
                PriceChangeView(
                    snapshot: snapshot,
                    isIndex: metadata.isIndex,
                    convention: convention,
                    showPrice: showPrice,
                    compact: true
                )
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Search Sheet (Explicit MIC Disambiguation)

private struct InstrumentSearchSheet: View {
    @EnvironmentObject private var appState: CompanionAppState
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var selectedMarket: MarketID? = nil
    @State private var results: [InstrumentMetadata] = DefaultCatalog.allInstruments
    @State private var isSearching = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("按市场筛选", selection: $selectedMarket) {
                        Text("全部市场").tag(MarketID?.none)
                        ForEach(MarketID.allCases) { market in
                            Text(market.displayNameZh).tag(MarketID?.some(market))
                        }
                    }
                }

                Section {
                    ForEach(results) { item in
                        let alreadyAdded = item.isIndex
                            ? appState.config.indexList.contains(item.id)
                            : appState.config.watchlist.contains(item.id)

                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(item.displayNameZh)
                                        .font(.subheadline.weight(.semibold))
                                    Text(item.id.venueMIC)
                                        .font(.caption2.bold())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(micBadgeColor(item.id.venueMIC), in: Capsule())
                                    Text(item.id.type.rawValue)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                }
                                Text("\(item.id.rawValue) · \(item.displayNameEn) (\(item.currency))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if alreadyAdded {
                                Label("已添加", systemImage: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.green)
                            } else {
                                Button("添加") {
                                    appState.addInstrument(item)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    HStack {
                        Text("搜索结果（严格按交易所 MIC 区分同代码标的）")
                        if isSearching {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
            }
            .navigationTitle("搜索证券与指数")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "代码 / 名称 / MIC（如 000001 或 XSHE）")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task(id: "\(query)|\(selectedMarket?.rawValue ?? "ALL")") {
                isSearching = true
                results = await appState.searchInstruments(query: query, marketId: selectedMarket)
                isSearching = false
            }
        }
    }

    private func micBadgeColor(_ mic: String) -> Color {
        switch mic {
        case "XSHG": return .red
        case "XSHE": return .orange
        case "XHKG": return .purple
        case "XNAS", "XNYS": return .blue
        case "XTKS": return .teal
        case "XKRX": return .indigo
        default: return .gray
        }
    }
}

// MARK: - Manual Custom MIC:TYPE:SYMBOL Input Sheet

private struct CustomInstrumentSheet: View {
    @EnvironmentObject private var appState: CompanionAppState
    @Environment(\.dismiss) private var dismiss

    @State private var venueMIC = "XNAS"
    @State private var instrumentType: InstrumentType = .stock
    @State private var symbol = ""
    @State private var rawOverride = ""
    @State private var useRawMode = false
    @State private var displayNameZh = ""
    @State private var currency = "USD"
    @State private var errorMessage: String?

    private let commonMICs = ["XNAS", "XNYS", "XHKG", "XSHG", "XSHE", "XTKS", "XKRX"]

    private var composedIDString: String {
        if useRawMode {
            return rawOverride.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        }
        let mic = venueMIC.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let sym = symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return "\(mic):\(instrumentType.rawValue):\(sym)"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("直接输入完整 MIC:TYPE:SYMBOL", isOn: $useRawMode)

                    if useRawMode {
                        TextField("例如 XSHE:STOCK:000001", text: $rawOverride)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                    } else {
                        Picker("常用交易所 MIC", selection: $venueMIC) {
                            ForEach(commonMICs, id: \.self) { mic in
                                Text(mic).tag(mic)
                            }
                        }
                        .onChange(of: venueMIC) { _, newMIC in
                            if let market = MarketID.from(venueMIC: newMIC) {
                                currency = market.defaultCurrency
                            }
                        }

                        TextField("自定义 MIC（3-10 位字母数字）", text: $venueMIC)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()

                        Picker("证券类型", selection: $instrumentType) {
                            ForEach(InstrumentType.allCases.filter { $0 != .unknown }, id: \.self) { type in
                                Text(type.rawValue).tag(type)
                            }
                        }

                        TextField("代码 SYMBOL（如 AAPL / 0700.HK / 000001）", text: $symbol)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                    }
                } header: {
                    Text("交易所唯一标识")
                } footer: {
                    Text("规范格式：MIC:TYPE:SYMBOL，例如 XSHG:INDEX:000001 与 XSHE:STOCK:000001 严格隔离。")
                }

                Section("显示元数据（可选）") {
                    TextField("中文简称（留空则使用代码）", text: $displayNameZh)
                    TextField("计价货币（如 CNY / HKD / USD）", text: $currency)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                }

                Section("预览与校验") {
                    LabeledContent("生成 ID", value: composedIDString)
                        .font(.caption.monospaced())
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("添加自定义标的")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") { submit() }
                }
            }
        }
    }

    private func submit() {
        errorMessage = nil
        do {
            let parsed = try InstrumentID(parsing: composedIDString)
            let market = parsed.marketId ?? .xnas
            let trimmedName = displayNameZh.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalName = trimmedName.isEmpty ? parsed.symbol : trimmedName
            let trimmedCurrency = currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let finalCurrency = trimmedCurrency.isEmpty ? market.defaultCurrency : trimmedCurrency

            let meta = InstrumentMetadata(
                id: parsed,
                displayNameZh: finalName,
                displayNameEn: finalName,
                marketId: market,
                currency: finalCurrency,
                isIndex: parsed.type == .index
            )
            appState.addInstrument(meta)
            dismiss()
        } catch let err as InstrumentIDError {
            switch err {
            case .invalidFormat:
                errorMessage = "格式错误：必须包含两处冒号（MIC:TYPE:SYMBOL）"
            case .invalidVenueMIC(let mic):
                errorMessage = "交易所 MIC 无效（\(mic)）：需为 3~10 位大写字母或数字"
            case .invalidType(let type):
                errorMessage = "证券类型无效（\(type)）：支持 STOCK/INDEX/ETF/FUTURE/FX/CRYPTO"
            case .invalidSymbol(let sym):
                errorMessage = "标的代码无效（\(sym)）：仅允许字母、数字及 . _ - ^"
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Group Manager Sheet (F13)

private struct GroupManagerSheet: View {
    @EnvironmentObject private var appState: CompanionAppState
    @Environment(\.dismiss) private var dismiss

    @State private var newGroupName = ""
    @State private var newGroupMarket: MarketID? = nil
    @State private var editingGroup: WatchlistGroup?

    var body: some View {
        NavigationStack {
            List {
                Section("新建自定义分组") {
                    TextField("分组名称（如 科技股 / 核心观察）", text: $newGroupName)
                    Picker("关联市场（可选）", selection: $newGroupMarket) {
                        Text("不限市场").tag(MarketID?.none)
                        ForEach(MarketID.allCases) { market in
                            Text(market.displayNameZh).tag(MarketID?.some(market))
                        }
                    }
                    Button("创建分组") {
                        appState.createWatchlistGroup(name: newGroupName, marketFilter: newGroupMarket)
                        newGroupName = ""
                        newGroupMarket = nil
                    }
                    .disabled(newGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Section("已有分组") {
                    if appState.config.watchlistGroups.isEmpty {
                        Text("暂无自定义分组")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(appState.config.watchlistGroups) { group in
                            Button {
                                editingGroup = group
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(group.name)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                        Text("\(group.instrumentIDs.count) 个自选标的" + (group.marketFilter.map { " · 联动 \($0.shortCode)" } ?? ""))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .onDelete { offsets in
                            for idx in offsets {
                                let group = appState.config.watchlistGroups[idx]
                                appState.deleteWatchlistGroup(id: group.id)
                            }
                        }
                    }
                }
            }
            .navigationTitle("管理自定义分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: $editingGroup) { group in
                EditGroupSheet(group: group)
                    .environmentObject(appState)
            }
        }
    }
}

private struct EditGroupSheet: View {
    @EnvironmentObject private var appState: CompanionAppState
    @Environment(\.dismiss) private var dismiss

    @State private var draft: WatchlistGroup

    init(group: WatchlistGroup) {
        _draft = State(initialValue: group)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("分组信息") {
                    TextField("分组名称", text: $draft.name)
                    Picker("关联市场筛选", selection: $draft.marketFilter) {
                        Text("仅展示勾选标的").tag(MarketID?.none)
                        ForEach(MarketID.allCases) { market in
                            Text("并入 \(market.shortCode)").tag(MarketID?.some(market))
                        }
                    }
                }

                Section("包含自选标的") {
                    ForEach(appState.config.watchlist, id: \.self) { id in
                        let meta = appState.metadata(for: id)
                        let included = draft.instrumentIDs.contains(id)
                        Button {
                            if included {
                                draft.instrumentIDs.removeAll { $0 == id }
                            } else {
                                draft.instrumentIDs.append(id)
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(meta.displayNameZh)
                                        .foregroundStyle(.primary)
                                    Text(meta.id.rawValue)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: included ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(included ? Color.accentColor : .secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("编辑分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        appState.updateWatchlistGroup(draft)
                        dismiss()
                    }
                    .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
