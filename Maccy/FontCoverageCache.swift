import CryptoKit
import Darwin
import Foundation

/// One disposable bitmap per app, validated on first use in each process.
struct FontCoverageCache {
  let url: URL
  private let fingerprint: Data

  init?(url: URL, names: [String], fontURLs: [URL],
        systemVersion: String = ProcessInfo.processInfo.operatingSystemVersionString) {
    guard !names.isEmpty, !fontURLs.isEmpty, fontURLs.allSatisfy(\.isFileURL) else { return nil }
    // The enabled faces can change without changes to the files, and a font
    // can be replaced without changing its PostScript name.
    var manifest = systemVersion + "\0" + names.sorted().joined(separator: "\0") + "\0\0"
    for path in Set(fontURLs.map(\.path)).sorted() {
      var info = stat()
      guard stat(path, &info) == 0 else { return nil }
      let modified = info.st_mtimespec
      manifest += "\(path)\0\(info.st_ino):\(info.st_size):\(modified.tv_sec):\(modified.tv_nsec)\0"
    }
    self.url = url
    fingerprint = Data(SHA256.hash(data: Data(manifest.utf8)))
  }

  func load(orBuild build: () -> CharacterSet) -> CharacterSet {
    if let cached = read() { return cached }
    let coverage = build()
    let bitmap = coverage.bitmapRepresentation
    let checksum = Data(SHA256.hash(data: fingerprint + bitmap))
    do {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try (checksum + bitmap).write(to: url, options: .atomic)
    } catch {
      // The picker must also work without a writable cache directory.
    }
    return coverage
  }

  private func read() -> CharacterSet? {
    // CFCharacterSet requires an 8 KiB BMP followed by up to 16 numbered
    // supplementary planes. Never pass malformed plane indices to CoreFoundation.
    let plane = 8_192
    let header = SHA256.byteCount
    let limit = header + plane + 16 * (plane + 1)
    guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? file.close() }
    guard let data = try? file.read(upToCount: limit + 1),
          (header + plane...limit).contains(data.count),
          (data.count - header - plane).isMultiple(of: plane + 1) else { return nil }
    let bitmap = Data(data.dropFirst(header))
    guard data.prefix(header).elementsEqual(SHA256.hash(data: fingerprint + bitmap)) else { return nil }
    for offset in stride(from: plane, to: bitmap.count, by: plane + 1) {
      guard (1...16).contains(bitmap[offset]) else { return nil }
    }
    return CharacterSet(bitmapRepresentation: bitmap)
  }
}
