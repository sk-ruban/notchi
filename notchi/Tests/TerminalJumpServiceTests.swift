import XCTest
@testable import notchi

@MainActor
final class TerminalJumpServiceTests: XCTestCase {
    func testCodexDesktopSessionOpensThreadURL() {
        let session = SessionData(sessionId: "thread-123", provider: .codex, cwd: "/tmp/project")
        session.updateCodexRuntime(processId: 123, origin: .desktop)
        var openedURLs: [URL] = []
        var activatedProcessIds: [pid_t] = []
        let service = makeService(
            openURL: { url in
                openedURLs.append(url)
                return true
            },
            activateProcess: { processId in
                activatedProcessIds.append(processId)
                return true
            }
        )

        let didJump = service.jump(to: session)

        XCTAssertTrue(didJump)
        XCTAssertEqual(openedURLs.map(\.absoluteString), ["codex://threads/thread-123"])
        XCTAssertTrue(activatedProcessIds.isEmpty)
    }

    func testCodexCLISessionActivatesHostingTerminalApp() {
        let session = SessionData(sessionId: "thread-123", provider: .codex, cwd: "/tmp/project")
        session.updateCodexRuntime(processId: 30, origin: .cli)
        var openedURLs: [URL] = []
        var activatedProcessIds: [pid_t] = []
        let service = makeService(
            openURL: { url in
                openedURLs.append(url)
                return true
            },
            processSnapshot: { self.makeSnapshot(parentProcessId: Self.terminalAncestry[$0]) },
            bundleIdentifierForProcess: { Self.terminalBundles[$0] },
            activateProcess: { processId in
                activatedProcessIds.append(processId)
                return true
            }
        )

        let didJump = service.jump(to: session)

        XCTAssertTrue(didJump)
        XCTAssertTrue(openedURLs.isEmpty)
        XCTAssertEqual(activatedProcessIds, [10])
    }

    func testClaudeCLISessionActivatesHostingTerminalApp() {
        let session = SessionData(sessionId: "claude-session", provider: .claude, cwd: "/tmp/project")
        session.updateClaudeRuntime(processId: 30)
        var openedURLs: [URL] = []
        var activatedProcessIds: [pid_t] = []
        let service = makeService(
            openURL: { url in
                openedURLs.append(url)
                return true
            },
            processSnapshot: { self.makeSnapshot(parentProcessId: Self.terminalAncestry[$0]) },
            bundleIdentifierForProcess: { Self.terminalBundles[$0] },
            activateProcess: { processId in
                activatedProcessIds.append(processId)
                return true
            }
        )

        let didJump = service.jump(to: session)

        XCTAssertTrue(didJump)
        XCTAssertTrue(openedURLs.isEmpty)
        XCTAssertEqual(activatedProcessIds, [10])
    }

    func testExactTabIsFocusedBeforeItsAppComesForward() async {
        let session = SessionData(sessionId: "claude-session", provider: .claude, cwd: "/tmp/project")
        session.updateClaudeRuntime(processId: 30)
        let activated = expectation(description: "host app activated")
        var steps: [String] = []
        let service = makeService(
            processSnapshot: { self.makeSnapshot(parentProcessId: Self.terminalAncestry[$0]) },
            bundleIdentifierForProcess: { Self.terminalBundles[$0] },
            activateProcess: { processId in
                steps.append("activate \(processId)")
                activated.fulfill()
                return true
            },
            tabFocusAction: { processId, hostProcessId in
                { steps.append("focus tab of \(processId) in \(hostProcessId)") }
            }
        )

        service.jump(to: session)
        await fulfillment(of: [activated], timeout: 5)

        XCTAssertEqual(steps, ["focus tab of 30 in 10", "activate 10"])
    }

    func testDevinSessionActivatesHostingApp() {
        let session = SessionData(sessionId: "opposite-beechnut", provider: .devin, cwd: "/tmp/project")
        session.updateDevinRuntime(processId: 30)
        var activatedProcessIds: [pid_t] = []
        let service = makeService(
            processSnapshot: { self.makeSnapshot(parentProcessId: Self.terminalAncestry[$0]) },
            bundleIdentifierForProcess: { Self.devinDesktopBundles[$0] },
            activateProcess: { processId in
                activatedProcessIds.append(processId)
                return true
            }
        )

        let didJump = service.jump(to: session)

        XCTAssertTrue(didJump)
        XCTAssertEqual(activatedProcessIds, [10])
    }

