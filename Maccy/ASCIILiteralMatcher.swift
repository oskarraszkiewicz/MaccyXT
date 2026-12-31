import Foundation

/// Case-insensitive ASCII matching without allocating folded payloads.
/// Unicode inputs return nil so the caller uses Foundation's boundary rules.
struct ASCIILiteralMatcher {
  private let pattern: [UInt8]
  private let prefixes: [Int]

  init?(_ query: String) {
    guard !query.isEmpty, query.utf8.allSatisfy({ $0 < 128 }) else { return nil }
    pattern = query.utf8.map(Self.lowercase)
    var prefixes = [Int](repeating: 0, count: pattern.count)
    var length = 0
    for index in pattern.indices.dropFirst() {
      while length > 0, pattern[index] != pattern[length] { length = prefixes[length - 1] }
      if pattern[index] == pattern[length] { length += 1 }
      prefixes[index] = length
    }
    self.prefixes = prefixes
  }

  func contains(in text: String) -> Bool? {
    // Native Swift strings expose their UTF-8 bytes without copying. Bridged
    // strings may need a temporary buffer, never a retained full-text index.
    if let result = text.utf8.withContiguousStorageIfAvailable({ contains(in: $0) }) { return result }
    return Array(text.utf8).withUnsafeBufferPointer { contains(in: $0) }
  }

  private func contains(in bytes: UnsafeBufferPointer<UInt8>) -> Bool? {
    // Validate the entire payload before returning a hit: a combining mark
    // after an ASCII letter can change whether Foundation matches that letter.
    var matched = 0
    var found = false
    for (index, byte) in bytes.enumerated() {
      if index.isMultiple(of: 4_096), Task.isCancelled { return false }
      if byte >= 128 { return nil }
      if found { continue }
      let lower = Self.lowercase(byte)
      while matched > 0, lower != pattern[matched] { matched = prefixes[matched - 1] }
      if lower == pattern[matched] {
        matched += 1
        if matched == pattern.count { found = true }
      }
    }
    return found
  }

  private static func lowercase(_ byte: UInt8) -> UInt8 {
    byte >= 65 && byte <= 90 ? byte + 32 : byte
  }
}
