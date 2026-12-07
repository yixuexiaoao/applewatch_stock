# 安装、自签与 7 天续签指南

本文档覆盖 **macOS (Apple Silicon / Intel) + Xcode Personal Team**、**WatchBridge 跨平台 IPA 重签（Windows / macOS / Linux）**、**LiveContainer 独立管理端配置** 以及 **macOS `launchd` 自动续签** 的完整实操步骤与约束说明。

> **实事求是说明**：下列操作流程依据 Apple Xcode 16 规范、WatchBridge 公开文档（核查至 v0.1.8）及本仓库脚本编写；由于当前开发机为 Windows 环境，**真机签名、Watch 安装、第 8 天续签与小组件保留仍需在目标硬件上执行 `T18` 实测确认**。

---

## 1. Bundle ID 与能力降级基线

MarketWrist 工程通过 [`Config/Base.xcconfig`](../Config/Base.xcconfig) 统一派生三个 Target 的 Bundle ID：

| Target | 平台 | 类型 | 展开后 Bundle ID | 所需核心权限 |
|---|---|---|---|---|
| `MarketWrist` | iOS 17+ | App | `$(MW_BUNDLE_ID_PREFIX).app` | 无付费能力依赖（默认空白 entitlements） |
| `MarketWristWatch` | watchOS 10+ | Single-Target App | `$(MW_BUNDLE_ID_PREFIX).app.watchkitapp` | `WKApplication = true`、`WKCompanionAppBundleIdentifier = $(MW_BUNDLE_ID_PREFIX).app`、`WKRunsIndependentlyOfCompanionApp = true` |
| `MarketWristWatchWidgets` | watchOS 10+ | WidgetKit Extension | `$(MW_BUNDLE_ID_PREFIX).app.watchkitapp.widgets` | `com.apple.widgetkit-extension` |

### 无 App Group / 无 iCloud 降级设计

免费个人 Apple ID（Personal Team）与部分第三方重签工具**不保证**支持 App Group 或 iCloud 容器。因此本仓库所有 `.entitlements` 默认保持兼容基线：
1. `SharedContainerResolver` 自动回退至各进程沙箱内的 `Application Support/MarketWrist/`；
2. iPhone 与 Apple Watch 之间通过原生 `WatchConnectivity`（`updateApplicationContext` / `transferUserInfo`）同步带版本号的 `UserConfig`；
3. Watch 表盘复杂功能内置完整 `DefaultCatalog` 与 `Resources/Calendars/`，即使没有 App Group 也能独立选择市场或个股并离线计算倒计时（仅当安装付费开发者证书并手工开启同一 App Group ID 时，才可选启用同设备共享容器缓存）。

---

## 2. 路线 A：macOS + Xcode 16 Personal Team 安装（开发基准）

适用于手头有 Mac 且配备 Xcode 16（含 iOS 17+/watchOS 10+ SDK）的环境。

### 步骤 1：准备工程与本地签名覆盖

1. 安装 XcodeGen（若尚未安装）：
   ```bash
   brew install xcodegen
   ```
2. 在 Xcode **Settings → Accounts** 登录个人 Apple ID（可在 Personal Team 下创建免费开发签名证书），查看你的 10 位 **Team ID**（也可在钥匙串或 Xcode Signing 面板选中 Personal Team 后复制）。
3. 运行签名配置脚本，生成被 `.gitignore` 忽略的 `Config/LocalSigning.xcconfig`（**切勿**使用与他人冲突的 `com.marketwrist` 前缀）：
   ```bash
   bash Scripts/configure_signing.sh \
     --prefix com.yourname.marketwrist \
     --team-id YOUR_TEAM_ID \
     --generate
   ```
4. 验证生成的 `MarketWrist.xcodeproj`：
   ```bash
   open MarketWrist.xcodeproj
   ```

### 步骤 2：设备配对与真机运行