    func testCodexCLISessionDoesNotActivateNonTerminalAncestor() {
        let session = SessionData(sessionId: "thread-123", provider: .codex, cwd: "/tmp/project")
        session.updateCodexRuntime(processId: 30, origin: .cli)
        var activatedProcessIds: [pid_t] = []
        let service = makeService(
            processSnapshot: { self.makeSnapshot(parentProcessId: Self.terminalAncestry[$0]) },
            bundleIdentifierForProcess: { processId in
                [pid_t(10): "com.apple.finder"][processId]
            },
            activateProcess: { processId in
                activatedProcessIds.append(processId)
                return true
            }
        )

        let didJump = service.jump(to: session)

        XCTAssertFalse(didJump)
        XCTAssertTrue(activatedProcessIds.isEmpty)
    }

    func testCodexCLISessionWithoutProcessIdDoesNotJump() {
        let session = SessionData(sessionId: "thread-123", provider: .codex, cwd: "/tmp/project")
        session.updateCodexRuntime(processId: nil, origin: .cli)
        var activatedProcessIds: [pid_t] = []
        let service = makeService { processId in
            activatedProcessIds.append(processId)
            return true
        }

        let didJump = service.jump(to: session)

        XCTAssertFalse(didJump)
        XCTAssertTrue(activatedProcessIds.isEmpty)
    }

    func testCodexCLISessionWithStaleProcessIdDoesNotJump() {
        let session = SessionData(sessionId: "thread-123", provider: .codex, cwd: "/tmp/project")
        session.updateCodexRuntime(processId: 30, origin: .cli)
        var activatedProcessIds: [pid_t] = []
        let service = makeService(
            processSnapshot: { _ in nil },
            activateProcess: { processId in
                activatedProcessIds.append(processId)
                return true
            }
        )

        let didJump = service.jump(to: session)

        XCTAssertFalse(didJump)
        XCTAssertTrue(activatedProcessIds.isEmpty)
    }

    func testCodexCLISessionStopsOnAncestorCycle() {
        let session = SessionData(sessionId: "thread-123", provider: .codex, cwd: "/tmp/project")
        session.updateCodexRuntime(processId: 30, origin: .cli)
        var activatedProcessIds: [pid_t] = []
        let service = makeService(
            processSnapshot: { processId in
                self.makeSnapshot(parentProcessId: [pid_t(30): pid_t(20), pid_t(20): pid_t(30)][processId])
            },
            bundleIdentifierForProcess: { _ in nil },
            activateProcess: { processId in
                activatedProcessIds.append(processId)
                return true
            }
        )

        let didJump = service.jump(to: session)

        XCTAssertFalse(didJump)
        XCTAssertTrue(activatedProcessIds.isEmpty)
    }

    func testCodexCLISessionStopsAfterAncestryDepthLimit() {
        let session = SessionData(sessionId: "thread-123", provider: .codex, cwd: "/tmp/project")
        session.updateCodexRuntime(processId: 30, origin: .cli)
        var activatedProcessIds: [pid_t] = []
        let service = makeService(
            processSnapshot: { processId in
                self.makeSnapshot(parentProcessId: processId + 1)
            },
            bundleIdentifierForProcess: { processId in
                processId == 60 ? "com.apple.Terminal" : nil
            },
            activateProcess: { processId in
                activatedProcessIds.append(processId)
                return true
            }
        )

        let didJump = service.jump(to: session)

        XCTAssertFalse(didJump)
        XCTAssertTrue(activatedProcessIds.isEmpty)
    }

    func testNonDesktopCodexSessionDoesNotOpenURL() {
        let session = SessionData(sessionId: "thread-123", provider: .codex, cwd: "/tmp/project")
        session.updateCodexRuntime(processId: 123, origin: .cli)
        var openedURLs: [URL] = []
        let service = makeService(openURL: { url in
            openedURLs.append(url)
            return true
        })

        let didJump = service.jump(to: session)

        XCTAssertFalse(didJump)
        XCTAssertTrue(openedURLs.isEmpty)
    }

    func testCodexSessionWithoutOriginDoesNotJump() {
        let session = SessionData(sessionId: "thread-123", provider: .codex, cwd: "/tmp/project")
        var openedURLs: [URL] = []
        let service = makeService(openURL: { url in
            openedURLs.append(url)
            return true
        })

        let didJump = service.jump(to: session)

        XCTAssertFalse(didJump)
        XCTAssertTrue(openedURLs.isEmpty)
    }

