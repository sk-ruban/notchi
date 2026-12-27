import Foundation
import XCTest
@testable import notchi

final class CodexHookStatusServiceTests: XCTestCase {
    private let command = "/Users/test/.codex/hooks/notchi-codex-hook.sh"

    func testInstalledAndEnabledHooksStillRequireTrust() throws {
        let response = try response(trust: ["untrusted", "untrusted", "untrusted"])
        XCTAssertEqual(CodexHookStatusService.readiness(from: response, command: command), .needsApproval)
    }

    func testEveryHookMustBeApproved() throws {
        for index in 0..<3 {
            var trust = ["trusted", "trusted", "trusted"]
            trust[index] = "untrusted"
            XCTAssertEqual(CodexHookStatusService.readiness(from: try response(trust: trust), command: command), .needsApproval)
        }
    }

    func testModifiedDefinitionNeedsApprovalAgain() throws {
        XCTAssertEqual(
            CodexHookStatusService.readiness(from: try response(trust: ["trusted", "modified", "trusted"]), command: command),
            .needsApproval
        )
    }

    func testTrustedAndManagedHooksAreApproved() throws {
        XCTAssertEqual(
            CodexHookStatusService.readiness(from: try response(trust: ["trusted", "managed", "trusted"]), command: command),
            .approved
        )
    }

    func testDisabledHookIsNotApproved() throws {
        XCTAssertEqual(CodexHookStatusService.readiness(from: try response(enabled: false), command: command), .disabled)
    }

    func testMissingHookIsNotApproved() throws {
        XCTAssertEqual(CodexHookStatusService.readiness(from: try response(count: 2), command: command), .notRegistered)
    }

    func testUnrelatedCommandWithSameFilenameDoesNotCount() throws {
        XCTAssertEqual(
            CodexHookStatusService.readiness(from: try response(), command: "/another/notchi-codex-hook.sh"),
            .notRegistered
        )
    }

    func testUnknownTrustAndUnsupportedProtocolRemainUnverified() throws {
        XCTAssertEqual(
            CodexHookStatusService.readiness(from: try response(trust: ["trusted", "newStatus", "trusted"]), command: command),
            .unverified
        )
        for json in ["not JSON", "{}", #"{"id":2,"error":{"code":-32601,"message":"Unknown method"}}"#] {
            XCTAssertEqual(CodexHookStatusService.readiness(from: Data(json.utf8), command: command), .unverified)
        }
    }

    func testWarningsAboutOtherHooksDoNotHideApproval() throws {
        let warning = "loading hooks from both ~/.codex/hooks.json and ~/.codex/config.toml; prefer a single representation for this layer"
        XCTAssertEqual(CodexHookStatusService.readiness(from: try response(warnings: [warning]), command: command), .approved)
    }

    func testWarningsAboutOtherHooksDoNotHideMissingApproval() throws {
        let warning = "skipping prompt hook in ~/.codex/hooks.json: prompt hooks are not supported yet"
        XCTAssertEqual(
            CodexHookStatusService.readiness(from: try response(trust: ["untrusted", "trusted", "trusted"], warnings: [warning]), command: command),
            .needsApproval
        )
    }

    func testUnreadableCodexConfigIsReportedAsInvalidConfig() throws {
        let error = ["path": "/Users/test", "message": "/Users/test/.codex/config.toml:1:9: string values must be quoted"]
        XCTAssertEqual(
            CodexHookStatusService.readiness(from: try response(count: 0, errors: [error]), command: command),
            .invalidConfig
        )
    }

    func testDesktopExecutableIsPreferredWithoutPATH() {
        let home = URL(fileURLWithPath: "/Users/test")
        let candidates = CodexHookStatusService.executableCandidates(home: home, path: "")
        let available: Set<String> = ["/Applications/ChatGPT.app/Contents/Resources/codex", "/opt/homebrew/bin/codex"]
        XCTAssertEqual(
            CodexHookStatusService.resolveExecutable(candidates: candidates, isExecutable: available.contains)?.path,
            "/Applications/ChatGPT.app/Contents/Resources/codex"
        )
        XCTAssertNil(CodexHookStatusService.resolveExecutable(candidates: candidates, isExecutable: { _ in false }))
    }

