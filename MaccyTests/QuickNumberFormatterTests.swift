import XCTest
@testable import Maccy

final class QuickNumberFormatterTests: XCTestCase {
  func testPowerBindsBeforeUnaryMinus() {
    XCTAssertEqual(ExpressionParser.evaluate("-2^2"), -4)
    XCTAssertEqual(ExpressionParser.evaluate("(-2)^2"), 4)
    XCTAssertEqual(ExpressionParser.evaluate("2^-2"), 0.25)
    XCTAssertEqual(ExpressionParser.evaluate("2^3^2"), 512)
    XCTAssertEqual(ExpressionParser.evaluate("-2^-2"), -0.25)
    XCTAssertEqual(ExpressionParser.evaluate("3 * -2^2"), -12)
    XCTAssertEqual(ExpressionParser.evaluate("50% * 8"), 4)
  }

  func testUsesGroupingSeparatorAndRoundsFractionalDigits() {
    XCTAssertEqual(
      QuickNumberFormatter.format(1_234_567.8912345, locale: Locale(identifier: "en_US_POSIX")),
      "1 234 567.891235"
    )
  }

  func testOmitsTrailingZeros() {
    XCTAssertEqual(
      QuickNumberFormatter.format(1_000.5, locale: Locale(identifier: "en_US_POSIX")),
      "1 000.5"
    )
  }

  func testAvoidsNegativeZeroAfterRounding() {
    XCTAssertEqual(
      QuickNumberFormatter.format(-0.0000004, locale: Locale(identifier: "en_US_POSIX")),
      "0"
    )
  }
}
