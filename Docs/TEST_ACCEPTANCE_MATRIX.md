# MarketWrist 测试验收矩阵（T01–T20）

本文档对应项目 `T01`–`T20` 核心验收标准，如实记录每条用例的**覆盖位置**、**当前实际执行状态**与**待 CI / 真机实测说明**。

> **状态标记约定**：
> - `已实测通过（本地 Python）`：已在当前 Windows 环境运行并观察到 `PASSED` 输出；
> - `已编写待 CI 实测（SwiftPM）`：测试代码已落盘并完成词法/接口静态核对，待 GitHub Actions `macos-15` Runner 运行 `swift test`；
> - `待真机/容器实测`：需要物理 iPhone / Apple Watch（Personal Team / WatchBridge）或 Docker 宿主机现场测试。

---

## T01–T20 逐条对照矩阵

| 编号 | 场景与验收预期 | 对应实现 / 测试用例 | 当前状态 |
|---|---|---|---|
| **T01** | 纽约夏令时 21:30、冬令时 22:30（北京时间）常规开盘 | `SessionEngine`；[`CalendarAndSessionEngineTests.swift`](../Packages/MarketCore/Tests/MarketCoreTests/CalendarAndSessionEngineTests.swift) (`testT01_USMarketDSTSummerVsWinterRegularOpenInBeijingTime`)；[`test_server.py`](../Server/tests/test_server.py) | 服务端 Python 测试 **已实测通过**；Swift 测试 **已编写待 CI 实测** |
| **T02** | 2026-12-07 美股 09:30 ET 对应北京同日 22:30 开盘、次日 05:00 收盘 | `SessionEngine`；`testT02_Dec07_2026_USRegularHoursAndPreMarketCountdown`；[`test_calendars.py`](../Tests/Python/test_calendars.py) (`test_xnas_regular_and_early_close_days`) | Python 日历与服务端 **已实测通过**；Swift 测试 **已编写待 CI 实测** |
| **T03** | 北京周六凌晨，美东仍为周五常规盘/盘后，按纽约交易日不误判周末 | `SessionEngine`（`[localDate - 1, +1]` 扫描）；`testT03_BeijingSaturdayMorningUSFridayRegularAndAfterHours`；[`calendars.py`](../Server/app/calendars.py) | 服务端 Python 测试 **已实测通过**；Swift 测试 **已编写待 CI 实测** |
| **T04** | 美股周末/节假日不倒数到虚假工作日，跳过假日到下一官方交易日 | `SessionEngine`；`testT04_USHolidayAndWeekendSkipToNextOfficialTradingDay` | **已编写待 CI 实测（SwiftPM）** |
| **T05** | NYSE 特殊提前收盘（2026-11-27 13:00 ET 常规收盘、17:00 ET 盘后结束） | `XNAS.json` + `SessionEngine`；`testT05_USEarlyCloseNov27_2026_EndsAt1300ETRegularAnd1700ETAfterHours`；`test_xnas_regular_and_early_close_days` | Python 日历测试 **已实测通过**；Swift 测试 **已编写待 CI 实测** |
| **T06** | A股 11:30–13:00、日股 11:30–12:30 午休正确；韩股 09:00–15:30 连续交易不误判午休 | `testT06_LunchBreakInASharesAndJPXVsContinuousKRX`；`test_xtks_lunch_break_and_2026_2027_holidays`；`test_xkrx_no_lunch_break_and_csat_delayed_open` | Python 日历测试 **已实测通过**；Swift 测试 **已编写待 CI 实测** |
| **T07** | 港股 CAS 随机收盘窗口（16:08–16:10）与半日市（12:08–12:10），不虚构确切秒 | `RandomCloseWindow` + `MarketFormatters.randomWindowString`；`testT07_HKEXClosingAuctionRandomWindowAndHalfDay`；[`MarketUITests.swift`](../Packages/MarketUI/Tests/MarketUITests/MarketUITests.swift)；`test_xhkg_cas_random_window_and_half_days` | Python 日历与服务端 **已实测通过**；Swift 测试 **已编写待 CI 实测** |
| **T08** | 春节、国庆、年末、A股调休周末（2026-10-10 不开市）与 KRX 高考日（2026-11-19 10:00 开盘） | `testT08_AdjustedWeekendClosedAndKoreaCSATDelayedOpen`；`test_xshg_adjusted_weekends_and_holidays`；`test_xkrx_no_lunch_break_and_csat_delayed_open` | Python 日历与服务端 **已实测通过**；Swift 测试 **已编写待 CI 实测** |
| **T09** | 时区切换、手机手表时间差与 DST 日切时绝对时间准确 | `TimezoneDisplayMode.resolveTimeZone` + `MarketFormatters`；`testT09_T10_TimezoneResolutionAndSessionBoundaries`；`testTimeAndDateFormattingAcrossTimezonesAndDST` | **已编写待 CI 实测（SwiftPM）** |
| **T10** | 倒计时归零与系统推迟 Timeline 时禁止反向计时，切换至下一节点 | [`SafeCountdownText.swift`](../Packages/MarketUI/Sources/MarketUI/Components/SafeCountdownText.swift)；`verify_swift_static.py` 静态禁 `.timer`；[`MarketWidgetProviders.swift`](../Widgets/Watch/Providers/MarketWidgetProviders.swift) 预置边界点 | 静态禁止 `.timer` **已实测通过**；Widget Timeline 运行态 **待 CI / 真机实测** |
| **T11** | 网络断开 / 超时 / HTTP 429 尊重 `Retry-After`、指数退避、时间仍可用、无请求风暴 | [`AdaptivePollingController.swift`](../Packages/MarketCore/Sources/MarketCore/Runtime/AdaptivePollingController.swift)；[`QuoteAndSanitizerTests.swift`](../Packages/MarketCore/Tests/MarketCoreTests/QuoteAndSanitizerTests.swift) (`testT11_ServerProviderHandles429RetryAfterAnd304ETag`)；`test_quotes_batch_modes_limit_sanitization_and_429` | 服务端 429 & 降级测试 **已实测通过**；Swift 测试 **已编写待 CI 实测** |
| **T12** | 行情 `0`/`NaN`/缺失时间戳/缺失昨收/延迟标签过滤，不误算不造假 | [`QuoteSanitizer.swift`](../Packages/MarketCore/Sources/MarketCore/Quotes/QuoteSanitizer.swift)；`testT12_SanitizerRejectsInvalidPricesAndComputesMissingPreviousCloseSafely`；`PriceChangeView` | 服务端脏数据拦截 **已实测通过**；Swift 测试 **已编写待 CI 实测** |
| **T13** | 同代码不同交易所（`XSHG:INDEX:000001` vs `XSHE:STOCK:000001`）严格隔离不串行情 | `InstrumentID` 三段式；`testT13_SameSymbolDifferentExchangesStrictlyIsolated`；`test_instruments_disambiguates_same_symbol_different_exchanges` | 服务端隔离测试 **已实测通过**；Swift 测试 **已编写待 CI 实测** |
| **T14** | Apple Watch 40–49mm 四种 Widget 形态、深浅色、表盘着色、AOD 与 VoiceOver 兼容 | `Widgets/Watch/Views/*.swift`（含 `.containerBackground`、`isLuminanceReduced`、`widgetAccentable`）；iOS `ComplicationPreviewView` 模拟预览 | 静态检查 **已实测通过**；实际表盘渲染效果 **待真机手表实测** |
| **T15** | 两个同类型 Widget 分别选择不同市场/标的独立显示（含无 App Group 降级） | [`WidgetConfigurationIntents.swift`](../Widgets/Watch/Intents/WidgetConfigurationIntents.swift) 独立 `AppIntentConfiguration` 实体参数 | **待真机手表表盘实测** |
| **T16** | 手机关机或远离手表时：手表有网独立取行情、无网用缓存与内置日历倒计时 | `Apps/Watch/Info.plist` (`WKRunsIndependentlyOfCompanionApp=true`)；[`WatchAppState.swift`](../Apps/Watch/State/WatchAppState.swift) | **待真机脱离手机实测** |
| **T17** | 日历覆盖期过期告警、日历 SHA-256 篡改或损坏时丢弃并回滚有效日历 | [`CalendarValidator.swift`](../Packages/MarketCore/Sources/MarketCore/Calendar/CalendarValidator.swift) + [`CalendarRepository.swift`](../Packages/MarketCore/Sources/MarketCore/Calendar/CalendarRepository.swift)；`testT17_ExpiredCalendarAndCorruptedCacheRollback`；`ValidatorFailureDetectionTests`（6 项） | Python 篡改与校验异常 6 项 **已实测通过**；Swift 回滚 **已编写待 CI 实测** |
| **T18** | 免费签名安装（Xcode Personal Team / WatchBridge）→ 续签 → 第 8 天实测保活 | [`package_unsigned_ipa.sh`](../Scripts/package_unsigned_ipa.sh)、[`configure_signing.sh`](../Scripts/configure_signing.sh)、[`mac_auto_resign.sh`](../Scripts/mac_auto_resign.sh)、[安装指南](INSTALLATION_AND_SIGNING.md) | 工程与脚本静态校验 **已实测通过**；CI IPA 构建与真机第 8 天验收 **待 CI / 真机实测** |
| **T19** | 配置冲突（HTTP 409 / 双端修改）、旧 schema 升级迁移与重装兼容 | `ConfigMerger.merge` + `migrateIfNeeded`；[`ConfigAndRuntimeTests.swift`](../Packages/MarketCore/Tests/MarketCoreTests/ConfigAndRuntimeTests.swift) (`testT19_OldSchemaDecodingAndConfigMergerConflictSafety`)；`test_config_etag_if_match_and_conflict_409` | 服务端 409 与 WAL 持久化 **已实测通过**；Swift 测试 **已编写待 CI 实测** |
| **T20** | 关闭通知（默认不申请权限、无振动）、低电量降频、退出前台立即取消轮询 | `MarketReminderScheduler`、`AdaptivePollingController`、`scenePhase` 监听；`testT20_AdaptivePollingBackoffLowPowerAndBackgroundCancel`、`testT20_ReminderSchedulerNeverRequestsWhenDisabledAndCapsAt48` | **已编写待 CI 实测**；真机通知/电量表现 **待真机实测** |

