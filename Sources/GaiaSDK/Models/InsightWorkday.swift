import Foundation

/// One interval in the account's Insights time zone. Monday is 1, Sunday is 7.
/// An earlier end clock means the interval finishes on the following day.
public struct InsightWorkday: Codable, Identifiable, Equatable, Sendable {
    public let day: Int
    public var start: String
    public var end: String
    public var id: Int { day }

    public init(day: Int, start: String = "09:00", end: String = "17:00") {
        self.day = day
        self.start = start
        self.end = end
    }

    public static let standardWeek = (1...5).map { InsightWorkday(day: $0) }

    public enum Problem: Equatable, Sendable {
        case invalidDays
        case invalidTime(day: Int)
        case overlapping(day: Int, next: Int)
    }

    /// Compare adjacent intervals, including Sunday against Monday of the next week.
    public static func problem(in schedule: [Self]) -> Problem? {
        guard (1...7).contains(schedule.count), Set(schedule.map(\.day)).count == schedule.count,
              schedule.allSatisfy({ (1...7).contains($0.day) }) else { return .invalidDays }
        let sorted = schedule.sorted { $0.day < $1.day }
        let dayMinutes = 24 * 60
        for (index, item) in sorted.enumerated() {
            guard let start = minutes(item.start), let end = minutes(item.end), start != end else {
                return .invalidTime(day: item.day)
            }
            let next = sorted[(index + 1) % sorted.count]
            guard let nextStart = minutes(next.start) else { return .invalidTime(day: next.day) }
            let finish = item.day * dayMinutes + end + (end < start ? dayMinutes : 0)
            let nextDay = next.day + (next.day <= item.day ? 7 : 0)
            if finish > nextDay * dayMinutes + nextStart {
                return .overlapping(day: item.day, next: next.day)
            }
        }
        return nil
    }

    private static func minutes(_ time: String) -> Int? {
        guard time.utf8.count == 5 else { return nil }
        let bytes = Array(time.utf8)
        guard bytes[2] == 58, [0, 1, 3, 4].allSatisfy({ (48...57).contains(bytes[$0]) }),
              let hour = Int(time.prefix(2)), let minute = Int(time.suffix(2)),
              hour < 24, minute < 60 else { return nil }
        return hour * 60 + minute
    }

    var payload: JSONValue {
        .object(["day": .number(Double(day)), "start": .string(start), "end": .string(end)])
    }
}
