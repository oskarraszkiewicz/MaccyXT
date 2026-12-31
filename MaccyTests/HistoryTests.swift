import XCTest
import Defaults
import SwiftData
import AppKit
import KeyboardShortcuts
@testable import Maccy

@MainActor
class HistoryTests: XCTestCase { // swiftlint:disable:this type_body_length
  func testTextTransformationAddsSeparateEntryAndDoesNotChangeClipboardOrOriginal() async throws {
    let original = history.add(historyItem("hello 👋\n"))
    let board = Clipboard.applicationPasteboard
    board.clearContents()
    board.setString("private synthetic clipboard sentinel", forType: .string)
    defer { board.clearContents() }
    let command = ScriptCommand(name: "Uppercase", executable: "/usr/bin/tr",
                                arguments: ["[:lower:]", "[:upper:]"], isTextTransformer: true)
    let result = try await TextTransformer.apply(command, to: original.item, in: history)
    XCTAssertEqual(result.item.text, "HELLO 👋\n")
    XCTAssertEqual(original.item.text, "hello 👋\n")
    XCTAssertFalse(original.item.isDeleted)
    XCTAssertTrue(history.all.contains { $0 === original })
    XCTAssertEqual(history.all.count, 2)
    XCTAssertEqual(board.string(forType: .string), "private synthetic clipboard sentinel")
    try assertStorageCounts(items: 2, contents: 2)
  }

  func testIdenticalTransformationDoesNotMergeOrReplaceOriginal() async throws {
    let original = history.add(historyItem("same text"))
    let result = try await TextTransformer.apply(
      ScriptCommand(name: "Identity", executable: "/bin/cat", isTextTransformer: true),
      to: original.item, in: history
    )
    XCTAssertFalse(result.item === original.item)
    XCTAssertEqual(result.item.text, original.item.text)
    XCTAssertEqual(original.item.numberOfCopies, 1)
    XCTAssertFalse(original.item.isDeleted)
    try assertStorageCounts(items: 2, contents: 2)
  }

  func testTransformationProtectsSourceAndResultAtHistoryLimit() async throws {
    Defaults[.size] = 2
    let original = history.add(historyItem("oldest source"))
    let other = history.add(historyItem("other entry"))
    let result = try await history.addTransformedText("result", preserving: original.item)
    XCTAssertEqual(Set(history.all.map { $0.item.text }), Set(["oldest source", "result"]))
    XCTAssertFalse(original.item.isDeleted)
    XCTAssertFalse(result.item.isDeleted)
    XCTAssertTrue(other.item.isDeleted || !history.all.contains { $0 === other })
    try await history.load()
    XCTAssertEqual(Set(history.all.map { $0.item.text }), Set(["oldest source", "result"]))
    try assertStorageCounts(items: 2, contents: 2)
  }

  func testTransformationFailureAndInsufficientCapacityLeaveOriginalUntouched() async throws {
    let original = history.add(historyItem("original"))
    let failure = ScriptCommand(name: "Fail", executable: "/bin/sh",
                                arguments: ["-c", "printf partial; exit 1"], isTextTransformer: true)
    do {
      _ = try await TextTransformer.apply(failure, to: original.item, in: history)
      XCTFail("Failed scripts must not add partial history")
    } catch {}
    XCTAssertEqual(history.all.count, 1)
    XCTAssertEqual(original.item.text, "original")
    Defaults[.size] = 1
    do {
      _ = try await history.addTransformedText("result", preserving: original.item)
      XCTFail("Both entries must fit the configured retention limit")
    } catch { XCTAssertTrue(error is TextTransformer.Failure) }
    XCTAssertEqual(history.all.count, 1)
    XCTAssertFalse(original.item.isDeleted)
    try assertStorageCounts(items: 1, contents: 1)
  }

  func testRemovingSourceWhileTransformerRunsRejectsLateOutput() async throws {
    let original = history.add(historyItem("original"))
    let command = ScriptCommand(name: "Delayed", executable: "/bin/sh",
                                arguments: ["-c", "/bin/sleep 0.2; /bin/cat"], isTextTransformer: true)
    let task = Task { try await TextTransformer.apply(command, to: original.item, in: history) }
    try await Task.sleep(for: .milliseconds(40))
    history.clearAll()
    do { _ = try await task.value; XCTFail("Removed source must not reappear as transformed output") }
    catch { XCTAssertTrue(error is TextTransformer.Failure) }
    XCTAssertTrue(history.all.isEmpty)
    try assertStorageCounts(items: 0, contents: 0)
  }

  func testEditingSourceWhileTransformerRunsRejectsLateOutput() async throws {
    let original = history.add(historyItem("original"))
    let command = ScriptCommand(name: "Delayed", executable: "/bin/sh",
                                arguments: ["-c", "/bin/sleep 0.2; /bin/cat"], isTextTransformer: true)
    let task = Task { try await TextTransformer.apply(command, to: original.item, in: history) }
    try await Task.sleep(for: .milliseconds(40))
    original.item.contents.first?.replaceData(Data("edited".utf8))
    do { _ = try await task.value; XCTFail("Edited source must reject stale transformed output") }
    catch { XCTAssertTrue(error is TextTransformer.Failure) }
    XCTAssertEqual(history.all.count, 1)
    XCTAssertEqual(original.item.text, "edited")
    XCTAssertFalse(original.item.isDeleted)
  }

