import AppKit

class ColorImage {
  static func from(_ colorHex: String) -> NSImage? {
    guard let color = color(from: colorHex) else {
      return nil
    }

    let image = NSImage(size: NSSize(width: 12, height: 12))
    image.lockFocus()
    color.drawSwatch(in: NSRect(x: 0, y: 0, width: 12, height: 12))
    image.unlockFocus()

    return image
  }

  private static func color(from value: String) -> NSColor? {
    var hex = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if hex.hasPrefix("#") {
      hex.removeFirst()
    }

    if hex.count == 3 {
      hex = hex.map { "\($0)\($0)" }.joined()
    }

    guard hex.count == 6 || hex.count == 8,
          let number = UInt64(hex, radix: 16) else {
      return nil
    }

    let red: UInt64
    let green: UInt64
    let blue: UInt64
    let alpha: UInt64
    if hex.count == 8 {
      red = (number >> 24) & 0xff
      green = (number >> 16) & 0xff
      blue = (number >> 8) & 0xff
      alpha = number & 0xff
    } else {
      red = (number >> 16) & 0xff
      green = (number >> 8) & 0xff
      blue = number & 0xff
      alpha = 0xff
    }

    return NSColor(
      calibratedRed: CGFloat(red) / 255,
      green: CGFloat(green) / 255,
      blue: CGFloat(blue) / 255,
      alpha: CGFloat(alpha) / 255
    )
  }
}
