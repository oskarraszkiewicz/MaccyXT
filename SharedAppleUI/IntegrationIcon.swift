import AppKit
import Darwin
import ImageIO
import UniformTypeIdentifiers

/// The same icon wire and asset rules apply in both menu consumers.
struct IntegrationIcon: Codable, Equatable, Hashable, Sendable {
  let symbol: String?
  let asset: String?
  let template: Bool?

  var isTemplate: Bool { template ?? (symbol != nil) }

  init(symbol: String? = nil, asset: String? = nil, template: Bool? = nil) throws {
    if let symbol, asset == nil, Self.isValidSymbol(symbol) {
      self.symbol = symbol
      self.asset = nil
    } else if let asset, symbol == nil, Self.isValidAssetID(asset) {
      self.symbol = nil
      self.asset = asset
    } else {
      throw Failure.invalidReference
    }
    self.template = template
  }

  enum Failure: Error { case invalidReference }
  private enum CodingKeys: String, CodingKey { case symbol, asset, template }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(symbol: values.decodeIfPresent(String.self, forKey: .symbol),
                  asset: values.decodeIfPresent(String.self, forKey: .asset),
                  template: values.decodeIfPresent(Bool.self, forKey: .template))
  }

  static func isValidAssetID(_ id: String) -> Bool {
    let bytes = id.utf8
    return (1...64).contains(bytes.count) && bytes.first.map(alphanumeric) == true
      && bytes.allSatisfy { alphanumeric($0) || $0 == 45 }
  }

  static func isValidSymbol(_ name: String) -> Bool {
    let bytes = name.utf8
    return (1...96).contains(bytes.count) && bytes.first.map(alphanumeric) == true
      && bytes.allSatisfy { alphanumeric($0) || $0 == 46 || $0 == 45 }
  }

  private static func alphanumeric(_ byte: UInt8) -> Bool {
    (48...57).contains(byte) || (97...122).contains(byte)
  }
}

enum IntegrationIconReader {
  static let maximumBytes = 256 * 1024
  static let maximumSide = 512
  private static let decodedSide = 128
  private static let cache = ImageCache()

  // The cache is thread-safe. A changed or removed file is never served under
  // its old key; the open descriptor supplies the identity and the bytes.
  private final class ImageCache: @unchecked Sendable {
    final class Entry {
      let pixels: CGImage?
      init(_ pixels: CGImage?) { self.pixels = pixels }
    }

    let entries = NSCache<NSString, Entry>()
    init() {
      entries.countLimit = 128
      entries.totalCostLimit = 8 * 1024 * 1024
    }
  }

  @MainActor
  static func image(for icon: IntegrationIcon, applicationDirectoryName: String, size: CGFloat) -> NSImage? {
    guard size.isFinite, size > 0, size <= 64 else { return nil }
    if let name = icon.symbol {
      guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: size, weight: .regular)) else { return nil }
      image.isTemplate = icon.isTemplate
      return image
    }
    guard let id = icon.asset, let bitmap = pixels(for: id, applicationDirectoryName: applicationDirectoryName)
    else { return nil }
    let factor = size / CGFloat(max(bitmap.width, bitmap.height))
    let image = NSImage(cgImage: bitmap, size: NSSize(width: CGFloat(bitmap.width) * factor,
                                                     height: CGFloat(bitmap.height) * factor))
    image.isTemplate = icon.isTemplate
    return image
  }

  static func pixels(for id: String, applicationDirectoryName: String,
                     applicationSupport: URL? = FileManager.default.urls(for: .applicationSupportDirectory,
                                                                          in: .userDomainMask).first) -> CGImage? {
    guard IntegrationIcon.isValidAssetID(id), ["MaccyXT", "MenuBar Studio"].contains(applicationDirectoryName),
          let applicationSupport, applicationSupport.isFileURL else { return nil }
    let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC
    let root = applicationSupport.withUnsafeFileSystemRepresentation {
      $0.map { open($0, flags | O_NOFOLLOW_ANY) } ?? -1
    }
    guard root >= 0 else { return nil }
    defer { close(root) }
    let app = openat(root, applicationDirectoryName, flags | O_NOFOLLOW)
    guard app >= 0 else { return nil }
    defer { close(app) }
    let integration = openat(app, "Integrations", flags | O_NOFOLLOW)
    guard integration >= 0 else { return nil }
    defer { close(integration) }
    let assets = openat(integration, "icons", flags | O_NOFOLLOW)
    guard assets >= 0 else { return nil }
    defer { close(assets) }
    let file = openat(assets, id + ".png", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard file >= 0 else { return nil }
    defer { close(file) }
    var info = stat()
    guard fstat(file, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
          (1...off_t(maximumBytes)).contains(info.st_size) else { return nil }
    let key = "\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)"
      + ":\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec)"
    if let hit = cache.entries.object(forKey: key as NSString) { return hit.pixels }
    var bytes = [UInt8](repeating: 0, count: maximumBytes + 1)
    var offset = 0
    while offset < bytes.count {
      let count = bytes.withUnsafeMutableBytes {
        read(file, $0.baseAddress?.advanced(by: offset), $0.count - offset)
      }
      if count < 0, errno == EINTR { continue }
      guard count >= 0 else { return nil }
      if count == 0 { break }
      offset += count
    }
    guard offset <= maximumBytes else { return nil }
    let pixels = decodePNG(Data(bytes.prefix(offset)))
    cache.entries.setObject(ImageCache.Entry(pixels), forKey: key as NSString,
                            cost: pixels.map { $0.bytesPerRow * $0.height } ?? 0)
    return pixels
  }

  private static func decodePNG(_ data: Data) -> CGImage? {
    guard data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
          let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
          CGImageSourceGetType(source) as String? == UTType.png.identifier,
          CGImageSourceGetCount(source) == 1,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...maximumSide).contains(width),
          let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...maximumSide).contains(height)
    else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(source, 0, [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: decodedSide,
      kCGImageSourceShouldCacheImmediately: true
    ] as CFDictionary)
  }
}
