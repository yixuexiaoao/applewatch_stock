# 变更日志 (CHANGELOG)

所有重要变更均记录在本文件中。格式遵循中文变更日志规范，并严格区分“已实测”与“待 CI / 真机实测”状态，不虚构未运行环境的测试结果。

---

## [1.3.2] - 2026-12-08

### 修复

- **修复本地开收盘提醒触发器缺失时区导致提前/错位触发的严重问题**：
  - 在 [MarketReminderScheduler.swift](Packages/MarketCore/Sources/MarketCore/Runtime/MarketReminderScheduler.swift) 中为 `SystemReminderNotificationClient` 新增并启用 `triggerDateComponents(for:)`，使用 Gregorian GMT 日历提取完整 `[.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second]` 并显式保留 GMT 时区，彻底避免 `UNCalendarNotificationTrigger` 因 `timeZone == nil` 按设备本地时区解析而导致北京时间（UTC+8）提前 8 小时触发的缺陷。
- **修复 1Panel 服务端 `UserConfig` 同步丢失 v1.1/v1.2 表盘复杂功能与夜盘配置**：
  - 在 [Server/app/models.py](Server/app/models.py) 中补齐 `ChangeDisplayFormat`、`ComplicationStyle` 枚举及 `UserConfig` 的 7 个缺失字段（`usIncludeOvernight`、`complicationMarket`、`complicationStockCount` 边界钳制 `0...2`、`complicationStocks` 格式校验、`complicationChangeFormat`、`complicationShowExchangeTime`、`complicationStyle`），防止 `PUT /v1/config` 时静默丢弃复杂功能与夜盘设置。
  - 在 [Server/app/calendars.py](Server/app/calendars.py) 与 [Server/app/main.py](Server/app/main.py) 中为 `CalendarService.evaluate_single` / `evaluate_all` 及 `GET /v1/markets` 透传 `include_overnight` 参数；在 `GET /v1/snapshot/widget` 中遵循服务端持久化的 `cfg.usIncludeOvernight` 并优先拉取 `cfg.complicationStocks` 行情。
- **修复行情直连拉取潜在崩溃与单标的解码异常扩散**：
  - 在 [QuoteProvider.swift](Packages/MarketCore/Sources/MarketCore/Quotes/QuoteProvider.swift) 中修复 `TwelveDataQuoteProvider.fetchQuotes` 遇到重复 `providerSymbol` 时的字典键冲突崩溃，按原顺序去重请求符号；为 TwelveData 与 Finnhub 补全 `URLError` → `QuoteProviderError.networkError` 包装、`503` → `.serviceUnavailable` 映射及 TwelveData 多标响应内 `401/403` 鉴权识别。
  - 修复 `FinnhubQuoteProvider.fetchQuotes` 在单个标的响应 JSON 异常时直接中断整批拉取的问题（改为跳过无效标的继续拉取其余标的）；同步在 [Server/app/quotes.py](Server/app/quotes.py) 补齐 TwelveData 多标响应 `401/403` 错误映射。
- **修复 Watch / iOS 前台行情轮询遗漏表盘自选股与 iOS 设置同步细节**：
  - 在 [WatchAppState.swift](Apps/Watch/State/WatchAppState.swift) 的 `trackedMetadataList()` 与 [CompanionAppState.swift](Apps/iOS/State/CompanionAppState.swift) 的 `deduplicatedTrackedIDs()` 中纳入 `config.complicationStocks`，确保表盘展示的自选股即使不在常规列表也会参与轮询刷新。
  - 在 [SettingsView.swift](Apps/iOS/Views/SettingsView.swift) 补齐“表盘风格”选择器及说明文字，并在服务端地址发生跨端同步变更时自动刷新输入框显示。

### 验证

> 以下验证均在本机 Windows 环境实际执行并观察到通过输出：

- **脚本语法与日历双目录校验**：Git Bash `bash -n Scripts/package_unsigned_ipa.sh` 通过；`.venv\Scripts\python.exe Scripts/validate_calendars.py --require-tzdata` 退出码 0（5 份市场日历 SHA-256 校验通过且双目录字节一致）。
- **静态交叉校验**：`.venv\Scripts\python.exe Scripts/verify_swift_static.py` 退出码 0（51 个 Swift 文件语法与括号平衡、0 违规、0 敏感信息泄露，`VERSION` 1.3.2 / `Base.xcconfig` Build 7 对齐）。
- **Python 与服务端回归测试**：`.venv\Scripts\python.exe -m pytest Tests/Python Server/tests -v` 共 **28 passed**（含新增 `test_config_preserves_v1_2_complication_and_overnight_fields` 覆盖服务端 7 字段持久化、`complicationStockCount` 钳制、非法 `complicationStocks` 校验及 `/v1/markets?include_overnight=true` 与 `/v1/snapshot/widget`）。