    func testClaudeSessionDoesNotOpenURL() {
        let session = SessionData(sessionId: "thread-123", provider: .claude, cwd: "/tmp/project")
        var openedURLs: [URL] = []
        let service = makeService(openURL: { url in
            openedURLs.append(url)
            return true
        })

        let didJump = service.jump(to: session)

        XCTAssertFalse(didJump)
        XCTAssertTrue(openedURLs.isEmpty)
    }

    func testThreadURLPercentEncodesPathUnsafeCharacters() {
        let url = TerminalJumpService.codexDesktopThreadURL(threadId: " thread/with space ")

        XCTAssertEqual(url?.absoluteString, "codex://threads/thread%2Fwith%20space")
    }

    func testThreadURLReturnsNilForBlankThreadId() {
        XCTAssertNil(TerminalJumpService.codexDesktopThreadURL(threadId: ""))
        XCTAssertNil(TerminalJumpService.codexDesktopThreadURL(threadId: "   "))
    }

    func testClaudeSessionHostedByT3CodeActivatesHostApp() {
        let session = SessionData(sessionId: "claude-session", provider: .claude, cwd: "/tmp/project")
        session.updateClaudeRuntime(processId: 30)
        var openedURLs: [URL] = []
        var activatedProcessIds: [pid_t] = []
        let service = makeService(
            openURL: { url in
                openedURLs.append(url)
                return true
            },
            processSnapshot: { self.makeSnapshot(parentProcessId: Self.terminalAncestry[$0]) },
            bundleIdentifierForProcess: { Self.t3CodeBundles[$0] },
            activateProcess: { processId in
                activatedProcessIds.append(processId)
                return true
            }
        )

        let didJump = service.jump(to: session)

        XCTAssertTrue(didJump)
        XCTAssertTrue(openedURLs.isEmpty)
        XCTAssertEqual(activatedProcessIds, [10])
    }

    func testOpeningTheExactT3ThreadDoesNotAlsoActivateT3Code() async {
        let session = SessionData(sessionId: "claude-session", provider: .claude, cwd: "/tmp/project")
        session.updateClaudeRuntime(processId: 30)
        var activatedProcessIds: [pid_t] = []
        let opened = expectation(description: "thread opened")
        let service = makeService(
            processSnapshot: { self.makeSnapshot(parentProcessId: Self.terminalAncestry[$0]) },
            bundleIdentifierForProcess: { Self.t3CodeBundles[$0] },
            activateProcess: { processId in
                activatedProcessIds.append(processId)
                return true
            },
            t3ThreadOpenAction: { _ in { opened.fulfill(); return true } }
        )

        service.jump(to: session)
        await fulfillment(of: [opened], timeout: 1)
        await Task.yield()

        XCTAssertEqual(activatedProcessIds, [])
    }

    func testThreadOnAnotherMacOpensInT3CodeOnly() async {
        let session = SessionData(sessionId: "thread", provider: .claude, cwd: "")
        session.updateT3RemoteThread(T3RemoteThread(id: "thread", title: "Fix it", providerInstanceId: "claudeAgent", status: "running")
            .info(environmentId: "env-mini"))
        var openedEnvironmentIds: [String?] = []
        let opened = expectation(description: "thread opened")
        let service = makeService(
            t3ThreadOpenAction: { session in
                { openedEnvironmentIds.append(session.t3RemoteThread?.environmentId); opened.fulfill(); return true }
            }
        )

        service.jump(to: session)
        await fulfillment(of: [opened], timeout: 1)

        XCTAssertEqual(openedEnvironmentIds, ["env-mini"])
    }

    func testT3CodeIsActivatedWhenItsThreadCannotBeOpened() async {
        let session = SessionData(sessionId: "thread-123", provider: .codex, cwd: "/tmp/project")
        session.updateCodexRuntime(processId: 30, origin: .desktop)
        var activatedProcessIds: [pid_t] = []
        let activated = expectation(description: "app activated")
        let service = makeService(
            processSnapshot: { self.makeSnapshot(parentProcessId: Self.terminalAncestry[$0]) },
            bundleIdentifierForProcess: { Self.t3CodeBundles[$0] },
            activateProcess: { processId in
                activatedProcessIds.append(processId)
                activated.fulfill()
                return true
            },
            t3ThreadOpenAction: { _ in { false } }
        )

        service.jump(to: session)
        await fulfillment(of: [activated], timeout: 1)

        XCTAssertEqual(activatedProcessIds, [10])
    }

