import AppKit
import XCTest
@testable import Maccy

@MainActor
final class PerformanceTests: XCTestCase {
  func testFontCoverageCacheLatency() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("coverage")
    // Bypass the process-wide lazy value, not the font inventory or file validation.
    var cold = SyntheticBenchmark(name: "picker.fonts.build", scale: 1)
    let scanned = await cold.sample {
      await Task.detached { CharacterSupport.installedCoverage(cacheURL: url) }.value
    }
    try cold.report()
    let saved = try Data(contentsOf: url)
    print("Font coverage cache bytes: \(saved.count)")
    var warm = SyntheticBenchmark(name: "picker.fonts.read", scale: 1)
    for _ in 0..<5 {
      let restored = await warm.sample {
        await Task.detached { CharacterSupport.installedCoverage(cacheURL: url) }.value
      }
      XCTAssertEqual(restored, scanned)
    }
    try warm.report()
  }

  // Measure only local preparation. Never activate a recipient or select an input source.
  func testPickerLatency() async throws {
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let catalog = UnicodeCatalog(defaults: defaults)
    let model = CharacterPickerModel(catalog: catalog)
    var load = SyntheticBenchmark(name: "picker.catalog", scale: 1)
    await load.sample { await catalog.load() }
    try load.report()
    var browse = SyntheticBenchmark(name: "picker.browse", scale: CharacterPickerModel.pageSize)
    let page = try await browse.sample {
      try await catalog.page(
        offset: 0, limit: CharacterPickerModel.pageSize, supportedOnly: true, groupVariants: true
      )
    }
    try browse.report()
    let first = try XCTUnwrap(page.first)
    var count = SyntheticBenchmark(name: "picker.remaining-count", scale: catalog.count)
    let total = try await count.sample {
      try await catalog.resultCount(query: nil, supportedOnly: true, groupVariants: true)
    }
    XCTAssertGreaterThan(total, page.count)
    try count.report()
    var search = SyntheticBenchmark(name: "picker.search", scale: CharacterPickerModel.pageSize)
    for query in ["smile", "heart", "arrow", "emdash", "wave"] {
      await search.sample { await model.load(query: query) }
      XCTAssertFalse(model.failed)
      XCTAssertNotNil(model.item(at: 0), query)
    }
    try search.report()
    var selection = SyntheticBenchmark(name: "picker.selection.prepare", scale: 1)
    for _ in 0..<21 {
      let payload = await selection.sample {
        catalog.refreshSkinTone()
        let item = catalog.applyingSkinTone(to: first)
        let request = PickerInsertionRequest(pid: 42, bundleID: "test.target", text: item.value).encoded()
        _ = EmojiInputSource.find()
        return request
      }
      XCTAssertNotNil(payload)
      catalog.record(first)
    }
    try selection.report()
    await catalog.releaseMemory()
  }

  func testPopupMemoryLifecycle() async throws {
    let worker = HistorySearchWorker(observesMemoryPressure: false)
    let memory = PopupMemoryController(idleDelay: .zero) { await worker.clearCache() }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let snapshots = try (0..<32).map { index in
      let file = root.appendingPathComponent(String(index))
      try Data(repeating: 65, count: 256 * 1024).write(to: file)
      let content = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue)
      content.storagePath = file.path
      return HistorySearchSnapshot(item: HistoryItem(contents: [content]))
    }

    try SyntheticBenchmark.reportMemory("popup.before-startup", cycle: 0)
    try SyntheticBenchmark.reportMemory("popup.before-use", cycle: 0)
    for snapshot in snapshots { _ = await worker.prepareText(for: snapshot) }
    let indexedBytes = await worker.cachedTextBytes
    XCTAssertEqual(indexedBytes, 0)
    try SyntheticBenchmark.reportMemory("popup.indexed", cycle: 0)
    memory.opened()
    let results = await worker.search("AAA", mode: .exact, within: snapshots)
    XCTAssertEqual(results.count, snapshots.count)
    let searchBytes = await worker.cachedTextBytes
    XCTAssertGreaterThan(searchBytes, 0)
    try SyntheticBenchmark.reportMemory("popup.searched", cycle: 0)

    for opening in 1...2 {
      var firstPage = SyntheticBenchmark(name: "picker.open.\(opening)", scale: CharacterPickerModel.pageSize)
      let picker = CharacterPickerModel()
      await firstPage.sample { await picker.load(query: "") }
      XCTAssertNotNil(picker.item(at: 0))
      try firstPage.report()
      picker.reset()
      await UnicodeCatalog.shared.releaseMemory()
    }
    try SyntheticBenchmark.reportMemory("popup.closed", cycle: 0)
    memory.closed()
    await memory.idleTask?.value
    try await Task.sleep(for: .seconds(1))
    let idleBytes = await worker.cachedTextBytes
    XCTAssertEqual(idleBytes, 0)
    print("Cache bytes: indexing=\(indexedBytes) search=\(searchBytes) idle=\(idleBytes)")
    try SyntheticBenchmark.reportMemory("popup.idle", cycle: 0)
  }

  func testHistorySortAndQuickUtilityQueries() async throws {
    let rows = (0..<10_000).map { index in
      let item = HistoryItem()
      item.numberOfCopies = (index * 37) % 101
      if index < 10 { item.pin = String(index) }
      return item
    }
    let sorter = Sorter()
    let queries = ["safari", "notes", "downloads", "date 2024-02-29"]
    let expected = sorter.sort(rows, by: .numberOfCopies)
    let counts = queries.map { QuickUtilityParser.localResults(for: $0).count }
    var sorting = SyntheticBenchmark(name: "history.sort", scale: rows.count)
    var utilities = SyntheticBenchmark(name: "quick.utilities.mixed", scale: 100)
    for _ in 0..<7 {
      let sorted = await sorting.sample { sorter.sort(rows, by: .numberOfCopies) }
      XCTAssertEqual(sorted, expected)
      let count = await utilities.sample {
        (0..<100).reduce(0) { $0 + QuickUtilityParser.localResults(for: queries[$1 % queries.count]).count }
      }
      XCTAssertEqual(count, counts.reduce(0, +) * 25)
    }
    try sorting.report()
    try utilities.report()
  }

  func testSearchPreparationComparedWithIntermediateArrays() async throws {
    let rows = (0..<10_000).map { index in
      let item = HistoryItem()
      item.title = "Synthetic row \(index)"
      return HistoryItemDecorator(item)
    }
    var previous = SyntheticBenchmark(name: "search.preparation.previous.intermediate-arrays", scale: rows.count)
    var current = SyntheticBenchmark(name: "search.preparation.current.single-pass", scale: rows.count)
    for _ in 0..<9 {
      let old = await previous.sample {
        let snapshots = rows.filter { !$0.item.isDeleted }.map { HistorySearchSnapshot($0) }
        let lookup = Dictionary(uniqueKeysWithValues: rows.filter { !$0.item.isDeleted }.map { ($0.id, $0) })
        return (snapshots, lookup)
      }
      let new = await current.sample {
        (History.makeSearchSnapshots(from: rows), History.currentSearchItems(from: rows))
      }
      XCTAssertEqual(old.0.map(\.id), new.0.map(\.id))
      XCTAssertEqual(Set(old.1.keys), Set(new.1.keys))
      XCTAssertTrue(new.0.allSatisfy { $0.isCurrent(new.1[$0.id]!) })
    }
    try previous.report()
    try current.report()
  }

  func testRepeatedSearchCancellationAndResourceCleanup() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("MaccyTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("payload.txt")
    try Data((String(repeating: "search payload ", count: 16_384) + "needle").utf8).write(to: file)
    let content = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue)
    content.storagePath = file.path
    let item = HistoryItem(contents: [content])
    item.title = "row"
    let snapshot = HistorySearchSnapshot(item: item)
    let worker = HistorySearchWorker(observesMemoryPressure: false)
    let files = FileSearchIndex()
    let glyphs = CharacterGlyphRenderer()
    try SyntheticBenchmark.reportMemory("resources.baseline", cycle: 0)
    for cycle in 1...100 {
      await worker.handleMemoryPressure(.normal)
      let matches = await worker.search("needle", mode: .exact, within: [snapshot])
      XCTAssertEqual(matches.map(\.id), [snapshot.id])
      let cancelled = Task { await worker.search("absent", mode: .mixed, within: [snapshot]) }
      cancelled.cancel()
      let cancelledResults = await cancelled.value
      XCTAssertTrue(cancelledResults.isEmpty)
      await worker.handleMemoryPressure(.warning)
      let textBytes = await worker.cachedTextBytes
      XCTAssertEqual(textBytes, 0)

      _ = await files.matchingFiles(in: [root], query: "payload")
      await files.removeAll()
      let fileCount = await files.cachedEntryCount
      XCTAssertEqual(fileCount, 0)
      for value in ["A", "B", "C", "D", "E", "F", "G", "H"] {
        _ = try await glyphs.image(for: .init(value: value, scale: 2, lightText: true))
      }
      await glyphs.removeAll()
      let imageCount = await glyphs.cachedImageCount
      XCTAssertEqual(imageCount, 0)
      if cycle.isMultiple(of: 10) {
        try SyntheticBenchmark.reportMemory("resources.released", cycle: cycle)
      }
    }
  }

  func testHistoryListPreparationComparedWithPreviousAllocations() async throws {
    let rows = (0..<10_000).map { index in
      let item = HistoryItem()
      if index.isMultiple(of: 10) { item.pin = "a" }
      let row = HistoryItemDecorator(item)
      row.isVisible = !index.isMultiple(of: 7)
      return row
    }
    var previous = SyntheticBenchmark(name: "history.list.previous.three-filters-and-copy", scale: rows.count)
    var current = SyntheticBenchmark(name: "history.list.current.single-pass-and-indexed", scale: rows.count)
    for _ in 0..<7 {
      let oldIDs = await previous.sample {
        let visible = rows.filter(\.isVisible)
        let pinned = visible.filter(\.isPinned)
        let unpinned = visible.filter(\.isUnpinned)
        return pinned.map(\.id) + Array(unpinned.enumerated()).map(\.element.id)
      }
      let newIDs = await current.sample {
        let sections = HistoryListView.visibleSections(rows)
        return sections.pinned.map(\.id) + IndexedListItems(items: sections.unpinned).map(\.id)
      }
      XCTAssertEqual(oldIDs, newIDs)
    }
    try previous.report()
    try current.report()
  }

  func testRTFMenuPreparationComparedWithUncachedParsing() async throws {
    let items = try (0..<100).map { index in
      let text = "Synthetic menu \(index) " + String(repeating: "formatted clipboard text 🦊 ", count: 100)
      let data = try XCTUnwrap(NSAttributedString(string: text).rtf(
        from: NSRange(location: 0, length: (text as NSString).length), documentAttributes: [:]))
      let content = HistoryItemContent(type: NSPasteboard.PasteboardType.rtf.rawValue, value: data)
      XCTAssertTrue(content.externalize())
      return HistoryItem(contents: [content])
    }
    defer {
      for item in items {
        for content in item.contents {
          if let path = content.storagePath { try? FileManager.default.removeItem(atPath: path) }
        }
      }
    }
    var previous = SyntheticBenchmark(name: "menu.rtf.previous.double-parse", scale: items.count)
    var cold = SyntheticBenchmark(name: "menu.rtf.current.cold", scale: items.count)
    var warm = SyntheticBenchmark(name: "menu.rtf.current.warm", scale: items.count)
    let first = await cold.sample { items.filter { $0.forceInsertText != nil }.count }
    XCTAssertEqual(first, items.count)
    try cold.report()
    for _ in 0..<5 {
      let oldCount = await previous.sample {
        items.filter {
          let first = $0.text ?? $0.rtf?.string
          let second = $0.text ?? $0.rtf?.string
          return first?.isEmpty == false && second?.isEmpty == false
        }.count
      }
      let newCount = await warm.sample { items.filter { $0.forceInsertText != nil }.count }
      XCTAssertEqual(oldCount, newCount)
      XCTAssertEqual(newCount, items.count)
    }
    try previous.report()
    try warm.report()
  }

  override func setUpWithError() throws {
    try super.setUpWithError()
    try BenchmarkRun.skipUnlessEnabled()
    XCTAssertTrue(AppDelegate.isTesting, "Benchmarks require isolated application resources")
    guard AppDelegate.isTesting else { throw XCTSkip("Never benchmark production storage") }
  }

  func testPreparedSearchScalingAndRepeatedQueries() async throws {
    for size in [500, 2_000, HistorySizeLimits.maximum] {
      let snapshots = preparedSnapshots(count: size)
      let worker = HistorySearchWorker()
      let query = "unique-needle-\(size - 1) "
      let expected = [snapshots[size - 1].id]
      var cold = SyntheticBenchmark(name: "search.prepared.cold.exact", scale: size)
      let first = await cold.sample { await worker.search(query, mode: .exact, within: snapshots) }
      XCTAssertEqual(first.map(\.id), expected)
      try cold.report()

      // Distinct misses and exact hits exercise a working set larger than the
      // folded-text cache, not just a cached title or the same lucky query.
      for mode in [Search.Mode.exact, .mixed] {
        var benchmark = SyntheticBenchmark(name: "search.prepared.warm.\(mode.rawValue)", scale: size)
        for iteration in 0..<7 {
          let hit = iteration.isMultiple(of: 2)
          let results = await benchmark.sample {
            await worker.search(hit ? query : "a missing query longer than thirty two characters",
                                mode: mode, within: snapshots)
          }
          XCTAssertEqual(results.map(\.id), hit ? expected : [])
        }
        try benchmark.report()
      }
    }
  }

  func testLiteralMatchingStrategiesOnLargePayloads() async throws {
    let texts = preparedSnapshots(count: 2_000).compactMap(\.preparedText)
    let query = "unique-needle-1999 "
    var folded = SyntheticBenchmark(name: "literal.fold-and-contains", scale: texts.count)
    var native = SyntheticBenchmark(name: "literal.foundation-range", scale: texts.count)
    var ascii = SyntheticBenchmark(name: "literal.ascii-lowercase", scale: texts.count)
    var bytes = SyntheticBenchmark(name: "literal.ascii-byte-scan", scale: texts.count)
    let matcher = Search.Matcher(string: query)
    for _ in 0..<5 {
      let foldedCount = await folded.sample {
        texts.reduce(0) {
          $0 + ($1.folding(options: .caseInsensitive, locale: nil)
            .precomposedStringWithCanonicalMapping.contains(query) ? 1 : 0)
        }
      }
      let nativeCount = await native.sample {
        texts.reduce(0) { $0 + ($1.range(of: query, options: .caseInsensitive) != nil ? 1 : 0) }
      }
      let asciiCount = await ascii.sample {
        texts.reduce(0) { $0 + ($1.utf8.allSatisfy({ $0 < 128 }) && $1.lowercased().contains(query) ? 1 : 0) }
      }
      let bytesCount = await bytes.sample {
        texts.reduce(0) { $0 + (matcher.match(in: $1, mode: .exact, payload: true) != nil ? 1 : 0) }
      }
      XCTAssertEqual(foldedCount, 1)
      XCTAssertEqual(nativeCount, foldedCount)
      XCTAssertEqual(asciiCount, foldedCount)
      XCTAssertEqual(bytesCount, foldedCount)
    }
    try folded.report()
    try native.report()
    try ascii.report()
    try bytes.report()
  }

  func testASCIIScanAgainstPreviousAlgorithmInTheSameProcess() async throws {
    let texts = preparedSnapshots(count: 2_000).compactMap(\.preparedText)
    let query = "unique-needle-1999 "
    let previous = PreviousASCIIScan(query)
    let current = try XCTUnwrap(ASCIILiteralMatcher(query))
    var before = SyntheticBenchmark(name: "literal.ascii.previous-two-pass", scale: texts.count)
    var after = SyntheticBenchmark(name: "literal.ascii.current", scale: texts.count)
    for iteration in 0..<7 {
      // Alternate order so neither strategy always receives warmer buffers.
      let counts: [Int]
      if iteration.isMultiple(of: 2) {
        let old = await before.sample { texts.filter { previous.contains(in: $0) }.count }
        let new = await after.sample { texts.filter { current.contains(in: $0) == true }.count }
        counts = [old, new]
      } else {
        let new = await after.sample { texts.filter { current.contains(in: $0) == true }.count }
        let old = await before.sample { texts.filter { previous.contains(in: $0) }.count }
        counts = [old, new]
      }
      XCTAssertEqual(counts, [1, 1])
    }
    try before.report()
    try after.report()
  }

  func testFuzzyMissesAndRegexTailHitsScaleAcrossPayloads() async throws {
    for size in [500, 2_000] {
      let snapshots = preparedSnapshots(count: size)
      let worker = HistorySearchWorker()
      // A supported 32-character Fuse pattern, not the long-query literal
      // fallback. None of the synthetic payloads contains the letter z.
      let absent = String(repeating: "z", count: 32)
      let regex = "unique-needle-(123|\(size - 1)) "
      var fuzzy = SyntheticBenchmark(name: "search.prepared.fuzzy.miss", scale: size)
      var regular = SyntheticBenchmark(name: "search.prepared.regexp.tail-hits", scale: size)
      for _ in 0..<5 {
        let misses = await fuzzy.sample { await worker.search(absent, mode: .fuzzy, within: snapshots) }
        XCTAssertTrue(misses.isEmpty)
        let hits = await regular.sample { await worker.search(regex, mode: .regexp, within: snapshots) }
        XCTAssertEqual(hits.map(\.id), [snapshots[123].id, snapshots[size - 1].id])
      }
      try fuzzy.report()
      try regular.report()
    }
  }

  func testSearchCancellationUnderMaximumLoad() async throws {
    let snapshots = preparedSnapshots(count: HistorySizeLimits.maximum)
    let worker = HistorySearchWorker()
    var benchmark = SyntheticBenchmark(name: "search.cancel.maximum", scale: snapshots.count)
    for _ in 0..<7 {
      let task = Task.detached {
        await worker.search("an absent fuzzy needle", mode: .fuzzy, within: snapshots)
      }
      // Let work begin, then measure cancellation rather than startup.
      try await Task.sleep(for: .milliseconds(5))
      let results = await benchmark.sample {
        task.cancel()
        return await task.value
      }
      XCTAssertTrue(results.isEmpty)
    }
    try benchmark.report()
  }

  func testUnicodePreparedPayloadSearchAgainstLegacyCost() async throws {
    let snapshots = preparedSnapshots(count: 500, body: "Zażółć gęślą jaźń. Cafe\u{301}. Straße. 👩🏽‍💻 ")
    let query = "unique-needle-499 "
    let texts = snapshots.compactMap(\.preparedText)
    let worker = HistorySearchWorker()
    var legacy = SyntheticBenchmark(name: "search.unicode.legacy-fold", scale: snapshots.count)
    var current = SyntheticBenchmark(name: "search.unicode.prepared.exact", scale: snapshots.count)
    for _ in 0..<7 {
      let count = await legacy.sample {
        texts.reduce(0) {
          $0 + ($1.folding(options: .caseInsensitive, locale: nil)
            .precomposedStringWithCanonicalMapping.contains(query) ? 1 : 0)
        }
      }
      let found = await current.sample { await worker.search(query, mode: .exact, within: snapshots) }
      XCTAssertEqual(count, 1)
      XCTAssertEqual(found.map(\.id), [snapshots[499].id])
    }
    try legacy.report()
    try current.report()
  }

  func testBackgroundSearchAllowsMainActorHeartbeat() async throws {
    let snapshots = preparedSnapshots(count: HistorySizeLimits.maximum)
    let worker = HistorySearchWorker()
    let started = expectation(description: "Background search started")
    let heartbeat = expectation(description: "Main actor remains available while matching")
    let task = Task.detached {
      started.fulfill()
      return await worker.search("a needle which does not exist", mode: .exact, within: snapshots)
    }
    defer { task.cancel() }
    await fulfillment(of: [started], timeout: 3)
    Task { @MainActor in heartbeat.fulfill() }
    await fulfillment(of: [heartbeat], timeout: 1)
    let results = await task.value
    XCTAssertTrue(results.isEmpty)
  }

  func testThumbnailColdWarmAndConcurrentBurst() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let bitmap = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 2_048, pixelsHigh: 2_048, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0
    ))
    // Deterministic textured data avoids the unrealistic tiny solid-color PNG.
    let pixels = try XCTUnwrap(bitmap.bitmapData)
    for y in 0..<bitmap.pixelsHigh {
      for x in 0..<bitmap.pixelsWide {
        let offset = y * bitmap.bytesPerRow + x * 4
        pixels[offset] = UInt8(truncatingIfNeeded: x &* 17 ^ y &* 31)
        pixels[offset + 1] = UInt8(truncatingIfNeeded: x ^ y)
        pixels[offset + 2] = UInt8(truncatingIfNeeded: x &* 7 &+ y &* 11)
        pixels[offset + 3] = 255
      }
    }
    let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    let urls = try (0..<32).map { index in
      let url = root.appendingPathComponent("\(index).png")
      try data.write(to: url)
      return url
    }
    let size = NSSize(width: 80, height: 40)
    let loader = ImageThumbnailLoader()
    var cold = SyntheticBenchmark(name: "thumbnail.cold.2048px", scale: urls.count)
    var warm = SyntheticBenchmark(name: "thumbnail.warm.2048px", scale: urls.count)
    for url in urls {
      let image = await cold.sample { await loader.thumbnail(from: .file(url), fitting: size) }
      XCTAssertEqual(image?.pixelSize, NSSize(width: 2_048, height: 2_048))
      let representation = try XCTUnwrap(image?.image?.representations.first)
      XCTAssertLessThanOrEqual(max(representation.pixelsWide, representation.pixelsHigh), 80)
      let cached = await warm.sample { await loader.thumbnail(from: .file(url), fitting: size) }
      XCTAssertTrue(image?.image === cached?.image)
    }
    try cold.report()
    try warm.report()
    var burst = SyntheticBenchmark(name: "thumbnail.concurrent.cached-burst", scale: 128)
    let count = await burst.sample {
      await withTaskGroup(of: Bool.self, returning: Int.self) { group in
        for index in 0..<128 {
          let url = urls[index % urls.count]
          group.addTask { await loader.image(from: .file(url), fitting: size) != nil }
        }
        var count = 0
        for await succeeded in group { if succeeded { count += 1 } }
        return count
      }
    }
    XCTAssertEqual(count, 128)
    try burst.report()
  }

  func testCalculatorTenThousandExpressions() async throws {
    let expressions = (0..<10_000).map { index in
      "\(index % 101)-(-\(index % 17))*\(index % 13)^2"
    }
    let expected: [Double?] = (0..<10_000).map { index in
      let left = index % 101
      let multiplier = index % 17
      let base = index % 13
      return Double(left + multiplier * base * base)
    }
    var benchmark = SyntheticBenchmark(name: "quick-search.calculator", scale: expressions.count)
    for _ in 0..<7 {
      let values = await benchmark.sample { expressions.map(ExpressionParser.evaluate) }
      XCTAssertEqual(values, expected)
    }
    for invalid in ["1/0", "sqrt(-1)", "2^10000", "NaN", "1+", String(repeating: "(", count: 101)] {
      XCTAssertNil(ExpressionParser.evaluate(invalid))
    }
    try benchmark.report()
  }

  func testSnippetLargeUnicodeTemplateRendering() async throws {
    for count in [200, 1_000] {
      let source = "{{ }}\n" + (0..<count).map { "👩🏽‍💻 {{field\($0)|default}}\n" }.joined() + "{{:}}"
      let values = Dictionary(uniqueKeysWithValues: (0..<count).map { index in
        ("field\(index)", "value-\(index)-Cafe\u{301}-{{literal}}")
      })
      let expected = "{{ }}\n" + (0..<count).map { "👩🏽‍💻 \(values["field\($0)"]!)\n" }.joined() + "{{:}}"
      let template = SnippetTemplate(source)
      XCTAssertEqual(template.fields.count, count)
      var benchmark = SyntheticBenchmark(name: "snippet.unicode.render", scale: count)
      for _ in 0..<5 {
        let rendered = await benchmark.sample { template.render(values: values, clipboard: "unused") }
        XCTAssertEqual(rendered, expected, "Replacement text must not be interpreted as another placeholder")
      }
      try benchmark.report()
    }
  }

  func testMalformedSnippetParsingScalesWithInputSize() async throws {
    for count in [10_000, 100_000, 1_000_000] {
      let source = "{{" + String(repeating: " ", count: count)
      XCTAssertTrue(SnippetTemplate(source).fields.isEmpty)
      var benchmark = SyntheticBenchmark(name: "snippet.malformed.parse", scale: count)
      for _ in 0..<7 {
        let template = await benchmark.sample { SnippetTemplate(source) }
        XCTAssertTrue(template.fields.isEmpty)
        XCTAssertEqual(template.render(values: [:], clipboard: ""), source)
      }
      try benchmark.report()
    }
  }

  func testConfiguredScriptOutputAndConcurrentBurst() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("MaccyTests-\(UUID().uuidString)")
    let value = String(repeating: "synthetic 👋\n", count: 2_000)
    try Data(value.utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    var output = SyntheticBenchmark(name: "script.output.utf8", scale: value.utf8.count)
    for _ in 0..<7 {
      let result = try await output.sample {
        try await ProcessRunner.output(executable: URL(fileURLWithPath: "/bin/cat"), arguments: [file.path])
      }
      XCTAssertEqual(Data(result.utf8), Data(value.utf8))
    }
    try output.report()
    var burst = SyntheticBenchmark(name: "script.concurrent.burst", scale: 16)
    for _ in 0..<5 {
      let values = try await burst.sample {
        try await withThrowingTaskGroup(of: String.self, returning: Set<String>.self) { group in
          for index in 0..<16 {
            group.addTask {
              try await ProcessRunner.output(executable: URL(fileURLWithPath: "/usr/bin/printf"),
                                             arguments: ["%s", "fixture-\(index)"])
            }
          }
          var results = Set<String>()
          for try await value in group { results.insert(value) }
          return results
        }
      }
      XCTAssertEqual(values, Set((0..<16).map { "fixture-\($0)" }))
    }
    try burst.report()
  }

  func testManyScriptReferencesRunEachConfiguredCommandOnce() async throws {
    let commands = (0..<50).map { ScriptCommand(name: "Fixture\($0)", executable: "/bin/echo") }
    let template = SnippetTemplate((0..<1_000).map { "{{script:Fixture\($0 % 50)}}" }.joined(separator: " "))
    var benchmark = SyntheticBenchmark(name: "script.references.prepare", scale: 1_000)
    for _ in 0..<7 {
      var executions = 0
      let outputs = try await benchmark.sample {
        try await SnippetScriptResolver.outputs(for: template, commands: commands) { command in
          executions += 1
          return command.name
        }
      }
      XCTAssertEqual(executions, commands.count)
      XCTAssertEqual(outputs.count, commands.count)
      let expected = (0..<1_000).map { "Fixture\($0 % 50)" }.joined(separator: " ")
      XCTAssertEqual(template.render(values: [:], clipboard: "", scriptOutputs: outputs), expected)
    }
    try benchmark.report()
  }

  func testInteractiveScriptStreamingAndInputPerformance() async throws {
    let bytes = Data(String(repeating: "synthetic 👋\n", count: 3_000).utf8)
    var benchmark = SyntheticBenchmark(name: "script.interactive.echo", scale: bytes.count)
    for _ in 0..<7 {
      let output = try await benchmark.sample { try await self.interactiveEcho(bytes) }
      XCTAssertEqual(output.0, bytes)
      XCTAssertEqual(output.1, bytes)
    }
    try benchmark.report()
  }

  func testConsoleMegabyteLogStreamingAndNativeRendering() async throws {
    let bytes = Data(String(repeating: "synthetic log 👋\n", count: 50_000).utf8)
    let expected = String(decoding: bytes, as: UTF8.self)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("MaccyTests-\(UUID().uuidString)")
    try bytes.write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    var benchmark = SyntheticBenchmark(name: "script.console.log.render", scale: bytes.count)
    for _ in 0..<5 {
      let session = ScriptConsoleSession(
        command: ScriptCommand(name: "Synthetic log", executable: "/bin/cat", arguments: [file.path]), timeout: 5
      )
      let controller = ScriptConsoleWindowController(session: session) {}
      defer { controller.close(); session.stop() }
      let window = try XCTUnwrap(controller.window)
      window.orderFrontRegardless()
      let content = try XCTUnwrap(window.contentView)
      let complete = try await benchmark.sample {
        session.start()
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
          content.layoutSubtreeIfNeeded()
          if session.state == .completed, self.consoleLog(in: content)?.string == expected { return true }
          if case .failed = session.state { return false }
          try await Task.sleep(for: .milliseconds(5))
        }
        return false
      }
      XCTAssertTrue(complete, "The full live log must reach native text storage, not only the session model")
      XCTAssertEqual(session.log, expected)
      XCTAssertEqual(self.consoleLog(in: content)?.string, expected)
      XCTAssertEqual(self.consoleLog(in: content)?.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
                     NSFont.monospacedSystemFont(ofSize: 12, weight: .regular))
    }
    try benchmark.report()
  }

  private func consoleLog(in view: NSView) -> NSTextView? {
    if let text = view as? NSTextView, !text.isEditable { return text }
    return view.subviews.lazy.compactMap { self.consoleLog(in: $0) }.first
  }

  private func interactiveEcho(_ bytes: Data) async throws -> (Data, Data) {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, Data), Error>) in
      var streamed = Data()
      var inputError: Error?
      let execution = ProcessRunner.runInteractive(
        executable: URL(fileURLWithPath: "/bin/cat"), arguments: [], timeout: 3,
        onOutput: { streamed.append($0) },
        completion: { result in
          if let inputError { continuation.resume(throwing: inputError); return }
          switch result {
          case .success(let text): continuation.resume(returning: (Data(text.utf8), streamed))
          case .failure(let error): continuation.resume(throwing: error)
          }
        }
      )
      execution.sendInput(bytes) { if case .failure(let error) = $0 { inputError = error } }
      execution.closeInput()
    }
  }

  func testBundledCharacterCatalogInitialPagesAndScrolling() async throws {
    let url = try XCTUnwrap(Bundle.main.url(
      forResource: "UnicodeCatalog", withExtension: "sqlite", subdirectory: "Unicode"
    ))
    let catalog = UnicodeCatalog(catalogURL: url)
    await catalog.load()
    var preparation = SyntheticBenchmark(name: "unicode.support-index.prepare", scale: catalog.count)
    await preparation.sample { await catalog.preparePicker() }
    try preparation.report()
    var initial = SyntheticBenchmark(name: "unicode.initial-page.warm", scale: CharacterPickerModel.pageSize)
    for _ in 0..<21 {
      let result = try await initial.sample {
        try await catalog.initialPickerPage(query: nil, limit: CharacterPickerModel.pageSize)
      }
      XCTAssertGreaterThan(result.count, CharacterPickerModel.pageSize)
      XCTAssertEqual(result.items.count, CharacterPickerModel.pageSize)
    }
    try initial.report()
    let first = try await catalog.initialPickerPage(query: nil, limit: CharacterPickerModel.pageSize)
    var scrolling = SyntheticBenchmark(name: "unicode.scroll.random-pages", scale: first.count)
    for index in 0..<21 {
      let offset = (index * 7_919) % (first.count - CharacterPickerModel.pageSize)
      let page = try await scrolling.sample {
        try await catalog.page(query: nil, offset: offset, limit: CharacterPickerModel.pageSize,
                               supportedOnly: true, groupVariants: true)
      }
      XCTAssertEqual(page.count, CharacterPickerModel.pageSize)
      XCTAssertEqual(Set(page.map(\.value)).count, page.count)
    }
    try scrolling.report()
    await catalog.releaseMemory()
  }

  private func preparedSnapshots(count: Int, body: String = "Synthetic payload with MIXED case. ")
    -> [HistorySearchSnapshot] {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    return (0..<count).map { index in
      let content = HistoryItemContent(type: NSPasteboard.PasteboardType.string.rawValue)
      content.storagePath = root.appendingPathComponent("\(index)").path
      let item = HistoryItem(contents: [content])
      item.title = "synthetic row \(index)"
      item.indexedText = String(repeating: body, count: 180)
        + " unique-needle-\(index) "
      item.indexedTextKey = item.payloadKey
      return HistorySearchSnapshot(item: item)
    }
  }
}

