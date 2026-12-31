import SwiftUI

class ApplicationImage: NSObject {
  fileprivate static let fallbackImage = NSImage(
    systemSymbolName: "questionmark.app.dashed",
    accessibilityDescription: nil
  )!
  private static let retryInterval: TimeInterval = 60 * 60
  private static let imageCache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 64
    return cache
  }()

  static func clearCache() {
    imageCache.removeAllObjects()
  }

  let bundleIdentifier: String?
  private var lastChecked: Date?

  init(bundleIdentifier: String?) {
    self.bundleIdentifier = bundleIdentifier
    super.init()
  }

  var nsImage: NSImage {
    guard let bundleIdentifier else {
      return Self.fallbackImage
    }

    if let image = Self.imageCache.object(forKey: bundleIdentifier as NSString) {
      return image
    }

    // The image has been queried before but since the application has been deleted.
    // Check from time to time if the application has returned.
    if let lastChecked,
      Date().timeIntervalSince(lastChecked) < Self.retryInterval {
      return Self.fallbackImage
    }
    if let appURL = NSWorkspace.shared.urlForApplication(
      withBundleIdentifier: bundleIdentifier
    ) {
      lastChecked = nil
      let img = NSWorkspace.shared.icon(forFile: appURL.path)
      Self.imageCache.setObject(img, forKey: bundleIdentifier as NSString)

      return img
    }

    // Only failed lookups should delay a retry, not cache eviction.
    lastChecked = .now
    return Self.fallbackImage
  }
}
