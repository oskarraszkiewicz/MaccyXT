// swiftlint:disable file_length
import AppKit.NSRunningApplication
import Defaults
import Foundation
import Observation
import os
import Sauce
import Settings
import SwiftData

@Observable
class History: ItemsContainer { // swiftlint:disable:this type_body_length
  static let shared = History()
  /// Posted after any change to the stored history or its pins, so local
  /// integrations can republish their snapshot without polling SwiftData.
  static let changedNotification = Notification.Name("MaccyXT.HistoryChanged")
  let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "xyz.raszkiewicz.MaccyExtended",
    category: "History"
  )

  var items: [HistoryItemDecorator] = []
  var pasteStack: PasteStack?
  @ObservationIgnored private var selectionTask: Task<Void, Never>?

  var firstPinnedItem: HistoryItemDecorator? { items.first(where: \.isPinned) }
  var firstUnpinnedItem: HistoryItemDecorator? { items.first(where: \.isUnpinned) }

  var searchQuery: String = "" {
    didSet {
      AppState.shared.quickSearch.update(query: searchQuery)
      scheduleHistorySearch()
    }
  }

  private func scheduleHistorySearch() {
    searchGeneration += 1
    let generation = searchGeneration
    searchTask?.cancel()
    searchTask = nil
    throttler.cancel()
    guard !AppState.shared.quickSearchOnlyMode else {
      AppState.shared.navigator.select(item: nil)
      return
    }
    let query = searchQuery
    throttler.throttle { [weak self] in
      guard let self, generation == self.searchGeneration else { return }
      self.searchTask = Task { @MainActor [weak self] in
        guard let self, !Task.isCancelled, generation == self.searchGeneration else { return }
        if query.isEmpty {
          self.restoreUnfilteredItems()
          AppState.shared.navigator.select(item: self.firstUnpinnedItem)
        } else {
          let snapshots = Self.makeSearchSnapshots(from: self.all)
          let results = await self.searchWorker.search(query, mode: Defaults[.searchMode], within: snapshots)
          guard !Task.isCancelled, generation == self.searchGeneration else { return }
          let currentItems = Self.currentSearchItems(from: self.all)
          guard snapshots.allSatisfy({ snapshot in
            guard let current = currentItems[snapshot.id] else { return false }
            return snapshot.isCurrent(current)
          }) else {
            self.scheduleHistorySearch()
            return
          }
          self.updateItems(results.compactMap { result in
            currentItems[result.id].map {
              Search.SearchResult(score: result.match.score, object: $0, ranges: result.match.ranges)
            }
          })
          AppState.shared.navigator.highlightFirst()
        }
        AppState.shared.popup.needsResize = true
      }
    }
  }

  // SwiftData access stays on the main actor, but no intermediate filtered
  // arrays or arrays of dictionary tuples need to survive preparation.
  @MainActor
  static func makeSearchSnapshots(from items: [HistoryItemDecorator]) -> [HistorySearchSnapshot] {
    items.compactMap { $0.item.isDeleted ? nil : HistorySearchSnapshot($0) }
  }

  @MainActor
  static func currentSearchItems(from items: [HistoryItemDecorator]) -> [UUID: HistoryItemDecorator] {
    Dictionary(uniqueKeysWithValues: items.lazy.filter { !$0.item.isDeleted }.map { ($0.id, $0) })
  }

  func resetSearch() {
    searchQuery = ""
    throttler.cancel()
    searchTask?.cancel()
    searchTask = nil
    searchGeneration += 1
    restoreUnfilteredItems()
    AppState.shared.quickSearch.reset()
    AppState.shared.navigator.select(item: firstUnpinnedItem)
    AppState.shared.preview.cancelAutoOpen()
  }

  var pressedShortcutItem: HistoryItemDecorator? {
    guard let event = NSApp.currentEvent else {
      return nil
    }

    let modifierFlags = event.modifierFlags
      .intersection(.deviceIndependentFlagsMask)
      .subtracting(.capsLock)

    guard HistoryItemAction(modifierFlags) != .unknown else {
      return nil
    }

    let key = Sauce.shared.key(for: Int(event.keyCode))
    return items.first { $0.shortcuts.contains(where: { $0.key == key }) }
  }

  @ObservationIgnored private let searchWorker = HistorySearchWorker()
  @ObservationIgnored private var searchTask: Task<Void, Never>?
  @ObservationIgnored private var searchGeneration = 0
  private let sorter = Sorter()
  private let throttler = Throttler(minimumDelay: 0.2)
  @ObservationIgnored private(set) var loadGeneration = 0
  @ObservationIgnored private var loadTask: Task<Void, Error>?
  @ObservationIgnored private var hasLoaded = false
  @ObservationIgnored private var didCleanOrphans = false
  @ObservationIgnored private var insertionGeneration = 0
  @ObservationIgnored private var pendingImports: Set<ObjectIdentifier> = []
  @ObservationIgnored private var transformationImports = 0
  @ObservationIgnored private var transformationImportWaiters: [CheckedContinuation<Void, Never>] = []
  @ObservationIgnored private var duplicateIndex: [ContentFingerprint: Set<PersistentIdentifier>] = [:]
  @ObservationIgnored private var duplicateRecords: [PersistentIdentifier: HistoryItem] = [:]
  @ObservationIgnored private var recordFingerprints: [PersistentIdentifier: Set<ContentFingerprint>] = [:]
  @ObservationIgnored private var duplicateIndexDirty = true
  @ObservationIgnored private var updatingDuplicateIndex = false

  private struct ContentFingerprint: Hashable {
    let type: String
    let digest: Data?
  }

  @ObservationIgnored
  private var sessionLog: [Int: HistoryItem] = [:]

  // The distinction between `all` and `items` is the following:
  // - `all` stores all history items, even the ones that are currently hidden by a search
  // - `items` stores only visible history items, updated during a search
  @ObservationIgnored
  var all: [HistoryItemDecorator] = [] {
    didSet {
      if !updatingDuplicateIndex { duplicateIndexDirty = true }
      searchTask?.cancel()
      searchGeneration += 1
      if !searchQuery.isEmpty { scheduleHistorySearch() }
    }
  }

  init(observePreferences: Bool = true) {
    guard observePreferences else { return }
    Task {
      for await _ in Defaults.updates(.pasteByDefault, initial: false) {
        updateShortcuts()
      }
    }

    Task {
      for await _ in Defaults.updates(.sortBy, initial: false) {
        do { try await load() } catch { await Storage.shared.report(error) }
      }
    }

    Task {
      for await _ in Defaults.updates(.pinTo, initial: false) {
        do { try await load() } catch { await Storage.shared.report(error) }
      }
    }

    Task {
      for await _ in Defaults.updates(.showSpecialSymbols, initial: false) {
        for item in items {
          await updateTitle(item: item, title: item.item.generateTitle())
        }
      }
    }

    Task {
      for await _ in Defaults.updates(.imageMaxHeight, initial: false) {
        for item in items {
          await item.cleanupImages()
        }
      }
    }
  }

  @MainActor
  func load() async throws {
    let task = startLoad()
    // Explicit refreshes retain their cancellation and ordering semantics.
    try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  /// Reattaching a popup view must not reload an already live history. The
  /// initial load is shared and survives cancellation of one temporary view.
  @MainActor
  func loadIfNeeded() async throws {
    try Task.checkCancellation()
    guard !hasLoaded else { return }
    let task = loadTask ?? startLoad()
    try await task.value
    try Task.checkCancellation()
  }

  @MainActor
  private func startLoad() -> Task<Void, Error> {
    loadGeneration += 1
    let generation = loadGeneration
    let previous = loadTask
    let task = Task { @MainActor [weak self] in
      defer {
        if let self, generation == self.loadGeneration {
          self.loadTask = nil
        }
      }
      if let previous { _ = try? await previous.value }
      try Task.checkCancellation()
      guard let self else { return }
      try await self.loadContents()
      try Task.checkCancellation()
      self.hasLoaded = true
    }
    loadTask = task
    return task
  }

  @MainActor
  private func loadContents() async throws {
    await waitForTransformationImports()
    try Task.checkCancellation()
    let maximum = min(max(Defaults[.size], 1), HistorySizeLimits.maximum)
    let order: [SortDescriptor<HistoryItem>]
    switch Defaults[.sortBy] {
    case .firstCopiedAt: order = [SortDescriptor(\.firstCopiedAt, order: .reverse)]
    case .lastCopiedAt: order = [SortDescriptor(\.lastCopiedAt, order: .reverse)]
    case .numberOfCopies: order = [SortDescriptor(\.numberOfCopies, order: .reverse)]
    }

    // Prune in small batches before constructing decorators or migrating blobs
    // that will be removed. Pins are deliberately outside the history limit.
    var excess = FetchDescriptor<HistoryItem>(predicate: #Predicate { $0.pin == nil }, sortBy: order)
    excess.fetchOffset = maximum
    excess.fetchLimit = 100
    // SwiftData can append pending inserts after applying the SQL offset.
    // They are not excess records and may still be writing their payloads.
    excess.includePendingChanges = false
    while true {
      await waitForTransformationImports()
      try Task.checkCancellation()
      let batch = try Storage.shared.context.fetch(excess)
        .filter { !pendingImports.contains(ObjectIdentifier($0)) }
      guard !batch.isEmpty else { break }
      for item in batch { deleteFromStorage(item) }
      try Storage.shared.saveChanges()
      await Task.yield()
      try Task.checkCancellation()
    }
    var descriptor = FetchDescriptor<HistoryItem>(predicate: #Predicate { $0.pin == nil }, sortBy: order)
    descriptor.fetchLimit = maximum
    // Keep records even if their payload is unavailable. A restored backup or
    // temporarily unavailable file can make them readable again.
    let results = (try Storage.shared.context.fetch(descriptor)
      + Storage.shared.context.fetch(FetchDescriptor<HistoryItem>(predicate: #Predicate { $0.pin != nil })))
      .filter { !pendingImports.contains(ObjectIdentifier($0)) }

    // Move legacy SwiftData blobs out of the database. The migration is done
    // once, then all payload reads go through the file-backed accessor.
    var migratedContents = false
    var migrationError: Error?
    for (index, item) in results.enumerated() {
      guard !item.isDeleted else { continue }
      for content in item.contents {
        try Task.checkCancellation()
        do {
          migratedContents = try await content.externalizeInBackground() || migratedContents
        } catch {
          // Legacy inline bytes remain usable if external storage is full.
          if migrationError == nil { migrationError = error }
        }
      }
      if (index + 1).isMultiple(of: 50) {
        if migratedContents { try Storage.shared.saveChanges(); migratedContents = false }
        await Task.yield()
        try Task.checkCancellation()
      }
    }
    if migratedContents {
      try Storage.shared.saveChanges()
    }
    if let migrationError { Storage.shared.report(migrationError) }
    if !didCleanOrphans {
      _ = try Storage.shared.cleanupOrphanedContents()
      didCleanOrphans = true
    }

    // Refetch after suspension: imports or deletions may have changed the
    // database while legacy payloads were being written.
    await waitForTransformationImports()
    try Task.checkCancellation()
    let current = (try Storage.shared.context.fetch(descriptor)
      + Storage.shared.context.fetch(FetchDescriptor<HistoryItem>(predicate: #Predicate { $0.pin != nil })))
      .filter { !pendingImports.contains(ObjectIdentifier($0)) }
    let existing = Dictionary(uniqueKeysWithValues: all.map { ($0.item.persistentModelID, $0) })
    let retainedIDs = Set(current.map(\.persistentModelID))
    all.filter { !retainedIDs.contains($0.item.persistentModelID) }.forEach { cleanup($0) }
    all = sorter.sort(current).map { existing[$0.persistentModelID] ?? HistoryItemDecorator($0) }
    if searchQuery.isEmpty { items = all }
    NotificationCenter.default.post(name: Self.changedNotification, object: nil)

    updateShortcuts()
    // Publish rows before preparing legacy full text. Disk reads stay in the
    // worker; HTML payloads remain opaque and are never imported.
    for (index, item) in current.enumerated() {
      try Task.checkCancellation()
      try await prepareSearchText(for: item)
      // Commit migrated inline text in batches so SwiftData does not retain
      // the old dirty values for the entire history. Warm loads only yield.
      if (index + 1).isMultiple(of: 50) {
        if Storage.shared.context.hasChanges { try Storage.shared.saveChanges() }
        await Task.yield()
      }
    }
    try Storage.shared.saveChanges()
    if !searchQuery.isEmpty { scheduleHistorySearch() }
    // Ensure that panel size is proper *after* loading all items.
    Task {
      AppState.shared.popup.needsResize = true
    }
  }

  @MainActor
  private func limitHistorySize(to maxSize: Int, preserving protectedIDs: Set<PersistentIdentifier> = []) {
    let unpinned = all.filter(\.isUnpinned)
    guard unpinned.count > maxSize else {
      return
    }

    let itemsToDelete = Array(unpinned.reversed()
      .filter { !protectedIDs.contains($0.item.persistentModelID) }
      .prefix(unpinned.count - maxSize))
    itemsToDelete.forEach { item in
      cleanup(item)
      deleteFromStorage(item.item)
    }

    let idsToDelete = Set(itemsToDelete.map(\.id))
    all.removeAll { idsToDelete.contains($0.id) }
    items.removeAll { idsToDelete.contains($0.id) }
  }

  @MainActor
  func clearSearchCache() async {
    await searchWorker.clearCache()
  }

  @MainActor
  func cleanupImages() {
    all.forEach { $0.cleanupImages() }
    pasteStack?.items.forEach { $0.cleanupImages() }
    ImageThumbnailLoader.shared.removeAllCachedImages()
    FileThumbnailLoader.shared.removeAllCachedImages()
  }

  @MainActor
  func insertIntoStorage(_ item: HistoryItem, save: Bool = true) throws {
    logger.info("Inserting clipboard item")
    Storage.shared.context.insert(item)
    if save {
      for content in item.contents { content.externalize() }
      try Storage.shared.saveChanges()
    }
  }

  @MainActor
  @discardableResult
  func persistContents(of item: HistoryItem) -> Bool {
    for content in item.contents {
      content.externalize()
    }
    let saved = Storage.shared.saveOrReportError()
    duplicateIndexDirty = true
    Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        try await self.prepareSearchText(for: item)
        try Storage.shared.saveChanges()
        if !self.searchQuery.isEmpty { self.scheduleHistorySearch() }
      } catch { Storage.shared.report(error) }
    }
    if !searchQuery.isEmpty { scheduleHistorySearch() }
    return saved
  }

  @discardableResult
  @MainActor
  func add(
    _ item: HistoryItem, prepared: Bool = false, duplicate: HistoryItem? = nil,
    preserving original: HistoryItem? = nil
  ) -> HistoryItemDecorator {
    if duplicateIndexDirty { rebuildDuplicateIndex() }
    updatingDuplicateIndex = true
    defer { updatingDuplicateIndex = false }
    if #available(macOS 15.0, *) {
      do {
        try insertIntoStorage(item, save: false)
      } catch {
        Storage.shared.report(error)
      }
    } else {
      // On macOS 14 the history item needs to be inserted into storage directly after creating it.
      // It was already inserted after creation in Clipboard.swift
    }

    var removedItemIndex: Int?
    if let existingHistoryItem = prepared ? duplicate : findSimilarItem(item) {
      if isModified(item) == nil {
        transferContents(from: existingHistoryItem, to: item)
        item.indexedText = existingHistoryItem.indexedText
        item.indexedTextKey = existingHistoryItem.indexedTextKey
        if let path = item.indexedTextPath { HistoryContentFileStore.scheduleRemoval(at: path) }
        item.indexedTextPath = existingHistoryItem.indexedTextPath
        existingHistoryItem.indexedTextPath = nil
      }
      item.firstCopiedAt = min(item.firstCopiedAt, existingHistoryItem.firstCopiedAt)
      item.lastCopiedAt = max(item.lastCopiedAt, existingHistoryItem.lastCopiedAt)
      item.numberOfCopies += existingHistoryItem.numberOfCopies
      item.pin = existingHistoryItem.pin
      item.title = existingHistoryItem.title
      if !item.fromMaccy {
        item.application = existingHistoryItem.application
      }
      logger.info("Removing duplicate clipboard item")
      removedItemIndex = all.firstIndex(where: { $0.item == existingHistoryItem })
      if let removedItemIndex {
        cleanup(all[removedItemIndex])
      }
      deleteFromStorage(existingHistoryItem)
      if let removedItemIndex {
        all.remove(at: removedItemIndex)
      }
    }

    if original == nil {
      sessionLog[item.sourceChangeCount ?? Clipboard.shared.changeCount] = item
    }

    var itemDecorator: HistoryItemDecorator
    if let pin = item.pin {
      itemDecorator = HistoryItemDecorator(item, shortcuts: KeyShortcut.create(character: pin))
      if let removedItemIndex {
        // If pin to bottom -> last element should be inserted to the removedItemIndex - 1
        // Or to the last all array place.
        all.insert(itemDecorator, at: min(removedItemIndex, all.count))
      } else {
        all.insert(itemDecorator, at: sorter.insertionIndex(for: item, in: all))
      }
    } else {
      itemDecorator = HistoryItemDecorator(item)

      all.insert(itemDecorator, at: sorter.insertionIndex(for: item, in: all))
    }

    if searchQuery.isEmpty { items = all }
    // A background image conversion can finish after a newer text copy.
    // Insert using the capture timestamp before trimming the oldest records.
    let protectedIDs: Set<PersistentIdentifier> = original.map {
      [$0.persistentModelID, item.persistentModelID]
    } ?? []
    limitHistorySize(to: min(max(Defaults[.size], 1), HistorySizeLimits.maximum), preserving: protectedIDs)
    updateUnpinnedShortcuts()
    AppState.shared.popup.needsResize = true
    if !item.isDeleted, !prepared {
      for content in item.contents { content.externalize() }
    }
    Storage.shared.saveOrReportError()
    if !item.isDeleted { indexDuplicateRecord(item) }
    NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    return itemDecorator
  }

  @MainActor
  private func withLogging(_ msg: String, _ block: () throws -> Void) -> Bool {
    func dataCounts() -> String {
      let historyItemCount = try? Storage.shared.context.fetchCount(FetchDescriptor<HistoryItem>())
      let historyContentCount = try? Storage.shared.context.fetchCount(FetchDescriptor<HistoryItemContent>())
      return "HistoryItem=\(historyItemCount ?? 0) HistoryItemContent=\(historyContentCount ?? 0)"
    }

    logger.info("\(msg) Before: \(dataCounts())")
    let previousSessionLog = sessionLog
    do {
      try block()
    } catch {
      Storage.shared.context.rollback()
      sessionLog = previousSessionLog
      Storage.shared.report(error)
      return false
    }
    logger.info("\(msg) After: \(dataCounts())")
    return true
  }

  @MainActor
  func clear() {
    insertionGeneration += 1
    let removedItems = all.filter(\.isUnpinned)
    let removedIDs = Set(removedItems.map(\.id))
    guard withLogging("Clearing history", {
      let records = try Storage.shared.context.fetch(FetchDescriptor<HistoryItem>(
        predicate: #Predicate { $0.pin == nil }
      ))
      for item in records {
        deleteFromStorage(item)
      }
      _ = try Storage.shared.cleanupOrphanedContents()
    }) else { return }

    removedItems.forEach { cleanup($0) }
    all.removeAll { removedIDs.contains($0.id) }
    items = all
    NotificationCenter.default.post(name: Self.changedNotification, object: nil)

    Clipboard.shared.clear()
    AppState.shared.popup.close()
    Task {
      AppState.shared.popup.needsResize = true
    }
  }

  @MainActor
  func clearAll() {
    insertionGeneration += 1
    guard withLogging("Clearing all history", {
      let context = Storage.shared.context
      for item in try context.fetch(FetchDescriptor<HistoryItem>()) {
        deleteFromStorage(item)
      }
      _ = try Storage.shared.cleanupOrphanedContents()
    }) else { return }

    all.forEach { cleanup($0) }
    all.removeAll()
    sessionLog.removeAll()
    items = all
    NotificationCenter.default.post(name: Self.changedNotification, object: nil)

    Clipboard.shared.clear()
    AppState.shared.popup.close()
    Task {
      AppState.shared.popup.needsResize = true
    }
  }

  @MainActor
  func delete(_ item: HistoryItemDecorator?) {
    guard let item else { return }

    guard withLogging("Removing history item", {
      deleteFromStorage(item.item)
      try Storage.shared.saveChanges()
    }) else { return }

    cleanup(item)
    all.removeAll { $0 == item }
    items.removeAll { $0 == item }

    updateUnpinnedShortcuts()
    NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    Task {
      AppState.shared.popup.needsResize = true
    }
  }

  @MainActor
  private func transferContents(from existingItem: HistoryItem, to newItem: HistoryItem) {
    deleteContents(of: newItem)
    newItem.contents = existingItem.contents
    existingItem.contents = []
  }

  @MainActor
  private func deleteFromStorage(_ item: HistoryItem) {
    removeDuplicateRecord(item)
    items.removeAll { $0.item == item }
    if AppState.shared.navigator.leadHistoryItem?.item == item {
      AppState.shared.navigator.select(item: nil)
    }
    sessionLog.removeValues { $0 == item }
    if let path = item.indexedTextPath { HistoryContentFileStore.scheduleRemoval(at: path) }
    deleteContents(of: item)
    Storage.shared.context.delete(item)
  }

  @MainActor
  private func deleteContents(of item: HistoryItem) {
    item.contents.forEach {
      $0.scheduleFileRemoval()
      Storage.shared.context.delete($0)
    }
  }

  @MainActor
  private func cleanup(_ item: HistoryItemDecorator) {
    item.cleanupImages()
  }

  @MainActor
  func select(_ item: HistoryItemDecorator?, flags modifierFlags: NSEvent.ModifierFlags) {
    guard let item else {
      return
    }

    let shouldPaste: Bool
    let removeFormatting: Bool
    switch HistoryItemAction.forSelection(modifierFlags) {
    case .copy: (shouldPaste, removeFormatting) = (false, false)
    case .paste: (shouldPaste, removeFormatting) = (true, false)
    case .pasteWithoutFormatting: (shouldPaste, removeFormatting) = (true, true)
    case .unknown: return
    }
    let targetApplication = AppState.shared.insertionTargetApplication
    selectionTask?.cancel()
    AppState.shared.popup.close()
    selectionTask = Task { @MainActor in
      guard await Clipboard.shared.copyForSelection(item.item, removeFormatting: removeFormatting),
            !Task.isCancelled else { return }
      if shouldPaste, let targetApplication {
        Clipboard.shared.paste(force: true, targetApplication: targetApplication)
      }
    }
  }

  @MainActor
  func forceInsert(_ item: HistoryItemDecorator?) {
    guard let text = item?.item.forceInsertText else { return }
    let targetApplication = AppState.shared.insertionTargetApplication
    selectionTask?.cancel()
    AppState.shared.popup.close()
    if let targetApplication {
      Clipboard.shared.forceInsert(text, targetApplication: targetApplication)
    }
  }

  @MainActor
  func pasteAs(_ item: HistoryItemDecorator?, format: PasteAsFormat) {
    guard let item,
          Clipboard.shared.availablePasteAsFormats(for: item.item, base64Image: item.isBase64Image).contains(format)
    else {
      return
    }
    let targetApplication = AppState.shared.insertionTargetApplication
    let useBase64Image = item.isBase64Image && format.usesImageRepresentation
    selectionTask?.cancel()
    AppState.shared.popup.close()
    searchQuery = ""
    selectionTask = Task { @MainActor in
      let copied = useBase64Image
        ? await Clipboard.shared.copyBase64Image(item.item, format: format)
        : await Clipboard.shared.pasteAs(item.item, format: format)
      guard copied, !Task.isCancelled, let targetApplication else { return }
      // This is an explicit Paste As action, so it must paste even when the
      // default selection mode is copy-only.
      Clipboard.shared.paste(force: true, targetApplication: targetApplication)
    }
  }

  @MainActor
  func copyAs(_ item: HistoryItemDecorator, format: PasteAsFormat) {
    let useBase64Image = item.isBase64Image && format.usesImageRepresentation
    selectionTask?.cancel()
    selectionTask = Task { @MainActor in
      if useBase64Image {
        _ = await Clipboard.shared.copyBase64Image(item.item, format: format)
      } else {
        await Clipboard.shared.copyAs(item.item, format: format)
      }
    }
  }

  @MainActor
  func startPasteStack(selection: inout Selection<HistoryItemDecorator>, flags modifierFlags: NSEvent.ModifierFlags) {
    guard AppState.shared.multiSelectionEnabled else { return }
    guard let item = selection.first else { return }
    let targetApplication = AppState.shared.insertionTargetApplication
    PasteStack.initializeIfNeeded()

    let stack = PasteStack(items: selection.items, modifierFlags: modifierFlags)
    pasteStack = stack

    logger.info("Initialising PasteStack with \(stack.items.count) items")
    logger.info("Copying clipboard item from PasteStack")

    let removeFormatting: Bool
    let shouldPaste: Bool
    if modifierFlags.isEmpty {
      removeFormatting = Defaults[.removeFormattingByDefault]
      shouldPaste = false
    } else {
      switch HistoryItemAction(modifierFlags) {
      case .copy, .paste: (removeFormatting, shouldPaste) = (false, false)
      case .pasteWithoutFormatting: (removeFormatting, shouldPaste) = (true, true)
      case .unknown: return
      }
    }
    selectionTask?.cancel()
    AppState.shared.popup.close()
    selectionTask = Task { @MainActor in
      guard self.pasteStack === stack, !Task.isCancelled else { return }
      let copied = await Clipboard.shared.copyForSelection(item.item, removeFormatting: removeFormatting)
      guard self.pasteStack === stack, !Task.isCancelled else { return }
      guard copied else {
        self.interruptPasteStack()
        return
      }
      if shouldPaste, let targetApplication { Clipboard.shared.paste(targetApplication: targetApplication) }
    }

    Task {
      searchQuery = ""
    }
  }

  func handlePasteStack() {
    guard let stack = pasteStack else {
      return
    }

    guard !stack.items.isEmpty else {
      pasteStack = nil
      logger.info("PasteStack is empty")
      return
    }

    logger.info("PasteStack pasted clipboard item")

    stack.items.removeFirst()

    guard let item = stack.items.first else {
      pasteStack = nil
      logger.info("PasteStack is empty")
      return
    }

    logger.info("Copying clipboard item from PasteStack. \(stack.items.count) items remaining in stack.")

    let removeFormatting: Bool
    if stack.modifierFlags.isEmpty {
      removeFormatting = Defaults[.removeFormattingByDefault]
    } else {
      switch HistoryItemAction(stack.modifierFlags) {
      case .copy, .paste: removeFormatting = false
      case .pasteWithoutFormatting: removeFormatting = true
      case .unknown: return
      }
    }
    selectionTask?.cancel()
    selectionTask = Task { @MainActor in
      guard self.pasteStack === stack, !Task.isCancelled else { return }
      let copied = await Clipboard.shared.copyForSelection(item.item, removeFormatting: removeFormatting)
      if !copied, !Task.isCancelled, self.pasteStack === stack { self.interruptPasteStack() }
    }
  }

  func interruptPasteStack() {
    guard pasteStack != nil else {
      return
    }
    logger.info("Interrupting PasteStack")
    selectionTask?.cancel()
    pasteStack = nil
  }

  @MainActor
  func togglePin(_ item: HistoryItemDecorator?) {
    guard let item else { return }

    item.togglePin()

    let sortedItems = sorter.sort(all.map(\.item))
    if let currentIndex = all.firstIndex(of: item),
       let newIndex = sortedItems.firstIndex(of: item.item) {
      all.remove(at: currentIndex)
      all.insert(item, at: newIndex)
    }

    items = all

    searchQuery = ""
    updateUnpinnedShortcuts()
    NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    if item.isUnpinned {
      AppState.shared.navigator.scrollTarget = item.id
    }
  }

  @MainActor
  private func findSimilarItem(_ item: HistoryItem) -> HistoryItem? {
    let signatures = item.contentSignatures()
    let candidates = duplicateCandidates(for: item)
    guard !candidates.isEmpty else { return isModified(item) }
    if let duplicate = all.first(where: {
      candidates.contains($0.item.persistentModelID) && $0.item != item && $0.item.supersedes(signatures)
    }) {
      return duplicate.item
    }

    return isModified(item)
  }

  private func rebuildDuplicateIndex() {
    duplicateIndex.removeAll(keepingCapacity: true)
    duplicateRecords.removeAll(keepingCapacity: true)
    recordFingerprints.removeAll(keepingCapacity: true)
    all.forEach { indexDuplicateRecord($0.item) }
    duplicateIndexDirty = false
  }

  private func indexDuplicateRecord(_ item: HistoryItem) {
    removeDuplicateRecord(item)
    duplicateRecords[item.persistentModelID] = item
    for content in item.contents where !HistoryItem.transientTypes.contains(content.type) {
      let key = ContentFingerprint(type: content.type, digest: content.digest)
      duplicateIndex[key, default: []].insert(item.persistentModelID)
      recordFingerprints[item.persistentModelID, default: []].insert(key)
    }
  }

  private func removeDuplicateRecord(_ item: HistoryItem) {
    let id = item.persistentModelID
    duplicateRecords.removeValue(forKey: id)
    for key in recordFingerprints.removeValue(forKey: id) ?? [] {
      duplicateIndex[key]?.remove(id)
      if duplicateIndex[key]?.isEmpty == true { duplicateIndex.removeValue(forKey: key) }
    }
  }

  private func duplicateCandidates(for item: HistoryItem) -> Set<PersistentIdentifier> {
    var candidates: Set<PersistentIdentifier>?
    for content in item.contents where !HistoryItem.transientTypes.contains(content.type) {
      let key = ContentFingerprint(type: content.type, digest: content.digest)
      // Legacy records without a fingerprint still need byte verification.
      let unknown = duplicateIndex[ContentFingerprint(type: content.type, digest: nil)] ?? []
      let matching = (duplicateIndex[key] ?? []).union(unknown)
      if candidates == nil { candidates = matching } else { candidates?.formIntersection(matching) }
    }
    return candidates ?? Set(duplicateRecords.keys)
  }

  @MainActor
  @discardableResult
  func addPrepared(_ item: HistoryItem, preserving original: HistoryItem? = nil) async throws -> HistoryItemDecorator? {
    if original != nil { transformationImports += 1 }
    defer {
      if original != nil {
        transformationImports -= 1
        if transformationImports == 0 {
          let waiters = transformationImportWaiters
          transformationImportWaiters.removeAll()
          waiters.forEach { $0.resume() }
        }
      }
    }
    let originalText = original?.forceInsertText
    let generation = insertionGeneration
    let identity = ObjectIdentifier(item)
    pendingImports.insert(identity)
    var completed = false
    defer {
      pendingImports.remove(identity)
      if !completed, !item.isDeleted, item.modelContext != nil {
        deleteFromStorage(item)
        Storage.shared.saveOrReportError()
      }
    }
    if item.modelContext == nil { try insertIntoStorage(item, save: false) }
    for content in item.contents {
      try Task.checkCancellation()
      do {
        _ = try await content.externalizeInBackground()
      } catch {
        // Disk-full imports still retain the inline representation. Report the
        // failure without silently dropping the clipboard record.
        Storage.shared.report(error)
      }
    }
    try Task.checkCancellation()
    guard !item.isDeleted, item.modelContext != nil, generation == insertionGeneration else {
      return nil
    }
    try await prepareSearchText(for: item)
    if duplicateIndexDirty { rebuildDuplicateIndex() }
    let ids = original == nil ? duplicateCandidates(for: item) : []
    let candidates = ids.isEmpty ? [] : all.filter { ids.contains($0.item.persistentModelID) && $0.item != item }
    let snapshot = HistoryDuplicateSnapshot(item)
    var duplicate: HistoryItem?
    for candidate in candidates {
      let candidateSnapshot = HistoryDuplicateSnapshot(candidate.item)
      if await HistoryDuplicateWorker.shared.matches(snapshot, within: candidateSnapshot) {
        // Do not merge an edited/deleted candidate after the worker suspended.
        if !candidate.item.isDeleted, candidateSnapshot == HistoryDuplicateSnapshot(candidate.item) {
          duplicate = candidate.item
          break
        }
      }
    }
    try Task.checkCancellation()
    guard !item.isDeleted, generation == insertionGeneration else {
      return nil
    }
    if let original {
      guard !original.isDeleted, original.forceInsertText == originalText,
            all.contains(where: { $0.item === original }) else { throw TextTransformer.Failure.sourceChanged }
      guard original.pin != nil || Defaults[.size] >= 2 else { throw TextTransformer.Failure.historyCapacity }
    }
    let result = add(
      item, prepared: true, duplicate: original == nil ? duplicate ?? isModified(item) : nil,
      preserving: original
    )
    completed = true
    return result
  }

  @MainActor
  private func waitForTransformationImports() async {
    guard transformationImports > 0 else { return }
    // A refresh must not prune the source or publish a half-imported result.
    // Resume on commit/failure, without polling or blocking the main thread.
    await withCheckedContinuation { transformationImportWaiters.append($0) }
  }

  @MainActor
  func addTransformedText(_ text: String, preserving original: HistoryItem) async throws -> HistoryItemDecorator {
    guard !text.isEmpty else { throw TextTransformer.Failure.emptyOutput }
    guard original.pin != nil || Defaults[.size] >= 2 else { throw TextTransformer.Failure.historyCapacity }
    let item = HistoryItem()
    // Insert before setting relationships, including on macOS 14.
    try insertIntoStorage(item, save: false)
    item.contents = [HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data(text.utf8))]
    item.title = item.generateTitle()
    guard let result = try await addPrepared(item, preserving: original) else {
      throw TextTransformer.Failure.sourceChanged
    }
    try Storage.shared.saveChanges()
    return result
  }

  @MainActor
  private func needsSearchText(_ item: HistoryItem, forKey key: String) -> Bool {
    item.indexedTextKey != key || (item.indexedTextPath == nil && item.indexedText != "")
  }

  @MainActor
  private func prepareSearchText(for item: HistoryItem) async throws {
    guard let key = item.payloadKey, needsSearchText(item, forKey: key) else { return }
    let snapshot = HistorySearchSnapshot(item: item)
    let prepared: HistorySearchWorker.PreparedTextFile?
    do {
      prepared = try await searchWorker.prepareTextFile(for: snapshot)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      // The index is derived data. A full disk must not discard the original
      // clipboard import or a legacy inline index that is still searchable.
      Storage.shared.report(error)
      return
    }
    guard let prepared else { return }
    try attachPreparedSearchText(prepared, to: item, forKey: key)
  }

  @MainActor
  func attachPreparedSearchText(
    _ prepared: HistorySearchWorker.PreparedTextFile, to item: HistoryItem, forKey key: String
  ) throws {
    var attached = false
    defer {
      if let path = prepared.path {
        if !attached { HistoryContentFileStore.scheduleRemoval(at: path) }
        HistoryContentFileStore.finishWriting(path)
      }
    }
    try Task.checkCancellation()
    // A concurrent refresh may have finished indexing this same payload while
    // the worker was writing. Retire only the redundant result in that case.
    guard !item.isDeleted, item.modelContext != nil, item.payloadKey == key,
          needsSearchText(item, forKey: key) else { return }
    if let oldPath = item.indexedTextPath { HistoryContentFileStore.scheduleRemoval(at: oldPath) }
    item.indexedTextPath = prepared.path
    item.indexedTextKey = key
    item.indexedText = prepared.path == nil ? "" : nil
    attached = true
  }

  private func isModified(_ item: HistoryItem) -> HistoryItem? {
    if let modified = item.modified, sessionLog.keys.contains(modified) {
      return sessionLog[modified]
    }

    return nil
  }

  private func updateItems(_ newItems: [Search.SearchResult]) {
    items = newItems.map { result in
      let item = result.object
      item.highlight(searchQuery, result.ranges)

      return item
    }

    updateUnpinnedShortcuts()
  }

  private func restoreUnfilteredItems() {
    items = all.compactMap { item in
      guard !item.item.isDeleted else { return nil }
      if item.attributedTitle != nil { item.highlight("", []) }
      return item
    }
    updateUnpinnedShortcuts()
  }

  private func updateShortcuts() {
    for item in items {
      if let pin = item.item.pin {
        item.shortcuts = KeyShortcut.create(character: pin)
      }
    }

    updateUnpinnedShortcuts()
  }

  @MainActor
  private func updateTitle(item: HistoryItemDecorator, title: String) {
    item.title = title
    item.item.title = title
  }

  private func updateUnpinnedShortcuts() {
    var index = 1
    for item in items where item.isUnpinned && item.isVisible {
      if index <= 9 {
        item.shortcuts = KeyShortcut.create(character: String(index))
        index += 1
      } else if !item.shortcuts.isEmpty {
        item.shortcuts = []
      }
    }
  }
}
