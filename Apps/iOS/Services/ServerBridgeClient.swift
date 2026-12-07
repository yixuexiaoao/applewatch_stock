import Foundation
import MarketCore

/// Deterministic ISO-8601 JSON coding shared by local config storage, WatchConnectivity, and Server sync.
enum CompanionConfigCoding {
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let timestamp = try? container.decode(Double.self) {
                return Date(timeIntervalSince1970: timestamp)
            }
            let raw = try container.decode(String.self)
            let isoFrac = ISO8601DateFormatter()
            isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = isoFrac.date(from: raw) {
                return date
            }
            let isoBasic = ISO8601DateFormatter()
            isoBasic.formatOptions = [.withInternetDateTime]
            if let date = isoBasic.date(from: raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date format: \(raw)")
        }
        return decoder
    }

    static func encode(_ config: UserConfig) throws -> Data {
        try makeEncoder().encode(config)
    }

    static func decode(from data: Data) throws -> UserConfig {
        let raw = try makeDecoder().decode(UserConfig.self, from: data)
        return ConfigMerger.migrateIfNeeded(raw)
    }
}

/// Atomic file write helper preventing partial reads on crash or concurrent access.
enum CompanionAtomicStorage {
    static func write(_ data: Data, to destination: URL, fileManager: FileManager = .default) throws {
        let parent = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let tempURL = parent.appendingPathComponent(".\(destination.lastPathComponent).tmp-\(UUID().uuidString)")
        do {
            try data.write(to: tempURL, options: [.atomic])
            if fileManager.fileExists(atPath: destination.path) {
                _ = try fileManager.replaceItemAt(destination, withItemAt: tempURL)
            } else {
                try fileManager.moveItem(at: tempURL, to: destination)
            }
        } catch {
            try? fileManager.removeItem(at: tempURL)
            throw error
        }
    }
}

/// Health check report from the optional 1Panel FastAPI service (`/healthz`).
public struct ServerHealthReport: Sendable, Equatable {
    public let reachable: Bool
    public let status: String
    public let version: String?
    public let providerMode: String?
    public let calendarsLoaded: Int?
    public let latencyMs: Int
    public let checkedAt: Date
    public let errorMessage: String?

    public init(
        reachable: Bool,
        status: String,
        version: String? = nil,
        providerMode: String? = nil,
        calendarsLoaded: Int? = nil,
        latencyMs: Int,
        checkedAt: Date = Date(),
        errorMessage: String? = nil
    ) {
        self.reachable = reachable
        self.status = status
        self.version = version
        self.providerMode = providerMode
        self.calendarsLoaded = calendarsLoaded
        self.latencyMs = latencyMs
        self.checkedAt = checkedAt
        self.errorMessage = errorMessage
    }
}

/// Outcome of syncing `UserConfig` with the optional Mode B server (`GET/PUT /v1/config`).
public struct ServerConfigSyncResult: Sendable, Equatable {
    public let config: UserConfig
    public let etag: String?
    public let conflictResolved: Bool
}

public enum ServerBridgeError: Error, Sendable, Equatable, LocalizedError {
    case invalidBaseURL
    case unauthorized
    case forbidden
    case conflict(etag: String?)
    case rateLimited(retryAfter: TimeInterval?)
    case invalidResponse(String)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            return "服务端地址无效，请确认使用合法的 https:// 地址"
        case .unauthorized:
            return "服务端鉴权失败（HTTP 401），请检查 Token"
        case .forbidden:
            return "服务端拒绝写入（HTTP 403），需要配置 Write Token"
        case .conflict:
            return "服务端配置发生版本冲突（HTTP 409）"
        case .rateLimited(let retryAfter):
            if let retryAfter {
                return "请求过于频繁（HTTP 429），请在 \(Int(ceil(retryAfter))) 秒后重试"
            }
            return "请求过于频繁（HTTP 429），请稍后重试"
        case .invalidResponse(let message):
            return "服务端返回异常：\(message)"
        case .network(let message):
            return "网络请求失败：\(message)"
        }
    }
}

/// Client for optional Mode B FastAPI service endpoints outside `QuoteProvider`:
/// `/healthz`, `/v1/instruments`, and `GET/PUT /v1/config` with `ETag` / `If-Match` / HTTP 409 merge.
final class ServerBridgeClient: @unchecked Sendable {
    private let urlSession: URLSession
    private let timeoutInterval: TimeInterval

    init(urlSession: URLSession = .shared, timeoutInterval: TimeInterval = 8.0) {
        self.urlSession = urlSession
        self.timeoutInterval = timeoutInterval
    }

