import AppKit
import ImageIO
import XCTest
@testable import Maccy

@MainActor
final class Base64ImageConversionTests: XCTestCase {
  func testDefaultPNGPreservesFullResolutionAndTransparency() async throws {
    let input = try imageData(width: 257, height: 131)
    let result = await Base64ImageConversion().convert(.data(input.base64EncodedData()))
    let (type, data) = try output(result)
    XCTAssertEqual(type, .png)
    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    XCTAssertEqual(image.width, 257)
    XCTAssertEqual(image.height, 131)
    XCTAssertTrue([CGImageAlphaInfo.first, .last, .premultipliedFirst, .premultipliedLast].contains(image.alphaInfo))
    let pixel = try XCTUnwrap(pixelBytes(image))
    XCTAssertEqual(pixel[3], 128, accuracy: 1)
  }

  func testJPEGAndCanonicalDataURIHaveCorrectRepresentations() async throws {
    let input = try imageData()
    let service = Base64ImageConversion()
    let jpeg = await service.convert(.data(input.base64EncodedData()), format: .jpeg)
    let (type, data) = try output(jpeg)
    XCTAssertEqual(type, .jpeg)
    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.jpeg")
    let uri = await service.convert(.data(input.base64EncodedData()), format: .base64URI)
    let (uriType, uriData) = try output(uri)
    XCTAssertEqual(uriType, .string)
    XCTAssertEqual(String(data: uriData, encoding: .utf8), "data:image/png;base64," + input.base64EncodedString())
  }

  func testOrientationIsAppliedWithoutDownsamplingAndMetadataIsRemoved() async throws {
    let input = try imageData(width: 7, height: 3, orientation: 6)
    let result = await Base64ImageConversion().convert(.data(input.base64EncodedData()), format: .withoutMetadata)
    let (_, data) = try output(result)
    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    XCTAssertEqual(image.width, 3)
    XCTAssertEqual(image.height, 7)
    let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    XCTAssertNotEqual((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue, 6)
    XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
  }

  func testInvalidOversizedAndMissingSourcesAreNotImages() async {
    let service = Base64ImageConversion()
    for source in [ImageThumbnailSource.data(Data("not base64".utf8)),
                   .data(Data(repeating: 32, count: Base64ImageDecoder.maximumTextBytes + 1)),
                   .file(FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))] {
      let result = await service.convert(source)
      guard case .notImage? = result else { XCTFail("Expected rejected image source"); continue }
    }
  }

  func testUnsupportedFormatFailsRatherThanReturningTextOrMislabeledImage() async throws {
    let source = ImageThumbnailSource.data(try imageData().base64EncodedData())
    let result = await Base64ImageConversion().convert(source, format: .html)
    guard case .failed? = result else { return XCTFail("Valid image with unsupported output must fail") }
    let webp = await Base64ImageConversion().convert(source, format: .webp)
    if (CGImageDestinationCopyTypeIdentifiers() as! [String]).contains("org.webmproject.webp") {
      let (type, data) = try output(webp)
      XCTAssertEqual(type.rawValue, "org.webmproject.webp")
      let imageSource = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
      XCTAssertEqual(CGImageSourceGetType(imageSource) as String?, "org.webmproject.webp")
    } else {
      guard case .failed? = webp else { return XCTFail("Unavailable WebP encoder must fail") }
    }
  }

  func testFileReadAndConversionRunOffMain() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let bytes = try imageData().base64EncodedData()
    try bytes.write(to: url)
    let worker = Base64ImageConversion { source, _ in
      XCTAssertFalse(Thread.isMainThread)
      XCTAssertEqual(source.read(upTo: Base64ImageDecoder.maximumTextBytes), bytes)
      return .value(.string, Data("worker".utf8))
    }
    let result = await worker.convert(.file(url))
    XCTAssertEqual(try output(result).1, Data("worker".utf8))
    let actual = await Base64ImageConversion().convert(.file(url))
    XCTAssertEqual(try output(actual).0, .png)
  }

  func testQueuedCancellationResumesBeforeQueueRunsAndSkipsConversion() async {
    let queue = OperationQueue()
    queue.isSuspended = true
    let rendered = expectation(description: "Cancelled conversion must not run")
    rendered.isInverted = true
    let service = Base64ImageConversion(queue: queue) { _, _ in
      rendered.fulfill()
      return .failed
    }
    let task = Task { await service.convert(.data(Data())) }
    for _ in 0..<100 where queue.operationCount == 0 { await Task.yield() }
    XCTAssertEqual(queue.operationCount, 1)
    task.cancel()
    let result = await task.value
    XCTAssertNil(result)
    queue.isSuspended = false
    await fulfillment(of: [rendered], timeout: 0.1)
  }

  func testActiveCancellationDropsLateOutputAndResumesImmediately() async {
    let started = expectation(description: "Conversion started")
    let finished = expectation(description: "Conversion finished")
    let release = DispatchSemaphore(value: 0)
    let service = Base64ImageConversion { _, _ in
      XCTAssertFalse(Thread.isMainThread)
      started.fulfill()
      release.wait()
      finished.fulfill()
      return .value(.png, Data([1]))
    }
    let task = Task { await service.convert(.data(Data())) }
    await fulfillment(of: [started], timeout: 2)
    task.cancel()
    let result = await task.value
    XCTAssertNil(result)
    release.signal()
    await fulfillment(of: [finished], timeout: 2)
  }

  private func output(_ result: Base64ImageConversion.Result?) throws -> (NSPasteboard.PasteboardType, Data) {
    guard case .value(let type, let data)? = result else {
      XCTFail("Expected converted image")
      throw NSError(domain: "Base64ImageConversionTests", code: 1)
    }
    return (type, data)
  }

  private func imageData(width: Int = 2, height: Int = 2, orientation: Int = 1) throws -> Data {
    let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                        bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.7, alpha: 0.5))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try XCTUnwrap(context.makeImage())
    let data = NSMutableData()
    let type = orientation == 1 ? "public.png" : "public.tiff"
    let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return data as Data
  }

  private func pixelBytes(_ image: CGImage) -> [UInt8]? {
    guard let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                  bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
    return Array(UnsafeBufferPointer(start: bytes, count: 4))
  }
}