---

## 当前本地已实测汇总

1. **Python 日历生成与严格校验**：
   - `python Scripts/generate_calendars.py`（10 份同步 JSON 幂等生成）
   - `python Scripts/validate_calendars.py` & `.venv` `tzdata` 校验通过
2. **Python 测试套件（`pytest Tests/Python Server/tests -v`）**：
   - `Tests/Python/test_calendars.py`：**15 passed**
   - `Server/tests/test_server.py`：**11 passed**
   - 合计：**26 passed**
3. **图标生成与静态交叉验证**：
   - `python Scripts/generate_app_icons.py`（`1024x1024` 不含 Alpha 通道 RGB PNG，幂等）
   - `.venv\Scripts\python.exe Scripts/verify_swift_static.py`（52 个 Swift 文件词法/括号/边界、`MarketCore` 73 个公开类型与 `MarketUI` 7 个公开类型跨模块交叉核对、0 处 `.timer`/禁止导入/明文凭证泄露、`project.yml`/Plist/Entitlements/AppIcon 全部对齐通过）

> 所有标注“待 CI / 真机实测”的条目，将在推送至 GitHub Actions `macos-15` Runner（Xcode 16 + XcodeGen）及真机 Apple Watch / iPhone 上完成后续签发验证后更新验收结果。
