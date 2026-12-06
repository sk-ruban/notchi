import SwiftUI
import XCTest
@testable import notchi

final class SpriteClockScheduleTests: XCTestCase {
    func testEntriesStartOnTheIntervalGridAtOrBeforeTheStartDate() {
        let schedule = SpriteClockSchedule(interval: 0.5)
        let start = Date(timeIntervalSinceReferenceDate: 10.3)

        let entries = Array(schedule.entries(from: start, mode: .normal).prefix(3))

        XCTAssertEqual(entries.map(\.timeIntervalSinceReferenceDate), [10.0, 10.5, 11.0])
    }

    func testPausedScheduleYieldsOnlyTheStartDate() {
        let schedule = SpriteClockSchedule(interval: 0.5, paused: true)
        let start = Date(timeIntervalSinceReferenceDate: 10.3)

        let entries = Array(schedule.entries(from: start, mode: .normal).prefix(3))

        XCTAssertEqual(entries, [start])
    }
}
