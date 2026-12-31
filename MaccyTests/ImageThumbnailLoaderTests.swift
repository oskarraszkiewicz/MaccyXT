import AppKit
import ImageIO
import SwiftData
import XCTest
@testable import Maccy

@MainActor
final class ImageThumbnailLoaderTests: XCTestCase {
  func testNativePreviewBoundsDecodedPixelsOnLargeDisplaysWithoutChangingSource() async throws {
    let data = try autoreleasepool {
      let image = try makeBitmap(width: 4_096, height: 1_024)
      let bitmap = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
      return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }
    let loaded = await ImageThumbnailLoader().thumbnail(
      from: .data(data), fitting: NSSize(width: 8_192, height: 8_192)
    )
    let image = try XCTUnwrap(loaded?.image)
    let pixels = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    XCTAssertLessThanOrEqual(max(pixels.width, pixels.height), NSImage.maximumThumbnailPixelSize)
    XCTAssertEqual(pixels.width, 2_048)
    XCTAssertEqual(loaded?.pixelSize, NSSize(width: 4_096, height: 1_024))
    XCTAssertEqual(image.size, NSSize(width: 4_096, height: 1_024), "Logical layout is independent of decode budget")
    XCTAssertEqual(ImageThumbnailSource.data(data).dimensions()?.pixelSize,
                   NSSize(width: 4_096, height: 1_024), "The original remains full resolution")
  }

  func testFastScrollSkipsTransientRowsButLoadsSettledRow() async throws {
    let probe = RenderProbe()
    let loader = ImageThumbnailLoader { _, size in
      probe.start()
      defer { probe.finish() }
      return NSImage(size: size)
    }
    let rows = (0..<24).map { _ in makeDecorator(loader: loader) }
    let consumer = UUID()
    for row in rows {
      row.retainThumbnail(for: consumer)
      let pending = row.thumbnailImageGenerationTask
      // Yield so the task enters its settling period, as a rendered row would.
      await Task.yield()
      row.releaseThumbnail(for: consumer)
      _ = await pending?.result
    }
    XCTAssertEqual(probe.count, 0, "Rows passed during fast scrolling must not enter the decoder")
    XCTAssertTrue(rows.allSatisfy { $0.thumbnailImage == nil && $0.thumbnailImageGenerationTask == nil })
    let settled = try XCTUnwrap(rows.last)
    settled.retainThumbnail(for: consumer)
    _ = await settled.thumbnailImageGenerationTask?.result
    XCTAssertEqual(probe.count, 1)
    XCTAssertNotNil(settled.thumbnailImage, "A row that stays visible must eventually load")
    settled.releaseThumbnail(for: consumer)
    XCTAssertNil(settled.thumbnailImage)
  }

