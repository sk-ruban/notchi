import AppKit
import Foundation

@MainActor
final class HapticService {
    static let shared = HapticService()

    private static let hoverCooldown: TimeInterval = 0.12

    private let isEnabled: () -> Bool
    private let performPattern: (NSHapticFeedbackManager.FeedbackPattern) -> Void
    private var lastHoverClickAt: Date?

    init(
        isEnabled: @escaping () -> Bool = { AppSettings.isHapticFeedbackEnabled },
        performPattern: @escaping (NSHapticFeedbackManager.FeedbackPattern) -> Void = { pattern in
            NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
        }
    ) {
        self.isEnabled = isEnabled
        self.performPattern = performPattern
    }

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    func playHoverClick() {
        let now = Date()
        if let lastHoverClickAt,
           now.timeIntervalSince(lastHoverClickAt) < Self.hoverCooldown {
            return
        }

        lastHoverClickAt = now
        // Alignment feedback reads like a light trackpad click on supported Macs.
        perform(.alignment)
    }

    func playToggle() {
        perform(.levelChange)
    }

    func playSessionSelection() {
        perform(.alignment)
    }

    func playNavigationTap() {
        perform(.alignment)
    }

    func playButtonPress() {
        perform(.generic)
    }

    func playChartSelection() {
        perform(.alignment)
    }

    // Every haptic goes through here, so the setting turns all of them off.
    private func perform(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        guard isEnabled() else { return }
        performPattern(pattern)
    }
}
