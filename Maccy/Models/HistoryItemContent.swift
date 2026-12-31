import Foundation
import CryptoKit
import SwiftData

enum HistoryContentFileStore {
  private static let cleanupLock = NSLock()
  private static var pendingRemoval: Set<String> = []
  private static var writesInProgress: Set<String> = []

  static func canonicalPath(_ path: String) -> String {
    URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
  }

  static func referencePaths(for path: String) -> Set<String> {
    let canonical = canonicalPath(path)
    var paths: Set<String> = [path, canonical]
    let url = URL(fileURLWithPath: canonical)
    if url.deletingLastPathComponent().path == canonicalPath(directory.path) {
      paths.insert(directory.appendingPathComponent(url.lastPathComponent).path)
    }
    return paths
  }

  static func isBeingWritten(_ path: String) -> Bool {
    let path = canonicalPath(path)
    cleanupLock.lock()
    defer { cleanupLock.unlock() }
    return writesInProgress.contains(path)
  }

  static func finishWriting(_ path: String) {
    let path = canonicalPath(path)
    cleanupLock.lock()
    defer { cleanupLock.unlock() }
    writesInProgress.remove(path)
  }

  static func scheduleRemoval(at path: String) {
    cleanupLock.lock()
    defer { cleanupLock.unlock() }
    pendingRemoval.insert(path)
  }

  static var pendingRemovalPaths: Set<String> {
    cleanupLock.lock()
    defer { cleanupLock.unlock() }
    return pendingRemoval
  }

  static func finishRemoval(at path: String) throws {
    if FileManager.default.fileExists(atPath: path) {
      try FileManager.default.removeItem(atPath: path)
    }
    cleanupLock.lock()
    defer { cleanupLock.unlock() }
    pendingRemoval.remove(path)
  }

  static let directory: URL = {
    if AppDelegate.isTesting {
      // Each test process owns its payload directory, just as it owns its
      // in-memory database. Never sweep the user's files with a test database.
      return FileManager.default.temporaryDirectory
        .appending(path: "MaccyTests-\(UUID().uuidString)/Contents", directoryHint: .isDirectory)
    }
    return URL.applicationSupportDirectory.appending(path: "Maccy/Contents", directoryHint: .isDirectory)
  }()

  static func url(for id: UUID) -> URL {
    directory.appendingPathComponent(id.uuidString, isDirectory: false).resolvingSymlinksInPath()
  }

  static func write(_ data: Data, for id: UUID) throws -> URL {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = url(for: id)
    cleanupLock.lock()
    writesInProgress.insert(url.path)
    cleanupLock.unlock()
    do {
      try data.write(to: url, options: .atomic)
    } catch {
      finishWriting(url.path)
      throw error
    }
    // The caller releases this lease after attaching the path to its model.
    // A concurrent orphan sweep must not delete an in-flight migration.
    return url
  }

  static func read(from path: String) -> Data? {
    try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
  }
}

private actor HistoryPayloadWriter {
  static let shared = HistoryPayloadWriter()

  func write(_ data: Data) throws -> (path: String, digest: Data) {
    let path = try HistoryContentFileStore.write(data, for: UUID()).path
    return (path, Data(SHA256.hash(data: data)))
  }

  func digest(at path: String) -> Data? {
    HistoryContentFileStore.read(from: path).map { Data(SHA256.hash(data: $0)) }
  }
}

@Model
class HistoryItemContent {
  var type: String = ""
  // Kept for automatic migration from older databases. New payloads are moved
  // to a separate file as soon as the item is inserted into the history.
  private(set) var value: Data?
  var storagePath: String?
  var digest: Data?

  @Relationship
  var item: HistoryItem?

  init(type: String, value: Data? = nil) {
    self.type = type
    self.value = value
  }

  var data: Data? {
    if let value {
      return value
    }

    guard let storagePath else {
      return nil
    }

    return HistoryContentFileStore.read(from: storagePath)
  }

  var hasStoredData: Bool {
    if value != nil {
      return true
    }

    guard let storagePath else {
      return false
    }

    return FileManager.default.fileExists(atPath: storagePath)
  }

  struct Signature {
    let type: String
    let data: Data?
    let digest: Data?
  }

  func signature() -> Signature {
    let payload = data
    if digest == nil { digest = payload.map { Data(SHA256.hash(data: $0)) } }
    return Signature(type: type, data: payload, digest: payload == nil ? nil : digest)
  }

  func matches(_ signature: Signature) -> Bool {
    guard type == signature.type, let expectedData = signature.data else { return false }
    // Hashes reject non-matches without reopening payload files. Always verify
    // bytes before merging records, including the unlikely hash-collision case.
    if digest == nil, let payload = data { digest = Data(SHA256.hash(data: payload)) }
    guard digest == signature.digest else { return false }
    guard let storedData = data else { return false }
    return storedData == expectedData
  }

  @discardableResult
  func externalize() -> Bool {
    guard let value else {
      return false
    }

    do {
      let newPath = try HistoryContentFileStore.write(value, for: UUID()).path
      defer { HistoryContentFileStore.finishWriting(newPath) }
      let fingerprint = digest ?? Data(SHA256.hash(data: value))
      if let storagePath { HistoryContentFileStore.scheduleRemoval(at: storagePath) }
      storagePath = newPath
      self.value = nil
      digest = fingerprint
      return true
    } catch {
      return false
    }
  }

  @MainActor
  func externalizeInBackground() async throws -> Bool {
    guard let value else {
      guard digest == nil, let path = storagePath else { return false }
      let fingerprint = await HistoryPayloadWriter.shared.digest(at: path)
      guard !isDeleted, modelContext != nil, storagePath == path, self.value == nil else { return false }
      digest = fingerprint
      return fingerprint != nil
    }
    let oldPath = storagePath
    let written = try await HistoryPayloadWriter.shared.write(value)
    defer { HistoryContentFileStore.finishWriting(written.path) }
    // The user may edit or delete this record while the disk write is pending.
    guard !isDeleted, modelContext != nil, self.value == value, storagePath == oldPath else {
      HistoryContentFileStore.scheduleRemoval(at: written.path)
      return false
    }
    if let oldPath { HistoryContentFileStore.scheduleRemoval(at: oldPath) }
    storagePath = written.path
    self.value = nil
    digest = written.digest
    return true
  }

  func replaceData(_ data: Data?) {
    // Never overwrite a file referenced by the committed database. Keep the
    // old payload available if saving the replacement fails or is rolled back.
    if let storagePath {
      HistoryContentFileStore.scheduleRemoval(at: storagePath)
    }
    storagePath = nil
    value = data
    digest = nil
  }

  func removeStoredData() {
    scheduleFileRemoval()
    storagePath = nil
    value = nil
    digest = nil
  }

  func scheduleFileRemoval() {
    if let storagePath {
      HistoryContentFileStore.scheduleRemoval(at: storagePath)
    }
  }
}
