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
        .description("直接显示所选股市当地时间、早盘/开盘/夜盘倒计时与自选涨跌。")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline,
            .accessoryCorner
        ])
    }
}

@available(watchOS 10.0, *)
public struct MarketCountdownWidget: Widget {
    public let kind: String = "MarketCountdown"

    public init() {}

    public var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: SelectMarketIntent.self,
            provider: MarketCountdownProvider()
        ) { entry in
            MarketCountdownWidgetView(entry: entry)
        }
        .configurationDisplayName("市场交易时钟")
        .description("显示选定全球股市的开闭市状态与下一节点倒计时。")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline,
            .accessoryCorner
        ])
    }
}

@available(watchOS 10.0, *)
public struct IndexChangeWidget: Widget {
    public let kind: String = "IndexChange"

    public init() {}

    public var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: SelectInstrumentIntent.self,
            provider: IndexChangeProvider()
        ) { entry in
            IndexChangeWidgetView(entry: entry)
        }
        .configurationDisplayName("指数与个股涨跌")
        .description("展示指定主要指数或自选股的涨跌幅与实时/延迟状态。")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline,
            .accessoryCorner
        ])
    }
}

@available(watchOS 10.0, *)
public struct WatchlistSummaryWidget: Widget {
    public let kind: String = "WatchlistSummary"

    public init() {}

    public var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: WatchlistSummaryIntent.self,
            provider: WatchlistSummaryProvider()
        ) { entry in
            WatchlistSummaryWidgetView(entry: entry)
        }
        .configurationDisplayName("全球市场与自选摘要")
        .description("在一块组件上查看多市场接力状态与自选涨跌摘要。")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline,
            .accessoryCorner
        ])
    }
}
