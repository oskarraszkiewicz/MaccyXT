import AppKit
import Defaults

// swiftlint:disable identifier_name
// swiftlint:disable type_name
class Sorter {
  enum By: String, CaseIterable, Identifiable, CustomStringConvertible, Defaults.Serializable {
    case lastCopiedAt
    case firstCopiedAt
    case numberOfCopies

    var id: Self { self }

    var description: String {
      switch self {
      case .lastCopiedAt:
        return NSLocalizedString("LastCopiedAt", tableName: "StorageSettings", comment: "")
      case .firstCopiedAt:
        return NSLocalizedString("FirstCopiedAt", tableName: "StorageSettings", comment: "")
      case .numberOfCopies:
        return NSLocalizedString("NumberOfCopies", tableName: "StorageSettings", comment: "")
      }
    }
  }

  func sort(_ items: [HistoryItem], by: By = Defaults[.sortBy]) -> [HistoryItem] {
    let pinsFirst = Defaults[.pinTo] == .top
    // Read each SwiftData property once rather than on every comparison.
    func sorted<Value: Comparable>(by key: KeyPath<HistoryItem, Value>) -> [HistoryItem] {
      items.map { (item: $0, rank: Rank($0, key: key, pinsFirst: pinsFirst)) }
        .sorted { $0.rank < $1.rank }
        .map(\.item)
    }

    switch by {
    case .firstCopiedAt: return sorted(by: \.firstCopiedAt)
    case .lastCopiedAt: return sorted(by: \.lastCopiedAt)
    case .numberOfCopies: return sorted(by: \.numberOfCopies)
    }
  }

  func insertionIndex(for item: HistoryItem, in items: [HistoryItemDecorator]) -> Int {
    let pinsFirst = Defaults[.pinTo] == .top
    func index<Value: Comparable>(by key: KeyPath<HistoryItem, Value>) -> Int {
      let rank = Rank(item, key: key, pinsFirst: pinsFirst)
      var lower = 0
      var upper = items.count
      while lower < upper {
        let middle = lower + (upper - lower) / 2
        let other = Rank(items[middle].item, key: key, pinsFirst: pinsFirst)
        if rank < other { upper = middle } else { lower = middle + 1 }
      }
      return lower
    }

    switch Defaults[.sortBy] {
    case .firstCopiedAt: return index(by: \.firstCopiedAt)
    case .lastCopiedAt: return index(by: \.lastCopiedAt)
    case .numberOfCopies: return index(by: \.numberOfCopies)
    }
  }

  private struct Rank<Value: Comparable>: Comparable {
    let inFirstGroup: Bool
    let value: Value

    init(_ item: HistoryItem, key: KeyPath<HistoryItem, Value>, pinsFirst: Bool) {
      inFirstGroup = (item.pin != nil) == pinsFirst
      value = item[keyPath: key]
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
      lhs.inFirstGroup == rhs.inFirstGroup ? lhs.value > rhs.value : lhs.inFirstGroup
    }
  }
}
// swiftlint:enable identifier_name
// swiftlint:enable type_name
