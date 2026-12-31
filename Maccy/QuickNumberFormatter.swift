import Foundation

enum QuickNumberFormatter {
  static func format(_ value: Double, locale: Locale = .current) -> String {
    let formatter = NumberFormatter()
    formatter.locale = locale
    formatter.numberStyle = .decimal
    formatter.usesGroupingSeparator = true
    formatter.groupingSeparator = " "
    formatter.groupingSize = 3
    formatter.maximumFractionDigits = 6
    formatter.minimumFractionDigits = 0
    formatter.roundingMode = .halfUp

    // Avoid displaying values that round to a misleading negative zero.
    let roundingThreshold = pow(10.0, -Double(formatter.maximumFractionDigits)) / 2
    let normalizedValue = abs(value) < roundingThreshold ? 0 : value

    return formatter.string(from: NSNumber(value: normalizedValue)) ?? String(normalizedValue)
  }
}
