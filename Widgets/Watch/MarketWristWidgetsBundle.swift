import SwiftUI
import WidgetKit

@main
@available(watchOS 10.0, *)
struct MarketWristWidgetsBundle: WidgetBundle {
    var body: some Widget {
        MarketClockQuickWidget()
        MarketCountdownWidget()
        IndexChangeWidget()
        WatchlistSummaryWidget()
    }
}

/// Primary customizable clock & 0–2 watchlist complication driven by Watch/iPhone Settings (`UserConfig`).
/// Uses pure `StaticConfiguration` (no AppIntents metadata) for maximum reliability under WatchBridge & Personal Team signing.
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
        .configurationDisplayName("股市时钟与自选")
        .description("显示所选股市当地时间、早盘/开盘/夜盘倒计时与自选涨跌（在手表设置页切换市场与股票）。")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline,
            .accessoryCorner
        ])
    }
}

/// Dedicated US market all-session clock (`XNAS`) displaying ET local time, overnight/pre-market/regular/after-hours
/// phase countdowns, and up to 2 US stocks without requiring AppIntent configuration.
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
        .description("直显美股当地时间与夜盘/早盘/正盘/盘后倒计时及美股自选涨跌。")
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
        .description("展示主指数或首选自选股的涨跌金额/百分比与市场阶段。")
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
