import XCTest
@testable import notchi

final class ProviderStatusPageTests: XCTestCase {
    private static let claudeCode = "yyzkbfz2thpt"
    private static let claudeAPI = "k8w3r06qmzrp"
    private static let codexCLI = "01KMKFAMWKNQ84Z1766MV08ZDE"
    private static let codexAPI = "01KMP3KP5MGE23B80K1EK4S8PV"
    private static let codexOnWeb = "01JVCV8YSWZFRSM1G5CVP253SK"

    // 2026-12-07T07:30:15Z
    private static let incidentStart = Date(timeIntervalSince1970: 1_796_628_615)

    private func outage(
        _ provider: AgentProvider, components: [String: String], incidents: String? = nil
    ) throws -> ProviderOutage? {
        let list = components.map { #"{"id":"\#($0.key)","name":"x","status":"\#($0.value)"}"# }.joined(separator: ",")
        let incidentsField = incidents.map { #","incidents":[\#($0)]"# } ?? ""
        let page = try XCTUnwrap(ProviderStatusPage(provider: provider))
        return try page.outage(fromSummary: Data(#"{"components":[\#(list)]\#(incidentsField)}"#.utf8))
    }

    private func incident(startedAt: String, resolvedAt: String? = nil, component: String = claudeCode) -> String {
        let resolved = resolvedAt.map { "\"\($0)\"" } ?? "null"
        return #"{"started_at":"\#(startedAt)","resolved_at":\#(resolved),"components":[{"id":"\#(component)"}]}"#
    }

    func testOperationalClaudeCodeIsNoOutage() throws {
        XCTAssertNil(try outage(.claude, components: [Self.claudeCode: "operational"], incidents: ""))
    }

    func testMajorOutageIsDownSinceTheIncidentStarted() throws {
        let outage = try outage(
            .claude,
            components: [Self.claudeCode: "major_outage"],
            incidents: incident(startedAt: "2026-12-07T07:30:15.000Z")
        )
        XCTAssertEqual(outage, ProviderOutage(severity: .down, since: Self.incidentStart))
    }

    func testPartialOutageIsDegraded() throws {
        XCTAssertEqual(
            try outage(.claude, components: [Self.claudeCode: "partial_outage"]),
            ProviderOutage(severity: .degraded, since: nil)
        )
    }

    func testDegradedPerformanceIsDegraded() throws {
        XCTAssertEqual(
            try outage(.claude, components: [Self.claudeCode: "degraded_performance"]),
            ProviderOutage(severity: .degraded, since: nil)
        )
    }

    func testPlannedMaintenanceIsNoOutage() throws {
        XCTAssertNil(try outage(.claude, components: [Self.claudeCode: "under_maintenance"]))
    }

    func testOutageElsewhereAtClaudeIsNoOutage() throws {
        XCTAssertNil(try outage(
            .claude,
            components: [Self.claudeCode: "operational", Self.claudeAPI: "major_outage"],
            incidents: incident(startedAt: "2026-12-07T07:30:15.000Z", component: Self.claudeAPI)
        ))
    }

    func testStartTimeSkipsResolvedAndUnrelatedIncidents() throws {
        let outage = try outage(
            .claude,
            components: [Self.claudeCode: "major_outage"],
            incidents: [
                incident(startedAt: "2026-12-07T07:30:15.000Z"),
                incident(startedAt: "2026-12-07T08:00:00.000Z", resolvedAt: "2026-12-07T08:10:00.000Z"),
                incident(startedAt: "2026-12-07T09:00:00.000Z", component: Self.claudeAPI),
            ].joined(separator: ",")
        )
        XCTAssertEqual(outage?.since, Self.incidentStart)
    }

    func testStartTimeIsTheNewestOpenIncidents() throws {
        let outage = try outage(
            .claude,
            components: [Self.claudeCode: "partial_outage"],
            incidents: [
                incident(startedAt: "2026-12-07T07:30:15.000Z"),
                incident(startedAt: "2026-12-05T10:00:00.000Z"),
            ].joined(separator: ",")
        )
        XCTAssertEqual(outage?.since, Self.incidentStart)
    }

    func testCodexTakesItsWorstPart() throws {
        XCTAssertEqual(
            try outage(.codex, components: [Self.codexCLI: "degraded_performance", Self.codexAPI: "major_outage"]),
            ProviderOutage(severity: .down, since: nil)
        )
    }

    func testCodexOnTheWebBeingDownIsNoOutage() throws {
        XCTAssertNil(try outage(
            .codex,
            components: [Self.codexCLI: "operational", Self.codexAPI: "operational", Self.codexOnWeb: "major_outage"]
        ))
    }

    func testSummaryWithoutTheProvidersPartsThrows() {
        XCTAssertThrowsError(try outage(.claude, components: [Self.claudeAPI: "major_outage"]))
    }

    func testDevinHasNoStatusPage() {
        XCTAssertNil(ProviderStatusPage(provider: .devin))
    }
}

final class ProviderOutageTests: XCTestCase {
    private static let since = Date(timeIntervalSince1970: 1_796_628_615) // Mon 7 Dec 2026, 07:30 UTC
    private static let anHour: TimeInterval = 3600
    private static let english = Locale(identifier: "en_US")

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    func testTitleNamesClaudeCodeRatherThanClaude() {
        let title = ProviderOutage(severity: .down, since: nil).title(for: .claude)
        XCTAssertTrue(title.contains("Claude Code"), title)
    }

    func testDegradedTitleDiffersFromDown() {
        XCTAssertNotEqual(
            ProviderOutage(severity: .degraded, since: nil).title(for: .codex),
            ProviderOutage(severity: .down, since: nil).title(for: .codex)
        )
    }

    func testSinceTextLeavesOutTheDayWhenItStartedToday() throws {
        let text = try XCTUnwrap(ProviderOutage(severity: .down, since: Self.since)
            .sinceText(now: Self.since + Self.anHour, calendar: utc, locale: Self.english))
        XCTAssertFalse(text.contains("Mon"), text)
    }

    func testSinceTextNamesTheDayWhenItStartedBeforeToday() throws {
        let text = try XCTUnwrap(ProviderOutage(severity: .down, since: Self.since)
            .sinceText(now: Self.since + 24 * Self.anHour, calendar: utc, locale: Self.english))
        XCTAssertTrue(text.contains("Mon"), text)
    }
}
