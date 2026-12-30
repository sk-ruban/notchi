import XCTest
@testable import notchi

/// Codex writes some usage more than once: it repeats a running total, and a fork's log can open with a copy of
/// its parent's. These logs have the shapes that Codex 0.64 to 0.180 write.
final class CodexRepeatedUsageTests: XCTestCase {
    private struct Free: ClaudePricingProviding {
        nonisolated func pricing(model: String) -> ClaudeModelPricing? { nil }
    }

    private var root = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("CodexRepeatedUsage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    // MARK: - Repeated totals

    func testRunningTotalWrittenAgainIsCountedOnce() throws {
        try write("session", [
            header("session", createdAt: 0), turn(startedAt: 1), usage(5, total: 5, at: 4),
            turn(startedAt: 10), usage(5, total: 5, at: 12), usage(7, total: 12, at: 14),
        ])

        XCTAssertEqual(countedOutput(), 12)
    }

    func testRunningTotalWrittenAgainAfterAScanIsCountedOnce() throws {
        let lines = [header("session", createdAt: 0), turn(startedAt: 1), usage(5, total: 5, at: 4)]
        try write("session", lines)
        let cache = scan()
        try write("session", lines + [turn(startedAt: 10), usage(5, total: 5, at: 12), usage(7, total: 12, at: 14)])

        XCTAssertEqual(countedOutput(after: cache), 12)
    }

    func testTotalFromBeforeTheWindowWrittenAgainInsideItIsNotCounted() throws {
        let day: Double = 24 * 60 * 60
        let windowStart = -29.5 * day
        try write("session", [
            header("session", createdAt: windowStart - 7_200), turn(startedAt: windowStart - 7_100),
            usage(5, total: 5, at: windowStart - 3_600),
            turn(startedAt: windowStart + 3_600), usage(5, total: 5, at: windowStart + 3_610), usage(7, total: 12, at: windowStart + 3_620),
        ])

        XCTAssertEqual(countedOutput(), 7)
    }

    // MARK: - Forks

    /// Two replies of 5 and 7, a fork, a reply of 9 in the fork, then one of 11 in the parent.
    private func parentAndFork(turnsHaveIds: Bool = true) -> (parent: [String], fork: [String]) {
        func turn(_ start: Double) -> String { self.turn(startedAt: start, hasId: turnsHaveIds) }
        let parent = [header("parent", createdAt: 0), turn(1), usage(5, total: 5, at: 4), turn(10), usage(7, total: 12, at: 14)]
        let fork = [header("fork", createdAt: 20)] + copied(parent, at: 20.001) + [turn(30), usage(9, total: 21, at: 34)]
        return (parent + [turn(40), usage(11, total: 23, at: 44)], fork)
    }

    func testForkAddsOnlyItsOwnUsage() throws {
        let (parent, fork) = parentAndFork()
        try write("parent", parent)
        try write("fork", fork)

        XCTAssertEqual(countedOutput(), 5 + 7 + 9 + 11)
    }

    func testForkOfAForkAddsOnlyItsOwnUsage() throws {
        let (parent, fork) = parentAndFork()
        try write("parent", parent)
        try write("fork", fork)
        try write("second", [header("second", createdAt: 50)] + copied(fork, at: 50.001)
            + [turn(startedAt: 60), usage(13, total: 34, at: 64)])

        XCTAssertEqual(countedOutput(), 5 + 7 + 9 + 11 + 13)
    }

    /// Codex didn't give turns an id until February 2026.
    func testForkWithoutTurnIdsAddsOnlyItsOwnUsage() throws {
        let (parent, fork) = parentAndFork(turnsHaveIds: false)
        try write("parent", parent)
        try write("fork", fork)

        XCTAssertEqual(countedOutput(), 5 + 7 + 9 + 11)
    }

    /// A subagent starts working the moment it's forked, and a small model can answer in a fraction of a second.
    func testSubagentsQuickFirstReplyIsCounted() throws {
        let parent = [header("parent", createdAt: 0), turn(startedAt: 1), usage(5, total: 5, at: 4)]
        try write("parent", parent)
        try write("subagent", [header("subagent", createdAt: 6)] + copied(parent, at: 6.001)
            + [turn(startedAt: 6.005), usage(9, total: 14, at: 6.3)])

        XCTAssertEqual(countedOutput(), 5 + 9)
    }

    /// Newer versions point to the parent's log instead of copying it, though the running total still goes on from there.
    func testForkThatCopiesNothingCountsAllItsUsage() throws {
        try write("fork", [header("fork", createdAt: 20), turn(startedAt: 30), usage(9, total: 21, at: 34)])

        XCTAssertEqual(countedOutput(), 9)
    }

    func testForkReadHalfwayThroughItsCopyAddsOnlyItsOwnUsage() throws {
        let (parent, fork) = parentAndFork()
        try write("parent", parent)
        for lineCount in 1..<fork.count {
            try write("fork", Array(fork.prefix(lineCount)))
            let cache = scan()
            try write("fork", fork)

            XCTAssertEqual(countedOutput(after: cache), 5 + 7 + 9 + 11, "first read after \(lineCount) lines")
        }
    }

    // MARK: - Logs

    /// Seconds count from noon on 24 June 2026, UTC.
    private static let noon = Date(timeIntervalSince1970: 1_782_302_400)

    private func timestamp(_ seconds: Double) -> String {
        Self.noon.addingTimeInterval(seconds).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    private func header(_ id: String, createdAt: Double) -> String {
        """
        {"timestamp":"\(timestamp(createdAt))","type":"session_meta","payload":{"id":"\(id)","timestamp":"\(timestamp(createdAt))"}}
        """
    }

    private func turn(startedAt start: Double, hasId: Bool = true) -> String {
        let milliseconds = Int64(((Self.noon.timeIntervalSince1970 + start) * 1_000).rounded())
        let hex = String(format: "%012llx", milliseconds)
        let id = hasId ? "\"turn_id\":\"\(hex.prefix(8))-\(hex.suffix(4))-7000-8000-000000000000\"," : ""
        return """
        {"timestamp":"\(timestamp(start + 0.002))","type":"turn_context","payload":{\(id)"model":"gpt-5.5"}}
        """
    }

    private func usage(_ output: Int, total: Int, at seconds: Double) -> String {
        """
        {"timestamp":"\(timestamp(seconds))","type":"event_msg","payload":{"type":"token_count","info":{\
        "total_token_usage":{"input_tokens":0,"cached_input_tokens":0,"output_tokens":\(total),"total_tokens":\(total)},\
        "last_token_usage":{"input_tokens":0,"cached_input_tokens":0,"output_tokens":\(output),"total_tokens":\(output)}}}}
        """
    }

    /// A fork stamps the lines it copies with its own time, and changes nothing else.
    private func copied(_ lines: [String], at seconds: Double) -> [String] {
        lines.map { line in
            #"{"timestamp":"\#(timestamp(seconds))""# + line.dropFirst(#"{"timestamp":"\#(timestamp(0))""#.count)
        }
    }

    private func write(_ name: String, _ lines: [String]) throws {
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: root.appendingPathComponent("\(name).jsonl"))
    }

    private func scan(after cache: CostUsageCache = CostUsageCache(version: CostUsageCache.currentVersion, files: [:], buckets: [:]))
        -> CostUsageCache {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return CodexCostScanner(projectsRoots: [root], pricing: Free(), windowDays: 30, calendar: calendar)
            .scan(cache: cache, now: Self.noon.addingTimeInterval(60 * 60))
    }

    private func countedOutput(after cache: CostUsageCache? = nil) -> Int {
        let scanned = cache.map { scan(after: $0) } ?? scan()
        return scanned.buckets.values.flatMap(\.values).reduce(0) { $0 + $1.output }
    }
}
