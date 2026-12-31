import XCTest
@testable import Maccy

final class ShortenedTests: XCTestCase {
  func testShortenedReturnsAtMostMaxLength() {
    XCTAssertEqual("abcdef".shortened(to: 3), "abc")
  }

  func testShortenedNoOpWhenWithinLimit() {
    XCTAssertEqual("abc".shortened(to: 3), "abc")
    XCTAssertEqual("".shortened(to: 3), "")
  }

  func testShortenedLargeCapIsNoOp() {
    XCTAssertEqual("abcdefghij".shortened(to: 1_000), "abcdefghij")
  }

  func testShortenedResultNeverExceedsMaxLength() {
    let input = "abcdef"
    for length in 0...8 {
      let result = input.shortened(to: length)
      XCTAssertLessThanOrEqual(result.count, length, "shortened(to: \(length)) must be <= \(length) chars")
      XCTAssertEqual(result.count, min(length, input.count))
    }
  }

  func testDisplaySafeShortenedLimitsCombiningMarks() {
    let zalgo = "a" + String(repeating: "\u{0301}", count: 10_000) + "b"

    let result = zalgo.displaySafeShortened(to: 100)

    XCTAssertEqual(result, "[Complex Unicode text]")
    XCTAssertLessThanOrEqual(result.utf16.count, 100)
  }

  func testDisplaySafeShortenedReplacesExcessiveSupplementaryScalars() {
    let input = String(repeating: "😀", count: 65)

    XCTAssertEqual(input.displaySafeShortened(to: 500), "[Complex Unicode text]")
  }

  func testDisplaySafeShortenedPreservesNormalUnicode() {
    let input = "Zażółć gęślą jaźń 👨‍👩‍👧‍👦"

    XCTAssertEqual(input.displaySafeShortened(to: 100), input)
  }

  func testDisplaySafeShortenedUsesUTF16LimitWithoutSplittingScalar() {
    XCTAssertEqual("😀😀".displaySafeShortened(to: 3), "😀")
    XCTAssertEqual("abc".displaySafeShortened(to: 0), "")
  }
}
