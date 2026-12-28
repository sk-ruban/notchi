import XCTest
@testable import notchi

@MainActor
final class UsageHeadsUpServiceTests: XCTestCase {
    private static let now = Date(timeIntervalSince1970: 1_796_628_615)
    private static let hour: TimeInterval = 3600
    private static let reset = now + 2 * hour
    private static let stayOpen = Duration.seconds(600)

    private var defaults: UserDefaults!
    private let suiteName = "UsageHeadsUpServiceTests"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeService(now: Date = now, displayDuration: Duration = stayOpen) -> UsageHeadsUpService {
        UsageHeadsUpService(userDefaults: defaults, now: { now }, displayDuration: displayDuration)
    }

    private func limit(_ kind: UsageLimit.Kind = .session, used: Double, reset: Date? = reset) -> UsageLimit {
        UsageLimit(provider: .claude, kind: kind, usage: QuotaPeriod(utilization: used, resetDate: reset))
    }

    func testWarnsAtTwentyPercentLeft() {
        let service = makeService()
        service.update(limits: [limit(used: 80)], canPresent: true)
        XCTAssertEqual(service.current, limit(used: 80))
    }

    func testStaysQuietAboveTwentyPercentLeft() {
        let service = makeService()
        service.update(limits: [limit(used: 79)], canPresent: true)
        XCTAssertNil(service.current)
    }

    func testStaysQuietWhenJustUnderEightyPercentIsUsed() {
        let service = makeService()
        service.update(limits: [limit(used: 79.6)], canPresent: true)
        XCTAssertNil(service.current)
    }

    func testWarnsWhenLessThanHalfAPercentIsLeft() {
        let service = makeService()
        service.update(limits: [limit(used: 99.6)], canPresent: true)
        XCTAssertEqual(service.current?.percentLeft, 1)
    }

    func testStaysQuietOnceTheLimitIsUsedUp() {
        let service = makeService()
        service.update(limits: [limit(used: 100)], canPresent: true)
        XCTAssertNil(service.current)
    }

    func testStaysQuietAfterTheResetTimeHasPassed() {
        let service = makeService()
        service.update(limits: [limit(used: 90, reset: Self.now - 1)], canPresent: true)
        XCTAssertNil(service.current)
    }

    func testDoesNotRepeatForTheSameResetAfterRelaunch() {
        makeService().update(limits: [limit(used: 80)], canPresent: true)

        let relaunched = makeService()
        relaunched.update(limits: [limit(used: 90, reset: Self.reset + 5)], canPresent: true)

        XCTAssertNil(relaunched.current)
    }

    func testWarnsAgainAfterTheLimitResets() {
        makeService().update(limits: [limit(used: 80)], canPresent: true)

        let nextReset = Self.reset + 5 * Self.hour
        let service = makeService(now: Self.reset + Self.hour)
        service.update(limits: [limit(used: 85, reset: nextReset)], canPresent: true)

        XCTAssertEqual(service.current, limit(used: 85, reset: nextReset))
    }

    func testWarningWaitsUntilTheNotchCanShowIt() {
        let service = makeService()
        service.update(limits: [limit(used: 80)], canPresent: false)
        XCTAssertNil(service.current)

        service.update(limits: [limit(used: 80)], canPresent: true)

        XCTAssertEqual(service.current, limit(used: 80))
    }

    func testOpeningTheNotchEndsTheWarning() {
        let service = makeService()
        service.update(limits: [limit(used: 80)], canPresent: true)

        service.update(limits: [limit(used: 80)], canPresent: false)

        XCTAssertNil(service.current)
    }

    func testEachLimitGetsItsOwnWarning() {
        let limits = [limit(.session, used: 80), limit(.weekly, used: 95)]
        let service = makeService()
        service.update(limits: limits, canPresent: true)

        service.update(limits: limits, canPresent: false)
        service.update(limits: limits, canPresent: true)

        XCTAssertEqual(service.current, limits[1])
    }

