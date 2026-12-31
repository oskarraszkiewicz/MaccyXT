import XCTest
import AppIntents
import Defaults
import UniformTypeIdentifiers
@testable import Maccy

// swiftlint:disable type_body_length
class ClipboardTests: XCTestCase {
  @MainActor
  func testClearCurrentContentsRemovesAllItemsAndTypes() {
    let first = NSPasteboardItem()
    first.setString("synthetic text", forType: .string)
    first.setData(Data([1, 2, 3]), forType: customType)
    let second = NSPasteboardItem()
    second.setString("file:///tmp/synthetic.txt", forType: .fileURL)
    XCTAssertTrue(pasteboard.writeObjects([first, second]))
    XCTAssertEqual(pasteboard.pasteboardItems?.count, 2)

    XCTAssertTrue(clipboard.clearCurrentContents())

    XCTAssertTrue(pasteboard.pasteboardItems?.isEmpty ?? true)
    XCTAssertTrue(pasteboard.types?.isEmpty ?? true)
    XCTAssertEqual(clipboard.changeCount, pasteboard.changeCount)
    XCTAssertNil(pasteboard.string(forType: .string))
  }

  @MainActor
  func testClearCurrentContentsSucceedsWhenAlreadyEmpty() {
    XCTAssertTrue(clipboard.clearCurrentContents())
    XCTAssertTrue(clipboard.clearCurrentContents())
    XCTAssertTrue(pasteboard.types?.isEmpty ?? true)
    XCTAssertEqual(clipboard.changeCount, pasteboard.changeCount)
  }

  @MainActor
  func testClearCurrentContentsIgnoresHistoryClearingPreference() {
    let original = Defaults[.clearSystemClipboard]
    defer { Defaults[.clearSystemClipboard] = original }
    Defaults[.clearSystemClipboard] = false
    XCTAssertTrue(pasteboard.setString("synthetic text", forType: .string))

    XCTAssertTrue(clipboard.clearCurrentContents())

    XCTAssertNil(pasteboard.string(forType: .string))
    XCTAssertTrue(pasteboard.types?.isEmpty ?? true)
  }

  @MainActor
  func testEmptySnippetDoesNotClearClipboardOrClosePrompt() {
    clipboard.copyInMaccy("keep synthetic clipboard")
    let changeCount = pasteboard.changeCount
    clipboard.pasteText("", targetApplication: nil) {
      XCTFail("An empty snippet should leave the prompt open")
    }
    XCTAssertEqual(clipboard.string, "keep synthetic clipboard")
    XCTAssertEqual(pasteboard.changeCount, changeCount)
    clipboard.pasteText("\n", targetApplication: nil)
    XCTAssertEqual(clipboard.string, "\n")
  }

  @MainActor
  func testSnippetDoesNotOverwriteClipboardChangesFromClosingPrompt() {
    clipboard.pasteText("original snippet", targetApplication: .current) {
      self.clipboard.copyInMaccy("new synthetic copy")
    }
    XCTAssertEqual(clipboard.string, "new synthetic copy")
  }

  @MainActor
  func testSnippetCopiesBeforeClosingAndNeverActivatesOrPostsInTesting() {
    XCTAssertTrue(AppDelegate.isTesting)
    var closed = false
    clipboard.pasteText("Hello ą👋", targetApplication: .current) {
      XCTAssertEqual(self.clipboard.string, "Hello ą👋")
      closed = true
    }
    XCTAssertTrue(closed)
    XCTAssertEqual(clipboard.string, "Hello ą👋")
    clipboard.cancelSnippetPaste()
    clipboard.stop()
    XCTAssertEqual(clipboard.string, "Hello ą👋")
    clipboard.pasteText("without target", targetApplication: nil)
    XCTAssertEqual(clipboard.string, "without target")
  }

  @MainActor
  func testPasteTextStagesWholeEmojiBeforeClosing() {
    for emoji in ["🫠", "👩🏽‍💻", "🇵🇱", "❤️", "👨‍👩‍👧‍👦"] {
      var closed = false
      clipboard.pasteText(emoji, targetApplication: .current) {
        XCTAssertEqual(Array(clipboard.string.utf16), Array(emoji.utf16))
        closed = true
      }
      XCTAssertTrue(closed)
      XCTAssertEqual(Array(clipboard.string.utf16), Array(emoji.utf16))
    }
  }

  @MainActor
  func testForceInsertAcceptsOnlyTextAndDoesNotChangeTestClipboard() {
    let item = HistoryItem(contents: [
      HistoryItemContent(type: stringType.rawValue, value: Data("ą👋".utf8))
    ])
    XCTAssertEqual(item.forceInsertText, "ą👋")
    clipboard.copyInMaccy("untouched")
    let changeCount = pasteboard.changeCount
    clipboard.forceInsert(item.forceInsertText!)
    XCTAssertEqual(pasteboard.changeCount, changeCount)
    XCTAssertEqual(clipboard.string, "untouched")
    item.contents.append(HistoryItemContent(type: fileURLType.rawValue, value: Data("file:///tmp/example".utf8)))
    XCTAssertNil(item.forceInsertText)
    XCTAssertNil(HistoryItem(contents: []).forceInsertText)
    XCTAssertNil(HistoryItem(contents: [
      HistoryItemContent(type: stringType.rawValue, value: Data())
    ]).forceInsertText)
  }

  @MainActor
  func testDefaultClipboardUsesPrivateApplicationPasteboard() {
    guard AppDelegate.isTesting else {
      XCTFail("Clipboard tests must run with enable-testing")
      return
    }
    let board = Clipboard.applicationPasteboard
    XCTAssertNotEqual(board.name.rawValue, "NSGeneralPboard")
    board.clearContents()
    defer { board.clearContents() }
    let defaultClipboard = Clipboard()
    defaultClipboard.copyInMaccy("isolated default copy")
    XCTAssertEqual(board.string(forType: .string), "isolated default copy")
    XCTAssertEqual(Clipboard.shared.string, "isolated default copy")
    XCTAssertNil(pasteboard.string(forType: .string))
  }

  @MainActor
  func testFieldEditorCopiesCutsAndPastesOnPrivatePasteboard() {
    guard AppDelegate.isTesting else {
      XCTFail("Clipboard tests must run with enable-testing")
      return
    }
    let board = Clipboard.applicationPasteboard
    XCTAssertNotEqual(board.name.rawValue, "NSGeneralPboard")
    board.clearContents()
    defer { board.clearContents() }
    let editor = TestingClipboardFieldEditor()
    editor.string = "private text"
    editor.setSelectedRange(NSRange(location: 0, length: 7))
    editor.copy(nil)
    XCTAssertEqual(board.string(forType: .string), "private")
    editor.cut(nil)
    XCTAssertEqual(editor.string, " text")
    editor.setSelectedRange(NSRange(location: 0, length: 0))
    editor.paste(nil)
    XCTAssertEqual(editor.string, "private text")
    XCTAssertNil(pasteboard.string(forType: .string))
  }

