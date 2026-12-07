import AppIntents
import Foundation
import MarketCore
import MarketUI

/// AppEnum mapping supported built-in exchanges for Siri & Shortcuts on Apple Watch.
@available(watchOS 10.0, iOS 17.0, *)
public enum WatchMarketChoice: String, AppEnum, Sendable {
    case xshg = "XSHG"
    case xhkg = "XHKG"
    case xnas = "XNAS"
    case xtks = "XTKS"
    case xkrx = "XKRX"

    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "市场"

    public static let caseDisplayRepresentations: [WatchMarketChoice: DisplayRepresentation] = [
        .xshg: DisplayRepresentation(title: "A股（沪深）", subtitle: "XSHG"),
        .xhkg: DisplayRepresentation(title: "港股（HKEX）", subtitle: "XHKG"),
        .xnas: DisplayRepresentation(title: "美股（NYSE/Nasdaq）", subtitle: "XNAS"),
        .xtks: DisplayRepresentation(title: "日股（JPX/TSE）", subtitle: "XTKS"),
        .xkrx: DisplayRepresentation(title: "韩股（KRX）", subtitle: "XKRX")
    ]

    public var marketId: MarketID {
        MarketID(rawValue: rawValue) ?? .xnas
    }
}

/// F17 Siri / Shortcuts intent querying market open/closed state and countdown to the next node.
@available(watchOS 10.0, iOS 17.0, *)
public struct CheckMarketStatusIntent: AppIntent, Sendable {
    public static let title: LocalizedStringResource = "查询市场开闭市状态"
    public static let description = IntentDescription("查看指定全球股票市场当前交易状态及距开收盘剩余时间。")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "市场")
    public var market: WatchMarketChoice?

    public init() {}

    public init(market: WatchMarketChoice?) {
        self.market = market
    }

    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let now = Date()
        let config = WatchIntentHelper.loadConfig()
        let targetMarket = market?.marketId ?? config.pinnedMarket ?? .xnas
        let repository = CalendarRepository.sharedLightweight
        let engine = SessionEngine(repository: repository, clock: FixedClock(now: now))

        guard let eval = try? engine.evaluate(
            marketId: targetMarket,
            at: now,
            includeOvernight: config.usIncludeOvernight
        ) else {
            let fallback = "\(targetMarket.displayNameZh)：暂无有效交易日历"
            return .result(value: fallback, dialog: IntentDialog(stringLiteral: fallback))
        }

        if eval.calendarStale {
            let staleMsg = "\(eval.displayNameZh) 日历已过期（覆盖至 \(eval.coverageEnd)），请更新日历。"
            return .result(value: staleMsg, dialog: IntentDialog(stringLiteral: staleMsg))
        }

        let guidance = eval.phaseGuidance
        let localClock = MarketFormatters.exchangeLocalClockString(
            date: now,
            marketId: eval.marketId,
            exchangeTimeZone: eval.timeZone
        )
        var parts: [String] = ["\(eval.shortCode) 当前\(guidance.phaseBadgeZh)（\(localClock)）"]
        if let target = guidance.nextEventDate ?? eval.primaryCountdownTarget {
            let remaining = MarketFormatters.countdownString(from: now, to: target, includeSeconds: false)
            let timeText = MarketFormatters.timeString(
                target,
                mode: config.displayTimezone,
                exchangeTimeZone: eval.timeZone,
                includeSeconds: false
            )
            let tzLabel = MarketFormatters.timezoneLabel(mode: config.displayTimezone, exchangeTimeZone: eval.timeZone)
            parts.append("\(guidance.nextEventLabelZh) \(remaining)（\(tzLabel) \(timeText)）")
        }
        if let reason = eval.specialReason, !reason.isEmpty {
            parts.append(reason)
        }

        let summary = parts.joined(separator: "，")
        return .result(value: summary, dialog: IntentDialog(stringLiteral: summary))
    }
}