### 待 CI 与真机实测项

- **GitHub Actions macOS Runner（`main` 及 `v1.3.2` Release）**：`swift test`（含新增 `testSystemReminderTriggerDateComponentsPreserveGMTTimeZone` 与 `testTwelveDataDuplicateProviderSymbolAndFinnhubSingleSymbolDecodeResilience` 单测）、Xcode iOS/watchOS 模拟器编译、真机无签归档、IPA 打包及 GitHub Release `v1.3.2` 发布。
- **真机实测**：Apple Watch 与 iPhone 端本地提醒到点触发时间准确性、Mode B 服务端配置全字段双向同步与表盘自选股前台自动刷新表现（Windows 无真机环境）。

---

## [1.3.1] - 2026-12-08

### 修复

- **修正美股纳斯达克 23/5 夜盘开盘时间与每日暂停窗口（依据 Nasdaq 官方公告 `ETA2026-77`）**：
  - 将 [SessionEngine.swift](Packages/MarketCore/Sources/MarketCore/Engine/SessionEngine.swift) 中的美股夜盘起始时间由 `20:00 ET` 修正为 **`21:00 ET`**（`21:00–04:00 ET`，周日 `21:00 ET` 开盘至周五 `20:00 ET` 收市；对应冬令时北京时间 **10:00–17:00**、夏令时北京时间 **09:00–16:00**），彻底解决冬令时北京时间 `09:00–10:00` 提前 1 小时误显为夜盘的问题。
  - 在 `SessionEngine` 与 [MarketModels.swift](Packages/MarketCore/Sources/MarketCore/Models/MarketModels.swift) 中完整建模每日 `20:00–21:00 ET`（冬令时北京时间 `09:00–10:00` / 夏令时 `08:00–09:00`）1 小时全行业暂停维护窗口：
    - 周一至周四盘后（`16:00–20:00 ET`）主倒计时指向 `20:00 ET`（`距暂停`），次要提示指向 `21:00 ET`（`夜盘`）；周五或节前盘后显示 `距闭市`。
    - 每日暂停窗口内显示阶段 `暂停`、`距夜盘` 倒计时及精确 1 小时圆环进度。
  - 同步更新 Watch 与 iOS 全部界面文案及北京时间参考（[WatchSettingsView.swift](Apps/Watch/Views/WatchSettingsView.swift)、[MarketDetailView.swift](Apps/Watch/Views/MarketDetailView.swift)、[SettingsView.swift](Apps/iOS/Views/SettingsView.swift)、[ComplicationPreviewView.swift](Apps/iOS/Views/ComplicationPreviewView.swift)、[MarketsOverviewView.swift](Apps/iOS/Views/MarketsOverviewView.swift)），显式列出 `每日暂停 20:00–21:00 ET`。
  - 同步更新 [Scripts/generate_calendars.py](Scripts/generate_calendars.py) 中 `XNAS` 日历说明并重新生成 SHA-256，同步为服务端 [Server/app/calendars.py](Server/app/calendars.py) 补齐 `include_overnight` 与 `20:00–21:00 ET` 暂停/夜盘评估逻辑。

### 验证

> 以下验证均在本机 Windows 环境实际执行并观察到通过输出：

- **日历重新生成与双目录严格校验**：`.venv\Scripts\python.exe Scripts/generate_calendars.py` 与 `Scripts/validate_calendars.py --require-tzdata` 退出码 0（5 份日历 SHA-256 与双目录字节一致）。
- **静态交叉校验与 Python 测试**：Git Bash `bash -n Scripts/package_unsigned_ipa.sh` 通过；`.venv\Scripts\python.exe Scripts/verify_swift_static.py` 退出码 0（51 个 Swift 文件 0 违规、0 敏感信息泄露，`VERSION` 1.3.1 / `Base.xcconfig` Build 6 对齐）；`.venv\Scripts\python.exe -m pytest Tests/Python Server/tests -v` 共 **27 passed**（含新增纳斯达克 `20:00–21:00 ET` 暂停与 `21:00 ET` 夜盘开盘断言）。

### 待 CI 与真机实测项

- **GitHub Actions macOS Runner（`main` 及 `v1.3.1` Release）**：`swift test`（含新增冬令时 `09:30 UTC+8` 暂停与 `10:00 UTC+8` 夜盘开盘单测）、Xcode 16 iOS/watchOS 模拟器编译、真机无签归档、IPA 打包及 GitHub Release `v1.3.1` 发布。

---

## [1.3.0] - 2026-12-07

### 修复

