import AppKit
import CryptoKit
import Defaults
import KeyboardShortcuts
import Observation

struct QuickSearchEntryConfiguration: Codable, Hashable {
  var alias = ""
  var keywords: [String] = []
  var isIgnored = false
  var isPinned = false
  var hasShortcut = false

  var isEmpty: Bool {
    alias.isEmpty && keywords.isEmpty && !isIgnored && !isPinned && !hasShortcut
  }
}

@Observable
final class QuickSearchConfigurationStore {
  static let shared = QuickSearchConfigurationStore()

  private let defaults: UserDefaults
  private let defaultsKey = "quickSearch.entryConfigurations"
  private let customURLsKey = "quickSearch.customURLs"
  private let appletIDsKey = "quickSearch.appletIDs"
  private(set) var entries: [String: QuickSearchEntryConfiguration]
  private(set) var customURLs: [URL]
  private(set) var appletIDs: [String]

  init(defaults: UserDefaults = Defaults.Keys.preferencesSuite) {
    self.defaults = defaults
    entries = defaults.decodeJSON([String: QuickSearchEntryConfiguration].self, forKey: defaultsKey) ?? [:]
    customURLs = (defaults.stringArray(forKey: customURLsKey) ?? [])
      .compactMap(Self.url(from:))
    appletIDs = AppletDocument.normalizedIDs(defaults.stringArray(forKey: appletIDsKey) ?? [])
  }

  func canAddApplet(_ id: String) -> Bool {
    IntegrationValues.isValidID(id) && !appletIDs.contains(id)
      && appletIDs.count < AppletDocument.maximumSources
  }

  func addApplet(_ id: String) {
    guard canAddApplet(id) else { return }
    appletIDs.append(id)
    defaults.set(appletIDs, forKey: appletIDsKey)
  }

  func removeApplet(_ id: String) {
    guard let index = appletIDs.firstIndex(of: id) else { return }
    appletIDs.remove(at: index)
    defaults.set(appletIDs, forKey: appletIDsKey)
  }

  func configuration(for url: URL) -> QuickSearchEntryConfiguration {
    configuration(for: Self.identifier(for: url))
  }

  func configuration(for identifier: String) -> QuickSearchEntryConfiguration {
    entries[identifier] ?? QuickSearchEntryConfiguration()
  }

  func displayTitle(for url: URL) -> String {
    let configuration = configuration(for: url)
    return configuration.alias.isEmpty ? Self.defaultTitle(for: url) : configuration.alias
  }

  func isIgnored(_ url: URL) -> Bool {
    configuration(for: url).isIgnored
  }

  func isIgnored(identifier: String) -> Bool {
    configuration(for: identifier).isIgnored
  }

  var ignoredResults: [(identifier: String, title: String)] {
    entries.compactMap { identifier, configuration -> (identifier: String, title: String)? in
      guard configuration.isIgnored else { return nil }
      return (identifier, displayTitle(for: identifier))
    }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
  }

  var ignoredFileURLs: [URL] {
    entries.compactMap { identifier, configuration in
      guard configuration.isIgnored else { return nil }
      if identifier.hasPrefix("/") { return URL(fileURLWithPath: identifier) }
      guard let url = URL(string: identifier), url.isFileURL else { return nil }
      return url
    }
  }

  func displayTitle(for identifier: String) -> String {
    let configuration = configuration(for: identifier)
    if !configuration.alias.isEmpty { return configuration.alias }
    if identifier == "result|colorPicker" { return String(localized: "quick_result_color_picker") }
    if identifier == "result|eyedropper" { return String(localized: "quick_result_eyedropper") }
    if let rawValue = identifier.removingPrefix("result|builtin|"),
       let command = BuiltInCommand(rawValue: rawValue) {
      return command.title
    }
    if let value = identifier.removingPrefix("result|shortcut|") { return value }
    if let value = identifier.removingPrefix("result|script|"),
       let id = UUID(uuidString: value) {
      return ScriptCommandStore.shared.command(id: id)?.displayTitle ?? String(localized: "Script Command")
    }
    if let value = identifier.removingPrefix("result|snippet|"),
       let id = UUID(uuidString: value) {
      return SnippetStore.shared.snippet(id: id)?.name ?? String(localized: "Snippet")
    }
    if let url = Self.url(from: identifier) { return Self.defaultTitle(for: url) }
    return identifier
  }

  func setIgnored(_ isIgnored: Bool, identifier: String) {
    var configuration = configuration(for: identifier)
    configuration.isIgnored = isIgnored
    save(configuration, identifier: identifier)
  }

  func removeConfiguration(identifier: String) {
    Self.shortcutName(for: identifier).shortcut = nil
    entries.removeValue(forKey: identifier)
    persistEntries()
  }

  func displayTitle(defaultTitle: String, identifier: String) -> String {
    let alias = configuration(for: identifier).alias
    return alias.isEmpty ? defaultTitle : alias
  }

  func matches(_ query: String, identifier: String, values: [String]) -> Bool {
    let configuration = configuration(for: identifier)
    return (values + [configuration.alias] + configuration.keywords)
      .contains { $0.localizedCaseInsensitiveContains(query) }
  }