/// F17 Siri / Shortcuts intent summarizing cached watchlist price movements.
@available(watchOS 10.0, iOS 17.0, *)
public struct CheckWatchlistQuoteIntent: AppIntent, Sendable {
    public static let title: LocalizedStringResource = "查询自选涨跌摘要"
    public static let description = IntentDescription("汇总当前自选股或指数的最新缓存涨跌幅与数据状态。")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "条数上限", default: 3)
    public var limit: Int

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let now = Date()
        let config = WatchIntentHelper.loadConfig()
        if config.providerMode == .clockOnly {
            let msg = "当前处于纯时钟模式，未启用行情源。可在 Watch 设置中开启演示预览或连接服务端。"
            return .result(value: msg, dialog: IntentDialog(stringLiteral: msg))
        }

        let cache = QuoteCacheStore()
        let repo = CalendarRepository.sharedLightweight
        let engine = SessionEngine(repository: repo, clock: FixedClock(now: now))
        let countCap = max(1, min(5, limit))
        let targetIDs = Array((config.watchlist.isEmpty ? DefaultCatalog.defaultWatchlist.map(\.id) : config.watchlist).prefix(countCap))
        let snapshots = cache.snapshots(for: targetIDs)

        var lines: [String] = []
        for id in targetIDs {
            let meta = DefaultCatalog.metadata(for: id)
            let name = meta?.displayNameZh ?? id.symbol
            if let snap = snapshots[id], snap.quality != .unavailable {
                let status = (try? engine.evaluate(
                    marketId: meta?.marketId ?? id.marketId ?? .xnas,
                    at: now,
                    includeOvernight: config.usIncludeOvernight
                ).status) ?? .unknown
                let adjusted = QuoteSanitizer.markStaleIfNeeded(snap, marketStatus: status, now: now)
                let pct = MarketFormatters.changePercentString(adjusted.changePercent)
                let quality = adjusted.quality.localizedLabelZh(delaySeconds: adjusted.delaySeconds)
                if config.showPrice {
                    let price = MarketFormatters.priceString(adjusted.price, isIndex: meta?.isIndex ?? (id.type == .index))
                    lines.append("\(name) \(price) (\(pct), \(quality))")
                } else {
                    lines.append("\(name) \(pct) (\(quality))")
                }
            } else {
                lines.append("\(name) 暂无缓存行情")
            }
        }

        let summary = lines.joined(separator: "；")
        return .result(value: summary, dialog: IntentDialog(stringLiteral: summary))
    }
}

/// Registers Watch Siri App Shortcuts.
@available(watchOS 10.0, iOS 17.0, *)
public struct MarketWristWatchShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CheckMarketStatusIntent(),
            phrases: [
                "用\(.applicationName)查询市场状态",
                "在\(.applicationName)看开盘时间"
            ],
            shortTitle: "查询市场状态",
            systemImageName: "clock.badge.checkmark"
        )
        AppShortcut(
            intent: CheckWatchlistQuoteIntent(),
            phrases: [
                "用\(.applicationName)查询自选行情",
                "在\(.applicationName)看自选涨跌"
            ],
            shortTitle: "自选涨跌摘要",
            systemImageName: "chart.line.uptrend.xyaxis"
        )
    }
}

private enum WatchIntentHelper {
    static func loadConfig() -> UserConfig {
        let url = SharedContainerResolver.configFileURL()
        guard let data = try? Data(contentsOf: url) else {
            return .default
        }
        let iso = JSONDecoder()
        iso.dateDecodingStrategy = .iso8601
        if let cfg = try? iso.decode(UserConfig.self, from: data) {
            return ConfigMerger.migrateIfNeeded(cfg)
        }
        if let cfg = try? JSONDecoder().decode(UserConfig.self, from: data) {
            return ConfigMerger.migrateIfNeeded(cfg)
        }
        return .default
    }
}