    func testBundledCLIDirectoryIsFoundBeforeStandaloneCLI() {
        let bundledCLI = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"
        let candidates = CodexHookStatusService.executableCandidates(home: URL(fileURLWithPath: "/Users/test"), path: "")
        let available: Set<String> = [bundledCLI, "/opt/homebrew/bin/codex"]
        XCTAssertEqual(
            CodexHookStatusService.resolveExecutable(candidates: candidates, isExecutable: available.contains)?.path,
            bundledCLI
        )
        let legacyCLI = "/Applications/ChatGPT.app/Contents/Resources/codex"
        XCTAssertEqual(
            CodexHookStatusService.resolveExecutable(candidates: candidates, isExecutable: available.union([legacyCLI]).contains)?.path,
            legacyCLI
        )
    }

    func testMovedApplicationAndCLIOnlyInstallationsAreFound() {
        let moved = URL(fileURLWithPath: "/Volumes/Apps/Codex.app")
        let candidates = CodexHookStatusService.executableCandidates(applicationURLs: [moved], path: "/custom/bin:relative/bin")
        XCTAssertEqual(candidates.first, moved.appendingPathComponent("Contents/Resources/codex"))
        XCTAssertEqual(
            CodexHookStatusService.resolveExecutable(candidates: candidates, isExecutable: { $0 == "/custom/bin/codex" })?.path,
            "/custom/bin/codex"
        )
        XCTAssertFalse(candidates.contains { $0.path.contains("relative/bin") })
    }

    func testLaunchCommandQuotesPathsAndDoesNotBypassTrust() {
        let executable = URL(fileURLWithPath: "/Users/Pat's Apps/$(touch nope)/codex")
        let setup = CodexHookSetup(executableURL: executable, readiness: .needsApproval)
        XCTAssertEqual(setup.launchCommand, "'/Users/Pat'\\''s Apps/$(touch nope)/codex'")
        let script = CodexHookStatusService.launcherContents(executable: executable, home: URL(fileURLWithPath: "/Users/Pat Test"))
        XCTAssertTrue(script.contains("cd '/Users/Pat Test' || exit 1"))
        XCTAssertTrue(script.contains("exec '/Users/Pat'\\''s Apps/$(touch nope)/codex'"))
        XCTAssertFalse(script.contains("bypass"))
    }