- **彻底修复图文表盘边角 `04...` 截断与圆环底部挤压 (`Widgets/Watch/Views/`, `Packages/MarketCore/`, `Packages/MarketUI/`)**：
  - 新增 `PhaseGuidance.compactPhaseBadgeZh`（严格 ≤ 2 个汉字，将 `周末休市`/`已闭市` 统一为 `休市`、`收盘竞价` 统一为 `收竞`、`节假日` 统一为 `假日`）与 `MarketFormatters.ultraCompactCountdownString`（严格 ≤ 3 字符，如 `24m`、`2h`、`12h`、`2d`）。
  - 图文表盘角落弧形 `Gauge` 改为左端显示 2 字阶段（如 `夜盘`）、右端显示 ≤ 3 字符剩余倒计时（如 `24m`），彻底消除 5 字符 `04:00` 在弧形端点被裁成 `04...` 的问题。
  - 圆形与矩形左侧 `Gauge(.accessoryCircular)` 圆环底部缺口改为单字市场标识（`美/A/港/日/韩`），精确结束时间（如 `→04:00`）移至矩形右侧数字时间旁完整呈现，确保所有槽位 40–49mm 全尺寸零截断。
- **修复表盘当地时间与手表时钟不同步（慢几分钟）问题 (`Widgets/Watch/Providers/`)**：
  - `WidgetDataLoader` 新增 `liveClockTimelineDates` 与 `mergedLiveClockTimelineDates`，为所有手表小组件预生成未来 **60 分钟逐整分钟对齐**的 Timeline 条目及后续交易时段边界节点，并调整纯时钟重载周期为 55 分钟（活跃行情为 15 分钟），确保交易所当地时间、圆环进度与剩余分钟随 Apple Watch 时钟逐分钟精准跳动。
- **修复黑色 OLED 表盘夜盘文字偏暗问题 (`Packages/MarketUI/`)**：
  - 将 `MarketTheme` 中 `.overnight` 语义色由深靛蓝（`.indigo`）升级为高对比度亮青色（`.cyan`），并优化角落内角休市态亮度，确保暗色表盘边缘清晰可读。

### 优化

- **iPhone 预览实验室与单测同步**：
  - `ComplicationPreviewView` 同步 1.3.0 边角与圆环排布；新增 `compactPhaseBadgeZh` 与 `ultraCompactCountdownString` 单元测试；版本升至 `1.3.0`（Build `5`）并发布 `v1.3.0` 正式版标签。

### 验证

> 以下验证均在本机 Windows 环境实际执行并观察到通过输出：

- **脚本语法、静态交叉校验与测试**：Git Bash `bash -n Scripts/package_unsigned_ipa.sh` 通过；`.venv\Scripts\python.exe Scripts/verify_swift_static.py` 退出码 0（51 个 Swift 文件词法与括号平衡、0 违规、0 敏感信息泄露，`VERSION` 1.3.0 / `Base.xcconfig` Build 5 全量对齐）；`.venv\Scripts\python.exe Scripts/validate_calendars.py --require-tzdata` 退出码 0；`.venv\Scripts\python.exe -m pytest Tests/Python Server/tests -v` 共 **26 passed**。

### 待 CI 与真机实测项

- **GitHub Actions macOS Runner（`main` 及 `v1.3.0` Release）**：`swift test`、`xcodegen generate`、Xcode 16 iOS/watchOS 模拟器编译、真机无签归档、无签 Companion IPA 校验及 GitHub Release `v1.3.0` 自动发布。
- **Apple Watch 图文表盘实机复核**：确认角落槽位 `美 / 03:36` + `夜盘 ━━━● 24m` 完整无截断且逐分钟实时跳动。

---

## [1.2.0] - 2026-12-07

### 新增

- **四套 watchOS 表盘风格系统 (`Packages/MarketCore/`, `Widgets/Watch/`)**：
  - 新增 `ComplicationStyle`（`ringStocks` 圆环+自选 [默认]、`splitClockStocks` 左时钟右自选、`timelineBar` 时段进度条、`classicCompact` 经典紧凑），支持在手表 `设置 → 表盘复杂功能定制` 与 iPhone `表盘配置与预览` 实时切换并同步。
  - 在 `MarketWristWidgetsBundle` 新增第 5 款独立纯静态表盘组件 `MarketSplitDashboardWidget`（`左时钟右自选`，`kind: "MarketSplitDashboard"`），可直接与 `股市圆环与自选` 同时添加在表盘不同槽位。
  - `MarketEvaluation` 新增全时段归一化进度 `ringProgress`（覆盖夜盘、早盘、正盘、盘后、午休及休市倒计时），`MarketID` 新增单字标签 `singleCharTag`（`美/A/港/日/韩`），`MarketFormatters` 新增无空格紧凑倒计时 `compactCountdownString`（如 `56m`、`1h25`、`12h`、`2d3h`）。

### 优化

