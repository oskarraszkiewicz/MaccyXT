import XCTest
@testable import Maccy

final class QuickSearchConfigurationTests: XCTestCase {
  private var defaults: UserDefaults!
  private var suiteName: String!

  override func setUp() {
    super.setUp()
    suiteName = "QuickSearchConfigurationTests.\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suiteName)
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
    defaults = nil
    suiteName = nil
    super.tearDown()
  }

  func testJSONPreferencesPreserveExistingDataOnDecodeOrEncodeFailure() throws {
    let key = "quickSearch.entryConfigurations"
    let malformed = Data("{".utf8)
    defaults.set(malformed, forKey: key)
    XCTAssertTrue(QuickSearchConfigurationStore(defaults: defaults).entries.isEmpty)
    XCTAssertEqual(defaults.data(forKey: key), malformed)

    let original = ["result|colorPicker": QuickSearchEntryConfiguration(alias: "Colors")]
    let data = try JSONEncoder().encode(original)
    defaults.set(data, forKey: key)
    XCTAssertEqual(QuickSearchConfigurationStore(defaults: defaults).entries, original)
    defaults.setJSON(Double.nan, forKey: key)
    XCTAssertEqual(defaults.data(forKey: key), data)
  }

  @MainActor
  func testQuickSearchUsesLocalCalendarDaysForDatesAndRanges() throws {
    let calendar = Calendar(identifier: .gregorian)
    let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 2, day: 29)))
    let title = DateFormatter.localizedString(from: day, dateStyle: .full, timeStyle: .none)
    XCTAssertEqual(QuickUtilityParser.localResults(for: "date 2024-02-29").first?.title, title)
    XCTAssertTrue(QuickUtilityParser.localResults(for: "date 2023-02-29").isEmpty)
    let range = QuickUtilityParser.localResults(for: "between 2024-02-28 and 2024-03-01")
    XCTAssertFalse(range.isEmpty)
    let reversed = QuickUtilityParser.localResults(for: "between 2024-03-01 and 2024-02-28")
    XCTAssertEqual(range.first?.title, reversed.first?.title)
  }

  func testPersistsAndSearchesCustomWebURLByAliasAndKeywords() {
    let url = URL(string: "https://example.com/docs")!
    var store = QuickSearchConfigurationStore(defaults: defaults)
    store.addCustomURL(url)
    store.update(for: url, alias: "Documentation", keywords: ["manual", "help"], isIgnored: false)

    store = QuickSearchConfigurationStore(defaults: defaults)

    XCTAssertEqual(store.customURLs, [url])
    XCTAssertEqual(store.matchingCustomURLs(for: "doc"), [url])
    XCTAssertEqual(store.matchingCustomURLs(for: "manual"), [url])
  }

  func testPersistsFileAndFolderURLs() {
    let file = URL(fileURLWithPath: "/tmp/example.txt")
    let folder = URL(fileURLWithPath: "/tmp/example-folder", isDirectory: true)
    var store = QuickSearchConfigurationStore(defaults: defaults)
    store.addCustomURL(file)
    store.addCustomURL(folder)

    store = QuickSearchConfigurationStore(defaults: defaults)

    XCTAssertEqual(Set(store.customURLs.map(\.standardizedFileURL.path)), Set([file.path, folder.path]))
  }

  func testRemovingCustomURLAlsoRemovesItsConfiguration() {
    let url = URL(string: "https://example.com")!
    XCTAssertTrue(QuickSearchConfigurationStore.shortcutName(for: url).rawValue.hasPrefix("MaccyTests."))
    let store = QuickSearchConfigurationStore(defaults: defaults)
    store.addCustomURL(url)
    store.update(for: url, alias: "Example", keywords: [], isIgnored: false)

    store.removeCustomURLs([url])

    XCTAssertTrue(store.customURLs.isEmpty)
    XCTAssertTrue(store.configuration(for: url).isEmpty)
  }

  func testPersistsPropertiesForNonURLResult() {
    let identifier = "result|colorPicker"
    var store = QuickSearchConfigurationStore(defaults: defaults)
    store.update(identifier: identifier, alias: "Colors", keywords: ["hex", "rgb"], isIgnored: true)
    store.setShortcutAssigned(true, identifier: identifier)

    store = QuickSearchConfigurationStore(defaults: defaults)

    XCTAssertEqual(store.displayTitle(for: identifier), "Colors")
    XCTAssertEqual(store.configuration(for: identifier).keywords, ["hex", "rgb"])
    XCTAssertTrue(store.configuration(for: identifier).hasShortcut)
    XCTAssertEqual(store.ignoredResults.map(\.identifier), [identifier])
    XCTAssertFalse(store.pinnedURLs().contains { $0.path.contains("result|colorPicker") })
  }

  func testRestoresIgnoredResult() {
    let identifier = "result|builtin|lockScreen"
    let store = QuickSearchConfigurationStore(defaults: defaults)
    store.setIgnored(true, identifier: identifier)

    XCTAssertTrue(store.isIgnored(identifier: identifier))
    store.setIgnored(false, identifier: identifier)

    XCTAssertFalse(store.isIgnored(identifier: identifier))
    XCTAssertTrue(store.configuration(for: identifier).isEmpty)
  }

  func testBatchAdditionPreservesFirstOccurrenceAndSavedOrder() {
    let store = QuickSearchConfigurationStore(defaults: defaults)
    let first = URL(string: "https://example.org/first")!
    let second = URL(fileURLWithPath: "/tmp/batch-file")
    let duplicate = URL(fileURLWithPath: "/tmp/subfolder/../batch-file")
    let last = URL(string: "https://example.org/last")!
    store.addCustomURL(first)
    store.addCustomURLs([second, first, duplicate, last, second])
    let restored = QuickSearchConfigurationStore(defaults: defaults)
    XCTAssertEqual(restored.customURLs.map(QuickSearchConfigurationStore.identifier(for:)),
                   [first.absoluteString, second.standardizedFileURL.path, last.absoluteString])
  }

  func testAppletSourcesAreOptInOrderedBoundedAndPersistent() {
    let store = QuickSearchConfigurationStore(defaults: defaults)
    XCTAssertTrue(store.appletIDs.isEmpty)
    store.addApplet("../outside")
    store.addApplet("Uppercase")
    store.addApplet("second")
    store.addApplet("first")
    store.addApplet("second")
    for index in 1...AppletDocument.maximumSources {
      store.addApplet("additional-\(index)")
    }

    let loaded = QuickSearchConfigurationStore(defaults: defaults)
    XCTAssertEqual(Array(loaded.appletIDs.prefix(3)), ["second", "first", "additional-1"])
    XCTAssertEqual(loaded.appletIDs.count, AppletDocument.maximumSources)
    XCTAssertFalse(loaded.canAddApplet("extra"))
    loaded.removeApplet("second")
    XCTAssertTrue(loaded.canAddApplet("extra"))
    loaded.addApplet("extra")
    XCTAssertEqual(QuickSearchConfigurationStore(defaults: defaults).appletIDs, loaded.appletIDs)
    XCTAssertEqual(loaded.appletIDs.first, "first")
    XCTAssertEqual(loaded.appletIDs.last, "extra")
  }

  func testStoredAppletSourcesAreValidatedWithoutResettingPreferences() {
    let key = "quickSearch.appletIDs"
    let original = ["docs", "../outside", "docs", "status"]
    defaults.set(original, forKey: key)
    let store = QuickSearchConfigurationStore(defaults: defaults)
    XCTAssertEqual(store.appletIDs, ["docs", "status"])
    XCTAssertEqual(defaults.stringArray(forKey: key), original)
  }

  @MainActor
  func testAppletMatchesCarryProvenanceAndOnlyExplicitActions() async throws {
    let canonical = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(canonical) }
    let root = URL(fileURLWithPath: String(cString: canonical)).appendingPathComponent(UUID().uuidString)
    let folder = root.appendingPathComponent("MaccyXT/Integrations/applets", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
      {"version":1,"text":"Example","search":[
        {"id":"one","title":"One","subtitle":"Description","keywords":["lookup"],"copy":"Fixed clipboard text"},
        {"id":"two","title":"Two","keywords":["lookup"],"url":"https://example.org"},
        {"id":"three","title":"Three","keywords":["lookup"],"actionID":"start"}
      ]}
      """
    try Data(source.utf8).write(to: folder.appendingPathComponent("docs.json"))
    try Data(source.utf8).write(to: folder.appendingPathComponent("disabled.json"))
    let repository = AppletRepository(appDirectoryName: "MaccyXT", applicationSupport: root)
    let settings = QuickSearchConfigurationStore(defaults: defaults)
    let optedOut = await repository.search(ids: settings.appletIDs, query: "lookup", limit: 12)
    XCTAssertTrue(optedOut.isEmpty)
    settings.addApplet("docs")

    let matches = await repository.search(ids: settings.appletIDs, query: "lookup", limit: 12)
    let bounded = await repository.search(ids: settings.appletIDs, query: "lookup", limit: 2)
    XCTAssertEqual(bounded, Array(matches.prefix(2)))
    let payloadMatch = await repository.search(ids: settings.appletIDs, query: "clipboard text", limit: 12)
    XCTAssertTrue(payloadMatch.isEmpty)
    let results = matches.map { QuickSearch.appletResult($0) }
    XCTAssertEqual(results.map(\.title), ["One", "Two", "Three"])
    XCTAssertTrue(results.allSatisfy {
      $0.category == .applet && $0.subtitle.contains("docs") && !$0.supportsContentActions
        && $0.url == nil && $0.configurationIdentifier == nil && $0.pinIdentifier == nil
        && !$0.isRemovable
    })
    XCTAssertTrue(try XCTUnwrap(results.first).subtitle.contains("Description"))
    let actions = results.compactMap { result -> AppletDocument.Action? in
      guard case .applet(let id, let action) = result.action, id == "docs" else { return nil }
      return action
    }
    XCTAssertEqual(actions, [.copy("Fixed clipboard text"), .open(URL(string: "https://example.org")!), .emit("start")])
  }

  func testIgnoredListSortsTitlesButFileSearchOnlyReceivesIgnoredFileURLs() {
    let store = QuickSearchConfigurationStore(defaults: defaults)
    let file = URL(fileURLWithPath: "/tmp/sample")
    store.update(for: file, alias: "Zebra", keywords: [], isIgnored: true)
    store.update(identifier: "result|colorPicker", alias: "Middle", keywords: [], isIgnored: true)
    store.update(identifier: "https://example.org", alias: "Alpha", keywords: [], isIgnored: true)
    store.update(identifier: "/tmp/not-ignored", alias: "Other", keywords: [], isIgnored: false)
    XCTAssertEqual(store.ignoredResults.map(\.title), ["Alpha", "Middle", "Zebra"])
    XCTAssertEqual(store.ignoredFileURLs.map(\.standardizedFileURL.path), [file.standardizedFileURL.path])
  }

  @MainActor
  func testColorToolsUseLocalizedNamesForSearchAndSettings() async throws {
    let search = QuickSearch()
    defer { search.reset() }
    let store = QuickSearchConfigurationStore(defaults: defaults)
    let title = String(localized: "quick_result_eyedropper")
    let subtitle = String(localized: "quick_result_eyedropper_description")
    XCTAssertEqual(store.displayTitle(for: "result|eyedropper"), title)
    XCTAssertEqual(store.displayTitle(for: "result|colorPicker"), String(localized: "quick_result_color_picker"))
    for query in Set(["Eyedropper", title]) {
      search.update(query: "")
      search.update(query: query)
      let deadline = ContinuousClock.now + .seconds(3)
      while search.results.isEmpty, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      let tool = try XCTUnwrap(search.results.first { $0.configurationIdentifier == "result|eyedropper" })
      XCTAssertEqual(tool.title, title)
      XCTAssertEqual(tool.subtitle, subtitle)
    }
  }

  func testColorPickerAndEyedropperHaveIndependentConfiguration() {
    let colorPicker = QuickSearchResult(
      category: .colorPicker,
      title: "Color Picker",
      subtitle: "",
      icon: nil,
      action: .openColorPicker
    )
    let eyedropper = QuickSearchResult(
      category: .colorPicker,
      title: "Eyedropper",
      subtitle: "",
      icon: nil,
      action: .pickColorFromScreen
    )

    XCTAssertEqual(colorPicker.configurationIdentifier, "result|colorPicker")
    XCTAssertEqual(eyedropper.configurationIdentifier, "result|eyedropper")
    XCTAssertNotEqual(colorPicker.configurationIdentifier, eyedropper.configurationIdentifier)
  }
}
