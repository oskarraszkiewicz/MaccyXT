import AppKit
import Darwin
import Defaults
import KeyboardShortcuts
import SwiftData
import XCTest
@testable import Maccy

// Mirrors the persisted schema before payload files and prepared search text.
private enum LegacyHistorySchema {
  @Model
  final class HistoryItem {
    var application: String?
    var firstCopiedAt = Date.now
    var lastCopiedAt = Date.now
    var numberOfCopies = 1
    var pin: String?
    var title = ""
    @Relationship(deleteRule: .cascade, inverse: \HistoryItemContent.item)
    var contents: [HistoryItemContent] = []
    init(contents: [HistoryItemContent]) { self.contents = contents }
  }

  @Model
  final class HistoryItemContent {
    var type = ""
    var value: Data?
    @Relationship var item: HistoryItem?
    init(type: String, value: Data) { self.type = type; self.value = value }
  }
}

@MainActor
final class ReleaseReadinessTests: XCTestCase {
  func testUnitHostUsesNonPersistentShortcutDefaults() {
    XCTAssertTrue(AppDelegate.isUnitTesting)
    XCTAssertEqual(KeyboardShortcuts.Name.popup.rawValue, "MaccyTests.popup")
    XCTAssertEqual(KeyboardShortcuts.Name.popup.shortcut, KeyboardShortcuts.Shortcut(.c, modifiers: [.command, .shift]))
    let defaults = UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)
    XCTAssertNotNil(defaults["KeyboardShortcuts_MaccyTests.popup"])
  }

  func testRecoveryBlocksOrphanCleanupUntilTheReplacementOpens() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let database = root.appendingPathComponent("Storage.sqlite")
    let contents = root.appendingPathComponent("Contents")
    let original = Data("corrupt store".utf8)
    try original.write(to: database)
    XCTAssertThrowsError(try Storage.openHistory(database: database))
    let backup = try Storage.quarantineHistory(database: database, contents: contents)
    XCTAssertThrowsError(try Storage.openHistory(database: database)) { error in
      XCTAssertTrue(error is Storage.RecoveryError)
    }
    XCTAssertFalse(fm.fileExists(atPath: database.path))
    XCTAssertThrowsError(try Storage.openHistory(database: database, recoveringFrom: root))
    let fresh = try Storage.openHistory(database: database, recoveringFrom: backup)
    XCTAssertEqual(try fresh.mainContext.fetchCount(FetchDescriptor<HistoryItem>()), 0)
    XCTAssertFalse(fm.fileExists(atPath: Storage.recoveryMarker(for: database).path))
    XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent("Storage.sqlite")), original)
    XCTAssertNoThrow(try Storage.openHistory(database: database))
  }

  func testQuarantinePreservesCorruptDatabaseSidecarsAndPayloads() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let database = root.appendingPathComponent("Storage.sqlite")
    let contents = root.appendingPathComponent("Contents")
    try fm.createDirectory(at: contents, withIntermediateDirectories: false)
    let fixtures: [(String, Data)] = [
      ("Storage.sqlite", Data("not a sqlite database".utf8)),
      ("Storage.sqlite-wal", Data("wal".utf8)),
      ("Storage.sqlite-shm", Data("shm".utf8)),
      ("Storage.sqlite-journal", Data("journal".utf8)),
      ("Contents/payload", Data("payload".utf8))
    ]
    for (path, data) in fixtures { try data.write(to: root.appendingPathComponent(path)) }
    let unrelated = root.appendingPathComponent("unrelated")
    try Data("keep".utf8).write(to: unrelated)
    let backup = try Storage.quarantineHistory(database: database, contents: contents)
    XCTAssertTrue(fm.fileExists(atPath: Storage.recoveryMarker(for: database).path))
    XCTAssertFalse(fm.fileExists(atPath: database.path))
    XCTAssertFalse(fm.fileExists(atPath: contents.path))
    let attributes = try fm.attributesOfItem(atPath: backup.path)
    XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o700)
    for (path, data) in fixtures {
      XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent(path).path))
      XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent(path)), data)
    }
    XCTAssertEqual(try Data(contentsOf: unrelated), Data("keep".utf8))
    XCTAssertThrowsError(try Storage.quarantineHistory(database: database, contents: contents))
  }

  func testQuarantineFailureRestoresMovedFilesAndAllowsRetry() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let database = root.appendingPathComponent("Storage.sqlite")
    let wal = URL(fileURLWithPath: database.path + "-wal")
    let contents = root.appendingPathComponent("Contents")
    try Data("incompatible schema".utf8).write(to: database)
    try Data("wal".utf8).write(to: wal)
    var moves = 0
    XCTAssertThrowsError(try Storage.quarantineHistory(database: database, contents: contents, move: { source, destination in
      moves += 1
      if moves == 2 { throw CocoaError(.fileWriteNoPermission) }
      try fm.moveItem(at: source, to: destination)
    }))
    XCTAssertEqual(try Data(contentsOf: database), Data("incompatible schema".utf8))
    XCTAssertEqual(try Data(contentsOf: wal), Data("wal".utf8))
    XCTAssertFalse(fm.fileExists(atPath: Storage.recoveryMarker(for: database).path))
    let backup = try Storage.quarantineHistory(database: database, contents: contents)
    XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent(database.lastPathComponent)), Data("incompatible schema".utf8))
  }

  func testQuarantineKeepsRecoveryMarkerWhenRollbackCannotRestore() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let database = root.appendingPathComponent("Storage.sqlite")
    let wal = URL(fileURLWithPath: database.path + "-wal")
    try Data("original".utf8).write(to: database)
    try Data("wal".utf8).write(to: wal)
    var moves = 0
    XCTAssertThrowsError(try Storage.quarantineHistory(
      database: database, contents: root.appendingPathComponent("Contents"), move: { source, destination in
        moves += 1
        if moves == 2 {
          try Data("obstruction".utf8).write(to: database)
          throw CocoaError(.fileWriteNoPermission)
        }
        try fm.moveItem(at: source, to: destination)
      }
    ))
    let marker = Storage.recoveryMarker(for: database)
    let backup = URL(fileURLWithPath: try String(contentsOf: marker, encoding: .utf8))
    XCTAssertEqual(try Data(contentsOf: backup.appendingPathComponent(database.lastPathComponent)), Data("original".utf8))
    XCTAssertEqual(try Data(contentsOf: database), Data("obstruction".utf8))
    XCTAssertThrowsError(try Storage.quarantineHistory(database: database, contents: root.appendingPathComponent("Contents")))
  }

  func testTestHostDoesNotStartAutomaticUpdates() throws {
    XCTAssertTrue(AppDelegate.isTesting)
    let delegate = try XCTUnwrap(AppState.shared.appDelegate)
    XCTAssertFalse(delegate.updaterController.updater.canCheckForUpdates)
  }

  func testSharedUpdateMenuUsesSparkleController() throws {
    let delegate = try XCTUnwrap(AppState.shared.appDelegate)
    let item = UpdateCheckAction(controller: delegate.updaterController).menuItem(title: "Check for Updates")
    XCTAssertTrue(item.target === delegate.updaterController)
    XCTAssertEqual(item.action, NSSelectorFromString("checkForUpdates:"))
  }

  func testLegacyDatabaseMigratesPayloadsAndSearchTextAcrossRestart() async throws {
    guard AppDelegate.isTesting else {
      XCTFail("Migration fixtures must never use production storage")
      return
    }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("Legacy.sqlite")
    let text = String(repeating: "synthetic text ", count: 500) + "migration-needle"
    let image = try syntheticPNG()
    let copiedAt = Date(timeIntervalSince1970: 1_700_000_000)
    try autoreleasepool {
      let schema = Schema([LegacyHistorySchema.HistoryItem.self, LegacyHistorySchema.HistoryItemContent.self])
      let legacy = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url))
      let rich = LegacyHistorySchema.HistoryItem(contents: [
        .init(type: NSPasteboard.PasteboardType.string.rawValue, value: Data(text.utf8)),
        .init(type: NSPasteboard.PasteboardType.html.rawValue, value: Data("<b>synthetic rich text</b>".utf8))
      ])
      rich.title = "synthetic pinned text"
      rich.pin = "b"
      rich.application = "org.maccy.synthetic"
      rich.firstCopiedAt = copiedAt
      rich.lastCopiedAt = copiedAt.addingTimeInterval(60)
      rich.numberOfCopies = 7
      legacy.mainContext.insert(rich)
      let picture = LegacyHistorySchema.HistoryItem(contents: [
        .init(type: NSPasteboard.PasteboardType.png.rawValue, value: image)
      ])
      picture.title = "synthetic image"
      legacy.mainContext.insert(picture)
      try legacy.mainContext.save()
    }

    let migrated = try ModelContainer(for: HistoryItem.self, configurations: ModelConfiguration(url: url))
    let rows = try migrated.mainContext.fetch(FetchDescriptor<HistoryItem>())
    XCTAssertEqual(rows.count, 2)
    var paths: [String] = []
    defer { paths.forEach { try? FileManager.default.removeItem(atPath: $0) } }
    let worker = HistorySearchWorker()
    for row in rows {
      for content in row.contents {
        let externalized = try await content.externalizeInBackground()
        XCTAssertTrue(externalized)
        paths.append(try XCTUnwrap(content.storagePath))
      }
      let prepared = try await worker.prepareTextFile(for: HistorySearchSnapshot(item: row))
      row.indexedTextPath = prepared?.path
      row.indexedText = prepared?.path == nil ? "" : nil
      row.indexedTextKey = row.payloadKey
      if let path = prepared?.path {
        paths.append(path)
        HistoryContentFileStore.finishWriting(path)
      }
    }
    try migrated.mainContext.save()

    let reopened = try ModelContainer(for: HistoryItem.self, configurations: ModelConfiguration(url: url))
    let restored = try reopened.mainContext.fetch(FetchDescriptor<HistoryItem>())
    let pinned = try XCTUnwrap(restored.first { $0.pin == "b" })
    XCTAssertEqual(pinned.application, "org.maccy.synthetic")
    XCTAssertEqual(pinned.numberOfCopies, 7)
    XCTAssertEqual(pinned.firstCopiedAt, copiedAt)
    XCTAssertEqual(pinned.lastCopiedAt, copiedAt.addingTimeInterval(60))
    XCTAssertEqual(pinned.contents.count, 2)
    XCTAssertEqual(pinned.text, text)
    XCTAssertEqual(pinned.htmlData, Data("<b>synthetic rich text</b>".utf8))
    XCTAssertEqual(pinned.indexedTextKey, pinned.payloadKey)
    XCTAssertNil(pinned.indexedText)
    XCTAssertNotNil(pinned.indexedTextPath)
    XCTAssertTrue(restored.allSatisfy { $0.contents.allSatisfy { $0.value == nil && $0.digest != nil } })
    let pinnedID = UUID()
    let snapshots = restored.map { HistorySearchSnapshot(item: $0, id: $0 == pinned ? pinnedID : UUID()) }
    let found = await HistorySearchWorker().search("migration-needle", mode: .exact, within: snapshots)
    XCTAssertEqual(found.map(\.id), [pinnedID])
    let picture = try XCTUnwrap(restored.first { $0.hasImage })
    XCTAssertEqual(picture.imageData, image)
    let decorator = HistoryItemDecorator(picture)
    await decorator.sizeImages()
    XCTAssertNotNil(decorator.thumbnailImage)
    decorator.cleanupImages()
  }
}

