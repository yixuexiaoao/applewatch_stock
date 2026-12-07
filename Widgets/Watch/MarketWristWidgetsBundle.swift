import SwiftUI
import WidgetKit

@main
@available(watchOS 10.0, *)
struct MarketWristWidgetsBundle: WidgetBundle {
    var body: some Widget {
        MarketClockQuickWidget()
        MarketSplitDashboardWidget()
        MarketCountdownWidget()
        IndexChangeWidget()
        WatchlistSummaryWidget()
    }
}

/// Primary customizable clock & 0–2 watchlist complication driven by Watch/iPhone Settings (`UserConfig`).
/// Defaults to the Circular Ring + Watchlist layout (`ringStocks`) and supports switching between all 4 styles.
@available(watchOS 10.0, *)
public struct MarketClockQuickWidget: Widget {
    public let kind: String = "MarketClockQuick"

    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: kind,
            provider: MarketClockQuickProvider()
        ) { entry in
            MarketCountdownWidgetView(entry: entry)
        }
        .configurationDisplayName("股市圆环与自选")
        .description("圆环显示时段进度与结束时间，右侧显示当地时间与自选涨跌（可在设置切换 4 种风格）。")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline,
            .accessoryCorner
        ])
    }
}

/// Dedicated Split Dashboard widget: left side shows crisp digital market time & countdown, right side shows 1–2 stocks.
@available(watchOS 10.0, *)
public struct MarketSplitDashboardWidget: Widget {
    public let kind: String = "MarketSplitDashboard"

    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: kind,
            provider: MarketSplitDashboardProvider()
        ) { entry in
            MarketCountdownWidgetView(entry: entry)
        }
        .configurationDisplayName("左时钟右自选")
        .description("左侧大号数字时间与倒计时，右侧直接展示自选股涨跌，清晰不截断。")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline,
            .accessoryCorner
        ])
    }
}

/// Dedicated US market all-session clock (`XNAS`) displaying ET local time, overnight/pre-market/regular/after-hours
/// phase ring & countdowns, and up to 2 US stocks.
@available(watchOS 10.0, *)
public struct MarketCountdownWidget: Widget {
    public let kind: String = "MarketCountdown"

    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: kind,
            provider: MarketCountdownProvider()
        ) { entry in
            MarketCountdownWidgetView(entry: entry)
        }
        .configurationDisplayName("美股全时段时钟")
        .description("专显美股当地时间与夜盘/早盘/正盘/盘后圆环进度及倒计时。")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline,
            .accessoryCorner
        ])
    }
}

/// Focused index or stock quote complication driven by the first configured complication instrument or default index.
@available(watchOS 10.0, *)
public struct IndexChangeWidget: Widget {
    public let kind: String = "IndexChange"

    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: kind,
            provider: IndexChangeProvider()
        ) { entry in
            IndexChangeWidgetView(entry: entry)
        }
        .configurationDisplayName("指数与个股涨跌")
        .description("展示主指数或首选自选股的涨跌金额/百分比与市场阶段圆环。")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline,
            .accessoryCorner
        ])
    }
}

/// Multi-market global relay + top 2 watchlist summary complication.
@available(watchOS 10.0, *)
public struct WatchlistSummaryWidget: Widget {
    public let kind: String = "WatchlistSummary"

    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: kind,
            provider: WatchlistSummaryProvider()
        ) { entry in
            WatchlistSummaryWidgetView(entry: entry)
        }
        .configurationDisplayName("全球市场与自选摘要")
        .description("在一块组件上查看全球多市场接力状态与自选涨跌摘要。")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline,
            .accessoryCorner
        ])
    }
}