  func testBase64HistoryDisplaysImageWithoutChangingClipboardTextAndReleasesBitmap() async throws {
    let originalImage = try XCTUnwrap(NSImage(named: "StatusBarMenuImage")?.tiffRepresentation)
    let originalText = originalImage.base64EncodedString()
    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue,
                                     value: Data(originalText.utf8))
    let item = HistoryItem(contents: [content])
    let decorator = HistoryItemDecorator(item)
    XCTAssertFalse(decorator.hasImage, "Only validated payloads may be labelled as images")
    await decorator.sizeImages()
    XCTAssertTrue(decorator.hasImage)
    XCTAssertTrue(decorator.isBase64Image)
    XCTAssertTrue(decorator.accessibilityLabel.contains("Base64"))
    XCTAssertTrue(decorator.offersTextActions)
    XCTAssertNotNil(decorator.thumbnailImage)
    XCTAssertNotNil(decorator.previewImage)
    XCTAssertEqual(content.value, Data(originalText.utf8))
    XCTAssertFalse(item.hasImageRepresentation, "Preview detection must not mutate stored representations")
    weak let thumbnail = decorator.thumbnailImage
    weak let preview = decorator.previewImage
    decorator.cleanupImages()
    XCTAssertNil(thumbnail)
    XCTAssertNil(preview)
    XCTAssertTrue(decorator.isBase64Image, "Small classification metadata survives bitmap release")
    await decorator.sizeImages()
    XCTAssertNotNil(decorator.thumbnailImage)
  }

  func testFileBackedBase64ReadsOnWorkerAndBoundsThumbnail() async throws {
    let bytes = try XCTUnwrap(NSImage(named: "StatusBarMenuImage")?.tiffRepresentation)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue)
    content.storagePath = url.path
    let loader = ImageThumbnailLoader { source, size in
      XCTAssertFalse(Thread.isMainThread)
      XCTAssertLessThanOrEqual(size.width, 1_024)
      XCTAssertLessThanOrEqual(size.height, 1_024)
      return source.read().flatMap { NSImage.thumbnail(from: $0, fitting: size) }
    }
    let decorator = HistoryItemDecorator(HistoryItem(contents: [content]), imageLoader: loader)
    // Creating a decorator must not read a payload. It does not exist yet.
    try Data(bytes.base64EncodedString().utf8).write(to: url)
    await decorator.sizeImages()
    XCTAssertTrue(decorator.isBase64Image)
    XCTAssertNotNil(decorator.thumbnailImage)
    XCTAssertNil(content.value)
    decorator.cleanupImages()
  }

  func testRejectedBase64FallsBackToTextAndDoesNotReachImageRenderer() async {
    let loader = ImageThumbnailLoader { _, _ in
      XCTFail("Unvalidated text must never reach a raster renderer")
      return nil
    }
    let text = "data:image/svg+xml;base64," + Data("<svg/>".utf8).base64EncodedString()
    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data(text.utf8))
    let item = HistoryItem(contents: [content])
    let decorator = HistoryItemDecorator(item, imageLoader: loader)
    await decorator.sizeImages()
    XCTAssertFalse(decorator.hasImage)
    XCTAssertFalse(decorator.isBase64Image)
    let preview = await HistoryTextPreviewLoader.shared.text(from: item.textPreviewSnapshot)
    XCTAssertEqual(preview, text)
    decorator.ensureThumbnailImage()
    XCTAssertNil(decorator.thumbnailImageGenerationTask, "Do not repeatedly parse rejected text on scrolling")
  }

  func testBoundedPayloadReadRejectsLargeMemoryAndFileSources() throws {
    let data = Data(repeating: 65, count: 65)
    XCTAssertNil(ImageThumbnailSource.data(data).read(upTo: 64))
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try data.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    XCTAssertNil(ImageThumbnailSource.file(url).read(upTo: 64))
    XCTAssertEqual(ImageThumbnailSource.file(url).read(upTo: 65), data)
  }

  func testNativeImagesTakePrecedenceAndFileNamesAreNotDecoded() async throws {
    let bytes = try XCTUnwrap(NSImage(named: "StatusBarMenuImage")?.tiffRepresentation)
    let text = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue,
                                  value: Data(bytes.base64EncodedString().utf8))
    let native = HistoryItem(contents: [text, HistoryItemContent(
      type: NSPasteboard.PasteboardType.tiff.rawValue, value: bytes)])
    let decorator = HistoryItemDecorator(native)
    await decorator.sizeImages()
    XCTAssertNotNil(decorator.thumbnailImage)
    XCTAssertFalse(decorator.isBase64Image)
    decorator.cleanupImages()

    let file = HistoryItem(contents: [text, HistoryItemContent(
      type: NSPasteboard.PasteboardType.fileURL.rawValue, value: Data("file:///tmp/example".utf8))])
    let fileDecorator = HistoryItemDecorator(file)
    await fileDecorator.sizeImages()
    XCTAssertFalse(fileDecorator.hasImage)
    XCTAssertNil(fileDecorator.thumbnailImage)
  }

  func testCacheEnforcesByteBudgetAndEvictsLeastRecentlyUsedBitmap() throws {
    let cache = ThumbnailCache(byteLimit: 8_192, countLimit: 8)
    let image = try makeBitmap(width: 32, height: 32)
    let loaded = LoadedThumbnail(image: image, pixelSize: nil)
    cache.insert(loaded, key: "first")
    cache.insert(loaded, key: "second")
    XCTAssertEqual(cache.totalCost, 8_192)
    XCTAssertNotNil(cache.get("first"))
    cache.insert(loaded, key: "third")
    XCTAssertNil(cache.get("second"))
    XCTAssertNotNil(cache.get("first"))
    XCTAssertNotNil(cache.get("third"))
    XCTAssertEqual(cache.count, 2)
    XCTAssertEqual(cache.totalCost, 8_192)
    cache.insert(LoadedThumbnail(image: try makeBitmap(width: 128, height: 128), pixelSize: nil), key: "huge")
    XCTAssertNil(cache.get("huge"))
    XCTAssertEqual(cache.totalCost, 8_192)
  }

  func testMemoryPressureShrinksThenSuspendsThumbnailCacheUntilNormal() throws {
    let cache = ThumbnailCache(byteLimit: 16_384)
    let image = LoadedThumbnail(image: try makeBitmap(width: 32, height: 32), pixelSize: nil)
    cache.insert(image, key: "initial")
    let beforeWarning = cache.generation
    cache.handleMemoryPressure(.warning)
    cache.insert(image, key: "stale", generation: beforeWarning)
    XCTAssertEqual(cache.count, 0)
    cache.insert(image, key: "one")
    cache.insert(image, key: "two")
    XCTAssertEqual(cache.totalCost, 4_096)
    XCTAssertNil(cache.get("one"))
    let beforeCritical = cache.generation
    cache.handleMemoryPressure([.critical, .normal])
    cache.insert(image, key: "disabled")
    XCTAssertEqual(cache.totalCost, 0)
    cache.handleMemoryPressure(.normal)
    cache.insert(image, key: "late", generation: beforeCritical)
    XCTAssertEqual(cache.count, 0)
    cache.insert(image, key: "one")
    cache.insert(image, key: "two")
    XCTAssertEqual(cache.count, 2)
  }

  func testCacheEvictionAndCloseReleaseImagesAndRejectLateResults() throws {
    let cache = ThumbnailCache(byteLimit: 8_192, countLimit: 1)
    weak var previous: NSImage?
    try autoreleasepool {
      let image = try makeBitmap(width: 32, height: 32)
      previous = image
      cache.insert(LoadedThumbnail(image: image, pixelSize: nil), key: "previous")
    }
    XCTAssertNotNil(previous)
    let image = try makeBitmap(width: 32, height: 32)
    cache.insert(LoadedThumbnail(image: image, pixelSize: nil), key: "current")
    XCTAssertNil(previous, "Eviction must release the bitmap, not wait for memory pressure")
    let generation = cache.generation
    cache.removeAll()
    XCTAssertEqual(cache.count, 0)
    XCTAssertEqual(cache.totalCost, 0)
    cache.insert(LoadedThumbnail(image: image, pixelSize: nil), key: "late", generation: generation)
    XCTAssertNil(cache.get("late"), "A decode finishing after panel close must not refill its cache")
  }

  func testDimensionsMatchDPIAndOrientationWithoutKeepingBitmap() throws {
    let dimensions = try XCTUnwrap(ImagePreviewDimensions(properties: [
      kCGImagePropertyPixelWidth: 800, kCGImagePropertyPixelHeight: 400,
      kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 72,
      kCGImagePropertyOrientation: 6
    ]))
    XCTAssertEqual(dimensions.pixelSize, NSSize(width: 800, height: 400))
    XCTAssertEqual(dimensions.displaySize, NSSize(width: 400, height: 400))
    XCTAssertEqual(ImagePreviewDimensions.fitting(dimensions.displaySize,
                                                  into: NSSize(width: 340, height: 40)),
                   NSSize(width: 40, height: 40))
  }

  func testReturningToRowUsesSamePlaceholderSizeAfterBitmapRelease() async throws {
    let image = try makeBitmap(width: 128, height: 64)
    let data = try XCTUnwrap(image.tiffRepresentation)
    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.tiff.rawValue, value: data)
    let decorator = HistoryItemDecorator(HistoryItem(contents: [content]))
    let consumer = UUID()
    decorator.retainThumbnail(for: consumer)
    _ = await decorator.thumbnailImageGenerationTask?.result
    let displaySize = try XCTUnwrap(decorator.thumbnailImage?.size)
    XCTAssertEqual(decorator.thumbnailDisplaySize, displaySize)
    decorator.releaseThumbnail(for: consumer)
    XCTAssertNil(decorator.thumbnailImage)
    XCTAssertNil(decorator.thumbnailImageGenerationTask)
    XCTAssertEqual(decorator.thumbnailDisplaySize, displaySize)
    decorator.retainThumbnail(for: consumer)
    _ = await decorator.thumbnailImageGenerationTask?.result
    XCTAssertEqual(decorator.thumbnailImage?.size, displaySize)
    decorator.releaseThumbnail(for: consumer)
  }

  func testViewportIncludesPartialRowsButExcludesPrefetchedAndEmptyRows() {
    let viewport = CGRect(x: 0, y: 100, width: 400, height: 300)
    XCTAssertTrue(HistoryRowVisibility.isVisible(frame: CGRect(x: 0, y: 80, width: 400, height: 40),
                                                viewport: viewport))
    XCTAssertFalse(HistoryRowVisibility.isVisible(frame: CGRect(x: 0, y: 401, width: 400, height: 40),
                                                 viewport: viewport))
    XCTAssertFalse(HistoryRowVisibility.isVisible(frame: viewport, viewport: .zero))
    XCTAssertTrue(HistoryRowVisibility.isVisible(frame: viewport, viewport: nil), "Pins have no scroll viewport")
  }

  private func makeBitmap(width: Int, height: Int) throws -> NSImage {
    let bitmap = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32
    ))
    let image = NSImage(size: NSSize(width: width, height: height))
    image.addRepresentation(bitmap)
    return image
  }

  func testFileThumbnailCacheReusesDecodedBitmapAndInvalidatesReplacement() async throws {
    let data = try XCTUnwrap(NSImage(named: "StatusBarMenuImage")?.tiffRepresentation)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try data.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let probe = RenderProbe()
    let loader = ImageThumbnailLoader { _, size in
      probe.start()
      defer { probe.finish() }
      return NSImage(size: size)
    }
    let size = NSSize(width: 40, height: 40)
    let first = await loader.image(from: .file(url), fitting: size)
    let second = await loader.image(from: .file(url), fitting: size)
    XCTAssertTrue(first === second)
    XCTAssertEqual(probe.count, 1)
    _ = await loader.image(from: .file(url), fitting: NSSize(width: 80, height: 80))
    XCTAssertEqual(probe.count, 2)
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(10)], ofItemAtPath: url.path)
    _ = await loader.image(from: .file(url), fitting: size)
    XCTAssertEqual(probe.count, 3)
    try FileManager.default.removeItem(at: url)
    _ = await loader.image(from: .file(url), fitting: size)
    XCTAssertEqual(probe.count, 4, "A missing/restored file must not reuse stale pixels")
  }

  func testImageAccessibilityUsesBackgroundMetadata() async throws {
    let bitmap = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 480,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ))
    let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try data.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.png.rawValue)
    content.storagePath = url.path
    let decorator = HistoryItemDecorator(HistoryItem(contents: [content]))

    // Rendering the label must not open the source image on the main actor.
    let genericLabel = NSLocalizedString("history_item_image_accessibility_generic", comment: "")
    XCTAssertEqual(decorator.accessibilityLabel, genericLabel)
    XCTAssertNil(decorator.imagePixelSize)
    XCTAssertNil(decorator.thumbnailImageGenerationTask)

    decorator.ensureThumbnailImage()
    _ = await decorator.thumbnailImageGenerationTask?.result
    XCTAssertEqual(decorator.imagePixelSize, NSSize(width: 640, height: 480))
    let detailedLabel = String(format: NSLocalizedString(
      "history_item_image_accessibility_label_no_app", comment: ""
    ), 640, 480)
    XCTAssertEqual(decorator.accessibilityLabel, detailedLabel)

    // Reopening the panel can reuse these few bytes without another disk read.
    decorator.cleanupImages()
    try FileManager.default.removeItem(at: url)
    XCTAssertEqual(decorator.accessibilityLabel, detailedLabel)
  }

  func testMissingImageKeepsGenericAccessibilityLabel() async {
    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.png.rawValue)
    content.storagePath = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    let decorator = HistoryItemDecorator(HistoryItem(contents: [content]))
    decorator.ensureThumbnailImage()
    _ = await decorator.thumbnailImageGenerationTask?.result
    XCTAssertNil(decorator.imagePixelSize)
    XCTAssertEqual(decorator.accessibilityLabel,
                   NSLocalizedString("history_item_image_accessibility_generic", comment: ""))
  }

  func testRenderingRunsOffMainThreadAndOneAtATime() async {
    let probe = RenderProbe()
    let loader = ImageThumbnailLoader { _, size in
      probe.start()
      defer { probe.finish() }
      Thread.sleep(forTimeInterval: 0.005)
      return NSImage(size: size)
    }

    await withTaskGroup(of: Bool.self) { group in
      for _ in 0..<32 {
        group.addTask {
          await loader.image(from: .data(Data()), fitting: NSSize(width: 16, height: 16)) != nil
        }
      }
      for await succeeded in group {
        XCTAssertTrue(succeeded)
      }
    }
    XCTAssertEqual(probe.count, 32)
    XCTAssertEqual(probe.maximumActive, 1)
    XCTAssertFalse(probe.usedMainThread)
  }

  func testQueuedCancellationReleasesPayloadAndCompletesBeforeActiveDecodeFinishes() async {
    let started = expectation(description: "First decode started")
    let cancelled = expectation(description: "Queued caller completed")
    let released = expectation(description: "Queued payload released")
    let gate = DispatchSemaphore(value: 0)
    defer { gate.signal() }
    let queue = OperationQueue()
    let probe = RenderProbe()
    let loader = ImageThumbnailLoader(queue: queue) { _, size in
      probe.start()
      defer { probe.finish() }
      started.fulfill()
      XCTAssertEqual(gate.wait(timeout: .now() + 10), .success)
      return NSImage(size: size)
    }
    let first = Task { await loader.image(from: .data(Data()), fitting: .zero) }
    await fulfillment(of: [started], timeout: 3)
    let second = Task {
      let image = await loader.image(from: .data(Self.makePayload(released: released)), fitting: .zero)
      XCTAssertNil(image)
      cancelled.fulfill()
    }
    let deadline = Date().addingTimeInterval(3)
    while queue.operationCount < 2 && Date() < deadline {
      await Task.yield()
    }
    XCTAssertEqual(queue.operationCount, 2)
    second.cancel()
    // The worker remains blocked. Neither continuation delivery nor releasing
    // the async call's source argument may depend on draining OperationQueue.
    await fulfillment(of: [cancelled, released], timeout: 3)
    XCTAssertEqual(probe.count, 1)
    gate.signal()
    _ = await first.value
    await second.value
    XCTAssertEqual(probe.count, 1)
  }

  func testActiveCancellationCompletesBeforeUninterruptibleDecodeFinishes() async {
    let started = expectation(description: "Decode started")
    let cancelled = expectation(description: "Active caller completed")
    let finished = expectation(description: "Decode finished after cancellation")
    let gate = DispatchSemaphore(value: 0)
    defer { gate.signal() }
    let loader = ImageThumbnailLoader { _, size in
      defer { finished.fulfill() }
      started.fulfill()
      XCTAssertEqual(gate.wait(timeout: .now() + 10), .success)
      return NSImage(size: size)
    }
    let task = Task {
      let image = await loader.image(from: .data(Data()), fitting: .zero)
      XCTAssertNil(image)
      cancelled.fulfill()
    }
    await fulfillment(of: [started], timeout: 3)
    task.cancel()
    await fulfillment(of: [cancelled], timeout: 3)
    gate.signal()
    await task.value
    await fulfillment(of: [finished], timeout: 3)
  }

  func testCancelledPreviewCannotOverwriteReplacement() async throws {
    let firstStarted = expectation(description: "Old preview started")
    let secondStarted = expectation(description: "Replacement preview started")
    let firstGate = DispatchSemaphore(value: 0)
    let secondGate = DispatchSemaphore(value: 0)
    defer { firstGate.signal(); secondGate.signal() }
    let probe = RenderProbe()
    let loader = ImageThumbnailLoader { _, _ in
      let number = probe.start()
      defer { probe.finish() }
      if number == 1 {
        firstStarted.fulfill()
        XCTAssertEqual(firstGate.wait(timeout: .now() + 5), .success)
      } else {
        secondStarted.fulfill()
        XCTAssertEqual(secondGate.wait(timeout: .now() + 5), .success)
      }
      return NSImage(size: NSSize(width: number, height: number))
    }
    let decorator = makeDecorator(loader: loader)
    decorator.ensurePreviewImage()
    let oldTask = try XCTUnwrap(decorator.previewImageGenerationTask)
    await fulfillment(of: [firstStarted], timeout: 3)
    decorator.cleanupPreviewImage()
    decorator.ensurePreviewImage()
    let newTask = try XCTUnwrap(decorator.previewImageGenerationTask)
    firstGate.signal()
    _ = await oldTask.result
    await fulfillment(of: [secondStarted], timeout: 3)
    XCTAssertNil(decorator.previewImage)
    XCTAssertNotNil(decorator.previewImageGenerationTask)
    secondGate.signal()
    _ = await newTask.result
    XCTAssertEqual(decorator.previewImage?.size, NSSize(width: 2, height: 2))
    XCTAssertNil(decorator.previewImageGenerationTask)
  }

  func testCleanupCancelsBothImagesBeforeTheyStart() async {
    let loader = ImageThumbnailLoader { _, _ in
      XCTFail("Cancelled work must not decode")
      return nil
    }
    let decorator = makeDecorator(loader: loader)
    decorator.ensurePreviewImage()
    decorator.ensureThumbnailImage()
    let previewTask = decorator.previewImageGenerationTask
    let thumbnailTask = decorator.thumbnailImageGenerationTask
    decorator.cleanupImages()
    _ = await previewTask?.result
    _ = await thumbnailTask?.result
    XCTAssertNil(decorator.previewImage)
    XCTAssertNil(decorator.thumbnailImage)
    XCTAssertNil(decorator.previewImageGenerationTask)
    XCTAssertNil(decorator.thumbnailImageGenerationTask)
  }

  func testSharedThumbnailIsReleasedOnlyAfterLastConsumer() async {
    let decorator = makeDecorator(loader: ImageThumbnailLoader { _, size in NSImage(size: size) })
    let first = UUID()
    let second = UUID()
    decorator.retainThumbnail(for: first)
    decorator.retainThumbnail(for: second)
    await decorator.sizeImages()
    decorator.releaseThumbnail(for: first)
    XCTAssertNotNil(decorator.thumbnailImage)
    decorator.releaseThumbnail(for: second)
    XCTAssertNil(decorator.thumbnailImage)
    XCTAssertNotNil(decorator.previewImage)
    decorator.cleanupImages()
    XCTAssertNil(decorator.previewImage)
  }

  func testPendingWorkDoesNotRetainDecorator() async {
    let started = expectation(description: "Decode started")
    let gate = DispatchSemaphore(value: 0)
    defer { gate.signal() }
    let loader = ImageThumbnailLoader { _, size in
      started.fulfill()
      XCTAssertEqual(gate.wait(timeout: .now() + 5), .success)
      return NSImage(size: size)
    }
    var decorator: HistoryItemDecorator? = makeDecorator(loader: loader)
    let isReleased = { [weak decorator] in decorator == nil }
    decorator?.ensurePreviewImage()
    let task = decorator?.previewImageGenerationTask
    await fulfillment(of: [started], timeout: 3)
    decorator = nil
    XCTAssertTrue(isReleased())
    XCTAssertEqual(task?.isCancelled, true)
    gate.signal()
    _ = await task?.result
  }

  func testLongHistoryLoadsFileBackedImagesOnlyOnDemand() async throws {
    let data = try XCTUnwrap(NSImage(named: "StatusBarMenuImage")?.tiffRepresentation)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try data.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let probe = RenderProbe()
    let loader = ImageThumbnailLoader { source, size in
      probe.start()
      defer { probe.finish() }
      guard case .file = source else {
        XCTFail("Queued history items must store a path, not the image payload")
        return nil
      }
      return source.read().flatMap { NSImage.thumbnail(from: $0, fitting: size) }
    }
    let history = (0..<1_000).map { _ in
      let content = HistoryItemContent(type: NSPasteboard.PasteboardType.tiff.rawValue)
      content.storagePath = url.path
      return HistoryItemDecorator(HistoryItem(contents: [content]), imageLoader: loader)
    }
    XCTAssertEqual(probe.count, 0)
    for item in history.prefix(8) { item.ensureThumbnailImage() }
    for item in history.prefix(8) { _ = await item.thumbnailImageGenerationTask?.result }
    XCTAssertEqual(probe.count, 1, "Visible rows sharing a source must reuse its decoded thumbnail")
    XCTAssertEqual(history.filter { $0.thumbnailImage != nil }.count, 8)
    XCTAssertFalse(probe.usedMainThread)
    history.forEach { $0.cleanupImages() }
    XCTAssertTrue(history.allSatisfy { $0.thumbnailImage == nil && $0.previewImage == nil })
  }

  func testMissingFileFinishesWithoutAnImage() async {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let image = await ImageThumbnailLoader.shared.image(from: .file(url), fitting: NSSize(width: 40, height: 40))
    XCTAssertNil(image)
  }

  func testImageLoadsAfterReopeningPersistentDatabase() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("MaccyColdStart-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let payloadURL = root.appendingPathComponent("image")
    let data = try XCTUnwrap(NSImage(named: "StatusBarMenuImage")?.tiffRepresentation)
    try data.write(to: payloadURL)
    let databaseURL = root.appendingPathComponent("Storage.sqlite")

    try autoreleasepool {
      let container = try ModelContainer(
        for: HistoryItem.self, configurations: ModelConfiguration(url: databaseURL)
      )
      let content = HistoryItemContent(type: NSPasteboard.PasteboardType.tiff.rawValue)
      content.storagePath = payloadURL.path
      container.mainContext.insert(HistoryItem(contents: [content]))
      try container.mainContext.save()
    }

    let reopened = try ModelContainer(
      for: HistoryItem.self, configurations: ModelConfiguration(url: databaseURL)
    )
    let item = try XCTUnwrap(reopened.mainContext.fetch(FetchDescriptor<HistoryItem>()).first)
    XCTAssertNil(item.contents.first?.value)
    let decorator = HistoryItemDecorator(item)
    await decorator.sizeImages()
    XCTAssertNotNil(decorator.thumbnailImage)
    XCTAssertNotNil(decorator.previewImage)
    decorator.cleanupImages()
    await decorator.sizeImages()
    XCTAssertNotNil(decorator.thumbnailImage)
  }

  private func makeDecorator(loader: ImageThumbnailLoader) -> HistoryItemDecorator {
    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.png.rawValue, value: Data())
    return HistoryItemDecorator(HistoryItem(contents: [content]), imageLoader: loader)
  }

  private static func makePayload(released: XCTestExpectation) -> Data {
    let count = 1_024 * 1_024
    let bytes = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 1)
    return Data(bytesNoCopy: bytes, count: count, deallocator: .custom { bytes, _ in
      bytes.deallocate()
      released.fulfill()
    })
  }
}