    func testWarningClosesByItself() async throws {
        let service = makeService(displayDuration: .milliseconds(10))
        service.update(limits: [limit(used: 80)], canPresent: true)
        XCTAssertNotNil(service.current)

        let deadline = ContinuousClock.now + .seconds(60)
        while service.current != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertNil(service.current)
    }

    func testStaysQuietWhenTurnedOff() {
        defaults.set(false, forKey: AppSettings.isUsageHeadsUpEnabledKey)
        let service = makeService()
        service.update(limits: [limit(used: 80)], canPresent: true)
        XCTAssertNil(service.current)
    }
}

@MainActor
final class WatchedUsageLimitsTests: XCTestCase {
    private static let session = QuotaPeriod(utilization: 10, resetsAt: "2026-12-07T12:00:00Z")
    private static let weekly = QuotaPeriod(utilization: 20, resetsAt: "2026-12-12T12:00:00Z")
    private static let model = QuotaPeriod(utilization: 30, resetsAt: "2026-12-12T12:00:00Z")

    private func claudeUsage() -> ClaudeUsageService {
        let usage = ClaudeUsageService()
        usage.currentUsage = Self.session
        usage.currentWeeklyUsage = Self.weekly
        usage.currentModelUsage = Self.model
        usage.currentModelUsageName = "Fable"
        return usage
    }

    private func watch(
        claude: [NotchContentView.ClaudeUsageOwner] = [], codex: CodexUsageService = CodexUsageService()
    ) -> [UsageLimit] {
        NotchContentView.watchedUsageLimits(claude: claude, codex: codex, devin: DevinUsageService(readUsage: { _ in nil }))
    }

    func testClaudeWatchesSessionWeeklyAndModelLimits() {
        XCTAssertEqual(watch(claude: [.init(usage: claudeUsage())]), [
            UsageLimit(provider: .claude, kind: .session, usage: Self.session),
            UsageLimit(provider: .claude, kind: .weekly, usage: Self.weekly),
            UsageLimit(provider: .claude, kind: .weeklyModel("Fable"), usage: Self.model),
        ])
    }

    func testStaleClaudeUsageIsNotWatched() {
        let usage = claudeUsage()
        usage.isUsageStale = true
        XCTAssertEqual(watch(claude: [.init(usage: usage)]), [])
    }

    func testStaleCodexUsageIsNotWatched() {
        let codex = CodexUsageService()
        codex.currentUsage = Self.session
        codex.isUsageStale = true
        XCTAssertEqual(watch(codex: codex), [])
    }

    func testLimitsNameTheirProviderOnlyWhenSeveralAreWatched() {
        let codex = CodexUsageService()
        codex.currentUsage = Self.session
        XCTAssertEqual(watch(codex: codex).map(\.ownerName), [nil])
        XCTAssertEqual(
            watch(claude: [.init(accountId: "work", name: "Work", usage: claudeUsage())], codex: codex).map(\.ownerName),
            ["Claude Work", "Claude Work", "Claude Work", "Codex"]
        )
    }

    func testRingShowsTheWarnedLimitInsteadOfItsUsualOne() {
        let codexWeekly = UsageLimit(provider: .codex, kind: .weekly, usage: QuotaPeriod(utilization: 85, resetDate: nil))
        XCTAssertEqual(NotchContentView.ringContent(headsUp: codexWeekly, usual: .percentage(10)), .percentage(85))
    }

    func testRingShowsItsUsualLimitWithoutAWarning() {
        XCTAssertEqual(NotchContentView.ringContent(headsUp: nil, usual: .percentage(10)), .percentage(10))
    }

    func testTheSameLimitOnTwoAccountsHasTwoIds() {
        let ids = watch(claude: [
            .init(accountId: "home", name: "Home", usage: claudeUsage()),
            .init(accountId: "work", name: "Work", usage: claudeUsage()),
        ]).map(\.id)
        XCTAssertEqual(Set(ids).count, 6)
    }
}
