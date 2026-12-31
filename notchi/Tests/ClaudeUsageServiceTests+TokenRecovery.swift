import Foundation
import XCTest
@testable import notchi

private let waitForClaudeCodeMessage = "Open Claude Code in a terminal to refresh usage"

extension ClaudeUsageServiceTests {
    func testReconnectStateSchedulesSelfHealRetryThatResumesPolling() async throws {
        let scheduler = PollSchedulerSpy()
        var credentialsAvailable = false
        var serveSuccess = false
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getCachedOAuthToken: { nil },
            getOAuthCredentials: { _ in
                credentialsAvailable
                    ? self.makeCredentials(accessToken: "fresh-token", scopes: ["user:profile"])
                    : nil
            },
            fetchUsage: { _ in
                serveSuccess
                    ? (self.makeSuccessPayload(utilization: 30), self.makeResponse(statusCode: 200))
                    : (Data(), self.makeResponse(statusCode: 401))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        usageSettings.isUsageEnabled = true
        service.currentUsage = makeQuotaPeriod(utilization: 18)

        await service.performFetch(with: "old-token", consultCredentialMetadata: false)

        XCTAssertEqual(service.recoveryAction, .reconnect)
        XCTAssertTrue(scheduler.intervals.contains(300))

        credentialsAvailable = true
        serveSuccess = true
        scheduler.fireLast()
        for _ in 0..<6 { await Task.yield() }

        XCTAssertEqual(service.currentUsage?.usagePercentage, 30)
        XCTAssertEqual(service.recoveryAction, .none)
    }

    func testConnectAndStartPollingUsesSilentStoredTokenRecovery() async throws {
        let scheduler = PollSchedulerSpy()
        var environmentTokenCalls = 0
        var getCachedTokenCalls = 0
        var getOAuthCredentialCalls: [Bool] = []
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getOAuthTokenFromEnvironment: {
                environmentTokenCalls += 1
                return nil
            },
            getCachedOAuthToken: {
                getCachedTokenCalls += 1
                return nil
            },
            getOAuthCredentials: { allowInteraction in
                getOAuthCredentialCalls.append(allowInteraction)
                return nil
            },
            fetchUsage: { _ in
                XCTFail("fetchUsage should not run without a token")
                return (Data(), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        service.connectAndStartPolling()
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(environmentTokenCalls, 1)
        XCTAssertEqual(getCachedTokenCalls, 1)
        XCTAssertEqual(getOAuthCredentialCalls, [false])
        XCTAssertEqual(service.error, "Claude authentication needs attention.")
        XCTAssertEqual(service.recoveryAction, .reconnect)
        XCTAssertTrue(scheduler.intervals.isEmpty)
        XCTAssertFalse(usageSettings.isUsageEnabled)
    }

    func testConnectAndStartPollingKeepsUsageEnabledWhenUsageIsVisible() async throws {
        let scheduler = PollSchedulerSpy()
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getCachedOAuthToken: { nil },
            getOAuthCredentials: { _ in nil },
            fetchUsage: { _ in
                XCTFail("fetchUsage should not run without a token")
                return (Data(), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        service.currentUsage = makeQuotaPeriod(utilization: 42)
        usageSettings.isUsageEnabled = true

        service.connectAndStartPolling()
        await Task.yield()
        await Task.yield()

        XCTAssertTrue(usageSettings.isUsageEnabled)
        XCTAssertEqual(service.recoveryAction, .reconnect)
        XCTAssertEqual(service.currentUsage?.usagePercentage, 42)
        XCTAssertEqual(scheduler.intervals, [300])
    }

    func testStartPollingPrefersEnvironmentTokenBeforeKeychainLookups() async throws {
        let scheduler = PollSchedulerSpy()
        var environmentTokenCalls = 0
        var getCachedTokenCalls = 0
        var getOAuthCredentialCalls: [Bool] = []
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getOAuthTokenFromEnvironment: {
                environmentTokenCalls += 1
                return "env-token"
            },
            getCachedOAuthToken: {
                getCachedTokenCalls += 1
                return "cached-token"
            },
            getOAuthCredentials: { allowInteraction in
                getOAuthCredentialCalls.append(allowInteraction)
                return self.makeCredentials(accessToken: "credential-token")
            },
            fetchUsage: { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer env-token")
                return (self.makeSuccessPayload(utilization: 31), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        service.startPolling()
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(environmentTokenCalls, 1)
        XCTAssertEqual(getCachedTokenCalls, 0)
        XCTAssertTrue(getOAuthCredentialCalls.isEmpty)
        XCTAssertEqual(service.currentUsage?.usagePercentage, 31)
        XCTAssertNil(service.error)
        XCTAssertEqual(scheduler.intervals, [60])
    }

    func testWhitespaceEnvironmentTokenFallsBackToBackgroundSafeSources() async throws {
        let scheduler = PollSchedulerSpy()
        var environmentTokenCalls = 0
        var getCachedTokenCalls = 0
        var getOAuthCredentialCalls: [Bool] = []
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getOAuthTokenFromEnvironment: {
                environmentTokenCalls += 1
                return "   "
            },
            getCachedOAuthToken: {
                getCachedTokenCalls += 1
                return nil
            },
            getOAuthCredentials: { allowInteraction in
                getOAuthCredentialCalls.append(allowInteraction)
                return nil
            },
            fetchUsage: { _ in
                XCTFail("fetchUsage should not run without a token")
                return (Data(), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        service.startPolling()
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(environmentTokenCalls, 1)
        XCTAssertEqual(getCachedTokenCalls, 1)
        XCTAssertEqual(getOAuthCredentialCalls, [false])
        XCTAssertFalse(usageSettings.isUsageEnabled)
    }

    func testSystemWakeKeepsUsageEnabledWhenKeychainBrieflyUnavailable() async throws {
        let scheduler = PollSchedulerSpy()
        var keychainAvailable = true
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getCachedOAuthToken: { keychainAvailable ? "token" : nil },
            getOAuthCredentials: { _ in nil },
            fetchUsage: { _ in
                (self.makeSuccessPayload(utilization: 42), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        usageSettings.isUsageEnabled = true

        service.startPolling()
        await Task.yield()
        await Task.yield()
        XCTAssertEqual(service.currentUsage?.usagePercentage, 42)

        keychainAvailable = false
        service.startPolling(afterSystemWake: true)
        await Task.yield()
        await Task.yield()

        XCTAssertTrue(usageSettings.isUsageEnabled)
        XCTAssertTrue(service.isConnected)
        XCTAssertEqual(service.currentUsage?.usagePercentage, 42)
    }

    func testStartPollingDisablesUsageWhenNoCachedTokenExists() async throws {
        let scheduler = PollSchedulerSpy()
        var getCachedTokenCalls = 0
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getCachedOAuthToken: {
                getCachedTokenCalls += 1
                return nil
            },
            fetchUsage: { _ in
                XCTFail("fetchUsage should not run without a cached token")
                return (Data(), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        usageSettings.isUsageEnabled = true
        service.startPolling()
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(getCachedTokenCalls, 1)
        XCTAssertFalse(usageSettings.isUsageEnabled)
        XCTAssertFalse(service.isConnected)
        XCTAssertTrue(scheduler.intervals.isEmpty)
    }

    // MARK: - A saved login that can't be read yet, as in a locked keychain

    func testStartPollingKeepsUsageOnWhenItsSavedLoginCannotBeRead() async {
        let service = makeServiceWithUnreadableLogin(isUsageEnabled: true)

        service.startPolling()
        await settle()

        XCTAssertTrue(usageSettings.isUsageEnabled)
    }

    func testStartPollingTriesASavedLoginItCannotReadAgainInFiveMinutes() async {
        let expectedRetryIntervals: [TimeInterval] = [300]
        let scheduler = PollSchedulerSpy()
        let service = makeServiceWithUnreadableLogin(isUsageEnabled: true, scheduler: scheduler)

        service.startPolling()
        await settle()

        XCTAssertEqual(scheduler.intervals, expectedRetryIntervals)
    }

    // Claude Code can also keep only other sign-ins there, which notchi has no use for.
    func testStartPollingShowsNoErrorForALoginItCannotReadWhenUsageWasOff() async {
        let service = makeServiceWithUnreadableLogin(isUsageEnabled: false)

        service.startPolling()
        await settle()

        XCTAssertNil(service.error)
    }

    func testConnectingKeepsUsageOnWhenTheSavedLoginCannotBeRead() async {
        let service = makeServiceWithUnreadableLogin(isUsageEnabled: false)

        service.connectAndStartPolling()
        await settle()

        XCTAssertTrue(usageSettings.isUsageEnabled)
    }

    func testConnectingRightAfterAFailedReadShowsTheUsage() async {
        let expectedPercentage = 42
        // The keychain isn't asked again for a minute after a failed read, unless that's forgotten.
        var isFailureForgotten = false
        let dependencies = makeDependencies(
            scheduler: PollSchedulerSpy(),
            resolveUserAgent: { "claude-code/2.1.77" },
            getOAuthCredentials: { _ in
                isFailureForgotten ? ClaudeOAuthCredentials(accessToken: "token", expiresAt: nil, scopes: ["user:profile"]) : nil
            },
            forgetCredentialReads: { isFailureForgotten = true },
            fetchUsage: { _ in (self.makeSuccessPayload(utilization: 42), self.makeResponse(statusCode: 200)) }
        )
        let service = ClaudeUsageService(dependencies: dependencies)

        service.connectAndStartPolling()
        await settle()

        XCTAssertEqual(service.currentUsage?.usagePercentage, expectedPercentage)
    }

    private func makeServiceWithUnreadableLogin(
        isUsageEnabled: Bool,
        scheduler: PollSchedulerSpy = PollSchedulerSpy()
    ) -> ClaudeUsageService {
        var dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            fetchUsage: { _ in
                XCTFail("fetchUsage should not run without a login")
                return (Data(), self.makeResponse(statusCode: 200))
            }
        )
        dependencies.isLoginSaved = { true }
        usageSettings.isUsageEnabled = isUsageEnabled
        return ClaudeUsageService(dependencies: dependencies)
    }

    private func settle() async {
        for _ in 0..<10 { await Task.yield() }
    }

    func testStartPollingWithoutTokenKeepsReconnectAffordanceWhenUsageIsVisible() async throws {
        let scheduler = PollSchedulerSpy()
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getCachedOAuthToken: { nil },
            getOAuthCredentials: { _ in nil },
            fetchUsage: { _ in
                XCTFail("fetchUsage should not run without a background-safe token")
                return (Data(), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        service.currentUsage = makeQuotaPeriod(utilization: 42)
        usageSettings.isUsageEnabled = true

        service.startPolling()
        await Task.yield()
        await Task.yield()

        XCTAssertTrue(usageSettings.isUsageEnabled)
        XCTAssertFalse(service.isConnected)
        XCTAssertNil(service.error)
        XCTAssertEqual(service.statusMessage, "Claude authentication needs attention.")
        XCTAssertTrue(service.isUsageStale)
        XCTAssertEqual(service.recoveryAction, .reconnect)
        XCTAssertEqual(service.currentUsage?.usagePercentage, 42)
        XCTAssertTrue(scheduler.intervals.contains(300))
    }

    func testStartPollingRecoversFreshCredentialsWhenNoCachedTokenExists() async throws {
        let scheduler = PollSchedulerSpy()
        var getOAuthCredentialCalls: [Bool] = []
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getCachedOAuthToken: { nil },
            getOAuthCredentials: { allowInteraction in
                getOAuthCredentialCalls.append(allowInteraction)
                return self.makeCredentials(
                    accessToken: "silent-token",
                    scopes: ["user:profile"]
                )
            },
            fetchUsage: { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer silent-token")
                return (self.makeSuccessPayload(utilization: 29), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        usageSettings.isUsageEnabled = true
        service.startPolling()
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(getOAuthCredentialCalls, [false])
        XCTAssertTrue(usageSettings.isUsageEnabled)
        XCTAssertEqual(service.currentUsage?.usagePercentage, 29)
        XCTAssertEqual(service.recoveryAction, .none)
        XCTAssertEqual(scheduler.intervals, [60])
    }

    func testStartPollingWithExpiredRecoveredCredentialsShowsWaitForClaudeCode() async throws {
        let scheduler = PollSchedulerSpy()
        let expiredDate = Date(timeIntervalSince1970: 10)
        let now = Date(timeIntervalSince1970: 20)
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getCachedOAuthToken: { nil },
            getOAuthCredentials: { allowInteraction in
                XCTAssertFalse(allowInteraction)
                return self.makeCredentials(
                    accessToken: "expired-token",
                    expiresAt: expiredDate,
                    scopes: ["user:profile"]
                )
            },
            refreshAccessTokenSilently: { "expired-token" },
            now: { now },
            fetchUsage: { _ in
                XCTFail("fetchUsage should not run with expired recovered credentials")
                return (Data(), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        usageSettings.isUsageEnabled = true
        service.startPolling()
        await Task.yield()
        await Task.yield()

        XCTAssertTrue(usageSettings.isUsageEnabled)
        XCTAssertEqual(service.error, waitForClaudeCodeMessage)
        XCTAssertEqual(service.recoveryAction, .waitForClaudeCode)
        XCTAssertTrue(scheduler.intervals.isEmpty)
    }

    func testStartPollingPrefersCachedTokenWithoutReadingClaudeCredentials() async throws {
        let scheduler = PollSchedulerSpy()
        var credentialReads = 0
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getCachedOAuthToken: { "stale-cached-token" },
            getOAuthCredentials: { allowInteraction in
                credentialReads += 1
                XCTAssertFalse(allowInteraction)
                return self.makeCredentials(accessToken: "fresh-claude-token", scopes: ["user:profile"])
            },
            fetchUsage: { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer stale-cached-token")
                return (self.makeSuccessPayload(utilization: 31), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        service.startPolling()
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(credentialReads, 0)
        XCTAssertEqual(service.currentUsage?.usagePercentage, 31)
        XCTAssertTrue(usageSettings.isUsageEnabled)
        XCTAssertEqual(scheduler.intervals, [60])
    }

    func testConnectAndStartPollingWithCachedTokenSkipsExpiredCredentialMetadataPreflight() async throws {
        let scheduler = PollSchedulerSpy()
        var credentialReads = 0
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getCachedOAuthToken: { "cached-token" },
            getOAuthCredentials: { allowInteraction in
                credentialReads += 1
                XCTAssertFalse(allowInteraction)
                return self.makeCredentials(
                    accessToken: "cached-token",
                    expiresAt: Date(timeIntervalSince1970: 10),
                    scopes: ["user:profile"]
                )
            },
            now: { Date(timeIntervalSince1970: 20) },
            fetchUsage: { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer cached-token")
                return (self.makeSuccessPayload(utilization: 41), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        service.connectAndStartPolling()
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(credentialReads, 1)
        XCTAssertEqual(service.currentUsage?.usagePercentage, 41)
        XCTAssertNil(service.error)
        XCTAssertEqual(service.recoveryAction, .none)
        XCTAssertTrue(usageSettings.isUsageEnabled)
        XCTAssertEqual(scheduler.intervals, [60])
    }

    func testConnectAndStartPollingRecoversCachedTokenFromSilentCredentials() async throws {
        let scheduler = PollSchedulerSpy()
        var cachedTokens: [String] = []
        var getOAuthCredentialCalls: [Bool] = []
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getCachedOAuthToken: { nil },
            getOAuthCredentials: { allowInteraction in
                getOAuthCredentialCalls.append(allowInteraction)
                return self.makeCredentials(
                    accessToken: "silent-token",
                    scopes: ["user:profile"]
                )
            },
            cacheOAuthToken: { token in
                cachedTokens.append(token)
            },
            fetchUsage: { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer silent-token")
                return (self.makeSuccessPayload(utilization: 27), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        service.connectAndStartPolling()
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(getOAuthCredentialCalls, [false])
        XCTAssertEqual(cachedTokens, ["silent-token"])
        XCTAssertEqual(service.currentUsage?.usagePercentage, 27)
        XCTAssertTrue(usageSettings.isUsageEnabled)
        XCTAssertEqual(scheduler.intervals, [60])
    }

    func testConnectAndStartPollingWithExpiredCredentialsAndStaleUsageShowsReason() async throws {
        let scheduler = PollSchedulerSpy()
        let expiredDate = Date(timeIntervalSince1970: 10)
        let now = Date(timeIntervalSince1970: 20)
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getCachedOAuthToken: { nil },
            getOAuthCredentials: { _ in
                self.makeCredentials(
                    accessToken: "expired-token",
                    expiresAt: expiredDate,
                    scopes: ["user:profile"]
                )
            },
            refreshAccessTokenSilently: { "expired-token" },
            now: { now },
            fetchUsage: { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer expired-token")
                return (Data(), self.makeResponse(statusCode: 401))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        service.currentUsage = makeQuotaPeriod(utilization: 55)

        service.connectAndStartPolling()
        await Task.yield()
        await Task.yield()

        XCTAssertNil(service.error)
        XCTAssertEqual(service.statusMessage, waitForClaudeCodeMessage)
        XCTAssertTrue(service.isUsageStale)
        XCTAssertEqual(service.recoveryAction, .waitForClaudeCode)
        XCTAssertEqual(service.currentUsage?.usagePercentage, 55)
        XCTAssertTrue(scheduler.intervals.isEmpty)
    }

    func testHandleClaudeResumeTriggerSchedulesDelayedReconnect() async throws {
        for trigger in [ClaudeUsageResumeTrigger.sessionStart, .userPromptSubmit] {
            let scheduler = PollSchedulerSpy()
            var fetchCount = 0
            let fetchExpectation = expectation(description: "\(trigger.rawValue) triggers delayed usage reconnect")
            let dependencies = makeDependencies(
                scheduler: scheduler,
                resolveUserAgent: { "claude-code/2.1.77" },
                getOAuthCredentials: { allowInteraction in
                    XCTAssertFalse(allowInteraction)
                    return self.makeCredentials(accessToken: "fresh-token", scopes: ["user:profile"])
                },
                fetchUsage: { request in
                    fetchCount += 1
                    fetchExpectation.fulfill()
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fresh-token")
                    return (self.makeSuccessPayload(utilization: 29), self.makeResponse(statusCode: 200))
                }
            )

            let service = ClaudeUsageService(dependencies: dependencies)
            usageSettings.isUsageEnabled = true
            service.recoveryAction = .waitForClaudeCode
            service.error = waitForClaudeCodeMessage

            service.handleClaudeResumeTrigger(trigger)

            XCTAssertEqual(fetchCount, 0, trigger.rawValue)
            XCTAssertEqual(scheduler.intervals, [2], trigger.rawValue)

            scheduler.fireLast()
            await fulfillment(of: [fetchExpectation], timeout: 1)

            XCTAssertEqual(fetchCount, 1, trigger.rawValue)
            XCTAssertEqual(service.currentUsage?.usagePercentage, 29, trigger.rawValue)
            XCTAssertEqual(service.recoveryAction, .none, trigger.rawValue)
            XCTAssertEqual(scheduler.intervals, [2, 60], trigger.rawValue)
        }
    }

    func testHandleClaudeResumeTriggerCoalescesMixedTriggersIntoOneReconnect() async throws {
        let triggerOrders: [[ClaudeUsageResumeTrigger]] = [
            [.sessionStart, .userPromptSubmit],
            [.userPromptSubmit, .sessionStart],
        ]

        for triggerOrder in triggerOrders {
            let orderName = triggerOrder.map(\.rawValue).joined(separator: " then ")
            let scheduler = PollSchedulerSpy()
            var fetchCount = 0
            let fetchExpectation = expectation(description: "\(orderName) coalesces into one reconnect")
            let dependencies = makeDependencies(
                scheduler: scheduler,
                resolveUserAgent: { "claude-code/2.1.77" },
                getOAuthCredentials: { _ in
                    self.makeCredentials(accessToken: "fresh-token", scopes: ["user:profile"])
                },
                fetchUsage: { _ in
                    fetchCount += 1
                    fetchExpectation.fulfill()
                    return (self.makeSuccessPayload(utilization: 31), self.makeResponse(statusCode: 200))
                }
            )

            let service = ClaudeUsageService(dependencies: dependencies)
            usageSettings.isUsageEnabled = true
            service.recoveryAction = .waitForClaudeCode

            for trigger in triggerOrder {
                service.handleClaudeResumeTrigger(trigger)
            }

            XCTAssertEqual(fetchCount, 0, orderName)
            XCTAssertEqual(scheduler.intervals, [2], orderName)

            scheduler.fireLast()
            await fulfillment(of: [fetchExpectation], timeout: 1)

            XCTAssertEqual(fetchCount, 1, orderName)
            XCTAssertEqual(scheduler.intervals, [2, 60], orderName)
        }
    }

    func testHandleClaudeResumeTriggerDoesNothingOutsideWaitForClaudeCode() async throws {
        let scheduler = PollSchedulerSpy()
        var fetchCount = 0
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            fetchUsage: { _ in
                fetchCount += 1
                return (self.makeSuccessPayload(utilization: 31), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        usageSettings.isUsageEnabled = true

        service.handleClaudeResumeTrigger(.sessionStart)

        XCTAssertEqual(fetchCount, 0)
        XCTAssertTrue(scheduler.intervals.isEmpty)
    }

    func testHandleClaudeResumeTriggerDoesNothingWhenUsageIsDisabled() async throws {
        let scheduler = PollSchedulerSpy()
        var fetchCount = 0
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            fetchUsage: { _ in
                fetchCount += 1
                return (self.makeSuccessPayload(utilization: 31), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        usageSettings.isUsageEnabled = false
        service.recoveryAction = .waitForClaudeCode

        service.handleClaudeResumeTrigger(.userPromptSubmit)

        XCTAssertEqual(fetchCount, 0)
        XCTAssertTrue(scheduler.intervals.isEmpty)
    }

    func testManualReconnectCancelsPendingResumeRetry() async throws {
        let scheduler = PollSchedulerSpy()
        var fetchCount = 0
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getOAuthCredentials: { _ in
                self.makeCredentials(accessToken: "fresh-token", scopes: ["user:profile"])
            },
            fetchUsage: { _ in
                fetchCount += 1
                return (self.makeSuccessPayload(utilization: 34), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        usageSettings.isUsageEnabled = true
        service.recoveryAction = .waitForClaudeCode
        service.error = waitForClaudeCodeMessage

        service.handleClaudeResumeTrigger(.sessionStart)
        XCTAssertEqual(scheduler.intervals, [2])

        service.connectAndStartPolling()
        await Task.yield()
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(fetchCount, 1)

        scheduler.fire(at: 0)
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(scheduler.intervals, [2, 60])
    }

    func testConnectAndStartPollingPrefersClaudeCredentialsOverCachedToken() async throws {
        let scheduler = PollSchedulerSpy()
        var credentialReads = 0
        var authHeaders: [String] = []
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getCachedOAuthToken: { "stale-cached-token" },
            getOAuthCredentials: { allowInteraction in
                credentialReads += 1
                XCTAssertFalse(allowInteraction)
                return self.makeCredentials(accessToken: "fresh-claude-token", scopes: ["user:profile"])
            },
            fetchUsage: { request in
                let authHeader = request.value(forHTTPHeaderField: "Authorization") ?? "<missing>"
                authHeaders.append(authHeader)
                XCTAssertEqual(authHeader, "Bearer fresh-claude-token")
                return (self.makeSuccessPayload(utilization: 37), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        service.connectAndStartPolling()
        await Task.yield()
        await Task.yield()
        await Task.yield()

        XCTAssertEqual(credentialReads, 1)
        XCTAssertEqual(authHeaders, ["Bearer fresh-claude-token"])
        XCTAssertEqual(service.currentUsage?.usagePercentage, 37)
        XCTAssertNil(service.error)
        XCTAssertNil(service.statusMessage)
        XCTAssertEqual(service.recoveryAction, .none)
        XCTAssertTrue(usageSettings.isUsageEnabled)
        XCTAssertEqual(scheduler.intervals, [60])
    }

    func testPerformFetch401RetriesWithRecoveredClaudeCredentials() async throws {
        let scheduler = PollSchedulerSpy()
        var credentialReads = 0
        var clearCachedTokenCalls = 0
        var authHeaders: [String] = []
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getOAuthCredentials: { allowInteraction in
                credentialReads += 1
                XCTAssertFalse(allowInteraction)
                return self.makeCredentials(accessToken: "new-token", scopes: ["user:profile"])
            },
            clearCachedOAuthToken: {
                clearCachedTokenCalls += 1
            },
            fetchUsage: { request in
                let authHeader = request.value(forHTTPHeaderField: "Authorization") ?? "<missing>"
                authHeaders.append(authHeader)
                if authHeader == "Bearer old-token" {
                    return (Data(), self.makeResponse(statusCode: 401))
                }
                return (self.makeSuccessPayload(utilization: 33), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        await service.performFetch(with: "old-token", consultCredentialMetadata: false)

        XCTAssertEqual(credentialReads, 1)
        XCTAssertEqual(clearCachedTokenCalls, 1)
        XCTAssertEqual(authHeaders, ["Bearer old-token", "Bearer new-token"])
        XCTAssertEqual(service.currentUsage?.usagePercentage, 33)
        XCTAssertEqual(service.recoveryAction, .none)
        XCTAssertEqual(scheduler.intervals, [60])
    }

    func testPerformFetch401ShowsWaitForClaudeCodeWhenCredentialsRemainExpired() async throws {
        let scheduler = PollSchedulerSpy()
        let expiredDate = Date(timeIntervalSince1970: 10)
        let now = Date(timeIntervalSince1970: 20)
        var clearCachedTokenCalls = 0
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getOAuthCredentials: { allowInteraction in
                XCTAssertFalse(allowInteraction)
                return self.makeCredentials(
                    accessToken: "expired-token",
                    expiresAt: expiredDate,
                    scopes: ["user:profile"]
                )
            },
            clearCachedOAuthToken: {
                clearCachedTokenCalls += 1
            },
            now: { now },
            fetchUsage: { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer expired-token")
                return (Data(), self.makeResponse(statusCode: 401))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        await service.performFetch(with: "expired-token", consultCredentialMetadata: false)

        XCTAssertEqual(clearCachedTokenCalls, 1)
        XCTAssertNil(service.currentUsage)
        XCTAssertEqual(service.error, waitForClaudeCodeMessage)
        XCTAssertNil(service.statusMessage)
        XCTAssertEqual(service.recoveryAction, .waitForClaudeCode)
        XCTAssertTrue(scheduler.intervals.isEmpty)
    }

    func testLocalPreflightBlocksOAuthWhenScopeIsMissing() async throws {
        let scheduler = PollSchedulerSpy()
        var fetchCalled = false
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getOAuthCredentials: { allowInteraction in
                XCTAssertFalse(allowInteraction)
                return self.makeCredentials(accessToken: "token", scopes: ["openid"])
            },
            fetchUsage: { _ in
                fetchCalled = true
                return (self.makeSuccessPayload(utilization: 20), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        await service.performFetch(with: "token", userInitiated: true)

        XCTAssertFalse(fetchCalled)
        XCTAssertEqual(service.error, "Claude authentication needs attention.")
        XCTAssertEqual(service.recoveryAction, .reconnect)
        XCTAssertTrue(scheduler.intervals.isEmpty)
    }

    func testLocalPreflightSilentlyRefreshesExpiredToken() async throws {
        let scheduler = PollSchedulerSpy()
        var refreshCalls = 0
        var authHeaders: [String] = []
        let expiredDate = Date(timeIntervalSince1970: 10)
        let now = Date(timeIntervalSince1970: 20)
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getOAuthCredentials: { allowInteraction in
                XCTAssertFalse(allowInteraction)
                return self.makeCredentials(
                    accessToken: "cached-token",
                    expiresAt: expiredDate,
                    scopes: ["user:profile"]
                )
            },
            refreshAccessTokenSilently: {
                refreshCalls += 1
                return "fresh-token"
            },
            now: { now },
            fetchUsage: { request in
                authHeaders.append(request.value(forHTTPHeaderField: "Authorization") ?? "<missing>")
                return (self.makeSuccessPayload(utilization: 34), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        await service.performFetch(with: "cached-token")

        XCTAssertEqual(refreshCalls, 1)
        XCTAssertEqual(authHeaders, ["Bearer fresh-token"])
        XCTAssertEqual(service.currentUsage?.usagePercentage, 34)
        XCTAssertEqual(scheduler.intervals, [60])
    }

    func testLocalPreflightExpiredTokenSameRefreshTokenWaitsForClaudeCodeWithoutNetwork() async throws {
        let scheduler = PollSchedulerSpy()
        var refreshCalls = 0
        var fetchCalled = false
        let expiredDate = Date(timeIntervalSince1970: 10)
        let now = Date(timeIntervalSince1970: 20)
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getOAuthCredentials: { allowInteraction in
                XCTAssertFalse(allowInteraction)
                return self.makeCredentials(
                    accessToken: "cached-token",
                    expiresAt: expiredDate,
                    scopes: ["user:profile"]
                )
            },
            refreshAccessTokenSilently: {
                refreshCalls += 1
                return "cached-token"
            },
            now: { now },
            fetchUsage: { _ in
                fetchCalled = true
                return (self.makeSuccessPayload(utilization: 34), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        await service.performFetch(with: "cached-token")

        XCTAssertEqual(refreshCalls, 1)
        XCTAssertFalse(fetchCalled)
        XCTAssertNil(service.currentUsage)
        XCTAssertEqual(service.error, waitForClaudeCodeMessage)
        XCTAssertEqual(service.recoveryAction, .waitForClaudeCode)
        XCTAssertTrue(scheduler.intervals.isEmpty)
    }

    func testLocalPreflightExpiredTokenOnlyRefreshesOncePerFetchCycleBeforeUsingRefreshedToken() async throws {
        let scheduler = PollSchedulerSpy()
        var credentialReads = 0
        var refreshCalls = 0
        var authHeaders: [String] = []
        let expiredDate = Date(timeIntervalSince1970: 10)
        let now = Date(timeIntervalSince1970: 20)
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getOAuthCredentials: { allowInteraction in
                XCTAssertFalse(allowInteraction)
                credentialReads += 1
                let token = credentialReads == 1 ? "cached-token" : "fresh-token-1"
                return self.makeCredentials(
                    accessToken: token,
                    expiresAt: expiredDate,
                    scopes: ["user:profile"]
                )
            },
            refreshAccessTokenSilently: {
                refreshCalls += 1
                return refreshCalls == 1 ? "fresh-token-1" : "fresh-token-2"
            },
            now: { now },
            fetchUsage: { request in
                authHeaders.append(request.value(forHTTPHeaderField: "Authorization") ?? "<missing>")
                return (self.makeSuccessPayload(utilization: 34), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        await service.performFetch(with: "cached-token")

        XCTAssertEqual(credentialReads, 1)
        XCTAssertEqual(refreshCalls, 1)
        XCTAssertEqual(authHeaders, ["Bearer fresh-token-1"])
        XCTAssertEqual(service.currentUsage?.usagePercentage, 34)
        XCTAssertNil(service.error)
        XCTAssertEqual(service.recoveryAction, .none)
        XCTAssertEqual(scheduler.intervals, [60])
    }

    func testManualFetchPrefersSilentCredentialsWhenTokenMismatchExists() async throws {
        let scheduler = PollSchedulerSpy()
        var authHeaders: [String] = []
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getOAuthCredentials: { allowInteraction in
                XCTAssertFalse(allowInteraction)
                return self.makeCredentials(
                    accessToken: "silent-fresh-token",
                    scopes: ["user:profile"]
                )
            },
            fetchUsage: { request in
                authHeaders.append(request.value(forHTTPHeaderField: "Authorization") ?? "<missing>")
                return (self.makeSuccessPayload(utilization: 44), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        await service.performFetch(with: "stale-cached-token", userInitiated: true)

        XCTAssertEqual(authHeaders, ["Bearer silent-fresh-token"])
        XCTAssertEqual(service.currentUsage?.usagePercentage, 44)
        XCTAssertEqual(scheduler.intervals, [60])
    }

    func testBackgroundFetchKeepsCachedTokenWhenSilentCredentialsMismatch() async throws {
        let scheduler = PollSchedulerSpy()
        var authHeaders: [String] = []
        let dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            getOAuthCredentials: { allowInteraction in
                XCTAssertFalse(allowInteraction)
                return self.makeCredentials(
                    accessToken: "different-silent-token",
                    scopes: ["user:profile"]
                )
            },
            fetchUsage: { request in
                authHeaders.append(request.value(forHTTPHeaderField: "Authorization") ?? "<missing>")
                return (self.makeSuccessPayload(utilization: 22), self.makeResponse(statusCode: 200))
            }
        )

        let service = ClaudeUsageService(dependencies: dependencies)
        await service.performFetch(with: "cached-background-token")

        XCTAssertEqual(authHeaders, ["Bearer cached-background-token"])
        XCTAssertEqual(service.currentUsage?.usagePercentage, 22)
        XCTAssertEqual(scheduler.intervals, [60])
    }

    // MARK: - Slow credential reads

    func testConnectShowsLoadingWhileReadingCredentials() async throws {
        let scheduler = PollSchedulerSpy()
        let gate = CredentialReadGate()
        var dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            fetchUsage: { _ in (self.makeSuccessPayload(utilization: 27), self.makeResponse(statusCode: 200)) }
        )
        dependencies.getOAuthCredentials = { _ in await gate.read() }
        let service = ClaudeUsageService(dependencies: dependencies)

        service.connectAndStartPolling()
        await gate.waitForHeldReads(Self.oneHeldRead)
        let isLoadingDuringRead = service.isLoading
        gate.release(returning: nil)

        XCTAssertTrue(isLoadingDuringRead)
    }

    func testOlderConnectFinishingLeavesANewerConnectLoading() async throws {
        let scheduler = PollSchedulerSpy()
        let gate = CredentialReadGate()
        var dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            fetchUsage: { _ in (self.makeSuccessPayload(utilization: 27), self.makeResponse(statusCode: 200)) }
        )
        dependencies.getOAuthCredentials = { _ in await gate.read() }
        let service = ClaudeUsageService(dependencies: dependencies)

        // A second press of Usage while the first credential read is still waiting.
        service.connectAndStartPolling()
        await gate.waitForHeldReads(Self.oneHeldRead)
        service.connectAndStartPolling()
        await gate.waitForHeldReads(Self.twoHeldReads)
        gate.releaseOldest(returning: nil)
        for _ in 0..<Self.settleYields { await Task.yield() }
        let isLoadingWhileNewerReadWaits = service.isLoading
        gate.release(returning: nil)

        XCTAssertTrue(isLoadingWhileNewerReadWaits)
    }

    func testStoppingDuringAConnectStillEndsLoading() async throws {
        let scheduler = PollSchedulerSpy()
        let gate = CredentialReadGate()
        var dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            fetchUsage: { _ in (self.makeSuccessPayload(utilization: 27), self.makeResponse(statusCode: 200)) }
        )
        dependencies.getOAuthCredentials = { _ in await gate.read() }
        let service = ClaudeUsageService(dependencies: dependencies)

        service.connectAndStartPolling()
        await gate.waitForHeldReads(Self.oneHeldRead)
        service.stopPolling()
        gate.release(returning: nil)
        for _ in 0..<Self.settleYields { await Task.yield() }

        XCTAssertFalse(service.isLoading)
    }

    func testSelfHealOverlappingAConnectOnCredentialReadsSendsOneUsageRequest() async throws {
        let scheduler = PollSchedulerSpy()
        let recorder = RequestRecorder()
        let gate = CredentialReadGate()
        var dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            fetchUsage: { request in
                recorder.record(request)
                return (self.makeSuccessPayload(utilization: 30), self.makeResponse(statusCode: 200))
            }
        )
        dependencies.getOAuthCredentials = { _ in await gate.read() }
        let service = ClaudeUsageService(dependencies: dependencies)
        usageSettings.isUsageEnabled = true
        service.currentUsage = makeQuotaPeriod(utilization: 18)
        service.connectAndStartPolling()
        await gate.waitForHeldReads(Self.oneHeldRead)
        gate.release(returning: nil)
        for _ in 0..<Self.settleYields { await Task.yield() }
        XCTAssertEqual(scheduler.intervals, [Self.selfHealRetryInterval])

        scheduler.fireLast()
        await gate.waitForHeldReads(Self.oneHeldRead)
        service.connectAndStartPolling()
        await gate.waitForHeldReads(Self.twoHeldReads)
        gate.release(returning: makeCredentials(accessToken: "fresh-token", scopes: ["user:profile"]))
        for _ in 0..<Self.settleYields { await Task.yield() }

        XCTAssertEqual(recorder.paths, [Self.oauthUsagePath])
    }

    // e.g. the account removed, or the app quitting, while Connect reads credentials.
    func testStoppingDuringAConnectSendsNoUsageRequest() async throws {
        let scheduler = PollSchedulerSpy()
        let recorder = RequestRecorder()
        let gate = CredentialReadGate()
        var dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            fetchUsage: { request in
                recorder.record(request)
                return (self.makeSuccessPayload(utilization: 30), self.makeResponse(statusCode: 200))
            }
        )
        dependencies.getOAuthCredentials = { _ in await gate.read() }
        let service = ClaudeUsageService(dependencies: dependencies)

        service.connectAndStartPolling()
        await gate.waitForHeldReads(Self.oneHeldRead)
        service.stopPolling()
        gate.release(returning: makeCredentials(accessToken: "fresh-token", scopes: ["user:profile"]))
        for _ in 0..<Self.settleYields { await Task.yield() }

        XCTAssertEqual(recorder.paths, [])
    }

    func testBackgroundFetchFinishingDuringAConnectStillLetsTheConnectFetch() async throws {
        let expectedPaths = [Self.oauthUsagePath, Self.oauthUsagePath]
        let scheduler = PollSchedulerSpy()
        let recorder = RequestRecorder()
        let credentialGate = CredentialReadGate()
        let responseGate = HeldUsageResponseGate()
        var dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            fetchUsage: { request in
                let isBackgroundFetch = recorder.record(request) == Self.oauthUsagePath && recorder.paths.count == 1
                if isBackgroundFetch { await responseGate.hold() }
                return (self.makeSuccessPayload(utilization: 30), self.makeResponse(statusCode: 200))
            }
        )
        dependencies.getOAuthCredentials = { _ in await credentialGate.read() }
        let service = ClaudeUsageService(dependencies: dependencies)

        // A poll is waiting on the network when the user presses Connect.
        let backgroundFetch = Task { await service.performFetch(with: "cached-token", consultCredentialMetadata: false) }
        await responseGate.waitForHeldResponse()
        service.connectAndStartPolling()
        await credentialGate.waitForHeldReads(Self.oneHeldRead)
        responseGate.release()
        await backgroundFetch.value
        credentialGate.release(returning: makeCredentials(accessToken: "fresh-token", scopes: ["user:profile"]))
        for _ in 0..<Self.settleYields { await Task.yield() }

        XCTAssertEqual(recorder.paths, expectedPaths)
    }

    // e.g. an account switched off while its usage service was starting.
    func testStopPollingDuringStartupCredentialReadSendsNoUsageRequest() async throws {
        let scheduler = PollSchedulerSpy()
        let recorder = RequestRecorder()
        let gate = CredentialReadGate()
        var dependencies = makeDependencies(
            scheduler: scheduler,
            resolveUserAgent: { "claude-code/2.1.77" },
            fetchUsage: { request in
                recorder.record(request)
                return (self.makeSuccessPayload(utilization: 30), self.makeResponse(statusCode: 200))
            }
        )
        dependencies.getOAuthCredentials = { _ in await gate.read() }
        let service = ClaudeUsageService(dependencies: dependencies)

        service.startPolling()
        await gate.waitForHeldReads(Self.oneHeldRead)
        service.stopPolling()
        gate.release(returning: makeCredentials(accessToken: "fresh-token", scopes: ["user:profile"]))
        for _ in 0..<Self.settleYields { await Task.yield() }

        XCTAssertEqual(recorder.paths, [])
    }

    private static let oneHeldRead = 1
    private static let twoHeldReads = 2
    private static let settleYields = 10
    private static let selfHealRetryInterval: TimeInterval = 300
    private static let oauthUsagePath = "/api/oauth/usage"
}

/// Holds a usage response, as a slow network would, until released.
final class HeldUsageResponseGate {
    private static let heldResponseTimeout: Duration = .seconds(2)
    private static let heldResponsePollInterval: Duration = .milliseconds(5)
    private var heldResponses: [CheckedContinuation<Void, Never>] = []

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    func hold() async {
        await withCheckedContinuation { heldResponses.append($0) }
    }

    /// Fails the test if no usage response is held in time.
    func waitForHeldResponse(file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = ContinuousClock.now + Self.heldResponseTimeout
        while heldResponses.isEmpty, ContinuousClock.now < deadline {
            try? await Task.sleep(for: Self.heldResponsePollInterval)
        }
        if heldResponses.isEmpty { XCTFail("Expected a held usage response", file: file, line: line) }
    }

    func release() {
        let responses = heldResponses
        heldResponses.removeAll()
        responses.forEach { $0.resume() }
    }
}

/// Stands in for a slow /usr/bin/security read: holds every credential read until released.
final class CredentialReadGate {
    private static let heldReadsTimeout: Duration = .seconds(2)
    private static let heldReadsPollInterval: Duration = .milliseconds(5)
    private var heldReads: [CheckedContinuation<ClaudeOAuthCredentials?, Never>] = []

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    func read() async -> ClaudeOAuthCredentials? {
        await withCheckedContinuation { heldReads.append($0) }
    }

    /// Fails the test, and frees any held read so nothing stays suspended, if the reads never arrive.
    func waitForHeldReads(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = ContinuousClock.now + Self.heldReadsTimeout
        while heldReads.count < count, ContinuousClock.now < deadline {
            try? await Task.sleep(for: Self.heldReadsPollInterval)
        }
        guard heldReads.count < count else { return }
        XCTFail("Expected \(count) held credential reads, got \(heldReads.count)", file: file, line: line)
        release(returning: nil)
    }

    func releaseOldest(returning credentials: ClaudeOAuthCredentials?) {
        guard !heldReads.isEmpty else { return }
        heldReads.removeFirst().resume(returning: credentials)
    }

    func releaseNewest(returning credentials: ClaudeOAuthCredentials?) {
        guard !heldReads.isEmpty else { return }
        heldReads.removeLast().resume(returning: credentials)
    }

    func release(returning credentials: ClaudeOAuthCredentials?) {
        let reads = heldReads
        heldReads.removeAll()
        reads.forEach { $0.resume(returning: credentials) }
    }
}