  func testImageConversionBudgetsRejectOversizedAndInvalidDimensions() {
    XCTAssertTrue(ClipboardImageImporter.allowsConversion(byteCount: 1_024, width: 4_000, height: 3_000))
    XCTAssertFalse(ClipboardImageImporter.allowsConversion(byteCount: 1_024, width: 100_000, height: 100_000))
    XCTAssertFalse(ClipboardImageImporter.allowsConversion(byteCount: 1_024, width: .infinity, height: 10))
    XCTAssertFalse(ClipboardImageImporter.allowsConversion(byteCount: 1_024, width: 10, height: 0))
    XCTAssertFalse(ClipboardImageImporter.allowsConversion(
      byteCount: ClipboardImageImporter.maximumInputBytes + 1, width: 1, height: 1
    ))
  }

  func testImageImporterPreservesOriginalWhenConversionFails() async {
    let data = Data("not a decodable TIFF".utf8)
    let content = ClipboardImportContent(
      type: NSPasteboard.PasteboardType.tiff.rawValue, data: data, convertToPNG: true
    )
    let result = await ClipboardImageImporter.shared.convert([content])
    XCTAssertEqual(result.first?.type, content.type)
    XCTAssertEqual(result.first?.data, data)
  }

  @MainActor
  func testOversizedImportPreservesOriginalWithoutSynchronousFallbackOrConversion() async throws {
    Defaults[.enabledPasteboardTypes] = [.tiff]
    clipboard = Clipboard(pasteboard: pasteboard, maximumQueuedImportBytes: 1)
    let original = try XCTUnwrap(image.tiffRepresentation)
    let recorded = expectation(description: "Oversized original is handled asynchronously")
    var didRecord = false
    clipboard.onNewCopyAsync({ item in
      didRecord = true
      XCTAssertEqual(item.contents.first(where: { $0.type == self.tiffType.rawValue })?.data, original)
      XCTAssertFalse(item.contents.contains(where: { $0.type == NSPasteboard.PasteboardType.png.rawValue }))
      recorded.fulfill()
    }, fallback: { _ in XCTFail("Oversized data must not use synchronous persistence") })
    pasteboard.clearContents()
    pasteboard.setData(original, forType: .tiff)
    clipboard.checkForChangesInPasteboard()
    XCTAssertFalse(didRecord)
    await fulfillment(of: [recorded], timeout: 2)
  }

  @MainActor
  func testImportCapacityPreservesCapturedBytesAndOrderBeforeResumingLatestCopy() async {
    Defaults[.enabledPasteboardTypes] = [.string]
    clipboard = Clipboard(pasteboard: pasteboard, maximumPendingImports: 2)
    let started = expectation(description: "First import is suspended")
    let finished = expectation(description: "Latest deferred copy is imported")
    var releaseFirst: CheckedContinuation<Void, Never>?
    var captured: [Data?] = []
    var observedChanges: [Int?] = []
    var hooks: [String?] = []
    clipboard.onNewCopy {
      hooks.append($0.text)
      if hooks.count == 3 { finished.fulfill() }
    }
    clipboard.onNewCopyAsync({ item in
      captured.append(item.contents.first(where: { $0.type == self.stringType.rawValue })?.data)
      observedChanges.append(item.sourceChangeCount)
      if captured.count == 1 {
        await withCheckedContinuation { releaseFirst = $0; started.fulfill() }
      }
    }, fallback: { _ in XCTFail("A full import queue must not use synchronous persistence") })
    let firstChange = captureImportText("first")
    let secondChange = captureImportText("second")
    _ = captureImportText("uncaptured intermediate")
    XCTAssertEqual(clipboard.changeCount, secondChange)
    await fulfillment(of: [started], timeout: 2)
    let latestChange = captureImportText("latest")
    XCTAssertEqual(clipboard.changeCount, secondChange)
    releaseFirst?.resume()
    await fulfillment(of: [finished], timeout: 2)
    XCTAssertEqual(captured, ["first", "second", "latest"].map { Data($0.utf8) })
    XCTAssertEqual(observedChanges, [firstChange, secondChange, latestChange])
    XCTAssertEqual(hooks, ["first", "second", "latest"])
  }

  @MainActor
  func testImportByteBackpressureDefersCaptureWithoutSynchronousFallback() async {
    Defaults[.enabledPasteboardTypes] = [.string]
    clipboard = Clipboard(pasteboard: pasteboard, maximumQueuedImportBytes: 4)
    let started = expectation(description: "Byte budget is occupied")
    let finished = expectation(description: "Deferred copy retains its bytes")
    var releaseFirst: CheckedContinuation<Void, Never>?
    var captured: [Data?] = []
    clipboard.onNewCopyAsync({ item in
      captured.append(item.contents.first(where: { $0.type == self.stringType.rawValue })?.data)
      if captured.count == 1 {
        await withCheckedContinuation { releaseFirst = $0; started.fulfill() }
      } else { finished.fulfill() }
    }, fallback: { _ in XCTFail("Byte backpressure must not use synchronous persistence") })
    let firstChange = captureImportText("1234")
    let latestChange = captureImportText("deferred original")
    XCTAssertEqual(clipboard.changeCount, firstChange)
    await fulfillment(of: [started], timeout: 2)
    releaseFirst?.resume()
    await fulfillment(of: [finished], timeout: 2)
    XCTAssertEqual(captured, ["1234", "deferred original"].map { Data($0.utf8) })
    XCTAssertEqual(clipboard.changeCount, latestChange)
  }

  @MainActor
  func testCancelledImportsDoNotPublishQueuedCopiesOrRecaptureDeferredChanges() async {
    Defaults[.enabledPasteboardTypes] = [.string]
    clipboard = Clipboard(pasteboard: pasteboard, maximumPendingImports: 2)
    let started = expectation(description: "First import is suspended")
    let returned = expectation(description: "Cancelled handler returns")
    let unexpected = expectation(description: "Cancelled imports cannot publish or resume capture")
    unexpected.isInverted = true
    var releaseFirst: CheckedContinuation<Void, Never>?
    var handled: [String?] = []
    clipboard.onNewCopy { _ in unexpected.fulfill() }
    clipboard.onNewCopyAsync({ item in
      handled.append(item.text)
      if handled.count > 1 { unexpected.fulfill(); return }
      await withCheckedContinuation { releaseFirst = $0; started.fulfill() }
      returned.fulfill()
    }, fallback: { _ in XCTFail("Cancelled imports must not use synchronous persistence") })
    _ = captureImportText("first")
    let lastCapturedChange = captureImportText("second")
    _ = captureImportText("uncaptured")
    await fulfillment(of: [started], timeout: 2)
    clipboard.cancelPendingImports()
    releaseFirst?.resume()
    await fulfillment(of: [returned, unexpected], timeout: 0.2)
    XCTAssertEqual(handled, ["first"])
    XCTAssertEqual(clipboard.changeCount, lastCapturedChange)
  }

