import XCTest
import Defaults
import SwiftData
@testable import Maccy

// swiftlint:disable force_try
@MainActor
class HistoryItemTests: XCTestCase {
  func testOpenInClipboardRepresentations() throws {
    let text = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data("Żółć 🐈".utf8))
    let html = HistoryItemContent(type: NSPasteboard.PasteboardType.html.rawValue, value: Data("<p>test</p>".utf8))
    let png = HistoryItemContent(type: NSPasteboard.PasteboardType.png.rawValue, value: Data([137, 80, 78, 71]))
    for (contents, expected, ext) in [([html, text], text, "txt"), ([text, png], png, "png")] {
      let document = try XCTUnwrap(ClipboardItemActions.OpenDocument(HistoryItem(contents: contents)))
      let url = try XCTUnwrap(document.prepareURLs().first)
      defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
      XCTAssertEqual(url.pathExtension, ext)
      XCTAssertEqual(try Data(contentsOf: url), expected.value)
    }
  }

  func testOpenInUsesOriginalMediaFiles() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let urls = ["clip.mp4", "film.mkv", "sound.mp3", "photo.jpg", "notes.txt"].map {
      directory.appendingPathComponent($0)
    }
    let item = HistoryItem(contents: urls.map {
      HistoryItemContent(type: NSPasteboard.PasteboardType.fileURL.rawValue, value: $0.dataRepresentation)
    })
    let document = try XCTUnwrap(ClipboardItemActions.OpenDocument(item))
    XCTAssertThrowsError(try document.prepareURLs())
    for url in urls { try Data().write(to: url) }
    XCTAssertEqual(try document.prepareURLs(), urls)
  }

  func testDiscardingUninsertedItemReleasesAllRepresentations() {
    weak var owner: HistoryItem?
    weak var text: HistoryItemContent?
    weak var image: HistoryItemContent?
    autoreleasepool {
      let item = HistoryItem(contents: [
        HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data("sample".utf8)),
        HistoryItemContent(type: NSPasteboard.PasteboardType.png.rawValue, value: Data(repeating: 1, count: 65536))
      ])
      owner = item
      text = item.contents.first
      image = item.contents.last
      XCTAssertEqual(item.contents.count, 2)
      XCTAssertNil(item.modelContext)
    }
    XCTAssertNil(owner)
    XCTAssertNil(text)
    XCTAssertNil(image)
  }

  func testInsertionRestoresInverseAndCascadesAfterRefetch() throws {
    let container = try ModelContainer(for: HistoryItem.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let context = ModelContext(container)
    let item = HistoryItem(contents: [
      HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data("sample".utf8)),
      HistoryItemContent(type: NSPasteboard.PasteboardType.html.rawValue, value: Data("<b>sample</b>".utf8))
    ])
    context.insert(item)
    XCTAssertTrue(item.contents.allSatisfy { $0.item === item })
    try context.save()

    let reader = ModelContext(container)
    let stored = try XCTUnwrap(reader.fetch(FetchDescriptor<HistoryItem>()).first)
    XCTAssertEqual(stored.contents.count, 2)
    XCTAssertTrue(stored.contents.allSatisfy { $0.item === stored })
    reader.delete(stored)
    try reader.save()
    XCTAssertEqual(try reader.fetchCount(FetchDescriptor<HistoryItemContent>()), 0)
  }

  func testCachedRTFTextPreservesEditsEmptyPlainTextAndMissingPayloads() throws {
    func rtf(_ text: String) throws -> Data {
      try XCTUnwrap(NSAttributedString(string: text).rtf(
        from: NSRange(location: 0, length: (text as NSString).length), documentAttributes: [:]))
    }
    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.rtf.rawValue, value: try rtf("first"))
    let item = HistoryItem(contents: [content])
    XCTAssertTrue(content.externalize())
    XCTAssertEqual(item.forceInsertText, "first")
    XCTAssertEqual(item.previewableText, "first")
    content.replaceData(try rtf("edited 🦊"))
    XCTAssertEqual(item.forceInsertText, "edited 🦊")
    XCTAssertTrue(content.externalize())
    let path = try XCTUnwrap(content.storagePath)
    XCTAssertEqual(item.forceInsertText, "edited 🦊")
    try FileManager.default.removeItem(atPath: path)
    XCTAssertNil(item.forceInsertText)
    content.replaceData(try rtf("restored"))
    item.contents.append(HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data()))
    XCTAssertNil(item.forceInsertText, "Empty plain text must still shadow RTF for insertion")
    XCTAssertEqual(item.previewableText, "restored")
  }

  func testPinValueDraftPreservesPlainTextPriorityAndRichTextWarning() throws {
    let plain = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data("plain".utf8))
    let rich = HistoryItemContent(type: NSPasteboard.PasteboardType.rtf.rawValue, value: try XCTUnwrap(
      NSAttributedString(string: "rich").rtf(from: NSRange(location: 0, length: 4), documentAttributes: [:])
    ))
    let item = HistoryItem(contents: [plain, rich])
    item.title = "alias"

    let mixedDraft = PinValueView.Draft(item: item)
    XCTAssertEqual(mixedDraft.value, "plain")
    XCTAssertTrue(mixedDraft.isEditable)
    XCTAssertTrue(mixedDraft.isRichText)

    plain.replaceData(Data())
    let richDraft = PinValueView.Draft(item: item)
    XCTAssertEqual(richDraft.value, "rich")
    XCTAssertTrue(richDraft.isEditable)
    XCTAssertTrue(richDraft.isRichText)

    rich.replaceData(nil)
    let emptyDraft = PinValueView.Draft(item: item)
    XCTAssertEqual(emptyDraft.value, "alias")
    XCTAssertTrue(emptyDraft.isEditable)
    XCTAssertFalse(emptyDraft.isRichText)

    plain.replaceData(Data([0xff]))
    XCTAssertFalse(PinValueView.Draft(item: item).isEditable)
  }

  func testPinValueDraftRejectsFilesAndImagesButKeepsUniversalClipboardTextEditable() {
    let plain = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data("plain".utf8))
    let file = HistoryItemContent(type: NSPasteboard.PasteboardType.fileURL.rawValue,
                                  value: URL(fileURLWithPath: "/tmp/maccy-pinned-file").dataRepresentation)
    let image = HistoryItemContent(type: NSPasteboard.PasteboardType.png.rawValue, value: Data([1]))
    let universal = HistoryItemContent(type: NSPasteboard.PasteboardType.universalClipboard.rawValue, value: Data())

    let fileDraft = PinValueView.Draft(item: HistoryItem(contents: [plain, file]))
    XCTAssertFalse(fileDraft.isEditable)
    XCTAssertTrue(fileDraft.value.isEmpty)

    let imageDraft = PinValueView.Draft(item: HistoryItem(contents: [plain, image]))
    XCTAssertFalse(imageDraft.isEditable)
    XCTAssertTrue(imageDraft.value.isEmpty)

    let universalDraft = PinValueView.Draft(item: HistoryItem(contents: [plain, file, universal]))
    XCTAssertTrue(universalDraft.isEditable)
    XCTAssertEqual(universalDraft.value, "plain")
  }

  func testIndexedListPreservesIdentityAcrossReordering() {
    struct Row: Identifiable { let id: Int }
    let rows = [Row(id: 7), Row(id: 3), Row(id: 9)]
    let indexed = IndexedListItems(items: rows)
    XCTAssertEqual(indexed.map(\.index), [0, 1, 2])
    XCTAssertEqual(indexed.map(\.id), [7, 3, 9])
    XCTAssertEqual(IndexedListItems(items: [rows[2], rows[0]]).map(\.id), [9, 7])
    XCTAssertTrue(IndexedListItems(items: [Row]()).isEmpty)
  }

  func testVisibleHistorySectionsPreserveOrderAndLiveChanges() {
    let rows = (0..<4).map { _ in HistoryItemDecorator(HistoryItem()) }
    rows[0].item.pin = "a"
    rows[2].item.pin = "b"
    rows[2].isVisible = false
    let initial = HistoryListView.visibleSections(rows)
    XCTAssertEqual(initial.pinned.map(\.id), [rows[0].id])
    XCTAssertEqual(initial.unpinned.map(\.id), [rows[1].id, rows[3].id])
    rows[0].item.pin = nil
    rows[2].isVisible = true
    rows[3].item.pin = "c"
    let changed = HistoryListView.visibleSections(rows)
    XCTAssertEqual(changed.pinned.map(\.id), [rows[2].id, rows[3].id])
    XCTAssertEqual(changed.unpinned.map(\.id), [rows[0].id, rows[1].id])
    XCTAssertTrue(HistoryListView.visibleSections([]).pinned.isEmpty)
  }

  func testFingerprintRejectsDifferentPayloadsAndVerifiesCollisions() {
    let first = HistoryItemContent(type: "text", value: Data("first".utf8))
    let other = HistoryItemContent(type: "text", value: Data("other".utf8))
    XCTAssertTrue(first.externalize())
    let signature = other.signature()
    XCTAssertFalse(first.matches(signature))
    first.digest = signature.digest
    XCTAssertFalse(first.matches(signature), "A hash match must still verify the original bytes")
    first.replaceData(Data("other".utf8))
    XCTAssertNil(first.digest)
    XCTAssertTrue(first.matches(signature))
    first.replaceData(Data("edited".utf8))
    XCTAssertNil(first.digest)
    XCTAssertFalse(first.matches(signature))
  }

  func testTitleForString() {
    let title = "foo"
    let item = historyItem(title)
    XCTAssertEqual(item.title, title)
  }

  func testTitleWithWhitespaces() {
    let title = "   foo bar   "
    let item = historyItem(title)
    XCTAssertEqual(item.title, "···foo bar···")
  }

  func testTitleWithNewlines() {
    let title = "\nfoo\nbar\n"
    let item = historyItem(title)
    XCTAssertEqual(item.title, "⏎foo⏎bar⏎")
  }

  func testTitleWithTabs() {
    let title = "\tfoo\tbar\t"
    let item = historyItem(title)
    XCTAssertEqual(item.title, "⇥foo⇥bar⇥")
  }

  func testTitleWithRTF() {
    let rtf = NSAttributedString(string: "foo").rtf(
      from: NSRange(0...2),
      documentAttributes: [:]
    )
    let item = historyItem(rtf, .rtf)
    XCTAssertEqual(item.title, "foo")
  }

  func testTitleWithHTML() {
    let html = "<a href='#'>foo</a>".data(using: .utf8)
    let item = historyItem(html, .html)
    XCTAssertEqual(item.title, "")
    XCTAssertEqual(item.previewableText, "")
    XCTAssertNil(item.forceInsertText)
    XCTAssertEqual(item.htmlData, html)
  }

  func testHTMLIsOpaqueWithPlainTextAndFallbackTitle() {
    let html = Data("<img src='https://example.invalid/image'><script>opaque</script>".utf8)
    let item = HistoryItem(contents: [
      HistoryItemContent(type: NSPasteboard.PasteboardType.html.rawValue, value: html)
    ])
    item.title = "Stored title"
    XCTAssertEqual(item.previewableText, "Stored title")
    XCTAssertNil(item.forceInsertText)
    item.contents.append(HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue,
                                           value: Data("Plain text".utf8)))
    XCTAssertEqual(item.previewableText, "Plain text")
    XCTAssertEqual(item.forceInsertText, "Plain text")
    XCTAssertEqual(item.htmlData, html)
  }

  func testImage() {
    let image = NSImage(named: "NSBluetoothTemplate")!
    let item = historyItem(image)
    XCTAssertEqual(item.title, "")
  }

  func testFile() {
    let url = URL(fileURLWithPath: "/tmp/foo.bar")
    let item = historyItem(url)
    XCTAssertEqual(item.title, "file:///tmp/foo.bar")
  }

  func testFileWithEscapedChars() {
    let url = URL(fileURLWithPath: "/tmp/产品培训/产品培训.txt")
    let item = historyItem(url)
    XCTAssertEqual(item.title, "file:///tmp/产品培训/产品培训.txt")
  }

  func testTextFromUniversalClipboard() {
    let url = URL(fileURLWithPath: "/tmp/foo.bar")
    let fileURLContent = HistoryItemContent(
      type: NSPasteboard.PasteboardType.fileURL.rawValue,
      value: url.dataRepresentation
    )
    let textContent = HistoryItemContent(
      type: NSPasteboard.PasteboardType.string.rawValue,
      value: url.lastPathComponent.data(using: .utf8)
    )
    let universalClipboardContent = HistoryItemContent(
      type: NSPasteboard.PasteboardType.universalClipboard.rawValue,
      value: "".data(using: .utf8)
    )
    let item = HistoryItem()
    Storage.shared.context.insert(item)
    item.contents = [fileURLContent, textContent, universalClipboardContent]
    item.title = item.generateTitle()
    XCTAssertEqual(item.title, "foo.bar")
  }

  func testImageFromUniversalClipboard() {
    let url = Bundle(for: type(of: self)).url(forResource: "guy", withExtension: "jpeg")!
    let fileURLContent = HistoryItemContent(
      type: NSPasteboard.PasteboardType.fileURL.rawValue,
      value: url.dataRepresentation
    )
    let universalClipboardContent = HistoryItemContent(
      type: NSPasteboard.PasteboardType.universalClipboard.rawValue,
      value: "".data(using: .utf8)
    )
    let item = HistoryItem()
    Storage.shared.context.insert(item)
    item.contents = [fileURLContent, universalClipboardContent]
    XCTAssertEqual(item.image!.tiffRepresentation, NSImage(data: try! Data(contentsOf: url))!.tiffRepresentation)
  }

  func testJPGImageFromUniversalClipboard() {
    let fixtureURL = Bundle(for: type(of: self)).url(forResource: "guy", withExtension: "jpeg")!
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("jpg")
    try! Data(contentsOf: fixtureURL).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }

    let fileURLContent = HistoryItemContent(
      type: NSPasteboard.PasteboardType.fileURL.rawValue,
      value: url.dataRepresentation
    )
    let universalClipboardContent = HistoryItemContent(
      type: NSPasteboard.PasteboardType.universalClipboard.rawValue,
      value: "".data(using: .utf8)
    )
    let item = HistoryItem()
    Storage.shared.context.insert(item)
    item.contents = [fileURLContent, universalClipboardContent]
    item.title = item.generateTitle()

    XCTAssertEqual(item.title, "")
    XCTAssertEqual(item.image!.tiffRepresentation, NSImage(data: try! Data(contentsOf: url))!.tiffRepresentation)
  }

  func testImageDataUsesAvailableRepresentation() {
    let missing = HistoryItemContent(type: NSPasteboard.PasteboardType.tiff.rawValue)
    missing.storagePath = "/tmp/maccy-missing-\(UUID().uuidString)"
    let expected = NSImage(named: "StatusBarMenuImage")!.tiffRepresentation!
    let available = HistoryItemContent(type: NSPasteboard.PasteboardType.png.rawValue, value: expected)
    let item = HistoryItem(contents: [missing, available])

    XCTAssertEqual(item.imageData, expected)
    guard case .data(let sourceData) = item.imageSource else {
      return XCTFail("Expected the available in-memory representation")
    }
    XCTAssertEqual(sourceData, expected)
  }

  func testFileFromUniversalClipboard() {
    let url = URL(fileURLWithPath: "/tmp/foo.bar")
    let fileURLContent = HistoryItemContent(
      type: NSPasteboard.PasteboardType.fileURL.rawValue,
      value: url.dataRepresentation
    )
    let universalClipboardContent = HistoryItemContent(
      type: NSPasteboard.PasteboardType.universalClipboard.rawValue,
      value: "".data(using: .utf8)
    )
    let item = HistoryItem()
    Storage.shared.context.insert(item)
    item.contents = [fileURLContent, universalClipboardContent]
    item.title = item.generateTitle()
    XCTAssertEqual(item.title, "file:///tmp/foo.bar")
  }

  func testItemWithoutData() {
    let item = historyItem(nil)
    XCTAssertEqual(item.title, "")
  }

  func testSeveralItemsCanHaveEmptyPin() {
    let item1 = historyItem("foo")
    item1.pin = ""
    let item2 = historyItem("bar")
    item2.pin = ""
    XCTAssertNoThrow(try Storage.shared.context.save())
    XCTAssertEqual(item1.pin, "")
    XCTAssertEqual(item2.pin, "")
  }

  private func historyItem(_ value: String?) -> HistoryItem {
    let contents = [
      HistoryItemContent(
        type: NSPasteboard.PasteboardType.string.rawValue,
        value: value?.data(using: .utf8)
      )
    ]
    let item = HistoryItem()
    Storage.shared.context.insert(item)
    item.contents = contents
    item.title = item.generateTitle()

    return item
  }

  private func historyItem(_ data: Data?, _ type: NSPasteboard.PasteboardType) -> HistoryItem {
    let contents = [
      HistoryItemContent(
        type: type.rawValue,
        value: data
      )
    ]
    let item = HistoryItem()
    Storage.shared.context.insert(item)
    item.contents = contents
    item.title = item.generateTitle()

    return item
  }

  private func historyItem(_ value: NSImage) -> HistoryItem {
    let contents = [
      HistoryItemContent(
        type: NSPasteboard.PasteboardType.tiff.rawValue,
        value: value.tiffRepresentation!
      )
    ]
    let item = HistoryItem()
    Storage.shared.context.insert(item)
    item.contents = contents
    item.title = item.generateTitle()

    return item
  }

  private func historyItem(_ value: URL) -> HistoryItem {
    let contents = [
      HistoryItemContent(
        type: NSPasteboard.PasteboardType.fileURL.rawValue,
        value: value.dataRepresentation
      ),
      HistoryItemContent(
        type: NSPasteboard.PasteboardType.string.rawValue,
        value: value.lastPathComponent.data(using: .utf8)
      )
    ]
    let item = HistoryItem()
    Storage.shared.context.insert(item)
    item.contents = contents
    item.title = item.generateTitle()

    return item
  }
}
// swiftlint:enable force_try