private final class RenderProbe: @unchecked Sendable {
  private let lock = NSLock()
  private var active = 0
  private var renderCount = 0
  private var peakActive = 0
  private var mainThread = false

  var count: Int { lock.withLock { renderCount } }
  var maximumActive: Int { lock.withLock { peakActive } }
  var usedMainThread: Bool { lock.withLock { mainThread } }

  @discardableResult
  func start() -> Int {
    lock.withLock {
      active += 1
      renderCount += 1
      peakActive = max(peakActive, active)
      mainThread = mainThread || Thread.isMainThread
      return renderCount
    }
  }

  func finish() {
    lock.withLock { active -= 1 }
  }
}

@MainActor
final class NativeFileThumbnailLoaderTests: XCTestCase {
  private let size = NSSize(width: 32, height: 32)

  func testCachesFileVersionSizeAndScale() async throws {
    let url = try makeFile()
    defer { try? FileManager.default.removeItem(at: url) }
    let generator = FileThumbnailGeneratorProbe()
    generator.automatic = true
    let loader = FileThumbnailLoader(generator: generator)
    let first = await loader.image(for: url, size: size)
    let second = await loader.image(for: url, size: size)
    XCTAssertTrue(first === second)
    XCTAssertEqual(first?.size, NSSize(width: 32, height: 16))
    XCTAssertEqual(generator.started.count, 1)
    _ = await loader.image(for: url, size: size, scale: 1)
    _ = await loader.image(for: url, size: NSSize(width: 64, height: 64))
    XCTAssertEqual(generator.started.count, 3)
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(10)],
                                          ofItemAtPath: url.path)
    _ = await loader.image(for: url, size: size)
    XCTAssertEqual(generator.started.count, 4)
  }

  func testCancellationReleasesSlotAndIgnoresLateCallback() async throws {
    let url = try makeFile()
    defer { try? FileManager.default.removeItem(at: url) }
    let generator = FileThumbnailGeneratorProbe()
    let loader = FileThumbnailLoader(generator: generator)
    let tasks = (0..<3).map { _ in Task { await loader.image(for: url, size: size) } }
    await waitFor { generator.started.count == 2 }
    XCTAssertEqual(generator.started.count, 2)
    // Cancellation of every consumer covers both the active and queued paths,
    // regardless of the order in which detached metadata inspections finish.
    tasks.forEach { $0.cancel() }
    for task in tasks { let image = await task.value; XCTAssertNil(image) }
    XCTAssertEqual(generator.cancelled.count, generator.started.count)
    XCTAssertLessThanOrEqual(generator.maximumActive, 2)
    generator.finishAll()
    generator.automatic = true
    let image = await loader.image(for: url, size: size)
    XCTAssertNotNil(image, "A cancelled result must not poison the cache")
  }

  func testRejectsMissingAndNonFileURLsAndDoesNotCacheFailure() async throws {
    let generator = FileThumbnailGeneratorProbe()
    generator.automatic = true
    generator.unavailable = true
    let loader = FileThumbnailLoader(generator: generator)
    let remote = await loader.image(for: URL(string: "https://example.com/image.png")!, size: size)
    let missing = await loader.image(for: FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString), size: size)
    XCTAssertNil(remote)
    XCTAssertNil(missing)
    XCTAssertTrue(generator.started.isEmpty)
    let url = try makeFile()
    defer { try? FileManager.default.removeItem(at: url) }
    let unavailable = await loader.image(for: url, size: size)
    XCTAssertNil(unavailable)
    generator.unavailable = false
    let recovered = await loader.image(for: url, size: size)
    XCTAssertNotNil(recovered)
    XCTAssertEqual(generator.started.count, 2)
  }

  private func makeFile() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data([1, 2, 3]).write(to: url)
    return url
  }

  private func waitFor(_ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(3)
    while !condition(), Date() < deadline { await Task.yield() }
    XCTAssertTrue(condition())
  }
}

@MainActor
private final class FileThumbnailGeneratorProbe: FileThumbnailGenerating {
  var automatic = false
  var unavailable = false
  var started: [UUID] = []
  var cancelled: [UUID] = []
  var maximumActive = 0
  private var completions: [UUID: @MainActor @Sendable (NSImage?) -> Void] = [:]
  private var running: Set<UUID> = []

  func generate(id: UUID, url: URL, size: NSSize, scale: CGFloat,
                completion: @escaping @MainActor @Sendable (NSImage?) -> Void) {
    started.append(id)
    running.insert(id)
    maximumActive = max(maximumActive, running.count)
    completions[id] = completion
    if automatic { finish(id) }
  }

  func cancel(id: UUID) {
    cancelled.append(id)
    running.remove(id)
    // Keep the callback to exercise a callback racing with cancellation.
  }

  func finishAll() {
    for id in Array(completions.keys) { finish(id) }
  }

  private func finish(_ id: UUID) {
    running.remove(id)
    completions.removeValue(forKey: id)?(unavailable ? nil : NSImage(size: NSSize(width: 80, height: 40)))
  }
}
