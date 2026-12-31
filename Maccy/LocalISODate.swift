import Foundation

// A calendar date in the user's time zone, not a UTC timestamp.
enum LocalISODate {
  private static let formatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = .autoupdatingCurrent
    formatter.dateFormat = "yyyy-MM-dd"
    formatter.isLenient = false
    return formatter
  }()

  static func parse(_ text: String) -> Date? { formatter.date(from: text) }
  static func string(from date: Date) -> String { formatter.string(from: date) }
}
