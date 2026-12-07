import Foundation
import MarketCore
#if canImport(WatchConnectivity)
import WatchConnectivity
#endif

/// Snapshot of WatchConnectivity pairing, installation, and sync state for UI diagnostics.
public struct WatchConnectivityStatus: Sendable, Equatable {
    public var isSupported: Bool
    public var activationStateLabel: String
    public var isPaired: Bool
    public var isWatchAppInstalled: Bool
    public var isReachable: Bool
    public var lastSyncedAt: Date?
    public var lastErrorMessage: String?
    public var lastSyncSummary: String

    public init(
        isSupported: Bool = false,
        activationStateLabel: String = "未激活",
        isPaired: Bool = false,
        isWatchAppInstalled: Bool = false,
        isReachable: Bool = false,
        lastSyncedAt: Date? = nil,
        lastErrorMessage: String? = nil,
        lastSyncSummary: String = "尚未同步"
    ) {
        self.isSupported = isSupported
        self.activationStateLabel = activationStateLabel
        self.isPaired = isPaired
        self.isWatchAppInstalled = isWatchAppInstalled
        self.isReachable = isReachable
        self.lastSyncedAt = lastSyncedAt
        self.lastErrorMessage = lastErrorMessage
        self.lastSyncSummary = lastSyncSummary
    }
}

/// Manages optional iPhone <-> Apple Watch configuration sync over WatchConnectivity.
/// Safely degrades when WatchConnectivity is unavailable (e.g., LiveContainer, iPad, or unpaired device).
@MainActor
final class PhoneWatchConnectivityManager: NSObject, ObservableObject {
    @Published private(set) var status = WatchConnectivityStatus()

    private let logger: DiagnosticLogger
    private var onRemoteConfigReceived: ((UserConfig) -> Void)?

    #if canImport(WatchConnectivity)
    private var session: WCSession?
    #endif

    init(logger: DiagnosticLogger) {
        self.logger = logger
        super.init()
    }

    func activate(onRemoteConfigReceived: @escaping (UserConfig) -> Void) {
        self.onRemoteConfigReceived = onRemoteConfigReceived

        #if canImport(WatchConnectivity)
        guard WCSession.isSupported() else {
            status = WatchConnectivityStatus(
                isSupported: false,
                activationStateLabel: "不支持",
                lastSyncSummary: "当前环境不支持 WatchConnectivity（可使用 1Panel HTTPS 服务同步）"
            )
            logger.info(category: "WatchConnectivity", "WCSession not supported in current environment; using standalone fallback")
            return
        }

        let wcSession = WCSession.default
        wcSession.delegate = self
        self.session = wcSession
        wcSession.activate()
        refreshStatusSnapshot(from: wcSession)
        #else
        status = WatchConnectivityStatus(
            isSupported: false,
            activationStateLabel: "不可用",
            lastSyncSummary: "WatchConnectivity 框架不可用"
        )
        #endif
    }

    /// Pushes a compact, secret-free `UserConfig` payload to Apple Watch via `updateApplicationContext`.
    @discardableResult
    func sendConfig(_ config: UserConfig, userInitiated: Bool = false) -> Bool {
        #if canImport(WatchConnectivity)
        guard WCSession.isSupported(), let wcSession = session ?? (WCSession.isSupported() ? WCSession.default : nil) else {
            status.isSupported = false
            status.lastSyncSummary = "当前环境不支持 WatchConnectivity"
            return false
        }

        refreshStatusSnapshot(from: wcSession)
        guard wcSession.activationState == .activated else {
            if userInitiated {
                status.lastErrorMessage = "WatchConnectivity 尚未完成激活"
            }
            return false
        }
        guard wcSession.isPaired else {
            status.lastSyncSummary = "未配对 Apple Watch"
            if userInitiated {
                status.lastErrorMessage = "当前 iPhone 未配对 Apple Watch"
            }
            return false
        }

        do {
            let payloadData = try CompanionConfigCoding.encode(config)
            let context: [String: Any] = [
                "userConfigData": payloadData,
                "schemaVersion": config.schemaVersion,
                "revision": config.revision,
                "originDevice": config.originDevice,
                "updatedAt": config.updatedAt.timeIntervalSince1970
            ]
            try wcSession.updateApplicationContext(context)
            status.lastSyncedAt = Date()
            status.lastErrorMessage = nil
            status.lastSyncSummary = wcSession.isWatchAppInstalled
                ? "已下发配置 v\(config.revision)"
                : "已写入上下文 v\(config.revision)（等待手表端安装）"
            logger.info(category: "WatchConnectivity", "Updated applicationContext revision=\(config.revision) bytes=\(payloadData.count)")
            return true
        } catch {
            status.lastErrorMessage = "同步失败：\(error.localizedDescription)"
            status.lastSyncSummary = "下发手表配置失败"
            logger.warning(category: "WatchConnectivity", "updateApplicationContext failed: \(error.localizedDescription)")
            return false
        }
        #else
        return false
        #endif
    }