  func testSyntheticPopupHistoryPreparation() async throws {
    Defaults[.size] = 1_000
    for index in 0..<1_000 {
      _ = historyItem("synthetic row \(index) " + String(repeating: "sample ", count: 500))
    }
    try Storage.shared.saveChanges()
    try await history.load()
    let clock = ContinuousClock()
    let start = clock.now
    try await history.loadIfNeeded()
    let elapsed = start.duration(to: clock.now)
    XCTAssertEqual(history.all.count, 1_000)
    print("Synthetic popup history preparation (1000 rows): \(elapsed)")
  }

  func testPopupLoadsShareInitialWork() async throws {
    let fresh = History(observePreferences: false)
    let item = historyItem("initial row")
    async let first: Void = fresh.loadIfNeeded()
    async let second: Void = fresh.loadIfNeeded()
    _ = try await (first, second)
    XCTAssertEqual(fresh.loadGeneration, 1)
    XCTAssertEqual(fresh.all.map(\.item), [item])
  }

  func testDetachingViewDoesNotCancelSharedInitialLoad() async throws {
    Defaults[.size] = 200
    for index in 0..<200 { _ = historyItem("initial row \(index)") }
    let fresh = History(observePreferences: false)
    let detached = Task { try await fresh.loadIfNeeded() }
    while fresh.loadGeneration == 0 { await Task.yield() }
    detached.cancel()
    try await fresh.loadIfNeeded()
    do {
      try await detached.value
      XCTFail("Detached caller should remain cancelled")
    } catch { XCTAssertTrue(error is CancellationError) }
    XCTAssertEqual(fresh.loadGeneration, 1)
    XCTAssertEqual(fresh.all.count, 200)
  }

  func testCancelledInitialRefreshCanBeRetried() async throws {
    let fresh = History(observePreferences: false)
    let item = historyItem("retry row")
    let cancelled = Task { try await fresh.load() }
    cancelled.cancel()
    do {
      try await cancelled.value
      XCTFail("Cancelled refresh should not report readiness")
    } catch { XCTAssertTrue(error is CancellationError) }
    try await fresh.loadIfNeeded()
    XCTAssertEqual(fresh.loadGeneration, 2)
    XCTAssertEqual(fresh.all.map(\.item), [item])
  }

  func testReopeningUsesLiveRowsButExplicitRefreshStillLoadsStorage() async throws {
    let fresh = History(observePreferences: false)
    let first = historyItem("first row")
    try await fresh.loadIfNeeded()
    let original = try XCTUnwrap(fresh.all.first)
    let second = historyItem("external row")
    try await fresh.loadIfNeeded()
    XCTAssertEqual(fresh.loadGeneration, 1)
    XCTAssertEqual(fresh.all.map(\.item), [first])
    XCTAssertTrue(fresh.all.first === original)
    try await fresh.load()
    XCTAssertEqual(fresh.loadGeneration, 2)
    XCTAssertEqual(Set(fresh.all.map(\.item)), Set([first, second]))
    XCTAssertTrue(fresh.all.contains { $0 === original })
    let imported = fresh.add(historyItem("live import"))
    try await fresh.loadIfNeeded()
    XCTAssertTrue(fresh.all.contains { $0 === imported })
    XCTAssertEqual(fresh.loadGeneration, 2)
  }

  func testPickersDoNotPrepareUnusedQuickSearchResults() {
    let state = AppState.shared
    defer { state.popup.reset() }
    state.quickSearchOnlyMode = true
    for characterMode in [true, false] {
      state.characterPickerMode = characterMode
      state.colorPickerMode = !characterMode
      state.quickSearch.results = [QuickSearchResult(
        category: .calculation, title: "unused", subtitle: "", icon: nil, action: .copy("unused")
      )]
      for query in ["", "test query"] {
        state.quickSearch.update(query: query)
        XCTAssertTrue(state.quickSearch.results.isEmpty)
        XCTAssertNil(state.quickSearch.selectedResultIndex)
      }
    }
  }

  func testReloadDoesNotPruneUncommittedRecordsBelowLimit() async throws {
    let item = historyItem("pending record")
    try await history.load()
    XCTAssertNotNil(item.modelContext)
    XCTAssertEqual(history.all.count, 1)
    XCTAssertEqual(history.all.first?.item, item)
  }

  func testPreparedImportPersistsAndMergesWithoutLosingRichRepresentations() async throws {
    let first = historyItem("prepared duplicate")
    first.contents.append(HistoryItemContent(type: NSPasteboard.PasteboardType.html.rawValue,
                                           value: Data("<b>prepared duplicate</b>".utf8)))
    let decorated = try await history.addPrepared(first)
    XCTAssertNotNil(decorated)
    XCTAssertTrue(first.contents.allSatisfy { $0.value == nil && $0.digest != nil && $0.storagePath != nil })
    XCTAssertNil(first.indexedText)
    let indexPath = try XCTUnwrap(first.indexedTextPath)
    XCTAssertEqual(HistoryContentFileStore.read(from: indexPath), Data("prepared duplicate".utf8))
    let second = historyItem("prepared duplicate")
    let merged = try await history.addPrepared(second)
    XCTAssertEqual(history.all.count, 1)
    XCTAssertEqual(merged?.item.numberOfCopies, 2)
    XCTAssertEqual(merged?.item.contents.count, 2)
    XCTAssertEqual(merged?.item.indexedTextKey, merged?.item.payloadKey)
    XCTAssertEqual(merged?.item.indexedTextPath, indexPath)
    XCTAssertTrue(FileManager.default.fileExists(atPath: indexPath))
    history.delete(merged)
    XCTAssertFalse(FileManager.default.fileExists(atPath: indexPath))
  }

