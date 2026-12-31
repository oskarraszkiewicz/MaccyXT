import XCTest
@testable import Maccy

final class LauncherCommandsTests: XCTestCase {
  func testCommandSearchIncludesLocalizedAndEnglishTitles() {
    for command in BuiltInCommand.allCases {
      XCTAssertTrue(command.searchTerms.contains(command.title))
    }
    let left = BuiltInCommand.windowLeftHalf
    XCTAssertEqual(left.title, String(localized: "Window: Left Half"))
    XCTAssertTrue(left.searchTerms.contains("Window: Left Half"))
    XCTAssertTrue(BuiltInCommand.clearClipboard.searchTerms.contains("Clear Clipboard"))
  }

  func testSystemUtilitiesHaveSearchAliasesAndExplicitEntryPoints() {
    let utilities: [(BuiltInCommand, String)] = [
      (.scanner, "skaner"), (.screenshot, "zrzut ekranu"),
      (.wirelessDiagnostics, "wifi"), (.printersAndScanners, "drukarki")
    ]
    for (command, alias) in utilities {
      XCTAssertTrue(BuiltInCommand.allCases.contains(command))
      XCTAssertTrue(command.keywords.contains(alias))
      XCTAssertFalse(command.title.isEmpty)
      XCTAssertEqual(command.subtitle, String(localized: "System Command"))
      XCTAssertNotNil(command.systemUtilityURL)
    }
    XCTAssertTrue(BuiltInCommand.scanner.keywords.contains("scanner"))
    XCTAssertEqual(BuiltInCommand.scanner.systemUtilityURL?.lastPathComponent, "Image Capture.app")
    XCTAssertEqual(BuiltInCommand.printersAndScanners.systemUtilityURL?.scheme, "x-apple.systempreferences")
    XCTAssertNil(BuiltInCommand.windowCenter.systemUtilityURL)
  }

  func testLocalFileSearchFindsUnindexedNamesAndTagsWithinFolderBoundaries() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("MaccyTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let scope = root.appendingPathComponent("Scope")
    let nested = scope.appendingPathComponent("Nested")
    let folder = nested.appendingPathComponent("NéEdLe Folder")
    let ignored = scope.appendingPathComponent("Ignored")
    let outside = root.appendingPathComponent("Outside")
    let hidden = scope.appendingPathComponent(".Hidden")
    let package = scope.appendingPathComponent("Example.app")
    for directory in [folder, ignored, outside, hidden, package] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    let namedFile = folder.appendingPathComponent("needle.txt")
    let taggedFile = nested.appendingPathComponent("unrelated.txt")
    for file in [namedFile, taggedFile, ignored.appendingPathComponent("needle.txt"),
                 outside.appendingPathComponent("needle.txt"), hidden.appendingPathComponent("needle.txt"),
                 package.appendingPathComponent("needle.txt"), scope.appendingPathComponent(".needle.txt")] {
      try Data().write(to: file)
    }
    try (taggedFile as NSURL).setResourceValue(["Néédle collection"], forKey: .tagNamesKey)
    let link = scope.appendingPathComponent("needle-link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
    let index = FileSearchIndex()
    let matches = await index.matchingFiles(
      in: [nested, scope, scope, link, package, namedFile, URL(string: "https://example.com")!],
      query: "NEEDLE", ignoredURLs: [ignored]
    )
    XCTAssertEqual(Set(matches.map(\.path)), Set([folder, namedFile, taggedFile].map(\.path)))
    XCTAssertEqual(matches.count, 3)
  }

  func testLocalFileSearchHonorsBudgetsAndCancellation() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("MaccyTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    for number in 0..<5 { try Data().write(to: root.appendingPathComponent("needle-\(number).txt")) }
    let index = FileSearchIndex()
    let visited = await index.matchingFiles(in: [root], query: "needle", maximumVisited: 2)
    XCTAssertEqual(visited.count, 2)
    let limited = await index.matchingFiles(in: [root], query: "needle", maximumResults: 1)
    XCTAssertEqual(limited.count, 1)
    let empty = await index.matchingFiles(in: [root], query: "needle", maximumVisited: 0)
    XCTAssertTrue(empty.isEmpty)
    let cancelled = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return await index.matchingFiles(in: [root], query: "needle")
    }
    let cancelledMatches = await cancelled.value
    XCTAssertTrue(cancelledMatches.isEmpty)
  }

