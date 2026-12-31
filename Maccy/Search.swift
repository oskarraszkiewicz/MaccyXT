import AppKit
import Defaults
import Fuse

class Search {
  enum Mode: String, CaseIterable, Identifiable, CustomStringConvertible, Defaults.Serializable, Sendable {
    case exact, fuzzy, regexp, mixed

    var id: Self { self }
    var description: String {
      let key: String
      switch self {
      case .exact: key = "Exact"
      case .fuzzy: key = "Fuzzy"
      case .regexp: key = "Regex"
      case .mixed: key = "Mixed"
      }
      return NSLocalizedString(key, tableName: "GeneralSettings", comment: "")
    }
  }

  typealias Searchable = HistoryItemDecorator

  struct SearchResult: Equatable {
    var score: Double?
    var object: Searchable
    var ranges: [Range<String.Index>] = []
  }

  struct Match: Sendable {
    var score: Double?
    var ranges: [Range<String.Index>] = []
  }

  // Synchronous entry point for small collections and tests. The history UI
  // uses HistorySearchWorker, which never receives live models or decorators.
  func search(string: String, within: [Searchable]) -> [SearchResult] {
    guard !string.isEmpty else { return within.map { SearchResult(object: $0) } }
    let matcher = Matcher(string: string)
    let modes: [Mode] = Defaults[.searchMode] == .mixed ? [.exact, .regexp, .fuzzy] : [Defaults[.searchMode]]
    for mode in modes {
      var results = within.compactMap { item -> SearchResult? in
        let match = matcher.match(in: item.title, mode: mode)
          ?? matcher.match(in: item.item.previewableText, mode: mode, payload: true)
        return match.map { SearchResult(score: $0.score, object: item, ranges: $0.ranges) }
      }
      if mode == .fuzzy { results.sort { ($0.score ?? 0) < ($1.score ?? 0) } }
      if !results.isEmpty { return results }
    }
    return []
  }

  final class Matcher {
    private let string: String
    private let asciiMatcher: ASCIILiteralMatcher?
    private let foldedQuery: String
    private let fuzzyCharacters: Set<Character>
    private let fuse = Fuse(threshold: 0.7)
    private let contentFuse = Fuse(distance: Int.max, threshold: 0.7)
    private let pattern: Fuse.Pattern?
    private let regex: NSRegularExpression?
    let hasRegexSyntax: Bool
    private let chunkSize = 5_000

    init(string: String) {
      self.string = string
      asciiMatcher = ASCIILiteralMatcher(string)
      foldedQuery = Self.fold(string)
      // Fuse's bitap patterns are limited to 32 characters. Literal matching
      // still works for pasted sentences and long URLs, without unsafe shifts.
      pattern = string.count <= 32 ? fuse.createPattern(from: string) : nil
      fuzzyCharacters = Set(pattern?.text ?? "")
      regex = try? NSRegularExpression(pattern: string)
      hasRegexSyntax = string.contains { "\\.^$*+?()[]{}|".contains($0) }
    }

    private func containsLiteral(in text: String, foldedText: (() -> String)?) -> Bool {
      // Only ASCII has a one-to-one case mapping. Searching inside a Unicode
      // expansion (s inside ß -> ss, f inside ﬃ -> ffi) produces false hits.
      if let asciiMatcher {
        if let found = asciiMatcher.contains(in: text) { return found }
        // The worker reuses this negative filter within its shared byte budget.
        // Native matching alone is substantially slower for Unicode misses.
        guard (foldedText?() ?? Self.fold(text)).contains(foldedQuery) else { return false }
      }
      // Verify positive filters natively, preserving canonical equivalence and
      // boundaries inside case expansions such as ß and ligatures.
      guard !Task.isCancelled else { return false }
      return text.range(of: string, options: .caseInsensitive) != nil
    }

    static func fold(_ text: String) -> String {
      text.folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping
    }

