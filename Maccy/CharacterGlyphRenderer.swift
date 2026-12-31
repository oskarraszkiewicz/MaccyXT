import CoreGraphics
import CoreText
import Foundation
import os

/// Reports whether CoreText can render a character using an installed font.
/// Characters missing from every installed font would otherwise appear as a
/// tofu box in the picker.
enum CharacterSupport {
  private static let systemFont = CTFontCreateUIFontForLanguage(.system, 25, nil)
  private static let systemCharacterSet: CharacterSet = {
    let url = AppDelegate.isTesting ? nil : Bundle.main.bundleIdentifier.map {
      URL.cachesDirectory.appending(path: $0).appending(path: "font-coverage-v1.bin")
    }
    return installedCoverage(cacheURL: url)
  }()

  static func installedCoverage(cacheURL: URL?) -> CharacterSet {
    let names = CTFontManagerCopyAvailablePostScriptNames() as? [String] ?? []
    let cache = cacheURL.flatMap { url in
      FontCoverageCache(
        url: url, names: names, fontURLs: CTFontManagerCopyAvailableFontURLs() as? [URL] ?? []
      )
    }
    return cache?.load { scan(names) } ?? scan(names)
  }

  private static func scan(_ names: [String]) -> CharacterSet {
    var characterSet = CharacterSet()
    if let systemFont {
      characterSet.formUnion(CTFontCopyCharacterSet(systemFont) as CharacterSet)
    }
    let coverage = OSAllocatedUnfairLock(initialState: characterSet)
    // Keep the exact per-font coverage, but merge only once per worker.
    // This runs once, on demand, off the main thread.
    let workers = min(4, names.count)
    DispatchQueue.concurrentPerform(iterations: workers) { worker in
      var local = CharacterSet()
      for i in stride(from: worker, to: names.count, by: workers) {
        let font = CTFontCreateWithName(names[i] as CFString, 25, nil)
        local.formUnion(CTFontCopyCharacterSet(font) as CharacterSet)
      }
      coverage.withLock { [local] in $0.formUnion(local) }
    }
    return coverage.withLock { $0 }
  }

  static func isSupported(_ value: String) -> Bool {
    guard !value.isEmpty else { return false }
    guard !value.unicodeScalars.allSatisfy(systemCharacterSet.contains) else { return true }
    guard let systemFont else { return false }
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: [
      NSAttributedString.Key(kCTFontAttributeName as String): systemFont
    ]))
    return !(CTLineGetGlyphRuns(line) as? [CTRun] ?? []).contains { run in
      let attributes = CTRunGetAttributes(run) as NSDictionary
      guard let fontValue = attributes[kCTFontAttributeName as String] else { return false }
      let font = fontValue as! CTFont
      return (CTFontCopyPostScriptName(font) as String).contains("LastResort")
    }
  }

  static func supportedValues(_ values: [String]) -> [Bool] {
    values.map { !$0.isEmpty && $0.unicodeScalars.allSatisfy(systemCharacterSet.contains) }
  }
}

/// Rasterizes color-font glyphs off the UI thread. Keeping CTLine objects in
/// cell layers defers PNG decoding until Core Animation commits on the main thread.
actor CharacterGlyphRenderer {
  struct Key: Hashable, Sendable {
    let value: String
    let scale: CGFloat
    let lightText: Bool
    var fitToCell = false
  }

  static let pointSize: CGFloat = 46
  static let capacity = 128
  private var images: [Key: CGImage] = [:]
  private var order: [Key] = []

  var cachedImageCount: Int { images.count }

  func image(for key: Key) throws -> CGImage {
    try Task.checkCancellation()
    if let image = images[key] {
      touch(key)
      return image
    }
    guard CharacterSupport.isSupported(key.value) else {
      throw CocoaError(.fileReadUnknown)
    }
    let image = try autoreleasepool {
      let scale = min(3, max(1, key.scale))
      let pixels = Int(ceil(Self.pointSize * scale))
      guard let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ), let baseFont = CTFontCreateUIFontForLanguage(.system, 25, nil) else {
        throw CocoaError(.fileReadUnknown)
      }
      let baseLine = CTLineCreateWithAttributedString(NSAttributedString(string: key.value, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): baseFont,
        NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
      ]))
      let baseWidth = CGFloat(CTLineGetTypographicBounds(baseLine, nil, nil, nil))
      let fontSize = key.fitToCell && baseWidth > Self.pointSize - 4
        ? 25 * (Self.pointSize - 4) / baseWidth : 25
      let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil) ?? baseFont
      let line: CTLine
      if fontSize == 25 {
        line = baseLine
      } else {
        let attributes: [NSAttributedString.Key: Any] = [
          NSAttributedString.Key(kCTFontAttributeName as String): font,
          NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ]
        line = CTLineCreateWithAttributedString(NSAttributedString(string: key.value, attributes: attributes))
      }
      var ascent: CGFloat = 0
      var descent: CGFloat = 0
      let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
      context.scaleBy(x: scale, y: scale)
      context.setFillColor(CGColor(gray: key.lightText ? 1 : 0, alpha: 1))
      context.textPosition = CGPoint(
        x: (Self.pointSize - width) / 2, y: (Self.pointSize - ascent - descent) / 2 + descent
      )
      CTLineDraw(line, context)
      guard let image = context.makeImage() else { throw CocoaError(.fileReadUnknown) }
      return image
    }
    try Task.checkCancellation()
    images[key] = image
    touch(key)
    while order.count > Self.capacity { images.removeValue(forKey: order.removeFirst()) }
    return image
  }

  func removeAll() {
    images.removeAll()
    order.removeAll()
  }

  private func touch(_ key: Key) {
    order.removeAll { $0 == key }
    order.append(key)
  }
}
