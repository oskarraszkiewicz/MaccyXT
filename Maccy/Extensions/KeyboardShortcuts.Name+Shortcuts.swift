import Foundation
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
  static let popup = named("popup", Shortcut(.c, modifiers: [.command, .shift]))
  static let quickSearch = named("quickSearch", Shortcut(.space, modifiers: [.command]))
  static let characterPicker = named("characterPicker", Shortcut(.space, modifiers: [.control, .command]))
  static let pin = named("pin", Shortcut(.p, modifiers: [.option]))
  static let delete = named("delete", Shortcut(.delete, modifiers: [.option]))
  static let togglePreview = named("togglePreview", Shortcut(.space, modifiers: [.control]))

  private static func named(_ name: String, _ shortcut: Shortcut) -> Self {
    guard AppDelegate.isTesting else { return Self(name, default: shortcut) }
    // Name(default:) otherwise registers the global key and persists it in
    // UserDefaults.standard. UI launch arguments still override these defaults.
    let key = AppDelegate.isUnitTesting ? "MaccyTests.\(name)" : name
    if let data = try? JSONEncoder().encode(shortcut) {
      UserDefaults.standard.register(defaults: ["KeyboardShortcuts_\(key)": String(decoding: data, as: UTF8.self)])
    }
    return Self(key)
  }
}
