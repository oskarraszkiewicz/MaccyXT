import Foundation
import Observation

/// Keeps only nearby pages, regardless of how far the user scrolls.
@MainActor
@Observable
final class CharacterPickerModel {
  static let pageSize = 200
  static let maximumCachedPages = 6

  private(set) var count = 0
  private(set) var generation = 0
  private(set) var isLoading = true
  private(set) var failed = false
  @ObservationIgnored var onPageChange: (() -> Void)?
  @ObservationIgnored private var pages: [Int: [UnicodeCharacter]] = [:]
  @ObservationIgnored private var pageOrder: [Int] = []
  @ObservationIgnored private var requests: [Int: Task<Void, Never>] = [:]
  @ObservationIgnored private var requestIDs: [Int: UUID] = [:]
  @ObservationIgnored private var query: String?
  @ObservationIgnored private let catalog: UnicodeCatalog

  init(catalog: UnicodeCatalog) { self.catalog = catalog }

  convenience init() { self.init(catalog: .shared) }

  var cachedItemCount: Int { pages.values.reduce(0) { $0 + $1.count } }

  func load(query: String) async {
    reset()
    let databaseQuery = query.isEmpty ? nil : query
    self.query = databaseQuery
    let current = generation
    isLoading = true
    failed = false
    do {
      // Coalesce rapid edits; SQLite's progress handler cancels superseded queries.
      if !query.isEmpty { try await Task.sleep(for: .milliseconds(60)) }
      await catalog.load()
      try Task.checkCancellation()
      guard current == generation else { return }
      let items: [UnicodeCharacter]
      let total: Int?
      if databaseQuery == nil {
        items = try await catalog.page(
          offset: 0, limit: Self.pageSize, supportedOnly: true, groupVariants: true
        )
        total = nil
      } else {
        let initial = try await catalog.initialPickerPage(query: databaseQuery, limit: Self.pageSize)
        items = initial.items
        total = initial.count
      }
      try Task.checkCancellation()
      guard current == generation else { return }
      if !items.isEmpty {
        pages[0] = items
        touch(0)
      }
      count = total ?? items.count
      isLoading = false
      // The first cells are selectable while the database builds the full
      // scroll range. A new search or closing the popup cancels this work.
      if total == nil, items.count == Self.pageSize {
        let fullCount = try await catalog.resultCount(query: nil, supportedOnly: true, groupVariants: true)
        try Task.checkCancellation()
        guard current == generation else { return }
        count = fullCount
      }
    } catch is CancellationError {
      return
    } catch {
      guard current == generation else { return }
      failed = true
      isLoading = false
    }
  }

  func item(at index: Int) -> UnicodeCharacter? {
    guard index >= 0, index < count else { return nil }
    let page = index / Self.pageSize
    guard let items = pages[page], items.indices.contains(index % Self.pageSize) else { return nil }
    return items[index % Self.pageSize]
  }

  func request(visibleRange: Range<Int>) {
    guard count > 0, !visibleRange.isEmpty else { return }
    let first = max(0, visibleRange.lowerBound / Self.pageSize - 1)
    let last = min(
      (count - 1) / Self.pageSize, (visibleRange.upperBound - 1) / Self.pageSize + 1,
      first + Self.maximumCachedPages - 1
    )
    guard first <= last else { return }
    let wanted = Set(first...last)
    for page in Array(requests.keys) where !wanted.contains(page) {
      requests.removeValue(forKey: page)?.cancel()
      requestIDs.removeValue(forKey: page)
    }
    // Load visible pages before speculative neighbors.
    let visiblePage = visibleRange.lowerBound / Self.pageSize
    for page in wanted.sorted(by: { abs($0 - visiblePage) < abs($1 - visiblePage) }) {
      if pages[page] != nil {
        touch(page)
        continue
      }
      guard requests[page] == nil else { continue }
      let current = generation
      let requestID = UUID()
      let query = query
      requestIDs[page] = requestID
      requests[page] = Task { [weak self, catalog] in
        do {
          let items = try await catalog.page(
            query: query, offset: page * Self.pageSize, limit: Self.pageSize,
            supportedOnly: true, groupVariants: true
          )
          try Task.checkCancellation()
          guard let self, current == self.generation, self.requestIDs[page] == requestID else { return }
          self.pages[page] = items
          self.touch(page)
          while self.pageOrder.count > Self.maximumCachedPages {
            self.pages.removeValue(forKey: self.pageOrder.removeFirst())
          }
          self.requests.removeValue(forKey: page)
          self.requestIDs.removeValue(forKey: page)
          self.onPageChange?()
        } catch {
          guard let self, current == self.generation, self.requestIDs[page] == requestID else { return }
          self.requests.removeValue(forKey: page)
          self.requestIDs.removeValue(forKey: page)
          if !(error is CancellationError) { self.failed = true }
        }
      }
    }
  }

  func reset() {
    generation += 1
    requests.values.forEach { $0.cancel() }
    requests.removeAll()
    requestIDs.removeAll()
    pages.removeAll()
    pageOrder.removeAll()
    count = 0
  }

  private func touch(_ page: Int) {
    pageOrder.removeAll { $0 == page }
    pageOrder.append(page)
  }
}
