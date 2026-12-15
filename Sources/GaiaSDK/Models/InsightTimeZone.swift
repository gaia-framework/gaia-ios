import Foundation

/// Insights uses named time zones so the same schedule follows seasonal clock changes.
/// Keep the account's original identifier on the wire, even when Foundation uses an alias.
public enum InsightTimeZone {
    public static func resolve(_ identifier: String) -> TimeZone? {
        guard identifier == "UTC" || identifier == "GMT" || identifier.contains("/") else { return nil }
        return TimeZone(identifier: identifier)
    }
}
