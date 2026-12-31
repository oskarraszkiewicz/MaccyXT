import Darwin
import Foundation

/// No-follow, bounded access to a local integration directory.
///
/// Both apps keep their own application-support directory, error mapping and
/// parents; only the file primitives are shared so the access rules cannot
/// drift apart between the copies.
enum IntegrationFileReader {
  enum ReadError: Error {
    case unavailable
    case tooLarge
  }

  /// Opens an application-support root. `strictRoot` also rejects symlinked
  /// path components, which callers use before walking into app-owned data.
  static func openDirectory(_ path: String, strictRoot: Bool = false) -> Int32? {
    let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | (strictRoot ? O_NOFOLLOW_ANY : O_NOFOLLOW)
    let fd = open(path, flags)
    return fd >= 0 ? fd : nil
  }

  /// Opens `<application support>/<appDirectoryName>/Integrations`.
  static func openIntegrations(in applicationSupportDirectory: URL, appDirectoryName: String,
                               strictRoot: Bool = false) -> Int32? {
    guard let root = openDirectory(applicationSupportDirectory.path, strictRoot: strictRoot) else { return nil }
    defer { close(root) }
    guard let app = openChildDirectory(appDirectoryName, of: root) else { return nil }
    defer { close(app) }
    return openChildDirectory("Integrations", of: app)
  }

  static func openChildDirectory(_ name: String, of parent: Int32) -> Int32? {
    let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    return fd >= 0 ? fd : nil
  }

  /// Opens a file candidate without following a final symlink and without
  /// blocking on a FIFO. Callers own the descriptor.
  static func openFile(_ name: String, in directory: Int32) -> Int32? {
    let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    return fd >= 0 ? fd : nil
  }

  /// Reads a regular file descriptor up to `limit` bytes. The size is checked
  /// with `fstat` before reading and enforced again per chunk.
  static func readRegularFile(_ fd: Int32, limit: Int, singleLink: Bool = false,
                              checkCancellation: () throws -> Void = {}) throws -> Data {
    var info = stat()
    guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
          !singleLink || info.st_nlink == 1,
          info.st_size >= 0 else { throw ReadError.unavailable }
    guard info.st_size <= limit else { throw ReadError.tooLarge }
    var data = Data()
    data.reserveCapacity(Int(info.st_size))
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      try checkCancellation()
      let capacity = min(buffer.count, limit - data.count + 1)
      guard capacity > 0 else { throw ReadError.tooLarge }
      let count = Darwin.read(fd, &buffer, capacity)
      if count == 0 { return data }
      if count < 0 {
        if errno == EINTR { continue }
        throw ReadError.unavailable
      }
      guard data.count + count <= limit else { throw ReadError.tooLarge }
      data.append(contentsOf: buffer[..<count])
    }
  }

  /// Opens, validates, reads and closes one integration file.
  static func readFile(_ name: String, from directory: Int32, limit: Int,
                       singleLink: Bool = false) -> Data? {
    guard let fd = openFile(name, in: directory) else { return nil }
    defer { close(fd) }
    return try? readRegularFile(fd, limit: limit, singleLink: singleLink)
  }

  /// Chunked reader for callers that already hold a handle.
  static func read(_ handle: FileHandle, limit: Int) throws -> Data {
    var data = Data()
    while data.count <= limit {
      guard let chunk = try handle.read(upToCount: min(1_048_576, limit + 1 - data.count)),
            !chunk.isEmpty else { return data }
      data.append(chunk)
    }
    throw ReadError.tooLarge
  }
}
