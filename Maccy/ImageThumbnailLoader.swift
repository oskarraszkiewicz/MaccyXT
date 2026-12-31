import AppKit
import Foundation
import ImageIO
import QuickLookThumbnailing

// Snapshot only values, never pass a SwiftData model to the worker queue.
enum ImageThumbnailSource: Sendable {
  case data(Data)
  case file(URL)

  func read() -> Data? {
    switch self {
    case .data(let data): return data
    case .file(let url): return try? Data(contentsOf: url, options: .mappedIfSafe)
    }
  }

  // Base64 is untrusted text. Bound the read itself, not only the later decode.
  func read(upTo limit: Int) -> Data? {
    switch self {
    case .data(let data): return data.count <= limit ? data : nil
    case .file(let url):
      guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
      defer { try? handle.close() }
      guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
      return data
    }
  }

  // Called only by the worker, never while SwiftUI constructs a history row.
  func dimensions() -> ImagePreviewDimensions? {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    let source: CGImageSource?
    switch self {
    case .data(let data): source = CGImageSourceCreateWithData(data as CFData, options)
    case .file(let url): source = CGImageSourceCreateWithURL(url as CFURL, options)
    }
    guard let source,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
    return ImagePreviewDimensions(properties: properties)
  }
}

// Keep layout metadata independently of decoded bitmaps. It includes DPI and
// orientation, so a placeholder has the same logical size as the eventual image.
struct ImagePreviewDimensions: Sendable {
  let pixelSize: NSSize
  let displaySize: NSSize

  init?(properties: [CFString: Any]) {
    guard let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
          let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else { return nil }
    pixelSize = NSSize(width: CGFloat(truncating: width), height: CGFloat(truncating: height))
    let dpiWidth = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
    let dpiHeight = (properties[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue ?? 72
    var size = NSSize(width: pixelSize.width * 72 / (dpiWidth > 0 ? dpiWidth : 72),
                      height: pixelSize.height * 72 / (dpiHeight > 0 ? dpiHeight : 72))
    if let orientation = properties[kCGImagePropertyOrientation] as? NSNumber,
       (5...8).contains(orientation.intValue) {
      size = NSSize(width: size.height, height: size.width)
    }
    guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
    displaySize = size
  }

  static func fitting(_ source: NSSize, into bounds: NSSize) -> NSSize {
    let ratio = min(1, min(bounds.width / source.width, bounds.height / source.height))
    return NSSize(width: max(1, source.width * ratio), height: max(1, source.height * ratio))
  }
}

struct LoadedThumbnail: Sendable {
  let image: NSImage?
  let pixelSize: NSSize?
  var displaySize: NSSize? = nil
}

// NSCache cost limits are advisory. Enforce a deterministic LRU budget instead,
// independent of memory-pressure notifications or autorelease pool timing.
final class ThumbnailCache: @unchecked Sendable {
  private struct Entry {
    let value: LoadedThumbnail
    let cost: Int
    var access: UInt64
  }
  private let lock = NSLock()
  private let byteLimit: Int
  private let countLimit: Int
  private var entries: [String: Entry] = [:]
  private var bytes = 0
  private var clock: UInt64 = 0
  private var epoch: UInt64 = 0
  private var activeByteLimit: Int

  init(byteLimit: Int = 12 * 1_024 * 1_024, countLimit: Int = 128) {
    self.byteLimit = max(0, byteLimit)
    activeByteLimit = max(0, byteLimit)
    self.countLimit = max(0, countLimit)
  }

  var generation: UInt64 { lock.withLock { epoch } }
  var totalCost: Int { lock.withLock { bytes } }
  var count: Int { lock.withLock { entries.count } }

  func get(_ key: NSString) -> LoadedThumbnail? {
    lock.withLock {
      guard var entry = entries[key as String] else { return nil }
      clock &+= 1
      entry.access = clock
      entries[key as String] = entry
      return entry.value
    }
  }

  func removeAll() {
    lock.withLock { clearLocked() }
  }

  func handleMemoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
    lock.withLock {
      let limit = event.contains(.critical) ? 0 : event.contains(.warning) ? byteLimit / 4 : byteLimit
      if limit < activeByteLimit { clearLocked() }
      activeByteLimit = limit
    }
  }

  private func clearLocked() {
    entries.removeAll()
    bytes = 0
    epoch &+= 1
  }

  func insert(_ value: LoadedThumbnail, key: NSString, generation: UInt64? = nil) {
    guard let image = value.image else { return }
    var cost = 0
    for representation in image.representations {
      let width = max(0, representation.pixelsWide)
      let height = max(0, representation.pixelsHigh)
      guard width <= byteLimit / 4 else { return }
      let rowBytes = max(width * 4, (representation as? NSBitmapImageRep)?.bytesPerRow ?? 0)
      guard height <= byteLimit / max(1, rowBytes) else { return }
      let allocation = rowBytes * height
      guard allocation <= byteLimit - cost else { return }
      cost += allocation
    }
    cost = max(cost, 1)
    lock.withLock {
      guard generation == nil || generation == epoch,
            cost <= activeByteLimit, countLimit > 0 else { return }
      if let old = entries.removeValue(forKey: key as String) { bytes -= old.cost }
      while bytes > activeByteLimit - cost || entries.count >= countLimit {
        guard let oldest = entries.min(by: { $0.value.access < $1.value.access }),
              let removed = entries.removeValue(forKey: oldest.key) else { break }
        bytes -= removed.cost
      }
      clock &+= 1
      entries[key as String] = Entry(value: value, cost: cost, access: clock)
      bytes += cost
    }
  }
}

final class ImageThumbnailLoader: Sendable {
  static let shared = ImageThumbnailLoader()

