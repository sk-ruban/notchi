import AppKit
import os.log
import Sparkle
import SwiftUI

private let logger = Logger(subsystem: "com.ruban.notchi", category: "AppDelegate")

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    private var notchPanel: NotchPanel?
    private let windowHeightSlack: CGFloat = 50
    private var observedPanelScale = AppSettings.expandedPanelScale
    private var observedExpandOnHover = AppSettings.expandOnHover
    private let integrationCoordinator = IntegrationCoordinator.shared
    private let globalShortcutService = GlobalShortcutService.shared
    private var minimizeShortcutMonitor: Any?
    private var defaultsObserverToken: NSObjectProtocol?
    private var presentationOptionsObservation: NSKeyValueObservation?

    private var updaterStarted = false
    private var temporarilyRegularForUpdateSession = false
    private lazy var standardUserDriver = SPUStandardUserDriver(
        hostBundle: .main,
        delegate: self
    )
    private lazy var updateUserDriver = NotchiUpdateUserDriver(
        standardUserDriver: standardUserDriver,
        shouldHandleUpdaterErrorsInline: { UpdateManager.shared.shouldHandleUpdaterErrorInline },
        didBeginUpdateCheck: { cancellation in
            UpdateManager.shared.beginChecking(cancellation: cancellation)
        },
        didFinishCustomSession: { [weak self] in
            UpdateManager.shared.finishUpdateSession()
            self?.restoreAccessoryModeIfNeeded()
        }
    )
    private lazy var updater = SPUUpdater(
        hostBundle: .main,
        applicationBundle: .main,
        userDriver: updateUserDriver,
        delegate: self
    )
    private var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Before anything reads the keychain. A key notchi can't read then fails quietly, instead of asking for a password.
        LoginKeychain.calls.turnOffPasswordDialogs()
        AppSettings.registerDefaults()
        guard !isRunningTests else { return }

        NSApplication.shared.setActivationPolicy(.accessory)
        setupNotchWindow()
        globalShortcutService.start()
        installMinimizeShortcutGuard()
        observeScreenChanges()
        observePanelExpansionChanges()
        observeFullScreenChanges()
        observeWakeNotifications()
        startProviderServices()
        startUpdater()
    }

    // WHY: launch preparation and hook installation can run shell probes with
    // multi-second timeouts, so they must stay off the main thread to keep the
    // launch animation responsive. Usage polling starts afterwards so its CLI
    // probes reuse the cached config resolution.
    private func startProviderServices() {
        Task.detached(priority: .utility) { [integrationCoordinator] in
            integrationCoordinator.prepareForLaunch()
            integrationCoordinator.installHooksIfNeeded()
            await MainActor.run {
                NotificationCenter.default.post(name: .notchiLaunchHookInstallDidFinish, object: nil)
            }
            integrationCoordinator.start { event in
                NotchiStateMachine.shared.handleEvent(event)
            }
            await ClaudeUsageService.shared.startPolling()
            // Builds the account list after the hooks install, which also starts each other account's usage.
            await ClaudeAccountStore.shared.refreshInBackground()
            await CodexUsageService.shared.startPolling()
            await DevinUsageService.shared.startPolling()
            Task { @MainActor in
                // Both read their sign-in only once, so a keychain locked at launch would keep them off until the next one.
                await KeychainManager.waitUntilUnlocked()
                DevinCloudService.shared.startPolling()
                T3RemoteService.shared.start()
            }
            await ProviderStatusService.shared.startPolling()
            await CostHistoryStore.shared.start()
            await CostHistoryStore.sharedCodex.start()
            await CostHistoryStore.sharedDevin.start()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        removeMinimizeShortcutGuard()
        globalShortcutService.stop()
        integrationCoordinator.stop()
        ClaudeUsageService.shared.stopPolling()
        ClaudeUsageServices.shared.stopPolling()
        CodexUsageService.shared.stopPolling()
        DevinUsageService.shared.stopPolling()
        ProviderStatusService.shared.stopPolling()
        DevinCloudService.shared.stopPolling()
        T3RemoteService.shared.stop()
    }

    @MainActor private func setupNotchWindow() {
        ScreenSelector.shared.refreshScreens()
        guard let screen = ScreenSelector.shared.selectedScreen else { return }
        NotchPanelManager.shared.updateGeometry(for: screen)

        let panel = NotchPanel(frame: windowFrame(for: screen))

        let contentView = NotchContentView()
        let hostingView = NSHostingView(rootView: contentView)
        // The hosting view is pinned to the panel by constraints below; letting it also publish
        // its SwiftUI content's ideal and maximum size as constraints makes every animation
        // frame re-measure the whole notch view tree for Auto Layout.
        hostingView.sizingOptions = []

        let hitTestView = NotchHitTestView()
        hitTestView.panelManager = NotchPanelManager.shared
        hitTestView.addSubview(hostingView)
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            hostingView.topAnchor.constraint(equalTo: hitTestView.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: hitTestView.bottomAnchor),
            hostingView.leadingAnchor.constraint(equalTo: hitTestView.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: hitTestView.trailingAnchor),
        ])

        panel.contentView = hitTestView
        panel.orderFrontRegardless()
        AnimationVisibility.shared.start(observing: panel)

        self.notchPanel = panel
    }

    private func installMinimizeShortcutGuard() {
        guard minimizeShortcutMonitor == nil else { return }
        minimizeShortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  NSApp.activationPolicy() == .accessory,
                  notchPanel?.isVisible == true,
                  NotchPanel.isMiniaturizeShortcut(event) else {
                return event
            }

            return nil
        }
    }

    private func removeMinimizeShortcutGuard() {
        if let minimizeShortcutMonitor {
            NSEvent.removeMonitor(minimizeShortcutMonitor)
            self.minimizeShortcutMonitor = nil
        }
    }

    private func observeScreenChanges() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(repositionWindow),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    private func observePanelExpansionChanges() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handlePanelExpansionChange),
            name: .notchiPanelExpansionDidChange,
            object: nil
        )
        defaultsObserverToken = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.repositionWindowIfPanelScaleChanged()
                self?.refreshPanelTrackingAreasIfExpandOnHoverChanged()
            }
        }
    }

    private func repositionWindowIfPanelScaleChanged() {
        let scale = AppSettings.expandedPanelScale
        guard scale != observedPanelScale else { return }
        observedPanelScale = scale
        repositionWindow()
    }

    // Every defaults write in the process lands here, and rebuilding the tracking areas
    // can re-fire hover enter and exit, so only react to the one setting they read.
    private func refreshPanelTrackingAreasIfExpandOnHoverChanged() {
        let expandOnHover = AppSettings.expandOnHover
        guard expandOnHover != observedExpandOnHover else { return }
        observedExpandOnHover = expandOnHover
        refreshPanelTrackingAreas()
    }

    @objc private func handlePanelExpansionChange() {
        MainActor.assumeIsolated {
            refreshFullScreenHiding()
            refreshPanelTrackingAreas()
        }
    }

    private func refreshPanelTrackingAreas() {
        notchPanel?.contentView?.updateTrackingAreas()
    }

    private func observeFullScreenChanges() {
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(
                self,
                selector: #selector(refreshFullScreenHiding),
                name: name,
                object: nil
            )
        }
        presentationOptionsObservation = NSApp.observe(\.currentSystemPresentationOptions) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.refreshFullScreenHiding()
            }
        }
        refreshFullScreenHiding()
    }

    @objc private func refreshFullScreenHiding() {
        MainActor.assumeIsolated {
            guard let panel = notchPanel else { return }
            NotchPanelManager.shared.refreshFullScreenHiding()

            if NotchPanelManager.shared.isHiddenForFullScreen {
                panel.orderOut(nil)
            } else if !panel.isVisible {
                panel.orderFrontRegardless()
            }
        }
    }

    private func observeWakeNotifications() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleSystemWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    @objc private func repositionWindow() {
        MainActor.assumeIsolated {
            guard let panel = notchPanel else { return }
            ScreenSelector.shared.refreshScreens()
            guard let screen = ScreenSelector.shared.selectedScreen else { return }

            NotchPanelManager.shared.updateGeometry(for: screen)
            panel.setFrame(windowFrame(for: screen), display: true)
            panel.contentView?.updateTrackingAreas()
            refreshFullScreenHiding()
        }
    }

    @objc private func handleSystemWake() {
        MainActor.assumeIsolated {
            ClaudeUsageService.shared.startPolling(afterSystemWake: true)
            ClaudeUsageServices.shared.startPolling(afterSystemWake: true)
            Task { await CodexUsageService.shared.refreshFromAPI() }
            Task { await DevinUsageService.shared.refresh() }
            Task { await ProviderStatusService.shared.refresh() }
        }
    }

    private func windowFrame(for screen: NSScreen) -> NSRect {
        let screenFrame = screen.frame
        let windowHeight = NotchPanelManager.shared.panelRect.height + windowHeightSlack
        return NSRect(
            x: screenFrame.origin.x,
            y: screenFrame.maxY - windowHeight,
            width: screenFrame.width,
            height: windowHeight
        )
    }

    private func startUpdater() {
        guard !updaterStarted else { return }

        do {
            try updater.start()
        } catch {
            logger.error("Failed to start Sparkle updater: \(error.localizedDescription, privacy: .public)")
            return
        }
        UpdateManager.shared.setUpdater(updater)
        updaterStarted = true
    }

    private func presentUpdateUIIfNeeded() {
        guard NSApp.activationPolicy() != .regular else {
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        temporarilyRegularForUpdateSession = true
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func restoreAccessoryModeIfNeeded() {
        guard temporarilyRegularForUpdateSession else { return }
        temporarilyRegularForUpdateSession = false
        NSApp.setActivationPolicy(.accessory)
    }

}

extension Notification.Name {
    static let notchiLaunchHookInstallDidFinish = Notification.Name("notchiLaunchHookInstallDidFinish")
}

// MARK: - SPUUpdaterDelegate

extension AppDelegate {
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        UpdateManager.shared.updateFound(version: item.displayVersionString)
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        UpdateManager.shared.noUpdateFound()
    }

    func updater(
        _ updater: SPUUpdater,
        userDidMake choice: SPUUserUpdateChoice,
        forUpdate updateItem: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        UpdateManager.shared.userMadeChoice(
            choice,
            stage: state.stage,
            version: updateItem.displayVersionString
        )
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        UpdateManager.shared.downloadStarted()
    }

    func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        UpdateManager.shared.readyToInstall(version: item.displayVersionString)
    }

    func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        UpdateManager.shared.readyToInstall(version: item.displayVersionString)
        return false
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        UpdateManager.shared.finishUpdateSession()
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let nsError = error as NSError

        if UpdateManager.shouldIgnoreAbortError(nsError) {
            return
        }

        logSparkleAbort(nsError)
        UpdateManager.shared.updateError()
    }

    private func logSparkleAbort(_ error: NSError) {
        let failureReason = error.localizedFailureReason ?? "nil"
        let recoverySuggestion = error.localizedRecoverySuggestion ?? "nil"
        let noUpdateReason = (error.userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber)?.stringValue ?? "nil"
        let latestVersion = (error.userInfo[SPULatestAppcastItemFoundKey] as? SUAppcastItem)?.displayVersionString ?? "nil"

        logger.error(
            """
            Sparkle updater aborted. domain=\(error.domain, privacy: .public) code=\(error.code, privacy: .public) description=\(error.localizedDescription, privacy: .public) failureReason=\(failureReason, privacy: .public) recoverySuggestion=\(recoverySuggestion, privacy: .public) noUpdateReason=\(noUpdateReason, privacy: .public) latestAppcastVersion=\(latestVersion, privacy: .public)
            """
        )
    }
}

// MARK: - SPUStandardUserDriverDelegate

extension AppDelegate {
    func standardUserDriverWillShowModalAlert() {
        presentUpdateUIIfNeeded()
    }

    func standardUserDriverWillFinishUpdateSession() {
        UpdateManager.shared.finishUpdateSession()
        restoreAccessoryModeIfNeeded()
    }
}
