# MarketWrist 架构优化与落地说明

本文档记录 `v1.0.0` 架构设计与实现中落地的 **10 项系统性工程优化**，以及每项优化在源码中的精确位置。

---

## 优化总览表

| 编号 | 优化主题 | 解决的核心痛点 | 关键落地文件 |
|---|---|---|---|
| O01 | 有限区间安全倒计时组件 | `Text(date, style: .timer)` 过期反向计时与 AOD 耗电 | [`SafeCountdownText.swift`](../Packages/MarketUI/Sources/MarketUI/Components/SafeCountdownText.swift)、[`MarketWidgetProviders.swift`](../Widgets/Watch/Providers/MarketWidgetProviders.swift) |
| O02 | 无 App Group 零报错降级与静态 Widget 选项 | 免费 Personal Team / WatchBridge 重签剥离 App Group 导致无法读取共享配置 | [`SharedContainerResolver.swift`](../Packages/MarketCore/Sources/MarketCore/Runtime/SharedContainerResolver.swift)、[`WidgetConfigurationIntents.swift`](../Widgets/Watch/Intents/WidgetConfigurationIntents.swift) |
| O03 | 港股 CAS 随机收盘双边界建模 | 港股 16:08–16:10 随机收市不能虚假展示精确秒数 | [`MarketModels.swift`](../Packages/MarketCore/Sources/MarketCore/Models/MarketModels.swift)、[`MarketFormatters.swift`](../Packages/MarketUI/Sources/MarketUI/Formatting/MarketFormatters.swift)、[`generate_calendars.py`](../Scripts/generate_calendars.py) |
| O04 | 跨午夜美股交易日归属与过期保护 | 北京周六凌晨误判休市；超过覆盖期后盲目猜测节假日 | [`SessionEngine.swift`](../Packages/MarketCore/Sources/MarketCore/Engine/SessionEngine.swift)、[`calendars.py`](../Server/app/calendars.py) |
| O05 | 跨语言规范化日历验真与自动回滚 | Python 与 Swift JSON 转义差异误报损坏；远端损坏日历污染本地缓存 | [`CalendarValidator.swift`](../Packages/MarketCore/Sources/MarketCore/Calendar/CalendarValidator.swift)、[`CalendarRepository.swift`](../Packages/MarketCore/Sources/MarketCore/Calendar/CalendarRepository.swift) |
| O06 | 确定性双端配置合并与服务端乐观锁 | iPhone、Watch 与 Mode B 服务端并发修改配置互相覆盖 | [`ConfigModels.swift`](../Packages/MarketCore/Sources/MarketCore/Models/ConfigModels.swift)、[`storage.py`](../Server/app/storage.py)、[`ServerBridgeClient.swift`](../Apps/iOS/Services/ServerBridgeClient.swift) |
| O07 | 行情数据防污染、异所隔离与默认纯时钟 | NaN/0/旧响应覆盖、上证 `000001` 与深证 `000001` 串码、无 Key 造假实时价 | [`QuoteSanitizer.swift`](../Packages/MarketCore/Sources/MarketCore/Quotes/QuoteSanitizer.swift)、[`InstrumentModels.swift`](../Packages/MarketCore/Sources/MarketCore/Models/InstrumentModels.swift)、[`QuoteProvider.swift`](../Packages/MarketCore/Sources/MarketCore/Quotes/QuoteProvider.swift) |
| O08 | 读写双 Token 隔离、Keychain 存储与正则脱敏 | 客户端持有管理权限或 API Key 泄露进 `UserDefaults`/诊断日志 | [`auth.py`](../Server/app/auth.py)、[`KeychainStore.swift`](../Packages/MarketCore/Sources/MarketCore/Runtime/KeychainStore.swift)、[`DiagnosticLogger.swift`](../Packages/MarketCore/Sources/MarketCore/Runtime/DiagnosticLogger.swift) |
| O09 | Widget 专属超轻量快照路由与自愈退避轮询 | Watch/Widget 内存与刷新预算受限、429 触发请求风暴 | [`main.py`](../Server/app/main.py)、[`AdaptivePollingController.swift`](../Packages/MarketCore/Sources/MarketCore/Runtime/AdaptivePollingController.swift)、[`rate_limit.py`](../Server/app/rate_limit.py) |
| O10 | 现代单 Target watchOS 工程与 Companion IPA 门禁 | 老式双 Target watchOS 模板导致 Archive 多产物失败或 WatchBridge 拒绝重签 | [`project.yml`](../project.yml)、[`Base.xcconfig`](../Config/Base.xcconfig)、[`package_unsigned_ipa.sh`](../Scripts/package_unsigned_ipa.sh)、[`verify_swift_static.py`](../Scripts/verify_swift_static.py) |

---

## 逐项深度说明

### O01 · 有限区间安全倒计时 (`SafeCountdownText`) 与系统 Timeline 预置