  func testLocalFileSearchSharesVisitsAndReusesUnusedBudget() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("MaccyTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let large = root.appendingPathComponent("First")
    let small = root.appendingPathComponent("Second")
    let nested = small.appendingPathComponent("Nested")
    let needle = nested.appendingPathComponent("needle.txt")
    for folder in [large, nested] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    for number in 0..<10 { try Data().write(to: large.appendingPathComponent("other-\(number).txt")) }
    try Data().write(to: needle)

    var visits = 0
    let index = FileSearchIndex(cacheLifetime: 60, onVisit: { visits += 1 })
    let matches = await index.matchingFiles(in: [large, small], query: "needle", maximumVisited: 4)
    XCTAssertEqual(matches.map(\.path), [needle.path])
    XCTAssertEqual(visits, 4)
    let cached = await index.matchingFiles(in: [large, small], query: "other", maximumVisited: 4)
    XCTAssertEqual(cached.count, 2)
    XCTAssertEqual(visits, 4)
    let redistributed = await index.matchingFiles(in: [large, small], query: "other", maximumVisited: 8)
    XCTAssertEqual(Set(redistributed).count, 6)
    XCTAssertEqual(visits, 12)
    let empty = root.appendingPathComponent("Empty")
    try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
    let single = await index.matchingFiles(in: [empty, large], query: "other", maximumVisited: 1)
    XCTAssertEqual(single.count, 1)
    XCTAssertEqual(visits, 13)
  }

  func testLocalFileSearchCacheDoesNotTruncateToEarlierResultLimit() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("MaccyTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for number in 0..<205 {
      try Data().write(to: root.appendingPathComponent("common-\(number).txt"))
    }
    let target = root.appendingPathComponent("unique-later-match.txt")
    try Data().write(to: target)

