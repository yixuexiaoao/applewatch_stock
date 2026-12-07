# 变更日志 (CHANGELOG)

所有重要变更均记录在本文件中。格式遵循中文变更日志规范，并严格区分“已实测”与“待 CI / 真机实测”状态，不虚构未运行环境的测试结果。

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
