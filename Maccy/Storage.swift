import AppKit
import Darwin
import Foundation
import SwiftData
import os

@MainActor
class Storage {
  static let shared = Storage()

  var container: ModelContainer
  var context: ModelContext { container.mainContext }
  private let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "xyz.raszkiewicz.MaccyExtended",
    category: "Storage"
  )

  func saveChanges(commit: (ModelContext) throws -> Void = { try $0.save() }) throws {
    context.processPendingChanges()
    try commit(context)

    // Only a successful commit permits deleting old payload files. Checking
    // references also protects files restored by a ModelContext rollback.
    let pendingPaths = HistoryContentFileStore.pendingRemovalPaths
    guard !pendingPaths.isEmpty else { return }
    do {
      // Bound both the SQL IN clause and the fetched rows to the files being
      // retired, rather than materializing every payload on every save.
      var referencedPaths = Set<String>()
      let paths = Array(pendingPaths)
      for start in stride(from: 0, to: paths.count, by: 100) {
        let batch = Array(Set(paths[start..<min(start + 100, paths.count)].flatMap {
          HistoryContentFileStore.referencePaths(for: $0)
        }))
        let descriptor = FetchDescriptor<HistoryItemContent>(predicate: #Predicate { content in
          if let path = content.storagePath {
            return batch.contains(path)
          } else {
            return false
          }
        })
        referencedPaths.formUnion(try context.fetch(descriptor).compactMap(\.storagePath).map {
          HistoryContentFileStore.canonicalPath($0)
        })
        let indexDescriptor = FetchDescriptor<HistoryItem>(predicate: #Predicate { item in
          if let path = item.indexedTextPath { return batch.contains(path) } else { return false }
        })
        referencedPaths.formUnion(try context.fetch(indexDescriptor).compactMap(\.indexedTextPath).map {
          HistoryContentFileStore.canonicalPath($0)
        })
      }
      for path in pendingPaths where !referencedPaths.contains(HistoryContentFileStore.canonicalPath(path))
        && !HistoryContentFileStore.isBeingWritten(path) {
        try HistoryContentFileStore.finishRemoval(at: path)
      }
    } catch {
      // The database has committed. Cleanup failure must not make callers
      // roll back their UI to records that no longer exist.
      reportCleanupError(error)
    }
  }

  @discardableResult
  func saveOrReportError() -> Bool {
    do {
      try saveChanges()
      return true
    } catch {
      report(error)
      return false
    }
  }

  func report(_ error: Error) {
    logger.error("History storage operation failed: \(String(reflecting: error))")
    AppState.shared.appDelegate?.showToast(
      String(localized: "Could not save clipboard history. Check available disk space and permissions.")
    )
  }

  private func reportCleanupError(_ error: Error) {
    logger.error("Could not remove unused history payloads: \(String(reflecting: error))")
    AppState.shared.appDelegate?.showToast(
      String(localized: "Some clipboard files could not be removed. Check file permissions.")
    )
  }

  func formattedSize() async -> String {
    // In-memory tests must not even inspect the production database metadata.
    await Self.formattedSize(database: AppDelegate.isTesting ? nil : url, directory: HistoryContentFileStore.directory)
  }

  nonisolated static func formattedSize(database: URL?, directory: URL) async -> String {
    guard !Task.isCancelled else { return "" }
    let databaseSize = Int64((try? database?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    let contentSize = (try? FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: [.fileSizeKey],
      options: [.skipsHiddenFiles]
    ).reduce(Int64(0)) { total, file in
      total + Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }) ?? 0
    let size = databaseSize + contentSize

    guard size > 1 else {
      return ""
    }

    return ByteCountFormatter().string(fromByteCount: size)
  }

  private let url = URL.applicationSupportDirectory.appending(path: "Maccy/Storage.sqlite")

  init() {
    if AppDelegate.isTesting {
      do {
        container = try ModelContainer(for: HistoryItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        return
      } catch {
        // A test host must never present the production recovery workflow.
        logger.fault("Could not open in-memory history: \(String(reflecting: error))")
        exit(EXIT_FAILURE)
      }
    }
    let marker = Self.recoveryMarker(for: url)
    var pendingRecovery: URL?
    while true {
      do {
        container = try Self.openHistory(database: url, recoveringFrom: pendingRecovery)
        return
      } catch RecoveryError.interrupted {
        Self.showInterruptedRecovery(marker: marker)
        exit(EXIT_FAILURE)
      } catch {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = NSLocalizedString("Clipboard history could not be opened", comment: "")
        alert.informativeText = NSLocalizedString("Check available disk space and permissions, then try again. Your history has not been deleted.", comment: "") + "\n\n" + error.localizedDescription
        alert.addButton(withTitle: NSLocalizedString("Try Again", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Quit", comment: ""))
        if pendingRecovery == nil {
          alert.addButton(withTitle: NSLocalizedString("Back Up and Start Fresh…", comment: ""))
        }
        switch alert.runModal() {
        case .alertFirstButtonReturn: continue
        case .alertThirdButtonReturn where pendingRecovery == nil:
          let confirmation = NSAlert()
          confirmation.alertStyle = .warning
          confirmation.messageText = NSLocalizedString("Start with an empty clipboard history?", comment: "")
          confirmation.informativeText = NSLocalizedString("The current database and clipboard files will be moved to a backup folder. You can restore them later after quitting the app.", comment: "")
          confirmation.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
          confirmation.addButton(withTitle: NSLocalizedString("Back Up and Start Fresh", comment: ""))
          guard confirmation.runModal() == .alertSecondButtonReturn else { continue }
          do {
            let backup = try Self.quarantineHistory(database: url, contents: HistoryContentFileStore.directory)
            pendingRecovery = backup
            let notice = NSAlert()
            notice.messageText = NSLocalizedString("Clipboard history backed up", comment: "")
            notice.informativeText = NSLocalizedString("Your previous history was saved here:", comment: "") + "\n\n" + backup.path
            notice.addButton(withTitle: NSLocalizedString("OK", comment: ""))
            notice.runModal()
          } catch {
            let failure = NSAlert()
            failure.alertStyle = .critical
            failure.messageText = NSLocalizedString("Could not back up clipboard history", comment: "")
            failure.informativeText = NSLocalizedString("History recovery could not be completed. Check the backup location and file permissions before trying again.", comment: "") + "\n\n" + marker.path + "\n" + ((try? String(contentsOf: marker, encoding: .utf8)) ?? "") + "\n\n" + error.localizedDescription
            failure.addButton(withTitle: NSLocalizedString("Quit", comment: ""))
            failure.runModal()
            exit(EXIT_FAILURE)
          }
        default: exit(EXIT_FAILURE)
        }
      }
    }
  }

  enum RecoveryError: Error { case interrupted }

  static func openHistory(database: URL, recoveringFrom backup: URL? = nil) throws -> ModelContainer {
    let marker = recoveryMarker(for: database)
    if let backup {
      guard (try? String(contentsOf: marker, encoding: .utf8)) == backup.path,
            FileManager.default.fileExists(atPath: backup.path) else { throw RecoveryError.interrupted }
    } else if FileManager.default.fileExists(atPath: marker.path) {
      // Do not create a new store and allow an orphan sweep after a crash.
      throw RecoveryError.interrupted
    }
    let opened = try ModelContainer(for: HistoryItem.self, configurations: ModelConfiguration(url: database))
    if backup != nil { try FileManager.default.removeItem(at: marker) }
    return opened
  }

  static func recoveryMarker(for database: URL) -> URL {
    database.deletingLastPathComponent().appendingPathComponent("Storage.recovery-in-progress")
  }

  /// Moves only the active store and its payload directory. The marker remains
  /// until a replacement is opened, preventing a crash from causing a sweep.
  @discardableResult
  static func quarantineHistory(database: URL, contents: URL, fileManager: FileManager = .default,
                                move: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }) throws -> URL {
    let parent = database.deletingLastPathComponent()
    let marker = recoveryMarker(for: database)
    guard !fileManager.fileExists(atPath: marker.path) else {
      throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: marker.path])
    }
    let backup = parent.appendingPathComponent("History Backup \(UUID().uuidString)", isDirectory: true)
    try fileManager.createDirectory(at: backup, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    try Data(backup.path.utf8).write(to: marker, options: .withoutOverwriting)
    let paths = [database] + ["-wal", "-shm", "-journal"].map { URL(fileURLWithPath: database.path + $0) } + [contents]
    var moved: [(URL, URL)] = []
    do {
      for source in paths where fileManager.fileExists(atPath: source.path) {
        let destination = backup.appendingPathComponent(source.lastPathComponent)
        try move(source, destination)
        moved.append((source, destination))
      }
    } catch {
      var rollbackSucceeded = true
      for (source, destination) in moved.reversed() {
        do { try fileManager.moveItem(at: destination, to: source) } catch { rollbackSucceeded = false }
      }
      if rollbackSucceeded { try? fileManager.removeItem(at: marker) }
      throw error
    }
    return backup
  }

  private static func showInterruptedRecovery(marker: URL) {
    let alert = NSAlert()
    alert.alertStyle = .critical
    alert.messageText = NSLocalizedString("Clipboard history recovery was interrupted", comment: "")
    alert.informativeText = NSLocalizedString("Quit and restore the database and clipboard files from the backup before removing the recovery marker. No history cleanup will run.", comment: "") + "\n\n" + marker.path + "\n" + ((try? String(contentsOf: marker, encoding: .utf8)) ?? "")
    alert.addButton(withTitle: NSLocalizedString("Quit", comment: ""))
    alert.runModal()
  }

  func cleanupOrphanedContents() throws -> Int {
    let descriptor = FetchDescriptor<HistoryItemContent>(
      predicate: #Predicate { $0.item == nil }
    )
    let count = try context.fetchCount(descriptor)
    if count > 0 {
      try context.delete(
        model: HistoryItemContent.self,
        where: #Predicate { $0.item == nil }
      )
    }

    // Save even when there are no orphan records: payload references may have
    // changed since the last commit. Never sweep against uncommitted state.
    try saveChanges()

    do {
      var referencedPaths = Set(try context.fetch(FetchDescriptor<HistoryItemContent>()).compactMap(\.storagePath).map {
        HistoryContentFileStore.canonicalPath($0)
      })
      referencedPaths.formUnion(try context.fetch(FetchDescriptor<HistoryItem>()).compactMap(\.indexedTextPath).map {
        HistoryContentFileStore.canonicalPath($0)
      })
      if FileManager.default.fileExists(atPath: HistoryContentFileStore.directory.path) {
        let files = try FileManager.default.contentsOfDirectory(
          at: HistoryContentFileStore.directory,
          includingPropertiesForKeys: nil,
          options: [.skipsHiddenFiles]
        )
        for file in files where !referencedPaths.contains(HistoryContentFileStore.canonicalPath(file.path))
          && !HistoryContentFileStore.isBeingWritten(file.path) {
          try FileManager.default.removeItem(at: file)
        }
      }
    } catch {
      reportCleanupError(error)
    }

    return count
  }
}
