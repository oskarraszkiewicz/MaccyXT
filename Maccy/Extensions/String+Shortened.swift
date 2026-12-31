extension String {
  func shortened(to maxLength: Int) -> String {
    guard count > maxLength else {
      return self
    }

    return String(self[startIndex..<index(startIndex, offsetBy: maxLength)])
  }

  /// Produces a bounded string that is safe to hand to AppKit/SwiftUI text layout.
  ///
  /// A single extended grapheme cluster may contain an effectively unbounded number
  /// of combining marks (commonly called Zalgo text). Character-based truncation
  /// does not protect against that and can make CoreText spend a very long time
  /// laying out one history row. Iterate over Unicode scalars instead and cap both
  /// the input work and the number of marks attached to a base character.
  func displaySafeShortened(
    to maxUTF16Length: Int,
    maxCombiningMarksPerBase: Int = 1
  ) -> String {
    guard maxUTF16Length > 0 else { return "" }

    let inputBudget = maxUTF16Length.multipliedReportingOverflow(by: 4)
    let maxInputUTF16Length = inputBudget.overflow ? Int.max : inputBudget.partialValue
    var result = String.UnicodeScalarView()
    var outputUTF16Length = 0
    var inputUTF16Length = 0
    var combiningMarks = 0
    var discardedCombiningMarks = 0
    var supplementaryScalars = 0
    var formatScalars = 0

    for scalar in unicodeScalars {
      let scalarUTF16Length = scalar.value > 0xFFFF ? 2 : 1
      inputUTF16Length += scalarUTF16Length
      guard inputUTF16Length <= maxInputUTF16Length else { break }

      switch scalar.properties.generalCategory {
      case .nonspacingMark, .spacingMark, .enclosingMark:
        guard combiningMarks < maxCombiningMarksPerBase else {
          discardedCombiningMarks += 1
          guard discardedCombiningMarks <= 16 else { return "[Complex Unicode text]" }
          continue
        }
        combiningMarks += 1
      case .format:
        formatScalars += 1
        guard formatScalars <= 32 else { return "[Complex Unicode text]" }
        combiningMarks = 0
      default:
        combiningMarks = 0
      }

      if scalar.value > 0xFFFF {
        supplementaryScalars += 1
        guard supplementaryScalars <= 64 else { return "[Complex Unicode text]" }
      }

      guard outputUTF16Length + scalarUTF16Length <= maxUTF16Length else { break }
      result.append(scalar)
      outputUTF16Length += scalarUTF16Length
    }

    return String(result)
  }
}