    func testStatusQueryCompletesHandshakeWithoutStartingAThread() throws {
        let executable = try fixture("""
        import json, sys
        initialize = json.loads(sys.stdin.readline())
        assert initialize['method'] == 'initialize'
        print(json.dumps({'id': initialize['id'], 'result': {}}), flush=True)
        assert json.loads(sys.stdin.readline())['method'] == 'initialized'
        query = json.loads(sys.stdin.readline())
        assert query['method'] == 'hooks/list'
        print(json.dumps({'method': 'unrelated/notification'}), flush=True)
        print(json.dumps({'id': query['id'], 'result': {'data': []}}), flush=True)
        sys.stdin.read()
        """)
        let data = try XCTUnwrap(
            CodexHookStatusService.queryHooks(executable: executable, timeout: 2),
            fixtureDiagnostics(executable)
        )
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["id"] as? Int, 2)
        XCTAssertNotNil(object["result"])
    }

    func testApproveTrustsOnlyNotchisUnapprovedHooks() throws {
        let executable = try approvalFixture(savesApprovals: true)

        let readiness = CodexHookStatusService.approve(executable: executable, command: command)

        XCTAssertEqual(readiness, .approved)
        let saved = try Data(contentsOf: executable.deletingLastPathComponent().appendingPathComponent("edits.json"))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: saved) as? NSArray, [[
            "keyPath": "hooks.state",
            "mergeStrategy": "upsert",
            "value": ["start-key": ["trusted_hash": "sha256:start"], "stop-key": ["trusted_hash": "sha256:stop"]],
        ]] as NSArray)
    }

    func testApproveReportsStillNeedingApprovalWhenCodexDoesNotSaveIt() throws {
        let executable = try approvalFixture(savesApprovals: false)
        XCTAssertEqual(CodexHookStatusService.approve(executable: executable, command: command), .needsApproval)
    }

    func testHungStatusQueryHasBoundedTimeout() throws {
        let executable = try fixture("import time\ntime.sleep(30)")
        // Date would also count time the Mac spends asleep mid-test.
        let started = SuspendingClock.now
        XCTAssertNil(CodexHookStatusService.queryHooks(executable: executable, timeout: 0.1))
        XCTAssertLessThan(started.duration(to: .now), .seconds(2))
    }

    func testFailedInitializationReturnsNoApproval() throws {
        let executable = try fixture("""
        import json, sys
        sys.stdin.readline()
        print(json.dumps({'id': 1, 'error': {'message': 'unsupported'}}), flush=True)
        """)
        XCTAssertNil(CodexHookStatusService.queryHooks(executable: executable, timeout: 2))
    }

    func testRuntimeExitingBeforeReadingInputDoesNotCrashTheApp() throws {
        let executable = try fixture("import sys\nsys.exit(1)")
        XCTAssertNil(CodexHookStatusService.queryHooks(executable: executable, timeout: 2))
    }

    /// A stand-in Codex with another tool's unapproved hook, notchi's prompt hook approved, and its other two not.
    private func approvalFixture(savesApprovals: Bool) throws -> URL {
        try fixture("""
        import json, os, sys
        hooks = [
            {'key': 'other-key', 'eventName': 'stop', 'command': '/tmp/other.sh', 'currentHash': 'sha256:other', 'trustStatus': 'untrusted'},
            {'key': 'start-key', 'eventName': 'sessionStart', 'command': '\(command)', 'currentHash': 'sha256:start', 'trustStatus': 'untrusted'},
            {'key': 'prompt-key', 'eventName': 'userPromptSubmit', 'command': '\(command)', 'currentHash': 'sha256:prompt', 'trustStatus': 'trusted'},
            {'key': 'stop-key', 'eventName': 'stop', 'command': '\(command)', 'currentHash': 'sha256:stop', 'trustStatus': 'modified'},
        ]
        for line in sys.stdin:
            message = json.loads(line)
            method = message['method']
            if method == 'initialized':
                continue
            result = {}
            if method == 'hooks/list':
                result = {'data': [{'hooks': [dict(hook, enabled=True) for hook in hooks], 'warnings': [], 'errors': []}]}
            elif method == 'config/batchWrite':
                edits = message['params']['edits']
                with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'edits.json'), 'w') as saved:
                    json.dump(edits, saved)
                for hook in hooks:
                    if \(savesApprovals ? "True" : "False") and hook['key'] in edits[0]['value']:
                        hook['trustStatus'] = 'trusted'
            print(json.dumps({'id': message['id'], 'result': result}), flush=True)
        """)
    }

    private func fixture(_ source: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("codex")
        let script = directory.appendingPathComponent("server.py")
        try (source + "\n").write(to: script, atomically: true, encoding: .utf8)
        // The Xcode test host environment (DYLD_*, SDKROOT) crashes the /usr/bin/python3 shim on
        // CI, so run python with the same clean environment as the hook isolation tests.
        let launcher = """
        #!/bin/sh
        exec /usr/bin/env -i PATH=/usr/bin:/bin HOME="$HOME" \
            /usr/bin/python3 -I "$(dirname "$0")/server.py" 2>"$(dirname "$0")/stderr.log"

        """
        try launcher.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return executable
    }

    private func fixtureDiagnostics(_ executable: URL) -> String {
        let log = executable.deletingLastPathComponent().appendingPathComponent("stderr.log")
        let stderr = (try? String(contentsOf: log, encoding: .utf8)) ?? "<no stderr captured>"
        return "fixture stderr: \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    private func response(
        trust: [String] = ["trusted", "trusted", "trusted"],
        enabled: Bool = true,
        count: Int = 3,
        warnings: [String] = [],
        errors: [[String: String]] = []
    ) throws -> Data {
        let events = ["sessionStart", "userPromptSubmit", "stop"]
        let hooks: [[String: Any]] = (0..<count).map {
            ["eventName": events[$0], "command": command, "enabled": enabled, "trustStatus": trust[$0]]
        }
        return try JSONSerialization.data(withJSONObject: [
            "id": 2,
            "result": ["data": [["hooks": hooks, "warnings": warnings, "errors": errors]]],
        ])
    }
}