    let index = FileSearchIndex()
    let common = await index.matchingFiles(in: [root], query: "common", maximumResults: 1)
    XCTAssertEqual(common.count, 1)
    let later = await index.matchingFiles(in: [root], query: "later-match")
    XCTAssertEqual(later.map(\.path), [target.path])
  }

  func testLocalFileSearchStopsAtResultLimitButRescansForLaterMatches() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("MaccyTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let firstScope = root.appendingPathComponent("First")
    let secondScope = root.appendingPathComponent("Second")
    try FileManager.default.createDirectory(at: firstScope, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: secondScope, withIntermediateDirectories: true)
    for number in 0..<10 {
      try Data().write(to: firstScope.appendingPathComponent("broad-\(number).txt"))
    }
    let later = secondScope.appendingPathComponent("unique-later.txt")
    try Data().write(to: later)

    var visited = 0
    let fixedTime = Date()
    let index = FileSearchIndex(cacheLifetime: 60, now: { fixedTime }, onVisit: { visited += 1 })
    let broad = await index.matchingFiles(
      in: [firstScope, secondScope], query: "broad", maximumResults: 10
    )
    XCTAssertEqual(broad.count, 10)
    XCTAssertEqual(visited, 10)

    let specific = await index.matchingFiles(in: [firstScope, secondScope], query: "unique-later")
    XCTAssertEqual(specific.map(\.path), [later.path])
    XCTAssertEqual(visited, 21)
  }

  func testLocalFileSearchCachesMissesWithinVisitBudget() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("MaccyTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for number in 0..<5 {
      try Data().write(to: root.appendingPathComponent("other-\(number).txt"))
    }

    var visited = 0
    let fixedTime = Date()
    let index = FileSearchIndex(cacheLifetime: 60, now: { fixedTime }, onVisit: { visited += 1 })
    let first = await index.matchingFiles(in: [root], query: "absent", maximumVisited: 2)
    XCTAssertTrue(first.isEmpty)
    XCTAssertEqual(visited, 2)
    let cached = await index.matchingFiles(in: [root], query: "still-absent", maximumVisited: 2)
    XCTAssertTrue(cached.isEmpty)
    XCTAssertEqual(visited, 2)

    let largerBudget = await index.matchingFiles(in: [root], query: "absent", maximumVisited: 5)
    XCTAssertTrue(largerBudget.isEmpty)
    XCTAssertEqual(visited, 7)
  }

  func testLocalFileSearchRefreshDiscoversNewFilesAfterCacheExpiry() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("MaccyTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    var currentTime = Date()
    let index = FileSearchIndex(cacheLifetime: 60, now: { currentTime })
    let initial = await index.matchingFiles(in: [root], query: "new-entry")
    XCTAssertTrue(initial.isEmpty)
    let fresh = root.appendingPathComponent("new-entry.txt")
    try Data().write(to: fresh)
    let cached = await index.matchingFiles(in: [root], query: "new-entry")
    XCTAssertTrue(cached.isEmpty)
    currentTime.addTimeInterval(61)
    let matches = await index.matchingFiles(in: [root], query: "new-entry")
    XCTAssertEqual(matches.map(\.path), [fresh.path])
  }

  @MainActor
  func testQuickSearchResetReleasesFileSnapshotAndCanSearchAgain() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("MaccyTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let original = root.appendingPathComponent("original.txt")
    try Data().write(to: original)
    let index = FileSearchIndex(cacheLifetime: 60)
    let search = QuickSearch(fileSearchIndex: index)
    _ = await index.matchingFiles(in: [root], query: "original")
    let populatedCount = await index.cachedEntryCount
    XCTAssertEqual(populatedCount, 1)

    search.reset()
    let deadline = ContinuousClock.now + .seconds(3)
    while await index.cachedEntryCount != 0, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    let releasedCount = await index.cachedEntryCount
    XCTAssertEqual(releasedCount, 0, "Closing search must release its file metadata")
    XCTAssertTrue(search.results.isEmpty)

    let fresh = root.appendingPathComponent("fresh.txt")
    try Data().write(to: fresh)
    let results = await index.matchingFiles(in: [root], query: "fresh")
    XCTAssertEqual(results.map(\.path), [fresh.path])
    await index.removeAll()
    await index.removeAll()
    let finalCount = await index.cachedEntryCount
    XCTAssertEqual(finalCount, 0)
  }

  func testLocalFileSearchPrunesIgnoredSubtreesBeforeVisitBudget() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("MaccyTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let ignored = root.appendingPathComponent("AIgnored")
    try FileManager.default.createDirectory(at: ignored, withIntermediateDirectories: true)
    for number in 0..<20 {
      try Data().write(to: ignored.appendingPathComponent("ignored-\(number).txt"))
    }
    let target = root.appendingPathComponent("z-allowed-match.txt")
    try Data().write(to: target)

    let matches = await FileSearchIndex().matchingFiles(
      in: [root], query: "allowed-match", ignoredURLs: [ignored], maximumVisited: 2
    )
    XCTAssertEqual(matches.map(\.path), [target.path])
  }

  func testLocalFileSearchCachedAndUncachedSyntheticPerformance() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("MaccyTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    let count = 1_000
    let queries = (0..<5).map { "needle-\($0)" }
    let expected = queries.map { [root.appendingPathComponent("file-\($0).txt").path] }
    for number in 0..<count {
      let name = number < queries.count ? "file-\(queries[number]).txt" : "filler-\(number).txt"
      try Data().write(to: root.appendingPathComponent(name))
    }

    let uncachedIndex = FileSearchIndex(cacheLifetime: 0)
    var uncached = SyntheticBenchmark(name: "file-search.uncached", scale: count)
    let cachedIndex = FileSearchIndex(cacheLifetime: 60)
    var cached = SyntheticBenchmark(name: "file-search.cached", scale: count)
    _ = await cachedIndex.matchingFiles(in: [root], query: queries[0]) // Warm the snapshot outside samples.

    for (index, query) in queries.enumerated() {
      let uncachedMatches = await uncached.sample {
        await uncachedIndex.matchingFiles(in: [root], query: query)
      }
      XCTAssertEqual(uncachedMatches.map(\.path), expected[index])

      let cachedMatches = await cached.sample {
        await cachedIndex.matchingFiles(in: [root], query: query)
      }
      XCTAssertEqual(cachedMatches.map(\.path), expected[index])
      XCTAssertEqual(cachedMatches.map(\.path), uncachedMatches.map(\.path))
    }

    try uncached.report()
    try cached.report()
  }

  func testConfiguredFolderFeedsUnindexedNestedFilesIntoSharedResults() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("MaccyTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("Home")
    let scope = root.appendingPathComponent("Configured")
    let nested = scope.appendingPathComponent("Nested")
    for directory in [home, nested] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    let file = nested.appendingPathComponent("unindexed-needle.txt")
    try Data().write(to: file)
    let suite = "MaccyTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = QuickSearchConfigurationStore(defaults: defaults)
    store.addCustomURL(scope)
    let index = FileSearchIndex()
    let locations = await index.locations(home: home, recursiveScopes: [], customURLs: store.customURLs)
    let matches = await index.matchingFiles(in: locations.recursiveScopes, query: "needle")
    let results = QuickSearch.filteredURLs(
      matches, excluding: [], query: "needle", matchedFileMetadata: true, configurationStore: store
    )
    XCTAssertEqual(results.map(\.path), [file.path])
  }

  func testLegacyScriptCommandsDefaultToNotBeingTransformersAndPersistOptIn() throws {
    let command = ScriptCommand(name: "Synthetic", executable: "/bin/cat")
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(command)) as? [String: Any])
    object.removeValue(forKey: "isTextTransformer")
    let legacy = try JSONDecoder().decode(ScriptCommand.self, from: JSONSerialization.data(withJSONObject: object))
    XCTAssertEqual(legacy, command)
    XCTAssertFalse(legacy.isTextTransformer)
    let suite = "MaccyTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var transformer = legacy
    transformer.isTextTransformer = true
    ScriptCommandStore(defaults: defaults).save(transformer)
    XCTAssertTrue(ScriptCommandStore(defaults: defaults).command(id: transformer.id)?.isTextTransformer == true)
  }

  func testTextTransformerRequiresOptInAndRejectsEmptyOutput() async {
    do {
      _ = try await TextTransformer.transform("synthetic", using: ScriptCommand(name: "Cat", executable: "/bin/cat"))
      XCTFail("Unconfigured commands must not run as transformers")
    } catch { XCTAssertTrue(error is TextTransformer.Failure) }
    do {
      _ = try await TextTransformer.transform("synthetic", using: ScriptCommand(
        name: "Empty", executable: "/bin/sh", arguments: ["-c", "/bin/cat >/dev/null"], isTextTransformer: true
      ))
      XCTFail("Empty stdout must not produce a history entry")
    } catch { XCTAssertTrue(error is TextTransformer.Failure) }
  }

  func testFileSearchUsesOnlyImmediateHomeChildrenAndRecursiveFolderScopes() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("MaccyTests-\(UUID().uuidString)")
    let home = root.appendingPathComponent("Home")
    let desktop = home.appendingPathComponent("Desktop")
    let documents = home.appendingPathComponent("Documents")
    let downloads = home.appendingPathComponent("Downloads")
    let other = home.appendingPathComponent("Other")
    let custom = root.appendingPathComponent("Custom")
    let application = root.appendingPathComponent("Example.app")
    defer { try? FileManager.default.removeItem(at: root) }
    for folder in [desktop, documents, downloads, other, custom, application] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    let immediateFile = home.appendingPathComponent("hello.txt")
    let nestedFile = other.appendingPathComponent("nested.txt")
    let customFile = root.appendingPathComponent("plain.txt")
    for file in [immediateFile, nestedFile, customFile] { try Data().write(to: file) }
    let index = FileSearchIndex()
    let locations = await index.locations(
      home: home,
      recursiveScopes: [desktop, documents, downloads],
      customURLs: [custom, URL(fileURLWithPath: custom.path, isDirectory: true), downloads, application, customFile,
                   URL(string: "https://example.com")!, root.appendingPathComponent("missing")]
    )
    XCTAssertEqual(Set(locations.homeChildren.map { $0.standardizedFileURL.path }),
                   Set([desktop, documents, downloads, other, immediateFile].map { $0.standardizedFileURL.path }))
    XCTAssertFalse(locations.homeChildren.map { $0.standardizedFileURL.path }.contains(nestedFile.standardizedFileURL.path))
    XCTAssertEqual(Set(locations.recursiveScopes.map(\.path)), Set([desktop, documents, downloads, custom].map(\.path)))
    XCTAssertEqual(locations.recursiveScopes.count, 4)
    XCTAssertFalse(locations.recursiveScopes.map(\.path).contains(home.path))
    XCTAssertFalse(locations.recursiveScopes.map(\.path).contains(other.path))

    // The folder itself remains a result even if Spotlight only returns its children.
    let matches = QuickSearch.limitedURLs(
      locations.homeChildren + locations.recursiveScopes, excluding: []
    ) { $0.lastPathComponent.localizedCaseInsensitiveContains("downloads") }
    XCTAssertEqual(matches.map { $0.standardizedFileURL.path }, [downloads.standardizedFileURL.path])
    let excluded = QuickSearch.limitedURLs([downloads], excluding: [
      URL(fileURLWithPath: downloads.path, isDirectory: true)
    ]) { _ in true }
    XCTAssertTrue(excluded.isEmpty)
    let removedCustom = await index.locations(home: home, recursiveScopes: [downloads], customURLs: [])
    XCTAssertEqual(removedCustom.recursiveScopes.map(\.path), [downloads.path])
  }

  @MainActor
  func testFileMetadataQueryMatchesNamesWithoutExcludingDirectories() {
    let query = StubMetadataQuery()
    let search = MetadataSearch(makeQuery: { query })
    let scope = URL(fileURLWithPath: "/tmp/MaccyTests-synthetic-scope")
    search.search(query: "needle", scopes: [scope]) { _ in }
    defer { search.stop() }
    XCTAssertEqual(query.searchScopes as? [URL], [scope])
    XCTAssertTrue(query.predicate?.evaluate(with: [NSMetadataItemFSNameKey: "Needle Folder"]) == true)
    XCTAssertTrue(query.predicate?.evaluate(with: [NSMetadataItemFSNameKey: "needle.txt"]) == true)
    XCTAssertFalse(query.predicate?.evaluate(with: [NSMetadataItemFSNameKey: "unrelated"]) == true)
    XCTAssertTrue(query.predicate?.evaluate(with: [
      NSMetadataItemFSNameKey: "unrelated.txt", "kMDItemUserTags": ["Other", "NEEDLE collection"]
    ]) == true)
    XCTAssertFalse(query.predicate?.evaluate(with: [
      NSMetadataItemFSNameKey: "unrelated.txt", "kMDItemUserTags": ["Other"]
    ]) == true)
  }

  func testLocalFinderTagsMatchFilesAndFoldersWithoutScanningDescendants() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("MaccyTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("UnrelatedFolder")
    let file = root.appendingPathComponent("unrelated.txt")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data().write(to: file)
    let nested = folder.appendingPathComponent("nested.txt")
    try Data().write(to: nested)
    let tags = ["Other", "Mémes collection"]
    try (file as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
    try (folder as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
    XCTAssertEqual(Set(try file.resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []), Set(tags))

    let index = FileSearchIndex()
    let locations = await index.locations(home: root, recursiveScopes: [], customURLs: [])
    let matches = await index.matchingTags(in: locations.homeChildren + [file], query: "MEMES")
    XCTAssertEqual(Set(matches.map { $0.standardizedFileURL.path }),
                   Set([file, folder].map { $0.standardizedFileURL.path }))
    XCTAssertEqual(matches.count, 2)
    XCTAssertFalse(matches.map { $0.standardizedFileURL.path }.contains(nested.standardizedFileURL.path))
    let absent = await index.matchingTags(in: locations.homeChildren, query: "absent")
    XCTAssertTrue(absent.isEmpty)
  }

  func testTagOnlyResultsSurviveFilteringButRespectIgnoreAndApplicationExclusions() throws {
    let suite = "MaccyTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = QuickSearchConfigurationStore(defaults: defaults)
    let file = URL(fileURLWithPath: "/tmp/unrelated.txt")
    let ignored = URL(fileURLWithPath: "/tmp/ignored.txt")
    store.setIgnored(true, identifier: QuickSearchConfigurationStore.identifier(for: ignored))
    let internalFile = URL(fileURLWithPath: "/tmp/Example.app/Contents/internal.txt")
    let urls = [file, ignored, internalFile, file]
    XCTAssertEqual(QuickSearch.filteredURLs(
      urls, excluding: [], query: "memes", matchedFileMetadata: true, configurationStore: store
    ), [file])
    XCTAssertTrue(QuickSearch.filteredURLs(
      urls, excluding: [], query: "memes", matchedFileMetadata: false, configurationStore: store
    ).isEmpty)
    XCTAssertTrue(QuickSearch.filteredURLs(
      urls, excluding: [file], query: "memes", matchedFileMetadata: true, configurationStore: store
    ).isEmpty)
  }

  func testArgumentEditorPreservesUneditedEmptyAndMultilineArguments() {
    let original = ["", "two words", "first\nsecond", "", "|", "👋"]
    var command = ScriptCommand(name: "Before", executable: "/bin/echo", arguments: original)
    let displayed = command.arguments.joined(separator: "\n")
    command.name = "After"
    command.updateArguments(fromEditorText: displayed)
    XCTAssertEqual(command.arguments, original)
    // Preserve the existing policy for actual edits until the user chooses a
    // meaning for blank lines. Only unchanged argv round-tripping is repaired.
    command.updateArguments(fromEditorText: "one\n\ntwo words\n|\n")
    XCTAssertEqual(command.arguments, ["one", "two words", "|"])
  }

  func testExecutableScriptFixtureRunsWithItsShebang() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("MaccyTests-\(UUID().uuidString).sh")
    try Data("#!/bin/sh\nprintf 'trusted script 👋\\n'\n".utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    defer { try? FileManager.default.removeItem(at: file) }
    let result = try await ProcessRunner.output(executable: file, arguments: [])
    XCTAssertEqual(result, "trusted script 👋\n")
  }

  func testNonExecutableScriptFailsWithoutRunningIt() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("MaccyTests-\(UUID().uuidString).sh")
    try Data("#!/bin/sh\nprintf 'must not run'\n".utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    defer { try? FileManager.default.removeItem(at: file) }
    do {
      _ = try await ProcessRunner.output(executable: file, arguments: [])
      XCTFail("An executable permission must not be bypassed")
    } catch { XCTAssertNil(error as? ProcessRunner.RunError) }
  }

  func testScriptCommandStorePreservesEmptyAndLiteralArguments() throws {
    let suite = "LauncherCommandsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let arguments = ["", "two words", "|", ">", "&&", "$(not-a-command)", ""]
    let command = ScriptCommand(name: "Arguments", executable: "/usr/bin/printf", arguments: arguments)
    let store = ScriptCommandStore(defaults: defaults)
    store.save(command)
    XCTAssertEqual(store.command(id: command.id)?.arguments, arguments)
    XCTAssertEqual(ScriptCommandStore(defaults: defaults).command(id: command.id)?.arguments, arguments)
  }

  func testProcessArgumentsAreNotInterpretedByAShell() async throws {
    let arguments = ["", "two words", "|", ">", "&&", "$(not-a-command)", "👩🏽‍💻"]
    let result = try await ProcessRunner.output(
      executable: URL(fileURLWithPath: "/usr/bin/printf"), arguments: ["[%s]"] + arguments
    )
    XCTAssertEqual(result, arguments.map { "[\($0)]" }.joined())
  }

  func testProcessDrainsLargeOutputAndEnforcesExactByteLimit() async throws {
    let value = String(repeating: "ż", count: 16_384)
    let size = value.utf8.count
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("MaccyTests-\(UUID().uuidString)")
    try Data(value.utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    // Generate exact UTF-8 bytes, independently of Foundation's argv Unicode
    // normalization. The cap applies to output bytes, not input Characters.
    let result = try await ProcessRunner.output(
      executable: URL(fileURLWithPath: "/bin/cat"), arguments: [file.path],
      maximumOutputBytes: size
    )
    XCTAssertEqual(Data(result.utf8), Data(value.utf8))
    do {
      _ = try await ProcessRunner.output(
        executable: URL(fileURLWithPath: "/bin/cat"), arguments: [file.path],
        maximumOutputBytes: size - 1
      )
      XCTFail("Expected byte limit, not character limit")
    } catch {
      XCTAssertEqual(error as? ProcessRunner.RunError, .outputLimitExceeded)
    }
  }

  func testProcessReportsStderrAndExitStatus() async {
    do {
      _ = try await ProcessRunner.output(
        executable: URL(fileURLWithPath: "/bin/sh"),
        arguments: ["-c", "printf 'synthetic failure 👋' >&2; exit 7"]
      )
      XCTFail("Expected command failure")
    } catch {
      let error = error as NSError
      XCTAssertEqual(error.domain, "Maccy.ScriptCommand")
      XCTAssertEqual(error.code, 7)
      XCTAssertEqual(error.localizedDescription, "synthetic failure 👋")
    }
  }

  func testMissingExecutableFailsWithoutWaitingForTimeout() async {
    do {
      _ = try await ProcessRunner.output(
        executable: URL(fileURLWithPath: "/tmp/MaccyTests-\(UUID().uuidString)/missing"),
        arguments: [], timeout: 0.5
      )
      XCTFail("Expected missing executable")
    } catch {
      XCTAssertNil(error as? ProcessRunner.RunError)
    }
  }

  func testConcurrentProcessesKeepTheirOutputSeparate() async throws {
    let values = try await withThrowingTaskGroup(of: String.self, returning: [String].self) { group in
      for index in 0..<24 {
        group.addTask {
          try await ProcessRunner.output(
            executable: URL(fileURLWithPath: "/usr/bin/printf"), arguments: ["%s", "command-\(index)"]
          )
        }
      }
      var values = [String]()
      for try await value in group { values.append(value) }
      return values
    }
    XCTAssertEqual(Set(values), Set((0..<24).map { "command-\($0)" }))
    XCTAssertEqual(values.count, 24)
  }

  func testProcessReceivesEOFOnStandardInput() async throws {
    let value = try await ProcessRunner.output(
      executable: URL(fileURLWithPath: "/bin/sh"),
      arguments: ["-c", "if read value; then exit 7; fi; printf 'eof'"], timeout: 1
    )
    XCTAssertEqual(value, "eof")
  }

  func testURLCandidatesStopBeforeBuildingUnusedResultsAndDeduplicate() {
    let urls = (0..<1_000).map { URL(fileURLWithPath: "/tmp/result\($0)") }
    var inspected = 0
    let selected = QuickSearch.limitedURLs([urls[0], urls[0]] + urls, excluding: [urls[1]]) { _ in
      inspected += 1
      return true
    }
    XCTAssertEqual(selected, [urls[0]] + Array(urls[2...10]))
    XCTAssertEqual(inspected, 10)
  }

  func testApplicationIndexReusesCacheAndInvalidatesOnScopeChange() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let first = root.appendingPathComponent("First.app")
    let second = root.appendingPathComponent("Second.app")
    try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
    let index = ApplicationIndex()
    let initial = await index.applications(in: [root])
    XCTAssertEqual(initial, [first.standardizedFileURL])
    try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
    let cached = await index.applications(in: [root])
    XCTAssertEqual(cached, initial)
    await index.invalidate()
    let refreshed = await index.applications(in: [root])
    XCTAssertEqual(Set(refreshed), Set([first, second].map(\.standardizedFileURL)))
    let changedScopes = await index.applications(in: [])
    XCTAssertTrue(changedScopes.isEmpty)
  }

  @MainActor
  func testMetadataSearchStopsQueryAndRemovesCompletionObserver() {
    let query = StubMetadataQuery()
    let search = MetadataSearch(makeQuery: { query })
    var completions = 0
    search.search(query: "needle", scopes: []) { _ in completions += 1 }
    XCTAssertTrue(search.isRunning)
    search.stop()
    XCTAssertFalse(search.isRunning)
    XCTAssertTrue(query.wasStopped)
    NotificationCenter.default.post(name: .NSMetadataQueryDidFinishGathering, object: query)
    XCTAssertEqual(completions, 0)
  }

  @MainActor
  func testMetadataCompletionDoesNotStopAReplacementQuery() {
    let first = StubMetadataQuery()
    let second = StubMetadataQuery()
    var calls = 0
    let search = MetadataSearch(makeQuery: {
      calls += 1
      return calls == 1 ? first : second
    })
    search.search(query: "first", scopes: []) { _ in
      search.search(query: "second", scopes: []) { _ in }
    }
    NotificationCenter.default.post(name: .NSMetadataQueryDidFinishGathering, object: first)
    XCTAssertTrue(search.isRunning)
    XCTAssertFalse(second.wasStopped)
    search.stop()
  }

  func testWebResultTextPreservesTheCompleteURL() throws {
    let url = try XCTUnwrap(URL(string: "https://example.com/page?q=test#section"))
    let result = QuickSearchResult(category: .website, title: "Example", subtitle: "", icon: nil, action: .open(url))
    XCTAssertEqual(ClipboardItemActions.textValue(for: result), url.absoluteString)
    let file = URL(fileURLWithPath: "/tmp/example.txt")
    let fileResult = QuickSearchResult(category: .file, title: "File", subtitle: "", icon: nil, action: .open(file))
    XCTAssertEqual(ClipboardItemActions.textValue(for: fileResult), file.path)
  }

  @MainActor
  func testDefaultShortcutDiscoveryNeverEnumeratesPersonalShortcutsInTests() {
    XCTAssertTrue(AppDelegate.isTesting)
    let store = AppleShortcutsStore()
    store.loadIfNeeded(force: true)
    XCTAssertTrue(store.names.isEmpty)
  }

  @MainActor
  func testAppleShortcutsRetryAfterFailureAndRefreshAfterSuccess() {
    var responses: [Result<String, Error>] = [
      .failure(NSError(domain: "test", code: 1)), .success("First\n"), .success("Second\nThird\n")
    ]
    var calls = 0
    let store = AppleShortcutsStore { completion in
      calls += 1
      completion(responses.removeFirst())
    }
    store.loadIfNeeded()
    XCTAssertEqual(store.names, [])
    store.loadIfNeeded()
    XCTAssertEqual(store.names, ["First"])
    store.loadIfNeeded()
    XCTAssertEqual(calls, 2)
    store.loadIfNeeded(force: true)
    XCTAssertEqual(store.names, ["Second", "Third"])
  }

  func testProcessOutputAndNonzeroExit() async throws {
    let value = try await ProcessRunner.output(executable: URL(fileURLWithPath: "/bin/echo"), arguments: ["hello"])
    XCTAssertEqual(value, "hello\n")
    do {
      _ = try await ProcessRunner.output(executable: URL(fileURLWithPath: "/usr/bin/false"), arguments: [])
      XCTFail("Expected a nonzero exit error")
    } catch {
      XCTAssertEqual((error as NSError).domain, "Maccy.ScriptCommand")
    }
  }

  func testProcessTimeout() async {
    do {
      _ = try await ProcessRunner.output(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["10"], timeout: 0.1)
      XCTFail("Expected a timeout")
    } catch {
      XCTAssertEqual(error as? ProcessRunner.RunError, .timedOut)
    }
  }

  func testProcessOutputLimit() async {
    do {
      _ = try await ProcessRunner.output(
        executable: URL(fileURLWithPath: "/usr/bin/yes"), arguments: [], maximumOutputBytes: 128
      )
      XCTFail("Expected output limit error")
    } catch {
      XCTAssertEqual(error as? ProcessRunner.RunError, .outputLimitExceeded)
    }
  }

  @MainActor
  func testDetachedProcessLaunchDoesNotWaitForProcessToExit() async {
    let launched = expectation(description: "Process launched")
    let startedAt = ContinuousClock.now

    ProcessRunner.launchDetached(
      executable: URL(fileURLWithPath: "/bin/sleep"),
      arguments: ["1"]
    ) { result in
      if case .failure(let error) = result {
        XCTFail("Failed to launch process: \(error)")
      }
      launched.fulfill()
    }

    await fulfillment(of: [launched], timeout: 0.5)
    XCTAssertLessThan(startedAt.duration(to: .now), .milliseconds(500))
  }

  func testCancellingProcessTask() async {
    let task = Task {
      try await ProcessRunner.output(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["10"])
    }
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("Expected cancellation")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }
  }

  func testCancellingAnAlreadyRunningProcess() async throws {
    let task = Task {
      try await ProcessRunner.output(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["10"])
    }
    try await Task.sleep(for: .milliseconds(100))
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("Expected cancellation")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }
  }

  func testSnippetRecognizesScriptCommandsWithoutCreatingInputFields() {
    let template = SnippetTemplate("Build: {{script:Git Version}}, branch: {{branch}}")

    XCTAssertEqual(template.scriptCommandNames, ["Git Version"])
    XCTAssertEqual(template.fields.map(\.name), ["branch"])
    XCTAssertEqual(
      template.render(values: ["branch": "main"], clipboard: "", scriptOutputs: ["Git Version": "2.0"]),
      "Build: 2.0, branch: main"
    )
  }

  func testScriptCommandStorePersistsCommands() {
    let suite = "LauncherCommandsTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    var store = ScriptCommandStore(defaults: defaults)
    let command = ScriptCommand(name: "Echo", executable: "/bin/echo", arguments: ["hello"], alias: "Say Hello")
    store.save(command)

    store = ScriptCommandStore(defaults: defaults)

    XCTAssertEqual(store.commands, [command])
    XCTAssertTrue(store.commands[0].matches("hello"))
  }
}

private final class StubMetadataQuery: NSMetadataQuery {
  var wasStopped = false

  override func start() -> Bool { true }
  override func stop() { wasStopped = true }
}
