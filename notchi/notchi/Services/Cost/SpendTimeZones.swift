import Foundation

/// The time zones spend has been counted in. Spend stays on the day it was first counted on: sorting it into
/// a new time zone's days would move some of it to another day, where a trip would count it twice or lose it.
nonisolated struct SpendTimeZones: Codable, Equatable, Sendable {
    private struct Stay: Codable, Equatable, Sendable {
        let start: Date
        let timeZoneIdentifier: String
    }

    /// Oldest first.
    private var stays: [Stay] = []

    /// Counts what is spent from `start` on in this time zone; the first one covers all earlier spend too.
    mutating func move(to timeZoneIdentifier: String, from start: Date) {
        guard stays.last?.timeZoneIdentifier != timeZoneIdentifier else { return }
        stays.append(Stay(start: stays.isEmpty ? .distantPast : start, timeZoneIdentifier: timeZoneIdentifier))
    }

    /// Names the day a moment's spend belongs to.
    func dayKey(in calendar: Calendar) -> @Sendable (Date) -> String {
        let stays = stays.map { stay in
            var local = calendar
            local.timeZone = TimeZone(identifier: stay.timeZoneIdentifier) ?? calendar.timeZone
            return (start: stay.start, calendar: local)
        }
        return { date in
            DailyCostReport.dayKey(date, calendar: stays.last { $0.start <= date }?.calendar ?? calendar)
        }
    }
}