extension HistoryTests {
  func testMaximumSyntheticHistoryReloadSearchAndThumbnails() async throws {
    try BenchmarkRun.skipUnlessEnabled()
    guard AppDelegate.isTesting else {
      XCTFail("Performance fixtures must never use production storage")
      return
    }
    Defaults[.size] = HistorySizeLimits.maximum
    let png = try syntheticPNG()
    for index in 0..<HistorySizeLimits.maximum {
      let isImage = index.isMultiple(of: 2)
      let text = String(repeating: "synthetic payload ", count: 350) + "needle-\(index) "
      let content = HistoryItemContent(
        type: (isImage ? NSPasteboard.PasteboardType.png : .string).rawValue,
        value: isImage ? png : Data(text.utf8)
      )
      let item = HistoryItem(contents: [content])
      Storage.shared.context.insert(item)
      XCTAssertTrue(content.externalize())
      item.title = isImage ? "" : "synthetic row \(index)"
      item.indexedText = isImage ? "" : text
      item.indexedTextKey = item.payloadKey
      if (index + 1).isMultiple(of: 500) { try Storage.shared.saveChanges() }
    }
    try Storage.shared.saveChanges()
    let clock = ContinuousClock()
    let baselineMemory = residentMiB()
    let start = clock.now
    try await history.load()
    let cold = start.duration(to: clock.now)
    XCTAssertEqual(history.all.count, HistorySizeLimits.maximum)
    let original = try XCTUnwrap(history.all.first)
    let warmStart = clock.now
    try await history.load()
    let warm = warmStart.duration(to: clock.now)
    XCTAssertTrue(history.all.first === original)
    let snapshots = history.all.map { HistorySearchSnapshot($0) }
    XCTAssertTrue(history.all.allSatisfy { $0.item.indexedText?.isEmpty != false })
    XCTAssertTrue(snapshots.allSatisfy { $0.preparedText?.isEmpty != false })
    let worker = HistorySearchWorker()
    let searchStart = clock.now
    let matches = await worker.search("needle-9999 ", mode: .exact, within: snapshots)
    let searchTime = searchStart.duration(to: clock.now)
    let repeatedSearchStart = clock.now
    let repeatedMatches = await worker.search("needle-9999 ", mode: .mixed, within: snapshots)
    let repeatedSearchTime = repeatedSearchStart.duration(to: clock.now)
    let loadedMemory = residentMiB()
    XCTAssertEqual(matches.count, 1)
    XCTAssertEqual(repeatedMatches.map(\.id), matches.map(\.id))
    let images = Array(history.all.filter { $0.item.hasImage }.prefix(20))
    let imagesStart = clock.now
    for image in images {
      image.ensureThumbnailImage()
      _ = await image.thumbnailImageGenerationTask?.result
    }
    let thumbnailTime = imagesStart.duration(to: clock.now)
    let thumbnailMemory = residentMiB()
    XCTAssertTrue(images.allSatisfy { $0.thumbnailImage != nil })
    XCTAssertTrue(images.allSatisfy { $0.previewImage == nil })
    let preview = await images.first?.asyncGetPreviewImage()
    XCTAssertNotNil(preview)
    history.cleanupImages()
    XCTAssertTrue(images.allSatisfy { $0.thumbnailImage == nil })
    print("Synthetic benchmark: rows=10000 images=5000 source=2048x2048, cold=\(cold), warm=\(warm), exactSearch=\(searchTime), repeatedMixedSearch=\(repeatedSearchTime), thumbnails20=\(thumbnailTime)")
    print("Synthetic benchmark resident MiB: fixture=\(baselineMemory), loaded=\(loadedMemory), thumbnails=\(thumbnailMemory), released=\(residentMiB())")
  }
}

@MainActor
private func syntheticPNG() throws -> Data {
  let bitmap = try XCTUnwrap(NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 2_048, pixelsHigh: 2_048, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0
  ))
  let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = context
  NSColor.systemBlue.setFill()
  NSRect(x: 0, y: 0, width: 2_048, height: 2_048).fill()
  NSGraphicsContext.restoreGraphicsState()
  return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
}

private func residentMiB() -> UInt64 {
  var info = mach_task_basic_info()
  var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
  let result = withUnsafeMutablePointer(to: &info) { pointer in
    pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
      task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
    }
  }
  return result == KERN_SUCCESS ? info.resident_size / 1_048_576 : 0
}
