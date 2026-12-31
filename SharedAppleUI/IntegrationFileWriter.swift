import Darwin
import Foundation

/// Same-directory temporary write with an atomic rename commit.
///
/// The temporary file is private (`0o600`), created exclusively and never
/// follows a symlink. Callers keep their own validation and error mapping.
enum IntegrationFileWriter {
  enum WriteError: Error {
    case unavailable
  }

  /// Writes `parts` to `name` in `directory`. `exclusive` refuses to replace
  /// an existing destination. `beforeCommit` runs after the data is written
  /// and before the rename, so callers can re-check a raced destination.
  static func write(_ parts: [Data], to name: String, relativeTo directory: Int32,
                    temporaryPrefix: String, exclusive: Bool,
                    syncToDisk: Bool = false,
                    beforeCommit: () throws -> Void = {}) throws {
    let temporary = ".\(temporaryPrefix)-\(UUID().uuidString).tmp"
    let fd = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw WriteError.unavailable }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer {
      try? file.close()
      _ = unlinkat(directory, temporary, 0)
    }
    do {
      for part in parts { try file.write(contentsOf: part) }
      if syncToDisk, fsync(fd) != 0 { throw WriteError.unavailable }
      try file.close()
      try beforeCommit()
      let status = exclusive
        ? renameatx_np(directory, temporary, directory, name, UInt32(RENAME_EXCL))
        : renameat(directory, temporary, directory, name)
      guard status == 0 else { throw WriteError.unavailable }
    } catch {
      throw WriteError.unavailable
    }
  }
}
