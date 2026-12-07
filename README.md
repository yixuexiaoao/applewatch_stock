# MarketWrist · 腕上全球股市时钟

> 面向 **Apple Watch + iPhone** 的轻量级全球股市交易时钟与行情伴侣应用：抬腕即看全球五大市场当前交易时段、下一开闭市倒计时、主要指数与自选股涨跌（不提供下单、投资建议或账户持仓管理）。

当前版本：`1.0.0`

---

## 核心特性矩阵

| 模块 / 编号 | 能力说明 | 关键设计要点 |
|---|---|---|
| **全球交易时钟 (F01–F03)** | A股（`XSHG`）、港股（`XHKG`）、美股（`XNAS`）、日股（`XTKS`）、韩股（`XKRX`） | 内置经 SHA-256 校验的 2026–2027 官方/推算交易日历 JSON；严格使用 `Calendar(identifier: .gregorian)` + IANA 时区动态计算 DST 夏/冬令时、跨午夜交易日归属、午休、提前收盘、韩国高考日延时开盘与港股 CAS 随机收盘窗口 |
| **表盘复杂功能 (F04, F11)** | `MarketCountdown`、`IndexChange`、`WatchlistSummary` 三款 WidgetKit 组件 | 支持 `accessoryCircular`、`accessoryRectangular`（含 Smart Stack）、`accessoryInline`、`accessoryCorner`；使用 `SafeCountdownText` 有限区间 `Text(timerInterval:pauseTime:)` 防止过期倒计时反向计数并在 AOD 节能；内置点击深链接 `marketwrist://` |
| **手表原生 App (F05–F07, F12–F13)** | 市场接力首页、市场详情、自选股/指数、标的日内详情、独立设置 | 支持脱离手机离线使用日历倒计时，联网可独立直连自建服务或配置行情源；无 App Group 也可运行与独立配置 Widget |
| **iPhone 配置端 (F08, F13, F17)** | 市场总览、自选搜索排序与分组、表盘实时预览实验室、系统设置与诊断 | 优先通过 `WatchConnectivity`（`updateApplicationContext`）与版本合并 `ConfigMerger` 同步配置；模式 B 支持经 1Panel HTTPS 同步配置（适配 LiveContainer 等非原生态场景） |
| **行情质量与安全 (F09, F14)** | 纯时钟（默认）/ 演示预览 / 1Panel HTTPS 桥接 / Twelve Data / Finnhub | `QuoteSanitizer` 拦截 `NaN`、`<=0`、缺时间戳、错币种与旧时间戳覆盖；同代码不同交易所用 `MIC:TYPE:SYMBOL` 强制隔离；凭据仅存 Keychain，日志自动脱敏 |
| **签名与部署兼容 (F10)** | Xcode Personal Team（免费 7 天签名）+ WatchBridge Companion IPA + 1Panel Docker | 工程无付费能力强依赖；CI 自动打包 `MarketWrist-unsigned-companion.ipa` 并严格验证 `Watch/` 与 `PlugIns/*.appex` 结构与 Bundle ID 层级 |

---

## 系统架构

```mermaid
flowchart TD
    CAL["Resources/Calendars/*.json<br/>(2026–2027 已校验日历)"] --> CORE["Packages/MarketCore<br/>(纯 Foundation: 日历/引擎/行情/缓存/安全)"]
    CAL --> SRV["Server/ (可选 1Panel FastAPI + SQLite)"]
    CORE --> UI["Packages/MarketUI<br/>(跨平台 SwiftUI 组件 & SafeCountdownText)"]
    CORE --> IOS["Apps/iOS (MarketWrist)"]
    UI --> IOS
    CORE --> WATCH["Apps/Watch (MarketWristWatch)"]
    UI --> WATCH
    CORE --> WIDGET["Widgets/Watch (MarketWristWatchWidgets)"]
    UI --> WIDGET
    IOS <-->|"WatchConnectivity / Mode B HTTPS"| WATCH
    SRV <-->|"HTTPS + Read/Write Bearer Token"| IOS
    SRV <-->|"HTTPS + Read Token"| WATCH
    SRV <-->|"Compact Widget Snapshot"| WIDGET
```

### 工程目录结构

```text
watch-stock/
├── project.yml                         # XcodeGen 工程描述（现代 watchOS 单 Target + Widget 扩展）
├── Config/
│   ├── Base.xcconfig                   # 共享前缀与版本号基线（不含个人 Team ID）
│   └── LocalSigning.xcconfig.template  # 本地 Personal Team 签名覆盖模板
├── Packages/
│   ├── MarketCore/                     # 核心模型、日历校验、SessionEngine、QuoteSanitizer、Runtime
│   └── MarketUI/                       # 主题、格式化器、SessionTimelineBar、IntradaySparklineView 等
├── Apps/
│   ├── iOS/                            # iPhone Companion App（市场总览/自选/预览/设置）
│   └── Watch/                          # watchOS 独立单 Target 应用
├── Widgets/Watch/                      # WidgetKit 表盘复杂功能扩展（3 种 Widget）
├── Resources/Calendars/                # 2026–2027 五大交易所 JSON 日历（与 MarketCore 内置副本字节同步）
├── Server/                             # 可选 1Panel FastAPI + SQLite WAL 桥接服务与 Docker Compose
├── Scripts/                            # 日历生成校验、图标生成、IPA 打包、静态检查与签名助手
├── Tests/Python/                       # Python 日历生成与异常校验单元测试
├── Docs/                               # 架构优化、签名安装、1Panel 部署、API 契约与验收矩阵
└── .github/workflows/ci.yml            # GitHub Actions 自动化验证与无签 IPA 打包流水线
```

