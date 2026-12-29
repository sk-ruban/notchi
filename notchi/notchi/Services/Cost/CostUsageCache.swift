import Foundation

nonisolated struct CostUsageCache: Codable, Equatable {
    nonisolated struct CodexResume: Codable, Equatable {
        var model: String?
        var baseInput: Int?
        var baseCached: Int?
        var baseOutput: Int?
    }

    nonisolated struct FileState: Codable, Equatable {
        var size: Int64
        var mtime: Double
        var offset: Int64
        var codexResume: CodexResume? = nil
        /// Dedup keys from the end of the last read, so a duplicate line written after a scan is still skipped.
        var recentDedupKeys: [String]? = nil

        // One reply's duplicate lines share a key and are written back to back, so a scan can only
        // split the last reply or two; a few distinct keys per file keep the cache small.
        static let retainedDedupKeyCount = 4

        /// Distinct keys to remember after a read that started at `startOffset` and saw `newKeys`.
        func dedupKeys(afterReadingFrom startOffset: Int64, adding newKeys: [String]) -> [String] {
            var keys = startOffset > 0 ? (recentDedupKeys ?? []) : []
            for key in newKeys where keys.last != key {
                keys.append(key)
            }
            return Array(keys.suffix(Self.retainedDedupKeyCount))
        }
    }

    static let currentVersion = 4
    var version: Int
    var files: [String: FileState]
    var buckets: DayModelBuckets
    /// Every counted Claude reply's dedup key, under the day it was counted in, so a copy in another log is skipped.
    var dedupKeysByDay: [String: Set<UInt64>]? = nil
    var pricingSignature: String? = nil
    /// The time zone of the latest scan, for a history that starts from this cache.
    var timeZoneIdentifier: String? = nil

    private static let fnvOffsetBasis: UInt64 = 0xcbf2_9ce4_8422_2325
    private static let fnvPrime: UInt64 = 0x0000_0100_0000_01b3

    /// FNV-1a, because `Hasher` is seeded per launch and these are saved. A hash keeps a month of keys small.
    static func dedupKey(_ text: String) -> UInt64 {
        text.utf8.reduce(fnvOffsetBasis) { ($0 ^ UInt64($1)) &* fnvPrime }
    }

    /// When the newest log read so far was last written, so everything counted is from before then.
    var lastLogWrite: Date? {
        files.values.map(\.mtime).max().map(Date.init(timeIntervalSince1970:))
    }

    func reconciled(withPricingSignature signature: String) -> CostUsageCache {
        pricingSignature == signature
            ? self
            : CostUsageCache(version: Self.currentVersion, files: [:], buckets: [:], pricingSignature: signature,
                             timeZoneIdentifier: timeZoneIdentifier)
    }
}

nonisolated enum CostUsageCacheStore {
    static func load(url: URL) -> CostUsageCache {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(CostUsageCache.self, from: data),
              decoded.version == CostUsageCache.currentVersion
        else { return CostUsageCache(version: CostUsageCache.currentVersion, files: [:], buckets: [:], pricingSignature: nil) }
        return decoded
    }

    /// True when the contents reached the file.
    @discardableResult
    static func save(_ contents: some Encodable, to url: URL) -> Bool {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".tmp-\(UUID().uuidString)")
        guard let data = try? JSONEncoder().encode(contents), (try? data.write(to: tmp, options: .atomic)) != nil
        else { return false }
        return (try? FileManager.default.replaceItemAt(url, withItemAt: tmp)) != nil
    }
}