  typealias Renderer = @Sendable (ImageThumbnailSource, NSSize) -> NSImage?

  private let queue: OperationQueue
  private let render: Renderer
  private let cache = ThumbnailCache()

  init(queue: OperationQueue = OperationQueue(), render: @escaping Renderer = { source, size in
    switch source {
    case .data(let data): return NSImage.thumbnail(from: data, fitting: size)
    case .file(let url): return NSImage.thumbnail(from: url, fitting: size)
    }
  }) {
    self.queue = queue
    self.render = render
    queue.name = "xyz.raszkiewicz.MaccyExtended.ImageThumbnails"
    queue.qualityOfService = .userInitiated
    // Bound decoding memory independently of the number of queued rows.
    queue.maxConcurrentOperationCount = 1
  }

  func image(from source: ImageThumbnailSource, fitting size: NSSize) async -> NSImage? {
    await thumbnail(from: source, fitting: size)?.image
  }

  func removeAllCachedImages() { cache.removeAll() }

  func handleMemoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
    cache.handleMemoryPressure(event)
  }

  func thumbnail(from source: ImageThumbnailSource, fitting size: NSSize,
                 base64Encoded: Bool = false) async -> LoadedThumbnail? {
    let cache = cache
    let render = render
    let operation = ThumbnailOperation(source: source, size: size, render: render, cache: cache,
                                       base64Encoded: base64Encoded)
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        operation.setContinuation(continuation)
        queue.addOperation(operation)
      }
    } onCancel: {
      operation.cancel()
    }
  }
}

// Cancellation completes the caller independently of OperationQueue, which may
// still be busy decoding another image. The lock protects queued source ownership
// and exactly-once continuation delivery, including cancellation before enqueue.
private final class ThumbnailOperation: Operation, @unchecked Sendable {
  private let lock = NSLock()
  private var source: ImageThumbnailSource?
  private var continuation: CheckedContinuation<LoadedThumbnail?, Never>?
  private var completed = false
  private let size: NSSize
  private let render: ImageThumbnailLoader.Renderer
  private let cache: ThumbnailCache
  private let cacheGeneration: UInt64
  private let base64Encoded: Bool

  init(source: ImageThumbnailSource, size: NSSize, render: @escaping ImageThumbnailLoader.Renderer,
       cache: ThumbnailCache, base64Encoded: Bool) {
    self.source = source
    self.size = size
    self.render = render
    self.cache = cache
    self.cacheGeneration = cache.generation
    self.base64Encoded = base64Encoded
    super.init()
  }

