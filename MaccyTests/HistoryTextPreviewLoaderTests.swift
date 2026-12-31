import AppKit
import XCTest
@testable import Maccy

@MainActor
final class HistoryTextPreviewLoaderTests: XCTestCase {
  func testLongPreviewColorAndTypographyUpdateWithoutRecreatingTextView() throws {
    let theme = try JSONDecoder().decode(IntegrationTheme.Preview.self, from: Data(##"""
    {"text":"#FF0000","fontSize":23,"fontWeight":"semibold","fontDesign":"monospaced"}
    """##.utf8))
    let text = String(repeating: "a", count: 1_200)
    let scrollView = LargeTextPreviewView.makeScrollView(text: text)
    let textView = try XCTUnwrap(scrollView.documentView as? NSTextView)
    XCTAssertEqual(textView.textColor, .labelColor)

    LargeTextPreviewView(text: text, textColor: theme.text, style: theme).updateContent(in: scrollView)
    XCTAssertEqual(textView.textColor, NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    XCTAssertEqual(textView.font, NSFont.monospacedSystemFont(ofSize: 23, weight: .semibold))
    XCTAssertEqual(textView.string, text)
    XCTAssertFalse(textView.isRichText)

    LargeTextPreviewView(text: text).updateContent(in: scrollView)
    XCTAssertTrue(scrollView.documentView === textView)
    XCTAssertEqual(textView.textColor, .labelColor)
    XCTAssertEqual(textView.font, NSFont.systemFont(ofSize: NSFont.systemFontSize))
    XCTAssertEqual(textView.string, text)
  }

  func testPlainTextLoadsFromFileAndIsDisplayBounded() async throws {
    let url = temporaryURL()
    try Data(String(repeating: "a", count: 10_000).utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue)
    content.storagePath = url.path
    let snapshot = HistoryItem(contents: [content]).textPreviewSnapshot
    let result = await HistoryTextPreviewLoader().text(from: snapshot)
    XCTAssertEqual(result, String(repeating: "a", count: 2_000))
  }

  func testHugeSparsePlainFileLoadsOnlyBoundedPrefix() async throws {
    let url = temporaryURL()
    let handle = try FileHandle(forWritingTo: createFile(at: url))
    try handle.truncate(atOffset: 64 * 1024 * 1024)
    try handle.close()
    defer { try? FileManager.default.removeItem(at: url) }
    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue)
    content.storagePath = url.path
    let result = await HistoryTextPreviewLoader().text(from: HistoryItem(contents: [content]).textPreviewSnapshot)
    XCTAssertEqual(result, String(repeating: "\0", count: 2_000))
  }

  func testTruncatedUTF8PrefixDropsOnlyIncompleteTrailingScalar() async throws {
    let url = temporaryURL()
    try Data((String(repeating: "a", count: 32_001) + "😀tail").utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue)
    content.storagePath = url.path
    let result = await HistoryTextPreviewLoader().text(from: HistoryItem(contents: [content]).textPreviewSnapshot)
    XCTAssertEqual(result, String(repeating: "a", count: 2_000))
  }

  func testMalformedCompleteUTF8StillFallsBackToTitle() async {
    let item = HistoryItem(contents: [content(.string, Data([0x70, 0x6c, 0x61, 0x69, 0x6e, 0xff]))])
    item.title = "fallback"
    let result = await HistoryTextPreviewLoader().text(from: item.textPreviewSnapshot)
    XCTAssertEqual(result, "fallback")
  }

  func testOversizedRTFFallsBackToTitle() async {
    let item = HistoryItem(contents: [content(.rtf, Data(repeating: 0x41, count: 2 * 1024 * 1024 + 1))])
    item.title = "safe fallback"
    let result = await HistoryTextPreviewLoader().text(from: item.textPreviewSnapshot)
    XCTAssertEqual(result, "safe fallback")
  }

  func testUniversalClipboardMarkerUsesImageMetadataWithoutReadingPayload() async {
    let image = HistoryTextPreviewSnapshot.Content(
      type: NSPasteboard.PasteboardType.tiff.rawValue,
      source: .file(temporaryURL().appendingPathComponent("missing-image"))
    )
    let snapshot = HistoryTextPreviewSnapshot(contents: [
      .init(type: NSPasteboard.PasteboardType.universalClipboard.rawValue, source: .data(Data())),
      image,
      .init(type: NSPasteboard.PasteboardType.fileURL.rawValue,
            source: .data(Data("file:///tmp/metadata-only".utf8))),
      .init(type: NSPasteboard.PasteboardType.string.rawValue, source: .data(Data("plain text".utf8)))
    ], title: "fallback")
    XCTAssertEqual(snapshot.text(), "plain text")
  }

  func testSnapshotDoesNotReadFileUntilWorkerRuns() async throws {
    let url = temporaryURL()
    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue)
    content.storagePath = url.path
    let snapshot = HistoryItem(contents: [content]).textPreviewSnapshot
    try Data("created after snapshot".utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let result = await HistoryTextPreviewLoader().text(from: snapshot)
    XCTAssertEqual(result, "created after snapshot")
  }

  func testPlainRTFAndFallbackSemantics() async {
    let loader = HistoryTextPreviewLoader()
    let rtf = Data(#"{\rtf1\ansi RTF preview}"#.utf8)
    let item = HistoryItem(contents: [content(.rtf, rtf), content(.string, Data("plain".utf8))])
    let plain = await loader.text(from: item.textPreviewSnapshot)
    XCTAssertEqual(plain, "plain")
    item.contents = [content(.rtf, rtf), content(.string, Data())]
    let rich = await loader.text(from: item.textPreviewSnapshot)
    XCTAssertEqual(rich, "RTF preview")
    item.contents = [content(.string, Data([0xff]))]
    item.title = "fallback"
    let fallback = await loader.text(from: item.textPreviewSnapshot)
    XCTAssertEqual(fallback, "fallback")
  }

  func testMultipleFileURLsAndUniversalClipboardText() async {
    let loader = HistoryTextPreviewLoader()
    let item = HistoryItem(contents: [
      content(.fileURL, Data("file:///tmp/first%20file".utf8)),
      content(.fileURL, Data("file:///tmp/second".utf8)),
      content(.string, Data("plain".utf8))
    ])
    let files = await loader.text(from: item.textPreviewSnapshot)
    XCTAssertEqual(files, "file:///tmp/first file\nfile:///tmp/second")
    item.contents.append(content(.universalClipboard, Data()))
    let universal = await loader.text(from: item.textPreviewSnapshot)
    XCTAssertEqual(universal, "plain")
    item.contents.removeAll { $0.type == NSPasteboard.PasteboardType.string.rawValue }
    let universalFiles = await loader.text(from: item.textPreviewSnapshot)
    XCTAssertEqual(universalFiles, files)
  }

  func testMissingFirstRepresentationDoesNotSelectLaterDuplicate() async {
    let item = HistoryItem(contents: [
      HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue),
      content(.string, Data("must not select".utf8))
    ])
    item.title = "fallback"
    let result = await HistoryTextPreviewLoader().text(from: item.textPreviewSnapshot)
    XCTAssertEqual(result, "fallback")
  }

  func testWorkerRunsOffMainAndQueuedCancellationSkipsRendering() async {
    let queue = OperationQueue()
    queue.isSuspended = true
    let rendered = expectation(description: "Cancelled queued payload must not render")
    rendered.isInverted = true
    let loader = HistoryTextPreviewLoader(queue: queue) { snapshot in
      XCTAssertFalse(Thread.isMainThread)
      rendered.fulfill()
      return snapshot.text()
    }
    let task = Task { await loader.text(from: .init(contents: [], title: "cancelled")) }
    // The parent task cannot run the child until yielding the main actor.
    for _ in 0..<100 where queue.operationCount == 0 { await Task.yield() }
    XCTAssertEqual(queue.operationCount, 1)
    task.cancel()
    let cancelled = await task.value
    XCTAssertNil(cancelled, "Cancellation must resume without waiting for the suspended queue")
    queue.isSuspended = false
    await fulfillment(of: [rendered], timeout: 0.1)

    let worker = HistoryTextPreviewLoader { snapshot in
      XCTAssertFalse(Thread.isMainThread)
      return snapshot.text()
    }
    let result = await worker.text(from: .init(contents: [], title: "off-main"))
    XCTAssertEqual(result, "off-main")
  }

  func testActiveCancellationReturnsBeforeConversionFinishes() async {
    let started = expectation(description: "Worker started")
    let finished = expectation(description: "Worker finished")
    let release = DispatchSemaphore(value: 0)
    let loader = HistoryTextPreviewLoader { _ in
      started.fulfill()
      release.wait()
      finished.fulfill()
      return "stale"
    }
    let task = Task { await loader.text(from: .init(contents: [], title: "")) }
    await fulfillment(of: [started], timeout: 2)
    task.cancel()
    let cancelled = await task.value
    XCTAssertNil(cancelled)
    release.signal()
    await fulfillment(of: [finished], timeout: 2)
  }

  private func content(_ type: NSPasteboard.PasteboardType, _ data: Data) -> HistoryItemContent {
    HistoryItemContent(type: type.rawValue, value: data)
  }

  private func temporaryURL() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  }

  private func createFile(at url: URL) throws -> URL {
    XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
    return url
  }
}
