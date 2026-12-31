import AppKit

typealias PreferencesPaneIdentifier = NSToolbarItem.Identifier

extension PreferencesPaneIdentifier {
  static let advanced = Self("advanced")
  static let appearance = Self("appearance")
  static let general = Self("general")
  static let ignore = Self("ignore")
  static let pins = Self("pins")
  static let quickSearch = Self("quickSearch")
  static let scriptCommands = Self("scriptCommands")
  static let snippets = Self("snippets")
  static let storage = Self("storage")
}
