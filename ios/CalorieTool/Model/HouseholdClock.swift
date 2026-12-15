import Foundation

/// A calendar date in the household time zone, as "yyyy-MM-dd".
/// Totals and history are grouped by this, never by the phone's own zone.
typealias DayKey = String

/// Day and pace math in the household time zone.
struct HouseholdClock {
    let timeZone: TimeZone
    let calendar: Calendar
    /// Minutes after midnight.
    let dayStartMinutes: Int
    let dayEndMinutes: Int
    let calorieTarget: Int

    init(household: Household) {
        let zone = TimeZone(identifier: household.timezone) ?? .current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        self.timeZone = zone
        self.calendar = calendar
        self.dayStartMinutes = Self.minutes(fromPostgresTime: household.dayStart) ?? 6 * 60
        self.dayEndMinutes = Self.minutes(fromPostgresTime: household.dayEnd) ?? 21 * 60
        self.calorieTarget = household.calorieTarget
    }

    static func minutes(fromPostgresTime text: String) -> Int? {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        return parts[0] * 60 + parts[1]
    }

    static func postgresTime(fromMinutes minutes: Int) -> String {
        String(format: "%02d:%02d:00", minutes / 60, minutes % 60)
    }

    func dayKey(for date: Date) -> DayKey {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Midnight at the start of the day.
    func startOfDay(_ key: DayKey) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// The half-open range of instants that fall on the day.
    func interval(of key: DayKey) -> (start: Date, end: Date)? {
        guard let start = startOfDay(key),
              let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
        return (start, end)
    }

    /// When a new entry on `key` is taken to have been eaten: right now for
    /// today, and the same time of day when adding to a past day.
    func newEntryTime(on key: DayKey, now: Date) -> Date {
        guard key != dayKey(for: now), let start = startOfDay(key) else { return now }
        let c = calendar.dateComponents([.hour, .minute], from: now)
        return calendar.date(bySettingHour: c.hour ?? 12, minute: c.minute ?? 0, second: 0, of: start)
            ?? start
    }

    /// Every day from `first` to `last`, newest first.
    func days(from first: DayKey, through last: DayKey) -> [DayKey] {
        guard var cursor = startOfDay(last), let stop = startOfDay(first), stop <= cursor else {
            return [last]
        }
        var keys: [DayKey] = []
        while cursor >= stop, keys.count < 5000 {
            keys.append(dayKey(for: cursor))
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
        }
        return keys
    }

    /// Share of the day window that has passed, from 0 to 1.
    /// Expected calories rise in a straight line across the window.
    func paceFraction(at now: Date) -> Double {
        let c = calendar.dateComponents([.hour, .minute, .second], from: now)
        let minutesNow = Double((c.hour ?? 0) * 60 + (c.minute ?? 0)) + Double(c.second ?? 0) / 60
        let span = Double(dayEndMinutes - dayStartMinutes)
        guard span > 0 else { return 1 }
        return min(1, max(0, (minutesNow - Double(dayStartMinutes)) / span))
    }

    func expectedCalories(at now: Date) -> Int {
        Int((Double(calorieTarget) * paceFraction(at: now)).rounded())
    }

    // MARK: Formatting

    func timeText(_ date: Date) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = timeZone
        return date.formatted(style)
    }

    func dayTitle(_ key: DayKey, today: DayKey) -> String {
        if key == today { return "Today" }
        guard let start = startOfDay(key) else { return key }
        if let yesterday = startOfDay(today).flatMap({ calendar.date(byAdding: .day, value: -1, to: $0) }),
           dayKey(for: yesterday) == key {
            return "Yesterday"
        }
        var style = Date.FormatStyle().weekday(.abbreviated).month(.abbreviated).day()
        if key.prefix(4) != today.prefix(4) { style = style.year() }
        style.timeZone = timeZone
        return start.formatted(style)
    }
}

extension Double {
    /// Grams for display: whole numbers, no trailing ".0".
    var gramsText: String { "\(Int(self.rounded())) g" }
}

extension Int {
    var groupedText: String { self.formatted(.number.grouping(.automatic)) }
}