- **问题**：SwiftUI 的 `Text(targetDate, style: .timer)` 在跨越目标时刻且系统推迟刷新 Widget Timeline 时，会自动转为正向累加（造成“已开盘反向计时”误导），且在 Always-On Display (AOD) 模式下持续每秒重绘会消耗手表电量。
- **方案**：
  1. 在 [`SafeCountdownText.swift`](../Packages/MarketUI/Sources/MarketUI/Components/SafeCountdownText.swift) 中严禁使用 `.timer` 样式，仅当 `targetDate > startDate && !isLuminanceReduced && showSeconds` 时才调用 `Text(timerInterval: startDate...targetDate, pauseTime: targetDate, countsDown: true, showsHours: true)`，到期自动停在 `0:00`；AOD 降亮度时切换为静态分钟/时刻后备文案。
  2. 在 [`MarketWidgetProviders.swift`](../Widgets/Watch/Providers/MarketWidgetProviders.swift) 中通过 `SessionEngine.timelineBoundaryDates` 预先生成开盘/午休/收盘边界节点的 `TimelineEntry`，并在全局静态检查 [`verify_swift_static.py`](../Scripts/verify_swift_static.py) 中硬性封禁任何 `.timer` 样式调用。

### O02 · 无 App Group 零报错降级与静态实体配置

- **问题**：免费 Apple ID（Personal Team）或 WatchBridge 重签经常无法分配 `com.apple.security.application-groups` Entitlement，若代码硬编码依赖共享容器将直接导致崩溃或配置丢失。
- **方案**：
  1. [`SharedContainerResolver.swift`](../Packages/MarketCore/Sources/MarketCore/Runtime/SharedContainerResolver.swift) 运行时安全探测 `containerURL(forSecurityApplicationGroupIdentifier:)`，权限不可用时静默回退至本地 `Application Support/MarketWrist/`。
  2. `Apps/iOS`、`Apps/Watch` 与 `Widgets/Watch` 的 `.entitlements` 默认保持空 `<dict/>` 兼容基线。
  3. [`WidgetConfigurationIntents.swift`](../Widgets/Watch/Intents/WidgetConfigurationIntents.swift) 的 `MarketEntityQuery` 与 `InstrumentEntityQuery` 直接基于 `MarketCore` 内置 `MarketID` 与 `DefaultCatalog` 提供选项，不依赖跨进程共享文件即可支持多表盘实例独立选择市场或个股。

### O03 · 港股收盘竞价 (CAS) 随机收盘双边界建模

- **问题**：港交所常规市 16:00–16:10（及半日市 12:00–12:10）收盘竞价实际在 `16:08` 至 `16:10`（或 `12:08` 至 `12:10`）之间随机收市，若界面倒计时显示确定秒数会误导用户。
- **方案**：
  - 日历 Schema 在 `SessionTemplate` 中增加可选字段 `randomCloseEarliestLocal` 与 `randomCloseLatestLocal`；
  - `SessionEngine` 解码生成 `RandomCloseWindow(earliestEnd:latestEnd:)`；
  - `MarketFormatters.randomWindowString(_:mode:exchangeTimeZone:)` 输出区间文本（例如 `16:08–16:10`），不虚构确切随机收市秒数。

### O04 · 跨午夜交易日归属与覆盖期边界防护

- **问题**：北京周六凌晨 02:00 对应纽约周五 13:00（冬令时），若按手机本地周六判断会误报“周末休市”；此外日历超过 2027-12-31 覆盖期后，不能假设无节假日而盲目显示“交易中”。
- **方案**：
  - [`SessionEngine.swift`](../Packages/MarketCore/Sources/MarketCore/Engine/SessionEngine.swift) 与服务端 [`calendars.py`](../Server/app/calendars.py) 均以交易所 IANA 时区构造 `Calendar(identifier: .gregorian)`，扫描 `[localDate - 1, localDate, localDate + 1]` 三天展开的 UTC 区间并保留原交易所 `tradeDate`；
  - 当 `evaluatedAt` 超过 `coverageEnd` 当地日结束时刻时，强制标记 `calendarStale = true`、`status = .unknown`；距 `coverageEnd <= 14 天` 时标记 `calendarExpiringSoon = true` 提前提醒更新日历。

### O05 · 跨语言日历验真与损坏缓存自动回滚

- **问题**：Python `json.dumps(ensure_ascii=False)` 与 Swift `JSONSerialization` 在 `/` 转义等方面存在细微编码差异，直接用字符串重序列化做哈希比对容易在 Swift 端误判内置日历损坏。
- **方案**：
  - [`CalendarValidator.swift`](../Packages/MarketCore/Sources/MarketCore/Calendar/CalendarValidator.swift) 实现独立递归 `CanonicalJSONValue` 解析与确定性序列化（不转义 `/` 且按字典序排序），并在 `CalendarRepository` 加载本地缓存更新文件时先执行全量 Schema、区间单调无重叠、时区与 SHA-256 校验；一旦发现损坏，自动删除损坏缓存并无缝回滚到 `Bundle.module` 内置已验证日历。

### O06 · 双端配置冲突合并与服务端乐观锁

