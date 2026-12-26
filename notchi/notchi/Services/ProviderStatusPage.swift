import Foundation

/// A provider's public status page, limited to the parts its coding agent needs.
nonisolated struct ProviderStatusPage: Sendable {
    let url: URL
    let summaryURL: URL
    private let componentIds: Set<String>

    private static let requestTimeout: TimeInterval = 15
    private static let urlSession = URLSession(configuration: .ephemeral)

    init?(provider: AgentProvider) {
        switch provider {
        case .claude:
            url = URL(string: "https://status.claude.com")!
            componentIds = ["yyzkbfz2thpt"] // Claude Code
        case .codex:
            url = URL(string: "https://status.openai.com")!
            componentIds = [
                "01KMKFAMWKNQ84Z1766MV08ZDE", // CLI
                "01KMP3KP5MGE23B80K1EK4S8PV", // Codex API
            ]
        case .devin:
            return nil
        }
        summaryURL = url.appending(path: "api/v2/summary.json")
    }

    /// Nil when all is well; throws when the page can't tell.
    func fetchOutage() async throws -> ProviderOutage? {
        let request = URLRequest(url: summaryURL, timeoutInterval: Self.requestTimeout)
        let (data, response) = try await Self.urlSession.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try outage(fromSummary: data)
    }

    func outage(fromSummary data: Data) throws -> ProviderOutage? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let summary = try decoder.decode(Summary.self, from: data)

        let components = summary.components.filter { componentIds.contains($0.id) }
        guard !components.isEmpty else { throw URLError(.cannotParseResponse) }
        guard let severity = components.compactMap(\.severity).max() else { return nil }

        // An older incident can linger while it's being watched, so the newest one is what's failing now.
        let since = (summary.incidents ?? [])
            .filter { incident in
                incident.resolvedAt == nil
                    && incident.components?.contains { componentIds.contains($0.id) } == true
            }
            .compactMap { $0.startedAt.flatMap(ISO8601Timestamps.date(from:)) }
            .max()
        return ProviderOutage(severity: severity, since: since)
    }

    private struct Summary: Decodable {
        let components: [Component]
        /// Missing from OpenAI's page.
        let incidents: [Incident]?
    }

    private struct Component: Decodable {
        let id: String
        let status: String?

        /// Nil for "operational" and planned maintenance.
        var severity: ProviderOutage.Severity? {
            switch status {
            case "major_outage": .down
            case "partial_outage", "degraded_performance": .degraded
            default: nil
            }
        }
    }

    private struct Incident: Decodable {
        let startedAt: String?
        let resolvedAt: String?
        let components: [Component]?
    }
}
