import SwiftUI
import XCTest
@testable import notchi

/// Clicks on the real closed notch, hosted as in the app.
@MainActor
final class ClosedNotchClickTests: XCTestCase {
    private static let notchSize = CGSize(width: 185, height: 32)
    // SwiftUI only takes clicks in a window that's ordered in, so keep it off the real screens.
    private static let screenFrame = CGRect(x: -4_000, y: -4_000, width: 500, height: 500)
    private static let defaultsName = "ClosedNotchClickTests"

    override func setUp() async throws {
        try await super.setUp()
        // Keep session tests away from the real Claude config folders.
        SessionStore.shared.setClaudeAccountObserverForTesting { _, _ in }
        // Keep the real last-used mascot preference out of tests.
        SessionStore.shared.setLastUsedProviderRecorderForTesting { _ in }
    }

    override func tearDown() async throws {
        let sessionKeys = Array(SessionStore.shared.sessions.keys)
        sessionKeys.forEach { SessionStore.shared.dismissSession($0) }
        SessionStore.shared.resetTestingHooks()
        UserDefaults().removePersistentDomain(forName: Self.defaultsName)
        try await super.tearDown()
    }

    func testClickingTheMascotSelectsItsSession() throws {
        try clickLatestSessionsMascot { CGPoint(x: $0.midX, y: $0.midY) }

        XCTAssertEqual(SessionStore.shared.selectedSessionId, "claude:latest")
    }

    func testClickingTheMascotsOuterEdgeSelectsItsSession() throws {
        try clickLatestSessionsMascot { CGPoint(x: $0.maxX - 1, y: $0.midY) }

        XCTAssertEqual(SessionStore.shared.selectedSessionId, "claude:latest")
    }

    /// `location` picks where, from the mascot's bounds.
    private func clickLatestSessionsMascot(at location: (CGRect) -> CGPoint) throws {
        // The mascot stands for the session prompted last. A session on its own would be selected without a click.
        for id in ["earlier", "latest"] {
            _ = SessionStore.shared.process(HookEvent(
                provider: .claude,
                rawSessionId: id,
                transcriptPath: nil,
                cwd: "/tmp",
                event: .userPromptSubmitted,
                status: "processing"
            ))
        }
        XCTAssertNil(SessionStore.shared.selectedSessionId)
        let window = try showClosedNotch()
        defer {
            window.contentView = nil
            window.close()
        }
        let mascot = try XCTUnwrap(window.contentView.flatMap(firstMascot))

        try press(at: mascot.convert(location(mascot.bounds), to: nil), in: window)
    }

    private func showClosedNotch() throws -> NSWindow {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: Self.defaultsName))
        let panelManager = NotchPanelManager(userDefaults: defaults, startEventMonitors: false, observeExternalState: false)
        panelManager.setGeometryForTesting(
            notchSize: Self.notchSize,
            notchRect: NotchPanelManager.makeNotchRect(notchSize: Self.notchSize, screenFrame: Self.screenFrame)
        )
        var notch = NotchContentView()
        notch.panelManager = panelManager
        notch.usageHeadsUpService = UsageHeadsUpService(userDefaults: defaults)

        let window = NSWindow(contentRect: Self.screenFrame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hitTestView = NotchHitTestView(frame: CGRect(origin: .zero, size: Self.screenFrame.size))
        hitTestView.panelManager = panelManager
        let hostingView = NSHostingView(rootView: notch.defaultAppStorage(defaults))
        hostingView.frame = hitTestView.bounds
        hitTestView.addSubview(hostingView)
        window.contentView = hitTestView
        hitTestView.layoutSubtreeIfNeeded()
        window.orderBack(nil)
        return window
    }

    private func firstMascot(in view: NSView) -> SpriteLayerNSView? {
        view as? SpriteLayerNSView ?? view.subviews.lazy.compactMap(firstMascot).first
    }

    private func press(at location: CGPoint, in window: NSWindow) throws {
        window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: location,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )))
    }
}