/// Pinned pre-optimization ASCII algorithm, deliberately independent of the
/// current implementation so benchmark runs can compare identical workloads.
private struct PreviousASCIIScan {
  private let pattern: [UInt8]
  private let prefixes: [Int]

  init(_ query: String) {
    pattern = query.utf8.map(Self.lowercase)
    var prefixes = [Int](repeating: 0, count: pattern.count)
    var length = 0
    for index in pattern.indices.dropFirst() {
      while length > 0, pattern[index] != pattern[length] { length = prefixes[length - 1] }
      if pattern[index] == pattern[length] { length += 1 }
      prefixes[index] = length
    }
    self.prefixes = prefixes
  }

  func contains(in text: String) -> Bool {
    text.utf8.withContiguousStorageIfAvailable { contains(in: $0) }
      ?? Array(text.utf8).withUnsafeBufferPointer { contains(in: $0) }
  }

  private func contains(in bytes: UnsafeBufferPointer<UInt8>) -> Bool {
    for (index, byte) in bytes.enumerated() {
      if index.isMultiple(of: 4_096), Task.isCancelled { return false }
      if byte >= 128 { return false }
    }
    var matched = 0
    for (index, byte) in bytes.enumerated() {
      if index.isMultiple(of: 4_096), Task.isCancelled { return false }
      let lower = Self.lowercase(byte)
      while matched > 0, lower != pattern[matched] { matched = prefixes[matched - 1] }
      if lower == pattern[matched] {
        matched += 1
        if matched == pattern.count { return true }
      }
    }
    return false
  }

  private static func lowercase(_ byte: UInt8) -> UInt8 { byte >= 65 && byte <= 90 ? byte + 32 : byte }
}