- **彻底解决表盘重复时间与文字截断问题 (`Widgets/Watch/Views/`)**：
  - **矩形槽位（Rectangular / 智能叠放）**：
    - 默认「圆环+自选」：左侧原生 watchOS `Gauge(.accessoryCircular)` 圆环展示当前时段进度、中心显示所属时段与剩余时间、圆环底部显示该时段结束时间；右侧仅显示一次当地时间与市场标签，下方清晰展示 0–2 只自选涨跌或下一时段提示（纯时钟模式自动展示倒计时与正盘时段，不再占位 `--`）。
    - 「左时钟右自选」：左侧大号数字时间 + 市场阶段 + 紧凑倒计时，竖线分隔右侧 1–2 只自选涨跌。
    - 「时段进度条」：顶栏单次时间、中栏线性进度条 + 紧凑倒计时、底栏双股横向速览。
    - 「经典紧凑」：去掉冗余「美东」前缀与重复标题，确保 40–49mm 表盘完整不截断。
  - **圆形槽位（Circular）**：升级为原生 `Gauge(.accessoryCircular)` 进度圆环，环内展示时段与倒计时、环底展示时段结束时间。
  - **角落槽位（Corner）**：内角仅展示单字市场 + 当地时间（消除内角与外弧重复显示时间的冗余），外弧在圆环/进度条风格下渲染原生弧形 `Gauge`（起止标注「所属时段 → 结束时间」），其余风格展示精简短标签，彻底杜绝截断。
  - **行内槽位（Inline）**：压缩至 14 字以内紧凑格式（如 `美夜盘 03:04 距早盘56m`），不再出现 `距离早盘…` 截断。
- **iPhone 表盘预览实验室同步升级 (`Apps/iOS/`)**：
  - `ComplicationPreviewView` 接入 4 套表盘风格实时预览与一键同步，`CompanionAppState` 支持保存与同步 `complicationStyle`。

### 验证

> 以下验证均在本机 Windows 环境实际执行并观察到通过输出：

- **脚本语法、静态交叉校验与测试**：Git Bash `bash -n Scripts/package_unsigned_ipa.sh` 通过；`.venv\Scripts\python.exe Scripts/verify_swift_static.py` 退出码 0（51 个 Swift 文件词法与括号平衡、0 违规、0 处 `AppIntents` 残留、0 敏感信息泄露，`VERSION` 1.2.0 / `Base.xcconfig` Build 4 全量对齐）；`.venv\Scripts\python.exe Scripts/validate_calendars.py --require-tzdata` 退出码 0；`.venv\Scripts\python.exe -m pytest Tests/Python Server/tests -v` 共 **26 passed**。

### 待 CI 与真机实测项

- **GitHub Actions macOS Runner**：`swift test`（含新增 `ComplicationStyle`、`singleCharTag`、`compactCountdownString` 单元测试）、`xcodegen generate`、Xcode 16 iOS/watchOS 模拟器编译、真机无签归档及 `MarketWrist-unsigned-companion-ipa` 打包。
- **Apple Watch 真机视觉核验**：40–49mm 表盘四类槽位（圆形圆环、角落弧形进度、矩形圆环+自选 / 左时钟右自选、行内槽位）实机观感与零截断确认。

---

## [1.1.1] - 2026-12-07

### 修复

- **小组件彻底去除 `AppIntents` 依赖，改为全纯静态 `StaticConfiguration` (`Widgets/Watch/`, `project.yml`)**：
  - 将 `MarketClockQuickWidget`（股市时钟与自选）、`MarketCountdownWidget`（美股全时段时钟）、`IndexChangeWidget`（指数与个股涨跌）与 `WatchlistSummaryWidget`（全球市场与自选摘要）全部切换为纯 `StaticConfiguration` + `TimelineProvider`，移除 `Widgets/Watch/Intents/WidgetConfigurationIntents.swift` 与 `MarketWristWatchWidgets` 对 `AppIntents.framework` 的链接。
  - 彻底消除 Xcode 生成 `Metadata.appintents/` 后因 WatchBridge 重签改写 `CFBundleIdentifier` 导致扩展元数据失配、被 watchOS `chronod` 静默忽略的风险。
- **自动识别 WatchBridge 分配的 App Group 共享容器 (`Packages/MarketCore/`)**：
  - `SharedContainerResolver` 新增 `derivedCompanionAppGroupID(from:)`，当未在 `Info.plist` 显式配置 `MWAppGroupID` 时，自动根据 Watch App / `.appex` 运行时 `CFBundleIdentifier` 推导 WatchBridge 分配的 `group.<主BundleID>`，使手表设置与小组件共享配置；若免费账号未授予 App Group 则零报错降级回独立沙箱。

### 新增

