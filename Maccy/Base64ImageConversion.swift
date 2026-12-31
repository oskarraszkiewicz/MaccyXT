import AppKit
import ImageIO
import UniformTypeIdentifiers

// Separate from thumbnail rendering: clipboard images retain their original
// pixel resolution. Only immutable snapshots cross to this serial worker.
final class Base64ImageConversion: Sendable {
  enum Result: Sendable {
    case notImage
    case failed
    case value(NSPasteboard.PasteboardType, Data)
  }

  static let shared = Base64ImageConversion()
  static let maximumOutputBytes = 32 * 1_024 * 1_024
  static let supportsWebP = (CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []).contains("org.webmproject.webp")
  typealias Converter = @Sendable (ImageThumbnailSource, PasteAsFormat) -> Result

  private let queue: OperationQueue
  private let converter: Converter

  init(queue: OperationQueue = OperationQueue(),
       converter: @escaping Converter = { source, format in Base64ImageConversion.render(source, format: format) }) {
    self.queue = queue
    self.converter = converter
    queue.name = "xyz.raszkiewicz.MaccyExtended.Base64ImageConversion"
    queue.qualityOfService = .userInitiated
    queue.maxConcurrentOperationCount = 1
  }

  func convert(_ source: ImageThumbnailSource, format: PasteAsFormat = .png) async -> Result? {
    let operation = Base64ConversionOperation(source: source, format: format, converter: converter)
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        operation.setContinuation(continuation)
        if Task.isCancelled { operation.cancel() }
        queue.addOperation(operation)
      }
    } onCancel: {
      operation.cancel()
    }
  }

  private static func render(_ source: ImageThumbnailSource, format: PasteAsFormat) -> Result {
    guard let text = source.read(upTo: Base64ImageDecoder.maximumTextBytes),
          let data = Base64ImageDecoder.decode(text) else { return .notImage }
    guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
          let sourceType = CGImageSourceGetType(imageSource) else { return .failed }

    if format == .base64URI {
      guard let mime = UTType(sourceType as String)?.preferredMIMEType else { return .failed }
      let uri = Data(("data:\(mime);base64," + data.base64EncodedString()).utf8)
      return uri.count <= maximumOutputBytes ? .value(.string, uri) : .failed
    }

    let outputType: String
    let pasteboardType: NSPasteboard.PasteboardType
    switch format {
    case .png, .withoutMetadata: outputType = "public.png"; pasteboardType = .png
    case .jpeg: outputType = "public.jpeg"; pasteboardType = .jpeg
    case .webp: outputType = "org.webmproject.webp"; pasteboardType = .init(outputType)
    default: return .failed
    }
    guard (CGImageDestinationCopyTypeIdentifiers() as! [String]).contains(outputType),
          let image = CGImageSourceCreateImageAtIndex(imageSource, 0, [
            kCGImageSourceShouldCacheImmediately: true
          ] as CFDictionary) else { return .failed }
    let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any]
    let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
    guard let uprightImage = upright(image, orientation: orientation) else { return .failed }
    let output = BoundedImageOutput()
    guard let consumer = output.makeConsumer(),
          let destination = CGImageDestinationCreateWithDataConsumer(consumer, outputType as CFString, 1, nil) else {
      return .failed
    }
    // Do not copy source properties: EXIF, GPS and text metadata stay behind.
    CGImageDestinationAddImage(destination, uprightImage, nil)
    guard CGImageDestinationFinalize(destination), !output.exceededLimit else { return .failed }
    return .value(pasteboardType, output.data)
  }

  private static func upright(_ image: CGImage, orientation: Int) -> CGImage? {
    guard (2...8).contains(orientation) else { return image }
    let width = CGFloat(image.width)
    let height = CGFloat(image.height)
    let swapsAxes = (5...8).contains(orientation)
    guard let context = CGContext(
      data: nil, width: swapsAxes ? image.height : image.width,
      height: swapsAxes ? image.width : image.height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    let transform: CGAffineTransform
    switch orientation {
    case 2: transform = .init(a: -1, b: 0, c: 0, d: 1, tx: width, ty: 0)
    case 3: transform = .init(a: -1, b: 0, c: 0, d: -1, tx: width, ty: height)
    case 4: transform = .init(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height)
    case 5: transform = .init(a: 0, b: -1, c: -1, d: 0, tx: height, ty: width)
    case 6: transform = .init(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: width)
    case 7: transform = .init(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
    default: transform = .init(a: 0, b: 1, c: -1, d: 0, tx: height, ty: 0)
    }
    context.concatenate(transform)
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
  }
}

// The encoder cannot grow its output buffer past the clipboard budget, even
// when a highly compressed input expands into a much larger PNG.
private final class BoundedImageOutput {
  var data = Data()
  var exceededLimit = false

  func makeConsumer() -> CGDataConsumer? {
    let info = Unmanaged.passRetained(self).toOpaque()
    var callbacks = CGDataConsumerCallbacks(putBytes: { info, bytes, count in
      guard let info else { return 0 }
      let output = Unmanaged<BoundedImageOutput>.fromOpaque(info).takeUnretainedValue()
      guard !output.exceededLimit, count <= Base64ImageConversion.maximumOutputBytes - output.data.count else {
        output.exceededLimit = true
        return 0
      }
      output.data.append(bytes.assumingMemoryBound(to: UInt8.self), count: count)
      return count
    }, releaseConsumer: { info in
      if let info { Unmanaged<BoundedImageOutput>.fromOpaque(info).release() }
    })
    guard let consumer = CGDataConsumer(info: info, cbks: &callbacks) else {
      Unmanaged<BoundedImageOutput>.fromOpaque(info).release()
      return nil
    }
    return consumer
  }
}

private final class Base64ConversionOperation: Operation, @unchecked Sendable {
  private let lock = NSLock()
  private var source: ImageThumbnailSource?
  private let format: PasteAsFormat
  private let converter: Base64ImageConversion.Converter
  private var continuation: CheckedContinuation<Base64ImageConversion.Result?, Never>?
  private var completed = false

  init(source: ImageThumbnailSource, format: PasteAsFormat, converter: @escaping Base64ImageConversion.Converter) {
    self.source = source
    self.format = format
    self.converter = converter
    super.init()
  }

  override func main() {
    let source = lock.withLock {
      let value = self.source
      self.source = nil
      return value
    }
    guard let source, !isCancelled else { finish(nil); return }
    let result = autoreleasepool { converter(source, format) }
    finish(isCancelled ? nil : result)
  }

  func setContinuation(_ continuation: CheckedContinuation<Base64ImageConversion.Result?, Never>) {
    let completed = lock.withLock {
      if self.completed { return true }
      self.continuation = continuation
      return false
    }
    if completed { continuation.resume(returning: nil) }
  }

  override func cancel() {
    super.cancel()
    finish(nil)
  }

  private func finish(_ result: Base64ImageConversion.Result?) {
    let continuation = lock.withLock {
      guard !completed else { return nil as CheckedContinuation<Base64ImageConversion.Result?, Never>? }
      completed = true
      source = nil
      let value = self.continuation
      self.continuation = nil
      return value
    }
    continuation?.resume(returning: isCancelled ? nil : result)
  }
}
