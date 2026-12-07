import MarketCore
import SwiftUI

/// Intraday price sparkline chart rendered via `Canvas` with an optional dashed previous-close baseline.
/// Strictly requires at least 2 valid finite data points; otherwise shows a truthful empty-state placeholder.
public struct IntradaySparklineView: View {
    private let series: IntradaySeries?
    private let convention: ColorConvention
    private let showBaseline: Bool
    private let height: CGFloat

    public init(
        series: IntradaySeries?,
        convention: ColorConvention,
        showBaseline: Bool = true,
        height: CGFloat = 44
    ) {
        self.series = series
        self.convention = convention
        self.showBaseline = showBaseline
        self.height = height
    }

    public var body: some View {
        let validPoints = sanitizedPoints
        if let series, series.quality != .unavailable, validPoints.count >= 2 {
            sparklineCanvas(series: series, points: validPoints)
                .frame(height: height)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibleChartSummary(series: series, points: validPoints))
        } else {
            placeholderView
                .frame(height: height)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("暂无真实日内曲线")
        }
    }

    private var sanitizedPoints: [IntradayPoint] {
        guard let series, series.quality != .unavailable else { return [] }
        return series.points
            .filter { $0.price.isFinite && $0.price > 0 }
            .sorted { $0.timestamp < $1.timestamp }
    }

    private var placeholderView: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.secondary.opacity(0.10))
            HStack(spacing: 4) {
                Image(systemName: "chart.xyaxis.line")
                    .font(.caption2)
                Text("暂无真实日内曲线")
                    .font(.caption2)
            }
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }

    @ViewBuilder
    private func sparklineCanvas(series: IntradaySeries, points: [IntradayPoint]) -> some View {
        let validBaseline: Double? = {
            guard showBaseline,
                  let prev = series.previousRegularClose,
                  prev.isFinite,
                  prev > 0 else {
                return nil
            }
            return prev
        }()

        let trendDelta: Double = {
            guard let firstPoint = points.first, let lastPoint = points.last else {
                return 0
            }
            if let prev = series.previousRegularClose, prev.isFinite, prev > 0 {
                return lastPoint.price - prev
            }
            return lastPoint.price - firstPoint.price
        }()

        let lineColor = MarketTheme.trendColor(for: trendDelta, convention: convention)

        Canvas { context, size in
            guard let firstPoint = points.first, let lastPoint = points.last else { return }

            let horizontalInset: CGFloat = 3
            let verticalInset: CGFloat = 4
            let plotWidth = max(1, size.width - horizontalInset * 2)
            let plotHeight = max(1, size.height - verticalInset * 2)

            var allValues = points.map(\.price)
            if let validBaseline {
                allValues.append(validBaseline)
            }
            guard let rawMin = allValues.min(), let rawMax = allValues.max() else { return }

            let minVal: Double
            let maxVal: Double
            if abs(rawMax - rawMin) < 1e-9 {
                let pad = max(rawMin * 0.005, 0.01)
                minVal = rawMin - pad
                maxVal = rawMax + pad
            } else {
                minVal = rawMin
                maxVal = rawMax
            }
            let valueSpan = maxVal - minVal

            func yPosition(for price: Double) -> CGFloat {
                let normalized = (price - minVal) / valueSpan
                return verticalInset + (1.0 - CGFloat(normalized)) * plotHeight
            }

            let firstTime = firstPoint.timestamp.timeIntervalSince1970
            let lastTime = lastPoint.timestamp.timeIntervalSince1970
            let timeSpan = lastTime - firstTime

            func xPosition(at index: Int, timestamp: Date) -> CGFloat {
                if timeSpan > 0 {
                    let ratio = (timestamp.timeIntervalSince1970 - firstTime) / timeSpan
                    return horizontalInset + CGFloat(min(max(ratio, 0), 1)) * plotWidth
                }
                let denom = max(1, points.count - 1)
                return horizontalInset + (CGFloat(index) / CGFloat(denom)) * plotWidth
            }

            if let validBaseline {
                let baseY = yPosition(for: validBaseline)
                var baselinePath = Path()
                baselinePath.move(to: CGPoint(x: horizontalInset, y: baseY))
                baselinePath.addLine(to: CGPoint(x: size.width - horizontalInset, y: baseY))
                context.stroke(
                    baselinePath,
                    with: .color(.secondary.opacity(0.55)),
                    style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                )
            }

            var linePath = Path()
            var coords: [CGPoint] = []
            coords.reserveCapacity(points.count)

            for (index, point) in points.enumerated() {
                let pt = CGPoint(
                    x: xPosition(at: index, timestamp: point.timestamp),
                    y: yPosition(for: point.price)
                )
                coords.append(pt)
                if index == 0 {
                    linePath.move(to: pt)
                } else {
                    linePath.addLine(to: pt)
                }
            }

            if let firstPt = coords.first, let lastPt = coords.last {
                var areaPath = linePath
                let bottomY = verticalInset + plotHeight
                areaPath.addLine(to: CGPoint(x: lastPt.x, y: bottomY))
                areaPath.addLine(to: CGPoint(x: firstPt.x, y: bottomY))
                areaPath.closeSubpath()

                context.fill(
                    areaPath,
                    with: .linearGradient(
                        Gradient(colors: [lineColor.opacity(0.24), lineColor.opacity(0.0)]),
                        startPoint: CGPoint(x: 0, y: verticalInset),
                        endPoint: CGPoint(x: 0, y: bottomY)
                    )
                )
            }

            context.stroke(
                linePath,
                with: .color(lineColor),
                style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round)
            )

            if let lastPt = coords.last {
                let dotRect = CGRect(x: lastPt.x - 2.25, y: lastPt.y - 2.25, width: 4.5, height: 4.5)
                context.fill(Path(ellipseIn: dotRect), with: .color(lineColor))
            }
        }
    }

    private func accessibleChartSummary(series: IntradaySeries, points: [IntradayPoint]) -> String {
        let lastPrice = MarketFormatters.priceString(points.last?.price)
        let direction: String
        if let prev = series.previousRegularClose, prev.isFinite, prev > 0, let last = points.last?.price {
            let delta = last - prev
            direction = delta > 0 ? "高于昨收" : (delta < 0 ? "低于昨收" : "持平昨收")
        } else {
            direction = "共 \(points.count) 个采样点"
        }
        return "日内走势曲线，最新 \(lastPrice)，\(direction)"
    }
}
