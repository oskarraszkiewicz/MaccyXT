import XCTest
import Fuse
import Defaults
import SwiftData
@testable import Maccy

class SearchTests: XCTestCase {
  @MainActor
  func testIdleCleanupIsCancelledByReopenAndDoesNotDisableSearch() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try Data("needle".utf8).write(to: file)
    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue)
    content.storagePath = file.path
    let snapshot = HistorySearchSnapshot(item: HistoryItem(contents: [content]))
    let worker = HistorySearchWorker(observesMemoryPressure: false)
    let index = try await worker.prepareTextFile(for: snapshot)
    if let path = index?.path {
      HistoryContentFileStore.finishWriting(path)
      defer { try? FileManager.default.removeItem(atPath: path) }
      XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "needle")
    } else {
      XCTFail("Expected an on-disk index")
    }
    let indexed = await worker.cachedTextBytes
    XCTAssertEqual(indexed, 0)
    let memory = PopupMemoryController(idleDelay: .zero) { await worker.clearCache() }
    memory.opened()
    let first = await worker.search("needle", mode: .exact, within: [snapshot])
    XCTAssertEqual(first.map(\.id), [snapshot.id])
    memory.closed()
    let cancelled = memory.idleTask
    memory.opened()
    await cancelled?.value
    let warm = await worker.cachedTextBytes
    XCTAssertGreaterThan(warm, 0)
    memory.closed()
    await memory.idleTask?.value
    let idle = await worker.cachedTextBytes
    XCTAssertEqual(idle, 0)
    memory.opened()
    let again = await worker.search("needle", mode: .exact, within: [snapshot])
    XCTAssertEqual(again.map(\.id), [snapshot.id])
    let refilled = await worker.cachedTextBytes
    XCTAssertEqual(refilled, warm)
  }

  @MainActor
  func testMemoryPressureClearsTextAndNormalizationCacheUntilNormal() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let text = "Zażółć Cafe\u{301} Straße ﬃ needle"
    try Data(text.utf8).write(to: url)
    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue)
    content.storagePath = url.appendingPathExtension("original").path
    let item = HistoryItem(contents: [content])
    item.title = "row"
    item.indexedTextPath = url.path
    item.indexedTextKey = item.payloadKey
    let snapshot = HistorySearchSnapshot(item: item)
    // Inject pressure states without racing notifications from the test host.
    let worker = HistorySearchWorker(cacheByteLimit: 8_192, observesMemoryPressure: false)
    let cases: [(String, Search.Mode)] = [
      ("needle", .exact), ("CAFÉ", .exact), ("strasse", .exact), ("s", .exact),
      ("needlz", .fuzzy), ("need.e", .regexp), ("need.e", .mixed), ("absent", .mixed)
    ]
    var baseline: [[HistorySearchWorker.Result]] = []
    for (query, mode) in cases {
      baseline.append(await worker.search(query, mode: mode, within: [snapshot]))
    }
    let initialBytes = await worker.cachedTextBytes
    XCTAssertGreaterThan(initialBytes, 0)

    let pressures: [DispatchSource.MemoryPressureEvent] = [.warning, .warning, .critical, [.normal, .critical]]
    for pressure in pressures {
      await worker.handleMemoryPressure(pressure)
      let clearedBytes = await worker.cachedTextBytes
      XCTAssertEqual(clearedBytes, 0)
      for (index, search) in cases.enumerated() {
        let results = await worker.search(search.0, mode: search.1, within: [snapshot])
        XCTAssertEqual(results.map(\.id), baseline[index].map(\.id))
        XCTAssertEqual(results.map(\.match.score), baseline[index].map(\.match.score))
        let bytes = await worker.cachedTextBytes
        XCTAssertEqual(bytes, 0, "Searching under pressure must not immediately refill the cache")
      }
    }

    await worker.handleMemoryPressure(.normal)
    let normalizationsBefore = await worker.textNormalizationCount
    for query in ["absent-one", "absent-two"] {
      let results = await worker.search(query, mode: .exact, within: [snapshot])
      XCTAssertTrue(results.isEmpty)
    }
    let restoredBytes = await worker.cachedTextBytes
    let normalizationsAfter = await worker.textNormalizationCount
    XCTAssertGreaterThan(restoredBytes, 0)
    XCTAssertLessThanOrEqual(restoredBytes, 8_192)
    XCTAssertEqual(normalizationsAfter - normalizationsBefore, 1, "Normal pressure restores normalization reuse")
  }

  @MainActor
  func testMemoryPressureObservationDoesNotRetainSearchWorker() async {
    let item = HistoryItem(contents: [HistoryItemContent(
      type: NSPasteboard.PasteboardType.string.rawValue, value: Data("hello".utf8)
    )])
    var worker: HistorySearchWorker? = HistorySearchWorker()
    weak let observedWorker = worker
    _ = await worker?.prepareText(for: HistorySearchSnapshot(item: item))
    worker = nil
    let deadline = Date().addingTimeInterval(3)
    while observedWorker != nil, Date() < deadline { await Task.yield() }
    XCTAssertNil(observedWorker, "An installed pressure observer must not keep its worker alive")
  }

  @MainActor
  func testUnicodeNormalizationIsReusedWithinTheSharedCacheBudget() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let text = "Zażółć Cafe\u{301} Straße ﬃ " + String(repeating: "x", count: 1_000) + " needle"
    let url = root.appendingPathComponent("index")
    try Data(text.utf8).write(to: url)
    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue)
    content.storagePath = root.appendingPathComponent("original").path
    let item = HistoryItem(contents: [content])
    item.indexedTextPath = url.path
    item.indexedTextKey = item.payloadKey
    let snapshot = HistorySearchSnapshot(item: item)
    let worker = HistorySearchWorker(cacheByteLimit: 8_192)
    for query in ["absent-one", "needle", "absent-two", "strasse", "ffi"] {
      let matches = await worker.search(query, mode: .exact, within: [snapshot])
      XCTAssertEqual(!matches.isEmpty, text.range(of: query, options: .caseInsensitive) != nil)
      let bytes = await worker.cachedTextBytes
      XCTAssertLessThanOrEqual(bytes, 8_192)
    }
    let normalizations = await worker.textNormalizationCount
    XCTAssertEqual(normalizations, 1)
  }

  @MainActor
  func testFileBackedPreparedTextKeepsSnapshotsSmallAndBoundsCacheAcrossQueries() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let snapshots = try (0..<12).map { index in
      let content = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue)
      content.storagePath = root.appendingPathComponent("missing-original-\(index)").path
      let item = HistoryItem(contents: [content])
      item.title = "row \(index)"
      let text = String(repeating: "ż", count: 1_000) + " needle-\(index) "
      let url = root.appendingPathComponent("index-\(index)")
      try Data(text.utf8).write(to: url)
      item.indexedTextPath = url.path
      item.indexedTextKey = item.payloadKey
      return HistorySearchSnapshot(item: item)
    }
    XCTAssertTrue(snapshots.allSatisfy { $0.preparedText == nil && $0.preparedTextPath != nil })
    let worker = HistorySearchWorker(cacheByteLimit: 4_096)
    for index in [0, 11, 0] {
      let results = await worker.search("needle-\(index) ", mode: .exact, within: snapshots)
      XCTAssertEqual(results.map(\.id), [snapshots[index].id])
      let bytes = await worker.cachedTextBytes
      XCTAssertGreaterThan(bytes, 0)
      XCTAssertLessThanOrEqual(bytes, 4_096)
    }
    let uncached = HistorySearchWorker(cacheByteLimit: 1)
    let results = await uncached.search("needle-11 ", mode: .exact, within: snapshots)
    XCTAssertEqual(results.map(\.id), [snapshots[11].id], "Over-budget text must remain fully searchable")
    let bytes = await uncached.cachedTextBytes
    XCTAssertEqual(bytes, 0)
  }

  @MainActor
  func testMissingPreparedFileFallsBackToOriginalWithoutCachingAMissingPayload() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let original = root.appendingPathComponent("original")
    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue)
    content.storagePath = original.path
    let item = HistoryItem(contents: [content])
    item.indexedTextPath = root.appendingPathComponent("missing-index").path
    item.indexedTextKey = item.payloadKey
    let snapshot = HistorySearchSnapshot(item: item)
    let worker = HistorySearchWorker()
    let missing = await worker.search("restored needle", mode: .exact, within: [snapshot])
    XCTAssertTrue(missing.isEmpty)
    try Data("restored needle".utf8).write(to: original)
    let restored = await worker.search("restored needle", mode: .exact, within: [snapshot])
    XCTAssertEqual(restored.map(\.id), [snapshot.id])
  }

  func testFuzzyCharacterPrefilterPreservesFuseScoresAndRanges() {
    let fuse = Fuse(threshold: 0.7)
    let queries = ["a", "ab", "abc", "AB", "zz", String(repeating: "z", count: 32),
                   "é", "e\u{301}", "İ", "i\u{307}", "ẞ", "ß", "σ", "👩‍💻", " ", "a b"]
    let texts = ["", "a", "abc", "abd", "ABCD", "zz", "café", "cafe\u{301}", "İstanbul",
                 "i\u{307}", "STRASSE", "straße", "Σςσ", "👩‍💻", "👩‍🔬", "a b", "bbb", "1234"]
    for query in queries {
      let matcher = Search.Matcher(string: query)
      let pattern = fuse.createPattern(from: query)
      for text in texts {
        let expected = fuse.search(pattern, in: text)
        let actual = matcher.match(in: text, mode: .fuzzy)
        let context = "\(query.debugDescription) in \(text.debugDescription)"
        XCTAssertEqual(actual?.score, expected?.score, context)
        let actualRanges = actual?.ranges.map {
          let lower = text.distance(from: text.startIndex, to: $0.lowerBound)
          let upper = text.distance(from: text.startIndex, to: $0.upperBound) - 1
          return lower...upper
        }
        let expectedRanges = expected?.ranges.filter { $0.upperBound < text.count }
        XCTAssertEqual(actualRanges, expectedRanges, context)
      }
    }
  }

  func testFuzzyCharacterPrefilterRetainsLaterChunkAndUnicodeLiteralMatches() {
    let matcher = Search.Matcher(string: "needlz")
    XCTAssertNotNil(matcher.match(in: String(repeating: "a", count: 6_000) + " needle", mode: .fuzzy,
                                 payload: true))
    XCTAssertNil(matcher.match(in: String(repeating: "a", count: 10_000), mode: .fuzzy, payload: true))
    XCTAssertNotNil(Search.Matcher(string: "ß").match(in: "ss", mode: .fuzzy, payload: true))
  }

  @MainActor
  func testHTMLSearchPreparationUsesOnlyFallbackOrPlainText() async {
    let item = HistoryItem(contents: [
      HistoryItemContent(type: NSPasteboard.PasteboardType.html.rawValue,
                         value: Data("<b>Must not be parsed</b>".utf8))
    ])
    item.title = "Fallback"
    let worker = HistorySearchWorker()
    let fallback = await worker.prepareText(for: HistorySearchSnapshot(item: item))
    XCTAssertEqual(fallback, "Fallback")
    item.contents.append(HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue,
                                           value: Data("Plain".utf8)))
    let plain = await worker.prepareText(for: HistorySearchSnapshot(item: item))
    XCTAssertEqual(plain, "Plain")
  }

  func testASCIIFastPathMatchesFoundationWithOverlapsAndEmbeddedNUL() throws {
    var seed: UInt64 = 0x5A17
    let alphabet = Array("aAbB x\0")
    func word(length: Int) -> String {
      String((0..<length).map { _ in
        seed = seed &* 6_364_136_223_846_793_005 &+ 1
        return alphabet[Int((seed >> 32) % UInt64(alphabet.count))]
      })
    }
    for iteration in 0..<1_000 {
      let query = word(length: iteration % 17 + 1)
      let text = word(length: iteration % 70) + (iteration.isMultiple(of: 3) ? query : "")
      let matcher = try XCTUnwrap(ASCIILiteralMatcher(query))
      XCTAssertEqual(matcher.contains(in: text), text.range(of: query, options: .caseInsensitive) != nil)
    }
    XCTAssertNil(ASCIILiteralMatcher(""))
    XCTAssertNil(ASCIILiteralMatcher("é"))
    XCTAssertNil(try XCTUnwrap(ASCIILiteralMatcher("a")).contains(in: "a\u{301}"))
    let repeated = try XCTUnwrap(ASCIILiteralMatcher("ababababac"))
    XCTAssertTrue(repeated.contains(in: String(repeating: "ab", count: 10_000) + "ac") == true)
    XCTAssertFalse(repeated.contains(in: String(repeating: "ab", count: 10_000) + "ad") == true)
  }

  @MainActor
  func testUnavailablePayloadsAreNeverVerifiedAsDuplicates() async {
    func missingItem() -> HistoryItem {
      let content = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue)
      content.storagePath = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
      return HistoryItem(contents: [content])
    }
    let first = missingItem()
    let second = missingItem()
    XCTAssertFalse(first.supersedes(second), "Unknown bytes must not compare as nil == nil")
    let matches = await HistoryDuplicateWorker().matches(
      HistoryDuplicateSnapshot(first), within: HistoryDuplicateSnapshot(second)
    )
    XCTAssertFalse(matches, "Missing backup payloads must not be merged and lost")
  }

  @MainActor
  func testAvailableEmptyPayloadsStillMatchAsDuplicates() async {
    let items = (0..<2).map { _ in
      HistoryItem(contents: [HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue, value: Data())])
    }
    XCTAssertTrue(items[0].supersedes(items[1]))
    let matches = await HistoryDuplicateWorker().matches(
      HistoryDuplicateSnapshot(items[0]), within: HistoryDuplicateSnapshot(items[1])
    )
    XCTAssertTrue(matches)
  }

  func testFoldedPayloadMatchingPreservesUnicodeCaseAndCanonicalEquivalence() {
    let cases = [
      ("Straße", "STRASSE"), ("Zażółć gęślą jaźń", "GĘŚLĄ"),
      ("Cafe\u{301}", "CAFÉ"), ("ΣΟΣ", "σος"), ("İstanbul", "istanbul")
    ]
    for (text, query) in cases {
      let expected = text.range(of: query, options: .caseInsensitive) != nil
      let actual = Search.Matcher(string: query).match(in: text, mode: .exact, payload: true) != nil
      XCTAssertEqual(actual, expected, "Unicode matching changed for \(query)")
    }
  }

  func testPayloadLiteralMatchingAgreesWithTitleForUnicodeSubstrings() {
    let texts = [
      "ß", "Straße", "İ", "İstanbul", "ΣΟΣ", "Ὀδυσσεύς", "Cafe\u{301}", "ﬃ", "👩🏽‍💻", "Zażółć",
      "ASCII MIXED case", "ss", "ffi", "a\0b", "NUL\0suffix"
    ]
    let queries = [
      "s", "ss", "strasse", "i", "i\u{307}", "σ", "ς", "οσ", "é", "e\u{301}", "f", "ffi", "💻", "ŻÓŁ",
      "ß", "ﬃ", "\0", "\0suffix", "case"
    ]
    for text in texts {
      for query in queries {
        let matcher = Search.Matcher(string: query)
        let expected = matcher.match(in: text, mode: .exact) != nil
        XCTAssertEqual(matcher.match(in: text, mode: .exact, payload: true) != nil,
                       expected, "Title/payload mismatch for \(text), query \(query)")
      }
    }
  }

  @MainActor
  func testLargePreparedHistoryFindsFullTextOutsideTitles() async {
    let snapshots = (0..<1_000).map { index in
      let content = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue)
      content.storagePath = FileManager.default.temporaryDirectory
        .appendingPathComponent("prepared-fixture-\(index)").path
      let item = HistoryItem(contents: [content])
      item.title = "row \(index)"
      item.indexedText = String(repeating: "x", count: 6_000) + " unique-needle-\(index) "
      item.indexedTextKey = item.payloadKey
      return HistorySearchSnapshot(item: item)
    }
    let matches = await HistorySearchWorker().search("unique-needle-999 ", mode: .exact, within: snapshots)
    XCTAssertEqual(matches.map(\.id), [snapshots[999].id])
    XCTAssertTrue(matches.first?.match.ranges.isEmpty == true)
  }

  @MainActor
  func testMissingPayloadDoesNotBecomeAPermanentEmptyIndex() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue)
    content.storagePath = url.path
    let item = HistoryItem(contents: [content])
    let worker = HistorySearchWorker()
    let missing = await worker.prepareText(for: HistorySearchSnapshot(item: item))
    XCTAssertNil(missing)
    try Data("restored needle".utf8).write(to: url)
    let restored = await worker.prepareText(for: HistorySearchSnapshot(item: item))
    XCTAssertEqual(restored, "restored needle")
  }

  @MainActor
  func testLongFuzzyQueriesStillFindLiteralTitleMatches() async {
    let text = "a sufficiently long clipboard sentence with more than thirty two characters"
    let object = HistoryItemDecorator(historyItemWithTitle("prefix " + text + " suffix"))
    let matches = await HistorySearchWorker().search(text, mode: .fuzzy, within: [HistorySearchSnapshot(object)])
    XCTAssertEqual(matches.map(\.id), [object.id])
    XCTAssertFalse(matches[0].match.ranges.isEmpty)
  }

  @MainActor
  func testPreparedSearchTextAvoidsReopeningPayloadAndInvalidatesOnEdit() async throws {
    let item = historyItemWithTitle("display title")
    let content = try XCTUnwrap(item.contents.first)
    XCTAssertTrue(content.externalize())
    item.indexedText = "full text containing unique needle beyond the display title"
    item.indexedTextKey = item.payloadKey
    let object = HistoryItemDecorator(item)
    let worker = HistorySearchWorker()
    let path = try XCTUnwrap(content.storagePath)
    try FileManager.default.removeItem(atPath: path)
    let matches = await worker.search("unique needle", mode: .exact, within: [HistorySearchSnapshot(object)])
    XCTAssertEqual(matches.map(\.id), [object.id])
    content.replaceData(Data("edited content".utf8))
    let edited = await worker.search("unique needle", mode: .exact, within: [HistorySearchSnapshot(object)])
    XCTAssertTrue(edited.isEmpty)
  }

  @MainActor
  func testWorkerMatchesSynchronousSearchAndInvalidatesEditedPayload() async throws {
    // Use a separate model context and payload directory: the application's
    // asynchronous history maintenance must not prune search fixtures.
    let container = try ModelContainer(
      for: HistoryItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
    )
    defer { withExtendedLifetime(container) {} }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    func fixture(_ text: String) throws -> HistoryItem {
      let url = directory.appendingPathComponent(UUID().uuidString)
      try Data(text.utf8).write(to: url)
      let item = HistoryItem()
      container.mainContext.insert(item)
      let content = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue)
      content.storagePath = url.path
      item.contents = [content]
      item.title = item.generateTitle()
      return item
    }
    let first = try fixture(String(repeating: "x", count: 6_000) + " needle 👩🏽‍💻")
    let second = try fixture("Needle in title")
    let objects = [HistoryItemDecorator(first), HistoryItemDecorator(second)]
    let worker = HistorySearchWorker()
    for mode in Search.Mode.allCases {
      Defaults[.searchMode] = mode
      let expected = Search().search(string: "needle", within: objects)
      let actual = await worker.search("needle", mode: mode, within: objects.map { HistorySearchSnapshot($0) })
      XCTAssertEqual(actual.map(\.id), expected.map { $0.object.id }, mode.rawValue)
      XCTAssertEqual(actual.map { $0.match.ranges }, expected.map(\.ranges), mode.rawValue)
    }
    let replacement = directory.appendingPathComponent(UUID().uuidString)
    try Data("replacement".utf8).write(to: replacement)
    first.contents[0].storagePath = replacement.path
    let updated = await worker.search("needle", mode: .exact, within: [HistorySearchSnapshot(objects[0])])
    XCTAssertTrue(updated.isEmpty)
  }

  @MainActor
  func testWorkerCancellationReturnsNoResults() async {
    let snapshot = HistorySearchSnapshot(HistoryItemDecorator(historyItemWithTitle("needle")))
    let worker = HistorySearchWorker()
    let task = Task { await worker.search("needle", mode: .mixed, within: [snapshot]) }
    task.cancel()
    let result = await task.value
    XCTAssertTrue(result.isEmpty)
  }

  @MainActor
  func testWorkerMixedModePrefersExactMatchesAnywhereInHistory() async {
    let objects = ["bar", "foo.*"].map { HistoryItemDecorator(historyItemWithTitle($0)) }
    let worker = HistorySearchWorker()
    let matches = await worker.search(".*", mode: .mixed, within: objects.map { HistorySearchSnapshot($0) })
    XCTAssertEqual(matches.map(\.id), [objects[1].id])
  }

  @MainActor
  func testThrottlerRunsImmediatelyAfterIdle() async {
    let throttler = Throttler(minimumDelay: 10)
    let ran = expectation(description: "Idle throttle does not wait ten seconds")
    throttler.throttle { ran.fulfill() }
    await fulfillment(of: [ran], timeout: 1)
    throttler.cancel()
  }

  @MainActor
  func testThrottlerReplacesAndCancelsPendingWork() async {
    let throttler = Throttler(minimumDelay: 0.1)
    let first = expectation(description: "First run")
    throttler.throttle { first.fulfill() }
    await fulfillment(of: [first], timeout: 1)
    let replaced = expectation(description: "Replaced work")
    replaced.isInverted = true
    let latest = expectation(description: "Latest work")
    throttler.throttle { replaced.fulfill() }
    throttler.throttle { latest.fulfill() }
    await fulfillment(of: [latest, replaced], timeout: 0.3)
    let cancelled = expectation(description: "Cancelled work")
    cancelled.isInverted = true
    throttler.throttle { cancelled.fulfill() }
    throttler.cancel()
    await fulfillment(of: [cancelled], timeout: 0.2)
  }

  @MainActor
  func testSearchFindsTextBeyondTheDisplayTitleAndFuzzyLimit() {
    let content = String(repeating: "x", count: 6_000) + " uniqueNeedle"
    let item = HistoryItem(contents: [HistoryItemContent(type: "public.utf8-plain-text", value: Data(content.utf8))])
    item.title = item.generateTitle()
    let decorated = HistoryItemDecorator(item)
    XCTAssertFalse(decorated.title.contains("uniqueNeedle"))

    for mode in Search.Mode.allCases {
      Defaults[.searchMode] = mode
      let results = Search().search(string: "uniqueNeedle", within: [decorated])
      XCTAssertEqual(results.map(\.object), [decorated], mode.rawValue)
      XCTAssertTrue(results.first?.ranges.isEmpty == true)
      decorated.highlight("uniqueNeedle", results.first?.ranges ?? [])
    }
  }

  @MainActor
  func testFuzzySearchFindsMisspellingInTheMiddleOfALaterChunk() {
    Defaults[.searchMode] = .fuzzy
    let text = String(repeating: "x", count: 6_000) + "needle" + String(repeating: "x", count: 1_000)
    let item = HistoryItem(contents: [HistoryItemContent(type: "public.utf8-plain-text", value: Data(text.utf8))])
    item.title = item.generateTitle()
    let decorated = HistoryItemDecorator(item)
    XCTAssertEqual(Search().search(string: "nedle", within: [decorated]).map(\.object), [decorated])
  }

  let savedSearchMode = Defaults[.searchMode]
  var items: [Search.Searchable]!

  override func tearDown() {
    super.tearDown()
    Defaults[.searchMode] = savedSearchMode
  }

  @MainActor
  func testSimpleSearch() { // swiftlint:disable:this function_body_length
    Defaults[.searchMode] = Search.Mode.exact
    items = [
      HistoryItemDecorator(historyItemWithTitle("foo bar baz")),
      HistoryItemDecorator(historyItemWithTitle("foo bar zaz")),
      HistoryItemDecorator(historyItemWithTitle("xxx yyy zzz"))
    ]

    XCTAssertEqual(search(""), [
      Search.SearchResult(score: nil, object: items[0], ranges: []),
      Search.SearchResult(score: nil, object: items[1], ranges: []),
      Search.SearchResult(score: nil, object: items[2], ranges: [])
    ])
    XCTAssertEqual(search("z"), [
      Search.SearchResult(
        score: nil,
        object: items[0],
        ranges: [range(from: 10, to: 10, in: items[0])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[1],
        ranges: [range(from: 8, to: 8, in: items[1])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[2],
        ranges: [range(from: 8, to: 8, in: items[2])]
      )
    ])
    XCTAssertEqual(search("foo"), [
      Search.SearchResult(
        score: nil,
        object: items[0],
        ranges: [range(from: 0, to: 2, in: items[0])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[1],
        ranges: [range(from: 0, to: 2, in: items[1])]
      )
    ])
    XCTAssertEqual(search("za"), [
      Search.SearchResult(
        score: nil,
        object: items[1],
        ranges: [range(from: 8, to: 9, in: items[1])]
      )
    ])
    XCTAssertEqual(search("yyy"), [
      Search.SearchResult(
        score: nil,
        object: items[2],
        ranges: [range(from: 4, to: 6, in: items[2])]
      )
    ])
    XCTAssertEqual(search("fbb"), [])
    XCTAssertEqual(search("m"), [])
  }

  @MainActor
  func testFuzzySearch() { // swiftlint:disable:this function_body_length
    Defaults[.searchMode] = Search.Mode.fuzzy
    items = [
      HistoryItemDecorator(historyItemWithTitle("foo bar baz")),
      HistoryItemDecorator(historyItemWithTitle("foo bar zaz")),
      HistoryItemDecorator(historyItemWithTitle("xxx yyy zzz"))
    ]

    XCTAssertEqual(search(""), [
      Search.SearchResult(score: nil, object: items[0], ranges: []),
      Search.SearchResult(score: nil, object: items[1], ranges: []),
      Search.SearchResult(score: nil, object: items[2], ranges: [])
    ])
    XCTAssertEqual(search("z"), [
      Search.SearchResult(
        score: 0.08,
        object: items[1],
        ranges: [range(from: 8, to: 8, in: items[1]), range(from: 10, to: 10, in: items[1])]
      ),
      Search.SearchResult(
        score: 0.08,
        object: items[2],
        ranges: [range(from: 8, to: 10, in: items[2])]
      ),
      Search.SearchResult(
        score: 0.1,
        object: items[0],
        ranges: [range(from: 10, to: 10, in: items[0])]
      )
    ])
    XCTAssertEqual(search("foo"), [
      Search.SearchResult(
        score: 0.0,
        object: items[0],
        ranges: [range(from: 0, to: 2, in: items[0])]
      ),
      Search.SearchResult(
        score: 0.0,
        object: items[1],
        ranges: [range(from: 0, to: 2, in: items[1])]
      )
    ])
    XCTAssertEqual(search("za"), [
      Search.SearchResult(
        score: 0.08,
        object: items[1],
        ranges: [range(from: 5, to: 5, in: items[1]), range(from: 8, to: 9, in: items[1])]
      ),
      Search.SearchResult(
        score: 0.54,
        object: items[0],
        ranges: [range(from: 5, to: 5, in: items[0]), range(from: 9, to: 10, in: items[0])]
      ),
      Search.SearchResult(
        score: 0.58,
        object: items[2],
        ranges: [range(from: 8, to: 10, in: items[2])]
      )
    ])
    XCTAssertEqual(search("yyy"), [
      Search.SearchResult(
        score: 0.04,
        object: items[2],
        ranges: [range(from: 4, to: 6, in: items[2])]
      )
    ])
    XCTAssertEqual(search("fbb"), [
      Search.SearchResult(
        score: 0.6666666666666666,
        object: items[0],
        ranges: [
          range(from: 0, to: 0, in: items[0]),
          range(from: 4, to: 4, in: items[0]),
          range(from: 8, to: 8, in: items[0])
        ]
      ),
      Search.SearchResult(
        score: 0.6666666666666666,
        object: items[1],
        ranges: [range(from: 0, to: 0, in: items[1]), range(from: 4, to: 4, in: items[1])])
    ])
    XCTAssertEqual(search("m"), [])
  }

  @MainActor
  func testRegexpSearch() { // swiftlint:disable:this function_body_length
    Defaults[.searchMode] = Search.Mode.regexp
    items = [
      HistoryItemDecorator(historyItemWithTitle("foo bar baz")),
      HistoryItemDecorator(historyItemWithTitle("foo bar zaz")),
      HistoryItemDecorator(historyItemWithTitle("xxx yyy zzz"))
    ]

    XCTAssertEqual(search(""), [
      Search.SearchResult(score: nil, object: items[0], ranges: []),
      Search.SearchResult(score: nil, object: items[1], ranges: []),
      Search.SearchResult(score: nil, object: items[2], ranges: [])
    ])
    XCTAssertEqual(search("z+"), [
      Search.SearchResult(
        score: nil,
        object: items[0],
        ranges: [range(from: 10, to: 10, in: items[0])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[1],
        ranges: [range(from: 8, to: 8, in: items[1])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[2],
        ranges: [range(from: 8, to: 10, in: items[2])]
      )
    ])
    XCTAssertEqual(search("z*"), [
      Search.SearchResult(
        score: nil,
        object: items[0],
        ranges: [range(from: 0, to: -1, in: items[0])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[1],
        ranges: [range(from: 0, to: -1, in: items[1])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[2],
        ranges: [range(from: 0, to: -1, in: items[2])]
      )
    ])
    XCTAssertEqual(search("^foo"), [
      Search.SearchResult(
        score: nil,
        object: items[0], ranges: [range(from: 0, to: 2, in: items[0])]
      ),
      Search.SearchResult(
        score: nil,
        object: items[1], ranges: [range(from: 0, to: 2, in: items[1])]
      )
    ])
    XCTAssertEqual(search(" za"), [
      Search.SearchResult(
        score: nil,
        object: items[1],
        ranges: [range(from: 7, to: 9, in: items[1])]
      )
    ])
    XCTAssertEqual(search("[y]+"), [
      Search.SearchResult(
        score: nil,
        object: items[2],
        ranges: [range(from: 4, to: 6, in: items[2])]
      )
    ])
    XCTAssertEqual(search("fbb"), [])
    XCTAssertEqual(search("m"), [])
  }

  private func search(_ string: String) -> [Search.SearchResult] {
    return Search().search(string: string, within: items)
  }

  // swiftlint:disable:next identifier_name
  private func range(from: Int, to: Int, in item: HistoryItemDecorator) -> Range<String.Index> {
    let startIndex = item.title.startIndex
    let lowerBound = item.title.index(startIndex, offsetBy: from)
    let upperBound = item.title.index(startIndex, offsetBy: to + 1)

    return lowerBound..<upperBound
  }

  @MainActor
  private func historyItemWithTitle(_ value: String?) -> HistoryItem {
    let contents = [
      HistoryItemContent(
        type: NSPasteboard.PasteboardType.string.rawValue,
        value: value?.data(using: .utf8)
      )
    ]
    let item = HistoryItem()
    Storage.shared.context.insert(item)
    item.contents = contents
    item.title = item.generateTitle()

    return item
  }
}