    func checkHealth(baseURL: URL) async -> ServerHealthReport {
        let url = baseURL.appendingPathComponent("healthz")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutInterval)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let start = Date()
        do {
            let (data, response) = try await urlSession.data(for: request)
            let latencyMs = max(1, Int((Date().timeIntervalSince(start) * 1000.0).rounded()))
            guard let http = response as? HTTPURLResponse else {
                return ServerHealthReport(
                    reachable: false,
                    status: "invalid",
                    latencyMs: latencyMs,
                    errorMessage: "非 HTTP 响应"
                )
            }
            guard (200...299).contains(http.statusCode) else {
                return ServerHealthReport(
                    reachable: false,
                    status: "http_\(http.statusCode)",
                    latencyMs: latencyMs,
                    errorMessage: "HTTP \(http.statusCode)"
                )
            }
            let decoded = try JSONDecoder().decode(HealthzResponseDTO.self, from: data)
            return ServerHealthReport(
                reachable: decoded.status.lowercased() == "ok",
                status: decoded.status,
                version: decoded.version,
                providerMode: decoded.providerMode,
                calendarsLoaded: decoded.calendarsLoaded,
                latencyMs: latencyMs
            )
        } catch {
            let latencyMs = max(1, Int((Date().timeIntervalSince(start) * 1000.0).rounded()))
            return ServerHealthReport(
                reachable: false,
                status: "unreachable",
                latencyMs: latencyMs,
                errorMessage: error.localizedDescription
            )
        }
    }

    func searchInstruments(
        query: String,
        marketId: MarketID?,
        baseURL: URL,
        readToken: String?
    ) async throws -> [InstrumentMetadata] {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("v1").appendingPathComponent("instruments"),
            resolvingAgainstBaseURL: false
        )
        var items: [URLQueryItem] = [
            URLQueryItem(name: "q", value: query)
        ]
        if let marketId {
            items.append(URLQueryItem(name: "market", value: marketId.rawValue))
        }
        components?.queryItems = items
        guard let url = components?.url else {
            throw ServerBridgeError.invalidBaseURL
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutInterval)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let readToken, !readToken.isEmpty {
            request.setValue("Bearer \(readToken)", forHTTPHeaderField: "Authorization")
        }

        let (data, http) = try await perform(request)
        try validateHTTP(http, data: data)

        let decoder = CompanionConfigCoding.makeDecoder()
        if let wrapped = try? decoder.decode(ServerInstrumentsEnvelopeDTO.self, from: data) {
            return wrapped.instruments.compactMap { $0.toMetadata() }
        }
        if let directList = try? decoder.decode([ServerInstrumentDTO].self, from: data) {
            return directList.compactMap { $0.toMetadata() }
        }
        throw ServerBridgeError.invalidResponse("无法解析 /v1/instruments 返回格式")
    }

    func fetchRemoteConfig(
        baseURL: URL,
        readToken: String?
    ) async throws -> (config: UserConfig, etag: String?) {
        let url = baseURL.appendingPathComponent("v1").appendingPathComponent("config")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutInterval)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let readToken, !readToken.isEmpty {
            request.setValue("Bearer \(readToken)", forHTTPHeaderField: "Authorization")
        }

        let (data, http) = try await perform(request)
        try validateHTTP(http, data: data)

        let etag = http.value(forHTTPHeaderField: "ETag")
        let decoded = try decodeServerConfig(from: data)
        return (decoded.config, etag ?? decoded.etag)
    }

    func putRemoteConfig(
        _ config: UserConfig,
        ifMatchETag: String?,
        baseURL: URL,
        writeToken: String?
    ) async throws -> (config: UserConfig, etag: String?) {
        let url = baseURL.appendingPathComponent("v1").appendingPathComponent("config")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutInterval)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let writeToken, !writeToken.isEmpty {
            request.setValue("Bearer \(writeToken)", forHTTPHeaderField: "Authorization")
        }
        if let ifMatchETag, !ifMatchETag.isEmpty {
            request.setValue(ifMatchETag, forHTTPHeaderField: "If-Match")
        }
        request.httpBody = try CompanionConfigCoding.encode(config)

        let (data, http) = try await perform(request)
        if http.statusCode == 409 {
            throw ServerBridgeError.conflict(etag: http.value(forHTTPHeaderField: "ETag"))
        }
        try validateHTTP(http, data: data)

        let etag = http.value(forHTTPHeaderField: "ETag")
        let decoded = try decodeServerConfig(from: data)
        return (decoded.config, etag ?? decoded.etag)
    }

    /// Synchronizes local and remote config via `GET /v1/config`, `ConfigMerger.merge`, and `PUT /v1/config`
    /// with automatic HTTP 409 conflict pull-merge-retry.
    func syncConfig(
        localConfig: UserConfig,
        knownETag: String?,
        baseURL: URL,
        readToken: String?,
        writeToken: String?
    ) async throws -> ServerConfigSyncResult {
        let effectiveReadToken = (readToken?.isEmpty == false) ? readToken : writeToken
        let remote = try await fetchRemoteConfig(baseURL: baseURL, readToken: effectiveReadToken)
        var candidate = ConfigMerger.merge(local: localConfig, remote: remote.config)
        var currentETag = remote.etag ?? knownETag

        if candidate == remote.config && candidate == localConfig {
            return ServerConfigSyncResult(config: candidate, etag: currentETag, conflictResolved: false)
        }

        // If local already matches remote after merge and nothing changed remotely, still ensure server holds merged state.
        if candidate == remote.config {
            return ServerConfigSyncResult(config: candidate, etag: currentETag, conflictResolved: false)
        }

        do {
            let pushed = try await putRemoteConfig(
                candidate,
                ifMatchETag: currentETag,
                baseURL: baseURL,
                writeToken: writeToken
            )
            return ServerConfigSyncResult(config: pushed.config, etag: pushed.etag, conflictResolved: false)
        } catch ServerBridgeError.conflict {
            let refreshed = try await fetchRemoteConfig(baseURL: baseURL, readToken: effectiveReadToken)
            candidate = ConfigMerger.merge(local: candidate, remote: refreshed.config)
            currentETag = refreshed.etag
            let retried = try await putRemoteConfig(
                candidate,
                ifMatchETag: currentETag,
                baseURL: baseURL,
                writeToken: writeToken
            )
            return ServerConfigSyncResult(config: retried.config, etag: retried.etag, conflictResolved: true)
        }
    }

    private func decodeServerConfig(from data: Data) throws -> (config: UserConfig, etag: String?) {
        let decoder = CompanionConfigCoding.makeDecoder()
        if let wrapped = try? decoder.decode(ServerConfigEnvelopeDTO.self, from: data) {
            return (ConfigMerger.migrateIfNeeded(wrapped.config), wrapped.etag)
        }
        do {
            let direct = try decoder.decode(UserConfig.self, from: data)
            return (ConfigMerger.migrateIfNeeded(direct), nil)
        } catch {
            throw ServerBridgeError.invalidResponse("无法解析配置响应：\(error.localizedDescription)")
        }
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await urlSession.data(for: request)
        } catch {
            throw ServerBridgeError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw ServerBridgeError.invalidResponse("非 HTTP 响应")
        }
        return (data, http)
    }

    private func validateHTTP(_ http: HTTPURLResponse, data: Data) throws {
        guard !(200...299).contains(http.statusCode) else { return }
        let payload = try? JSONDecoder().decode(APIErrorPayload.self, from: data)
        switch http.statusCode {
        case 401:
            throw ServerBridgeError.unauthorized
        case 403:
            throw ServerBridgeError.forbidden
        case 409:
            throw ServerBridgeError.conflict(etag: http.value(forHTTPHeaderField: "ETag"))
        case 429:
            let retryAfter = payload?.retryAfter ?? http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            throw ServerBridgeError.rateLimited(retryAfter: retryAfter)
        default:
            throw ServerBridgeError.invalidResponse(payload?.message ?? "HTTP \(http.statusCode)")
        }
    }
}