    func refreshStatus() {
        #if canImport(WatchConnectivity)
        guard WCSession.isSupported(), let wcSession = session else { return }
        refreshStatusSnapshot(from: wcSession)
        #endif
    }

    #if canImport(WatchConnectivity)
    private struct WCSessionSnapshot: Sendable {
        let activationState: WCSessionActivationState
        let isPaired: Bool
        let isWatchAppInstalled: Bool
        let isReachable: Bool

        nonisolated init(_ session: WCSession) {
            self.activationState = session.activationState
            self.isPaired = session.isPaired
            self.isWatchAppInstalled = session.isWatchAppInstalled
            self.isReachable = session.isReachable
        }
    }

    private func refreshStatusSnapshot(from wcSession: WCSession) {
        applySessionSnapshot(WCSessionSnapshot(wcSession))
    }

    private func applySessionSnapshot(_ snap: WCSessionSnapshot) {
        let stateLabel: String
        switch snap.activationState {
        case .notActivated: stateLabel = "未激活"
        case .inactive: stateLabel = "非活跃"
        case .activated: stateLabel = "已激活"
        @unknown default: stateLabel = "未知"
        }

        status.isSupported = true
        status.activationStateLabel = stateLabel
        status.isPaired = snap.isPaired
        status.isWatchAppInstalled = snap.isWatchAppInstalled
        status.isReachable = snap.isReachable
    }

    private func handleIncomingConfigData(_ data: Data, source: String) {
        do {
            let remote = try CompanionConfigCoding.decode(from: data)
            status.lastSyncedAt = Date()
            status.lastErrorMessage = nil
            status.lastSyncSummary = "已接收手表端配置 v\(remote.revision)"
            logger.info(category: "WatchConnectivity", "Received config via \(source) revision=\(remote.revision)")
            onRemoteConfigReceived?(remote)
        } catch {
            status.lastErrorMessage = "解析手表端配置失败"
            logger.warning(category: "WatchConnectivity", "Failed decoding incoming Watch config from \(source): \(error.localizedDescription)")
        }
    }
    #endif
}

#if canImport(WatchConnectivity)
extension PhoneWatchConnectivityManager: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: (any Error)?
    ) {
        let snapshot = WCSessionSnapshot(session)
        let errorMessage = error?.localizedDescription
        let pendingContextData = Self.extractConfigData(from: session.receivedApplicationContext)
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.applySessionSnapshot(snapshot)
            if let errorMessage {
                self.status.lastErrorMessage = errorMessage
                self.logger.warning(category: "WatchConnectivity", "Activation error: \(errorMessage)")
            } else {
                self.status.lastErrorMessage = nil
            }
            if let pendingContextData {
                self.handleIncomingConfigData(pendingContextData, source: "receivedApplicationContext")
            }
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        let snapshot = WCSessionSnapshot(session)
        Task { @MainActor [weak self] in
            self?.applySessionSnapshot(snapshot)
        }
    }

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        let snapshot = WCSessionSnapshot(session)
        session.activate()
        Task { @MainActor [weak self] in
            self?.applySessionSnapshot(snapshot)
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let snapshot = WCSessionSnapshot(session)
        Task { @MainActor [weak self] in
            self?.applySessionSnapshot(snapshot)
        }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        let snapshot = WCSessionSnapshot(session)
        Task { @MainActor [weak self] in
            self?.applySessionSnapshot(snapshot)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let snapshot = WCSessionSnapshot(session)
        guard let data = Self.extractConfigData(from: applicationContext) else { return }
        Task { @MainActor [weak self] in
            self?.applySessionSnapshot(snapshot)
            self?.handleIncomingConfigData(data, source: "applicationContext")
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let snapshot = WCSessionSnapshot(session)
        guard let data = Self.extractConfigData(from: userInfo) else { return }
        Task { @MainActor [weak self] in
            self?.applySessionSnapshot(snapshot)
            self?.handleIncomingConfigData(data, source: "userInfo")
        }
    }

    private nonisolated static func extractConfigData(from dictionary: [String: Any]) -> Data? {
        if let data = dictionary["userConfigData"] as? Data {
            return data
        }
        if let data = dictionary["userConfig"] as? Data {
            return data
        }
        if let data = dictionary["config"] as? Data {
            return data
        }
        if let jsonString = dictionary["userConfigJSON"] as? String {
            return Data(jsonString.utf8)
        }
        if let jsonString = dictionary["configJSON"] as? String {
            return Data(jsonString.utf8)
        }
        if !dictionary.isEmpty, JSONSerialization.isValidJSONObject(dictionary),
           let serialized = try? JSONSerialization.data(withJSONObject: dictionary) {
            return serialized
        }
        return nil
    }
}
#endif