    func match(in text: String, mode: Mode, payload: Bool = false, foldedText: (() -> String)? = nil) -> Match? {
      guard !Task.isCancelled else { return nil }
      if mode == .regexp {
        var found: Range<String.Index>?
        regex?.enumerateMatches(in: text, options: .reportProgress, range: NSRange(text.startIndex..., in: text)) {
          result, _, stop in
          if Task.isCancelled { stop.pointee = true; return }
          if let result { found = Range(result.range, in: text); stop.pointee = true }
        }
        return found.map { Match(ranges: payload ? [] : [$0]) }
      }
      if mode != .fuzzy {
        if payload {
          return containsLiteral(in: text, foldedText: foldedText) ? Match() : nil
        }
        return text.range(of: string, options: .caseInsensitive).map { Match(ranges: payload ? [] : [$0]) }
      }
      if payload {
        if containsLiteral(in: text, foldedText: foldedText) { return Match(score: 0) }
        if pattern == nil { return nil }
      } else if pattern == nil {
        if let range = text.range(of: string, options: .caseInsensitive) {
          return Match(score: 0, ranges: payload ? [] : [range])
        }
      }
      guard pattern != nil else { return nil }
      let overlap = min(string.count, chunkSize / 2)
      var start = text.startIndex
      var best: Match?
      while start < text.endIndex {
        guard !Task.isCancelled else { return nil }
        let end = text.index(start, offsetBy: chunkSize, limitedBy: text.endIndex) ?? text.endIndex
        let chunk = String(text[start..<end])
        // With a threshold below 1, Bitap cannot match a chunk sharing no
        // lowercased characters with the pattern. Avoid its costly character
        // indexing for these misses without changing scores or Unicode rules.
        if chunk.lowercased().contains(where: fuzzyCharacters.contains),
           let result = (payload ? contentFuse : fuse).search(pattern, in: chunk),
           best == nil || result.score < (best?.score ?? 0) {
          let ranges: [Range<String.Index>] = payload ? [] : result.ranges.compactMap { range in
            guard range.lowerBound >= 0,
                  let lower = text.index(text.startIndex, offsetBy: range.lowerBound, limitedBy: text.endIndex),
                  let upper = text.index(text.startIndex, offsetBy: range.upperBound + 1, limitedBy: text.endIndex)
            else { return nil }
            return lower..<upper
          }
          best = Match(score: result.score, ranges: ranges)
        }
        if !payload || end == text.endIndex { break }
        start = text.index(end, offsetBy: -overlap)
      }
      return best
    }
  }
}

struct HistorySearchSnapshot: Sendable {
  struct Content: Sendable, Equatable {
    let type: String
    let value: Data?
    let path: String?

    var data: Data? { value ?? path.flatMap { HistoryContentFileStore.read(from: $0) } }
  }

  let id: UUID
  let title: String
  let fallbackTitle: String
  let ignoresFileURLs: Bool
  let contents: [Content]
  let preparedText: String?
  let preparedTextPath: String?

  @MainActor
  init(_ item: HistoryItemDecorator) {
    self.init(item: item.item, id: item.id, title: item.title)
  }

  @MainActor
  init(item: HistoryItem, id: UUID = UUID(), title: String? = nil) {
    self.id = id
    self.title = title ?? item.title.displaySafeShortened(to: 500)
    fallbackTitle = item.title
    let key = item.payloadKey
    let isPrepared = key != nil && item.indexedTextKey == key
    preparedTextPath = isPrepared ? item.indexedTextPath : nil
    // Only legacy records carry inline text, until their one-time migration.
    preparedText = isPrepared && preparedTextPath == nil ? item.indexedText : nil
    let textTypes: Set<NSPasteboard.PasteboardType> = [.string, .fileURL, .rtf]
    let universalTypes: Set<NSPasteboard.PasteboardType> = [.html, .tiff, .png, .jpeg, .rtf, .string, .heic]
    ignoresFileURLs = item.universalClipboard && item.contents.contains {
      universalTypes.contains(NSPasteboard.PasteboardType($0.type)) && $0.hasStoredData
    }
    contents = item.contents.filter { textTypes.contains(NSPasteboard.PasteboardType($0.type)) }.map {
      Content(type: $0.type, value: $0.value, path: $0.storagePath)
    }
  }

  // Immutable file paths change on edits. Do not cache legacy inline values or
  // missing payloads, which might become available after a backup is restored.
  var cacheKey: String? {
    if let preparedTextPath { return "index:" + preparedTextPath }
    guard !contents.isEmpty, contents.allSatisfy({ $0.value == nil && $0.path != nil }) else { return nil }
    let paths = contents.map { "\($0.type):\($0.path ?? "")" }.joined(separator: "\n")
    return "\(ignoresFileURLs):\(fallbackTitle):" + paths
  }

  @MainActor
  func isCurrent(_ item: HistoryItemDecorator) -> Bool {
    let current = HistorySearchSnapshot(item)
    return title == current.title && fallbackTitle == current.fallbackTitle
      && ignoresFileURLs == current.ignoresFileURLs && contents == current.contents
      && preparedText == current.preparedText
      && preparedTextPath == current.preparedTextPath
  }
}

// Own the dispatch source without a source -> handler -> owner retain cycle.
// The worker's callback also captures it weakly, so neither waits for a pressure
// event to be released when its history goes away.
final class MemoryPressureObserver {
  private let source: DispatchSourceMemoryPressure

  init(handler: @escaping @Sendable (DispatchSource.MemoryPressureEvent) -> Void) {
    source = DispatchSource.makeMemoryPressureSource(
      eventMask: [.normal, .warning, .critical], queue: .global(qos: .utility)
    )
    source.setEventHandler { [weak self] in
      guard let self else { return }
      handler(self.source.data)
    }
    source.activate()
  }