  func matches(_ query: String, url: URL) -> Bool {
    let configuration = configuration(for: url)
    let values = [displayTitle(for: url), Self.defaultTitle(for: url), url.path, url.absoluteString]
      + configuration.keywords

    return values.contains { $0.localizedCaseInsensitiveContains(query) }
  }

  func pinnedURLs() -> [URL] {
    entries.compactMap { value, configuration in
      guard configuration.isPinned else { return nil }
      return Self.url(from: value)
    }
  }

  func matchingURLs(for query: String) -> [URL] {
    entries.compactMap { value, configuration in
      guard !configuration.isIgnored else { return nil }
      guard let url = Self.url(from: value) else { return nil }
      return matches(query, url: url) ? url : nil
    }
  }

  func matchingCustomURLs(for query: String) -> [URL] {
    customURLs.filter { !isIgnored($0) && matches(query, url: $0) }
  }

  func addCustomURL(_ url: URL) {
    addCustomURLs([url])
  }

  func addCustomURLs(_ urls: [URL]) {
    var seen = Set(customURLs.map(Self.key(for:)))
    let additions = urls.map(Self.normalized).filter { seen.insert(Self.key(for: $0)).inserted }
    guard !additions.isEmpty else { return }
    customURLs.append(contentsOf: additions)
    persistCustomURLs()
  }

  func removeCustomURLs(_ urls: Set<URL>) {
    let keys = Set(urls.map(Self.key(for:)))
    customURLs.removeAll { keys.contains(Self.key(for: $0)) }
    for url in urls {
      let shortcutName = Self.shortcutName(for: url)
      shortcutName.shortcut = nil
      entries.removeValue(forKey: Self.key(for: url))
    }
    persistEntries()
    persistCustomURLs()
  }

  func update(
    for url: URL,
    alias: String,
    keywords: [String],
    isIgnored: Bool
  ) {
    update(identifier: Self.identifier(for: url), alias: alias, keywords: keywords, isIgnored: isIgnored)
  }

  func update(
    identifier: String,
    alias: String,
    keywords: [String],
    isIgnored: Bool
  ) {
    var configuration = configuration(for: identifier)
    configuration.alias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
    configuration.keywords = keywords
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    configuration.isIgnored = isIgnored
    save(configuration, identifier: identifier)
  }

  func setPinned(_ isPinned: Bool, for url: URL) {
    var configuration = configuration(for: url)
    configuration.isPinned = isPinned
    save(configuration, for: url)
  }

  func setShortcutAssigned(_ isAssigned: Bool, for url: URL) {
    setShortcutAssigned(isAssigned, identifier: Self.identifier(for: url))
  }

  func setShortcutAssigned(_ isAssigned: Bool, identifier: String) {
    var configuration = configuration(for: identifier)
    configuration.hasShortcut = isAssigned
    save(configuration, identifier: identifier)
  }

  static func defaultTitle(for url: URL) -> String {
    guard url.isFileURL else {
      return url.host ?? url.absoluteString
    }
    if url.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
      return url.deletingPathExtension().lastPathComponent
    }

    return FileManager.default.displayName(atPath: url.path)
  }

  static func shortcutName(for url: URL) -> KeyboardShortcuts.Name {
    shortcutName(for: identifier(for: url))
  }

  static func shortcutName(for identifier: String) -> KeyboardShortcuts.Name {
    let digest = SHA256.hash(data: Data(identifier.utf8))
      .map { String(format: "%02x", $0) }
      .joined()
    // Removing a synthetic URL also clears its shortcut via UserDefaults.standard.
    let prefix = AppDelegate.isTesting ? "MaccyTests." : ""
    return KeyboardShortcuts.Name("\(prefix)quickSearch.entry.\(digest)")
  }

  private static func normalized(_ url: URL) -> URL {
    url.isFileURL ? url.standardizedFileURL : url
  }

  private static func key(for url: URL) -> String {
    url.isFileURL ? url.standardizedFileURL.path : url.absoluteString
  }

  static func identifier(for url: URL) -> String {
    key(for: url)
  }

  private static func url(from value: String) -> URL? {
    guard !value.hasPrefix("result|") else { return nil }
    if let url = URL(string: value), url.scheme != nil {
      return normalized(url)
    }
    return URL(fileURLWithPath: value).standardizedFileURL
  }

  private func save(_ configuration: QuickSearchEntryConfiguration, for url: URL) {
    save(configuration, identifier: Self.identifier(for: url))
  }

  private func save(_ configuration: QuickSearchEntryConfiguration, identifier: String) {
    let value = configuration.isEmpty ? nil : configuration
    guard entries[identifier] != value else { return }
    entries[identifier] = value
    persistEntries()
  }

  private func persistEntries() {
    defaults.setJSON(entries, forKey: defaultsKey)
  }

  private func persistCustomURLs() {
    defaults.set(customURLs.map(Self.key(for:)), forKey: customURLsKey)
  }
}

private extension String {
  func removingPrefix(_ prefix: String) -> String? {
    guard hasPrefix(prefix) else { return nil }
    return String(dropFirst(prefix.count))
  }
}