  func testLateIndexPreparationKeepsFirstCommittedFileForSamePayload() async throws {
    let item = history.add(historyItem("overlapping indexing")).item
    let key = try XCTUnwrap(item.payloadKey)
    let snapshot = HistorySearchSnapshot(item: item)
    let worker = HistorySearchWorker()
    let earlier = try await worker.prepareTextFile(for: snapshot)
    let later = try await worker.prepareTextFile(for: snapshot)
    // Both workers saw an unindexed item, but the second result arrived first.
    let winner = try XCTUnwrap(later)
    let stale = try XCTUnwrap(earlier)
    try history.attachPreparedSearchText(winner, to: item, forKey: key)
    try Storage.shared.saveChanges()
    try history.attachPreparedSearchText(stale, to: item, forKey: key)
    try Storage.shared.saveChanges()

    let path = try XCTUnwrap(winner.path)
    XCTAssertEqual(item.indexedTextPath, path)
    XCTAssertEqual(HistoryContentFileStore.read(from: path), Data("overlapping indexing".utf8))
    XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(stale.path)))
  }

  func testLegacySearchTextMovesToDiskAndSurvivesMissingOriginalAndCleanup() async throws {
    let text = String(repeating: "Zażółć 👩🏽‍💻 ", count: 1_000) + "migration needle"
    let row = history.add(historyItem(text))
    row.item.indexedText = text
    row.item.indexedTextKey = row.item.payloadKey
    let originalPath = try XCTUnwrap(row.item.contents.first?.storagePath)
    try FileManager.default.removeItem(atPath: originalPath)
    try Storage.shared.saveChanges()
    try await history.load()
    XCTAssertNil(row.item.indexedText)
    let path = try XCTUnwrap(row.item.indexedTextPath)
    XCTAssertEqual(HistoryContentFileStore.read(from: path), Data(text.utf8))
    _ = try Storage.shared.cleanupOrphanedContents()
    HistoryContentFileStore.scheduleRemoval(at: path)
    try Storage.shared.saveChanges()
    XCTAssertTrue(FileManager.default.fileExists(atPath: path), "Live index references protect the file")
    let snapshot = HistorySearchSnapshot(row)
    XCTAssertNil(snapshot.preparedText)
    let found = await HistorySearchWorker().search("migration needle", mode: .exact, within: [snapshot])
    XCTAssertEqual(found.map(\.id), [row.id])
  }

  func testSearchIndexFileSurvivesFailedCommitAndRollback() async throws {
    let result = try await history.addPrepared(historyItem("original indexed text"))
    let row = try XCTUnwrap(result)
    let path = try XCTUnwrap(row.item.indexedTextPath)
    row.item.indexedTextPath = nil
    HistoryContentFileStore.scheduleRemoval(at: path)
    XCTAssertThrowsError(try Storage.shared.saveChanges { _ in
      throw NSError(domain: "SyntheticCommitFailure", code: 1)
    })
    XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    Storage.shared.context.rollback()
    XCTAssertEqual(row.item.indexedTextPath, path)
    try Storage.shared.saveChanges()
    XCTAssertTrue(FileManager.default.fileExists(atPath: path))
  }

  func testEditingIndexedTextReplacesAndRetiresOnlyTheOldIndex() async throws {
    let result = try await history.addPrepared(historyItem("old unique needle"))
    let row = try XCTUnwrap(result)
    let oldPath = try XCTUnwrap(row.item.indexedTextPath)
    let content = try XCTUnwrap(row.item.contents.first)
    content.replaceData(Data("replacement unique text".utf8))
    try await history.load()
    let newPath = try XCTUnwrap(row.item.indexedTextPath)
    XCTAssertNotEqual(oldPath, newPath)
    XCTAssertFalse(FileManager.default.fileExists(atPath: oldPath))
    XCTAssertEqual(HistoryContentFileStore.read(from: newPath), Data("replacement unique text".utf8))
    let found = await HistorySearchWorker().search("replacement unique", mode: .exact,
                                                 within: [HistorySearchSnapshot(row)])
    XCTAssertEqual(found.map(\.id), [row.id])
  }

  func testReloadPreservesDecoratorIdentityAndThumbnail() async throws {
    let item = history.add(historyItem("stable row"))
    let identity = item.id
    try await history.load()
    XCTAssertTrue(history.all.first === item)
    XCTAssertEqual(history.all.first?.id, identity)
  }

  func testPreparedImportDoesNotReplaceActiveSearchWithAllHistory() async throws {
    let first = history.add(historyItem("needle"))
    history.searchQuery = "needle"
    history.items = [first]
    _ = try await history.addPrepared(historyItem("unrelated"))
    XCTAssertFalse(history.items.contains { $0.title == "unrelated" })
    history.resetSearch()
  }

  func testDuplicateWorkerVerifiesBytesEvenWhenDigestsCollide() async {
    let first = historyItem("first")
    let second = historyItem("second")
    first.contents[0].digest = Data([1])
    second.contents[0].digest = Data([1])
    let matched = await HistoryDuplicateWorker.shared.matches(
      HistoryDuplicateSnapshot(first), within: HistoryDuplicateSnapshot(second)
    )
    XCTAssertFalse(matched)
  }

  func testCleanupRecognizesCanonicalAndLegacyPayloadPaths() throws {
    let item = historyItem("retained payload")
    let content = try XCTUnwrap(item.contents.first)
    XCTAssertTrue(content.externalize())
    let canonical = try XCTUnwrap(content.storagePath)
    content.storagePath = HistoryContentFileStore.directory
      .appendingPathComponent(URL(fileURLWithPath: canonical).lastPathComponent).path
    try Storage.shared.saveChanges()
    HistoryContentFileStore.scheduleRemoval(at: canonical)
    try Storage.shared.saveChanges()
    XCTAssertTrue(FileManager.default.fileExists(atPath: canonical))
    _ = try Storage.shared.cleanupOrphanedContents()
    XCTAssertEqual(content.data, Data("retained payload".utf8))
  }

  func testOrphanSweepPreservesAnInFlightPayloadWrite() throws {
    let url = try HistoryContentFileStore.write(Data("pending migration".utf8), for: UUID())
    defer { HistoryContentFileStore.finishWriting(url.path) }
    XCTAssertTrue(HistoryContentFileStore.isBeingWritten(url.path))
    _ = try Storage.shared.cleanupOrphanedContents()
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    HistoryContentFileStore.finishWriting(url.path)
    _ = try Storage.shared.cleanupOrphanedContents()
    XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
  }

  func testLoadingPrunesInBatchesBeforeMigratingAndPreservesPins() async throws {
    Defaults[.size] = 5
    for index in 0..<210 {
      let item = historyItem("legacy \(index)")
      item.firstCopiedAt = Date(timeIntervalSince1970: TimeInterval(index))
    }
    let pinned = historyItem("old pin")
    pinned.firstCopiedAt = .distantPast
    pinned.pin = "b"
    try Storage.shared.saveChanges()
    try await history.load()
    XCTAssertEqual(history.all.count, 6)
    XCTAssertEqual(Set(history.all.filter(\.isUnpinned).map { $0.item.title }), Set((205..<210).map { "legacy \($0)" }))
    XCTAssertTrue(history.all.contains { $0.item == pinned })
    XCTAssertTrue(history.all.allSatisfy { $0.item.contents.allSatisfy { $0.value == nil && $0.digest != nil } })
    try assertStorageCounts(items: 6, contents: 6)
  }

  func testDelayedImportKeepsNewestEntries() throws {
    Defaults[.size] = 1
    let newest = historyItem("new text")
    newest.firstCopiedAt = Date(timeIntervalSince1970: 200)
    history.add(newest)
    let delayed = historyItem("old image")
    delayed.firstCopiedAt = Date(timeIntervalSince1970: 100)
    delayed.sourceChangeCount = -100
    history.add(delayed)
    XCTAssertEqual(history.all.map(\.item), [newest])
    try assertStorageCounts(items: 1, contents: 1)
  }

  let savedSize = Defaults[.size]
  let savedSortBy = Defaults[.sortBy]
  let savedPinTo = Defaults[.pinTo]
  let history = History.shared

  override func setUp() {
    super.setUp()
    Clipboard.shared.stop()
    Clipboard.shared.clearHooks()
    history.clearAll()
    Defaults[.size] = 10
    Defaults[.sortBy] = .firstCopiedAt
    Defaults[.pinTo] = .bottom
  }

  override func tearDown() {
    super.tearDown()
    Defaults[.size] = savedSize
    Defaults[.sortBy] = savedSortBy
    Defaults[.pinTo] = savedPinTo
  }

  func testDefaultIsEmpty() {
    XCTAssertEqual(history.items, [])
  }

  func testResetSearchRestoresOrderingHighlightsAndShortcuts() {
    let fresh = History(observePreferences: false)
    let pinnedItem = historyItem("pinned row", persisted: false)
    pinnedItem.pin = "p"
    let pinned = HistoryItemDecorator(pinnedItem, shortcuts: KeyShortcut.create(character: "p"))
    let hidden = HistoryItemDecorator(historyItem("hidden row", persisted: false), shortcuts: [])
    hidden.isVisible = false
    let unpinned = (1...11).map { index in
      HistoryItemDecorator(historyItem("row \(index)", persisted: false),
                           shortcuts: KeyShortcut.create(character: "0"))
    }
    for item in unpinned { item.attributedTitle = AttributedString("old highlight") }
    let ordered = [pinned, unpinned[0], hidden] + unpinned.dropFirst()
    fresh.all = ordered
    fresh.items = [unpinned[10]]
    defer { AppState.shared.navigator.select(item: nil) }

    fresh.resetSearch()

    XCTAssertEqual(fresh.items.map(\.id), ordered.map(\.id))
    XCTAssertTrue(fresh.firstPinnedItem === pinned)
    XCTAssertTrue(fresh.firstUnpinnedItem === unpinned[0])
    XCTAssertTrue(unpinned.allSatisfy { $0.attributedTitle == nil })
    XCTAssertEqual(pinned.shortcuts.map(\.key), KeyShortcut.create(character: "p").map(\.key))
    XCTAssertTrue(hidden.shortcuts.isEmpty)
    for (index, item) in unpinned.enumerated() {
      let expected = index < 9 ? KeyShortcut.create(character: String(index + 1)) : []
      XCTAssertEqual(item.shortcuts.map(\.key), expected.map(\.key))
    }
  }

  func testPopupIsClosedBeforeItsPanelIsCreated() {
    let delegate = AppState.shared.appDelegate
    let panel = delegate?.panel
    delegate?.panel = nil
    defer { delegate?.panel = panel }
    XCTAssertTrue(AppState.shared.popup.isClosed())
  }

  func testPopupTypingDoesNotCycleAfterMissedModifierRelease() throws {
    let popup = AppState.shared.popup
    let savedState = popup.state
    defer { popup.state = savedState }
    let shortcut = KeyboardShortcuts.Shortcut(.c, modifiers: [.command, .shift])

    let modifierSets: [NSEvent.ModifierFlags] = [[], [.shift], [.command], [.option]]
    for initialState in [PopupState.opening, .cycle, .toggle] {
      for modifiers in modifierSets {
        popup.state = initialState
        let event = try XCTUnwrap(NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
          windowNumber: 0, context: nil, characters: "c", charactersIgnoringModifiers: "c",
          isARepeat: false, keyCode: 8
        ))
        XCTAssertTrue(popup.handleKeyDown(event, shortcut: shortcut) === event)
        XCTAssertTrue(popup.state == .toggle)
      }
    }
  }

  func testPopupFullShortcutStillCyclesWhileHeld() throws {
    let popup = AppState.shared.popup
    let savedState = popup.state
    defer { popup.state = savedState }
    // Use a non-default key to cover customized popup shortcuts too.
    let shortcut = KeyboardShortcuts.Shortcut(.b, modifiers: [.control, .option])
    for initialState in [PopupState.opening, .cycle] {
      popup.state = initialState
      let event = try XCTUnwrap(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.control, .option], timestamp: 0,
        windowNumber: 0, context: nil, characters: "b", charactersIgnoringModifiers: "b",
        isARepeat: false, keyCode: 11
      ))
      XCTAssertNil(popup.handleKeyDown(event, shortcut: shortcut))
      XCTAssertTrue(popup.state == .cycle)
    }
  }

  func testIntentNumbersRejectEveryOutOfBoundsCase() throws {
    let item = history.add(historyItem("one"))
    for number in [Int.min, -1, 0, 2, Int.max] {
      XCTAssertThrowsError(try AppIntentError.item(number: number, in: [item]))
    }
    XCTAssertThrowsError(try AppIntentError.item(number: 1, in: []))
    XCTAssertEqual(try AppIntentError.item(number: 1, in: [item]), item)
  }

  func testClosingPopupResetsHistoryAndQuickSearchImmediately() async throws {
    let item = history.add(historyItem("retained history"))
    for quickMode in [false, true] {
      AppState.shared.quickSearchOnlyMode = quickMode
      history.searchQuery = "no matches"
      AppState.shared.popup.close()

      XCTAssertEqual(history.searchQuery, "")
      XCTAssertEqual(history.items.map(\.item), [item.item])
      XCTAssertTrue(AppState.shared.quickSearch.results.isEmpty)
      XCTAssertNil(AppState.shared.quickSearch.selectedResultIndex)
      try await Task.sleep(for: .milliseconds(350))
      XCTAssertEqual(history.searchQuery, "")
      XCTAssertEqual(history.items.map(\.item), [item.item])
      XCTAssertTrue(AppState.shared.quickSearch.results.isEmpty)
    }
  }

  func testEnterPerformsPinnedQuickResultWithoutQuery() {
    let state = AppState.shared
    state.quickSearchOnlyMode = true
    history.searchQuery = ""
    state.navigator.select(item: nil)
    state.quickSearch.results = [QuickSearchResult(
      category: .calculation, title: "Pinned", subtitle: "", icon: nil, action: .copy("pinned result")
    )]
    state.quickSearch.selectedResultIndex = 0
    state.select(flags: [])
    XCTAssertEqual(Clipboard.shared.string, "pinned result")
  }

  func testEnterWithNoQueryOrSelectionPreservesClipboard() {
    let state = AppState.shared
    Clipboard.applicationPasteboard.clearContents()
    Clipboard.applicationPasteboard.setString("keep me", forType: .string)
    history.searchQuery = ""
    state.quickSearch.reset()
    state.navigator.select(item: nil)
    state.select(flags: [])
    XCTAssertEqual(Clipboard.shared.string, "keep me")
  }

  func testReplacingPayloadPreservesCommittedFileUntilSuccessfulSave() throws {
    let item = history.add(historyItem("original"))
    let content = try XCTUnwrap(item.item.contents.first)
    let oldPath = try XCTUnwrap(content.storagePath)
    content.replaceData(Data("replacement".utf8))
    XCTAssertTrue(content.externalize())
    let newPath = try XCTUnwrap(content.storagePath)
    XCTAssertNotEqual(oldPath, newPath)
    XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: oldPath)), Data("original".utf8))

    XCTAssertThrowsError(try Storage.shared.saveChanges { _ in
      throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
    })
    XCTAssertTrue(FileManager.default.fileExists(atPath: oldPath))
    XCTAssertTrue(FileManager.default.fileExists(atPath: newPath))

    try Storage.shared.saveChanges()
    XCTAssertFalse(FileManager.default.fileExists(atPath: oldPath))
    XCTAssertEqual(content.data, Data("replacement".utf8))
  }

  func testDeletingPayloadKeepsFileUntilCommit() throws {
    let item = history.add(historyItem("original"))
    let content = try XCTUnwrap(item.item.contents.first)
    let path = try XCTUnwrap(content.storagePath)
    content.removeStoredData()
    Storage.shared.context.delete(content)
    XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    try Storage.shared.saveChanges()
    XCTAssertFalse(FileManager.default.fileExists(atPath: path))
  }

  func testRollbackKeepsCommittedPayloadReadable() throws {
    let item = history.add(historyItem("original"))
    let content = try XCTUnwrap(item.item.contents.first)
    let path = try XCTUnwrap(content.storagePath)
    content.replaceData(Data("not committed".utf8))
    content.externalize()
    Storage.shared.context.rollback()
    try Storage.shared.saveChanges()
    XCTAssertEqual(content.storagePath, path)
    XCTAssertEqual(content.data, Data("original".utf8))
  }

  func testLoadPreservesItemWhosePayloadFileIsMissing() async throws {
    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.png.rawValue)
    content.storagePath = "/tmp/maccy-missing-\(UUID().uuidString)"
    let item = HistoryItem(contents: [content])
    Storage.shared.context.insert(item)
    try Storage.shared.context.save()

    try await history.load()

    XCTAssertEqual(history.all.map(\.item), [item])
    XCTAssertEqual(try Storage.shared.context.fetchCount(FetchDescriptor<HistoryItem>()), 1)
    XCTAssertTrue(history.all[0].hasImage)
    XCTAssertEqual(content.storagePath, item.contents[0].storagePath)
  }

  func testLoadKeepsTextItemWhoseImagePayloadFileIsMissing() async throws {
    let text = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue)
    text.storagePath = "/tmp/maccy-missing-text-\(UUID().uuidString)"
    let image = HistoryItemContent(type: NSPasteboard.PasteboardType.png.rawValue)
    image.storagePath = "/tmp/maccy-missing-image-\(UUID().uuidString)"
    let item = HistoryItem(contents: [text, image])
    Storage.shared.context.insert(item)
    try Storage.shared.context.save()

    try await history.load()

    XCTAssertEqual(history.all.map(\.item), [item])
    XCTAssertEqual(try Storage.shared.context.fetchCount(FetchDescriptor<HistoryItem>()), 1)
  }

  func testAdding() {
    let first = history.add(historyItem("foo"))
    let second = history.add(historyItem("bar"))
    XCTAssertEqual(history.items, [second, first])
  }

  func testAddingPersistedDuplicate() throws {
    let first = historyItem("foo")
    first.title = "xyz"
    first.application = "iTerm.app"
    history.add(first)
    first.pin = "f"

    let third = historyItem("foo")
    third.application = "Xcode.app"
    let transferredContents = first.contents
    let merged = history.add(third)

    XCTAssertEqual(history.all, [merged])
    XCTAssertEqual(Set(merged.item.contents), Set(transferredContents))
    XCTAssertTrue(merged.item.lastCopiedAt > merged.item.firstCopiedAt)
    XCTAssertEqual(merged.item.numberOfCopies, 2)
    XCTAssertEqual(merged.item.pin, "f")
    XCTAssertEqual(merged.item.title, "xyz")
    XCTAssertEqual(merged.item.application, "iTerm.app")
    try assertStorageCounts(items: 1, contents: 1)
  }

  func testAddingUnsavedDuplicate() throws {
    guard #available(macOS 15.0, *) else {
      throw XCTSkip("Incoming history items are inserted before add on macOS 14")
    }

    let first = historyItem("foo")
    first.title = "xyz"
    first.application = "iTerm.app"
    history.add(first)
    first.pin = "f"

    let second = historyItem("foo", persisted: false)
    second.application = "Xcode.app"
    let transferredContents = first.contents
    let merged = history.add(second)

    XCTAssertEqual(history.all, [merged])
    XCTAssertEqual(Set(merged.item.contents), Set(transferredContents))
    XCTAssertTrue(merged.item.lastCopiedAt > merged.item.firstCopiedAt)
    XCTAssertEqual(merged.item.numberOfCopies, 2)
    XCTAssertEqual(merged.item.pin, "f")
    XCTAssertEqual(merged.item.title, "xyz")
    XCTAssertEqual(merged.item.application, "iTerm.app")
    try assertStorageCounts(items: 1, contents: 1)
  }

  func testAddingItemThatIsSupersededByExisting() throws {
    let firstContents = [
      HistoryItemContent(
        type: NSPasteboard.PasteboardType.string.rawValue,
        value: "one".data(using: .utf8)!
      ),
      HistoryItemContent(
        type: NSPasteboard.PasteboardType.rtf.rawValue,
        value: "two".data(using: .utf8)!
      )
    ]
    let firstItem = HistoryItem()
    Storage.shared.context.insert(firstItem)
    firstItem.application = "MaccyXT.app"
    firstItem.contents = firstContents
    firstItem.title = firstItem.generateTitle()
    history.add(firstItem)

    let secondContents = [
      HistoryItemContent(
        type: NSPasteboard.PasteboardType.string.rawValue,
        value: "one".data(using: .utf8)!
      )
    ]
    let secondItem = HistoryItem()
    Storage.shared.context.insert(secondItem)
    secondItem.application = "MaccyXT.app"
    secondItem.contents = secondContents
    secondItem.title = secondItem.generateTitle()
    let second = history.add(secondItem)

    XCTAssertEqual(history.items, [second])
    XCTAssertEqual(Set(history.items[0].item.contents), Set(firstContents))
    try assertStorageCounts(items: 1, contents: firstContents.count)
  }

  func testAddingItemWithDifferentModifiedType() {
    let firstContents = [
      HistoryItemContent(
        type: NSPasteboard.PasteboardType.string.rawValue,
        value: "one".data(using: .utf8)!
      ),
      HistoryItemContent(
        type: NSPasteboard.PasteboardType.modified.rawValue,
        value: "1".data(using: .utf8)!
      )
    ]
    let firstItem = HistoryItem()
    Storage.shared.context.insert(firstItem)
    firstItem.contents = firstContents
    history.add(firstItem)

    let secondContents = [
      HistoryItemContent(
        type: NSPasteboard.PasteboardType.string.rawValue,
        value: "one".data(using: .utf8)!
      ),
      HistoryItemContent(
        type: NSPasteboard.PasteboardType.modified.rawValue,
        value: "2".data(using: .utf8)!
      )
    ]
    let secondItem = HistoryItem()
    Storage.shared.context.insert(secondItem)
    secondItem.contents = secondContents
    let second = history.add(secondItem)

    XCTAssertEqual(history.items, [second])
    XCTAssertEqual(Set(history.items[0].item.contents), Set(firstContents))
  }

  func testAddingItemFromMaccy() {
    let firstContents = [
      HistoryItemContent(
        type: NSPasteboard.PasteboardType.string.rawValue,
        value: "one".data(using: .utf8)
      )
    ]
    let first = HistoryItem()
    Storage.shared.context.insert(first)
    first.application = "Xcode.app"
    first.contents = firstContents
    history.add(first)

    let secondContents = [
      HistoryItemContent(
        type: NSPasteboard.PasteboardType.string.rawValue,
        value: "one".data(using: .utf8)
      ),
      HistoryItemContent(
        type: NSPasteboard.PasteboardType.fromMaccy.rawValue,
        value: "".data(using: .utf8)
      )
    ]
    let second = HistoryItem()
    Storage.shared.context.insert(second)
    second.application = "MaccyXT.app"
    second.contents = secondContents
    let secondDecorator = history.add(second)

    XCTAssertEqual(history.items, [secondDecorator])
    XCTAssertEqual(history.items[0].item.application, "Xcode.app")
    XCTAssertEqual(Set(history.items[0].item.contents), Set(firstContents))
  }

  func testModifiedAfterCopying() {
    history.add(historyItem("foo"))

    let modifiedItem = historyItem("bar")
    modifiedItem.contents.append(HistoryItemContent(
      type: NSPasteboard.PasteboardType.modified.rawValue,
      value: String(Clipboard.shared.changeCount).data(using: .utf8)
    ))
    let modifiedItemDecorator = history.add(modifiedItem)

    XCTAssertEqual(history.items, [modifiedItemDecorator])
    XCTAssertEqual(history.items[0].text, "bar")
  }

  func testDuplicateRemovalForgetsOldSessionEntry() {
    let savedChangeCount = Clipboard.shared.changeCount
    defer { Clipboard.shared.changeCount = savedChangeCount }
    Clipboard.shared.changeCount = 100
    history.add(historyItem("foo"))
    Clipboard.shared.changeCount = 101
    history.add(historyItem("foo"))

    let modifiedItem = historyItem("bar")
    modifiedItem.contents.append(HistoryItemContent(
      type: NSPasteboard.PasteboardType.modified.rawValue,
      value: Data("100".utf8)
    ))
    Clipboard.shared.changeCount = 102
    history.add(modifiedItem)

    XCTAssertEqual(Set(history.items.map(\.text)), Set(["foo", "bar"]))
  }

  func testClearingUnpinned() throws {
    let pinned = history.add(historyItem("foo"))
    pinned.togglePin()
    history.add(historyItem("bar"))
    let orphan = HistoryItemContent(
      type: NSPasteboard.PasteboardType.string.rawValue,
      value: "orphan".data(using: .utf8)
    )
    Storage.shared.context.insert(orphan)
    try Storage.shared.context.save()

    history.clear()

    XCTAssertEqual(history.items, [pinned])
    try assertStorageCounts(items: 1, contents: 1)
  }

  func testClearingAll() throws {
    history.add(historyItem("foo"))
    let pinned = history.add(historyItem("bar"))
    pinned.togglePin()
    Storage.shared.context.insert(HistoryItemContent(
      type: NSPasteboard.PasteboardType.string.rawValue,
      value: "orphan".data(using: .utf8)
    ))
    try Storage.shared.context.save()

    let changed = expectation(forNotification: History.changedNotification, object: nil)
    history.clearAll()
    wait(for: [changed], timeout: 1)

    XCTAssertEqual(history.items, [])
    try assertStorageCounts(items: 0, contents: 0)
  }

  func testMaxSize() throws {
    var items: [HistoryItemDecorator] = []
    for index in 0...10 {
      items.append(history.add(historyItem(String(index))))
    }

    XCTAssertEqual(history.items.count, 10)
    XCTAssertTrue(history.items.contains(items[10]))
    XCTAssertFalse(history.items.contains(items[0]))
    try assertStorageCounts(items: 10, contents: 10)
  }

  func testMaxSizeIgnoresPinned() {
    var items: [HistoryItemDecorator] = []

    let item = history.add(historyItem("0"))
    items.append(item)
    item.togglePin()

    for index in 1...11 {
      items.append(history.add(historyItem(String(index))))
    }

    XCTAssertEqual(history.items.count, 11)
    XCTAssertTrue(history.items.contains(items[10]))
    XCTAssertTrue(history.items.contains(items[0]))
    XCTAssertFalse(history.items.contains(items[1]))
  }

  func testMaxSizeIsChanged() {
    var items: [HistoryItemDecorator] = []
    for index in 0...10 {
      items.append(history.add(historyItem(String(index))))
    }
    Defaults[.size] = 5
    history.add(historyItem("11"))

    XCTAssertEqual(history.items.count, 5)
    XCTAssertTrue(history.items.contains(items[10]))
    XCTAssertFalse(history.items.contains(items[5]))
  }

  func testReaddingBottomMostPinnedItemAtFullCapacity() {
    // Regression test for a crash when re-copying (invoking) the bottom-most
    // pinned item while history is at full capacity and pins are sorted to the
    // bottom. The stale insert index used to trap with an out-of-bounds insert.
    // Issue link: https://github.com/p0deje/Maccy/issues/1466
    // `pinTo` is restored to its default value(.top) in `tearDown`.
    Defaults[.pinTo] = .bottom

    // Pin an item; `history.togglePin` re-sorts `all`, so with `.bottom` the
    // pinned item ends up as the last element.
    let pinned = history.add(historyItem("pinned"))
    history.togglePin(pinned)

    // Fill unpinned history to full capacity.
    for index in 0..<Defaults[.size] {
      history.add(historyItem(String(index)))
    }

    XCTAssertEqual(history.all.last, pinned)

    // Re-copy the pinned item. It is detected as a duplicate, removed and
    // re-inserted while `limitHistorySize` trims an exceeding unpinned item.
    // Before the fix this inserted at a stale, out-of-bounds index and crashed.
    let readded = history.add(historyItem("pinned"))

    XCTAssertTrue(history.all.contains(readded))
    XCTAssertEqual(history.all.filter(\.isPinned).count, 1)
  }

  func testRemoving() throws {
    let foo = history.add(historyItem("foo"))
    let bar = history.add(historyItem("bar"))
    history.delete(foo)
    XCTAssertEqual(history.items, [bar])
    try assertStorageCounts(items: 1, contents: 1)
  }

  func testCleaningUpOrphanedContents() throws {
    let live = history.add(historyItem("live"))
    let liveContent = live.item.contents[0]
    for value in ["orphan-1", "orphan-2"] {
      Storage.shared.context.insert(HistoryItemContent(
        type: NSPasteboard.PasteboardType.string.rawValue,
        value: value.data(using: .utf8)
      ))
    }
    try Storage.shared.context.save()

    XCTAssertEqual(try Storage.shared.cleanupOrphanedContents(), 2)
    XCTAssertEqual(try Storage.shared.cleanupOrphanedContents(), 0)
    XCTAssertEqual(live.item.contents, [liveContent])
    try assertStorageCounts(items: 1, contents: 1)
  }

  func testPayloadFilesAreIsolatedFromUserStorage() throws {
    let directory = HistoryContentFileStore.directory.standardizedFileURL
    let production = URL.applicationSupportDirectory.appending(path: "Maccy/Contents").standardizedFileURL
    let temporary = FileManager.default.temporaryDirectory.standardizedFileURL
    XCTAssertTrue(AppDelegate.isTesting)
    XCTAssertNotEqual(directory, production)
    XCTAssertTrue(directory.path.hasPrefix(temporary.path + "/"))
    guard directory != production, directory.path.hasPrefix(temporary.path + "/") else { return }

    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.png.rawValue, value: Data([1, 2, 3]))
    XCTAssertTrue(content.externalize())
    let payload = try XCTUnwrap(content.storagePath)
    XCTAssertEqual(URL(fileURLWithPath: payload).deletingLastPathComponent(), directory)
    defer { content.removeStoredData() }

    // Sweeping an empty test database may remove its own orphan, never a file
    // in another store. Use a sibling fixture, not the user's real directory.
    let otherStoreFile = directory.deletingLastPathComponent().appendingPathComponent("other-store-sentinel")
    try Data([4, 5, 6]).write(to: otherStoreFile)
    defer { try? FileManager.default.removeItem(at: otherStoreFile) }
    _ = try Storage.shared.cleanupOrphanedContents()
    XCTAssertFalse(FileManager.default.fileExists(atPath: payload))
    XCTAssertEqual(try Data(contentsOf: otherStoreFile), Data([4, 5, 6]))
  }

  private func assertStorageCounts(
    items: Int,
    contents: Int,
    orphaned: Int = 0,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let context = Storage.shared.context
    context.processPendingChanges()
    try context.save()
    XCTAssertEqual(
      try context.fetchCount(FetchDescriptor<HistoryItem>()),
      items,
      file: file,
      line: line
    )
    XCTAssertEqual(
      try context.fetchCount(FetchDescriptor<HistoryItemContent>()),
      contents,
      file: file,
      line: line
    )
    XCTAssertEqual(
      try context.fetchCount(FetchDescriptor<HistoryItemContent>(
        predicate: #Predicate { $0.item == nil }
      )),
      orphaned,
      file: file,
      line: line
    )
  }

  private func historyItem(_ value: String, persisted: Bool = true) -> HistoryItem {
    let contents = [
      HistoryItemContent(
        type: NSPasteboard.PasteboardType.string.rawValue,
        value: value.data(using: .utf8)
      )
    ]
    let item = HistoryItem()
    if persisted {
      Storage.shared.context.insert(item)
    }
    item.contents = contents
    item.numberOfCopies = 1
    item.title = item.generateTitle()

    return item
  }
}
