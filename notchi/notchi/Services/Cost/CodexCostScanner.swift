import Foundation

nonisolated final class CodexCostScanner {
    let projectsRoots: [URL]
    let pricing: any ClaudePricingProviding
    let windowDays: Int
    let calendar: Calendar
    private let dayKey: @Sendable (Date) -> String

    nonisolated init(projectsRoots: [URL], pricing: any ClaudePricingProviding, windowDays: Int, calendar: Calendar,
                     timeZones: SpendTimeZones = SpendTimeZones()) {
        self.projectsRoots = projectsRoots
        self.pricing = pricing
        self.windowDays = windowDays
        self.calendar = calendar
        dayKey = timeZones.dayKey(in: calendar)
    }

    nonisolated deinit {}

    private static let sessionMetaMarker = LogLineMarker(#""type":"session_meta""#)
    private static let turnContextMarker = LogLineMarker(#""turn_context""#)
    private static let tokenCountMarker = LogLineMarker(#""token_count""#)
    // A fork copies usage milliseconds apart, even in a 300 MB log. A model takes longer than this to reply.
    private static let longestPauseWhileCopying: TimeInterval = 0.5

    nonisolated func scan(cache input: CostUsageCache, now: Date) -> CostUsageCache {
        var cache = input
        let windowStart = calendar.date(byAdding: .day, value: -(windowDays - 1),
                                        to: calendar.startOfDay(for: now))!
        let sinceKey = DailyCostReport.dayKey(windowStart, calendar: calendar)
        let cutoffDay = CostLogLine.cutoffDay(forWindowStart: windowStart, timeZone: calendar.timeZone)
        let logs = CostLogFiles.list(in: projectsRoots)
        cache.track(logs, windowStart: windowStart)

        var seen = Set<String>()
        var models = ModelPricingLookup(pricing: pricing, normalize: CostPricing.normalizeOpenAIModel)

        for log in logs {
            let url = log.url
            let path = url.path
            let tracked = cache.files[path]
            var state = tracked ?? .init(size: 0, mtime: 0, offset: 0)
            if state.size == log.size, state.mtime == log.mtime { continue }
            // Nothing written before the window counts. Offset 0 makes a later write read the file from the top,
            // so it still picks up the session's model.
            if tracked == nil, log.mtime < windowStart.timeIntervalSince1970 {
                cache.files[path] = .init(size: log.size, mtime: log.mtime, offset: 0)
                continue
            }
            // `track` rebuilt the cache if any file shrank, so every tracked offset is still valid.
            let startOffset = state.offset
            let resume = startOffset > 0 ? state.codexResume : nil
            if startOffset > 0 { seen.formUnion(state.recentDedupKeys ?? []) }

            let result = parseFile(url: url, startOffset: startOffset, sinceKey: sinceKey, cutoffDay: cutoffDay,
                                   resume: resume,
                                   seen: &seen, models: &models, into: &cache.buckets)
            state.offset = result.offset
            state.codexResume = result.resume
            state.recentDedupKeys = state.dedupKeys(afterReadingFrom: startOffset, adding: result.dedupKeys)
            state.size = log.size
            state.mtime = log.mtime
            cache.files[path] = state
        }
        cache.buckets = cache.buckets.filter { $0.key >= sinceKey }
        return cache
    }

    nonisolated private func parseFile(url: URL, startOffset: Int64, sinceKey: String, cutoffDay: [UInt8],
                                       resume: CostUsageCache.CodexResume?,
                                       seen: inout Set<String>, models: inout ModelPricingLookup,
                                       into buckets: inout DayModelBuckets)
        -> (offset: Int64, resume: CostUsageCache.CodexResume, dedupKeys: [String]) {
        var currentModel = resume?.model
        var copiedHistory = resume?.copiedHistory
        var runningBaseline: (input: Int, cached: Int, output: Int)?
        if let i = resume?.baseInput, let c = resume?.baseCached, let o = resume?.baseOutput {
            runningBaseline = (i, c, o)
        }

        var ownHeader: Data?
        var isPastHeaders = startOffset > 0
        var dedupKeys: [String] = []
        let consumed = CostLogFiles.forEachLine(in: url, from: startOffset) { line in
            // A log opens with its session's header. When a fork copied its parent's history, the parent's
            // header comes next, then that history.
            if !isPastHeaders, Self.sessionMetaMarker.occurs(in: line) {
                if let ownHeader {
                    copiedHistory = copiedHistory ?? Self.copiedHistory(inForkWithHeader: ownHeader)
                } else {
                    ownHeader = Data(line)
                }
                return
            }
            isPastHeaders = true
            if let dedupKey = handleLine(line, sinceKey: sinceKey, cutoffDay: cutoffDay, currentModel: &currentModel,
                                         copiedHistory: &copiedHistory, runningBaseline: &runningBaseline,
                                         seen: &seen, models: &models, into: &buckets) {
                dedupKeys.append(dedupKey)
            }
        }
        // Headers alone don't tell yet whether copied history follows, so the next scan reads them again.
        return (isPastHeaders ? consumed : startOffset,
                CostUsageCache.CodexResume(model: currentModel, baseInput: runningBaseline?.input,
                                           baseCached: runningBaseline?.cached, baseOutput: runningBaseline?.output,
                                           copiedHistory: copiedHistory),
                dedupKeys)
    }

    private static func copiedHistory(inForkWithHeader header: Data) -> CostUsageCache.CodexCopiedHistory? {
        guard let obj = (try? JSONSerialization.jsonObject(with: header)) as? [String: Any],
              let payload = obj["payload"] as? [String: Any],
              let createdAt = (payload["timestamp"] as? String).flatMap(CostLogLine.date(fromTimestamp:)),
              let writtenAt = (obj["timestamp"] as? String).flatMap(CostLogLine.date(fromTimestamp:)) else { return nil }
        return .init(forkedAt: Int64((createdAt.timeIntervalSince1970 * 1_000).rounded()),
                     latestCopy: writtenAt.timeIntervalSince1970)
    }

    /// When a turn began, in milliseconds since 1970: the first 48 bits of its id, a version 7 UUID.
    /// Nil for turns from before February 2026, which have no id.
    private static func startTime(ofTurn id: String) -> Int64? {
        guard let uuid = UUID(uuidString: id)?.uuid, uuid.6 >> 4 == 7 else { return nil }
        return [uuid.0, uuid.1, uuid.2, uuid.3, uuid.4, uuid.5].reduce(0) { $0 << 8 | Int64($1) }
    }

    nonisolated private func handleLine(_ line: UnsafeRawBufferPointer, sinceKey: String, cutoffDay: [UInt8],
                                        currentModel: inout String?,
                                        copiedHistory: inout CostUsageCache.CodexCopiedHistory?,
                                        runningBaseline: inout (input: Int, cached: Int, output: Int)?,
                                        seen: inout Set<String>, models: inout ModelPricingLookup,
                                        into buckets: inout DayModelBuckets) -> String? {
        let mentionsTurnContext = Self.turnContextMarker.occurs(in: line)
        guard mentionsTurnContext || Self.tokenCountMarker.occurs(in: line) else { return nil }
        // A turn context sets the model for the lines after it, however old, so only token counts skip by date.
        if !mentionsTurnContext, CostLogLine.isDated(line, before: cutoffDay) { return nil }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
              let type_ = obj["type"] as? String else { return nil }

        if type_ == "turn_context" {
            let payload = obj["payload"] as? [String: Any]
            if let model = payload?["model"] as? String {
                currentModel = model
            }
            if let forkedAt = copiedHistory?.forkedAt,
               let start = (payload?["turn_id"] as? String).flatMap(Self.startTime(ofTurn:)), start >= forkedAt {
                copiedHistory = nil
            }
            return nil
        }

        guard type_ == "event_msg",
              let payload = obj["payload"] as? [String: Any],
              payload["type"] as? String == "token_count",
              let ts = obj["timestamp"] as? String,
              let date = CostLogLine.date(fromTimestamp: ts) else { return nil }

        guard let info = payload["info"] as? [String: Any] else { return nil }
        let last = (info["last_token_usage"] as? [String: Any]).map(tokens)
        let total = (info["total_token_usage"] as? [String: Any]).map(tokens)

        let baseline = runningBaseline
        if let total {
            // Codex writes its running total again when only something else changed, such as the rate limits.
            if let baseline, total == baseline { return nil }
            runningBaseline = total
        }
        if let history = copiedHistory {
            let time = date.timeIntervalSince1970
            if time - history.latestCopy < Self.longestPauseWhileCopying {
                copiedHistory?.latestCopy = time
                return nil
            }
            copiedHistory = nil
        }

        let dayKey = dayKey(date)
        guard dayKey >= sinceKey else { return nil }

        let delta: (input: Int, cached: Int, output: Int)
        if let last {
            delta = last
        } else if let total {
            delta = (
                max(0, total.input - (baseline?.input ?? 0)),
                max(0, total.cached - (baseline?.cached ?? 0)),
                max(0, total.output - (baseline?.output ?? 0))
            )
        } else {
            return nil
        }

        if delta.input == 0, delta.cached == 0, delta.output == 0 { return nil }

        let resolved = models.resolve(currentModel ?? "gpt-5")
        let normalizedModel = resolved.model
        let cached = min(delta.cached, delta.input)
        let mappedInput = delta.input - cached
        let mappedCacheRead = cached
        let mappedOutput = delta.output

        let dedupKey = "\(ts)|\(normalizedModel)|\(delta.input)|\(delta.cached)|\(delta.output)"
        if !seen.insert(dedupKey).inserted { return dedupKey }

        let cost = resolved.pricing.map {
            CostPricing.claudeCostUSD(input: mappedInput, cacheRead: mappedCacheRead,
                cacheCreation: 0, cacheCreation1h: 0, output: mappedOutput, pricing: $0)
        } ?? nil
        let nanos = cost.map { Int(($0 * 1_000_000_000).rounded()) } ?? 0

        var dayModels = buckets[dayKey] ?? [:]
        dayModels[normalizedModel] = (dayModels[normalizedModel] ?? ModelTokenTotals()) + ModelTokenTotals(
            input: mappedInput, cacheRead: mappedCacheRead, cacheCreation: 0, cacheCreation1h: 0,
            output: mappedOutput, costNanos: nanos, requestCount: 1, pricedCount: cost == nil ? 0 : 1)
        buckets[dayKey] = dayModels
        return dedupKey
    }

    nonisolated private func tokens(_ usage: [String: Any]) -> (input: Int, cached: Int, output: Int) {
        (intval(usage["input_tokens"]), intval(usage["cached_input_tokens"]), intval(usage["output_tokens"]))
    }

    nonisolated private func intval(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }
}
