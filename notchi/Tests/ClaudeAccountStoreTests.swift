import Foundation
import XCTest
@testable import notchi

@MainActor
final class ClaudeAccountStoreTests: XCTestCase {
    private var home: URL!
    private var defaults: UserDefaults!
    private var defaultsSuiteName: String!
    private var claudeHooksEnabled = true
    private var sharedScriptRemovals = 0
    private var addHooksSucceeds = true
    private var removeHooksSucceeds = true
    private var accountsWithHooks: Set<String> = []
    private var addedHooks: [String] = []
    private var removedHooks: [String] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClaudeAccountStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defaultsSuiteName = "ClaudeAccountStoreTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        try super.tearDownWithError()
    }

    @discardableResult
    private func makeAccount(_ name: String, marker: String = "projects") throws -> URL {
        let directory = home.appendingPathComponent(name, isDirectory: true)
        let markerURL = directory.appendingPathComponent(marker)
        if marker.hasSuffix(".json") {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: markerURL)
        } else {
            try FileManager.default.createDirectory(at: markerURL, withIntermediateDirectories: true)
        }
        return directory
    }

    /// Only `refresh` reads hooks through the default check, which it does on the main thread.
    private func makeStore(
        defaultFolder: String = ".claude",
        hasNotchiHooks: (@Sendable (URL) -> Bool)? = nil,
        refreshes: Bool = true
    ) -> ClaudeAccountStore {
        let store = ClaudeAccountStore(
            home: home,
            defaultDirectory: { [home] in home!.appendingPathComponent(defaultFolder, isDirectory: true) },
            defaults: defaults,
            setClaudeHooksEnabled: { [unowned self] enabled in claudeHooksEnabled = enabled },
            removeSharedScript: { [unowned self] in sharedScriptRemovals += 1 },
            hasNotchiHooks: hasNotchiHooks ?? { [unowned self] directory in
                MainActor.assumeIsolated { accountsWithHooks.contains(directory.lastPathComponent) }
            },
            addHooks: { [unowned self] directory in
                guard addHooksSucceeds else { return false }
                addedHooks.append(directory.lastPathComponent)
                accountsWithHooks.insert(directory.lastPathComponent)
                return true
            },
            removeHooks: { [unowned self] directory in
                guard removeHooksSucceeds else { return }
                removedHooks.append(directory.lastPathComponent)
                accountsWithHooks.remove(directory.lastPathComponent)
            },
            accountsDidChange: { _ in },
            costAccountsDidChange: { _ in }
        )
        if refreshes { store.refresh() }
        return store
    }

    private func account(_ folder: String, in store: ClaudeAccountStore) throws -> ClaudeAccount {
        try XCTUnwrap(store.accounts.first { $0.directory.lastPathComponent == folder })
    }

    // MARK: - Sign-ins

    func testDefaultAccountKeepsItsSignInDetailsInTheHomeFolder() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        let store = makeStore()

        let files = try [".claude", ".claude-personal"].map { store.settingsFile(for: try account($0, in: store)).path }

        XCTAssertEqual(files, ["\(home.path)/.claude.json", "\(home.path)/.claude-personal/.claude.json"])
    }

    func testDefaultAccountInAFolderOfItsOwnKeepsItsSignInDetailsThere() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-work")
        let store = makeStore(defaultFolder: ".claude-work")

        let files = try [".claude-work", ".claude"].map { store.settingsFile(for: try account($0, in: store)).path }

        XCTAssertEqual(files, ["\(home.path)/.claude-work/.claude.json", "\(home.path)/.claude.json"])
    }

    func testFolderNamedInASessionHasItsSignInDetailsEvenIfItIsTheUsualOne() throws {
        // As with CLAUDE_CONFIG_DIR=~/.claude, which makes Claude Code keep them in the folder after all.
        let folder = try makeAccount(".claude")
        let store = makeStore()

        store.noteSession(directory: folder, rawConfigDir: folder.path)

        XCTAssertEqual(store.settingsFile(for: try account(".claude", in: store)).path, "\(home.path)/.claude/.claude.json")
    }

    // MARK: - Finding accounts

    func testDefaultAccountIsListedFirst() throws {
        try makeAccount(".claude-personal", marker: ".claude.json")
        try makeAccount(".claude")

        XCTAssertEqual(makeStore().accounts.map(\.directory.lastPathComponent), [".claude", ".claude-personal"])
    }

    func testFoldersWithoutClaudeDataAreNotAccounts() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-server-commander", marker: "config.json")

        XCTAssertEqual(makeStore().accounts.map(\.directory.lastPathComponent), [".claude"])
    }

    func testSessionFromAFolderOutsideHomeAddsThatAccount() throws {
        try makeAccount(".claude")
        let elsewhere = home.appendingPathComponent("work/claude-config", isDirectory: true)
        let store = makeStore()

        store.noteSession(directory: elsewhere, rawConfigDir: elsewhere.path)

        XCTAssertEqual(store.account(forSessionDirectory: elsewhere)?.directory.path, elsewhere.path)
    }

    func testAccountSwitchedOnOutsideHomeIsListedAfterARestart() throws {
        try makeAccount(".claude")
        let elsewhere = home.appendingPathComponent("work/claude-config", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let firstRun = makeStore()
        firstRun.noteSession(directory: elsewhere, rawConfigDir: elsewhere.path)
        firstRun.setNotchiEnabled(true, for: try XCTUnwrap(firstRun.account(forSessionDirectory: elsewhere)))

        XCTAssertNotNil(makeStore().account(forSessionDirectory: elsewhere))
    }

    func testSessionWithoutAFolderBelongsToTheDefaultAccount() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")

        XCTAssertEqual(makeStore().account(forSessionDirectory: nil)?.directory.lastPathComponent, ".claude")
    }

    // MARK: - Refreshing at launch

    nonisolated private static let accountRunningNotchi = ".claude-work"
    private static let scanTimeout: TimeInterval = 60

    func testBackgroundRefreshListsTheAccountsRunningNotchi() async throws {
        try makeAccount(".claude")
        try makeAccount(Self.accountRunningNotchi)
        let store = makeStore(hasNotchiHooks: { $0.lastPathComponent == Self.accountRunningNotchi }, refreshes: false)

        await store.refreshInBackground()

        XCTAssertEqual(store.accounts.filter(\.isNotchiEnabled).map(\.directory.lastPathComponent), [Self.accountRunningNotchi])
    }

    func testBackgroundRefreshReadsHooksOffTheMainThread() async throws {
        nonisolated final class ThreadRecorder: @unchecked Sendable {
            var sawMainThread: Bool?
        }
        try makeAccount(".claude")
        let recorder = ThreadRecorder()
        let store = makeStore(
            hasNotchiHooks: { _ in
                recorder.sawMainThread = Thread.isMainThread
                return false
            },
            refreshes: false
        )

        await store.refreshInBackground()

        XCTAssertEqual(recorder.sawMainThread, false)
    }

    // A session noted while the launch scan is still reading must not be dropped when that older scan lands.
    func testBackgroundRefreshKeepsASessionNotedWhileItWasReading() async throws {
        try makeAccount(".claude")
        let elsewhere = home.appendingPathComponent("work/claude-config", isDirectory: true)
        let scanStarted = expectation(description: "background scan reads hooks")
        scanStarted.assertForOverFulfill = false
        let release = DispatchSemaphore(value: 0)
        let store = makeStore(
            hasNotchiHooks: { _ in
                guard !Thread.isMainThread else { return false }
                scanStarted.fulfill()
                release.wait()
                release.signal()
                return false
            },
            refreshes: false
        )
        let backgroundRefresh = Task { await store.refreshInBackground() }
        await fulfillment(of: [scanStarted], timeout: Self.scanTimeout)

        store.noteSession(directory: elsewhere, rawConfigDir: elsewhere.path)
        release.signal()
        await backgroundRefresh.value

        XCTAssertEqual(store.account(forSessionDirectory: elsewhere)?.directory.path, elsewhere.path)
    }

    // A default-account hook event can arrive before the launch refresh has listed any accounts.
    func testDefaultSessionNotedBeforeTheLaunchRefreshIsTheMostRecentAccount() async throws {
        try makeAccount(".claude")
        try makeAccount(Self.accountRunningNotchi)
        let store = makeStore(hasNotchiHooks: { _ in false }, refreshes: false)

        store.noteSession(directory: nil, rawConfigDir: nil)
        await store.refreshInBackground()

        XCTAssertEqual(store.mostRecentlyActiveAccount?.directory.lastPathComponent, ".claude")
    }

    // MARK: - Names and colors

    func testDefaultAccountIsNamedDefault() throws {
        try makeAccount(".claude")

        XCTAssertEqual(try account(".claude", in: makeStore()).name, "Default")
    }

    func testOtherAccountsAreNamedAfterTheirFolder() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        try makeAccount(".claude_my-team")
        let store = makeStore()

        XCTAssertEqual(
            [try account(".claude-personal", in: store).name, try account(".claude_my-team", in: store).name],
            ["Personal", "My Team"]
        )
    }

    func testRenamedAccountKeepsItsNameAcrossLaunches() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        makeStore().rename(try account(".claude-personal", in: makeStore()), to: "Side projects")

        XCTAssertEqual(try account(".claude-personal", in: makeStore()).name, "Side projects")
    }

    func testRenamingToBlankGoesBackToTheFolderName() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        let store = makeStore()
        store.rename(try account(".claude-personal", in: store), to: "Side projects")

        store.rename(try account(".claude-personal", in: store), to: "   ")

        XCTAssertEqual(try account(".claude-personal", in: store).name, "Personal")
    }

    func testSavingAnUnchangedNameKeepsFollowingTheFolderName() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        let store = makeStore()

        store.rename(try account(".claude-personal", in: store), to: "Personal")

        XCTAssertNil(ClaudeAccountStore.preferences(in: defaults).values.first?.name)
    }

    func testAnAccountKeepsItsColorWhenANewAccountAppears() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        let colorBefore = try account(".claude-personal", in: makeStore()).color
        try makeAccount(".claude-alpha")

        XCTAssertEqual(try account(".claude-personal", in: makeStore()).color, colorBefore)
    }

    func testAccountsStartWithTheFirstPaletteColorsInOrder() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        try makeAccount(".claude-work")

        XCTAssertEqual(makeStore().accounts.map(\.color), [.orange, .blue, .green])
    }

    func testChosenColorIsKeptAcrossLaunches() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        let chosen = ClaudeAccountColor.pink
        makeStore().setColor(chosen, for: try account(".claude-personal", in: makeStore()))

        XCTAssertEqual(try account(".claude-personal", in: makeStore()).color, chosen)
    }

    // MARK: - notchi per account

    func testSwitchingOnAnAccountAddsNotchiHooksThere() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        let store = makeStore()

        store.setNotchiEnabled(true, for: try account(".claude-personal", in: store))

        XCTAssertEqual(addedHooks, [".claude-personal"])
    }

    func testSwitchingOnAnAccountIsRememberedForReinstalls() throws {
        try makeAccount(".claude")
        let personal = try makeAccount(".claude-personal")
        let store = makeStore()

        store.setNotchiEnabled(true, for: try account(".claude-personal", in: store))

        XCTAssertEqual(
            ClaudeAccountStore.accountDirectoriesWithNotchi(in: defaults).map(\.path),
            [personal.resolvingSymlinksInPath().path]
        )
    }

    func testSwitchingOffAnAccountRemovesNotchiHooksThere() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        accountsWithHooks = [".claude-personal"]
        let store = makeStore()

        store.setNotchiEnabled(false, for: try account(".claude-personal", in: store))

        XCTAssertEqual(removedHooks, [".claude-personal"])
    }

    func testAccountShowsSwitchedOnWhenItsSettingsRunNotchi() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        accountsWithHooks = [".claude-personal"]

        XCTAssertTrue(try account(".claude-personal", in: makeStore()).isNotchiEnabled)
    }

    func testDefaultAccountCanBeSwitchedOffOnItsOwn() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        accountsWithHooks = [".claude", ".claude-personal"]
        let store = makeStore()

        store.setNotchiEnabled(false, for: try account(".claude", in: store))

        XCTAssertEqual(store.accounts.map(\.isNotchiEnabled), [false, true])
    }

    func testSwitchingOnAnAccountTurnsClaudeHooksOn() throws {
        try makeAccount(".claude")
        claudeHooksEnabled = false
        let store = makeStore()

        store.setNotchiEnabled(true, for: try account(".claude", in: store))

        XCTAssertTrue(claudeHooksEnabled)
    }

    func testSwitchingOffTheLastAccountTurnsClaudeHooksOff() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        accountsWithHooks = [".claude-personal"]
        let store = makeStore()

        store.setNotchiEnabled(false, for: try account(".claude-personal", in: store))

        XCTAssertFalse(claudeHooksEnabled)
    }

    func testSwitchingOffTheLastAccountRemovesTheSharedScript() throws {
        try makeAccount(".claude")
        accountsWithHooks = [".claude"]
        let store = makeStore()

        store.setNotchiEnabled(false, for: try account(".claude", in: store))

        XCTAssertEqual(sharedScriptRemovals, 1)
    }

    func testSwitchingOffOneOfTwoAccountsKeepsClaudeHooksOn() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        accountsWithHooks = [".claude", ".claude-personal"]
        let store = makeStore()

        store.setNotchiEnabled(false, for: try account(".claude-personal", in: store))

        XCTAssertTrue(claudeHooksEnabled)
    }

    func testSwitchingOffOneOfTwoAccountsKeepsTheSharedScript() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        accountsWithHooks = [".claude", ".claude-personal"]
        let store = makeStore()

        store.setNotchiEnabled(false, for: try account(".claude-personal", in: store))

        XCTAssertEqual(sharedScriptRemovals, 0)
    }

    func testFailedSwitchOnLeavesTheAccountOff() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        addHooksSucceeds = false
        let store = makeStore()

        XCTAssertFalse(store.setNotchiEnabled(true, for: try account(".claude-personal", in: store)))
    }

    func testFailedSwitchOffReportsFailure() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        accountsWithHooks = [".claude", ".claude-personal"]
        removeHooksSucceeds = false
        let store = makeStore()

        XCTAssertFalse(store.setNotchiEnabled(false, for: try account(".claude-personal", in: store)))
    }

    func testAccountThatStartedRunningNotchiShowsOnWhenItsFirstSessionArrives() throws {
        try makeAccount(".claude")
        let work = try makeAccount(".claude-work")
        accountsWithHooks = [".claude"]
        let store = makeStore()
        accountsWithHooks.insert(".claude-work")

        store.noteSession(directory: work, rawConfigDir: work.path)

        XCTAssertTrue(store.showsAccountBadges)
    }

    // An account can run notchi without being in the saved list, e.g. one outside `~` seen in a session.
    func testSwitchingOffTheDefaultAccountKeepsItOffAtTheNextLaunch() throws {
        try makeAccount(".claude")
        let elsewhere = home.appendingPathComponent("work/claude-config", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        accountsWithHooks = [".claude", "claude-config"]
        ClaudeAccountStore.trackDefaultAccountIfNeeded(home.appendingPathComponent(".claude"), in: defaults)
        let store = makeStore()
        store.noteSession(directory: elsewhere, rawConfigDir: elsewhere.path)

        store.setNotchiEnabled(false, for: try account(".claude", in: store))

        let atNextLaunch = ClaudeAccountStore.accountsToInstall(
            defaultDirectory: home.appendingPathComponent(".claude"),
            migrated: [],
            in: defaults
        )
        XCTAssertEqual(atNextLaunch.map(\.lastPathComponent), ["claude-config"])
    }

    // MARK: - Usage

    // The first 8 hex digits of `printf '%s' "/Users/someone/.claude-work/" | shasum -a 256`.
    private static let reportedConfigDir = "/Users/someone/.claude-work/"
    private static let reportedConfigDirService = "Claude Code-credentials-fb460960"

    func testDefaultAccountReadsTheDefaultLogin() throws {
        try makeAccount(".claude")

        XCTAssertEqual(makeStore().usageAccount(for: try account(".claude", in: makeStore())), .default)
    }

    func testAccountReadsTheLoginNamedAfterTheConfigDirItsSessionsReport() throws {
        try makeAccount(".claude")
        let work = try makeAccount(".claude-work")
        let store = makeStore()

        store.noteSession(directory: work, rawConfigDir: Self.reportedConfigDir)

        XCTAssertEqual(store.usageAccount(for: try account(".claude-work", in: store)).credentialsService, Self.reportedConfigDirService)
    }

    // The first 8 hex digits of `printf '%s' "/Users/someone/.claude-work" | shasum -a 256`.
    private static let respelledConfigDir = "/Users/someone/.claude-work"
    private static let respelledConfigDirService = "Claude Code-credentials-18cc900a"

    func testAccountFollowsALaterSessionThatSpellsItsConfigDirDifferently() throws {
        try makeAccount(".claude")
        let work = try makeAccount(".claude-work")
        let store = makeStore()
        store.noteSession(directory: work, rawConfigDir: Self.reportedConfigDir)

        store.noteSession(directory: work, rawConfigDir: Self.respelledConfigDir)

        XCTAssertEqual(store.usageAccount(for: try account(".claude-work", in: store)).credentialsService, Self.respelledConfigDirService)
    }

    func testALaterLoginForTheSameFolderKeepsItsOwnSavedUsageState() throws {
        try makeAccount(".claude")
        let work = try makeAccount(".claude-work")
        let store = makeStore()
        store.noteSession(directory: work, rawConfigDir: Self.reportedConfigDir)
        let firstLogin = store.usageAccount(for: try account(".claude-work", in: store)).storageSuffix

        store.noteSession(directory: work, rawConfigDir: Self.respelledConfigDir)

        XCTAssertNotEqual(store.usageAccount(for: try account(".claude-work", in: store)).storageSuffix, firstLogin)
    }

    func testReportedConfigDirIsRememberedAcrossLaunches() throws {
        try makeAccount(".claude")
        let work = try makeAccount(".claude-work")
        makeStore().noteSession(directory: work, rawConfigDir: Self.reportedConfigDir)

        let store = makeStore()

        XCTAssertEqual(store.usageAccount(for: try account(".claude-work", in: store)).credentialsService, Self.reportedConfigDirService)
    }

    func testAccountWithoutSessionsReadsTheLoginNamedAfterItsFolder() throws {
        try makeAccount(".claude")
        let work = try makeAccount(".claude-work")
        let store = makeStore()

        XCTAssertEqual(
            store.usageAccount(for: try account(".claude-work", in: store)).credentialsService,
            KeychainManager.claudeCredentialsService(forConfigDir: work.path)
        )
    }

    func testDefaultAccountWithAConfigDirKeepsItsUsageStateApart() throws {
        let defaultFolder = try makeAccount(".claude")
        let store = makeStore()

        store.noteSession(directory: defaultFolder, rawConfigDir: defaultFolder.path)

        XCTAssertNotNil(store.usageAccount(for: try account(".claude", in: store)).storageSuffix)
    }

    func testDefaultAccountReadsTheDefaultLoginAgainAfterASessionWithoutAConfigDir() throws {
        let defaultFolder = try makeAccount(".claude")
        let store = makeStore()
        store.noteSession(directory: defaultFolder, rawConfigDir: defaultFolder.path)

        store.noteSession(directory: defaultFolder, rawConfigDir: nil)

        XCTAssertEqual(store.usageAccount(for: try account(".claude", in: store)), .default)
    }

    func testAccountsKeepTheirUsageStateApart() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-work")
        let store = makeStore()

        XCTAssertNotNil(store.usageAccount(for: try account(".claude-work", in: store)).storageSuffix)
    }

    func testMostRecentlyActiveAccountFollowsTheLatestSession() throws {
        try makeAccount(".claude")
        let work = try makeAccount(".claude-work")
        let store = makeStore()
        store.noteSession(directory: home.appendingPathComponent(".claude"), rawConfigDir: nil)

        store.noteSession(directory: work, rawConfigDir: Self.reportedConfigDir)

        XCTAssertEqual(store.mostRecentlyActiveAccount?.directory.lastPathComponent, ".claude-work")
    }

    // MARK: - Launch install

    func testFirstLaunchAfterUpdateInstallsTheDefaultAccount() {
        let defaultDirectory = home.appendingPathComponent(".claude")

        let accounts = ClaudeAccountStore.accountsToInstall(defaultDirectory: defaultDirectory, migrated: [], in: defaults)

        XCTAssertEqual(accounts.map(\.lastPathComponent), [".claude"])
    }

    func testLaunchAfterEveryAccountWasSwitchedOffInstallsNone() throws {
        try makeAccount(".claude")
        accountsWithHooks = [".claude"]
        ClaudeAccountStore.trackDefaultAccountIfNeeded(home.appendingPathComponent(".claude"), in: defaults)
        let store = makeStore()
        store.setNotchiEnabled(false, for: try account(".claude", in: store))

        let accounts = ClaudeAccountStore.accountsToInstall(
            defaultDirectory: home.appendingPathComponent(".claude"),
            migrated: [],
            in: defaults
        )

        XCTAssertEqual(accounts, [])
    }

    func testLaunchAdoptsAccountsAlreadyRunningNotchi() {
        let defaultDirectory = home.appendingPathComponent(".claude")
        let personal = home.appendingPathComponent(".claude-personal")

        let accounts = ClaudeAccountStore.accountsToInstall(defaultDirectory: defaultDirectory, migrated: [personal], in: defaults)

        XCTAssertEqual(accounts.map(\.lastPathComponent).sorted(), [".claude", ".claude-personal"])
    }

    // MARK: - Badges

    func testBadgesAreHiddenWithOneAccountSwitchedOn() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        accountsWithHooks = [".claude"]

        XCTAssertFalse(makeStore().showsAccountBadges)
    }

    func testBadgesShowWithTwoAccountsSwitchedOn() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        accountsWithHooks = [".claude", ".claude-personal"]

        XCTAssertTrue(makeStore().showsAccountBadges)
    }

    func testOnlySessionsOfThisMacGetAnAccountBadge() throws {
        try makeAccount(".claude")
        try makeAccount(".claude-personal")
        accountsWithHooks = [".claude", ".claude-personal"]
        let store = makeStore()
        let local = SessionData(sessionId: "local", provider: .claude, cwd: "/tmp")
        let remote = SessionData(sessionId: "remote", provider: .claude, cwd: "")
        remote.updateT3RemoteThread(T3RemoteThread(id: "remote", title: "Fix it", providerInstanceId: "claudeAgent", status: "running")
            .info(environmentId: "env-mini"))

        XCTAssertEqual(store.badgeAccount(for: local)?.directory.lastPathComponent, ".claude")
        XCTAssertNil(store.badgeAccount(for: remote))
    }
}