  deinit { source.cancel() }
}

actor HistorySearchWorker {
  struct PreparedTextFile: Sendable {
    // Empty text needs no file and can use a shared empty string in the model.
    let path: String?
  }

  struct Result: Sendable {
    let id: UUID
    let match: Search.Match
  }

  private struct CachedText {
    let text: String
    let foldedText: String?
    let cost: Int
  }
  private let cacheByteLimit: Int
  private let observesMemoryPressure: Bool
  private var cache: [String: CachedText] = [:]
  private var cacheOrder: [String] = []
  private var memoryPressureObserver: MemoryPressureObserver?
  private var cacheEnabled = true
  private(set) var cachedTextBytes = 0
  private(set) var textNormalizationCount = 0

  init(cacheByteLimit: Int = 8 * 1_024 * 1_024, observesMemoryPressure: Bool = true) {
    self.cacheByteLimit = max(0, cacheByteLimit)
    self.observesMemoryPressure = observesMemoryPressure
  }

  private func observeMemoryPressureIfNeeded() {
    guard observesMemoryPressure, memoryPressureObserver == nil else { return }
    memoryPressureObserver = MemoryPressureObserver { [weak self] event in
      Task { await self?.handleMemoryPressure(event) }
    }
  }

  func clearCache() {
    cache.removeAll()
    cacheOrder.removeAll()
    cachedTextBytes = 0
  }

  func handleMemoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
    if !event.intersection([.warning, .critical]).isEmpty {
      cacheEnabled = false
      clearCache()
    } else if event.contains(.normal) {
      cacheEnabled = true
    }
  }

  private func cacheText(_ text: String, foldedText: String? = nil, key: String?) {
    guard cacheEnabled, let key, !Task.isCancelled else { return }
    let cost = max(text.utf8.count, text.utf16.count * 2)
      + (foldedText.map { max($0.utf8.count, $0.utf16.count * 2) } ?? 0)
    guard cost <= min(cacheByteLimit, 2 * 1_024 * 1_024) else { return }
    if let old = cache.removeValue(forKey: key) { cachedTextBytes -= old.cost }
    cacheOrder.removeAll { $0 == key }
    while cachedTextBytes > cacheByteLimit - cost || cache.count >= 1_024 {
      let oldest = cacheOrder.removeFirst()
      if let old = cache.removeValue(forKey: oldest) { cachedTextBytes -= old.cost }
    }
    cache[key] = CachedText(text: text, foldedText: foldedText, cost: cost)
    cacheOrder.append(key)
    cachedTextBytes += cost
  }

  private func foldedText(for snapshot: HistorySearchSnapshot, text: String) -> String {
    let key = snapshot.cacheKey
    if let key, let cached = cache[key], let folded = cached.foldedText, cached.text == text {
      cacheOrder.removeAll { $0 == key }
      cacheOrder.append(key)
      return folded
    }
    textNormalizationCount += 1
    let folded = Search.Matcher.fold(text)
    cacheText(text, foldedText: folded, key: key)
    return folded
  }

  func search(_ string: String, mode: Search.Mode, within snapshots: [HistorySearchSnapshot]) async -> [Result] {
    guard !string.isEmpty, !Task.isCancelled else { return [] }
    let matcher = Search.Matcher(string: string)
    var primary: [Result] = []
    var regular: [Result] = []
    let firstMode: Search.Mode = mode == .mixed ? .exact : mode
    for snapshot in snapshots {
      guard !Task.isCancelled else { return [] }
      if let match = matcher.match(in: snapshot.title, mode: firstMode) {
        primary.append(Result(id: snapshot.id, match: match))
        continue
      }
      let text = await text(for: snapshot) ?? snapshot.fallbackTitle
      if let match = matcher.match(in: text, mode: firstMode, payload: true,
                                   foldedText: { self.foldedText(for: snapshot, text: text) }) {
        primary.append(Result(id: snapshot.id, match: match))
      } else if mode == .mixed, matcher.hasRegexSyntax, primary.isEmpty,
                let match = matcher.match(in: snapshot.title, mode: .regexp)
                  ?? matcher.match(in: text, mode: .regexp, payload: true) {
        regular.append(Result(id: snapshot.id, match: match))
      }
    }
    guard !Task.isCancelled else { return [] }
    if mode == .fuzzy { return primary.sorted { ($0.match.score ?? 0) < ($1.match.score ?? 0) } }
    if !primary.isEmpty || mode != .mixed { return primary }
    if !regular.isEmpty { return regular }
    // Only run Fuse if neither exact nor regex matched. The first pass reads
    // each payload once for both modes, and the bounded cache serves this pass.
    var fuzzy: [Result] = []
    for snapshot in snapshots {
      guard !Task.isCancelled else { return [] }
      if let match = matcher.match(in: snapshot.title, mode: .fuzzy) {
        fuzzy.append(Result(id: snapshot.id, match: match))
      } else {
        let text = await text(for: snapshot) ?? snapshot.fallbackTitle
        if let match = matcher.match(in: text, mode: .fuzzy, payload: true,
                                     foldedText: { self.foldedText(for: snapshot, text: text) }) {
          fuzzy.append(Result(id: snapshot.id, match: match))
        }
      }
    }
    return fuzzy.sorted { ($0.match.score ?? 0) < ($1.match.score ?? 0) }
  }

  private func text(for snapshot: HistorySearchSnapshot, requireComplete: Bool = false) async -> String? {
    // Start once the worker first handles text, before it can retain cache data.
    observeMemoryPressureIfNeeded()
    if let preparedText = snapshot.preparedText { return preparedText }
    let key = snapshot.cacheKey
    if let key, let cached = cache[key] {
      cacheOrder.removeAll { $0 == key }
      cacheOrder.append(key)
      return cached.text
    }
    if let path = snapshot.preparedTextPath,
       let data = HistoryContentFileStore.read(from: path), let text = String(data: data, encoding: .utf8) {
      if !requireComplete { cacheText(text, key: key) }
      return text
    }
    var missingPayload = false
    func data(_ type: NSPasteboard.PasteboardType) -> Data? {
      guard let content = snapshot.contents.first(where: { $0.type == type.rawValue }) else { return nil }
      let value = content.data
      if value == nil { missingPayload = true }
      return value
    }
    var text = ""
    if !snapshot.ignoresFileURLs {
      let fileContents = snapshot.contents.filter { $0.type == NSPasteboard.PasteboardType.fileURL.rawValue }
      text = fileContents.compactMap { content in
        guard let data = content.data else { missingPayload = true; return nil }
        return URL(dataRepresentation: data, relativeTo: nil, isAbsolute: true)?.absoluteString.removingPercentEncoding
      }.joined(separator: "\n")
    }
    if text.isEmpty, let data = data(.string) { text = String(data: data, encoding: .utf8) ?? "" }
    if text.isEmpty, let data = data(.rtf) {
      text = HistoryRTFTextCache.shared.string(from: data) ?? ""
    }
    if text.isEmpty { text = snapshot.fallbackTitle }
    if missingPayload, requireComplete { return nil }
    // Preparing a disk index is not a search. Its original payload key
    // becomes obsolete as soon as the new index file is attached.
    if !requireComplete && !missingPayload { cacheText(text, key: key) }
    return text
  }

  func prepareText(for snapshot: HistorySearchSnapshot) async -> String? {
    await text(for: snapshot, requireComplete: true)
  }

  func prepareTextFile(for snapshot: HistorySearchSnapshot) async throws -> PreparedTextFile? {
    guard let text = await text(for: snapshot, requireComplete: true) else { return nil }
    try Task.checkCancellation()
    guard !text.isEmpty else { return PreparedTextFile(path: nil) }
    // The caller attaches the path before releasing the writer lease. A sweep
    // must not remove the new file while the main actor is still suspended.
    return PreparedTextFile(path: try HistoryContentFileStore.write(Data(text.utf8), for: UUID()).path)
  }
}