  override func main() {
    let source = lock.withLock {
      let source = self.source
      self.source = nil
      return source
    }
    guard let source, !isCancelled else { finish(nil); return }
    let result: LoadedThumbnail? = autoreleasepool {
      // File metadata and cache lookup stay on the serial worker. Include the
      // file version so restored/replaced payloads cannot reuse stale bitmaps.
      let key: NSString?
      if case .file(let url) = source,
         let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
         let modified = attributes[.modificationDate] as? Date,
         let bytes = attributes[.size] as? NSNumber {
        let inode = attributes[.systemFileNumber] as? NSNumber
        key = "\(url.path):\(modified.timeIntervalSince1970):\(bytes):\(inode?.stringValue ?? ""):\(size.width):\(size.height):\(base64Encoded)" as NSString
      } else {
        key = nil
      }
      if let key, let cached = cache.get(key), !isCancelled {
        return cached
      }
      let imageSource: ImageThumbnailSource
      if base64Encoded {
        guard let text = source.read(upTo: Base64ImageDecoder.maximumTextBytes), !isCancelled,
              let data = Base64ImageDecoder.decode(text), !isCancelled else { return nil }
        imageSource = .data(data)
      } else {
        imageSource = source
      }
      // Even on very large displays, a base64 preview retains at most a
      // 2048-pixel-long thumbnail (the renderer uses two pixels per point).
      let renderSize = base64Encoded ? NSSize(width: min(size.width, 1_024), height: min(size.height, 1_024)) : size
      let result = render(imageSource, renderSize)
      // ImageIO cannot interrupt an active decode. Discard its result if the
      // view disappeared, and skip cancelled work that has not started yet.
      guard !isCancelled else { return nil }
      let dimensions = imageSource.dimensions()
      guard !isCancelled else { return nil }
      let loaded = LoadedThumbnail(image: result, pixelSize: dimensions?.pixelSize,
                                   displaySize: dimensions?.displaySize)
      if let key {
        cache.insert(loaded, key: key, generation: cacheGeneration)
      }
      return loaded
    }
    finish(result)
  }

  func setContinuation(_ continuation: CheckedContinuation<LoadedThumbnail?, Never>) {
    let wasCompleted = lock.withLock {
      if completed { return true }
      self.continuation = continuation
      return false
    }
    if wasCompleted { continuation.resume(returning: nil) }
  }

  override func cancel() {
    super.cancel()
    finish(nil)
  }

  private func finish(_ result: LoadedThumbnail?) {
    let continuation = lock.withLock {
      guard !completed else { return nil as CheckedContinuation<LoadedThumbnail?, Never>? }
      completed = true
      source = nil
      let continuation = self.continuation
      self.continuation = nil
      return continuation
    }
    continuation?.resume(returning: isCancelled ? nil : result)
  }
}

@MainActor
protocol FileThumbnailGenerating {
  func generate(id: UUID, url: URL, size: NSSize, scale: CGFloat,
                completion: @escaping @MainActor @Sendable (NSImage?) -> Void)
  func cancel(id: UUID)
}

@MainActor
private final class QuickLookFileThumbnailGenerator: FileThumbnailGenerating {
  private var requests: [UUID: QLThumbnailGenerator.Request] = [:]

  func generate(id: UUID, url: URL, size: NSSize, scale: CGFloat,
                completion: @escaping @MainActor @Sendable (NSImage?) -> Void) {
    let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: scale,
                                               representationTypes: .thumbnail)
    request.iconMode = false
    requests[id] = request
    QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
      let image = representation?.nsImage
      Task { @MainActor in
        guard self?.requests.removeValue(forKey: id) != nil else { return }
        completion(image)
      }
    }
  }

  func cancel(id: UUID) {
    if let request = requests.removeValue(forKey: id) {
      QLThumbnailGenerator.shared.cancel(request)
    }
  }
}

