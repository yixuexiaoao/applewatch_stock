import Foundation
import XCTest
import MarketCore

final class ConfigAndRuntimeTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MarketCoreRuntimeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
        try super.tearDownWithError()
    }

    // MARK: - T19: Config Migration & Conflict Resolution

    func testT19_OldSchemaDecodingAndConfigMergerConflictSafety() throws {
        // Partial legacy JSON missing newer fields must decode safely with safe defaults
        let legacyJSON = """
        {
          "schemaVersion": 0,
          "revision": 3,
          "selectedMarkets": ["XNAS", "XHKG"],
          "watchlist": ["XNAS:STOCK:AAPL"]
        }
        """
        let decoded = try JSONDecoder().decode(UserConfig.self, from: Data(legacyJSON.utf8))
        let migrated = ConfigMerger.migrateIfNeeded(decoded)
        XCTAssertEqual(migrated.schemaVersion, UserConfig.currentSchemaVersion)
        XCTAssertFalse(migrated.remindersEnabled)
        XCTAssertEqual(migrated.providerMode, .clockOnly)
        XCTAssertEqual(migrated.selectedMarkets, [.xnas, .xhkg])
        XCTAssertEqual(migrated.complicationStyle, .ringStocks)
        XCTAssertEqual(MarketID.xnas.singleCharTag, "美")
        XCTAssertEqual(PhaseGuidance(phaseBadgeZh: "周末休市", nextEventLabelZh: "距夜盘", nextEventDate: nil).compactPhaseBadgeZh, "休市")
        XCTAssertEqual(PhaseGuidance(phaseBadgeZh: "收盘竞价", nextEventLabelZh: "随机收市", nextEventDate: nil).compactPhaseBadgeZh, "收竞")
        XCTAssertEqual(PhaseGuidance(phaseBadgeZh: "夜盘", nextEventLabelZh: "距早盘", nextEventDate: nil).compactPhaseBadgeZh, "夜盘")

        // Higher revision wins (reinstall restore scenario)
        let localFresh = UserConfig.default
        var remoteSaved = UserConfig.default
        remoteSaved.revision = 7
        remoteSaved.pinnedMarket = .xnas
        remoteSaved.watchlist = [InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "NVDA")]
        let restored = ConfigMerger.merge(local: localFresh, remote: remoteSaved)
        XCTAssertEqual(restored.revision, 7)
        XCTAssertEqual(restored.pinnedMarket, .xnas)
        XCTAssertEqual(restored.watchlist, remoteSaved.watchlist)

        // Equal revision conflict union-merges watchlists without deleting either device's items
        var phone = UserConfig(
            revision: 4,
            originDevice: "iPhone",
            updatedAt: Date(timeIntervalSince1970: 1000),
            watchlist: [InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "AAPL")]
        )
        phone.showSeconds = true
        let watch = UserConfig(
            revision: 4,
            originDevice: "Watch",
            updatedAt: Date(timeIntervalSince1970: 1200),
            watchlist: [InstrumentID(venueMIC: "XHKG", type: .stock, symbol: "0700.HK")]
        )
        let merged = ConfigMerger.merge(local: phone, remote: watch)
        XCTAssertEqual(merged.revision, 5)
        XCTAssertEqual(merged.watchlist.count, 2)
        XCTAssertTrue(merged.watchlist.contains(InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "AAPL")))
        XCTAssertTrue(merged.watchlist.contains(InstrumentID(venueMIC: "XHKG", type: .stock, symbol: "0700.HK")))
    }

    // MARK: - DeepLinkRoute

    func testDeepLinkParsingAndInvalidPathFallback() {
        XCTAssertEqual(DeepLinkRoute.parse("marketwrist://home"), .home)
        XCTAssertEqual(DeepLinkRoute.parse("marketwrist://watchlist"), .watchlist)
        XCTAssertEqual(DeepLinkRoute.parse("marketwrist://settings"), .settings)
        XCTAssertEqual(DeepLinkRoute.parse("marketwrist://market/xnas"), .market(.xnas))
        XCTAssertEqual(
            DeepLinkRoute.parse("marketwrist://instrument/XNAS:STOCK:AAPL"),
            .instrument(InstrumentID(venueMIC: "XNAS", type: .stock, symbol: "AAPL"))
        )

        // Malformed or unknown routes must safely fall back to .home
        XCTAssertEqual(DeepLinkRoute.parse("marketwrist://market/UNKNOWN_MIC"), .home)
        XCTAssertEqual(DeepLinkRoute.parse("marketwrist://instrument/INVALID"), .home)
        XCTAssertEqual(DeepLinkRoute.parse("https://evil.example/market/XNAS"), .home)
        XCTAssertEqual(DeepLinkRoute.parse("not a url"), .home)
    }

    // MARK: - T20: Polling Backoff, Background Cancellation, Container Fallback, Sanitized Logs & Reminders

    func testT20_AdaptivePollingBackoffLowPowerAndBackgroundCancel() async {
        let controller = AdaptivePollingController(
            policy: PollingPolicy(normalInterval: 20, lowPowerOrLowDataInterval: 60),
            clock: FixedClock(now: Date(timeIntervalSince1970: 1_796_650_000))
        )

        let normalDelay = await controller.nextDelay(anyMarketActive: true)
        XCTAssertEqual(normalDelay, 20)

        await controller.setLowPowerMode(true)
        let lowPowerDelay = await controller.nextDelay(anyMarketActive: true)
        XCTAssertEqual(lowPowerDelay, 60)

        await controller.setLowPowerMode(false)
        await controller.setLowDataMode(true)
        let lowDataDelay = await controller.nextDelay(anyMarketActive: true)
        XCTAssertEqual(lowDataDelay, 60)
        await controller.setLowDataMode(false)

        // Backoff progression: 30 -> 60 -> 120 -> 300 -> 300
        await controller.recordFailure()
        let f1 = await controller.nextDelay()
        XCTAssertEqual(f1, 30)
        await controller.recordFailure()
        let f2 = await controller.nextDelay()
        XCTAssertEqual(f2, 60)
        await controller.recordFailure()
        let f3 = await controller.nextDelay()
        XCTAssertEqual(f3, 120)
        await controller.recordFailure(retryAfterSeconds: 420)
        let f4 = await controller.nextDelay()
        XCTAssertEqual(f4, 420)

        await controller.recordSuccess()
        let resetDelay = await controller.nextDelay()
        XCTAssertEqual(resetDelay, 20)

        // Background transition immediately cancels polling task
        await controller.startPolling {
            .success(anyMarketActive: true)
        }
        let activeBefore = await controller.hasActivePollingTask
        XCTAssertTrue(activeBefore)
        await controller.enterBackground()
        let activeAfter = await controller.hasActivePollingTask
        XCTAssertFalse(activeAfter)
    }

    func testSharedContainerFallbackAndSecretStore() throws {
        let resolved = SharedContainerResolver.resolveContainer(
            appGroupID: "",
            fallbackRootDirectory: tempDir
        )
        XCTAssertFalse(resolved.isAppGroup)
        XCTAssertTrue(FileManager.default.fileExists(atPath: resolved.url.path))

        XCTAssertEqual(
            SharedContainerResolver.derivedCompanionAppGroupID(from: "com.marketwrist.app.TEAM123"),
            "group.com.marketwrist.app.TEAM123"
        )
        XCTAssertEqual(
            SharedContainerResolver.derivedCompanionAppGroupID(from: "com.marketwrist.app.TEAM123.watchkitapp"),
            "group.com.marketwrist.app.TEAM123"
        )
        XCTAssertEqual(
            SharedContainerResolver.derivedCompanionAppGroupID(from: "com.marketwrist.app.TEAM123.watchkitapp.widgets"),
            "group.com.marketwrist.app.TEAM123"
        )
        XCTAssertNil(SharedContainerResolver.derivedCompanionAppGroupID(from: "com.apple.dt.xctest.tool"))

        let store = InMemorySecretStore()
        try store.save("td-key-123", for: .twelveDataAPIKey)
        XCTAssertEqual(try store.load(for: .twelveDataAPIKey), "td-key-123")
        try store.delete(for: .twelveDataAPIKey)
        XCTAssertNil(try store.load(for: .twelveDataAPIKey))
    }

    func testDiagnosticLoggerRedactsSecretsAndExportsCleanFile() throws {
        let logger = DiagnosticLogger(directory: tempDir, clock: FixedClock(now: Date(timeIntervalSince1970: 1_796_650_000)))
        logger.info(
            category: "Network",
            "Request failed Authorization: Bearer super_secret_token_abc123 user=alice@example.com url=https://api.example/q?apikey=secret999 udid=00008120-001A2B3C4D5E6F78 hex=0123456789abcdef0123456789abcdef"
        )
        let exported = logger.exportSanitizedText()
        XCTAssertFalse(exported.contains("super_secret_token_abc123"))
        XCTAssertFalse(exported.contains("alice@example.com"))
        XCTAssertFalse(exported.contains("secret999"))
        XCTAssertFalse(exported.contains("00008120-001A2B3C4D5E6F78"))
        XCTAssertFalse(exported.contains("0123456789abcdef0123456789abcdef"))
        XCTAssertTrue(exported.contains("[REDACTED]"))
        XCTAssertTrue(exported.contains("[REDACTED_EMAIL]"))

        let fileURL = try logger.exportSanitizedFile(to: tempDir)
        let diskText = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertEqual(diskText, exported)
    }

    func testT20_ReminderSchedulerNeverRequestsWhenDisabledAndCapsAt48() async throws {
        let mockClient = MockReminderClient(authState: .notDetermined)
        let scheduler = MarketReminderScheduler(client: mockClient)
        let repo = CalendarRepository(cacheDirectory: tempDir)
        let engine = SessionEngine(repository: repo)

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let now = try XCTUnwrap(formatter.date(from: "2026-12-07T00:00:00Z"))

        // Default config has remindersEnabled == false: must clear pending and NOT request authorization
        var config = UserConfig.default
        config.reminderRules = MarketID.allCases.map {
            ReminderRule(marketId: $0, minutesBeforeOpen: 15, notifyOnOpen: true, notifyOnClose: true, enabled: true)
        }
        let disabledResult = try await scheduler.syncReminders(config: config, engine: engine, now: now)
        XCTAssertTrue(disabledResult.isEmpty)
        let reqCount = await mockClient.requestAuthCount
        let removeCount = await mockClient.removeCount
        XCTAssertEqual(reqCount, 0)
        XCTAssertEqual(removeCount, 1)

        // When enabled and authorized, schedules strictly from SessionEngine and caps at 48
        await mockClient.setAuthState(.authorized)
        config.remindersEnabled = true
        let enabledResult = try await scheduler.syncReminders(config: config, engine: engine, now: now)
        XCTAssertFalse(enabledResult.isEmpty)
        XCTAssertLessThanOrEqual(enabledResult.count, MarketReminderScheduler.maxScheduledNotifications)
        XCTAssertEqual(enabledResult.count, 48)
        let scheduled = await mockClient.scheduledReminders
        XCTAssertEqual(scheduled.count, 48)
        XCTAssertTrue(scheduled.allSatisfy { $0.fireDate > now })
    }

    func testSystemReminderTriggerDateComponentsPreserveGMTTimeZone() throws {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let fireDate = try XCTUnwrap(formatter.date(from: "2026-12-08T14:30:00Z"))

        let comps = SystemReminderNotificationClient.triggerDateComponents(for: fireDate)
        XCTAssertEqual(comps.timeZone?.secondsFromGMT(for: fireDate), 0)
        XCTAssertEqual(comps.year, 2026)
        XCTAssertEqual(comps.month, 12)
        XCTAssertEqual(comps.day, 8)
        XCTAssertEqual(comps.hour, 14)
        XCTAssertEqual(comps.minute, 30)
        XCTAssertEqual(comps.second, 0)

        var localCalendar = Calendar(identifier: .gregorian)
        localCalendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let reconstructed = try XCTUnwrap(localCalendar.date(from: comps))
        XCTAssertEqual(reconstructed.timeIntervalSince1970, fireDate.timeIntervalSince1970, accuracy: 1.0)
    }
}

private actor MockReminderClient: ReminderNotificationClient {
    var authState: ReminderAuthorizationState
    var requestAuthCount = 0
    var removeCount = 0
    var scheduledReminders: [PlannedReminder] = []

    init(authState: ReminderAuthorizationState) {
        self.authState = authState
    }

    func setAuthState(_ state: ReminderAuthorizationState) {
        self.authState = state
    }

    func authorizationState() async -> ReminderAuthorizationState {
        authState
    }

    func requestAuthorization() async throws -> Bool {
        requestAuthCount += 1
        return authState == .authorized
    }

    func removeAllPendingMarketReminders() async {
        removeCount += 1
        scheduledReminders = []
    }

    func schedule(_ reminders: [PlannedReminder]) async throws {
        scheduledReminders = reminders
    }
}
