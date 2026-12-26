import XCTest
@testable import notchi

final class UsagePaceTests: XCTestCase {
    private static let hour: TimeInterval = 3_600
    private static let sessionLength: TimeInterval = 18_000
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func pace(
        used: Double, resetsIn: TimeInterval, windowLength: TimeInterval? = sessionLength
    ) -> UsagePace? {
        let usage = QuotaPeriod(
            utilization: used, resetDate: now.addingTimeInterval(resetsIn), windowLength: windowLength)
        return UsagePace(usage: usage, now: now)
    }

    func testEvenPercentIsTheShareOfTheWindowThatHasPassed() throws {
        let pace = try XCTUnwrap(pace(used: 10, resetsIn: 3.75 * Self.hour))
        XCTAssertEqual(pace.evenPercent, 25, accuracy: 0.001)
    }

    func testFastUseRunsOutBeforeTheReset() throws {
        // 80% gone in 2 hours leaves half an hour at the same speed, with 3 hours to go.
        let runsOutIn = try XCTUnwrap(pace(used: 80, resetsIn: 3 * Self.hour)?.runsOutIn)
        XCTAssertEqual(runsOutIn, 1_800, accuracy: 0.001)
    }

    func testRunOutTimeIsNilWhenTheLimitLastsUntilTheReset() throws {
        let hourLeft = 1 * Self.hour
        let evenUse = 80.0
        for used in [0, 40, evenUse] {
            let pace = try XCTUnwrap(pace(used: used, resetsIn: hourLeft))
            XCTAssertNil(pace.runsOutIn, "\(used)% used")
        }
    }

    func testThereIsNoPaceRightAfterAReset() {
        // 3% of a 5 hour window is 9 minutes.
        XCTAssertNil(pace(used: 5, resetsIn: Self.sessionLength - 539))
        XCTAssertNotNil(pace(used: 5, resetsIn: Self.sessionLength - 541))
    }

    func testThereIsNoPaceWithoutAUsableWindow() {
        XCTAssertNil(pace(used: 50, resetsIn: Self.hour, windowLength: nil), "unknown length")
        XCTAssertNil(pace(used: 50, resetsIn: -1), "already reset")
        XCTAssertNil(pace(used: 50, resetsIn: Self.sessionLength + 60), "resets later than the window is long")
        XCTAssertNil(
            UsagePace(usage: QuotaPeriod(utilization: 50, resetDate: nil, windowLength: Self.sessionLength), now: now),
            "no reset time")
    }

    func testThereIsNoPaceOnceTheLimitIsUsedUp() {
        XCTAssertNil(pace(used: 100, resetsIn: Self.hour))
        XCTAssertNil(pace(used: 130, resetsIn: Self.hour))
    }

    func testLineSaysHowMuchOfTheTimeHasPassed() {
        XCTAssertEqual(UsagePaceTick.label(evenPercent: 36.3), "36% of the time has passed")
    }

    func testBubbleCentersOnTheLineButStaysWithinTheBar() {
        for (lineX, expectedX) in [(100, 50), (10, 0), (190, 100)] as [(CGFloat, CGFloat)] {
            XCTAssertEqual(UsagePaceTick.bubbleX(lineX: lineX, bubbleWidth: 100, barWidth: 200), expectedX)
        }
        XCTAssertEqual(UsagePaceTick.bubbleX(lineX: 10, bubbleWidth: 100, barWidth: 60), 0, "wider than the bar")
    }

    func testUsageSavedBeforeWindowLengthsExistedStillDecodes() throws {
        let saved = Data(#"{"utilization":42,"resets_at":"2027-01-15T08:00:00Z"}"#.utf8)
        let usage = try JSONDecoder().decode(QuotaPeriod.self, from: saved)
        XCTAssertEqual(usage, QuotaPeriod(utilization: 42, resetsAt: "2027-01-15T08:00:00Z", windowLength: nil))
    }

    func testClaudeModelLimitsAreAWeekLong() throws {
        let week: TimeInterval = 604_800
        for json in [
            #"{"seven_day_opus":{"utilization":10,"resets_at":null}}"#,
            #"{"seven_day_sonnet":{"utilization":10,"resets_at":null}}"#,
            #"{"limits":[{"kind":"weekly_scoped","percent":10,"resets_at":null,"scope":{"model":{"display_name":"Fable"}}}]}"#,
        ] {
            let response = try JSONDecoder().decode(UsageResponse.self, from: Data(json.utf8))
            XCTAssertEqual(response.modelWeeklies.first?.period.windowLength, week, json)
        }
    }
}
