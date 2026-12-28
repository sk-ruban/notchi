import SwiftUI

/// A fixed-rate timeline schedule: fires on whole multiples of `interval`, or only once while
/// paused. `.periodic` cannot be paused, and `.animation` is meant for continuous motion.
struct SpriteClockSchedule: TimelineSchedule {
    let interval: TimeInterval
    var paused = false

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        guard !paused, interval > 0 else {
            return AnyIterator([startDate].makeIterator())
        }

        let grid = (startDate.timeIntervalSinceReferenceDate / interval).rounded(.down) * interval
        var next = Date(timeIntervalSinceReferenceDate: grid)
        return AnyIterator {
            defer { next = next.addingTimeInterval(interval) }
            return next
        }
    }
}