// MARK: - Server DTOs

private struct HealthzResponseDTO: Decodable {
    let status: String
    let version: String?
    let providerMode: String?
    let calendarsLoaded: Int?
}

private struct ServerConfigEnvelopeDTO: Decodable {
    let config: UserConfig
    let etag: String?
}

private struct ServerInstrumentsEnvelopeDTO: Decodable {
    let instruments: [ServerInstrumentDTO]
}

private struct ServerInstrumentDTO: Decodable {
    let instrumentID: String?
    let instrumentId: String?
    let id: String?
    let displayNameZh: String?
    let displayName: String?
    let displayNameEn: String?
    let marketId: String?
    let currency: String?
    let isIndex: Bool?
    let providerSymbols: [String: String]?
    let defaultProviderSymbols: [String: String]?

    func toMetadata() -> InstrumentMetadata? {
        guard let rawID = instrumentID ?? instrumentId ?? id,
              let parsedID = InstrumentID(rawValue: rawID) else {
            return nil
        }
        let resolvedMarket = marketId.flatMap { MarketID(rawValue: $0.uppercased()) }
            ?? parsedID.marketId
            ?? .xnas
        let resolvedNameZh = (displayNameZh ?? displayName)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalNameZh = (resolvedNameZh?.isEmpty == false) ? resolvedNameZh! : parsedID.symbol
        let resolvedNameEn = displayNameEn?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalNameEn = (resolvedNameEn?.isEmpty == false) ? resolvedNameEn! : finalNameZh
        let resolvedCurrency = (currency?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? resolvedMarket.defaultCurrency
        let indexFlag = isIndex ?? (parsedID.type == .index)

        return InstrumentMetadata(
            id: parsedID,
            displayNameZh: finalNameZh,
            displayNameEn: finalNameEn,
            marketId: resolvedMarket,
            currency: resolvedCurrency,
            isIndex: indexFlag,
            defaultProviderSymbols: defaultProviderSymbols ?? providerSymbols ?? [:]
        )
    }
}