/// Native file previews, shared by history and search. Metadata never reads on
/// the main actor, and Quick Look has at most two outstanding requests.
@MainActor
final class FileThumbnailLoader {
  static let shared = FileThumbnailLoader()

  private struct Pending {
    let id: UUID
    let url: URL
    let size: NSSize
    let scale: CGFloat
    let key: NSString
    let cacheGeneration: UInt64
    let continuation: CheckedContinuation<NSImage?, Never>
  }

  private let generator: any FileThumbnailGenerating
  private let cache = ThumbnailCache()
  private var waiting: [Pending] = []
  private var active: [UUID: Pending] = [:]

  init(generator: (any FileThumbnailGenerating)? = nil) {
    self.generator = generator ?? QuickLookFileThumbnailGenerator()
  }

  func removeAllCachedImages() {
    cache.removeAll()
  }

  func handleMemoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
    cache.handleMemoryPressure(event)
  }

  func image(for url: URL, size: NSSize, scale: CGFloat = 2) async -> NSImage? {
    guard url.isFileURL, size.width.isFinite, size.height.isFinite,
          size.width > 0, size.height > 0, scale.isFinite, scale > 0,
          !Task.isCancelled else { return nil }
    let version = await Task.detached(priority: .userInitiated) {
      Self.fileVersion(url)
    }.value
    guard let version, !Task.isCancelled else { return nil }
    let key = "\(url.standardizedFileURL.path):\(version):\(size.width):\(size.height):\(scale)" as NSString
    if let cached = cache.get(key) { return cached.image }
    let id = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        guard !Task.isCancelled else { continuation.resume(returning: nil); return }
        waiting.append(Pending(id: id, url: url, size: size, scale: scale,
                               key: key, cacheGeneration: cache.generation, continuation: continuation))
        drain()
      }
    } onCancel: {
      Task { @MainActor in self.cancel(id: id) }
    }
  }

  private nonisolated static func fileVersion(_ url: URL) -> String? {
    guard let resources = try? url.resourceValues(forKeys: [
      .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey
    ]) else { return nil }
    // Asking Quick Look for an evicted iCloud file could start a download.
    if resources.isUbiquitousItem == true,
       resources.ubiquitousItemDownloadingStatus != .current,
       resources.ubiquitousItemDownloadingStatus != .downloaded { return nil }
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
          let modified = attributes[.modificationDate] as? Date,
          let bytes = attributes[.size] as? NSNumber,
          let inode = attributes[.systemFileNumber] as? NSNumber else { return nil }
    return "\(modified.timeIntervalSince1970):\(bytes):\(inode)"
  }

  private func drain() {
    while active.count < 2, !waiting.isEmpty {
      let pending = waiting.removeFirst()
      if let cached = cache.get(pending.key) {
        pending.continuation.resume(returning: cached.image)
        continue
      }
      active[pending.id] = pending
      generator.generate(id: pending.id, url: pending.url, size: pending.size, scale: pending.scale) {
        [weak self] image in
        guard let self, let finished = self.active.removeValue(forKey: pending.id) else { return }
        let fittedImage: NSImage?
        if let image, image.size.width > 0, image.size.height > 0,
           let copy = image.copy() as? NSImage {
          let ratio = min(finished.size.width / image.size.width, finished.size.height / image.size.height)
          copy.size = NSSize(width: image.size.width * ratio, height: image.size.height * ratio)
          fittedImage = copy
          self.cache.insert(LoadedThumbnail(image: copy, pixelSize: nil), key: finished.key,
                            generation: finished.cacheGeneration)
        } else {
          fittedImage = nil
        }
        finished.continuation.resume(returning: fittedImage)
        self.drain()
      }
    }
  }

  private func cancel(id: UUID) {
    if let index = waiting.firstIndex(where: { $0.id == id }) {
      waiting.remove(at: index).continuation.resume(returning: nil)
    } else if let pending = active.removeValue(forKey: id) {
      generator.cancel(id: id)
      pending.continuation.resume(returning: nil)
      drain()
    }
  }
}
