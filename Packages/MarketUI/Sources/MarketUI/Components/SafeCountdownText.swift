import Foundation
import MarketCore
import SwiftUI

/// Countdown text that halts cleanly at `targetDate` and suppresses second-level ticks under Always-On Display.
/// Uses bounded `Text(timerInterval:pauseTime:countsDown:showsHours:)` so expired widgets never count upward.
public struct SafeCountdownText: View {
    private let startDate: Date
    private let targetDate: Date
    private let pausedFallbackText: String
    private let showSeconds: Bool
    private let isLuminanceReduced: Bool

    public init(
        startDate: Date,
        targetDate: Date,
        pausedFallbackText: String,
        showSeconds: Bool = true,
        isLuminanceReduced: Bool = false
    ) {
        self.startDate = startDate
        self.targetDate = targetDate
        self.pausedFallbackText = pausedFallbackText
        self.showSeconds = showSeconds
        self.isLuminanceReduced = isLuminanceReduced
    }

    public var body: some View {
        Group {
            if targetDate > startDate, !isLuminanceReduced, showSeconds {
                Text(
                    timerInterval: startDate...targetDate,
                    pauseTime: targetDate,
                    countsDown: true,
                    showsHours: true
                )
            } else if targetDate > startDate {
                Text(MarketFormatters.countdownString(from: startDate, to: targetDate, includeSeconds: false))
            } else {
                Text(resolvedFallbackText)
            }
        }
        .monospacedDigit()
        .accessibilityLabel(accessibilitySummary)
    }

    private var resolvedFallbackText: String {
        pausedFallbackText.isEmpty ? "00:00" : pausedFallbackText
    }

    private var accessibilitySummary: String {
        if targetDate > startDate {
            let formatted = MarketFormatters.countdownString(from: startDate, to: targetDate, includeSeconds: false)
            return "剩余 \(formatted)"
        }
        return resolvedFallbackText
    }
}