1. iPhone 与 Apple Watch 保持蓝牙/Wi-Fi 正常配对，将 iPhone 接入 Mac（首次需在 iPhone 点击“信任此电脑”）。
2. 在 iPhone **设置 → 隐私与安全性 → 开发者模式** 开启开发者模式并重启；在 Apple Watch **设置 → 隐私与安全性 → 开发者模式** 同样开启。
3. 在 Xcode 顶部选择 Scheme **`MarketWrist`** 与目标真机 iPhone，点击 **Run (⌘R)**。
4. 首次安装后，在 iPhone **设置 → 通用 → VPN 与设备管理** 中信任你的 Apple ID 开发者证书。
5. 若 Watch App 未自动推送到手表，可在 iPhone “Watch” App 的“可用 App”中点击安装，或在 Xcode 切换 Scheme **`MarketWristWatch`** 直接向手表部署调试。
6. 在 Apple Watch 长按表盘进入编辑，滑到 **M → MarketWrist** 添加 **股市时钟与自选**（推荐首位静态组件）、**市场交易时钟**、**指数与个股涨跌** 或 **全球市场与自选摘要** 复杂功能（如未立即显示，请参考第 6 节排查）。

> **7 天限制提醒**：免费 Personal Team 的描述文件有效期通常为 7 天，到期前需重新使用 Xcode 编译安装或配合第 5 节 `launchd` 脚本续签。

---

## 3. 路线 B：WatchBridge 跨平台 IPA 重签与日常续签（Windows / macOS / Linux）

适用于仅使用 GitHub Actions 云端 macOS Runner 编译出无签 Companion IPA，然后在 Windows 11 / Linux / Mac 本地使用 **WatchBridge** 安装到手机与手表的场景。

### 步骤 1：获取可重签的 Companion IPA

从 GitHub Actions 的 **MarketWrist-unsigned-companion-ipa** Artifact 或 GitHub Release 下载 `MarketWrist-unsigned-companion.ipa`（以及校验摘要 `ipa-manifest.txt`）。

> 本仓库的 [`Scripts/package_unsigned_ipa.sh`](../Scripts/package_unsigned_ipa.sh) 已确保该 IPA 满足 WatchBridge 全部前置格式要求：
> - 内部包含真实 `arm64` 设备切片（非模拟器）；
> - 目录严格包含 `Payload/MarketWrist.app/`、`Payload/MarketWrist.app/Watch/MarketWristWatch.app/` 与 `PlugIns/MarketWristWatchWidgets.appex/`；
> - `WKCompanionAppBundleIdentifier` 与 iOS 主程序 `CFBundleIdentifier` 严格对齐。

### 步骤 2：Windows 11 / 桌面端首次准备

1. **安装驱动（Windows 11）**：从 Microsoft Store 安装 **Apple Devices（Apple 设备）** 或完整 Apple Mobile Device Support 驱动，确保 USB 连接 iPhone 后可在系统中被识别。
2. **首次配对与开发者模式**：通过 USB 数据线连接 iPhone 并点击信任，在 iPhone 与 Apple Watch 上分别开启“开发者模式”。
3. **选择可信 WatchBridge 版本**：仅从官方可信渠道获取 WatchBridge 并核对发布校验和；建议使用独立的开发用 Apple ID，勿将账号凭证上传至未知第三方服务器（WatchBridge 并非 Apple 官方背书工具）。
4. **重签与安装**：
   - 导入 `MarketWrist-unsigned-companion.ipa`；
   - 在 WatchBridge 中指定唯一的 Bundle ID 前缀或保留其自动生成的唯一前缀，确保同时重签 iOS Host、Watch App 与 Widget Extension；
   - 保持同一 Apple ID 与同一派生 Bundle ID，以便后续覆盖续签保留本地配置与自选列表；
   - 安装完成后，在 Watch App 检查手表端与表盘复杂功能是否均正常出现。

