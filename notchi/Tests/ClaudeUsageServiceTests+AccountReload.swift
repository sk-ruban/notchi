import Foundation
import XCTest
@testable import notchi

private let waitForClaudeCodeMessage = "Open Claude Code in a terminal to refresh usage"

/// One Claude Code login replacing another in the same config dir: the token Claude Code holds,
/// the token notchi cached, and a usage API that answers each token with its own account's usage.
final class LoginSwitchStub {
    static let oldToken = "old-account-token"
    static let newToken = "new-account-token"
    static let oldAccountUsage = 13
    static let newAccountUsage = 64

    var claudeCodeToken: String? = LoginSwitchStub.oldToken
    var cachedToken: String?
    private(set) var requestTokens: [String] = []

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    /// Notes which token asked, and returns the usage of the account that token belongs to.
    func usage(answering request: URLRequest) -> Int {
        let token = request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: "") ?? ""
        requestTokens.append(token)
        return token == Self.newToken ? Self.newAccountUsage : Self.oldAccountUsage
    }
}

extension ClaudeUsageServiceTests {
    private static let reloadSettleYields = 20
    private static let oneHeldCredentialRead = 1
    private static let twoHeldCredentialReads = 2
    private static let selfHealInterval: TimeInterval = 300

    private func settleReload() async {
        for _ in 0..<Self.reloadSettleYields { await Task.yield() }
    }