- **手表端 `.appex` 本地体检诊断 (`Apps/Watch/`)**：
  - `WatchAppState` 新增 `inspectLocalWidgetExtensionHealth()`，`WatchSettingsView`「表盘组件状态与体检」分组直接展示本机版本、共享组状态、`PlugIns/MarketWristWatchWidgets.appex` 是否存在、Bundle ID 层级匹配、`NSExtensionPointIdentifier`、可执行权限、描述文件 `embedded.mobileprovision` 大小、`_CodeSignature` 签名、日历文件数量及 `Metadata.appintents` 状态，并同步写入脱敏诊断日志。
- **IPA 清单增强与纯静态门禁 (`Scripts/`)**：
  - `Scripts/package_unsigned_ipa.sh` 断言 `.appex` 内不存在 `Metadata.appintents`，并将完整 `Widget Info.plist` 与 `.appex` 文件清单输出至 `build/ipa-manifest.txt`；`Scripts/verify_swift_static.py` 同步升级 `1.1.1 (3)` 与纯静态小组件校验。

### 验证

> 以下验证均在本机 Windows 环境实际执行并观察到通过输出：

- **脚本语法、静态交叉校验与测试**：Git Bash `bash -n Scripts/package_unsigned_ipa.sh` 通过（纯 LF 无 CRLF）；`.venv\Scripts\python.exe Scripts/verify_swift_static.py` 退出码 0（51 个 Swift 文件词法与括号平衡、0 违规、0 处 `AppIntents` 残留、0 敏感信息泄露）；`.venv\Scripts\python.exe Scripts/validate_calendars.py --require-tzdata` 退出码 0；`.venv\Scripts\python.exe -m pytest Tests/Python Server/tests -v` 共 **26 passed**。

### 待 CI 与真机实测项

- **GitHub Actions macOS Runner**：`swift test`（含新增 `derivedCompanionAppGroupID` 单测）、`xcodegen generate`、Xcode 16 iOS/watchOS 模拟器编译、真机无签 `xcodebuild archive` 及 `MarketWrist-unsigned-companion-ipa` 产出验证。
- **Apple Watch 真机联调**：WatchBridge 安装 v1.1.1 后检查表盘复杂功能/智能叠放可见性及「设置 → 表盘组件状态与体检」真机输出。

---

## [1.1.0] - 2026-12-07

### 新增

- **零依赖静态表盘组件与多格式支持 (`Widgets/Watch/`)**：
  - 在 `MarketWristWidgetsBundle` 首位新增基于 `StaticConfiguration` 的 `MarketClockQuickWidget`（`kind: "MarketClockQuick"`，名称「股市时钟与自选」），支持 `accessoryCircular`、`accessoryRectangular`、`accessoryInline`、`accessoryCorner` 四种槽位，无复杂 Intent 依赖即可立即可见。
  - `SelectMarketIntent`、`SelectInstrumentIntent` 与 `WatchlistSummaryIntent` 升级 `ChangeFormatAppEnum`、`StockCountAppEnum`、市场当地时间及股票 1/2 配置；表盘视图全面接入 `phaseGuidance`、交易所当地时间与 0–2 只股票涨跌幅/涨跌额/双显示切换。
- **美股夜盘全天四段引擎与语义指引 (`Packages/MarketCore/`, `Packages/MarketUI/`)**：
  - `SessionEngine` 支持 `includeOvernight: Bool`，为美股生成 `20:00–04:00 ET` 夜盘时段（含周日 20:00 ET 开盘、跨午夜归属及节假日跳过）；`MarketEvaluation` 新增 `phaseGuidance: PhaseGuidance`（提供 `夜盘`/`早盘`/`盘中`/`盘后`/`午休` 与 `距早盘`/`距开盘`/`距夜盘`/`距收盘` 等语义倒计时指引）。
  - `UserConfig` 新增 `usIncludeOvernight`、`complicationMarket`、`complicationStockCount`、`complicationStocks`、`complicationChangeFormat`、`complicationShowExchangeTime`，保持 v1.0.0 旧配置 100% 向后兼容迁移。
  - `MarketFormatters` 新增 `exchangeLocalClockString`、`marketTimeZoneShortName`、`compactAmountDeltaString`、`changeDisplayString`；`PriceChangeView` 新增 `changeFormat: ChangeDisplayFormat = .percent`。