// Immutable snapshots keep SwiftData confined to the main actor. A digest is
// only a candidate filter: matching bytes remain mandatory before merging.
struct HistoryDuplicateSnapshot: Sendable, Equatable {
  struct Content: Sendable, Equatable {
    let type: String
    let digest: Data?
    let value: Data?
    let path: String?
    var data: Data? { value ?? path.flatMap { HistoryContentFileStore.read(from: $0) } }
  }
  let contents: [Content]

  @MainActor
  init(_ item: HistoryItem) {
    contents = item.contents.filter { !HistoryItem.transientTypes.contains($0.type) }.map {
      Content(type: $0.type, digest: $0.digest, value: $0.value, path: $0.storagePath)
    }
  }
}

actor HistoryDuplicateWorker {
  static let shared = HistoryDuplicateWorker()

  func matches(_ incoming: HistoryDuplicateSnapshot, within existing: HistoryDuplicateSnapshot) -> Bool {
    for content in incoming.contents {
      guard !Task.isCancelled else { return false }
      let candidates = existing.contents.filter { $0.type == content.type }
      // A missing/restoring payload is unknown, not an empty byte sequence.
      // Read incoming bytes once, even when several representations share a type.
      guard let incomingData = content.data else { return false }
      guard candidates.contains(where: { candidate in
        if let left = content.digest, let right = candidate.digest, left != right { return false }
        guard let existingData = candidate.data else { return false }
        return existingData == incomingData
      }) else { return false }
    }
    return true
  }
}
