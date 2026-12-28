import Foundation

/// Warns once when a usage limit is nearly used up, then stays quiet until that limit resets.
@MainActor
@Observable
final class UsageHeadsUpService {
    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    static let shared = UsageHeadsUpService()

    /// The limit being warned about right now.
    private(set) var current: UsageLimit?

    /// Checked before rounding, so 79.6% used isn't mistaken for 80%.
    private static let lowUtilization = 80.0..<100.0
    /// Providers shift a reset time by a few seconds between readings; a real reset moves it by hours.
    private static let sameResetTolerance: TimeInterval = 600

    private let userDefaults: UserDefaults
    private let now: () -> Date
    private let displayDuration: Duration
    private var limits: [UsageLimit] = []
    private var canPresent = false
    private var dismissTask: Task<Void, Never>?

    init(
        userDefaults: UserDefaults = .standard,
        now: @escaping () -> Date = { Date() },
        displayDuration: Duration = .seconds(6)
    ) {
        self.userDefaults = userDefaults
        self.now = now
        self.displayDuration = displayDuration
    }

    /// `canPresent` is false while the notch is open or hidden; a warning due then waits.
    func update(limits: [UsageLimit], canPresent: Bool) {
        self.limits = limits
        self.canPresent = canPresent
        if !canPresent { dismiss() }
        presentNext()
    }

    private func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        current = nil
    }

    private func presentNext() {
        guard canPresent, current == nil, AppSettings.isUsageHeadsUpEnabled(in: userDefaults),
              let limit = limits.first(where: needsWarning), let resetDate = limit.usage.resetDate else { return }
        warnedResets = warnedResets.filter { $0.value > now() }.merging([limit.id: resetDate]) { $1 }
        current = limit
        dismissTask = Task { [weak self, displayDuration] in
            try? await Task.sleep(for: displayDuration)
            guard !Task.isCancelled else { return }
            self?.dismiss()
            self?.presentNext()
        }
    }

    private func needsWarning(_ limit: UsageLimit) -> Bool {
        guard let resetDate = limit.usage.resetDate, resetDate > now(),
              Self.lowUtilization.contains(limit.usage.utilization) else { return false }
        guard let warnedReset = warnedResets[limit.id] else { return true }
        return resetDate.timeIntervalSince(warnedReset) > Self.sameResetTolerance
    }

    /// Saved, so relaunching doesn't repeat a warning.
    private var warnedResets: [String: Date] {
        get { userDefaults.dictionary(forKey: AppSettings.warnedUsageResetsKey) as? [String: Date] ?? [:] }
        set { userDefaults.set(newValue, forKey: AppSettings.warnedUsageResetsKey) }
    }
}
