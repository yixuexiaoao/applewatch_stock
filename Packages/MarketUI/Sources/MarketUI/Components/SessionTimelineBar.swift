import MarketCore
import SwiftUI

/// Horizontal intraday session progress bar displaying active phases, lunch breaks, and early-close indicators.
public struct SessionTimelineBar: View {
    private let evaluation: MarketEvaluation
    private let accentColor: Color

    public init(evaluation: MarketEvaluation, accentColor: Color = .accentColor) {
        self.evaluation = evaluation
        self.accentColor = accentColor
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if evaluation.calendarStale {
                staleBarView
            } else if let bounds = spanBounds {
                activeTimelineCanvas(firstStart: bounds.start, lastEnd: bounds.end)
                timelineFooterLabels(firstStart: bounds.start, lastEnd: bounds.end)
            } else {
                closedDayBarView
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    private var spanBounds: (start: Date, end: Date)? {
        guard let start = evaluation.daySessions.map(\.start).min(),
              let end = evaluation.daySessions.map(\.end).max(),
              end > start else {
            return nil
        }
        return (start, end)
    }

    private var hasLunchBreak: Bool {
        evaluation.daySessions.contains { $0.type == .lunchBreak }
    }

    @ViewBuilder
    private func activeTimelineCanvas(firstStart: Date, lastEnd: Date) -> some View {
        let totalSpan = lastEnd.timeIntervalSince(firstStart)

        Canvas { context, size in
            let barHeight: CGFloat = 7
            let barY = (size.height - barHeight) / 2
            let trackRect = CGRect(x: 0, y: barY, width: size.width, height: barHeight)
            context.fill(
                Path(roundedRect: trackRect, cornerRadius: barHeight / 2),
                with: .color(Color.secondary.opacity(0.16))
            )

            guard totalSpan > 0 else { return }

            for session in evaluation.daySessions {
                let startRatio = clampedRatio(session.start.timeIntervalSince(firstStart) / totalSpan)
                let endRatio = clampedRatio(session.end.timeIntervalSince(firstStart) / totalSpan)
                let segX = startRatio * size.width
                let segWidth = max(2, (endRatio - startRatio) * size.width)
                let segRect = CGRect(x: segX, y: barY, width: segWidth, height: barHeight)
                let segColor = MarketTheme.sessionColor(for: session.type, accentColor: accentColor)

                let baseOpacity: Double = session.type == .lunchBreak ? 0.18 : 0.28
                context.fill(
                    Path(roundedRect: segRect, cornerRadius: barHeight / 2),
                    with: .color(segColor.opacity(baseOpacity))
                )

                if evaluation.evaluatedAt > session.start {
                    let elapsedEnd = min(evaluation.evaluatedAt, session.end)
                    let elapsedRatio = clampedRatio(elapsedEnd.timeIntervalSince(firstStart) / totalSpan)
                    let elapsedWidth = max(0, (elapsedRatio - startRatio) * size.width)
                    if elapsedWidth > 0 {
                        let elapsedRect = CGRect(x: segX, y: barY, width: elapsedWidth, height: barHeight)
                        let activeOpacity: Double = session.type == .lunchBreak ? 0.50 : 0.92
                        context.fill(
                            Path(roundedRect: elapsedRect, cornerRadius: barHeight / 2),
                            with: .color(segColor.opacity(activeOpacity))
                        )
                    }
                }
            }

            if evaluation.evaluatedAt >= firstStart && evaluation.evaluatedAt <= lastEnd {
                let rawX = clampedRatio(evaluation.evaluatedAt.timeIntervalSince(firstStart) / totalSpan) * size.width
                let markerDiameter: CGFloat = 9
                let half = markerDiameter / 2
                let clampedX = min(max(rawX, half), max(half, size.width - half))
                let outerRect = CGRect(
                    x: clampedX - half,
                    y: (size.height - markerDiameter) / 2,
                    width: markerDiameter,
                    height: markerDiameter
                )
                context.fill(Path(ellipseIn: outerRect), with: .color(.primary))
                let innerRect = outerRect.insetBy(dx: 2.2, dy: 2.2)
                context.fill(Path(ellipseIn: innerRect), with: .color(accentColor))
            }
        }
        .frame(height: 12)
    }

    @ViewBuilder
    private func timelineFooterLabels(firstStart: Date, lastEnd: Date) -> some View {
        HStack(spacing: 6) {
            Text(MarketFormatters.timeString(firstStart, mode: .exchange, exchangeTimeZone: evaluation.timeZone))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)

            Spacer(minLength: 4)

            if evaluation.earlyClose {
                badgeTag("提前收盘", color: .orange)
            } else if evaluation.specialSchedule, let reason = evaluation.specialReason, !reason.isEmpty {
                badgeTag(reason, color: .orange)
            }

            if hasLunchBreak {
                badgeTag("含午休", color: .teal)
            }

            Spacer(minLength: 4)

            Text(MarketFormatters.timeString(lastEnd, mode: .exchange, exchangeTimeZone: evaluation.timeZone))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private var staleBarView: some View {
        VStack(alignment: .leading, spacing: 4) {
            Capsule()
                .fill(Color.orange.opacity(0.28))
                .frame(height: 7)
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text("日历待更新（覆盖至 \(evaluation.coverageEnd)）")
            }
            .font(.caption2)
            .foregroundStyle(.orange)
            .lineLimit(1)
        }
    }

    private var closedDayBarView: some View {
        VStack(alignment: .leading, spacing: 4) {
            Capsule()
                .fill(Color.secondary.opacity(0.18))
                .frame(height: 7)
            HStack(spacing: 6) {
                Text(evaluation.status.localizedTitleZh)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                if let reason = evaluation.specialReason, !reason.isEmpty {
                    Text(reason)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func badgeTag(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.14), in: Capsule())
            .lineLimit(1)
    }

    private func clampedRatio(_ raw: Double) -> CGFloat {
        guard raw.isFinite else { return 0 }
        return CGFloat(min(max(raw, 0.0), 1.0))
    }

    private var accessibilitySummary: String {
        if evaluation.calendarStale {
            return "交易时段时间轴：日历待更新，覆盖至 \(evaluation.coverageEnd)"
        }
        guard let bounds = spanBounds else {
            let reasonPart = evaluation.specialReason.map { "，\($0)" } ?? ""
            return "交易时段时间轴：\(evaluation.status.localizedTitleZh)\(reasonPart)"
        }
        let startStr = MarketFormatters.timeString(bounds.start, mode: .exchange, exchangeTimeZone: evaluation.timeZone)
        let endStr = MarketFormatters.timeString(bounds.end, mode: .exchange, exchangeTimeZone: evaluation.timeZone)
        var extras: [String] = []
        if hasLunchBreak { extras.append("含午休") }
        if evaluation.earlyClose { extras.append("提前收盘") }
        let extraText = extras.isEmpty ? "" : "，" + extras.joined(separator: "、")
        return "交易时段时间轴：当地时间 \(startStr) 至 \(endStr)，当前\(evaluation.status.localizedTitleZh)\(extraText)"
    }
}
