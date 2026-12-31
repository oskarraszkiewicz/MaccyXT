import Foundation

/// Validate form rows in the shared applet format without presenting or submitting them.
struct MenuSourceForm: Decodable, Equatable, Sendable {
  enum Value: Decodable, Equatable, Sendable {
    case text(String), number(Double), toggle(Bool)

    init(from decoder: Decoder) throws {
      let container = try decoder.singleValueContainer()
      if let value = try? container.decode(String.self) { self = .text(value) }
      else if let value = try? container.decode(Bool.self) { self = .toggle(value) }
      else { self = .number(try container.decode(Double.self)) }
    }
  }

  struct Field: Decodable, Equatable, Identifiable, Sendable {
    enum Kind: String, Decodable, Sendable { case text, multiline, number, toggle, choice }

    struct Option: Decodable, Equatable, Identifiable, Sendable {
      let id: String
      let title: String
    }

    let id: String
    let title: String
    let type: Kind
    let required: Bool?
    let `default`: Value?
    let options: [Option]?
    let min: Double?
    let max: Double?

    fileprivate var isValid: Bool {
      guard MenuSourceForm.validID(id), MenuSourceForm.validTitle(title) else { return false }
      if type == .choice {
        guard let options, (1...24).contains(options.count), Set(options.map(\.id)).count == options.count,
              options.allSatisfy({ MenuSourceForm.validID($0.id) && MenuSourceForm.validTitle($0.title) })
        else { return false }
      } else if options != nil { return false }
      if type == .number {
        guard [min, max].compactMap({ $0 }).allSatisfy(Self.validNumber),
              (min ?? -Self.numberLimit) <= (max ?? Self.numberLimit) else { return false }
      } else if min != nil || max != nil { return false }
      return self.default.map(accepts) ?? true
    }

    private func accepts(_ value: Value) -> Bool {
      switch (type, value) {
      case (.text, .text(let text)), (.multiline, .text(let text)):
        return text.utf8.count <= 2048
          && !text.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0) && !(type == .multiline && $0 == "\n")
          }
          && (type != .text || text.rangeOfCharacter(from: .newlines) == nil)
          && (required != true || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      case (.number, .number(let number)):
        return Self.validNumber(number) && (min ?? -Self.numberLimit) <= number && number <= (max ?? Self.numberLimit)
      case (.toggle, .toggle): return true
      case (.choice, .text(let option)): return options?.contains(where: { $0.id == option }) == true
      default: return false
      }
    }

    private static let numberLimit = 1e12
    private static func validNumber(_ value: Double) -> Bool { value.isFinite && abs(value) <= numberLimit }
  }

  let id: String
  let title: String
  let fields: [Field]
  private enum CodingKeys: String, CodingKey { case id, title, fields }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    title = try container.decode(String.self, forKey: .title)
    fields = try container.decode([Field].self, forKey: .fields)
    guard Self.validID(id), Self.validTitle(title), (1...12).contains(fields.count),
          Set(fields.map(\.id)).count == fields.count, fields.allSatisfy(\.isValid) else {
      throw DecodingError.dataCorruptedError(forKey: .fields, in: container, debugDescription: "Invalid form")
    }
  }

  fileprivate static func validID(_ id: String) -> Bool {
    func ascii(_ byte: UInt8) -> Bool { (48...57).contains(byte) || (97...122).contains(byte) }
    return (1...64).contains(id.utf8.count) && id.utf8.first.map(ascii) == true
      && id.utf8.allSatisfy { ascii($0) || $0 == 45 }
  }

  private static func validTitle(_ title: String) -> Bool {
    title.utf8.count <= 120 && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && title.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) == nil
  }
}
