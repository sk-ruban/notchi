import Foundation

/// A stopwatch for the time a session's sprite has been free to stroll. The island times the stroll
/// on it, so a sprite that has to stand still stops where it is and carries on from there afterwards.
struct StrollClock: Equatable {
    private var banked: TimeInterval = 0
    private var runningSince: Date?

    init(runningSince: Date? = nil) {
        self.runningSince = runningSince
    }

    var isRunning: Bool { runningSince != nil }

    func time(at date: Date) -> TimeInterval {
        guard let runningSince else { return banked }
        return banked + max(0, date.timeIntervalSince(runningSince))
    }

    mutating func setRunning(_ running: Bool, at date: Date) {
        guard running != isRunning else { return }
        banked = time(at: date)
        runningSince = running ? date : nil
    }
}
