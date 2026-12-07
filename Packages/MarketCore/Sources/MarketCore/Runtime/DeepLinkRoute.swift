import Foundation

/// Deep link navigation targets shared across WidgetKit complications, Watch App, and iOS App.
/// Any malformed or unrecognized URL safely falls back to `.home`.
public enum DeepLinkRoute: Sendable, Equatable, Hashable {
    public static let scheme = "marketwrist"

    case home
    case market(MarketID)
    case instrument(InstrumentID)
    case watchlist
    case settings

    public init(url: URL) {
        self = Self.parse(url)
    }

    public static func parse(_ rawString: String) -> DeepLinkRoute {
        guard let url = URL(string: rawString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return .home
        }
        return parse(url)
    }

    public static func parse(_ url: URL) -> DeepLinkRoute {
        guard url.scheme?.lowercased() == scheme,
              let host = url.host?.lowercased() else {
            return .home
        }

        let pathParts = url.pathComponents
            .filter { $0 != "/" }
            .map { $0.removingPercentEncoding ?? $0 }
            .filter { !$0.isEmpty }

        switch host {
        case "home":
            return .home
        case "watchlist":
            return .watchlist
        case "settings":
            return .settings
        case "market":
            guard pathParts.count == 1,
                  let marketId = MarketID(rawValue: pathParts[0].uppercased()) else {
                return .home
            }
            return .market(marketId)
        case "instrument":
            guard pathParts.count == 1,
                  let instrumentID = InstrumentID(rawValue: pathParts[0]) else {
                return .home
            }
            return .instrument(instrumentID)
        default:
            return .home
        }
    }

    /// Canonical deep link URL for WidgetKit `widgetURL(_:)` and system handoffs.
    public var url: URL {
        switch self {
        case .home:
            return URL(string: "\(Self.scheme)://home")!
        case .watchlist:
            return URL(string: "\(Self.scheme)://watchlist")!
        case .settings:
            return URL(string: "\(Self.scheme)://settings")!
        case .market(let marketId):
            return URL(string: "\(Self.scheme)://market/\(marketId.rawValue)")!
        case .instrument(let instrumentID):
            let encoded = instrumentID.rawValue.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? instrumentID.rawValue
            return URL(string: "\(Self.scheme)://instrument/\(encoded)")!
        }
    }
}