- **iOS Companion 与 Watch 端配置联动 (`Apps/iOS/`, `Apps/Watch/`)**：
  - `CompanionAppState` 接入 `usIncludeOvernight` 评估并新增表盘配置修改与 `WatchConnectivity`/Mode B 同步方法。
  - `MarketsOverviewView` 卡片展示交易所当地时间、`phaseBadgeZh` 与 `nextEventLabelZh` 倒计时，详情页中美股完整列出夜盘 / 早盘（盘前） / 正盘 / 盘后四段时段。
  - `ComplicationPreviewView` 升级为交互式表盘配置与预览实验室，支持切换目标市场、美股夜盘及真实阶段模拟、当地时间开关、0/1/2 只股票选择、涨跌格式及一键「保存到手表表盘配置并同步」。
  - `SettingsView` 与 `WatchSettingsView` 新增美股夜盘开关及表盘默认配置入口；Watch 端新增 `WidgetCenter` 刷新与已启用复杂功能状态诊断。
- **表盘排查文档**：
  - [`Docs/INSTALLATION_AND_SIGNING.md`](Docs/INSTALLATION_AND_SIGNING.md) 新增第 6 节「Apple Watch 表盘复杂功能搜不到 MarketWrist 排查指南」。

### 修复

- **彻底解决 `.appex` 找不到 `Bundle.module` 崩溃与框架缺失**：
  - [`project.yml`](project.yml) 为 `MarketWristWatch` 与 `MarketWristWatchWidgets` 目标显式打包 `Resources/Calendars`（`type: folder`, `buildPhase: resources`），为 `MarketWristWatchWidgets` 设置 `APPLICATION_EXTENSION_API_ONLY: YES` 并显式链接 `AppIntents.framework`。
  - `CalendarRepository` 新增 `sharedLightweight` 单例，并重构 `loadBundledCalendar(for:)` 安全查找链（优先从 `Bundle.main`、类所在 Bundle 及物理存在的 `MarketCore_MarketCore.bundle` 加载），避免 `.appex` 内访问 `Bundle.module` 引发 `fatalError`。
- **消除 Widget 占位回调磁盘 I/O 风险**：
  - 4 个 Timeline Provider 的 `placeholder(in:)` 全部改由纯内存 `WidgetPlaceholderFactory` 构造，不再访问磁盘、日历文件或缓存存储。
- **动态 App Group 与组件显示名称对齐**：
  - `SharedContainerResolver` 改为从 `Info.plist` 的 `MWAppGroupID` 动态解析 App Group ID（未配置时返回空串避免控制台容器报错噪声）；iOS / Watch / Widget 三端 `Info.plist` 统一补充 `MWAppGroupID = $(MW_APP_GROUP_ID)`。
  - `Widgets/Watch/Info.plist` 的 `CFBundleDisplayName` 调整为 `MarketWrist`；`VERSION` 升至 `1.1.0`，[`Config/Base.xcconfig`](Config/Base.xcconfig) 升至 `MW_MARKETING_VERSION = 1.1.0`、`MW_BUILD_NUMBER = 2`。

### 优化

- **IPA 打包门禁与静态核查升级**：
  - [`Scripts/package_unsigned_ipa.sh`](Scripts/package_unsigned_ipa.sh) 新增检查 `.appex/Calendars/` 下 5 份日历物理存在、`Widget Info.plist` 含有效 `CFBundleDisplayName` 与 `NSExtensionPointIdentifier == com.apple.widgetkit-extension`，并将状态输出至 `build/ipa-manifest.txt`（保持 macOS Bash 3.2 兼容）。
  - [`Scripts/verify_swift_static.py`](Scripts/verify_swift_static.py) 同步校验 `PhaseGuidance`、`ChangeDisplayFormat`、`MarketClockQuickWidget`、`placeholder(in:)` 纯内存约束、`VERSION`/`Base.xcconfig`/`project.yml`/`Info.plist` 对齐情况。

### 验证

> 以下验证均在本机 Windows 环境实际执行并观察到完整通过输出：

- **Swift 与工程静态交叉校验**：`python Scripts/verify_swift_static.py` 退出码 0（全部 52 个 `.swift` 文件词法与括号平衡通过，0 处禁止导入或 `.timer`，`MarketCore=75` / `MarketUI=7` 公开类型与 `51` 处跨模块引用一致，0 处敏感信息泄露，`VERSION` / `Base.xcconfig` / `project.yml` / Plist / AppIcon 完全对齐）。
- **日历严格校验与 Python 测试套件**：`.venv\Scripts\python.exe Scripts/validate_calendars.py --require-tzdata` 退出码 0；`.venv\Scripts\python.exe -m pytest Tests/Python Server/tests -v` 共 **26 passed**。
- **IPA 打包脚本语法与模拟归档验证**：Git Bash `bash -n Scripts/package_unsigned_ipa.sh` 退出码 0（0 处 CRLF，无 Bash 3.2 `$(` heredoc 冲突）；基于临时模拟 `.xcarchive`（以 Python shim 替代 `zip`）实测正向打包及缺失 `.appex` 日历 / 空 `CFBundleDisplayName` 负向拦截均符合预期。

