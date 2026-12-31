import XCTest
import Defaults
@testable import Maccy

class SorterTests: XCTestCase {
  let savedPinTo = Defaults[.pinTo]
  let sorter = Sorter()

  var item1: HistoryItem!
  var item2: HistoryItem!
  var item3: HistoryItem!

  @MainActor
  override func setUp() {
    super.setUp()
    item1 = historyItem(value: "foo", firstCopiedAt: -300, lastCopiedAt: -100, numberOfCopies: 3)
    item2 = historyItem(value: "bar", firstCopiedAt: -400, lastCopiedAt: -300, numberOfCopies: 2)
    item3 = historyItem(value: "bar", firstCopiedAt: -200, lastCopiedAt: -200, numberOfCopies: 1)
  }

  override func tearDown() {
    super.tearDown()
    Defaults[.pinTo] = savedPinTo
  }

  func testSortByLastCopiedAt() {
    XCTAssertEqual(sorter.sort([item1, item2, item3], by: .lastCopiedAt), [item1, item3, item2])
  }

  func testSortByFirstCopiedAt() {
    XCTAssertEqual(sorter.sort([item1, item2, item3], by: .firstCopiedAt), [item3, item1, item2])
  }

  func testSortByNumberOfCopies() {
    XCTAssertEqual(sorter.sort([item1, item2, item3], by: .numberOfCopies), [item1, item2, item3])
  }

  func testSortByPinToTop() {
    Defaults[.pinTo] = .top

    item1.pin = "a"
    item3.pin = "b"
    XCTAssertEqual(sorter.sort([item1, item2, item3], by: .lastCopiedAt), [item1, item3, item2])
  }

  func testSortByPinToBottom() {
    Defaults[.pinTo] = .bottom

    item1.pin = "a"
    item3.pin = "b"
    XCTAssertEqual(sorter.sort([item1, item2, item3], by: .lastCopiedAt), [item2, item1, item3])
  }

  func testEqualKeysKeepInputOrderWithinEachPinGroup() {
    item1.pin = "b"
    item3.pin = "c"
    for item in [item2!, item3!] {
      item.firstCopiedAt = item1.firstCopiedAt
      item.lastCopiedAt = item1.lastCopiedAt
      item.numberOfCopies = item1.numberOfCopies
    }
    for mode in Sorter.By.allCases {
      Defaults[.pinTo] = .top
      XCTAssertEqual(sorter.sort([item3, item2, item1], by: mode), [item3, item1, item2])
      Defaults[.pinTo] = .bottom
      XCTAssertEqual(sorter.sort([item3, item2, item1], by: mode), [item2, item3, item1])
    }
  }

  @MainActor
  func testBinaryInsertionMatchesStableSortingIncludingTiesAndPins() {
    let savedSortBy = Defaults[.sortBy]
    defer { Defaults[.sortBy] = savedSortBy }
    item1.pin = "b"
    let candidate = historyItem(value: "new", firstCopiedAt: -300, lastCopiedAt: -100, numberOfCopies: 3)
    candidate.firstCopiedAt = item1.firstCopiedAt
    candidate.lastCopiedAt = item1.lastCopiedAt
    for mode in Sorter.By.allCases {
      Defaults[.sortBy] = mode
      for pinTo in [PinsPosition.top, .bottom] {
        Defaults[.pinTo] = pinTo
        for pin: String? in [nil, "c"] {
          candidate.pin = pin
          let original = sorter.sort([item1, item2, item3])
          var inserted = original
          inserted.insert(candidate, at: sorter.insertionIndex(for: candidate, in: original.map {
            HistoryItemDecorator($0)
          }))
          XCTAssertEqual(inserted, sorter.sort(original + [candidate]))
        }
      }
    }
  }

  @MainActor
  private func historyItem(
    value: String,
    firstCopiedAt: Int,
    lastCopiedAt: Int,
    numberOfCopies: Int
  ) -> HistoryItem {
    let contents = [HistoryItemContent(type: "", value: value.data(using: .utf8)!)]
    let item = HistoryItem()
    Storage.shared.context.insert(item)
    item.contents = contents
    item.firstCopiedAt = Date(timeIntervalSinceNow: TimeInterval(firstCopiedAt))
    item.lastCopiedAt = Date(timeIntervalSinceNow: TimeInterval(lastCopiedAt))
    item.numberOfCopies = numberOfCopies
    return item
  }
}