    func testSessionWithDeadProcessStillOpensItsT3Thread() async {
        let session = SessionData(sessionId: "claude-session", provider: .claude, cwd: "/tmp/project")
        session.updateClaudeRuntime(processId: 30)
        session.updateHostBundleIdentifier("com.t3tools.t3code")
        var openedSessionIds: [String] = []
        let opened = expectation(description: "thread opened")
        let service = makeService(
            processSnapshot: { _ in nil },
            t3ThreadOpenAction: { session in
                { openedSessionIds.append(session.rawSessionId); opened.fulfill(); return true }
            }
        )

        service.jump(to: session)
        await fulfillment(of: [opened], timeout: 1)

        XCTAssertEqual(openedSessionIds, ["claude-session"])
    }

    func testT3SessionAlreadyRunningWhenNotchiStartedOpensItsThread() async {
        let session = SessionData(sessionId: "claude-session", provider: .claude, cwd: "/tmp/project")
        session.updateT3ThreadId("t3-thread")
        var openedThreadIds: [String?] = []
        let service = makeService(
            t3ThreadOpenAction: { session in
                { openedThreadIds.append(session.t3ThreadId); return true }
            }
        )

        service.jump(to: session)
        await Task.yield()

        XCTAssertEqual(openedThreadIds, ["t3-thread"])
    }

    func testRexSessionFocusesItsPaneThenActivatesRex() async {
        let session = SessionData(sessionId: "codex-session", provider: .codex, cwd: "/tmp/project")
        session.updateCodexRuntime(processId: 30, origin: .cli)
        session.updateRexPaneId("block:1")
        var steps: [String] = []
        let activated = expectation(description: "app activated")
        let service = makeService(
            activateApplication: { bundleId in
                steps.append(bundleId)
                activated.fulfill()
                return true
            },
            rexPaneFocusAction: { session in
                { steps.append(session.rexPaneId ?? "no pane") }
            }
        )

        service.jump(to: session)
        await fulfillment(of: [activated], timeout: 1)

        XCTAssertEqual(steps, ["block:1", "com.superlogical.rex"])
    }

    func testRexIsActivatedWhenThePaneCannotBeFocused() {
        let session = SessionData(sessionId: "claude-session", provider: .claude, cwd: "/tmp/project")
        session.updateRexPaneId("block:1")
        var activatedBundleIds: [String] = []
        let service = makeService(
            activateApplication: { bundleId in
                activatedBundleIds.append(bundleId)
                return true
            }
        )

        service.jump(to: session)

        XCTAssertEqual(activatedBundleIds, ["com.superlogical.rex"])
    }

    func testTerminalHostingTheProcessWinsOverALeftoverRexPane() {
        let session = SessionData(sessionId: "claude-session", provider: .claude, cwd: "/tmp/project")
        session.updateClaudeRuntime(processId: 30)
        session.updateRexPaneId("block:1")
        var activatedProcessIds: [pid_t] = []
        let service = makeService(
            processSnapshot: { self.makeSnapshot(parentProcessId: Self.terminalAncestry[$0]) },
            bundleIdentifierForProcess: { Self.terminalBundles[$0] },
            activateProcess: { processId in
                activatedProcessIds.append(processId)
                return true
            },
            rexPaneFocusAction: { _ in {} }
        )

        service.jump(to: session)

        XCTAssertEqual(activatedProcessIds, [10])
    }

    func testSessionInAnotherTerminalDoesNotOpenAT3Thread() {
        let session = SessionData(sessionId: "claude-session", provider: .claude, cwd: "/tmp/project")
        session.updateClaudeRuntime(processId: 30)
        var lookedUpSessionIds: [String] = []
        let service = makeService(
            processSnapshot: { self.makeSnapshot(parentProcessId: Self.terminalAncestry[$0]) },
            bundleIdentifierForProcess: { Self.terminalBundles[$0] },
            t3ThreadOpenAction: { session in
                lookedUpSessionIds.append(session.rawSessionId)
                return { true }
            }
        )

        service.jump(to: session)

        XCTAssertEqual(lookedUpSessionIds, [])
    }

