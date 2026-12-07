import Foundation
#if canImport(Network)
import Network
#endif

/// Configuration governing foreground quote polling intervals and failure backoff.
public struct PollingPolicy: Sendable, Equatable {
    public var normalInterval: TimeInterval
    public var lowPowerOrLowDataInterval: TimeInterval
    public var idleMarketClosedInterval: TimeInterval
    public var manualRefreshCooldown: TimeInterval
    public var backoffSchedule: [TimeInterval]

    public init(
        normalInterval: TimeInterval = 20.0,
        lowPowerOrLowDataInterval: TimeInterval = 60.0,
        idleMarketClosedInterval: TimeInterval = 60.0,
        manualRefreshCooldown: TimeInterval = 5.0,
        backoffSchedule: [TimeInterval] = [30, 60, 120, 300]
    ) {
        self.normalInterval = min(max(normalInterval, 15.0), 30.0)
        self.lowPowerOrLowDataInterval = max(30.0, lowPowerOrLowDataInterval)
        self.idleMarketClosedInterval = max(30.0, idleMarketClosedInterval)
        self.manualRefreshCooldown = max(1.0, manualRefreshCooldown)
        self.backoffSchedule = backoffSchedule.isEmpty ? [30, 60, 120, 300] : backoffSchedule
    }
}

/// Outcome returned by each polling cycle iteration.
public enum PollingStepOutcome: Sendable, Equatable {
    case success(anyMarketActive: Bool)
    case failed(retryAfterSeconds: TimeInterval?)
    case stop
}

/// Adaptive foreground polling coordinator supporting Low Power / Low Data throttling,
/// exponential backoff (30 -> 60 -> 120 -> 300s), HTTP 429 Retry-After respect,
/// manual refresh rate limiting, and immediate task cancellation on background transitions.
public actor AdaptivePollingController {
    private let policy: PollingPolicy
    private let clock: any ClockProtocol

    private var isForeground: Bool = false
    private var isLowPowerMode: Bool = false
    private var isLowDataMode: Bool = false
    private var isNetworkAvailable: Bool = true
    private var consecutiveFailures: Int = 0
    private var retryAfterDeadline: Date?
    private var lastManualRefreshAt: Date?
    private var activeTask: Task<Void, Never>?

    public init(policy: PollingPolicy = PollingPolicy(), clock: any ClockProtocol = SystemClock()) {
        self.policy = policy
        self.clock = clock
        self.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    public var hasActivePollingTask: Bool {
        activeTask != nil && !(activeTask?.isCancelled ?? true)
    }

    public var currentFailureCount: Int {
        consecutiveFailures
    }

    public func setLowPowerMode(_ enabled: Bool) {
        isLowPowerMode = enabled
    }

    public func setLowDataMode(_ enabled: Bool) {
        isLowDataMode = enabled
    }

    public func setNetworkAvailable(_ available: Bool) {
        isNetworkAvailable = available
    }

    public func refreshLowPowerStateFromSystem() {
        isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    /// Computes the next delay interval considering power/data constraints, failures, and Retry-After.
    public func nextDelay(anyMarketActive: Bool = true) -> TimeInterval {
        let baseInterval: TimeInterval
        if isLowPowerMode || isLowDataMode {
            baseInterval = policy.lowPowerOrLowDataInterval
        } else if !anyMarketActive {
            baseInterval = policy.idleMarketClosedInterval
        } else {
            baseInterval = policy.normalInterval
        }

        var delay = baseInterval
        if consecutiveFailures > 0 {
            let index = min(consecutiveFailures - 1, policy.backoffSchedule.count - 1)
            delay = max(delay, policy.backoffSchedule[index])
        }

        if let retryAfterDeadline {
            let remaining = retryAfterDeadline.timeIntervalSince(clock.now)
            if remaining > 0 {
                delay = max(delay, remaining)
            }
        }
        return delay
    }

    public func recordSuccess() {
        consecutiveFailures = 0
        retryAfterDeadline = nil
    }

    public func recordFailure(retryAfterSeconds: TimeInterval? = nil) {
        consecutiveFailures += 1
        if let retryAfterSeconds, retryAfterSeconds > 0 {
            let candidate = clock.now.addingTimeInterval(retryAfterSeconds)
            if let existing = retryAfterDeadline {
                retryAfterDeadline = max(existing, candidate)
            } else {
                retryAfterDeadline = candidate
            }
        }
    }

    /// Enforces cooldown between user-initiated manual refreshes.
    public func tryConsumeManualRefresh() -> Bool {
        let now = clock.now
        if let last = lastManualRefreshAt,
           now.timeIntervalSince(last) < policy.manualRefreshCooldown {
            return false
        }
        lastManualRefreshAt = now
        return true
    }

    /// Starts foreground polling; immediately cancels any pre-existing loop.
    public func startPolling(operation: @escaping @Sendable () async -> PollingStepOutcome) {
        activeTask?.cancel()
        isForeground = true

        activeTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let foreground = await self.readIsForeground()
                guard foreground, !Task.isCancelled else { break }

                let outcome = await operation()
                guard !Task.isCancelled else { break }

                var marketActive = true
                switch outcome {
                case .success(let active):
                    marketActive = active
                    await self.recordSuccess()
                case .failed(let retryAfter):
                    await self.recordFailure(retryAfterSeconds: retryAfter)
                case .stop:
                    await self.stop()
                    return
                }

                let stillForeground = await self.readIsForeground()
                guard stillForeground, !Task.isCancelled else { break }

                let delay = await self.nextDelay(anyMarketActive: marketActive)
                let nanoseconds = UInt64(max(0.05, delay) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
            }
        }
    }

    /// Immediately cancels active polling tasks when leaving the foreground.
    public func enterBackground() {
        stop()
    }

    public func stop() {
        isForeground = false
        activeTask?.cancel()
        activeTask = nil
    }

    private func readIsForeground() -> Bool {
        isForeground
    }
}

#if canImport(Network)
/// Lightweight wrapper around `NWPathMonitor` reporting Low Data Mode (`isConstrained`) and reachability.
public final class NetworkPathObserver: @unchecked Sendable {
    public struct Snapshot: Sendable, Equatable {
        public let isSatisfied: Bool
        public let isConstrained: Bool
        public let isExpensive: Bool

        public init(isSatisfied: Bool, isConstrained: Bool, isExpensive: Bool) {
            self.isSatisfied = isSatisfied
            self.isConstrained = isConstrained
            self.isExpensive = isExpensive
        }
    }

    private let monitor: NWPathMonitor
    private let queue: DispatchQueue

    public init() {
        self.monitor = NWPathMonitor()
        self.queue = DispatchQueue(label: "com.marketwrist.network.monitor", qos: .utility)
    }

    public func start(onUpdate: @escaping @Sendable (Snapshot) -> Void) {
        monitor.pathUpdateHandler = { path in
            onUpdate(
                Snapshot(
                    isSatisfied: path.status == .satisfied,
                    isConstrained: path.isConstrained,
                    isExpensive: path.isExpensive
                )
            )
        }
        monitor.start(queue: queue)
    }

    public func stop() {
        monitor.cancel()
    }
}
#endif
