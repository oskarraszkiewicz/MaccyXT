import Defaults
import Foundation

enum EmojiSkinTone: String, CaseIterable, Defaults.Serializable, Sendable {
  static let preferenceKey = "emojiSkinTone"

  case standard
  case light
  case mediumLight
  case medium
  case mediumDark
  case dark

  var title: String {
    NSLocalizedString("EmojiSkinTone_\(rawValue)", tableName: "GeneralSettings", comment: "")
  }

  var preview: String {
    guard let modifier, let scalar = UnicodeScalar(modifier) else { return "👋" }
    return "👋" + String(scalar)
  }

  var modifier: UInt32? {
    switch self {
    case .standard: nil
    case .light: 0x1F3FB
    case .mediumLight: 0x1F3FC
    case .medium: 0x1F3FD
    case .mediumDark: 0x1F3FE
    case .dark: 0x1F3FF
    }
  }

  static func uniformTone(in value: String) -> EmojiSkinTone? {
    let modifiers = Set(value.unicodeScalars.map(\.value).filter { (0x1F3FB...0x1F3FF).contains($0) })
    if modifiers.isEmpty { return .standard }
    guard modifiers.count == 1 else { return nil }
    return allCases.first { $0.modifier == modifiers.first }
  }

  static func familyKey(for value: String) -> String {
    let scalars = value.unicodeScalars.filter {
      !(0x1F3FB...0x1F3FF).contains($0.value) && $0.value != 0xFE0E && $0.value != 0xFE0F
    }
    let key = String(String.UnicodeScalarView(scalars))
    // Unicode uses a single scalar for the neutral/same-tone forms and ZWJ
    // sequences for mixed tones in these families.
    switch key {
    case "🫱‍🫲": return "🤝"
    case "👩‍🤝‍👨": return "👫"
    case "👨‍🤝‍👨": return "👬"
    case "👩‍🤝‍👩": return "👭"
    case "🧑‍❤‍🧑": return "💑"
    case "🧑‍❤‍💋‍🧑": return "💏"
    case "🧑‍🐰‍🧑": return "👯"
    case "👩‍🐰‍👩": return "👯‍♀"
    case "👨‍🐰‍👨": return "👯‍♂"
    case "🧑‍🫯‍🧑": return "🤼"
    case "👩‍🫯‍👩": return "🤼‍♀"
    case "👨‍🫯‍👨": return "🤼‍♂"
    default: return key
    }
  }
}

/// Only catalogued, supported emoji are candidates. The index is small (emoji
/// records only), shared with the database actor, and never includes history.
struct EmojiSkinToneIndex: Sendable {
  struct Entry: Sendable {
    let position: Int
    let character: UnicodeCharacter
  }

  private let familiesByValue: [String: String]
  private let candidates: [String: [EmojiSkinTone: Entry]]

  init(entries: [Entry]) {
    let families = Dictionary(grouping: entries) { EmojiSkinTone.familyKey(for: $0.character.value) }
    var familiesByValue: [String: String] = [:]
    var candidates: [String: [EmojiSkinTone: Entry]] = [:]
    let supported = CharacterSupport.supportedValues(entries.map { $0.character.value })
    let supportedPositions = Set(zip(entries, supported).compactMap { $1 ? $0.position : nil })
    let variantFamilies = Dictionary(grouping: entries.filter { $0.character.hasVariants }) {
      $0.character.baseName ?? $0.character.value
    }.mapValues { Set($0.map { EmojiSkinTone.familyKey(for: $0.character.value) }) }

    for (family, members) in families {
      guard !family.isEmpty else { continue }
      guard members.contains(where: {
        $0.character.value.unicodeScalars.contains { (0x1F3FB...0x1F3FF).contains($0.value) }
      }) else { continue }
      for entry in members {
        familiesByValue[entry.character.value] = family
        guard supportedPositions.contains(entry.position),
              let tone = EmojiSkinTone.uniformTone(in: entry.character.value),
              candidates[family]?[tone] == nil else { continue }
        let item = entry.character
        // A color-only group has no remaining choices once its tone is global.
        let hasVariants = item.hasVariants
          && variantFamilies[item.baseName ?? item.value]?.count != 1
        let character = UnicodeCharacter(
          value: item.value, name: item.name, codepoints: item.codepoints, group: item.group,
          subgroup: item.subgroup, baseName: item.baseName, keywords: item.keywords,
          popularity: item.popularity, hasVariants: hasVariants
        )
        candidates[family, default: [:]][tone] = Entry(position: entry.position, character: character)
      }
    }
    self.familiesByValue = familiesByValue
    self.candidates = candidates
  }

  func replacement(for value: String, tone: EmojiSkinTone) -> Entry? {
    guard let family = familiesByValue[value] else { return nil }
    // Fall back to a supported neutral emoji, never to an invalid sequence or
    // another person's skin tone when this system lacks the requested glyph.
    return candidates[family]?[tone] ?? candidates[family]?[.standard]
  }

  func applying(_ tone: EmojiSkinTone, to item: UnicodeCharacter) -> UnicodeCharacter {
    replacement(for: item.value, tone: tone)?.character ?? item
  }
}