    func testCodexDesktopSessionHostedByT3CodeActivatesHostAppInsteadOfOpeningURL() {
        let session = SessionData(sessionId: "thread-123", provider: .codex, cwd: "/tmp/project")
        session.updateCodexRuntime(processId: 30, origin: .desktop)
        var openedURLs: [URL] = []
        var activatedProcessIds: [pid_t] = []
        let service = makeService(
            openURL: { url in
                openedURLs.append(url)
                return true
            },
            processSnapshot: { self.makeSnapshot(parentProcessId: Self.terminalAncestry[$0]) },
            bundleIdentifierForProcess: { Self.t3CodeBundles[$0] },
            activateProcess: { processId in
                activatedProcessIds.append(processId)
                return true
            }
        )

        let didJump = service.jump(to: session)

        XCTAssertTrue(didJump)
        XCTAssertTrue(openedURLs.isEmpty)
        XCTAssertEqual(activatedProcessIds, [10])
    }

    func testCodexDesktopSessionWithLiveHostDoesNotOpenURLWhenActivationFails() {
        let session = SessionData(sessionId: "thread-123", provider: .codex, cwd: "/tmp/project")
        session.updateCodexRuntime(processId: 30, origin: .desktop)
        var openedURLs: [URL] = []
        var activatedProcessIds: [pid_t] = []
        let service = makeService(
            openURL: { url in
                openedURLs.append(url)
                return true
            },
            processSnapshot: { self.makeSnapshot(parentProcessId: Self.terminalAncestry[$0]) },
            bundleIdentifierForProcess: { Self.t3CodeBundles[$0] },
            activateProcess: { processId in
                activatedProcessIds.append(processId)
                return false
            }
        )

        let didJump = service.jump(to: session)

        XCTAssertFalse(didJump)
        XCTAssertEqual(activatedProcessIds, [10])
        XCTAssertTrue(openedURLs.isEmpty)
    }

    func testCodexSessionWithDeadProcessActivatesStoredHostApp() {
        let session = SessionData(sessionId: "thread-123", provider: .codex, cwd: "/tmp/project")
        session.updateCodexRuntime(processId: 30, origin: .desktop)
        session.updateHostBundleIdentifier("com.t3tools.t3code")
        var openedURLs: [URL] = []
        var activatedBundleIds: [String] = []
        let service = makeService(
            openURL: { url in
                openedURLs.append(url)
                return true
            },
            processSnapshot: { _ in nil },
            activateApplication: { bundleId in
                activatedBundleIds.append(bundleId)
                return true
            }
        )

        let didJump = service.jump(to: session)

        XCTAssertTrue(didJump)
        XCTAssertEqual(activatedBundleIds, ["com.t3tools.t3code"])
        XCTAssertTrue(openedURLs.isEmpty)
    }

    func testCodexSessionWithDeadProcessAndQuitHostDoesNotOpenURL() {
        let session = SessionData(sessionId: "thread-123", provider: .codex, cwd: "/tmp/project")
        session.updateCodexRuntime(processId: 30, origin: .desktop)
        session.updateHostBundleIdentifier("com.t3tools.t3code")
        var openedURLs: [URL] = []
        let service = makeService(
            openURL: { url in
                openedURLs.append(url)
                return true
            },
            processSnapshot: { _ in nil },
            activateApplication: { _ in false }
        )

        let didJump = service.jump(to: session)

        XCTAssertFalse(didJump)
        XCTAssertTrue(openedURLs.isEmpty)
    }

    func testClaudeSessionWithDeadProcessActivatesStoredHostApp() {
        let session = SessionData(sessionId: "claude-session", provider: .claude, cwd: "/tmp/project")
        session.updateClaudeRuntime(processId: 30)
        session.updateHostBundleIdentifier("com.t3tools.t3code")
        var activatedBundleIds: [String] = []
        let service = makeService(
            processSnapshot: { _ in nil },
            activateApplication: { bundleId in
                activatedBundleIds.append(bundleId)
                return true
            }
        )

        let didJump = service.jump(to: session)

        XCTAssertTrue(didJump)
        XCTAssertEqual(activatedBundleIds, ["com.t3tools.t3code"])
    }

    func testHostBundleIdentifierResolvesSupportedHostFromAncestry() {
        let service = makeService(
            processSnapshot: { self.makeSnapshot(parentProcessId: Self.terminalAncestry[$0]) },
            bundleIdentifierForProcess: { Self.t3CodeBundles[$0] }
        )

        XCTAssertEqual(service.hostBundleIdentifier(hosting: 30), "com.t3tools.t3code")
    }

    func testHostBundleIdentifierIsNilForUnsupportedAncestry() {
        let service = makeService(
            processSnapshot: { self.makeSnapshot(parentProcessId: Self.terminalAncestry[$0]) },
            bundleIdentifierForProcess: { [pid_t(10): "com.openai.codex"][$0] }
        )

        XCTAssertNil(service.hostBundleIdentifier(hosting: 30))
    }

