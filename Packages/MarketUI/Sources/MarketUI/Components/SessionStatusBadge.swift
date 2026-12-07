import MarketCore
import SwiftUI

/// Compact pill badge displaying the current market session status, icon, and VoiceOver description.
public struct SessionStatusBadge: View {
    private let status: MarketStatus
    private let compact: Bool
    private let calendarStale: Bool

    public init(status: MarketStatus, compact: Bool = false, calendarStale: Bool = false) {
        self.status = status
        self.compact = compact
        self.calendarStale = calendarStale
    }

    public var body: some View {
        HStack(spacing: compact ? 3 : 5) {
            Image(systemName: iconName)
                .font(compact ? .caption2 : .caption)
            Text(labelText)
                .font(compact ? .caption2.weight(.semibold) : .caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tintColor)
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, compact ? 2 : 4)
        .background(tintColor.opacity(0.16), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var tintColor: Color {
        calendarStale ? .orange : MarketTheme.statusColor(for: status)
    }

    private var iconName: String {
        calendarStale ? "exclamationmark.triangle.fill" : MarketTheme.statusSystemImage(for: status)
    }

    private var labelText: String {
        if calendarStale {
            return "日历待更新"
        }
        return compact ? status.shortTitleZh : status.localizedTitleZh
    }

    private var accessibilityText: String {
        if calendarStale {
            return "市场状态：日历待更新"
        }
        return "市场状态：\(status.localizedTitleZh)"
    }
}