### 步骤 3：Wi-Fi 无线续签与“第 8 天验收”（对应 T18）

由于免费账号描述文件 7 天过期，交付前及日常使用请严格按以下清单验证第 8 天续签行为：

- [ ] **第 1 天**：记录已安装的 iPhone/Watch 应用及表盘复杂功能（至少添加 1 个市场时钟与 1 个自选/指数组件），并在 App 内保存至少 2 只自定义自选股与颜色偏好。
- [ ] **第 5–6 天（到期前）**：通过 WatchBridge Wi-Fi 续签（或 Xcode 重新安装），保持相同 Bundle ID 与签名身份。
- [ ] **第 8 天（原 7 天窗口过后）**：
  - [ ] iPhone App 可冷启动打开，之前保存的自选列表与设置完整保留；
  - [ ] Apple Watch 原生 App 可冷启动打开（无“App 不再可用”弹窗），离线日历倒计时正常；
  - [ ] 表盘上的复杂功能可继续正常显示与点击深链接跳转；若表盘组件因系统缓存冻结或消失，记录复现现象并在手表重启/重新添加后验证，若工具无法保活 Widget 则回退 Xcode 手动续签路线。

---

## 4. 可选：LiveContainer 模式 B 独立配置端说明

> **重要边界**：LiveContainer **不能**承载或安装 Apple Watch 原生应用与 Watch 表盘复杂功能，仅可用于运行 iOS 侧的轻量管理界面（且通常无原生 `WatchConnectivity` 通道）。

当你在无法直接把 iPhone 端常驻签名为独立 App、但已部署 1Panel 服务端（模式 B）时：
1. Watch 端仍通过 Xcode 或 WatchBridge 安装（因为 Watch 端原生支持独立运行 `WKRunsIndependentlyOfCompanionApp = true` 并可独立请求 HTTPS）；
2. 在 LiveContainer 中导入 iOS 端配置包时，进入 **设置 → 数据源与服务同步**，选择 **自建 1Panel HTTPS 服务**，填入同一 1Panel 域名、`Server Read Token` 与 `Server Write Token`；
3. 编辑自选股、分组与显示偏好后，点击 **与 1Panel 服务端同步配置**（通过 `GET/PUT /v1/config` + `If-Match` / `ETag` 写入服务端 SQLite）；
4. Apple Watch 端可定期或手动从同一 1Panel 服务端拉取同步配置，无需依赖原生 `WatchConnectivity`。

---

## 5. 可选：macOS `launchd` 自动续签助手

如果你拥有常开机（或经常接入充电/同一 Wi-Fi）的 Mac，可以使用本仓库提供的 `launchd` 定时脚本自动检查签名有效期并在剩余 **≤ 48 小时**时自动触发 Xcode 重编安装，避免每 7 天手工介入。

### 安全与防循环机制

- 脚本 [`Scripts/mac_auto_resign.sh`](../Scripts/mac_auto_resign.sh) 使用原子锁目录防止并发重入，并内置 **6 小时冷却时间**（`MW_RESIGN_COOLDOWN_SECONDS=21600`），即使安装失败或设备离线也不会陷入无限重签死循环；
- 仅解析本地 `embedded.mobileprovision` 的 `ExpirationDate`：剩余时间 `> 48 小时` 时直接安全退出，不触发任何编译；
- 所有输出写入 `~/Library/Logs/MarketWrist/resign.log` 前均自动脱敏邮箱（Apple ID）、Team ID、UUID 与设备 UDID。

### 启用步骤

1. 确保已执行过 `Scripts/configure_signing.sh` 生成 `Config/LocalSigning.xcconfig`，且已在 Xcode 登录并能成功执行一次真机编译。
2. 先做一次只读干跑检查：
   ```bash
   bash Scripts/mac_auto_resign.sh --check-only
   ```
