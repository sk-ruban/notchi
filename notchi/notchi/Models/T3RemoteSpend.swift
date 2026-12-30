import Foundation

/// What agents spent on another Mac, by day, as T3 Code there counts it.
nonisolated struct T3RemoteSpend: Equatable, Sendable {
    /// Where an agent keeps its sessions; each Claude account has its own.
    nonisolated struct Folder: Codable, Hashable, Sendable {
        let provider: CostProvider
        let path: String
    }

    /// Every folder T3 Code counts, even one without any spend. Days are written as 2026-12-29.
    let buckets: [Folder: DayModelBuckets]
    /// Folders T3 Code couldn't read all of, so some of their spend may be missing.
    var incompleteFolders: Set<Folder> = []
    /// Agents left out until the user turns on "Show in Usage" for them, or turns it down.
    var undecidedAgentIds: Set<String> = []
}

nonisolated extension T3RemoteSpend: Decodable {
    private enum CodingKeys: String, CodingKey {
        case sources, buckets, accessRequests
    }

    private struct Source: Decodable {
        struct Fingerprint: Decodable {
            let provider: String
            let resolvedHomePath: String
        }

        private static let readInFull = "ok"

        let fingerprint: Fingerprint
        let status: String
        /// Set on an answer from before the last changes.
        var refreshing: Bool?

        var isComplete: Bool {
            status == Self.readInFull && refreshing != true
        }

        /// nil for an agent notchi shows no spend of.
        var folder: Folder? {
            CostProvider(rawValue: fingerprint.provider).map { Folder(provider: $0, sessionsPath: fingerprint.resolvedHomePath) }
        }
    }

    private struct Bucket: Decodable {
        struct Tokens: Decodable {
            let uncachedInputTokens: Int
            let cachedInputTokens: Int
            let cacheCreationTokens: Int
            let outputTokens: Int
        }

        let day: String
        let provider: String
        let model: String
        let sourcePath: String?
        let totals: Tokens
        let costUsd: Double
        let records: Int
        let unpricedRecords: Int
    }

    private struct AccessRequest: Decodable {
        let instanceId: String
    }

    private static let nanosPerDollar = 1_000_000_000.0

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let sources = try container.decode([Attempt<Source>].self, forKey: .sources).compactMap(\.value)
        incompleteFolders = Set(sources.filter { !$0.isComplete }.compactMap(\.folder))
        var buckets = Dictionary(sources.compactMap(\.folder).map { ($0, DayModelBuckets()) }) { first, _ in first }
        for bucket in try container.decode([Attempt<Bucket>].self, forKey: .buckets).compactMap(\.value) {
            guard let provider = CostProvider(rawValue: bucket.provider), let sessionsPath = bucket.sourcePath else { continue }
            let folder = Folder(provider: provider, sessionsPath: sessionsPath)
            buckets[folder, default: [:]][bucket.day, default: [:]][Self.modelName(bucket.model, provider), default: ModelTokenTotals()]
                += ModelTokenTotals(
                    input: bucket.totals.uncachedInputTokens,
                    cacheRead: bucket.totals.cachedInputTokens,
                    cacheCreation: bucket.totals.cacheCreationTokens,
                    output: bucket.totals.outputTokens,
                    costNanos: Int(exactly: (bucket.costUsd * Self.nanosPerDollar).rounded()) ?? 0,
                    requestCount: bucket.records,
                    pricedCount: bucket.records - bucket.unpricedRecords
                )
        }
        self.buckets = buckets
        let requests = try container.decodeIfPresent([Attempt<AccessRequest>].self, forKey: .accessRequests) ?? []
        undecidedAgentIds = Set(requests.compactMap(\.value?.instanceId))
    }

    /// Spelled as in the spend counted on this Mac, so the two add up under one model.
    private static func modelName(_ name: String, _ provider: CostProvider) -> String {
        switch provider {
        case .claude: CostPricing.normalizeClaudeModel(name)
        case .codex: CostPricing.normalizeOpenAIModel(name)
        case .devin: name
        }
    }
}

private nonisolated extension T3RemoteSpend.Folder {
    private static let sessionsFolders: [CostProvider: String] = [.claude: "/projects", .codex: "/sessions"]

    /// T3 Code counts by the folder the sessions are in, which is inside the one the agent goes by.
    init(provider: CostProvider, sessionsPath: String) {
        let sessionsFolder = Self.sessionsFolders[provider].flatMap { sessionsPath.hasSuffix($0) ? $0 : nil } ?? ""
        self.init(provider: provider, path: String(sessionsPath.dropLast(sessionsFolder.count)))
    }
}