### 待 CI 与真机实测项

- **GitHub Actions macOS Runner**：`swift test --package-path Packages/MarketCore`、`swift test --package-path Packages/MarketUI`、`xcodegen generate`、Xcode 16 iOS/watchOS 模拟器编译、真机无签 `xcodebuild archive` 及原生 `Scripts/package_unsigned_ipa.sh` 产出验证。
- **Apple Watch 真机联调**：WatchBridge / Xcode Personal Team 重签安装后冷启动 Watch App、长按表盘添加 `股市时钟与自选` 复杂功能、美股夜盘四段与涨跌格式同步实测。

---

## [1.0.0] - 2026-12-07

### 新增

- **2026–2027 全球五大交易所日历引擎与资产**
  - 新增 [`Scripts/generate_calendars.py`](Scripts/generate_calendars.py) 与 [`Scripts/validate_calendars.py`](Scripts/validate_calendars.py)，生成并严格校验 `XSHG`、`XHKG`、`XNAS`、`XTKS`、`XKRX` 五份 2026–2027 年度 JSON 日历（`schemaVersion: 1`，`calendarVersion: "2026.12.07-v1"`），字节同步至 `Resources/Calendars/` 与 `Packages/MarketCore/Sources/MarketCore/Resources/Calendars/`。
  - 覆盖 2026 官方确认日期及 2027 推算日期（标记 `provisional`）：美股夏/冬令时与感恩节次日/平安夜提前收盘（13:00 ET 常规收盘、17:00 ET 盘后结束）、港股半日市与 CAS 竞价随机窗口（`16:08–16:10` / `12:08–12:10`）、A 股调休周末永不开市（`ADJUSTED_WEEKEND_CLOSED`）、日股午休与韩股无午休及 CSAT 高考日延后开盘（`10:00–16:30 KST`）。
- **跨平台共享核心包 `Packages/MarketCore/` 与 UI 组件包 `Packages/MarketUI/`**
  - `MarketCore`：零 `UIKit/SwiftUI/WatchKit/WidgetKit` 依赖，实现 `SessionEngine`、`CalendarRepository`（内置 SHA-256 校验与损坏回滚）、`QuoteSanitizer`（`NaN`/`<=0`/缺失时间戳/错币种/防旧包覆盖）、`QuoteCacheStore`（20MB 上限原子写盘）、`QuoteProviderFactory`（纯时钟/演示预览/自建服务/Twelve Data/Finnhub）、`ConfigMerger`、`AdaptivePollingController`、`SharedContainerResolver`（无 App Group 零报错降级）、`KeychainStore`、`DeepLinkRoute`、`DiagnosticLogger`/`LogSanitizer` 与 `MarketReminderScheduler`。
  - `MarketUI`：实现 `MarketTheme`（红涨绿跌/绿涨红跌 + `▲/▼` 防色盲）、`MarketFormatters`、`SessionStatusBadge`、`PriceChangeView`、`SafeCountdownText`（严禁 `.timer`）、`SessionTimelineBar` 与 `IntradaySparklineView`。
- **iOS Companion 与 watchOS 独立应用 + WidgetKit 表盘组件**
  - `Apps/iOS/`：实现四大模块（市场总览、自选与分组管理、表盘预览实验室、设置与诊断），支持 `WatchConnectivity`、Mode B HTTPS 配置同步（`ETag`/`If-Match`/HTTP 409 冲突合并）、Keychain 凭据脱敏状态与 Siri 快捷指令。
  - `Apps/Watch/`：现代 watchOS 10+ 单 Target 应用，支持脱离手机离线计时与独立联网、表盘深链接直达与后台退避停止轮询。
  - `Widgets/Watch/`：提供 `MarketCountdown`、`IndexChange`、`WatchlistSummary` 三款表盘复杂功能与 Smart Stack 相关性权重，支持 `circular` / `rectangular` / `inline` / `corner` 四种形态与 AOD 降亮度适配。
- **可选 1Panel FastAPI + SQLite 后端桥接服务 `Server/`**
  - 实现 `/healthz`、`/v1/markets`、`/v1/calendars/{market}`、`/v1/instruments`、`/v1/quotes/batch`、`/v1/snapshot/widget`、`/v1/history/{instrument_id}`、`/v1/config`（GET/PUT）、`/v1/events/economic`，支持读写双 Token 隔离、滑动窗口限频（429 + `Retry-After`）、GZip、SQLite WAL 乐观锁与日志凭证脱敏。
