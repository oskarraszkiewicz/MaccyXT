import AppKit.NSImage
import Foundation
import ImageIO

extension NSImage {
  // A preview is not an export. Bound decoded memory even when the popup is
  // on a very large Retina display (2048² RGBA pixels are at most 16 MiB).
  static let maximumThumbnailPixelSize = 2_048

  static func thumbnail(from data: Data, fitting targetSize: NSSize) -> NSImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, [
      kCGImageSourceShouldCache: false
    ] as CFDictionary) else { return nil }
    return thumbnail(from: source, fitting: targetSize)
  }

  static func thumbnail(from url: URL, fitting targetSize: NSSize) -> NSImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, [
      kCGImageSourceShouldCache: false
    ] as CFDictionary) else { return nil }
    return thumbnail(from: source, fitting: targetSize)
  }

  private static func thumbnail(from source: CGImageSource, fitting targetSize: NSSize) -> NSImage? {
    guard targetSize.width.isFinite, targetSize.height.isFinite,
          targetSize.width > 0, targetSize.height > 0,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let dimensions = ImagePreviewDimensions(properties: properties) else {
      return nil
    }
    let displaySize = ImagePreviewDimensions.fitting(dimensions.displaySize, into: targetSize)

    // Keep only the downsampled bitmap, not a drawing closure retaining the
    // full source. Two pixels per point preserve sharpness on Retina displays.
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: min(CGFloat(maximumThumbnailPixelSize),
                                             ceil(max(displaySize.width, displaySize.height) * 2)),
      kCGImageSourceShouldCacheImmediately: true
    ]
    guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
      return nil
    }

    return NSImage(cgImage: thumbnail, size: displaySize)
  }
}