    private func makeLoginSwitchDependencies(
        login: LoginSwitchStub,
        scheduler: PollSchedulerSpy = PollSchedulerSpy()
    ) -> ClaudeUsageServiceDependencies {
        makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getCachedOAuthToken: { login.cachedToken },
            getOAuthCredentials: { _ in
                login.claudeCodeToken.map { self.makeCredentials(accessToken: $0, scopes: ["user:profile"]) }
            },
            cacheOAuthToken: { login.cachedToken = $0 },
            clearCachedOAuthToken: { login.cachedToken = nil },
            fetchUsage: { request in
                (self.makeSuccessPayload(utilization: Double(login.usage(answering: request))), self.makeResponse(statusCode: 200))
            }
        )
    }

    /// A service polling the old account, with Claude Code since logged into the new one.
    private func makeServiceAfterLoginSwitch(
        login: LoginSwitchStub,
        scheduler: PollSchedulerSpy = PollSchedulerSpy()
    ) async -> ClaudeUsageService {
        let service = ClaudeUsageService(dependencies: makeLoginSwitchDependencies(login: login, scheduler: scheduler))
        service.startPolling()
        await settleReload()
        login.claudeCodeToken = LoginSwitchStub.newToken
        return service
    }

    func testReloadShowsTheUsageOfTheAccountClaudeCodeIsLoggedIntoNow() async {
        let service = await makeServiceAfterLoginSwitch(login: LoginSwitchStub())

        service.reloadAccount()
        await settleReload()

        XCTAssertEqual(service.currentUsage?.usagePercentage, LoginSwitchStub.newAccountUsage)
    }

    func testReloadReplacesTheCachedTokenWithTheNewLogins() async {
        let login = LoginSwitchStub()
        let service = await makeServiceAfterLoginSwitch(login: login)

        service.reloadAccount()
        await settleReload()

        XCTAssertEqual(login.cachedToken, LoginSwitchStub.newToken)
    }

    func testPollAfterAReloadUsesTheNewLogin() async {
        let login = LoginSwitchStub()
        let scheduler = PollSchedulerSpy()
        let service = await makeServiceAfterLoginSwitch(login: login, scheduler: scheduler)
        service.reloadAccount()
        await settleReload()

        scheduler.fireLast()
        await settleReload()

        XCTAssertEqual(login.requestTokens.last, LoginSwitchStub.newToken)
    }

    // A login that can't be read must not fall back to the token of the account just left.
    func testReloadForgetsTheOldTokenEvenWhenTheNewLoginCannotBeRead() async {
        let login = LoginSwitchStub()
        let service = await makeServiceAfterLoginSwitch(login: login)
        login.claudeCodeToken = nil
        let requestsBeforeReload = login.requestTokens.count

        service.reloadAccount()
        await settleReload()

        XCTAssertEqual(login.requestTokens.count, requestsBeforeReload)
    }

    func testReloadForgetsEarlierCredentialReadsBeforeReadingTheLogin() async {
        var steps: [String] = []
        let dependencies = makeDependencies(
            scheduler: PollSchedulerSpy(),
            resolveUserAgent: { "claude-code/2.1.77" },
            getOAuthCredentials: { _ in
                steps.append("read")
                return nil
            },
            forgetCredentialReads: { steps.append("forget") },
            fetchUsage: { _ in (Data(), self.makeResponse(statusCode: 200)) }
        )
        let service = ClaudeUsageService(dependencies: dependencies)

        service.reloadAccount()
        await settleReload()

        XCTAssertEqual(steps, ["forget", "read"])
    }

    // The 401 makes the service read the login a second time, on its auth-failure path.
    func testReloadNeverAllowsAKeychainPrompt() async {
        var interactionAllowed: [Bool] = []
        let dependencies = makeDependencies(
            scheduler: PollSchedulerSpy(),
            resolveUserAgent: { "claude-code/2.1.77" },
            getOAuthCredentials: { allowInteraction in
                interactionAllowed.append(allowInteraction)
                return self.makeCredentials(accessToken: LoginSwitchStub.newToken, scopes: ["user:profile"])
            },
            fetchUsage: { _ in (Data(), self.makeResponse(statusCode: 401)) }
        )
        let service = ClaudeUsageService(dependencies: dependencies)

        service.reloadAccount()
        await settleReload()

        XCTAssertEqual(Set(interactionAllowed), [false])
    }

    func testReloadClearsTheOldAccountsUsageWhileTheNewLoginLoads() async {
        let gate = CredentialReadGate()
        var dependencies = makeDependencies(
            scheduler: PollSchedulerSpy(),
            resolveUserAgent: { "claude-code/2.1.77" },
            fetchUsage: { _ in (self.makeSuccessPayload(utilization: 64), self.makeResponse(statusCode: 200)) }
        )
        dependencies.getOAuthCredentials = { _ in await gate.read() }
        let service = ClaudeUsageService(dependencies: dependencies)
        service.currentUsage = makeQuotaPeriod(utilization: 13)
        service.currentWeeklyUsage = makeQuotaPeriod(utilization: 40)
        service.currentModelUsage = makeQuotaPeriod(utilization: 22)
        service.currentExtraUsage = ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 1_200, utilization: 24)

        service.reloadAccount()
        await gate.waitForHeldReads(Self.oneHeldCredentialRead)
        let hasUsageWhileLoading = service.hasUsageData
        gate.release(returning: nil)

        XCTAssertFalse(hasUsageWhileLoading)
    }

    func testReloadShowsLoadingWhileTheNewLoginLoads() async {
        let gate = CredentialReadGate()
        var dependencies = makeDependencies(
            scheduler: PollSchedulerSpy(),
            resolveUserAgent: { "claude-code/2.1.77" },
            fetchUsage: { _ in (self.makeSuccessPayload(utilization: 64), self.makeResponse(statusCode: 200)) }
        )
        dependencies.getOAuthCredentials = { _ in await gate.read() }
        let service = ClaudeUsageService(dependencies: dependencies)

        service.reloadAccount()
        let isLoadingRightAfterThePress = service.isLoading
        await gate.waitForHeldReads(Self.oneHeldCredentialRead)
        gate.release(returning: nil)

        XCTAssertTrue(isLoadingRightAfterThePress)
    }

    func testReloadEndsLoadingOnceTheNewUsageArrives() async {
        let service = await makeServiceAfterLoginSwitch(login: LoginSwitchStub())

        service.reloadAccount()
        await settleReload()

        XCTAssertFalse(service.isLoading)
    }

    // The saved observation would otherwise be restored as the new account's extra usage.
    func testReloadDropsTheOldAccountsSavedExtraUsage() async {
        usageSettings.extraUsageObservation = ClaudeExtraUsageObservation(
            extraUsage: ExtraUsage(isEnabled: true, monthlyLimit: 5_000, usedCredits: 1_200, utilization: 24),
            lastObservedExtraUsageCredits: 1_200,
            extraUsageResetMarker: "2099-01-01T01:00:00Z",
            isUsingExtraUsage: true
        )
        let dependencies = makeDependencies(
            scheduler: PollSchedulerSpy(),
            resolveUserAgent: { "claude-code/2.1.77" },
            fetchUsage: { _ in (Data(), self.makeResponse(statusCode: 200)) }
        )
        let service = ClaudeUsageService(dependencies: dependencies)

        service.reloadAccount()
        await settleReload()

        XCTAssertFalse(service.isUsingExtraUsage)
    }

    // The old account's rate limit says nothing about the new one.
    func testReloadDuringARateLimitBackoffFetchesRightAway() async {
        let login = LoginSwitchStub()
        var dependencies = makeLoginSwitchDependencies(login: login)
        dependencies.fetchUsage = { request in
            let usage = login.usage(answering: request)
            guard usage == LoginSwitchStub.newAccountUsage else {
                return (Data(), self.makeResponse(statusCode: 429, url: request.url))
            }
            return (self.makeSuccessPayload(utilization: Double(usage)), self.makeResponse(statusCode: 200))
        }
        let service = ClaudeUsageService(dependencies: dependencies)
        await service.performFetch(with: LoginSwitchStub.oldToken, consultCredentialMetadata: false)
        login.claudeCodeToken = LoginSwitchStub.newToken

        service.reloadAccount()
        await settleReload()

        XCTAssertEqual(service.currentUsage?.usagePercentage, LoginSwitchStub.newAccountUsage)
    }

    func testReloadWithoutAReadableLoginAsksToReconnect() async {
        let login = LoginSwitchStub()
        let service = await makeServiceAfterLoginSwitch(login: login)
        login.claudeCodeToken = nil

        service.reloadAccount()
        await settleReload()

        XCTAssertEqual(service.recoveryAction, .reconnect)
    }

    // Usage was on before the press; a login that can't be read yet isn't a reason to switch it off.
    func testReloadWithoutAReadableLoginKeepsUsageOn() async {
        let login = LoginSwitchStub()
        let service = await makeServiceAfterLoginSwitch(login: login)
        login.claudeCodeToken = nil

        service.reloadAccount()
        await settleReload()

        XCTAssertTrue(usageSettings.isUsageEnabled)
    }

    func testReloadWithoutAReadableLoginRetriesOnItsOwn() async {
        let login = LoginSwitchStub()
        let scheduler = PollSchedulerSpy()
        let service = await makeServiceAfterLoginSwitch(login: login, scheduler: scheduler)
        login.claudeCodeToken = nil

        service.reloadAccount()
        await settleReload()

        XCTAssertEqual(scheduler.intervals.last, Self.selfHealInterval)
    }

    func testReloadWithAStaleStoredTokenStillAsksForATerminalSession() async {
        let now = Date(timeIntervalSince1970: 20)
        let dependencies = makeDependencies(
            scheduler: PollSchedulerSpy(),
            resolveUserAgent: { "claude-code/2.1.77" },
            getOAuthCredentials: { _ in
                self.makeCredentials(
                    accessToken: "expired-token",
                    expiresAt: Date(timeIntervalSince1970: 10),
                    scopes: ["user:profile"]
                )
            },
            now: { now },
            fetchUsage: { _ in (Data(), self.makeResponse(statusCode: 401)) }
        )
        let service = ClaudeUsageService(dependencies: dependencies)

        service.reloadAccount()
        await settleReload()

        XCTAssertEqual(service.error, waitForClaudeCodeMessage)
    }

    func testReloadIsIgnoredWhileUsageIsAlreadyLoading() async {
        var credentialReads = 0
        let dependencies = makeDependencies(
            scheduler: PollSchedulerSpy(),
            resolveUserAgent: { "claude-code/2.1.77" },
            getOAuthCredentials: { _ in
                credentialReads += 1
                return nil
            },
            fetchUsage: { _ in (Data(), self.makeResponse(statusCode: 200)) }
        )
        let service = ClaudeUsageService(dependencies: dependencies)
        service.isLoading = true

        service.reloadAccount()
        await settleReload()

        XCTAssertEqual(credentialReads, 0)
    }

    /// A poll is waiting on the old account's response when the user presses reload; the response
    /// (status `oldStatusCode`) lands only after the new login's usage is on screen.
    private func reloadWhileAnOldAccountPollIsInFlight(login: LoginSwitchStub, oldStatusCode: Int) async -> ClaudeUsageService {
        let responseGate = HeldUsageResponseGate()
        var dependencies = makeLoginSwitchDependencies(login: login)
        dependencies.fetchUsage = { request in
            let usage = login.usage(answering: request)
            guard usage == LoginSwitchStub.newAccountUsage else {
                await responseGate.hold()
                return (self.makeSuccessPayload(utilization: Double(usage)), self.makeResponse(statusCode: oldStatusCode, url: request.url))
            }
            return (self.makeSuccessPayload(utilization: Double(usage)), self.makeResponse(statusCode: 200))
        }
        let service = ClaudeUsageService(dependencies: dependencies)
        let oldAccountPoll = Task { await service.performFetch(with: LoginSwitchStub.oldToken, consultCredentialMetadata: false) }
        await responseGate.waitForHeldResponse()
        login.claudeCodeToken = LoginSwitchStub.newToken

        service.reloadAccount()
        await settleReload()
        responseGate.release()
        await oldAccountPoll.value
        await settleReload()
        return service
    }

    func testOldAccountsUsageArrivingAfterAReloadDoesNotReplaceTheNewAccountsUsage() async {
        let service = await reloadWhileAnOldAccountPollIsInFlight(login: LoginSwitchStub(), oldStatusCode: 200)

        XCTAssertEqual(service.currentUsage?.usagePercentage, LoginSwitchStub.newAccountUsage)
    }

    func testOldAccountsServerErrorArrivingAfterAReloadLeavesTheNewAccountsUsageFresh() async {
        let service = await reloadWhileAnOldAccountPollIsInFlight(login: LoginSwitchStub(), oldStatusCode: 500)

        XCTAssertFalse(service.isUsageStale)
    }

    // A credential read begun before the reload returns the old login only after the new one is cached.
    func testOldLoginReadFinishingAfterAReloadLeavesTheNewLoginCached() async {
        let login = LoginSwitchStub()
        let gate = CredentialReadGate()
        var dependencies = makeLoginSwitchDependencies(login: login)
        dependencies.getOAuthCredentials = { _ in await gate.read() }
        let service = ClaudeUsageService(dependencies: dependencies)
        service.startPolling()
        await gate.waitForHeldReads(Self.oneHeldCredentialRead)

        service.reloadAccount()
        await gate.waitForHeldReads(Self.twoHeldCredentialReads)
        gate.releaseNewest(returning: makeCredentials(accessToken: LoginSwitchStub.newToken, scopes: ["user:profile"]))
        await settleReload()
        gate.release(returning: makeCredentials(accessToken: LoginSwitchStub.oldToken, scopes: ["user:profile"]))
        await settleReload()

        XCTAssertEqual(login.cachedToken, LoginSwitchStub.newToken)
    }

    private static let freshTokenAfterRefresh = "refreshed-token"
    private static let oldLoginRefreshedToken = "old-account-refreshed-token"
    private static let expiredAt = Date(timeIntervalSince1970: 10)
    private static let afterExpiry = Date(timeIntervalSince1970: 20)

    /// A background poll whose stored token has expired, so it refreshes silently before fetching.
    private func makeExpiredOldLoginPoll(
        login: LoginSwitchStub,
        refreshedToken: String,
        refreshGate: HeldUsageResponseGate? = nil
    ) -> (ClaudeUsageService, () async -> Void) {
        var dependencies = makeLoginSwitchDependencies(login: login)
        dependencies.now = { Self.afterExpiry }
        dependencies.refreshAccessTokenSilently = {
            await refreshGate?.hold()
            return refreshedToken
        }
        let service = ClaudeUsageService(dependencies: dependencies)
        let expiredOldCredentials = makeCredentials(
            accessToken: LoginSwitchStub.oldToken,
            expiresAt: Self.expiredAt,
            scopes: ["user:profile"]
        )
        return (service, { await service.performFetch(with: LoginSwitchStub.oldToken, cachedCredentials: expiredOldCredentials) })
    }

    func testSilentRefreshCachesTheFreshToken() async {
        let login = LoginSwitchStub()
        let (_, poll) = makeExpiredOldLoginPoll(login: login, refreshedToken: Self.freshTokenAfterRefresh)

        await poll()

        XCTAssertEqual(login.cachedToken, Self.freshTokenAfterRefresh)
    }

    func testOldLoginRefreshFinishingAfterAReloadLeavesTheNewLoginCached() async {
        let login = LoginSwitchStub()
        let refreshGate = HeldUsageResponseGate()
        let (service, poll) = makeExpiredOldLoginPoll(
            login: login,
            refreshedToken: Self.oldLoginRefreshedToken,
            refreshGate: refreshGate
        )
        let oldAccountPoll = Task { await poll() }
        await refreshGate.waitForHeldResponse()
        login.claudeCodeToken = LoginSwitchStub.newToken

        service.reloadAccount()
        await settleReload()
        refreshGate.release()
        await oldAccountPoll.value
        await settleReload()

        XCTAssertEqual(login.cachedToken, LoginSwitchStub.newToken)
    }

    func testReloadingOneAccountLeavesAnotherAccountsUsageOnScreen() async {
        let reloaded = await makeServiceAfterLoginSwitch(login: LoginSwitchStub())
        let other = await makeServiceAfterLoginSwitch(login: LoginSwitchStub())

        reloaded.reloadAccount()
        await settleReload()

        XCTAssertEqual(other.currentUsage?.usagePercentage, LoginSwitchStub.oldAccountUsage)
    }
}
