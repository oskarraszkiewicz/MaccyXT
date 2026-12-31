import Darwin
import Foundation

/// Values shared by the integration wire formats: IDs, colours and web links.
enum IntegrationValues {
  enum ColorError: Error {
    case invalidFormat
    case invalidDigit
  }

  static func isValidID(_ candidate: String) -> Bool {
    let bytes = candidate.utf8
    let isAlphanumeric: (UInt8) -> Bool = { (48...57).contains($0) || (97...122).contains($0) }
    guard (1...64).contains(bytes.count), let first = bytes.first, isAlphanumeric(first) else { return false }
    return bytes.allSatisfy { $0 == 45 || isAlphanumeric($0) }
  }

  static func rgb(_ value: String) throws(ColorError) -> UInt32 {
    let bytes = value.utf8
    guard bytes.count == 7, bytes.first == 35 else { throw .invalidFormat }
    var rgb: UInt32 = 0
    for byte in bytes.dropFirst() {
      let digit: UInt8
      switch byte {
      case 48...57: digit = byte - 48
      case 65...70: digit = byte - 55
      case 97...102: digit = byte - 87
      default: throw .invalidDigit
      }
      rgb = (rgb << 4) | UInt32(digit)
    }
    return rgb
  }

  static func validWebURL(_ address: String) -> URL? {
    let source = address.trimmingCharacters(in: .whitespacesAndNewlines)
    let disallowed = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
    guard source.utf8.count <= 2_048, source.rangeOfCharacter(from: disallowed) == nil,
          !source.contains("\\"), validPercentEscapes(in: source),
          let parts = URLComponents(string: source),
          let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
          let host = parts.host, !host.isEmpty, host.rangeOfCharacter(from: disallowed) == nil,
          !host.contains(where: { "/\\?#@%".contains($0) }), validHost(host),
          parts.user == nil, parts.password == nil,
          parts.port.map({ (1...65_535).contains($0) }) ?? true else { return nil }
    return parts.url
  }

  private static func validHost(_ host: String) -> Bool {
    if host.hasPrefix("[") && host.hasSuffix("]") {
      var address = in6_addr()
      return String(host.dropFirst().dropLast()).withCString { inet_pton(AF_INET6, $0, &address) == 1 }
    }
    return !host.contains(where: { "[]:".contains($0) }) && host.contains { $0 != "." }
  }

  private static func validPercentEscapes(in input: String) -> Bool {
    func isHex(_ byte: UInt8) -> Bool {
      (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
    }
    var bytes = input.utf8.makeIterator()
    while let byte = bytes.next() {
      if byte == 0x25 {
        guard let first = bytes.next(), let second = bytes.next(),
              isHex(first), isHex(second) else { return false }
      }
    }
    return true
  }
}
