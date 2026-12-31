import AppKit
import Foundation

struct HistoryTextPreviewSnapshot: Sendable {
  private static let previewLength = 2_000
  // String.displaySafeShortened may inspect four UTF-16 units per output unit.
  // Reserve four UTF-8 bytes per such unit, then a few bytes for a scalar that
  // crosses the limit. File-URL output uses the same 8,000 UTF-16-unit budget.
  private static let textInputUTF16Limit = previewLength * 4
  private static let textReadLimit = textInputUTF16Limit * 4
  private static let rtfReadLimit = 2 * 1024 * 1024
  private static let fileURLReadLimit = 64 * 1024

  struct Content: Sendable {
    let type: String
    let source: ImageThumbnailSource?
  }

  let contents: [Content]
  let title: String

  func text() -> String {
    func firstContent(_ types: [NSPasteboard.PasteboardType]) -> Content? {
      contents.first { types.contains(NSPasteboard.PasteboardType($0.type)) }
    }

    // Presence is represented by snapshot metadata. Never load an image payload
    // just to decide whether this clipboard entry is a universal-text item.
    let universalText = firstContent([.universalClipboard])?.source != nil
      && firstContent([.html, .tiff, .png, .jpeg, .rtf, .string, .heic])?.source != nil
    if !universalText {
      var paths = ""
      var foundURL = false
      var pathLength = 0
      for content in contents where content.type == NSPasteboard.PasteboardType.fileURL.rawValue {
        guard let data = content.source?.read(upTo: Self.fileURLReadLimit),
              let url = URL(dataRepresentation: data, relativeTo: nil, isAbsolute: true),
              let path = url.absoluteString.removingPercentEncoding else { continue }
        if foundURL {
          paths.append("\n")
          pathLength += 1
        }
        paths.append(path)
        pathLength += path.utf16.count
        foundURL = true
        if pathLength >= Self.textInputUTF16Limit { break }
      }
      if foundURL { return paths.displaySafeShortened(to: Self.previewLength) }
    }
    if let source = firstContent([.string])?.source,
       let text = Self.boundedUTF8Text(from: source), !text.isEmpty {
      return text.displaySafeShortened(to: Self.previewLength)
    }
    if let data = firstContent([.rtf])?.source?.read(upTo: Self.rtfReadLimit),
       let text = NSAttributedString(rtf: data, documentAttributes: nil)?.string, !text.isEmpty {
      return text.displaySafeShortened(to: Self.previewLength)
    }
    return title.displaySafeShortened(to: Self.previewLength)
  }

  private static func boundedUTF8Text(from source: ImageThumbnailSource) -> String? {
    let data: Data
    let isTruncated: Bool
    let boundaryReadLimit = textReadLimit + 4
    switch source {
    case .data(let sourceData):
      isTruncated = sourceData.count > boundaryReadLimit
      data = Data(sourceData.prefix(boundaryReadLimit))
    case .file(let url):
      guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
      defer { try? handle.close() }
      guard let prefix = try? handle.read(upToCount: boundaryReadLimit + 1) else { return nil }
      isTruncated = prefix.count > boundaryReadLimit
      data = Data(prefix.prefix(boundaryReadLimit))
    }

    // A bounded prefix can end within a UTF-8 scalar. Remove only up to three
    // trailing bytes, and only when we know the source continues and they form
    // a valid incomplete scalar. Malformed complete data still falls back.
    if let text = String(data: data, encoding: .utf8) { return text }
    guard isTruncated, let trimCount = incompleteUTF8SuffixLength(in: data) else { return nil }
    return String(data: data.prefix(data.count - trimCount), encoding: .utf8)
  }

  private static func incompleteUTF8SuffixLength(in data: Data) -> Int? {
    guard !data.isEmpty else { return nil }
    for suffixLength in 1...min(3, data.count) {
      let bytes = Array(data.suffix(suffixLength))
      guard let lead = bytes.first else { continue }
      let requiredLength: Int
      switch lead {
      case 0xC2...0xDF: requiredLength = 2
      case 0xE0...0xEF: requiredLength = 3
      case 0xF0...0xF4: requiredLength = 4
      default: continue
      }
      guard bytes.count < requiredLength else { continue }
      var valid = true
      for index in 1..<bytes.count {
        let byte = bytes[index]
        guard (0x80...0xBF).contains(byte) else { valid = false; break }
        if index == 1 {
          if lead == 0xE0 && byte < 0xA0 { valid = false }
          if lead == 0xED && byte > 0x9F { valid = false }
          if lead == 0xF0 && byte < 0x90 { valid = false }
          if lead == 0xF4 && byte > 0x8F { valid = false }
        }
      }
      if valid { return bytes.count }
    }
    return nil
  }
}

final class HistoryTextPreviewLoader: Sendable {
  static let shared = HistoryTextPreviewLoader()
  typealias Renderer = @Sendable (HistoryTextPreviewSnapshot) -> String

  private let queue: OperationQueue
  private let render: Renderer

  init(queue: OperationQueue = OperationQueue(), render: @escaping Renderer = { $0.text() }) {
    self.queue = queue
    self.render = render
    queue.name = "xyz.raszkiewicz.MaccyExtended.TextPreviews"
    queue.qualityOfService = .userInitiated
    queue.maxConcurrentOperationCount = 1
  }

  func text(from snapshot: HistoryTextPreviewSnapshot) async -> String? {
    let operation = TextPreviewOperation(snapshot: snapshot, render: render)
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        operation.setContinuation(continuation)
        if Task.isCancelled { operation.cancel() }
        queue.addOperation(operation)
      }
    } onCancel: {
      operation.cancel()
    }
  }
}

// Cancellation resumes the awaiting view immediately, and releases queued
// payloads even if another RTF conversion is still occupying the worker.
private final class TextPreviewOperation: Operation, @unchecked Sendable {
  private let lock = NSLock()
  private var snapshot: HistoryTextPreviewSnapshot?
  private var continuation: CheckedContinuation<String?, Never>?
  private var completed = false
  private let render: HistoryTextPreviewLoader.Renderer

  init(snapshot: HistoryTextPreviewSnapshot, render: @escaping HistoryTextPreviewLoader.Renderer) {
    self.snapshot = snapshot
    self.render = render
    super.init()
  }

  override func main() {
    let snapshot = lock.withLock {
      let snapshot = self.snapshot
      self.snapshot = nil
      return snapshot
    }
    guard let snapshot, !isCancelled else { finish(nil); return }
    let result = autoreleasepool { render(snapshot) }
    finish(isCancelled ? nil : result)
  }

  func setContinuation(_ continuation: CheckedContinuation<String?, Never>) {
    let completed = lock.withLock {
      if self.completed { return true }
      self.continuation = continuation
      return false
    }
    if completed { continuation.resume(returning: nil) }
  }

  override func cancel() {
    super.cancel()
    finish(nil)
  }

  private func finish(_ result: String?) {
    let continuation = lock.withLock {
      guard !completed else { return nil as CheckedContinuation<String?, Never>? }
      completed = true
      snapshot = nil
      let continuation = self.continuation
      self.continuation = nil
      return continuation
    }
    continuation?.resume(returning: isCancelled ? nil : result)
  }
}