    func testCodexDesktopSessionHostedByCodexAppOpensThreadURL() {
        let session = SessionData(sessionId: "thread-123", provider: .codex, cwd: "/tmp/project")
        session.updateCodexRuntime(processId: 30, origin: .desktop)
        var openedURLs: [URL] = []
        var activatedProcessIds: [pid_t] = []
        let service = makeService(
            openURL: { url in
                openedURLs.append(url)
                return true
            },
            processSnapshot: { self.makeSnapshot(parentProcessId: Self.terminalAncestry[$0]) },
            bundleIdentifierForProcess: { [pid_t(10): "com.openai.codex"][$0] },
            activateProcess: { processId in
                activatedProcessIds.append(processId)
                return true
            }
        )

        let didJump = service.jump(to: session)

        XCTAssertTrue(didJump)
        XCTAssertEqual(openedURLs.map(\.absoluteString), ["codex://threads/thread-123"])
        XCTAssertTrue(activatedProcessIds.isEmpty)
    }

    func testCodexDesktopSessionWithoutProcessIdOpensThreadURL() {
        let session = SessionData(sessionId: "thread-123", provider: .codex, cwd: "/tmp/project")
        session.updateCodexRuntime(processId: nil, origin: .desktop)
        var openedURLs: [URL] = []
        var activatedProcessIds: [pid_t] = []
        let service = makeService(
            openURL: { url in
                openedURLs.append(url)
                return true
            },
            processSnapshot: { self.makeSnapshot(parentProcessId: Self.terminalAncestry[$0]) },
            bundleIdentifierForProcess: { Self.t3CodeBundles[$0] },
            activateProcess: { processId in
                activatedProcessIds.append(processId)
                return true
            }
        )

        let didJump = service.jump(to: session)

        XCTAssertTrue(didJump)
        XCTAssertEqual(openedURLs.map(\.absoluteString), ["codex://threads/thread-123"])
        XCTAssertTrue(activatedProcessIds.isEmpty)
    }

    private func makeService(
        openURL: @escaping (URL) -> Bool = { _ in true },
        processSnapshot: @escaping @MainActor (pid_t) -> TerminalJumpService.ProcessSnapshot? = { _ in nil },
        bundleIdentifierForProcess: @escaping @MainActor (pid_t) -> String? = { _ in nil },
        activateProcess: @escaping @MainActor (pid_t) -> Bool = { _ in true },
        activateApplication: @escaping @MainActor (String) -> Bool = { _ in false },
        tabFocusAction: @escaping @MainActor (pid_t, pid_t) -> (@MainActor () async -> Void)? = { _, _ in nil },
        t3ThreadOpenAction: @escaping @MainActor (SessionData) -> (@MainActor () async -> Bool)? = { _ in nil },
        rexPaneFocusAction: @escaping @MainActor (SessionData) -> (@MainActor () async -> Void)? = { _ in nil }
    ) -> TerminalJumpService {
        TerminalJumpService(
            openURL: openURL,
            processSnapshot: processSnapshot,
            bundleIdentifierForProcess: bundleIdentifierForProcess,
            activateProcess: activateProcess,
            activateApplication: activateApplication,
            tabFocusAction: tabFocusAction,
            t3ThreadOpenAction: t3ThreadOpenAction,
            rexPaneFocusAction: rexPaneFocusAction
        )
    }

    private func makeService(activateProcess: @escaping @MainActor (pid_t) -> Bool) -> TerminalJumpService {
        makeService(
            openURL: { _ in true },
            processSnapshot: { _ in nil },
            bundleIdentifierForProcess: { _ in nil },
            activateProcess: activateProcess
        )
    }

    private func makeSnapshot(parentProcessId: pid_t?) -> TerminalJumpService.ProcessSnapshot? {
        guard let parentProcessId else { return nil }

        return TerminalJumpService.ProcessSnapshot(parentProcessId: parentProcessId)
    }

    private static let terminalAncestry: [pid_t: pid_t] = [30: 20, 20: 10, 10: 1]
    private static let terminalBundles: [pid_t: String] = [10: "com.apple.Terminal"]
    private static let t3CodeBundles: [pid_t: String] = [10: "com.t3tools.t3code"]
    private static let devinDesktopBundles: [pid_t: String] = [10: "com.exafunction.windsurf"]
}