---

## 快速开始

### 1. 本地校验与测试（任意平台 Python 3.12+）

```bash
python -m venv .venv
# Windows: .venv\Scripts\activate  |  macOS/Linux: source .venv/bin/activate
pip install -r Server/requirements.txt pytest pyyaml

# 1) 重新生成并校验 5 份 2026-2027 交易所日历及双目录字节同步
python Scripts/generate_calendars.py
python Scripts/validate_calendars.py --require-tzdata

# 2) 重新生成 1024x1024 不含 Alpha 通道的 iOS / watchOS 图标资源
python Scripts/generate_app_icons.py

# 3) 运行全仓库 Swift 词法/括号/边界/密文/project.yml 静态交叉检查
python Scripts/verify_swift_static.py

# 4) 运行 Python 日历测试与 FastAPI 服务端测试
pytest Tests/Python Server/tests -v
```

### 2. 推送到 GitHub 触发 CI 并下载 Companion IPA（无需本地 Mac 即可构建无签 IPA）

本仓库已内置 [`.github/workflows/ci.yml`](.github/workflows/ci.yml)，在 `ubuntu-latest` 与 `macos-15`（Xcode 16 + XcodeGen）上自动完成三个阶段的校验与打包：

1. 将代码推送到你自己的 GitHub 仓库 `main` 分支（或手动在 GitHub Actions 页面点击 **Run workflow**）：
   ```bash
   git add -A
   git commit -m "chore: MarketWrist v1.0.0"
   git push origin main
   ```
2. 打开 GitHub 仓库的 **Actions** → 选择最新一次 **MarketWrist CI** 运行记录，等待以下 3 个 Job 全部变绿：
   - `python-and-calendars`：日历幂等性、严格 tzdata 校验、静态检查、26 项 pytest 用例；
   - `swift-core-and-ui-tests`：`MarketCore` 与 `MarketUI` SwiftPM 编译及单元测试；
   - `ios-watchos-build-and-ipa`：安装 XcodeGen → `xcodegen generate` → 编译 iOS 模拟器与 watchOS 模拟器 → 无签 Archive 真机包 → `Scripts/package_unsigned_ipa.sh` 校验并打包。
3. 在构建详情页底部的 **Artifacts** 区域下载 **`MarketWrist-unsigned-companion-ipa`**（内含 `MarketWrist-unsigned-companion.ipa` 与包结构报告 `ipa-manifest.txt`）。
4. 若推送 `v*` 格式标签（例如 `git tag v1.0.0 && git push origin v1.0.0`），工作流会自动通过 `softprops/action-gh-release@v2` 创建 GitHub Release 并附带上述 `.ipa` 与 `ipa-manifest.txt`。

> 下载无签 IPA 后，如何使用免费 Apple ID 通过 WatchBridge（Windows / macOS / Linux）或 macOS Xcode Personal Team 安装与续签，请查阅详细指南：[Docs/INSTALLATION_AND_SIGNING.md](Docs/INSTALLATION_AND_SIGNING.md)。

### 3. 在 Mac（Xcode 16）本地编译真机运行

```bash
brew install xcodegen
bash Scripts/configure_signing.sh --prefix com.yourname.marketwrist --team-id YOUR_TEAM_ID --generate
open MarketWrist.xcodeproj
```

在 Xcode 中选择 Scheme **`MarketWrist`** 与配对 iPhone 设备即可直接编译并安装至手机及 Apple Watch。

---

## 文档导航

| 文档 | 内容说明 |
|---|---|
| [CHANGELOG.md](CHANGELOG.md) | `1.0.0` 版本变更记录、当前实测与待验证项说明 |
| [Docs/ARCHITECTURE_OPTIMIZATIONS.md](Docs/ARCHITECTURE_OPTIMIZATIONS.md) | 相对基线设计文档实施的 10 项工程级架构优化与源码定位 |
| [Docs/INSTALLATION_AND_SIGNING.md](Docs/INSTALLATION_AND_SIGNING.md) | Mac Xcode Personal Team、WatchBridge 重签、第 8 天续签验收、LiveContainer 模式 B、`launchd` 自动续签 |
| [Docs/SERVER_DEPLOYMENT_1PANEL.md](Docs/SERVER_DEPLOYMENT_1PANEL.md) | 1Panel Docker Compose 部署、OpenResty/Nginx HTTPS 反向代理、双 Token 权限与降级方案 |
| [Docs/API_V1.md](Docs/API_V1.md) | API v1 全路由契约、`ETag`/`If-Match`/HTTP 409/429 规范与数据结构 |
| [Docs/TEST_ACCEPTANCE_MATRIX.md](Docs/TEST_ACCEPTANCE_MATRIX.md) | `T01`–`T20` 验收矩阵与实际执行状态 |

---

## 合规与安全声明

- 本项目仅面向个人看盘与市场时间提醒，**不提供**交易下单、投资建议或持仓资产分析；
- 默认以**纯时钟模式（`CLOCK_ONLY`）**运行，未配置合法数据源或服务端 Token 时不请求外部行情，不把延迟或闭市前快照伪装为实时价；
- 源码仓库、配置文件及诊断日志均遵循凭证隔离原则，不包含任何明文 API Key、Apple ID、Team ID 或设备 UDID。