- **工程构建、CI/CD、图标与安装续签自动化**
  - 新增 `project.yml`（XcodeGen）、`Config/Base.xcconfig`、`Config/LocalSigning.xcconfig.template`、[`Scripts/generate_app_icons.py`](Scripts/generate_app_icons.py)（1024×1024 不含 Alpha 通道深海蓝渐变表盘图标）、[`Scripts/package_unsigned_ipa.sh`](Scripts/package_unsigned_ipa.sh)、[`Scripts/configure_signing.sh`](Scripts/configure_signing.sh)、[`Scripts/mac_auto_resign.sh`](Scripts/mac_auto_resign.sh)、[`Scripts/com.marketwrist.resign.plist.template`](Scripts/com.marketwrist.resign.plist.template)、[`Scripts/verify_swift_static.py`](Scripts/verify_swift_static.py) 与 [`.github/workflows/ci.yml`](.github/workflows/ci.yml)。
  - 新增全套中文文档：`README.md`、`CHANGELOG.md`、`Docs/ARCHITECTURE_OPTIMIZATIONS.md`、`Docs/INSTALLATION_AND_SIGNING.md`、`Docs/SERVER_DEPLOYMENT_1PANEL.md`、`Docs/API_V1.md` 与 `Docs/TEST_ACCEPTANCE_MATRIX.md`。

### 优化

- 实施并落地 10 项系统性架构优化（详见 [Docs/ARCHITECTURE_OPTIMIZATIONS.md](Docs/ARCHITECTURE_OPTIMIZATIONS.md)）：有限区间 `SafeCountdownText` 替代 `.timer` 防反向倒计时、Widget 无 App Group 静态实体降级、CAS 随机窗口双边界建模、跨午夜美股交易日归属与覆盖期过期保护、Swift `CanonicalJSONValue` 兼容 SHA-256 校验与损坏自动回滚、Watch/iOS 双端并发冲突合并与服务端乐观锁、读写双 Token 最小权限与日志正则脱敏、纯时钟默认零造假行情管线、紧凑型 `/v1/snapshot/widget` 路由、单 Target watchOS 现代化工程与自动化 Companion IPA 结构门禁。

### 验证

> 以下验证均在本机 Windows 环境实际执行并观察到完整通过输出：

- **日历生成与双目录校验**：
  - `python Scripts/generate_calendars.py`：退出码 0，生成 5 份日历并同步 10 个 JSON 文件（`XSHG` 73 条例外、`XHKG` 34 条、`XNAS` 23 条、`XTKS` 36 条、`XKRX` 32 条）。
  - `python Scripts/validate_calendars.py` 与 `.venv` 含 `tzdata` 严格校验：退出码 0。
- **Python 单元测试与 FastAPI 集成测试**：
  - `pytest Tests/Python Server/tests -v`：**26 passed**（`Tests/Python/test_calendars.py` 15 项 + `Server/tests/test_server.py` 11 项）。
- **AppIcon 资产生成**：
  - `python Scripts/generate_app_icons.py`：生成 `Apps/iOS` 与 `Apps/Watch` 两套 `1024x1024` 8-bit RGB PNG（`color_type=2`，无 Alpha 通道），重复运行字节幂等。
- **Swift 与工程静态交叉校验**：
  - `.venv\Scripts\python.exe Scripts/verify_swift_static.py`：检查全部 52 个 `.swift` 文件（`MarketCore` 19 个、`MarketUI` 9 个、`WidgetViews` 3 个及 `Apps/` 全量文件）括号/字符串/插值配对平衡；0 处 `style: .timer`；0 处禁止框架导入；`MarketCore` 73 个公开类型与 `MarketUI` 7 个公开类型与上层 47 处跨模块引用一致；0 处明文私钥/Email/UDID 泄露；`project.yml` / `Base.xcconfig` / Plist / Entitlements / AppIcon 资产完全对齐。

### 待真机与 CI 实测项

- **GitHub Actions macOS Runner（待推送至 GitHub 触发）**：
  - `swift test --package-path Packages/MarketCore`（21 项 Swift 单元测试）与 `swift test --package-path Packages/MarketUI`（7 项 Swift 单元测试）；
  - `xcodegen generate` 与 Xcode 16 iOS/watchOS 模拟器编译；
  - `xcodebuild archive` 真机无签构建与 `Scripts/package_unsigned_ipa.sh` Companion IPA 产出验证。
- **Docker 容器与真机硬件实测（当前 Windows 无 Swift/Xcode/Docker 运行时及真机配对环境）**：
  - `Server/docker-compose.yml` 在 1Panel 宿主机的容器构建、HTTPS 反代与跨设备联调；
  - macOS Xcode Personal Team 真机安装、WatchBridge Windows/macOS 重签安装及第 8 天续签数据/组件保留实测（`T18`）；
  - Apple Watch 40–49mm 表盘 4 种形态截断/着色/AOD/VoiceOver 实测（`T14`–`T16`）与实盘授权行情数据源（Twelve Data / Finnhub）延迟与配额实测。
