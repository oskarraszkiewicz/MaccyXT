// From the project root: xcrun swiftc Maccy/KeyboardLayout.swift Scripts/tests/test_keyboard_insertion.swift -o build/keyboard-check
import Carbon
import Foundation

@main
struct KeyboardInsertionChecks {
  static func main() {
    let us = keystrokes(layoutID: "com.apple.keylayout.US")
    let french = keystrokes(layoutID: "com.apple.keylayout.French")
    precondition(us["q"]?.keyCode == CGKeyCode(kVK_ANSI_Q))
    precondition(french["a"]?.keyCode == CGKeyCode(kVK_ANSI_Q))
    precondition(us["é"] == nil)
    precondition(french["é"]?.keyCode == CGKeyCode(kVK_ANSI_2))
    checkPhysical("b", keys: us, keyCode: kVK_ANSI_B)
    checkPhysical("Z", keys: us, keyCode: kVK_ANSI_Z, shifted: true)
    checkPhysical("!", keys: us, keyCode: kVK_ANSI_1, shifted: true)
    checkPhysical(" ", keys: us, keyCode: kVK_Space)
    checkPhysical("\t", keys: us, keyCode: kVK_Tab)
    checkPhysical("\n", keys: us, keyCode: kVK_Return)
    checkPhysical("\r\n", keys: us, keyCode: kVK_Return)

    for character: Character in ["ą", "👩🏽‍💻", "e\u{301}", "🇵🇱"] {
      let events = KeyboardLayout.insertionEvents(for: character, keystroke: us[String(character)])
      precondition(events.map(\.type) == [.keyDown, .keyUp])
      precondition(events.allSatisfy { $0.getIntegerValueField(.keyboardEventKeycode) == 0xFF && $0.flags.isEmpty })
      precondition(unicode(in: events[0]) == Array(String(character).utf16))
      precondition(unicode(in: events[1]).isEmpty)
    }
    let longCharacter = Character("a" + String(repeating: "\u{301}", count: 128))
    let longEvents = KeyboardLayout.insertionEvents(for: longCharacter, keystroke: nil)
    if let down = longEvents.first {
      precondition(unicode(in: down) == Array(String(longCharacter).utf16))
    }
    print("Keyboard insertion checks passed (US and French layouts, raw keys, Shift, Unicode).")
  }

  static func checkPhysical(_ character: Character, keys: [String: KeyboardLayout.Keystroke],
                            keyCode: Int, shifted: Bool = false) {
    let events = KeyboardLayout.insertionEvents(for: character, keystroke: keys[String(character)])
    let types: [CGEventType] = shifted ? [.flagsChanged, .keyDown, .keyUp, .flagsChanged] : [.keyDown, .keyUp]
    let codes = shifted ? [kVK_Shift, keyCode, keyCode, kVK_Shift] : [keyCode, keyCode]
    precondition(events.map(\.type) == types, "Wrong event types for \(character)")
    precondition(events.map { Int($0.getIntegerValueField(.keyboardEventKeycode)) } == codes)
    precondition(events.map { $0.flags.contains(.maskShift) } == (shifted ? [true, true, true, false] : [false, false]))
  }

  static func keystrokes(layoutID: String) -> [String: KeyboardLayout.Keystroke] {
    let filter = [kTISPropertyInputSourceID as String: layoutID] as CFDictionary
    let sources = TISCreateInputSourceList(filter, true).takeRetainedValue() as NSArray
    precondition(sources.count == 1, "Missing macOS layout \(layoutID)")
    let layout = unsafeBitCast(sources[0] as AnyObject, to: TISInputSource.self)
    return KeyboardLayout.directKeystrokes(inputSource: layout, keyboardType: UInt32(LMGetKbdType()))
  }

  static func unicode(in event: CGEvent) -> [UniChar] {
    var length = 0
    var units = [UniChar](repeating: 0, count: 256)
    event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
    return Array(units.prefix(length))
  }
}
