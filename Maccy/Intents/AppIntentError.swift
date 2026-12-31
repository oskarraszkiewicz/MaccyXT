import Foundation

enum AppIntentError: Swift.Error, CustomLocalizedStringResourceConvertible {
  case notFound

  static func item(number: Int, in items: [HistoryItemDecorator]) throws -> HistoryItemDecorator {
    guard number > 0, number <= items.count else { throw Self.notFound }
    return items[number - 1]
  }

  var localizedStringResource: LocalizedStringResource {
    switch self {
    case .notFound: return "Clipboard item not found"
    }
  }
}
