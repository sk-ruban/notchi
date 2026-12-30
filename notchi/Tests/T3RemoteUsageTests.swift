import SwiftUI
import XCTest
@testable import notchi

@MainActor
final class T3RemoteUsageTests: XCTestCase {
    private static let localKey = "/Users/me/.claude"
    private static let workSignIn = ClaudeSignIn(email: "me@work.example", organizationId: "org-work")
    private static let machineName = "Mac mini"
    private nonisolated static let today = DailyCostReport.dayKey(Date(), calendar: .current)
    private static let patience: Duration = .seconds(10)

    private var signIns: [String: ClaudeSignIn] = [:]
    private var localCostRefreshes = 0
    private var folder: URL!

    override func setUp() async throws {
        try await super.setUp()
        signIns = [:]
        localCostRefreshes = 0
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("T3RemoteUsageTests-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    // MARK: - Spend

    func testSpendOfASharedAccountIsAddedToThisMacsAndCountedAnew() async {
        let expectedBuckets = Self.spentToday(dollars: 2)
        signIns = [Self.localKey: Self.workSignIn]
        let (usage, spendStore) = await makeUsage()
        await usage.update([Self.workAgent()])
        localCostRefreshes = 0

        await usage.record(T3RemoteSpend(buckets: [Self.workFolder: Self.spentToday(dollars: 2)]))

        XCTAssertEqual(spendStore.claudeBuckets(sharedWithLocalAccount: Self.localKey), expectedBuckets)
        XCTAssertEqual(localCostRefreshes, 1)
    }

    func testAnswerWithNothingNewDoesNotCountEverythingAnew() async {
        let (usage, _) = await makeUsage()
        await usage.update([Self.workAgent()])
        await usage.record(T3RemoteSpend(buckets: [Self.workFolder: Self.spentToday(dollars: 2)]))
        localCostRefreshes = 0

        await usage.record(T3RemoteSpend(buckets: [Self.workFolder: Self.spentToday(dollars: 2)]))

        XCTAssertEqual(localCostRefreshes, 0)
    }

    func testAccountOnlyTheOtherMacUsesHasItsOwnCosts() async throws {
        let (usage, _) = await makeUsage()
        await usage.update([Self.workAgent()])

        await usage.record(T3RemoteSpend(buckets: [Self.workFolder: Self.spentToday(dollars: 2)]))

        let store = try XCTUnwrap(usage.costStore(for: usage.claudeAccounts[0]))
        try await waitUntil { store.report(over: .month)?.windowCostUSD == 2 }
    }

    func testSpendInAFolderNoAgentNamesStillHasAnAccount() async {
        let expectedAccounts = [
            T3RemoteClaudeAccount(agentIds: ["claudeAgent"], name: "Claude Work", folders: [Self.workFolder.path]),
            T3RemoteClaudeAccount(agentIds: [], folders: ["/Volumes/Shared/sessions"]),
        ]
        let (usage, _) = await makeUsage()
        await usage.update([Self.workAgent()])

        await usage.record(T3RemoteSpend(buckets: [
            Self.workFolder: Self.spentToday(dollars: 2),
            .init(provider: .claude, path: "/Volumes/Shared/sessions"): Self.spentToday(dollars: 3),
        ]))

        XCTAssertEqual(usage.claudeAccounts, expectedAccounts)
    }

    func testAccountGoesAwayWithTheLastAgent() async {
        let (usage, _) = await makeUsage()
        await usage.update([Self.workAgent()])

        await usage.update([])

        XCTAssertEqual(usage.claudeAccounts, [])
    }

    func testSpendStillHasAnAccountWhenT3CodeListsNoAgents() async {
        let expectedAccounts = [T3RemoteClaudeAccount(agentIds: [], folders: [Self.workFolder.path])]
        let (usage, _) = await makeUsage()
        await usage.update([])

        await usage.record(T3RemoteSpend(buckets: [Self.workFolder: Self.spentToday(dollars: 2)]))

        XCTAssertEqual(usage.claudeAccounts, expectedAccounts)
    }

    func testAccountsAreKnownBeforeTheOtherMacIsReached() async {
        let (usage, spendStore) = await makeUsage()
        await usage.update([Self.workAgent()])
        let expectedAccounts = usage.claudeAccounts

        let relaunched = T3RemoteUsage(spendStore: spendStore, readSignIns: { [:] }, refreshLocalCosts: {})
        await relaunched.open(owner: "env-mini")

        XCTAssertEqual(relaunched.claudeAccounts, expectedAccounts)
    }

    func testAccountIsMatchedOnceThisMacSignsInToIt() async {
        let (usage, _) = await makeUsage()
        await usage.update([Self.workAgent()])
        XCTAssertEqual(usage.claudeAccounts.map(\.localAccountKey), [nil], "precondition: not signed in here yet")

        signIns = [Self.localKey: Self.workSignIn]
        await usage.localAccountsDidChange()

        XCTAssertEqual(usage.claudeAccounts.map(\.localAccountKey), [Self.localKey])
    }

    func testAccountsAreToldApartByWhatTheirSpendStillNeeds() async {
        let (usage, _) = await makeUsage()
        await usage.update([
            Self.workAgent(),
            T3RemoteAgent(instanceId: "claudeAgent_new", driver: "claudeAgent", enabled: true),
            T3RemoteAgent(instanceId: "claudeAgent_private", driver: "claudeAgent", enabled: true),
        ])

        await usage.record(T3RemoteSpend(buckets: [Self.workFolder: [:]], undecidedAgentIds: ["claudeAgent_new"]))

        XCTAssertEqual(usage.claudeAccounts.map { usage.spendRequirement(of: $0) }, [nil, .showInUsage, nil])
    }

    func testAccountNeedsShowInUsageWhileOneOfItsFoldersIsNotCounted() async {
        let secondFolder = T3RemoteAgent.Continuation(groupKey: "claude:home:/Users/me/.claude-second")
        var second = Self.workAgent("claudeAgent_second")
        second.continuation = secondFolder
        let (usage, _) = await makeUsage()
        await usage.update([Self.workAgent(), second])
        XCTAssertEqual(usage.claudeAccounts.count, 1, "precondition: both are signed in to the same account")

        await usage.record(T3RemoteSpend(buckets: [Self.workFolder: [:]], undecidedAgentIds: ["claudeAgent_second"]))

        XCTAssertEqual(usage.claudeAccounts.map { usage.spendRequirement(of: $0) }, [.showInUsage])
    }

    func testAgentWhoseFolderIsCountedForAnotherNeedsNothing() async {
        let (usage, _) = await makeUsage()
        await usage.update([Self.workAgent(), Self.workAgent("claudeAgent_fast")])

        await usage.record(T3RemoteSpend(buckets: [Self.workFolder: [:]], undecidedAgentIds: ["claudeAgent_fast"]))

        XCTAssertEqual(usage.claudeAccounts.map { usage.spendRequirement(of: $0) }, [nil])
    }

    func testCodexNeedsShowInUsageWhileOneOfItsFoldersIsNotCounted() async {
        let codexFolder = T3RemoteSpend.Folder(provider: .codex, path: "/Users/me/.codex")
        let agents = ["codex": "/Users/me/.codex", "codex_second": "/Users/me/.codex-second"].sorted { $0.key < $1.key }.map { id, home in
            T3RemoteAgent(
                instanceId: id, driver: "codex", enabled: true, usageLimits: Self.limits(percent: 10),
                continuation: .init(groupKey: "codex:home:\(home)")
            )
        }
        let (usage, _) = await makeUsage()
        await usage.update(agents)

        await usage.record(T3RemoteSpend(buckets: [codexFolder: [:]], undecidedAgentIds: ["codex_second"]))

        XCTAssertEqual(usage.codexSpendRequirement, .showInUsage)
    }

    func testSignInThatMayNotReadSpendNeedsPairingAgain() async {
        let (usage, _) = await makeUsage()
        await usage.update([Self.workAgent(), T3RemoteAgent(instanceId: "codex", driver: "codex", enabled: true)])

        usage.canReadSpend = false

        XCTAssertEqual(usage.claudeAccounts.map { usage.spendRequirement(of: $0) }, [.pairAgain])
        XCTAssertEqual(usage.codexSpendRequirement, .pairAgain)
    }

    // MARK: - Limits

    func testLimitsOfAnAccountAreTheNewestItsAgentsRead() async {
        let expectedLimits = T3RemoteAgent.Limits(checkedAt: "2026-12-30T06:30:00.000Z", windows: [.init(label: "Session", usedPercent: 40)])
        let (usage, _) = await makeUsage()

        await usage.update([
            Self.workAgent("claudeAgent", limits: .init(checkedAt: "2026-12-30T06:00:00.000Z", windows: [.init(label: "Session", usedPercent: 10)])),
            Self.workAgent("claudeAgent_fast", limits: expectedLimits),
            // One that couldn't read them.
            Self.workAgent("claudeAgent_new", limits: .init(checkedAt: "2026-12-30T06:45:00.000Z", windows: [])),
        ])

        XCTAssertEqual(usage.limits(of: usage.claudeAccounts[0]), expectedLimits)
    }

    func testCodexLimitsStayThoseOfOneAgent() async {
        let expectedLimits = T3RemoteAgent.Limits(checkedAt: "2026-12-30T06:00:00.000Z", windows: [.init(label: "Session", usedPercent: 10)])
        let (usage, _) = await makeUsage()

        await usage.update([
            T3RemoteAgent(instanceId: "codex", driver: "codex", enabled: true, usageLimits: expectedLimits),
            T3RemoteAgent(instanceId: "codex_second", driver: "codex", enabled: true, usageLimits: Self.limits(percent: 80)),
        ])

        XCTAssertEqual(usage.codexLimits, expectedLimits)
    }

    func testLimitsAreShownUnderNotchisNames() {
        let limits = T3RemoteAgent.Limits(checkedAt: Self.timestamp(minutesAgo: 1), windows: [
            .init(label: "Session", usedPercent: 34), .init(label: "Weekly", usedPercent: 40),
            .init(label: "Fable", usedPercent: 2), .init(label: "Monthly spend", usedPercent: 62.78),
        ])

        let periods = limits.periods(isConnected: true)

        XCTAssertEqual(periods.map(\.title), ["Session", "Weekly", "Fable", "Extra usage"])
        XCTAssertEqual(periods.map(\.percentUsed), [34, 40, 2, 63])
    }

    func testLimitThatHasResetSinceItWasReadIsStale() {
        let limits = T3RemoteAgent.Limits(checkedAt: Self.timestamp(minutesAgo: 2), windows: [
            .init(label: "Session", usedPercent: 100, resetsAt: Self.timestamp(minutesAgo: 1)),
            .init(label: "Weekly", usedPercent: 40, resetsAt: Self.timestamp(minutesAgo: -600)),
        ])

        XCTAssertEqual(limits.periods(isConnected: true).map(\.isStale), [true, false])
    }

    func testLimitsAreStaleOnceTheyAreOldOrTheOtherMacIsAway() {
        let current = T3RemoteAgent.Limits(checkedAt: Self.timestamp(minutesAgo: 14), windows: [.init(label: "Session", usedPercent: 34)])
        let old = T3RemoteAgent.Limits(checkedAt: Self.timestamp(minutesAgo: 16), windows: [.init(label: "Session", usedPercent: 34)])

        XCTAssertEqual(current.periods(isConnected: true).map(\.isStale), [false])
        XCTAssertEqual(old.periods(isConnected: true).map(\.isStale), [true])
        XCTAssertEqual(current.periods(isConnected: false).map(\.isStale), [true])
    }

    // MARK: - Usage page

    func testPageAddsTheOtherMacsLimitsToTheAccountItShares() async throws {
        signIns = [Self.localKey: Self.workSignIn]
        let service = try await makeService(agents: [Self.workAgent(limits: Self.limits(percent: 34))])

        let accounts = UsageDetailView.accounts([account(Self.localKey)], colors: [.orange], fallback: account("default"), with: service)

        XCTAssertEqual(accounts.map(\.id), [Self.localKey])
        XCTAssertEqual(accounts[0].otherMacShare?.periods.map(\.percentUsed), [34])
    }

    func testPageListsTheOtherMacsOwnAccountsInAColorThatIsFree() async throws {
        let service = try await makeService(agents: [Self.workAgent(limits: Self.limits(percent: 34))])

        let accounts = UsageDetailView.accounts([account("Personal")], colors: [.orange, .blue], fallback: account("default"), with: service)

        XCTAssertEqual(accounts.map(\.name), ["Personal", "Claude Work"])
        XCTAssertEqual(accounts[1].color, ClaudeAccountColor.green.color)
    }

    func testPageLeavesOutAnAccountThatHasNeitherLimitsNorSpend() async throws {
        let service = try await makeService(agents: [Self.workAgent()])

        let accounts = UsageDetailView.accounts([account("Personal")], colors: [.orange], fallback: account("default"), with: service)

        XCTAssertEqual(accounts.map(\.name), ["Personal"])
    }

    func testPageNamesAnAccountWithoutANameAfterItsMac() async throws {
        let service = try await makeService(agents: [Self.workAgent(name: nil, limits: Self.limits(percent: 34))])

        let accounts = UsageDetailView.accounts([account("Personal")], colors: [.orange], fallback: account("default"), with: service)

        XCTAssertEqual(accounts.map(\.name), ["Personal", Self.machineName])
    }

    func testPageKeepsThisMacsDefaultAccountBesideTheOtherMacsWhenNoneRunsNotchi() async throws {
        let service = try await makeService(agents: [Self.workAgent(limits: Self.limits(percent: 34))])

        let accounts = UsageDetailView.accounts([], colors: [.orange], fallback: account("default", sessionPercent: 3), with: service)

        XCTAssertEqual(accounts.map(\.name), ["default", "Claude Work"])
    }

    // MARK: - Helpers

    private static let workFolder = T3RemoteSpend.Folder(provider: .claude, path: "/Users/me/.claude")

    private static func workAgent(_ id: String = "claudeAgent", name: String? = "Claude Work", limits: T3RemoteAgent.Limits? = nil) -> T3RemoteAgent {
        T3RemoteAgent(
            instanceId: id,
            driver: "claudeAgent",
            enabled: true,
            displayName: name,
            auth: .init(email: "me@work.example", workspaceId: "org-work"),
            usageLimits: limits,
            continuation: .init(groupKey: "claude:home:/Users/me/.claude")
        )
    }

    private static func limits(percent: Double) -> T3RemoteAgent.Limits {
        .init(checkedAt: timestamp(minutesAgo: 1), windows: [.init(label: "Session", usedPercent: percent)])
    }

    private static func timestamp(minutesAgo minutes: Double) -> String {
        ISO8601Timestamps.fractional.string(from: Date().addingTimeInterval(-minutes * 60))
    }

    private static func spentToday(dollars: Int) -> DayModelBuckets {
        [today: ["claude-opus-5-6": ModelTokenTotals(input: 10, costNanos: dollars * 1_000_000_000, requestCount: 1, pricedCount: 1)]]
    }

    private func account(_ name: String, sessionPercent: Double? = nil) -> UsageDetailView.ClaudeAccountUsage {
        let usage = ClaudeUsageService()
        usage.currentUsage = sessionPercent.map { QuotaPeriod(utilization: $0, resetDate: nil) }
        return UsageDetailView.ClaudeAccountUsage(id: name, name: name, color: .orange, usage: usage)
    }

    private func makeUsage() async -> (T3RemoteUsage, T3RemoteSpendStore) {
        let spendStore = T3RemoteSpendStore(url: folder.appendingPathComponent("t3-code.json"))
        let usage = T3RemoteUsage(
            spendStore: spendStore,
            readSignIns: { [weak self] in self?.signIns ?? [:] },
            refreshLocalCosts: { [weak self] in self?.localCostRefreshes += 1 }
        )
        await usage.open(owner: "env-mini")
        return (usage, spendStore)
    }

    /// A service paired with a Mac that can't be reached, which has already told it about these agents.
    private func makeService(agents: [T3RemoteAgent]) async throws -> T3RemoteService {
        let (usage, _) = await makeUsage()
        let pairing = T3RemotePairing(
            address: URL(fileURLWithPath: "/"),
            environmentId: "env-mini",
            machineName: Self.machineName,
            deviceKey: T3DeviceKey().rawRepresentation,
            token: "token-1"
        )
        let service = T3RemoteService(
            api: T3RemoteAPI(fetch: { _ in throw T3RemoteError.connectionLost }),
            readPairing: { pairing },
            savePairing: { _ in true },
            usage: usage,
            handleEvent: { _ in },
            retryDelays: [.seconds(60)]
        )
        addTeardownBlock { await service.stop() }
        service.start()
        try await waitUntil { service.status == .unreachable }
        await usage.update(agents)
        return service
    }

    private func waitUntil(_ condition: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + Self.patience
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("Timed out", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