- **问题**：用户在 iPhone 与 Watch 离线各自调整自选或颜色设置后，直接全量覆盖会导致一端设置丢失。
- **方案**：
  - `UserConfig` 维护单调递增 `revision`、`originDevice`、`updatedAt` 与向后兼容 `init(from:)` 及 `ConfigMerger.migrateIfNeeded(_:)`；
  - `ConfigMerger.merge(local:remote:)` 按 `revision` 优先、同 `revision` 时比较 `updatedAt` 并对 `watchlist`/`indexList` 等做安全收敛；
  - 服务端 [`storage.py`](../Server/app/storage.py) 使用 SQLite WAL 事务 + `If-Match` / `ETag` 乐观锁，版本冲突返回 HTTP `409` 并携带最新 `currentRevision` 与 `currentETag`，供 [`ServerBridgeClient.swift`](../Apps/iOS/Services/ServerBridgeClient.swift) 自动拉取合并后重试。

### O07 · 行情净化防污染、交易所 MIC 去歧义与默认纯时钟

- **问题**：不同交易所存在同代码标的（如上证指数 `000001` 与深证平安银行 `000001`），且外部行情接口在弱网下可能返回 `0`/`NaN`、错币种或延迟回包的旧数据。
- **方案**：
  - 强制使用三段式唯一标识符 `InstrumentID = venueMIC:type:symbol`（如 `XSHG:INDEX:000001` vs `XSHE:STOCK:000001`）；
  - [`QuoteSanitizer.swift`](../Packages/MarketCore/Sources/MarketCore/Quotes/QuoteSanitizer.swift) 与 [`quotes.py`](../Server/app/quotes.py) 过滤非有限/非正价格、缺失时间戳、未来漂移超 5 分钟、错误币种以及 `sourceTimestamp < existingCached.sourceTimestamp` 的旧回包；
  - 默认 `providerMode = .clockOnly`（纯时钟不发起行情请求，不捏造任何价格），演示模式明确标注 `QuoteQuality.demoPreview`。

### O08 · 最小权限双 Token、Keychain 隔离与正则脱敏

- **问题**：Watch 与 Widget 只需读取行情、日历与配置，若与管理写接口共用同一凭据或在日志打印请求 URL，将造成敏感密钥暴露。
- **方案**：
  - 服务端 [`auth.py`](../Server/app/auth.py) 使用 `secrets.compare_digest` 校验 `MW_READ_TOKEN` 与 `MW_WRITE_TOKEN`，Read Token 调用 `PUT /v1/config` 稳定返回 `403`；
  - iOS 端凭据仅存 `KeychainStore`，`@Published` 状态仅暴露布尔状态（`hasTwelveDataKey` 等），绝不进 `UserDefaults`；
  - Swift [`DiagnosticLogger.swift`](../Packages/MarketCore/Sources/MarketCore/Runtime/DiagnosticLogger.swift) 与 Python [`config.py`](../Server/app/config.py) 均内置 `Bearer` / `apikey=` / Email / UUID / UDID / 32+ Hex 自动脱敏过滤器。

### O09 · 紧凑型 Widget 快照路由与自适应退避轮询

- **问题**：Watch WidgetKit 内存与日刷新次数（约 40–70 次/日）极其有限，若每个组件并发请求全量标的与长日内曲线易触发系统超时或上游 API 限流。
- **方案**：
  - 服务端新增 `GET /v1/snapshot/widget` 紧凑路由，限定最多 10 个核心标的并配合 `ETag` 与 `GZipMiddleware`（实测响应远低于 64KB 目标）；
  - [`AdaptivePollingController.swift`](../Packages/MarketCore/Sources/MarketCore/Runtime/AdaptivePollingController.swift) 按市场开闭市状态与低电量/低数据模式动态调节轮询间隔（15–60s），遇 HTTP 429 优先尊重 `Retry-After` 并执行 `30s → 60s → 120s → 300s` 指数退避，App 退出前台立刻取消挂起 Task。

### O10 · 现代单 Target watchOS 架构与全链路静态/IPA 门禁

- **问题**：XcodeGen 若错误配置旧式 `watchkit2-extension` 双 Target 或遗漏 `SKIP_INSTALL: YES`，会导致 `xcodebuild archive` 产出多产品无法导出 Companion IPA，或 Bundle ID 不匹配被 WatchBridge 拒绝。
- **方案**：
  - [`project.yml`](../project.yml) 采用 watchOS 10+ 单 Target 架构（`MarketWristWatch` 为 `type: application`, `platform: watchOS`, `SKIP_INSTALL: YES`），嵌套嵌入 `MarketWristWatchWidgets`（`type: app-extension`, `SKIP_INSTALL: YES`），整体嵌入 `MarketWrist` iOS Host；
  - 三个 Target 与 `Apps/Watch/Info.plist` 的 `WKCompanionAppBundleIdentifier` 均由 `$(MW_BUNDLE_ID_PREFIX)` 统一派生，修改一处前缀即可同步全部 Target；
  - [`package_unsigned_ipa.sh`](../Scripts/package_unsigned_ipa.sh) 与 [`verify_swift_static.py`](../Scripts/verify_swift_static.py) 在 CI 中自动卡点检查二进制切片、Bundle ID 层级及源码规范。