3. 生成并加载 `LaunchAgent`（将 `REPO_ROOT` 与 `HOME` 替换为你的本机实际路径）：
   ```bash
   mkdir -p ~/Library/LaunchAgents ~/Library/Logs/MarketWrist
   sed -e "s|__REPO_ROOT__|$(pwd)|g" -e "s|__HOME__|${HOME}|g" \
     Scripts/com.marketwrist.resign.plist.template \
     > ~/Library/LaunchAgents/com.marketwrist.resign.plist

   launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.marketwrist.resign.plist
   ```
4. 如需停用并卸载：
   ```bash
   launchctl bootout gui/$(id -u) ~/Library/LaunchAgents/com.marketwrist.resign.plist
   rm -f ~/Library/LaunchAgents/com.marketwrist.resign.plist
   ```

---

## 6. Apple Watch 表盘复杂功能搜不到 MarketWrist 排查指南

如果在 iPhone “Watch（手表）” App 或 Apple Watch 表盘编辑列表中找不到 **MarketWrist** 或其表盘复杂功能，请按以下顺序排查：

1. **首次安装后必须先在 Apple Watch 上打开一次 MarketWrist App**
   - watchOS 系统通常会在 Watch 宿主应用至少冷启动过一次后，才向系统注册并索引其内嵌的 WidgetKit 扩展（`PlugIns/MarketWristWatchWidgets.appex`）。
   - 安装完成后，请先在 Apple Watch 蜂窝/列表界面找到 **MarketWrist** 图标并点击进入首页（待日历与时间轴显示正常后再切回表盘）。
2. **直接在 Apple Watch 表盘长按编辑，滑到字母 M → MarketWrist 选择**
   - iPhone 端“Watch（手表）” App 的表盘复杂功能列表在首次安装或重签后常有数分钟缓存同步延迟。
   - 建议直接在 Apple Watch 屏幕上长按当前表盘 → **编辑** → 向左滑至复杂功能槽位 → 点击槽位后按字母索引滑到 **M → MarketWrist** 挑选组件。
3. **优先选用 v1.1.0 新增的零依赖静态组件「股市时钟与自选」**
   - 自 v1.1.0 起，MarketWrist 在组件首位新增了基于 `StaticConfiguration` 的 **「股市时钟与自选」** 组件，完整支持 **矩形（大槽位）** 与 **圆形 / 行内 / 角落** 四种表盘槽位，无需复杂 Intent 查询即可直接渲染所选市场当地时间、阶段状态、倒计时与 0–2 只股票涨跌（通过 iPhone 或 Watch 端配置实时同步）。
   - 如需多表盘独立展示不同市场或个股，也可继续添加 **「市场交易时钟」**、**「指数与个股涨跌」** 或 **「全球市场与自选摘要」**。
4. **WatchBridge / 免费 Apple ID 重签完整性与 App ID 配额核查**
   - 使用 WatchBridge 或个人免费 Apple ID 重签安装时，请确认重签工具同时重签了以下三个目标，而未遗漏 `.appex` 扩展：
     - `Payload/MarketWrist.app`
     - `Payload/MarketWrist.app/Watch/MarketWristWatch.app`
     - `Payload/MarketWrist.app/Watch/MarketWristWatch.app/PlugIns/MarketWristWatchWidgets.appex`
   - 免费个人 Apple ID 存在 **7 天内最多注册 10 个 App ID** 的苹果限制；本工程一次完整安装会占用 **3 个** App ID（iOS 主程序 + Watch App + Widget 扩展）。若近期已安装其他自签应用导致配额用尽，`.appex` 可能无法注册新描述文件并被系统静默跳过；可待 7 天配额释放或复用同一组衍生 Bundle ID 后重新签名安装。
   - 若此前曾用旧版本安装，建议先检查 `build/ipa-manifest.txt` 确认 `.appex/Calendars/` 五份日历与 `Widget Info.plist` 校验均显示 `[OK]`，必要时重启 Apple Watch 一次刷新 WidgetKit 守护进程索引。
