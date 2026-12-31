import Carbon
import Foundation

class KeyboardLayout {
  struct Keystroke {
    let keyCode: CGKeyCode
    var shifted = false
  }

  static var current: KeyboardLayout { KeyboardLayout() }

  // Dvorak - QWERTY ⌘ (https://github.com/p0deje/Maccy/issues/482)
  // bépo 1.1 - Azerty ⌘ (https://github.com/p0deje/Maccy/issues/520)
  var commandSwitchesToQWERTY: Bool { localizedName.hasSuffix("⌘") }

  var localizedName: String {
    if let inputSource, let value = TISGetInputSourceProperty(inputSource, kTISPropertyLocalizedName) {
      return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
    } else {
      return ""
    }
  }

  private let inputSource: TISInputSource?

  init() {
    inputSource = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
  }

  /// Resolve only keys that can be typed directly, without dead keys, an IME,
  /// or Option combinations that would be interpreted as Alt by a guest.
  func directKeystrokes() -> [String: Keystroke] {
    Self.directKeystrokes(inputSource: inputSource, keyboardType: UInt32(LMGetKbdType()))
  }

  static func directKeystrokes(inputSource: TISInputSource?, keyboardType: UInt32) -> [String: Keystroke] {
    var keys: [String: Keystroke] = [
      "\t": Keystroke(keyCode: CGKeyCode(kVK_Tab)),
      "\n": Keystroke(keyCode: CGKeyCode(kVK_Return)),
      "\r": Keystroke(keyCode: CGKeyCode(kVK_Return)),
      "\r\n": Keystroke(keyCode: CGKeyCode(kVK_Return))
    ]
    guard let inputSource,
          let property = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData) else { return keys }
    let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
    guard let bytes = CFDataGetBytePtr(data) else { return keys }
    let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
    let candidates = Array(CGKeyCode(0)...CGKeyCode(kVK_ANSI_Grave)) +
      [CGKeyCode(kVK_JIS_Yen), CGKeyCode(kVK_JIS_Underscore)]
    for shifted in [false, true] {
      let modifiers = shifted ? UInt32(shiftKey >> 8) : 0
      for keyCode in candidates {
        var deadKey: UInt32 = 0
        var length = 0
        var units = [UniChar](repeating: 0, count: 8)
        let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDown), modifiers,
                                    keyboardType, 0, &deadKey, units.count, &length, &units)
        guard status == noErr, deadKey == 0, length > 0 else { continue }
        let text = String(decoding: units.prefix(length), as: UTF16.self)
        guard !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              keys[text] == nil else { continue }
        keys[text] = Keystroke(keyCode: keyCode, shifted: shifted)
      }
    }
    return keys
  }

  static func insertionEvents(
    for character: Character,
    keystroke: Keystroke?,
    source: CGEventSource? = CGEventSource(stateID: .privateState)
  ) -> [CGEvent] {
    // Unmapped Unicode still works in text-aware apps. Use an unmapped key
    // code for that fallback so raw-key consumers don't mistake it for 'A'.
    let keyCode = keystroke?.keyCode ?? 0xFF
    guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
          let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else { return [] }
    let shiftFlags: CGEventFlags = [.maskShift, CGEventFlags(rawValue: 0x02)] // NX_DEVICELSHIFTKEYMASK
    down.flags = keystroke?.shifted == true ? shiftFlags : []
    up.flags = down.flags
    if let keystroke {
      guard keystroke.shifted else { return [down, up] }
      let leftShift = CGKeyCode(kVK_Shift)
      guard let press = CGEvent(keyboardEventSource: source, virtualKey: leftShift, keyDown: true),
            let release = CGEvent(keyboardEventSource: source, virtualKey: leftShift, keyDown: false) else { return [] }
      press.type = .flagsChanged
      press.flags = shiftFlags
      release.type = .flagsChanged
      release.flags = []
      return [press, down, up, release]
    }

    let units = Array(String(character).utf16)
    units.withUnsafeBufferPointer { buffer in
      guard let base = buffer.baseAddress else { return }
      down.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: base)
    }
    // Core Graphics may truncate long payloads. Never send half a grapheme.
    var actualLength = 0
    down.keyboardGetUnicodeString(maxStringLength: 0, actualStringLength: &actualLength, unicodeString: nil)
    return actualLength == units.count ? [down, up] : []
  }
}