  @MainActor
  func testNewImportAfterCancellationWaitsForOldWorkWithoutPublishingCancelledCopies() async {
    Defaults[.enabledPasteboardTypes] = [.string]
    clipboard = Clipboard(pasteboard: pasteboard, maximumPendingImports: 3)
    let started = expectation(description: "Old handler is suspended")
    let finished = expectation(description: "New generation publishes")
    var releaseFirst: CheckedContinuation<Void, Never>?
    var handled: [String?] = []
    var published: [String?] = []
    clipboard.onNewCopy { item in
      published.append(item.text)
      finished.fulfill()
    }
    clipboard.onNewCopyAsync({ item in
      handled.append(item.text)
      if handled.count == 1 {
        await withCheckedContinuation { releaseFirst = $0; started.fulfill() }
      }
    }, fallback: { _ in XCTFail("New generations must not use synchronous persistence") })
    _ = captureImportText("cancelled active")
    _ = captureImportText("cancelled queued")
    await fulfillment(of: [started], timeout: 2)
    clipboard.cancelPendingImports()
    _ = captureImportText("new generation")
    XCTAssertEqual(handled, ["cancelled active"])
    releaseFirst?.resume()
    await fulfillment(of: [finished], timeout: 2)
    XCTAssertEqual(handled, ["cancelled active", "new generation"])
    XCTAssertEqual(published, ["new generation"])
  }

  @MainActor
  private func captureImportText(_ text: String) -> Int {
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
    clipboard.checkForChangesInPasteboard()
    return pasteboard.changeCount
  }

  var clipboard: Clipboard!
  var pasteboard: NSPasteboard!
  let image = NSImage(named: "NSInfo")!
  let coloredString = NSAttributedString(string: "foo",
                                         attributes: [.foregroundColor: NSColor.red])

  let dynamicType = NSPasteboard.PasteboardType(rawValue: "dyn.ah62d4qmxhk4d425try1g44pdsm11g55gsu1e82xnqzv")
  let customType = NSPasteboard.PasteboardType(rawValue: "org.maccy.ConfidentialType")
  let fileURLType = NSPasteboard.PasteboardType.fileURL
  let htmlType = NSPasteboard.PasteboardType.html
  let rtfType = NSPasteboard.PasteboardType.rtf
  let stringType = NSPasteboard.PasteboardType.string
  let tiffType = NSPasteboard.PasteboardType.tiff
  let transientType = NSPasteboard.PasteboardType.transient
  let unknownType = NSPasteboard.PasteboardType(rawValue: "com.apple.AnnotationKit.AnnotationItem")

  let savedEnabledTypes = Defaults[.enabledPasteboardTypes]
  let savedIgnoreEvents = Defaults[.ignoreEvents]
  let savedIgnoreAllAppsExceptListed = Defaults[.ignoreAllAppsExceptListed]
  let savedIgnoredApps = Defaults[.ignoredApps]
  let savedIgnoredPasteboardTypes = Defaults[.ignoredPasteboardTypes]
  let savedPasteAsHashAlgorithms = Defaults[.pasteAsHashAlgorithms]
  let savedPasteByDefault = Defaults[.pasteByDefault]
  let savedIgnoreRegexp = Defaults[.ignoreRegexp]
  let savedRemoveFormattingByDefault = Defaults[.removeFormattingByDefault]

  override func setUp() {
    super.setUp()
    // Unit tests own dedicated pasteboards. The application's production
    // listener must not import unrelated system clipboard changes meanwhile.
    Clipboard.shared.stop()
    Clipboard.shared.clearHooks()
    pasteboard = NSPasteboard.withUniqueName()
    clipboard = Clipboard(pasteboard: pasteboard)
    Defaults[.ignoreAllAppsExceptListed] = false
    Defaults[.ignoreEvents] = false
  }

  override func tearDown() {
    super.tearDown()
    Defaults[.enabledPasteboardTypes] = savedEnabledTypes
    Defaults[.ignoreEvents] = savedIgnoreEvents
    Defaults[.ignoreOnlyNextEvent] = false
    Defaults[.ignoreAllAppsExceptListed] = savedIgnoreAllAppsExceptListed
    Defaults[.ignoredApps] = savedIgnoredApps
    Defaults[.ignoredPasteboardTypes] = savedIgnoredPasteboardTypes
    Defaults[.pasteAsHashAlgorithms] = savedPasteAsHashAlgorithms
    Defaults[.pasteByDefault] = savedPasteByDefault
    Defaults[.ignoreRegexp] = savedIgnoreRegexp
    Defaults[.removeFormattingByDefault] = savedRemoveFormattingByDefault
    clipboard.clearHooks()
    clipboard.stop()
    pasteboard.releaseGlobally()
    clipboard = nil
    pasteboard = nil
  }

  func testSelectionRespectsCopyOnlyModeAndExplicitPaste() {
    Defaults[.pasteByDefault] = false
    Defaults[.removeFormattingByDefault] = false
    XCTAssertEqual(HistoryItemAction.forSelection([]), .copy)
    XCTAssertEqual(HistoryItemAction.forSelection(.command), .copy)
    XCTAssertEqual(HistoryItemAction.forSelection(.option), .paste)
    XCTAssertEqual(HistoryItemAction.forSelection([.option, .shift]), .pasteWithoutFormatting)

    Defaults[.pasteByDefault] = true
    XCTAssertEqual(HistoryItemAction.forSelection([]), .paste)
    XCTAssertEqual(HistoryItemAction.forSelection(.option), .copy)
    Defaults[.removeFormattingByDefault] = true
    XCTAssertEqual(HistoryItemAction.forSelection([]), .pasteWithoutFormatting)
  }

  @MainActor
  func testInvalidIgnoreRegexpDoesNotDisableFollowingRules() {
    Defaults[.ignoreRegexp] = ["[", "^SECRET"]
    Defaults[.ignoredApps] = []
    Defaults[.enabledPasteboardTypes] = [.string]
    var recorded = false
    clipboard.onNewCopy { _ in recorded = true }
    pasteboard.clearContents()
    pasteboard.setString("SECRET value", forType: .string)
    clipboard.checkForChangesInPasteboard()
    XCTAssertFalse(recorded)

    pasteboard.clearContents()
    pasteboard.setString("ordinary value", forType: .string)
    clipboard.checkForChangesInPasteboard()
    XCTAssertTrue(recorded)
  }

