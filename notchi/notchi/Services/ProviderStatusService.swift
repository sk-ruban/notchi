import Foundation

@MainActor
@Observable
final class ProviderStatusService {
    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    static let shared = ProviderStatusService()

    private(set) var outages: [AgentProvider: ProviderOutage] = [:]

    private static let refreshInterval: TimeInterval = 120
    /// How long a known outage stays up while the status page can't be reached.
    private static let outageLifetime: TimeInterval = 15 * 60

    private let fetchOutage: @Sendable (AgentProvider) async throws -> ProviderOutage?
    private let now: @Sendable () -> Date
    private var lastReadAt: [AgentProvider: Date] = [:]
    private var pollTimer: Timer?
    private var isRefreshing = false

    init(
        fetchOutage: @escaping @Sendable (AgentProvider) async throws -> ProviderOutage? = {
            try await ProviderStatusPage(provider: $0)?.fetchOutage()
        },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.fetchOutage = fetchOutage
        self.now = now
    }

    func startPolling() {
        stopPolling()
        pollTimer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        Task { await refresh() }
    }

    func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        async let claude: Void = refresh(.claude)
        async let codex: Void = refresh(.codex)
        _ = await (claude, codex)
    }

    private func refresh(_ provider: AgentProvider) async {
        do {
            outages[provider] = try await fetchOutage(provider)
            lastReadAt[provider] = now()
        } catch {
            guard let readAt = lastReadAt[provider],
                  now().timeIntervalSince(readAt) >= Self.outageLifetime else { return }
            outages[provider] = nil
        }
    }
}