  @MainActor
  func testIntentImageFilesPreserveBytesAndTypeWithoutTemporaryURLs() throws {
    let data = try XCTUnwrap(image.tiffRepresentation)
    let first = Get.imageFile(data)
    let second = Get.imageFile(data)
    XCTAssertNotEqual(first.filename, second.filename)
    for file in [first, second] {
      XCTAssertNil(file.fileURL)
      XCTAssertEqual(file.data, data)
      XCTAssertEqual(file.type, .tiff)
      XCTAssertEqual(file.filename, (file.filename as NSString).lastPathComponent)
      XCTAssertTrue(["tif", "tiff"].contains((file.filename as NSString).pathExtension))
    }

    if #available(macOS 15, *) {
      let encoded = try JSONEncoder().encode(first)
      let decoded = try JSONDecoder().decode(IntentFile.self, from: encoded)
      XCTAssertNil(decoded.fileURL)
      XCTAssertEqual(decoded.data, data)
      XCTAssertEqual(decoded.type, .tiff)
      XCTAssertEqual(decoded.filename, first.filename)
    }
  }

  func testIntentImageFilePreservesUnrecognizedBytesWithoutInventingAnImageType() {
    let bytes = Data([0, 1, 2, 3])
    let file = Get.imageFile(bytes)
    XCTAssertNil(file.fileURL)
    XCTAssertEqual(file.data, bytes)
    XCTAssertEqual(file.type, .data)
    XCTAssertTrue(file.filename.hasSuffix(".data"))
  }

  @MainActor
  func testGetIntentReturnsImageContentsSeparatelyFromOriginalFileURL() async throws {
    XCTAssertEqual(Get.authenticationPolicy, .requiresLocalDeviceAuthentication)
    let tiff = try XCTUnwrap(image.tiffRepresentation)
    let png = try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
    let item = HistoryItem(contents: [
      HistoryItemContent(type: NSPasteboard.PasteboardType.png.rawValue, value: png),
      HistoryItemContent(type: fileURLType.rawValue, value: url.dataRepresentation),
      HistoryItemContent(type: stringType.rawValue, value: Data("synthetic caption".utf8))
    ])
    let history = AppState.shared.history
    let savedItems = history.items
    defer { history.items = savedItems }
    history.items = [HistoryItemDecorator(item)]

    let intent = Get()
    intent.selected = false
    intent.number = 1
    let result = try await intent.perform()
    let entity = try XCTUnwrap(result.value)
    XCTAssertEqual(entity.file, url)
    XCTAssertEqual(entity.text, "synthetic caption")
    let file = try XCTUnwrap(entity.image)
    XCTAssertNil(file.fileURL)
    XCTAssertEqual(file.type, .png)
    XCTAssertTrue(file.filename.hasSuffix(".png"))
    XCTAssertEqual(file.data, png)
  }

  func testChangesListenerAndAddHooks() {
    let hookExpectation = expectation(description: "Hook is called")
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.string], owner: nil)
    pasteboard.setString("bar", forType: .string)
    waitForExpectations(timeout: 2)
  }

  func testIgnoreStringWithOnlySpaces() {
    let hookExpectation = expectation(description: "Hook is called")
    hookExpectation.isInverted = true
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.string], owner: nil)
    pasteboard.setString(" ", forType: .string)
    waitForExpectations(timeout: 2)
  }

  func testIgnoreStringWithOnlyNewlines() {
    let hookExpectation = expectation(description: "Hook is called")
    hookExpectation.isInverted = true
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.string], owner: nil)
    pasteboard.setString("\n", forType: .string)
    waitForExpectations(timeout: 2)
  }

  func testDoesNotIgnoreRTF() {
    let hookExpectation = expectation(description: "Hook is called")
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    let rtf = NSAttributedString(string: "foo").rtf(
      from: NSRange(0...2),
      documentAttributes: [:]
    )
    pasteboard.declareTypes([.rtf], owner: nil)
    pasteboard.setData(rtf, forType: .rtf)
    waitForExpectations(timeout: 2)
  }

  func testDoesNotIgnoreHTML() {
    let hookExpectation = expectation(description: "Hook is called")
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.html], owner: nil)
    pasteboard.setString("foo", forType: .html)
    waitForExpectations(timeout: 2)
  }

  func testPreservesOpaqueHTMLAlongsideEmptyPlainText() {
    let html = Data("<script>opaque</script><img src='https://example.invalid/image'>".utf8)
    let received = expectation(description: "Opaque HTML is retained")
    clipboard.onNewCopy { item in
      XCTAssertEqual(item.htmlData, html)
      XCTAssertEqual(item.previewableText, "")
      XCTAssertNil(item.forceInsertText)
      received.fulfill()
    }
    clipboard.start()
    pasteboard.declareTypes([.string, .html], owner: nil)
    pasteboard.setString("", forType: .string)
    pasteboard.setData(html, forType: .html)
    waitForExpectations(timeout: 2)
  }

  func testIgnoreEventsIsEnabled() {
    Defaults[.ignoreEvents] = true

    let hookExpectation = expectation(description: "Hook is called")
    hookExpectation.isInverted = true
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.string], owner: nil)
    pasteboard.setString("foo", forType: .string)
    waitForExpectations(timeout: 2)
  }

  func testIgnoreOnlyNextEventIsEnabled() {
    Defaults[.ignoreEvents] = true
    Defaults[.ignoreOnlyNextEvent] = true

    let hookExpectation = expectation(description: "Hook is called")
    hookExpectation.isInverted = true
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.string], owner: nil)
    pasteboard.setString("foo", forType: .string)
    waitForExpectations(timeout: 2)

    XCTAssertFalse(Defaults[.ignoreEvents])
    XCTAssertFalse(Defaults[.ignoreOnlyNextEvent])
  }

  @MainActor
  func testIgnoreApplication() {
    assertApplicationFiltering(allowListed: false)
  }

  @MainActor
  func testIgnoreAllApplicationsExcept() {
    assertApplicationFiltering(allowListed: true)
  }

  @MainActor
  private func assertApplicationFiltering(allowListed: Bool, file: StaticString = #filePath, line: UInt = #line) {
    let source = "org.maccy.tests.source"
    let isolatedPasteboard = NSPasteboard.withUniqueName()
    defer { isolatedPasteboard.releaseGlobally() }
    let isolatedClipboard = Clipboard(pasteboard: isolatedPasteboard, sourceAppBundleIdentifier: { source })
    defer { isolatedClipboard.clearHooks() }
    Defaults[.ignoreAllAppsExceptListed] = allowListed
    Defaults[.enabledPasteboardTypes] = [.string]
    Defaults[.ignoredPasteboardTypes] = []
    Defaults[.ignoreRegexp] = []

    var recorded: [HistoryItem] = []
    isolatedClipboard.onNewCopy { recorded.append($0) }
    for isListed in [true, false] {
      Defaults[.ignoredApps] = isListed ? [source] : ["org.maccy.tests.other"]
      let previousCount = recorded.count
      isolatedPasteboard.clearContents()
      isolatedPasteboard.setString("copy \(isListed)", forType: .string)
      isolatedClipboard.checkForChangesInPasteboard()
      let shouldRecord = allowListed == isListed
      XCTAssertEqual(recorded.count, previousCount + (shouldRecord ? 1 : 0), file: file, line: line)
      if shouldRecord {
        XCTAssertEqual(recorded.last?.application, source, file: file, line: line)
        XCTAssertEqual(recorded.last?.text, "copy \(isListed)", file: file, line: line)
      }
    }
  }

  func testIgnoreTransientTypes() {
    let hookExpectation = expectation(description: "Hook is called")
    hookExpectation.isInverted = true
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.string, transientType], owner: nil)
    pasteboard.setString("bar", forType: .string)
    waitForExpectations(timeout: 2)
  }

  func testIgnoreCustomTypes() {
    Defaults[.ignoredPasteboardTypes] = [customType.rawValue]

    let hookExpectation = expectation(description: "Hook is called")
    hookExpectation.isInverted = true
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.string, customType], owner: nil)
    pasteboard.setString("bar", forType: .string)
    waitForExpectations(timeout: 2)
  }

  func testIgnoreCopiesWithUnknownTypes() {
    let hookExpectation = expectation(description: "Hook is called")
    hookExpectation.isInverted = true
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([unknownType], owner: nil)
    pasteboard.setString(" ", forType: unknownType)
    waitForExpectations(timeout: 2)
  }

  @MainActor
  func testCopy() async {
    let imageData = image.tiffRepresentation!
    let contents = [
      HistoryItemContent(type: stringType.rawValue, value: "foo".data(using: .utf8)!),
      HistoryItemContent(type: tiffType.rawValue, value: imageData),
      HistoryItemContent(type: fileURLType.rawValue, value: "file://foo.bar".data(using: .utf8)!)
    ]
    let item = HistoryItem()
    Storage.shared.context.insert(item)
    item.contents = contents
    item.application = "com.foo.bar"
    let copied = await clipboard.copy(item)
    XCTAssertTrue(copied)
    XCTAssertEqual(pasteboard.string(forType: .string), "foo")
    // AppKit may also advertise or synthesize TIFF, but PNG must be directly available to consumers.
    XCTAssertTrue(pasteboard.types?.contains(.png) == true)
    XCTAssertNotNil(pasteboard.data(forType: .png).flatMap { NSImage(data: $0) })
    XCTAssertEqual(pasteboard.string(forType: .fileURL), "file://foo.bar")
    XCTAssertEqual(pasteboard.string(forType: .fromMaccy), "")
    XCTAssertEqual(pasteboard.string(forType: .source), "com.foo.bar")
  }

  @MainActor
  func testCopyFilesDoesNotCreateLeadingTextItem() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let urls = [directory.appendingPathComponent("first file.txt"), directory.appendingPathComponent("second.txt")]
    for url in urls { try Data().write(to: url) }
    let item = HistoryItem(contents: [
      HistoryItemContent(type: stringType.rawValue, value: Data("first file.txt\nsecond.txt".utf8))
    ] + urls.map { HistoryItemContent(type: fileURLType.rawValue, value: $0.dataRepresentation) })
    Storage.shared.context.insert(item)
    item.application = "com.apple.finder"

    for removeFormatting in [false, true] {
      let copied = await clipboard.copy(item, removeFormatting: removeFormatting)
      XCTAssertTrue(copied)

      let items = pasteboard.pasteboardItems ?? []
      XCTAssertEqual(items.count, urls.count)
      XCTAssertEqual(items.compactMap { $0.data(forType: .fileURL) }.compactMap {
        URL(dataRepresentation: $0, relativeTo: nil, isAbsolute: true)
      }, urls)
      XCTAssertTrue(items.allSatisfy { $0.types.contains(.fileURL) && $0.types.contains(.fromMaccy) })
      XCTAssertEqual(items.first?.string(forType: .string), "first file.txt\nsecond.txt")
      XCTAssertEqual(items.first?.string(forType: .source), "com.apple.finder")
      let restored = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
      XCTAssertEqual(restored as? [URL], urls)
    }
  }

  @MainActor
  func testCopyString() {
    clipboard.copyInMaccy("foo")
    XCTAssertEqual(pasteboard.string(forType: .string), "foo")
    XCTAssertEqual(pasteboard.string(forType: .source), NSPasteboard.PasteboardType.fromMaccy.rawValue)
  }

  @MainActor
  func testCopyWithoutFormatting() async {
    let contents = [
      HistoryItemContent(type: stringType.rawValue, value: "foo".data(using: .utf8)!),
      HistoryItemContent(type: fileURLType.rawValue, value: "file://foo.bar".data(using: .utf8)!),
      HistoryItemContent(type: rtfType.rawValue,
                         value: coloredString.rtf(from: NSRange(location: 0, length: coloredString.length),
                                                  documentAttributes: [:]))
    ]
    let item = HistoryItem()
    Storage.shared.context.insert(item)
    item.contents = contents
    item.application = "com.foo.bar"
    let copied = await clipboard.copy(item, removeFormatting: true)
    XCTAssertTrue(copied)
    XCTAssertEqual(pasteboard.string(forType: .string), "foo")
    XCTAssertEqual(pasteboard.string(forType: .fromMaccy), "")
    XCTAssertEqual(pasteboard.string(forType: .source), "com.foo.bar")
    XCTAssertEqual(pasteboard.string(forType: .fileURL), "file://foo.bar")
    XCTAssertNil(pasteboard.data(forType: .rtf))
  }

  @MainActor
  func testMissingAndEmptyHistoryPayloadsLeaveClipboardUnchanged() async {
    let missing = HistoryItemContent(type: stringType.rawValue)
    missing.storagePath = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    let empty = HistoryItemContent(type: stringType.rawValue, value: Data())
    let marker = HistoryItemContent(type: transientType.rawValue, value: Data())
    let entries = [[], [missing], [empty], [marker]]
    pasteboard.setString("keep this clipboard", forType: .string)
    let changeCount = pasteboard.changeCount

    for contents in entries {
      let item = HistoryItem(contents: contents)
      Storage.shared.context.insert(item)
      item.title = "An old preview is not a copyable payload"
      let original = await clipboard.copy(item)
      let selection = await clipboard.copyForSelection(item)
      let pasteAs = await clipboard.pasteAs(item, format: .plainText)
      XCTAssertFalse(original)
      XCTAssertFalse(selection)
      XCTAssertFalse(pasteAs)
      XCTAssertEqual(pasteboard.string(forType: .string), "keep this clipboard")
      XCTAssertEqual(pasteboard.changeCount, changeCount)
    }
  }

  @MainActor
  func testPartialHistoryReadDoesNotPublishRemainingRepresentation() async {
    let lostRTF = HistoryItemContent(type: rtfType.rawValue)
    lostRTF.storagePath = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    let item = historyItem(contents: [
      HistoryItemContent(type: stringType.rawValue, value: Data("Some stored text".utf8)),
      lostRTF
    ])
    pasteboard.setString("keep this clipboard", forType: .string)
    let changeCount = pasteboard.changeCount

    let original = await clipboard.copy(item)
    let selection = await clipboard.copyForSelection(item)
    let pasteAs = await clipboard.pasteAs(item, format: .withoutMetadata)
    XCTAssertFalse(original)
    XCTAssertFalse(selection)
    XCTAssertFalse(pasteAs)
    XCTAssertEqual(pasteboard.string(forType: .string), "keep this clipboard")
    XCTAssertEqual(pasteboard.changeCount, changeCount)

    // Explicitly dropping rich formatting does not depend on the omitted RTF.
    let plain = await clipboard.copy(item, removeFormatting: true)
    XCTAssertTrue(plain)
    XCTAssertEqual(pasteboard.string(forType: .string), "Some stored text")
  }

  @MainActor
  func testEmptyPlainTextAlongsideOpaqueHTMLCanBeCopied() async {
    let html = Data("<b>rich content</b>".utf8)
    let item = historyItem(contents: [
      HistoryItemContent(type: stringType.rawValue, value: Data()),
      HistoryItemContent(type: NSPasteboard.PasteboardType.html.rawValue, value: html)
    ])
    let copied = await clipboard.copyForSelection(item)
    XCTAssertTrue(copied)
    XCTAssertEqual(pasteboard.data(forType: .html), html)
    XCTAssertEqual(pasteboard.string(forType: .string), "")
    let changeCount = pasteboard.changeCount
    let unformatted = await clipboard.copy(item, removeFormatting: true)
    XCTAssertFalse(unformatted)
    XCTAssertEqual(pasteboard.changeCount, changeCount)
  }

  @MainActor
  func testEmptyMetadataMarkerDoesNotBlockValidCopy() async {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("file with spaces.txt")
    let item = historyItem(contents: [
      HistoryItemContent(type: fileURLType.rawValue, value: url.dataRepresentation),
      HistoryItemContent(type: NSPasteboard.PasteboardType.universalClipboard.rawValue, value: Data())
    ])
    let copied = await clipboard.copy(item)
    XCTAssertTrue(copied)
    XCTAssertEqual(pasteboard.data(forType: .fileURL), url.dataRepresentation)
    XCTAssertEqual(pasteboard.data(forType: .universalClipboard), Data())
  }

  @MainActor
  func testFileBackedImageCopyAndPasteAsUseWorkerAndPreserveFormats() async throws {
    let tiff = try XCTUnwrap(image.tiffRepresentation)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try tiff.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let worker = ClipboardSelectionWorker { path in
      XCTAssertFalse(Thread.isMainThread)
      return HistoryContentFileStore.read(from: path)
    }
    let local = Clipboard(pasteboard: pasteboard, selectionWorker: worker)
    defer { local.stop() }
    let fileBacked = HistoryItemContent(type: tiffType.rawValue)
    fileBacked.storagePath = url.path
    let item = historyItem(contents: [fileBacked])

    let copied = await local.copyForSelection(item)
    XCTAssertTrue(copied)
    XCTAssertNotNil(pasteboard.data(forType: .png).flatMap { NSImage(data: $0) })
    let pastedAs = await local.pasteAs(item, format: .jpeg)
    XCTAssertTrue(pastedAs)
    XCTAssertNotNil(pasteboard.data(forType: .jpeg).flatMap { NSImage(data: $0) })
    let copiedAs = await local.copyAs(item, format: .png)
    XCTAssertTrue(copiedAs)
    XCTAssertNotNil(pasteboard.data(forType: .png).flatMap { NSImage(data: $0) })
  }

  @MainActor
  func testSlowImageCopyDoesNotOverwriteExternalClipboardChange() async {
    let started = expectation(description: "Read began")
    let gate = DispatchSemaphore(value: 0)
    let bytes = image.tiffRepresentation!
    let worker = ClipboardSelectionWorker { _ in
      started.fulfill()
      gate.wait()
      return bytes
    }
    let local = Clipboard(pasteboard: pasteboard, selectionWorker: worker)
    defer { gate.signal(); local.stop() }
    let fileBacked = HistoryItemContent(type: tiffType.rawValue)
    fileBacked.storagePath = "test read controlled by the selection worker"
    let item = HistoryItem(contents: [fileBacked])
    Storage.shared.context.insert(item)
    let copy = Task { await local.copyAs(item, format: .png) }
    await fulfillment(of: [started], timeout: 2)

    pasteboard.clearContents()
    pasteboard.setString("external copy", forType: .string)
    let changeCount = pasteboard.changeCount
    gate.signal()
    let copied = await copy.value
    XCTAssertFalse(copied)
    XCTAssertEqual(pasteboard.string(forType: .string), "external copy")
    XCTAssertEqual(pasteboard.changeCount, changeCount)
  }

  @MainActor
  func testPasteAsFormatsOnlyContainRepresentationsAvailableForText() {
    let item = historyItem(
      contents: [
        HistoryItemContent(type: stringType.rawValue, value: Data("foo".utf8))
      ]
    )
    Defaults[.pasteAsHashAlgorithms] = [.sha256]

    let formats = Set(clipboard.availablePasteAsFormats(for: item))

    XCTAssertTrue(formats.contains(.plainText))
    XCTAssertTrue(formats.contains(.html))
    XCTAssertTrue(formats.contains(.rtf))
    XCTAssertTrue(formats.contains(.base64))
    XCTAssertTrue(formats.contains(.hash(.sha256)))
    XCTAssertTrue(formats.contains(.qrCode))
    XCTAssertFalse(formats.contains(.png))
    XCTAssertFalse(formats.contains(.jpeg))
    XCTAssertFalse(formats.contains(.webp))
    XCTAssertFalse(formats.contains(.base64URI))
    XCTAssertFalse(formats.contains(.hash(.md5)))
  }

  @MainActor
  func testBase64SelectionDefaultsToImageAndExplicitTextPreservesOriginal() async throws {
    let bytes = try XCTUnwrap(NSImage(named: "StatusBarMenuImage")?.tiffRepresentation)
    XCTAssertLessThan(bytes.count, 8 * 1_024 * 1_024)
    let text = "data:image/tiff;base64," + bytes.base64EncodedString()
    let content = HistoryItemContent(type: stringType.rawValue, value: Data(text.utf8))
    let item = historyItem(contents: [content])
    XCTAssertFalse(item.hasImageRepresentation)
    let copied = await clipboard.copyForSelection(item)
    XCTAssertTrue(copied)
    XCTAssertNotNil(pasteboard.data(forType: .png).flatMap { NSImage(data: $0) })
    XCTAssertNil(pasteboard.string(forType: .string), "Targets must not prefer base64 text over the image")
    XCTAssertEqual(content.data, Data(text.utf8))
    let pastedAsText = await clipboard.pasteAs(item, format: .plainText)
    XCTAssertTrue(pastedAsText)
    XCTAssertEqual(pasteboard.string(forType: .string), text)
    XCTAssertNil(pasteboard.data(forType: .png))
    await clipboard.copy(item)
    XCTAssertEqual(pasteboard.string(forType: .string), text, "Copy Original must remain lossless")
  }

  @MainActor
  func testBase64ImageConversionsAndMenuFormats() async throws {
    let bytes = try XCTUnwrap(NSImage(named: "StatusBarMenuImage")?.tiffRepresentation)
    XCTAssertLessThan(bytes.count, 8 * 1_024 * 1_024)
    let item = historyItem(contents: [HistoryItemContent(type: stringType.rawValue,
                                                        value: bytes.base64EncodedData())])
    let formats = clipboard.availablePasteAsFormats(for: item, base64Image: true)
    XCTAssertTrue(formats.contains(.png))
    XCTAssertTrue(formats.contains(.jpeg))
    XCTAssertTrue(formats.contains(.base64URI))
    XCTAssertTrue(formats.contains(.plainText))
    XCTAssertEqual(formats.contains(.webp), Base64ImageConversion.supportsWebP)
    XCTAssertTrue(formats.filter(\.usesImageRepresentation).contains(.withoutMetadata))
    for format in [PasteAsFormat.png, .jpeg, .withoutMetadata, .base64URI] {
      let copied = await clipboard.copyBase64Image(item, format: format)
      XCTAssertTrue(copied, format.title)
      switch format {
      case .jpeg: XCTAssertNotNil(pasteboard.data(forType: .jpeg))
      case .base64URI: XCTAssertTrue(pasteboard.string(forType: .string)?.hasPrefix("data:image/tiff;base64,") == true)
      default: XCTAssertNotNil(pasteboard.data(forType: .png))
      }
    }
  }

  @MainActor
  func testInvalidBase64SelectionFallsBackButExplicitImageDoesNotOverwriteClipboard() async {
    let text = "data:image/svg+xml;base64," + Data("<svg/>".utf8).base64EncodedString()
    let item = historyItem(contents: [HistoryItemContent(type: stringType.rawValue, value: Data(text.utf8))])
    let selected = await clipboard.copyForSelection(item)
    XCTAssertTrue(selected)
    XCTAssertEqual(pasteboard.string(forType: .string), text)
    let previous = pasteboard.changeCount
    let converted = await clipboard.copyBase64Image(item, format: .png)
    XCTAssertFalse(converted)
    XCTAssertEqual(pasteboard.changeCount, previous)
  }

  @MainActor
  func testSlowBase64ConversionCannotOverwriteNewerClipboard() async {
    let started = expectation(description: "Conversion started")
    let released = expectation(description: "Conversion released")
    let gate = DispatchSemaphore(value: 0)
    let service = Base64ImageConversion { _, _ in
      started.fulfill()
      gate.wait()
      released.fulfill()
      return .value(.png, Data([1, 2, 3]))
    }
    let local = Clipboard(pasteboard: pasteboard, base64ImageConversion: service)
    defer { local.stop(); gate.signal() }
    let item = historyItem(contents: [HistoryItemContent(type: stringType.rawValue, value: Data("candidate".utf8))])
    let task = Task { await local.copyForSelection(item) }
    await fulfillment(of: [started], timeout: 2)
    let newer = historyItem(contents: [HistoryItemContent(type: stringType.rawValue, value: Data("newer".utf8))])
    await local.copy(newer)
    gate.signal()
    let result = await task.value
    XCTAssertFalse(result)
    XCTAssertEqual(pasteboard.string(forType: .string), "newer")
    XCTAssertNil(pasteboard.data(forType: .png))
    await fulfillment(of: [released], timeout: 2)
  }

  @MainActor
  func testCancelledSelectionDoesNotChangeClipboard() async {
    let item = historyItem(contents: [HistoryItemContent(type: stringType.rawValue, value: Data("unchanged".utf8))])
    let count = pasteboard.changeCount
    let task = Task { await clipboard.copyForSelection(item) }
    task.cancel()
    let result = await task.value
    XCTAssertFalse(result)
    XCTAssertEqual(pasteboard.changeCount, count)
  }

  @MainActor
  func testPasteAsFormatsOnlyContainRepresentationsAvailableForImage() {
    let item = historyItem(
      contents: [
        HistoryItemContent(type: tiffType.rawValue, value: image.tiffRepresentation!)
      ]
    )
    Defaults[.pasteAsHashAlgorithms] = [.sha256]

    let formats = Set(clipboard.availablePasteAsFormats(for: item))

    XCTAssertTrue(formats.contains(.png))
    XCTAssertTrue(formats.contains(.jpeg))
    XCTAssertEqual(formats.contains(.webp), Base64ImageConversion.supportsWebP)
    XCTAssertTrue(formats.contains(.base64URI))
    XCTAssertTrue(formats.contains(.hash(.sha256)))
    XCTAssertFalse(formats.contains(.plainText))
    XCTAssertFalse(formats.contains(.html))
    XCTAssertFalse(formats.contains(.rtf))
    XCTAssertFalse(formats.contains(.base64))
    XCTAssertFalse(formats.contains(.qrCode))
  }

  @MainActor
  func testPasteAsTextConversions() async {
    let item = historyItem(
      contents: [
        HistoryItemContent(type: stringType.rawValue, value: Data("foo".utf8))
      ]
    )
    Defaults[.pasteByDefault] = false
    Defaults[.pasteAsHashAlgorithms] = [.sha256]

    await clipboard.pasteAs(item, format: .base64)
    XCTAssertEqual(pasteboard.string(forType: .string), "Zm9v")

    await clipboard.pasteAs(item, format: .hash(.sha256))
    XCTAssertEqual(
      pasteboard.string(forType: .string),
      "2c26b46b68ffc68ff99b453c1d30413413422d706483bfa0f98a5e886266e7ae"
    )

    await clipboard.pasteAs(item, format: .qrCode)
    let qrImage = pasteboard.data(forType: .png).flatMap { NSImage(data: $0) }
    XCTAssertNotNil(qrImage)
  }

  @MainActor
  func testPasteAsHTMLPreservesOpaqueBytesAndRTFUsesPlainText() async {
    let html = Data("<b>Never import this HTML</b>".utf8)
    let item = historyItem(contents: [
      HistoryItemContent(type: htmlType.rawValue, value: html),
      HistoryItemContent(type: stringType.rawValue, value: Data("Plain fallback".utf8))
    ])
    Defaults[.pasteByDefault] = false
    await clipboard.pasteAs(item, format: .html)
    XCTAssertEqual(pasteboard.data(forType: .html), html)
    await clipboard.pasteAs(item, format: .rtf)
    let rtf = pasteboard.data(forType: .rtf).flatMap {
      NSAttributedString(rtf: $0, documentAttributes: nil)
    }
    XCTAssertEqual(rtf?.string, "Plain fallback")
  }

  @MainActor
  func testPasteAsImageBase64URI() async {
    let item = historyItem(
      contents: [
        HistoryItemContent(type: tiffType.rawValue, value: image.tiffRepresentation!)
      ]
    )
    Defaults[.pasteByDefault] = false

    await clipboard.pasteAs(item, format: .base64URI)

    let value = pasteboard.string(forType: .string)
    XCTAssertTrue(value?.hasPrefix("data:image/tiff;base64,") == true)
  }

  func testHandlesItemsWithoutData() {
    let hookExpectation = expectation(description: "Hook is called")
    pasteboard.clearContents()
    clipboard.onNewCopy({ (_: HistoryItem) in
      hookExpectation.fulfill()
    })
    clipboard.start()
    pasteboard.declareTypes([.fileURL, .string], owner: nil)
    // fileURL is left without data
    pasteboard.setString("bar", forType: .string)
    waitForExpectations(timeout: 2)
  }

  @MainActor
  private func historyItem(contents: [HistoryItemContent]) -> HistoryItem {
    let item = HistoryItem(contents: contents)
    Storage.shared.context.insert(item)
    item.title = item.generateTitle()
    return item
  }

  func testMergesMultipleItems() {
    let hookExpectation = expectation(description: "Hook is called")
    clipboard.onNewCopy({ (item: HistoryItem) in
      XCTAssertEqual(
        Set(item.contents.map({ $0.type })),
        Set([NSPasteboard.PasteboardType.png.rawValue, self.stringType.rawValue])
      )
      hookExpectation.fulfill()
    })

    let item1 = NSPasteboardItem()
    item1.setString("foo", forType: .string)
    let item2 = NSPasteboardItem()
    item2.setData(image.tiffRepresentation!, forType: .tiff)

    clipboard.start()
    pasteboard.clearContents()
    pasteboard.writeObjects([item1, item2])

    waitForExpectations(timeout: 2)
  }

  func testConvertsUniversalClipboardTIFFFileToPNG() {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("tiff")
    try! image.tiffRepresentation!.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }

    let hookExpectation = expectation(description: "Hook is called")
    clipboard.onNewCopy({ item in
      XCTAssertTrue(item.hasImage)
      XCTAssertNotNil(item.contents.first(where: { $0.type == NSPasteboard.PasteboardType.png.rawValue })?.data)
      XCTAssertFalse(item.contents.contains(where: { $0.type == self.fileURLType.rawValue }))
      hookExpectation.fulfill()
    })

    let item = NSPasteboardItem()
    item.setData(url.dataRepresentation, forType: .fileURL)
    item.setString("", forType: .universalClipboard)

    clipboard.start()
    pasteboard.clearContents()
    pasteboard.writeObjects([item])

    waitForExpectations(timeout: 2)
  }

  func testPersistsUniversalClipboardJPEGInsteadOfTemporaryURL() {
    let fixtureURL = Bundle(for: type(of: self)).url(forResource: "guy", withExtension: "jpeg")!
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("jpeg")
    try! Data(contentsOf: fixtureURL).write(to: url)

    let hookExpectation = expectation(description: "Hook is called")
    clipboard.onNewCopy({ item in
      try? FileManager.default.removeItem(at: url)
      XCTAssertTrue(item.hasImage)
      XCTAssertNotNil(item.imageData)
      XCTAssertNotNil(item.contents.first(where: { $0.type == NSPasteboard.PasteboardType.png.rawValue })?.data)
      XCTAssertFalse(item.contents.contains(where: { $0.type == self.fileURLType.rawValue }))
      hookExpectation.fulfill()
    })

    let item = NSPasteboardItem()
    item.setData(url.dataRepresentation, forType: .fileURL)
    item.setString("", forType: .universalClipboard)

    clipboard.start()
    pasteboard.clearContents()
    pasteboard.writeObjects([item])

    waitForExpectations(timeout: 2)
    try? FileManager.default.removeItem(at: url)
  }

  func testRemovesDisabledTypes() {
    Defaults[.enabledPasteboardTypes] = [.fileURL]

    let hookExpectation = expectation(description: "Hook is called")
    clipboard.onNewCopy({ (item: HistoryItem) in
      XCTAssertEqual(item.contents.map({ $0.type }), [self.fileURLType.rawValue])
      hookExpectation.fulfill()
    })

    let item = NSPasteboardItem()
    item.setString("foo", forType: .string)
    item.setData(image.tiffRepresentation!, forType: .tiff)
    item.setData("file://foo.bar".data(using: .utf8)!, forType: .fileURL)

    clipboard.start()
    pasteboard.clearContents()
    pasteboard.writeObjects([item])

    waitForExpectations(timeout: 2)
  }

  func testRemovesDynamicTypes() {
    let hookExpectation = expectation(description: "Hook is called")
    clipboard.onNewCopy({ (item: HistoryItem) in
      XCTAssertEqual(item.contents.map({ $0.type }), [self.stringType.rawValue])
      hookExpectation.fulfill()
    })

    let item = NSPasteboardItem()
    item.setString("foo", forType: .string)
    item.setData("".data(using: .utf8)!, forType: dynamicType)

    clipboard.start()
    pasteboard.clearContents()
    pasteboard.writeObjects([item])

    waitForExpectations(timeout: 2)
  }
}
// swiftlint:enable type_body_length
