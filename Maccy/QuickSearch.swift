import AppKit
import CryptoKit
import Defaults
import Foundation
import KeyboardShortcuts
import Observation

enum QuickResultCategory: String, Hashable {
  case recent
  case snippet
  case website
  case command
  case script
  case shortcut
  case colorPicker
  case calculation
  case character
  case application
  case file
  case applet
}

enum QuickSearchAction {
  case copy(String)
  case insertSnippet(UUID)
  case builtIn(BuiltInCommand)
  case script(UUID)
  case shortcut(String)
  case open(URL)
  case openColorPicker
  case pickColorFromScreen
  case search(String)
  case applet(sourceID: String, action: AppletDocument.Action)
}

struct QuickSearchResult: Identifiable {
  let id = UUID()
  let category: QuickResultCategory
  let title: String
  let subtitle: String
  let icon: NSImage?
  let action: QuickSearchAction
  var character: UnicodeCharacter? = nil

  var url: URL? {
    guard case .open(let url) = action else { return nil }
    return url
  }

  var configurationIdentifier: String? {
    switch action {
    case .open(let url): QuickSearchConfigurationStore.identifier(for: url)
    case .insertSnippet(let id): Snippet.configurationID(id)
    case .builtIn(let command): "result|builtin|\(command.rawValue)"
    case .script(let id): "result|script|\(id.uuidString)"
    case .shortcut(let name): "result|shortcut|\(name)"
    case .openColorPicker: "result|colorPicker"
    case .pickColorFromScreen: "result|eyedropper"
    case .copy, .search, .applet: nil
    }
  }

  var isRemovable: Bool {
    switch action {
    case .open(let url):
      let identifier = QuickSearchConfigurationStore.identifier(for: url)
      return QuickSearchConfigurationStore.shared.customURLs.contains {
        QuickSearchConfigurationStore.identifier(for: $0) == identifier
      }
    case .insertSnippet, .script: return true
    default: return false
    }
  }

  var isApplication: Bool {
    category == .application
  }

  var pinIdentifier: String? {
    switch action {
    case .builtIn(let command): "builtin:\(command.rawValue)"
    case .script(let id): "script:\(id.uuidString)"
    case .insertSnippet(let id): "snippet:\(id.uuidString)"
    case .shortcut(let name): "shortcut:\(name)"
    case .openColorPicker: "utility:colorPicker"
    case .pickColorFromScreen: "utility:eyedropper"
    default: nil
    }
  }

  var supportsContentActions: Bool {
    switch action {
    case .builtIn, .script, .shortcut, .openColorPicker, .pickColorFromScreen, .applet: false
    default: true
    }
  }

  var actionTitle: String {
    switch action {
    case .copy, .applet(_, .copy):
      String(localized: "Copy")
    case .insertSnippet:
      String(localized: "Insert")
    case .builtIn, .script, .shortcut:
      String(localized: "quick_action_run", defaultValue: "Run")
    case .applet(_, .emit):
      String(localized: "Quick Search Send Applet Event")
    case .open, .applet(_, .open), .openColorPicker:
      String(localized: "quick_action_open", defaultValue: "Open")
    case .pickColorFromScreen:
      String(localized: "Pick from Screen")
    case .search:
      String(localized: "quick_action_search", defaultValue: "Search")
    }
  }

  var actionIcon: String {
    switch action {
    case .open, .applet(_, .open): "arrow.up.forward"
    case .applet(_, .emit): "bolt"
    default: "doc.on.doc"
    }
  }

  @MainActor
  func perform() {
    switch action {
    case .copy(let value):
      if let character {
        UnicodeCatalog.shared.refreshSkinTone()
        let character = UnicodeCatalog.shared.applyingSkinTone(to: character)
        UnicodeCatalog.shared.record(character)
        Clipboard.shared.copyInMaccy(character.value)
      } else {
        Clipboard.shared.copyInMaccy(value)
      }
    case .insertSnippet(let id):
      AppState.shared.openSnippet(id: id)
      return
    case .builtIn(let command):
      command.perform()
      return
    case .script(let id):
      guard let command = ScriptCommandStore.shared.command(id: id) else { return }
      AppState.shared.openScriptConsole(command)
      return
    case .shortcut(let name):
      AppState.shared.popup.close()
      AppleShortcutsStore.shared.run(name)
      return
    case .open(let url):
      if AppState.shared.openDynamicURL(url) { return }
      AppState.shared.popup.close()
      Self.openDetached(url)
      return
    case .openColorPicker:
      AppState.shared.popup.showColorPicker()
      return
    case .pickColorFromScreen:
      AppState.shared.pickColorFromScreen()
      return
    case .search(let query):
      AppState.shared.history.searchQuery = query
      return
    case .applet(let sourceID, let action):
      guard QuickSearchConfigurationStore.shared.appletIDs.contains(sourceID) else { return }
      switch action {
      case .copy(let value):
        Clipboard.shared.copyInMaccy(value)
        AppState.shared.popup.close()
      case .open(let url):
        guard let webURL = IntegrationValues.validWebURL(url.absoluteString) else { return }
        AppState.shared.popup.close()
        NSWorkspace.shared.open(webURL)
      case .emit(let actionID):
        AppState.shared.popup.close()
        Task { @MainActor in
          let delivered = await AppletEvent.send(sourceID: AppletDocument.menuPrefix + sourceID, actionID: actionID,
                                                 appDirectoryName: "MaccyXT")
          if !delivered {
            AppState.shared.appDelegate?.showToast(String(localized: "Quick Search Applet Event Failed"))
          }
        }
      }
      return
    }
    if category == .calculation {
      AppState.shared.appDelegate?.showToast(String(localized: "Copied"))
    }
    AppState.shared.popup.close()
  }

  @MainActor
  func openNewInstance() {
    guard let url, isApplication else { return }

    AppState.shared.popup.close()
    Self.openDetached(url, newInstance: true)
  }

  @MainActor
  private static func openDetached(_ url: URL, newInstance: Bool = false) {
    var arguments = newInstance ? ["-n"] : []
    arguments.append(url.isFileURL ? url.path : url.absoluteString)
    ProcessRunner.launchDetached(executable: URL(fileURLWithPath: "/usr/bin/open"), arguments: arguments) { result in
      if case .failure(let error) = result {
        AppState.shared.appDelegate?.showToast(error.localizedDescription)
      }
    }
  }
}

@Observable
final class QuickSearch {
  var results: [QuickSearchResult] = []
  var selectedResultIndex: Int?
  var contextMenuResult: QuickSearchResult?
  private(set) var recentQueries: [String] = []

  var selectedResult: QuickSearchResult? {
    guard let selectedResultIndex,
          results.indices.contains(selectedResultIndex) else {
      return nil
    }
    return results[selectedResultIndex]
  }

  @ObservationIgnored private var searchTask: Task<Void, Never>?
  @ObservationIgnored private var appletSearchTask: Task<Void, Never>?
  @ObservationIgnored private let applets = AppletRepository(appDirectoryName: "MaccyXT")
  @ObservationIgnored private var metadataSearch = MetadataSearch()
  @ObservationIgnored private let applicationIndex = ApplicationIndex()
  @ObservationIgnored private let fileSearchIndex: FileSearchIndex
  @ObservationIgnored private let configurationStore = QuickSearchConfigurationStore.shared
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var registeredShortcutPaths = Set<String>()
  @ObservationIgnored private var registeredScriptShortcuts = Set<UUID>()
  @ObservationIgnored private var registeredResultShortcuts = Set<String>()
  @ObservationIgnored private var currentQuery = ""
  @ObservationIgnored private var skinToneObservation: Defaults.Observation?

  init(fileSearchIndex: FileSearchIndex = FileSearchIndex()) {
    self.fileSearchIndex = fileSearchIndex
    recentQueries = Defaults.Keys.preferencesSuite.stringArray(forKey: "quickSearch.recentQueries") ?? []
    for url in configurationStore.pinnedURLs()
      + configurationStore.customURLs
      + configurationStore.entries.compactMap({ path, configuration in
        guard configuration.hasShortcut, !path.hasPrefix("result|") else { return nil }
        if let url = URL(string: path), url.scheme != nil { return url }
        return URL(fileURLWithPath: path)
      }) {
      registerShortcut(for: url)
    }
    AppleShortcutsStore.shared.loadIfNeeded()
    registerScriptShortcuts()
    ScriptCommandStore.shared.commands.map(scriptResult).forEach(registerShortcut(for:))
    BuiltInCommand.allCases.map(builtInResult).forEach(registerShortcut(for:))
    for snippet in SnippetStore.shared.snippets {
      registerSnippetShortcut(snippet.id)
    }
    registerShortcut(for: QuickSearchResult(
      category: .colorPicker,
      title: NSLocalizedString("quick_result_color_picker", comment: ""),
      subtitle: NSLocalizedString("quick_result_color_picker_description", comment: ""),
      icon: nil,
      action: .openColorPicker
    ))
    registerShortcut(for: QuickSearchResult(
      category: .colorPicker,
      title: NSLocalizedString("quick_result_eyedropper", comment: ""),
      subtitle: NSLocalizedString("quick_result_eyedropper_description", comment: ""),
      icon: nil,
      action: .pickColorFromScreen
    ))
    skinToneObservation = Defaults.observe(.emojiSkinTone) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self, Self.characterQuery(self.currentQuery) != nil else { return }
        UnicodeCatalog.shared.refreshSkinTone()
        self.update(query: self.currentQuery)
      }
    }
  }

  deinit { skinToneObservation?.invalidate() }

  func update(query: String) {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    currentQuery = query
    generation += 1
    let currentGeneration = generation
    searchTask?.cancel()
    appletSearchTask?.cancel()
    removeAppletResults()

    metadataSearch.stop()

    guard !AppState.shared.characterPickerMode, !AppState.shared.colorPickerMode else {
      results = []
      selectedResultIndex = nil
      contextMenuResult = nil
      return
    }

    guard !query.isEmpty else {
      results = AppState.shared.quickSearchOnlyMode ? pinnedResults() : []
      selectedResultIndex = results.isEmpty ? nil : 0
      return
    }

    searchTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled, let self else { return }
      await self.beginSearch(query: query, generation: currentGeneration)
      guard !Task.isCancelled, currentGeneration == self.generation else { return }
      await self.search(query: query, generation: currentGeneration)
    }
  }

  @MainActor
  private func beginSearch(query: String, generation: Int) async {
    guard generation == self.generation else { return }

    if colorToolsMatch(query) {
      results = colorToolResults(query: query)
    } else if let characterQuery = Self.characterQuery(query) {
      let characters = await UnicodeCatalog.shared.search(characterQuery)
      guard !Task.isCancelled, generation == self.generation else { return }
      results = characters.map { item in
        QuickSearchResult(
          category: .character,
          title: item.value,
          subtitle: "\(item.name) · U+\(item.codepoints)",
          icon: nil,
          action: .copy(item.value),
          character: item
        )
      }
    } else if query.lowercased() == "recent" {
      results = recentQueries.map {
        QuickSearchResult(
          category: .recent,
          title: $0,
          subtitle: NSLocalizedString("quick_result_repeat", comment: ""),
          icon: NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil),
          action: .search($0)
        )
      }
    } else {
      results = snippetResults(query: query)
        + builtInResults(query: query)
        + scriptResults(query: query)
        + shortcutResults(query: query)
        + QuickUtilityParser.localResults(for: query)
    }
    selectedResultIndex = results.isEmpty ? nil : 0
  }

  private func snippetResult(_ snippet: Snippet) -> QuickSearchResult {
    let identifier = Snippet.configurationID(snippet.id)
    return QuickSearchResult(
      category: .snippet,
      title: configuredTitle(defaultTitle: snippet.name, identifier: identifier),
      subtitle: snippet.content.replacingOccurrences(of: "\n", with: " "),
      icon: NSImage(systemSymbolName: "text.quote", accessibilityDescription: nil),
      action: .insertSnippet(snippet.id)
    )
  }

  private func snippetResults(query: String) -> [QuickSearchResult] {
    SnippetStore.shared.snippets.compactMap { snippet in
      let identifier = Snippet.configurationID(snippet.id)
      guard !configurationStore.isIgnored(identifier: identifier),
            configurationStore.matches(
              query,
              identifier: identifier,
              values: [snippet.name, snippet.content]
            ) else { return nil }
      return snippetResult(snippet)
    }
  }

  private func builtInResults(query: String) -> [QuickSearchResult] {
    BuiltInCommand.allCases.compactMap { command in
      let identifier = "result|builtin|\(command.rawValue)"
      guard !configurationStore.isIgnored(identifier: identifier),
            configurationStore.matches(
              query,
              identifier: identifier,
              values: command.searchTerms
            ) else { return nil }
      return builtInResult(command)
    }
  }

  private func scriptResults(query: String) -> [QuickSearchResult] {
    ScriptCommandStore.shared.commands.compactMap { command in
      let identifier = "result|script|\(command.id.uuidString)"
      guard !configurationStore.isIgnored(identifier: identifier),
            configurationStore.matches(
              query,
              identifier: identifier,
              values: [command.name, command.alias, command.executable] + command.keywords
            ) else { return nil }
      return scriptResult(command)
    }
  }

  private func shortcutResults(query: String) -> [QuickSearchResult] {
    AppleShortcutsStore.shared.names.compactMap { name in
      let identifier = "result|shortcut|\(name)"
      guard !configurationStore.isIgnored(identifier: identifier),
            configurationStore.matches(query, identifier: identifier, values: [name]) else { return nil }
      return QuickSearchResult(
        category: .shortcut,
        title: configuredTitle(defaultTitle: name, identifier: identifier),
        subtitle: NSLocalizedString("Apple Shortcut", comment: ""),
        icon: NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil),
        action: .shortcut(name)
      )
    }
  }

  private func builtInResult(_ command: BuiltInCommand) -> QuickSearchResult {
    let identifier = "result|builtin|\(command.rawValue)"
    return QuickSearchResult(
      category: .command,
      title: configuredTitle(defaultTitle: command.title, identifier: identifier),
      subtitle: command.subtitle,
      icon: NSImage(systemSymbolName: command.icon, accessibilityDescription: nil),
      action: .builtIn(command)
    )
  }

  private func scriptResult(_ command: ScriptCommand) -> QuickSearchResult {
    let identifier = "result|script|\(command.id.uuidString)"
    return QuickSearchResult(
      category: .script,
      title: configuredTitle(defaultTitle: command.displayTitle, identifier: identifier),
      subtitle: command.executable,
      icon: NSImage(systemSymbolName: "terminal", accessibilityDescription: nil),
      action: .script(command.id)
    )
  }

  @MainActor
  private func search(query: String, generation: Int) async {
    guard generation == self.generation else { return }

    if query.lowercased() == "recent"
      || Self.characterQuery(query) != nil
      || colorToolsMatch(query) {
      return
    }

    startAppletSearch(query: query, generation: generation)

    if let currency = QuickUtilityParser.currencyQuery(query) {
      do {
        let conversion = try await CurrencyRateService.shared.convert(currency)
        guard generation == self.generation else { return }
        let formatted = QuickUtilityParser.format(conversion.value)
        appendNativeResults([
          QuickSearchResult(
            category: .calculation,
            title: "\(formatted) \(conversion.to)",
            subtitle: "\(QuickUtilityParser.format(conversion.amount)) \(conversion.from) = \(formatted) \(conversion.to)",
            icon: NSImage(systemSymbolName: "banknote", accessibilityDescription: nil),
            action: .copy(formatted)
          )
        ])
      } catch {
        // Local calculator and conversion results remain available offline.
      }
    }

    appendURLs(
      configurationStore.matchingCustomURLs(for: query),
      query: query,
      generation: generation
    )

    let mode = Defaults[.searchAccessMode]
    let searchesApplications: Bool
    var fileScopes: [URL]
    switch mode {
    case .noSearch:
      searchesApplications = false
      fileScopes = []
    case .applications:
      searchesApplications = true
      fileScopes = []
    case .applicationsAndFiles:
      searchesApplications = true
      fileScopes = UserAccessStore.shared.fileSearchScopes
    }

    if mode == .applicationsAndFiles {
      let locations = await fileSearchIndex.locations(
        home: FileManager.default.homeDirectoryForCurrentUser,
        recursiveScopes: fileScopes,
        customURLs: configurationStore.customURLs.filter { !configurationStore.isIgnored($0) }
      )
      guard !Task.isCancelled, generation == self.generation else { return }
      fileScopes = locations.recursiveScopes
      // Include roots themselves: a Spotlight query scoped to Downloads need not
      // return Downloads, and the home directory must never be searched recursively.
      appendURLs(locations.homeChildren + fileScopes, query: query, generation: generation)
      let taggedURLs = await fileSearchIndex.matchingTags(
        in: locations.homeChildren + fileScopes, query: query
      )
      guard !Task.isCancelled, generation == self.generation else { return }
      appendURLs(taggedURLs, query: query, generation: generation, matchedFileMetadata: true)
    }

    if searchesApplications {
      appendURLs(
        configurationStore.matchingURLs(for: query),
        query: query,
        generation: generation
      )
      appendSystemApplicationShims(query: query, generation: generation)
      let applications = await applicationIndex.applications(in: UserAccessStore.shared.applicationSearchScopes)
      guard !Task.isCancelled, generation == self.generation else { return }
      let matches = applications
        .filter { !configurationStore.isIgnored($0) && configurationStore.matches(query, url: $0) }
        .sorted { lhs, rhs in
          let lhsName = configurationStore.displayTitle(for: lhs)
          let rhsName = configurationStore.displayTitle(for: rhs)
          let lhsPrefix = lhsName.lowercased().hasPrefix(query.lowercased())
          let rhsPrefix = rhsName.lowercased().hasPrefix(query.lowercased())
          return lhsPrefix == rhsPrefix
            ? lhsName.localizedStandardCompare(rhsName) == .orderedAscending
            : lhsPrefix
        }
      appendURLs(
        matches,
        query: query,
        generation: generation
      )
    }

    if !fileScopes.isEmpty {
      metadataSearch.search(query: query, scopes: fileScopes) { [weak self] urls in
        self?.appendURLs(urls, query: query, generation: generation, matchedFileMetadata: true)
      }
      // Spotlight may not index user-selected folders (or newly copied files).
      // Search the same configured scopes locally as well, off the UI thread.
      let localMatches = await fileSearchIndex.matchingFiles(
        in: fileScopes, query: query, ignoredURLs: configurationStore.ignoredFileURLs
      )
      guard !Task.isCancelled, generation == self.generation else { return }
      appendURLs(localMatches, query: query, generation: generation, matchedFileMetadata: true)
    }
  }

  @MainActor
  private func startAppletSearch(query: String, generation: Int) {
    let ids = configurationStore.appletIDs
    guard !ids.isEmpty else { return }

    appletSearchTask = Task { @MainActor [weak self, applets] in
      let matches = await applets.search(ids: ids, query: query, limit: 12)
      guard !Task.isCancelled, self?.generation == generation, !matches.isEmpty else { return }

      let iconIDs = Set(matches.compactMap { $0.entry.icon?.asset })
      var pixels: [String: CGImage] = [:]
      if !iconIDs.isEmpty {
        let iconTask = Task.detached(priority: .utility) {
          IntegrationIconPresentation.readPixels(iconIDs)
        }
        pixels = await withTaskCancellationHandler {
          await iconTask.value
        } onCancel: {
          iconTask.cancel()
        }
      }

      guard !Task.isCancelled, let self, self.generation == generation else { return }
      self.results.append(contentsOf: matches.map { Self.appletResult($0, pixels: pixels) })
      if self.selectedResultIndex == nil { self.selectedResultIndex = 0 }
    }
  }

  @MainActor
  static func appletResult(_ match: AppletDocument.Match, pixels: [String: CGImage] = [:]) -> QuickSearchResult {
    let entry = match.entry
    let source = String(format: NSLocalizedString("Quick Search Applet Source Format", comment: ""), match.sourceID)
    let subtitle = entry.subtitle.map { "\(source) · \($0)" } ?? source
    return QuickSearchResult(
      category: .applet,
      title: entry.title,
      subtitle: subtitle,
      icon: entry.icon.flatMap { IntegrationIconPresentation.image(for: $0, size: 22, pixels: pixels) },
      action: .applet(sourceID: match.sourceID, action: entry.action)
    )
  }

  private func removeAppletResults() {
    guard let firstApplet = results.firstIndex(where: { $0.category == .applet }) else { return }
    results.removeSubrange(firstApplet...)
    if let selectedResultIndex, selectedResultIndex >= firstApplet {
      self.selectedResultIndex = results.isEmpty ? nil : 0
    }
    if contextMenuResult?.category == .applet { contextMenuResult = nil }
  }

  private func appendNativeResults(_ newResults: [QuickSearchResult]) {
    guard !newResults.isEmpty else { return }
    // Keep asynchronous applet rows after native rows in the keyboard order, too.
    let insertionIndex = results.firstIndex(where: { $0.category == .applet }) ?? results.endIndex
    results.insert(contentsOf: newResults, at: insertionIndex)
    if let selectedResultIndex, selectedResultIndex >= insertionIndex {
      self.selectedResultIndex = selectedResultIndex + newResults.count
    } else if selectedResultIndex == nil {
      selectedResultIndex = 0
    }
  }

  private static func characterQuery(_ query: String) -> String? {
    let lowercased = query.lowercased()
    if lowercased.hasPrefix("char:") {
      return String(query.dropFirst(5)).trimmingCharacters(in: .whitespaces)
    }
    if lowercased.hasPrefix("c:") {
      return String(query.dropFirst(2)).trimmingCharacters(in: .whitespaces)
    }
    return nil
  }

  private static func colorPickerQuery(_ query: String) -> Bool {
    let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    switch normalized {
    case "#", "color", "colors", "colour", "colours", "palette",
         "color picker", "colorpicker", "colour picker", "colourpicker":
      return true
    default:
      return normalized.count >= 3
        && ("color picker".hasPrefix(normalized) || "colour picker".hasPrefix(normalized))
    }
  }

  private static let colorTools: [(identifier: String, title: String, subtitle: String, keywords: [String],
                                   icon: String, action: QuickSearchAction)] = [
    ("result|colorPicker", String(localized: "quick_result_color_picker"),
     String(localized: "quick_result_color_picker_description"),
     ["Color Picker", "Choose a color and copy its formats", "color colour palette"], "paintpalette", .openColorPicker),
    ("result|eyedropper", String(localized: "quick_result_eyedropper"),
     String(localized: "quick_result_eyedropper_description"),
     ["Eyedropper", "Pick a color from the screen", "screen color colour sampler"], "eyedropper", .pickColorFromScreen)
  ]

  private func colorToolsMatch(_ query: String) -> Bool {
    Self.colorPickerQuery(query) || Self.colorTools.contains { tool in
      tool.title.localizedCaseInsensitiveCompare(query) == .orderedSame ||
        configurationStore.matches(query, identifier: tool.identifier, values: tool.keywords)
    }
  }

  private func colorToolResults(query: String) -> [QuickSearchResult] {
    Self.colorTools.compactMap { identifier, title, subtitle, keywords, icon, action in
      guard !configurationStore.isIgnored(identifier: identifier),
            Self.colorPickerQuery(query)
              || configurationStore.matches(query, identifier: identifier, values: [title, subtitle] + keywords) else { return nil }
      return QuickSearchResult(
        category: .colorPicker,
        title: configuredTitle(defaultTitle: title, identifier: identifier),
        subtitle: subtitle,
        icon: NSImage(systemSymbolName: icon, accessibilityDescription: nil),
        action: action
      )
    }
  }

  private func configuredTitle(defaultTitle: String, identifier: String) -> String {
    configurationStore.displayTitle(defaultTitle: defaultTitle, identifier: identifier)
  }

  private func appendURLs(
    _ urls: [URL], query: String, generation: Int, matchedFileMetadata: Bool = false
  ) {
    guard generation == self.generation else { return }
    let existingURLs = Set(results.compactMap { result -> URL? in
      guard case .open(let url) = result.action else { return nil }
      return url.isFileURL ? url.standardizedFileURL : url
    })
    let matchingURLs = Self.filteredURLs(
      urls, excluding: existingURLs, query: query,
      matchedFileMetadata: matchedFileMetadata, configurationStore: configurationStore
    )
    let newResults = matchingURLs.map { url in
      let isApplication = url.isFileURL && url.pathExtension.caseInsensitiveCompare("app") == .orderedSame
      return QuickSearchResult(
        category: !url.isFileURL ? .website : (isApplication ? .application : .file),
        title: configurationStore.displayTitle(for: url),
        subtitle: url.isFileURL ? url.path : url.absoluteString,
        icon: url.isFileURL
          ? NSWorkspace.shared.icon(forFile: url.path)
          : NSImage(systemSymbolName: "link", accessibilityDescription: nil),
        action: .open(url)
      )
    }
    appendNativeResults(newResults)
  }

  static func filteredURLs(
    _ urls: [URL], excluding existing: Set<URL>, query: String,
    matchedFileMetadata: Bool, configurationStore: QuickSearchConfigurationStore
  ) -> [URL] {
    limitedURLs(urls, excluding: existing) { url in
      guard !url.isFileURL || !url.path.contains(".app/") else { return false }
      guard !configurationStore.isIgnored(url) else { return false }
      // Spotlight or the local tag reader already matched file metadata. Requiring
      // a second name/path match here would discard results found only by a tag.
      return (matchedFileMetadata && url.isFileURL) || configurationStore.matches(query, url: url)
    }
  }

  static func limitedURLs(_ urls: [URL], excluding existing: Set<URL>, matches: (URL) -> Bool) -> [URL] {
    func key(for url: URL) -> String {
      url.isFileURL ? url.standardizedFileURL.path : url.absoluteString
    }
    var seen = Set(existing.map(key(for:)))
    var selected: [URL] = []
    selected.reserveCapacity(min(10, urls.count))
    for url in urls {
      let identifier = key(for: url)
      guard !seen.contains(identifier), matches(url) else { continue }
      seen.insert(identifier)
      selected.append(url)
      if selected.count == 10 { break }
    }
    return selected
  }

  private func appendSystemApplicationShims(query: String, generation: Int) {
    guard generation == self.generation else { return }

    let title = String(localized: "Keychain Access")
    let bundleIdentifier = "com.apple.keychainaccess"
    guard title.localizedCaseInsensitiveContains(query) || "Keychain Access".localizedCaseInsensitiveContains(query),
          let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier),
          !containsApplication(bundleIdentifier: bundleIdentifier) else {
      return
    }

    appendNativeResults([QuickSearchResult(
      category: .application,
      title: title,
      subtitle: applicationURL.path,
      icon: NSWorkspace.shared.icon(forFile: applicationURL.path),
      action: .open(applicationURL)
    )])
  }

  private func containsApplication(bundleIdentifier: String) -> Bool {
    results.contains { result in
      guard result.category == .application, let url = result.url else { return false }
      return Bundle(url: url)?.bundleIdentifier == bundleIdentifier
    }
  }

  func refresh() {
    update(query: AppState.shared.history.searchQuery)
  }

  @MainActor
  func customEntriesDidChange() {
    for url in configurationStore.customURLs {
      registerShortcut(for: url)
    }
    refresh()
  }

  @MainActor
  func scriptCommandsDidChange() {
    registerScriptShortcuts()
    refresh()
  }

  @MainActor
  func appleShortcutsDidChange() {
    for name in AppleShortcutsStore.shared.names {
      let identifier = "result|shortcut|\(name)"
      registerShortcut(for: QuickSearchResult(
        category: .shortcut,
        title: configuredTitle(defaultTitle: name, identifier: identifier),
        subtitle: NSLocalizedString("Apple Shortcut", comment: ""),
        icon: nil,
        action: .shortcut(name)
      ))
    }
    if !AppState.shared.popup.isClosed() {
      refresh()
    }
  }

  func reset() {
    generation += 1
    currentQuery = ""
    searchTask?.cancel()
    searchTask = nil
    appletSearchTask?.cancel()
    appletSearchTask = nil
    metadataSearch.stop()
    results = []
    selectedResultIndex = nil
    contextMenuResult = nil
    // The short-lived snapshot helps consecutive keystrokes, not a closed
    // popup. Release its URLs, names and tags after cancelling the traversal.
    Task { [fileSearchIndex] in await fileSearchIndex.removeAll() }
  }

  @MainActor
  func select(_ result: QuickSearchResult, recording query: String? = nil) {
    if result.category == .applet {
      guard results.contains(where: { $0.id == result.id }) else { return }
    } else if let query {
      record(query: query)
    }
    result.perform()
  }

  @MainActor
  func updateShortcut(for url: URL, shortcut: KeyboardShortcuts.Shortcut?) {
    configurationStore.setShortcutAssigned(shortcut != nil, for: url)
    registerShortcut(for: url)
  }

  @MainActor
  func updateShortcut(for result: QuickSearchResult, shortcut: KeyboardShortcuts.Shortcut?) {
    guard let identifier = result.configurationIdentifier else { return }
    configurationStore.setShortcutAssigned(shortcut != nil, identifier: identifier)
    registerShortcut(for: result)
  }

  func isPinned(_ result: QuickSearchResult) -> Bool {
    if let url = result.url {
      return configurationStore.configuration(for: url).isPinned
    }
    if case .script(let id) = result.action {
      return ScriptCommandStore.shared.command(id: id)?.isPinned == true
    }
    return result.pinIdentifier.map(CommandPins.contains) == true
  }

  @MainActor
  func setPinned(_ isPinned: Bool, for result: QuickSearchResult) {
    guard self.isPinned(result) != isPinned else { return }
    togglePin(for: result)
  }

  @MainActor
  func setIgnored(_ isIgnored: Bool, for result: QuickSearchResult) {
    guard let identifier = result.configurationIdentifier else { return }
    configurationStore.setIgnored(isIgnored, identifier: identifier)
    refresh()
  }

  @MainActor
  func remove(_ result: QuickSearchResult) {
    switch result.action {
    case .open(let url):
      configurationStore.removeCustomURLs([url])
      customEntriesDidChange()
    case .insertSnippet(let id):
      SnippetStore.shared.delete(ids: [id])
      configurationStore.removeConfiguration(identifier: Snippet.configurationID(id))
      refresh()
    case .script(let id):
      ScriptCommandStore.shared.delete(ids: [id])
      configurationStore.removeConfiguration(identifier: "result|script|\(id.uuidString)")
      scriptCommandsDidChange()
    default:
      break
    }
  }

  @MainActor
  func togglePin(for result: QuickSearchResult) {
    if let url = result.url {
      let isPinned = configurationStore.configuration(for: url).isPinned
      configurationStore.setPinned(!isPinned, for: url)
    } else if case .script(let id) = result.action {
      ScriptCommandStore.shared.togglePin(id: id)
    } else if let identifier = result.pinIdentifier {
      CommandPins.toggle(identifier)
    } else {
      return
    }
    refresh()
  }

  @MainActor
  private func activate(url: URL) {
    guard !url.isFileURL || FileManager.default.fileExists(atPath: url.path) else { return }

    QuickSearchResult(
      category: !url.isFileURL
        ? .website
        : (url.pathExtension.caseInsensitiveCompare("app") == .orderedSame ? .application : .file),
      title: configurationStore.displayTitle(for: url),
      subtitle: url.isFileURL ? url.path : url.absoluteString,
      icon: url.isFileURL
        ? NSWorkspace.shared.icon(forFile: url.path)
        : NSImage(systemSymbolName: "link", accessibilityDescription: nil),
      action: .open(url)
    ).perform()
  }

  private func registerShortcut(for url: URL) {
    guard !AppDelegate.isTesting else { return }
    let path = url.isFileURL ? url.standardizedFileURL.path : url.absoluteString
    guard registeredShortcutPaths.insert(path).inserted else { return }

    let name = QuickSearchConfigurationStore.shortcutName(for: url)
    KeyboardShortcuts.onKeyDown(for: name) { [weak self] in
      Task { @MainActor [weak self] in
        guard self?.configurationStore.customURLs.contains(url) != false
          || self?.configurationStore.configuration(for: url).hasShortcut == true else { return }
        self?.activate(url: url)
      }
    }
  }

  private func registerSnippetShortcut(_ id: UUID) {
    let identifier = Snippet.configurationID(id)
    guard !AppDelegate.isTesting, configurationStore.configuration(for: identifier).hasShortcut,
          registeredResultShortcuts.insert(identifier).inserted else { return }
    // Keep only the ID, not a copy of the snippet text or its icon.
    KeyboardShortcuts.onKeyDown(for: QuickSearchConfigurationStore.shortcutName(for: identifier)) { [weak self] in
      Task { @MainActor [weak self] in
        guard self?.configurationStore.configuration(for: identifier).hasShortcut == true else { return }
        AppState.shared.openSnippet(id: id)
      }
    }
  }

  @MainActor
  func updateSnippetShortcut(_ id: UUID, shortcut: KeyboardShortcuts.Shortcut?) {
    let identifier = Snippet.configurationID(id)
    QuickSearchConfigurationStore.shortcutName(for: identifier).shortcut = shortcut
    configurationStore.setShortcutAssigned(shortcut != nil, identifier: identifier)
    registerSnippetShortcut(id)
  }

  private func registerShortcut(for result: QuickSearchResult) {
    if case .insertSnippet(let id) = result.action {
      registerSnippetShortcut(id)
      return
    }
    guard !AppDelegate.isTesting else { return }
    guard let identifier = result.configurationIdentifier,
          registeredResultShortcuts.insert(identifier).inserted else { return }

    let name = QuickSearchConfigurationStore.shortcutName(for: identifier)
    KeyboardShortcuts.onKeyDown(for: name) { [weak self] in
      Task { @MainActor [weak self] in
        guard self?.configurationStore.configuration(for: identifier).hasShortcut == true else { return }
        result.perform()
      }
    }
  }

  private func registerScriptShortcuts() {
    guard !AppDelegate.isTesting else { return }
    for command in ScriptCommandStore.shared.commands where registeredScriptShortcuts.insert(command.id).inserted {
      KeyboardShortcuts.onKeyDown(for: command.shortcutName) {
        Task { @MainActor in
          guard let current = ScriptCommandStore.shared.command(id: command.id), current.hasShortcut else { return }
          QuickSearchResult(
            category: .script,
            title: current.displayTitle,
            subtitle: current.executable,
            icon: nil,
            action: .script(current.id)
          ).perform()
        }
      }
    }
  }

  private func pinnedResults() -> [QuickSearchResult] {
    let urlResults: [QuickSearchResult] = configurationStore.pinnedURLs().compactMap { url in
      guard (!url.isFileURL || FileManager.default.fileExists(atPath: url.path)),
            !configurationStore.isIgnored(url) else {
        return nil
      }

      let isApplication = url.isFileURL && url.pathExtension.caseInsensitiveCompare("app") == .orderedSame
      return QuickSearchResult(
        category: !url.isFileURL ? .website : (isApplication ? .application : .file),
        title: configurationStore.displayTitle(for: url),
        subtitle: url.isFileURL ? url.path : url.absoluteString,
        icon: url.isFileURL
          ? NSWorkspace.shared.icon(forFile: url.path)
          : NSImage(systemSymbolName: "link", accessibilityDescription: nil),
        action: .open(url)
      )
    }
    let commands = BuiltInCommand.allCases.filter {
      CommandPins.contains("builtin:\($0.rawValue)")
    }.map(builtInResult)
    let scripts = ScriptCommandStore.shared.commands.filter(\.isPinned).map(scriptResult)
    let snippets = SnippetStore.shared.snippets.filter {
      CommandPins.contains("snippet:\($0.id.uuidString)")
    }.map(snippetResult)
    let shortcuts = AppleShortcutsStore.shared.names.filter {
      CommandPins.contains("shortcut:\($0)")
    }.map { name in
      let identifier = "result|shortcut|\(name)"
      return QuickSearchResult(
        category: .shortcut,
        title: configuredTitle(defaultTitle: name, identifier: identifier),
        subtitle: NSLocalizedString("Apple Shortcut", comment: ""),
        icon: NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil),
        action: .shortcut(name)
      )
    }
    let colorPicker: [QuickSearchResult] = CommandPins.contains("utility:colorPicker") ? [QuickSearchResult(
      category: .colorPicker,
      title: configuredTitle(defaultTitle: NSLocalizedString("quick_result_color_picker", comment: ""), identifier: "result|colorPicker"),
      subtitle: NSLocalizedString("quick_result_color_picker_description", comment: ""),
      icon: NSImage(systemSymbolName: "paintpalette", accessibilityDescription: nil),
      action: .openColorPicker
    )] : []
    let eyedropper: [QuickSearchResult] = CommandPins.contains("utility:eyedropper") ? [QuickSearchResult(
      category: .colorPicker,
      title: configuredTitle(defaultTitle: NSLocalizedString("quick_result_eyedropper", comment: ""), identifier: "result|eyedropper"),
      subtitle: NSLocalizedString("quick_result_eyedropper_description", comment: ""),
      icon: NSImage(systemSymbolName: "eyedropper", accessibilityDescription: nil),
      action: .pickColorFromScreen
    )] : []
    return (commands + scripts + snippets + shortcuts + colorPicker + eyedropper).filter {
      guard let identifier = $0.configurationIdentifier else { return true }
      return !configurationStore.isIgnored(identifier: identifier)
    } + urlResults
  }

  func moveSelection(by offset: Int) {
    guard !results.isEmpty else { return }
    let current = selectedResultIndex ?? 0
    selectedResultIndex = (current + offset + results.count) % results.count
  }

  func selectFirstResult() {
    selectedResultIndex = results.isEmpty ? nil : results.startIndex
  }

  func selectLastResult() {
    selectedResultIndex = results.isEmpty ? nil : results.index(before: results.endIndex)
  }

  func record(query: String) {
    guard QuickUtilityParser.isUtilityQuery(query) else { return }
    recentQueries.removeAll { $0.caseInsensitiveCompare(query) == .orderedSame }
    recentQueries.insert(query, at: 0)
    recentQueries = Array(recentQueries.prefix(8))
    Defaults.Keys.preferencesSuite.set(recentQueries, forKey: "quickSearch.recentQueries")
  }
}

actor FileSearchIndex {
  private struct Entry {
    let url: URL
    let name: String
    let tags: [String]
  }

  private struct Snapshot {
    let entries: [Entry]
    let createdAt: Date
    let isComplete: Bool
  }

  private struct CacheKey: Hashable {
    let scopes: [String]
    let ignoredPaths: [String]
    let maximumVisited: Int
  }

  private var snapshots: [CacheKey: Snapshot] = [:]
  var cachedEntryCount: Int { snapshots.values.reduce(0) { $0 + $1.entries.count } }
  private let cacheLifetime: TimeInterval
  private let now: () -> Date
  private let onVisit: (() -> Void)?

  init(
    cacheLifetime: TimeInterval = 0.25,
    now: @escaping () -> Date = Date.init,
    onVisit: (() -> Void)? = nil
  ) {
    self.cacheLifetime = cacheLifetime
    self.now = now
    self.onVisit = onVisit
  }

  func removeAll() {
    snapshots.removeAll()
  }

  // A bounded fallback for folders which Spotlight has not indexed.
  func matchingFiles(
    in scopes: [URL], query: String, ignoredURLs: [URL] = [],
    maximumVisited: Int = 20_000, maximumResults: Int = 200
  ) -> [URL] {
    guard !Task.isCancelled, !query.isEmpty, maximumVisited > 0, maximumResults > 0 else { return [] }
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .tagNamesKey]
    let ignored = ignoredURLs.filter(\.isFileURL).map { $0.standardizedFileURL.path }
    func isWithin(_ path: String, _ parent: String) -> Bool {
      path == parent || path.hasPrefix(parent.hasSuffix("/") ? parent : parent + "/")
    }
    func isIgnored(_ url: URL) -> Bool {
      ignored.contains { isWithin(url.standardizedFileURL.path, $0) }
    }
    var roots: [URL] = []
    for scope in scopes {
      guard !Task.isCancelled else { return [] }
      guard scope.isFileURL,
            let values = try? scope.resourceValues(forKeys: keys),
            values.isDirectory == true, values.isPackage != true,
            values.isSymbolicLink != true else { continue }
      let root = scope.standardizedFileURL
      guard !isIgnored(root), !roots.contains(where: { isWithin(root.path, $0.path) }) else { continue }
      let insertionIndex = roots.firstIndex { isWithin($0.path, root.path) } ?? roots.count
      roots.removeAll { isWithin($0.path, root.path) }
      roots.insert(root, at: insertionIndex)
    }

    let cacheKey = CacheKey(
      scopes: roots.map(\.path),
      ignoredPaths: Array(Set(ignored)).sorted(),
      maximumVisited: maximumVisited
    )
    let timestamp = now()
    if let cached = snapshots[cacheKey], timestamp.timeIntervalSince(cached.createdAt) < cacheLifetime {
      let results = Self.matches(query, in: cached.entries, maximumResults: maximumResults)
      if cached.isComplete || results.count >= maximumResults { return results }
    }

    var entries: [Entry] = []
    // Most queries stop after a small result set. Grow only when a traversal
    // actually needs more entries instead of allocating the full visit budget.
    entries.reserveCapacity(min(maximumVisited, 256))
    var results: [URL] = []
    var visited = 0
    var stoppedAtResultLimit = false
    // Give each root a share in configured order. Resume large roots only
    // when other roots have returned unused visits, without rescanning them.
    var pending = roots.map { (root: $0, cursor: FileManager.DirectoryEnumerator?.none) }
    while visited < maximumVisited, !pending.isEmpty, !stoppedAtResultLimit {
      let round = pending
      pending = []
      let (share, extra) = (maximumVisited - visited).quotientAndRemainder(dividingBy: round.count)
      for (index, scope) in round.enumerated() {
        guard !Task.isCancelled else { return [] }
        if visited == maximumVisited || stoppedAtResultLimit { break }
        // Even a single remaining visit can pass through empty roots.
        let allowance = max(1, share + (index < extra ? 1 : 0))
        guard let cursor = scope.cursor ?? FileManager.default.enumerator(
          at: scope.root, includingPropertiesForKeys: Array(keys),
          options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { continue }
        if scan(cursor, allowance: allowance) {
          pending.append((scope.root, cursor))
        }
      }
    }

    // True means the cursor reached its share and may have more entries.
    func scan(_ enumerator: FileManager.DirectoryEnumerator, allowance: Int) -> Bool {
      for _ in 0..<allowance {
        guard !Task.isCancelled, let url = enumerator.nextObject() as? URL else { return false }
        visited += 1
        onVisit?()
        guard let values = try? url.resourceValues(forKeys: keys) else { continue }
        if isIgnored(url) || values.isSymbolicLink == true {
          if values.isDirectory == true { enumerator.skipDescendants() }
          continue
        }
        let entry = Entry(
          url: url.standardizedFileURL, name: url.lastPathComponent,
          tags: values.tagNames ?? []
        )
        entries.append(entry)
        let nameMatches = entry.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        let tagMatches = entry.tags.contains {
          $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        if nameMatches || tagMatches {
          results.append(entry.url)
          if results.count >= maximumResults {
            stoppedAtResultLimit = true
            return false
          }
        }
      }
      return true
    }
    guard !Task.isCancelled else { return [] }
    let snapshot = Snapshot(
      // Complete means fully searched within this cache key's visit budget.
      entries: entries, createdAt: now(), isComplete: !stoppedAtResultLimit
    )
    // Keep only the current scope/budget snapshot: memory stays bounded even
    // when users switch between many configured folders.
    snapshots = [cacheKey: snapshot]
    return results
  }

  private static func matches(_ query: String, in entries: [Entry], maximumResults: Int) -> [URL] {
    var results: [URL] = []
    for entry in entries {
      guard !Task.isCancelled else { return [] }
      let nameMatches = entry.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
      let tagMatches = entry.tags.contains {
        $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
      }
      if nameMatches || tagMatches {
        results.append(entry.url)
        if results.count >= maximumResults { break }
      }
    }
    return results
  }

  func matchingTags(in urls: [URL], query: String) -> [URL] {
    var seen = Set<String>()
    return urls.filter { url in
      guard !Task.isCancelled, url.isFileURL,
            seen.insert(url.standardizedFileURL.path).inserted,
            let tags = try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames else { return false }
      return tags.contains {
        $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
      }
    }
  }

  func locations(
    home: URL,
    recursiveScopes: [URL],
    customURLs: [URL]
  ) -> (homeChildren: [URL], recursiveScopes: [URL]) {
    guard !Task.isCancelled else { return ([], []) }
    let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
    let children = (try? FileManager.default.contentsOfDirectory(
      at: home, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
    )) ?? []
    var seen = Set<String>()
    let scopes = (customURLs + recursiveScopes).compactMap { url -> URL? in
      guard !Task.isCancelled, url.isFileURL,
            let values = try? url.resourceValues(forKeys: Set(keys)),
            values.isDirectory == true, values.isPackage != true else { return nil }
      let normalized = url.standardizedFileURL
      return seen.insert(normalized.path).inserted ? normalized : nil
    }
    return (
      children.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending },
      scopes
    )
  }
}

actor ApplicationIndex {
  private var cachedApplications: [URL] = []
  private var indexedScopes = Set<URL>()
  private var indexedAt: Date = .distantPast
  private let lifetime: TimeInterval = 60

  func invalidate() {
    cachedApplications = []
    indexedScopes = []
    indexedAt = .distantPast
  }

  func applications(in scopes: [URL]) -> [URL] {
    guard !Task.isCancelled else { return [] }
    let normalizedScopes = Set(scopes.map(\.standardizedFileURL))
    if normalizedScopes != indexedScopes || Date().timeIntervalSince(indexedAt) >= lifetime {
      let applications = index(scopes: scopes)
      guard !Task.isCancelled else { return [] }
      cachedApplications = applications
      indexedScopes = normalizedScopes
      indexedAt = Date()
    }
    return cachedApplications
  }

  private func index(scopes: [URL]) -> [URL] {
    var urls = Set<URL>()
    let keys: [URLResourceKey] = [.isDirectoryKey, .isApplicationKey]

    for scope in scopes {
      guard let enumerator = FileManager.default.enumerator(
        at: scope,
        includingPropertiesForKeys: keys,
        options: [.skipsHiddenFiles, .skipsPackageDescendants]
      ) else { continue }

      for case let url as URL in enumerator {
        guard !Task.isCancelled else { return [] }
        guard url.pathExtension.caseInsensitiveCompare("app") == .orderedSame else { continue }
        urls.insert(url.standardizedFileURL)
      }
    }
    return Array(urls)
  }
}

final class MetadataSearch: NSObject {
  private var query: NSMetadataQuery?
  private var observer: NSObjectProtocol?
  private let makeQuery: () -> NSMetadataQuery

  var isRunning: Bool { query != nil }

  init(makeQuery: @escaping () -> NSMetadataQuery = { NSMetadataQuery() }) {
    self.makeQuery = makeQuery
    super.init()
  }

  func search(query text: String, scopes: [URL], completion: @escaping ([URL]) -> Void) {
    stop()

    let metadataQuery = makeQuery()
    metadataQuery.searchScopes = scopes
    metadataQuery.predicate = NSPredicate(
      format: "%K CONTAINS[cd] %@ OR ANY %K CONTAINS[cd] %@",
      NSMetadataItemFSNameKey,
      text,
      "kMDItemUserTags",
      text
    )
    metadataQuery.notificationBatchingInterval = 0.05

    observer = NotificationCenter.default.addObserver(
      forName: .NSMetadataQueryDidFinishGathering,
      object: metadataQuery,
      queue: .main
    ) { [weak self] _ in
      guard let self, self.query === metadataQuery else { return }
      metadataQuery.disableUpdates()
      metadataQuery.stop()

      // Spotlight frequently returns files inside matching application bundles before
      // returning the bundle itself. Collect enough candidates so those internal files
      // can be filtered without accidentally hiding the application result.
      let urls = (0..<min(metadataQuery.resultCount, 200)).compactMap { index -> URL? in
        guard let item = metadataQuery.result(at: index) as? NSMetadataItem,
              let path = item.value(forAttribute: NSMetadataItemPathKey) as? String else {
          return nil
        }
        return URL(fileURLWithPath: path)
      }

      self.stop()
      completion(urls)
    }

    query = metadataQuery
    if !metadataQuery.start() { stop() }
  }

  func stop() {
    if let observer {
      NotificationCenter.default.removeObserver(observer)
      self.observer = nil
    }
    query?.stop()
    query = nil
  }

  deinit {
    stop()
  }
}

struct QuickUtilityParser {
  static func localResults(for query: String) -> [QuickSearchResult] {
    var results: [QuickSearchResult] = []

    if let value = ExpressionParser.evaluate(query) {
      results.append(result(value: value, subtitleKey: "quick_result_calculator"))
    }

    if let conversion = UnitConverter.convert(query) {
      results.append(result(value: conversion.value, subtitle: conversion.subtitle))
    }

    if let dateResult = DateUtility.result(for: query) {
      results.append(dateResult)
    }

    if let textResult = TextUtility.result(for: query) {
      results.append(textResult)
    }

    results.append(contentsOf: ColorUtility.results(for: query))

    if let specialResult = SpecialUtility.result(for: query) {
      results.append(specialResult)
    }

    return results
  }

  static func isUtilityQuery(_ query: String) -> Bool {
    !localResults(for: query).isEmpty || currencyQuery(query) != nil
  }

  static func currencyQuery(_ query: String) -> CurrencyQuery? {
    let pattern = #"^\s*([+-]?[\d\.,]+)\s*([A-Za-z]{3})(?:\s*(?:to|in|→)\s*([A-Za-z]{3}))?\s*$"#
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let match = regex.firstMatch(in: query, range: NSRange(query.startIndex..., in: query)),
          let amountRange = Range(match.range(at: 1), in: query),
          let fromRange = Range(match.range(at: 2), in: query),
          let amount = parseLocalizedNumber(String(query[amountRange])) else {
      return nil
    }

    let to: String
    if let toRange = Range(match.range(at: 3), in: query) {
      to = String(query[toRange]).uppercased()
    } else {
      to = Defaults[.defaultCurrency].uppercased()
    }

    return CurrencyQuery(
      amount: amount,
      from: String(query[fromRange]).uppercased(),
      to: to
    )
  }

  private static func parseLocalizedNumber(_ value: String) -> Double? {
    let locale = Locale.current
    let decimalSeparator = locale.decimalSeparator ?? "."
    let groupingSeparator = locale.groupingSeparator ?? ","
    let normalized = value
      .replacingOccurrences(of: groupingSeparator, with: "")
      .replacingOccurrences(of: decimalSeparator, with: ".")
    return Double(normalized)
  }

  private static func result(value: Double, subtitleKey: String) -> QuickSearchResult {
    result(value: value, subtitle: NSLocalizedString(subtitleKey, comment: ""), iconName: "function")
  }

  private static func result(value: Double, subtitle: String) -> QuickSearchResult {
    result(value: value, subtitle: subtitle, iconName: "arrow.left.arrow.right")
  }

  private static func result(value: Double, subtitle: String, iconName: String) -> QuickSearchResult {
    let formatted = format(value)
    return QuickSearchResult(
      category: .calculation,
      title: formatted,
      subtitle: subtitle,
      icon: NSImage(systemSymbolName: iconName, accessibilityDescription: nil),
      action: .copy(formatted)
    )
  }

  static func format(_ value: Double) -> String {
    QuickNumberFormatter.format(value)
  }

  static func copyResult(
    title: String,
    subtitle: String,
    iconName: String
  ) -> QuickSearchResult {
    QuickSearchResult(
      category: .calculation,
      title: title,
      subtitle: subtitle,
      icon: NSImage(systemSymbolName: iconName, accessibilityDescription: nil),
      action: .copy(title)
    )
  }
}

struct CurrencyQuery: Sendable {
  let amount: Double
  let from: String
  let to: String
}

private struct UnitConverter {
  private struct Unit {
    let category: String
    let toBase: (Double) -> Double
    let fromBase: (Double) -> Double
  }

  static func convert(_ query: String) -> (value: Double, subtitle: String)? {
    let pattern = #"^\s*([+-]?(?:\d+(?:[\.,]\d*)?|[\.,]\d+))\s*([A-Za-z°0-9/]+)\s*(?:to|in|→)\s*([A-Za-z°0-9/]+)\s*$"#
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let match = regex.firstMatch(in: query, range: NSRange(query.startIndex..., in: query)),
          let amountRange = Range(match.range(at: 1), in: query),
          let fromRange = Range(match.range(at: 2), in: query),
          let toRange = Range(match.range(at: 3), in: query),
          let amount = Double(query[amountRange].replacingOccurrences(of: ",", with: ".")),
          let from = unit(String(query[fromRange]).lowercased()),
          let to = unit(String(query[toRange]).lowercased()),
          from.category == to.category else {
      return nil
    }

    let value = to.fromBase(from.toBase(amount))
    return (
      value,
      "\(QuickUtilityParser.format(amount)) \(query[fromRange]) = \(QuickUtilityParser.format(value)) \(query[toRange])"
    )
  }

  private static func unit(_ name: String) -> Unit? {
    switch name {
    case "mm": return Unit(category: "length", toBase: { $0 / 1_000 }, fromBase: { $0 * 1_000 })
    case "cm": return Unit(category: "length", toBase: { $0 / 100 }, fromBase: { $0 * 100 })
    case "m", "meter", "meters": return Unit(category: "length", toBase: { $0 }, fromBase: { $0 })
    case "km": return Unit(category: "length", toBase: { $0 * 1_000 }, fromBase: { $0 / 1_000 })
    case "in", "inch", "inches": return Unit(category: "length", toBase: { $0 * 0.0254 }, fromBase: { $0 / 0.0254 })
    case "ft", "foot", "feet": return Unit(category: "length", toBase: { $0 * 0.3048 }, fromBase: { $0 / 0.3048 })
    case "yd", "yard", "yards": return Unit(category: "length", toBase: { $0 * 0.9144 }, fromBase: { $0 / 0.9144 })
    case "mi", "mile", "miles": return Unit(category: "length", toBase: { $0 * 1_609.344 }, fromBase: { $0 / 1_609.344 })
    case "mg": return Unit(category: "mass", toBase: { $0 / 1_000_000 }, fromBase: { $0 * 1_000_000 })
    case "g", "gram", "grams": return Unit(category: "mass", toBase: { $0 / 1_000 }, fromBase: { $0 * 1_000 })
    case "kg", "kilogram", "kilograms": return Unit(category: "mass", toBase: { $0 }, fromBase: { $0 })
    case "lb", "lbs", "pound", "pounds": return Unit(category: "mass", toBase: { $0 * 0.45359237 }, fromBase: { $0 / 0.45359237 })
    case "oz", "ounce", "ounces": return Unit(category: "mass", toBase: { $0 * 0.0283495231 }, fromBase: { $0 / 0.0283495231 })
    case "ml": return Unit(category: "volume", toBase: { $0 / 1_000 }, fromBase: { $0 * 1_000 })
    case "l", "liter", "liters", "litre", "litres": return Unit(category: "volume", toBase: { $0 }, fromBase: { $0 })
    case "gal", "gallon", "gallons": return Unit(category: "volume", toBase: { $0 * 3.785411784 }, fromBase: { $0 / 3.785411784 })
    case "s", "sec", "second", "seconds": return Unit(category: "time", toBase: { $0 }, fromBase: { $0 })
    case "min", "minute", "minutes": return Unit(category: "time", toBase: { $0 * 60 }, fromBase: { $0 / 60 })
    case "h", "hr", "hour", "hours": return Unit(category: "time", toBase: { $0 * 3_600 }, fromBase: { $0 / 3_600 })
    case "d", "day", "days": return Unit(category: "time", toBase: { $0 * 86_400 }, fromBase: { $0 / 86_400 })
    case "bit", "bits": return Unit(category: "data", toBase: { $0 / 8 }, fromBase: { $0 * 8 })
    case "b", "byte", "bytes": return Unit(category: "data", toBase: { $0 }, fromBase: { $0 })
    case "kb", "kbyte", "kbytes": return Unit(category: "data", toBase: { $0 * 1_000 }, fromBase: { $0 / 1_000 })
    case "mb", "mbyte", "mbytes": return Unit(category: "data", toBase: { $0 * 1_000_000 }, fromBase: { $0 / 1_000_000 })
    case "gb", "gbyte", "gbytes": return Unit(category: "data", toBase: { $0 * 1_000_000_000 }, fromBase: { $0 / 1_000_000_000 })
    case "tb", "tbyte", "tbytes": return Unit(category: "data", toBase: { $0 * 1_000_000_000_000 }, fromBase: { $0 / 1_000_000_000_000 })
    case "kib": return Unit(category: "data", toBase: { $0 * 1_024 }, fromBase: { $0 / 1_024 })
    case "mib": return Unit(category: "data", toBase: { $0 * 1_048_576 }, fromBase: { $0 / 1_048_576 })
    case "gib": return Unit(category: "data", toBase: { $0 * 1_073_741_824 }, fromBase: { $0 / 1_073_741_824 })
    case "tib": return Unit(category: "data", toBase: { $0 * 1_099_511_627_776 }, fromBase: { $0 / 1_099_511_627_776 })
    case "mps", "m/s": return Unit(category: "speed", toBase: { $0 }, fromBase: { $0 })
    case "kmh", "km/h": return Unit(category: "speed", toBase: { $0 / 3.6 }, fromBase: { $0 * 3.6 })
    case "mph": return Unit(category: "speed", toBase: { $0 * 0.44704 }, fromBase: { $0 / 0.44704 })
    case "fps", "ft/s": return Unit(category: "speed", toBase: { $0 * 0.3048 }, fromBase: { $0 / 0.3048 })
    case "knot", "knots": return Unit(category: "speed", toBase: { $0 * 0.514444 }, fromBase: { $0 / 0.514444 })
    case "mm2": return Unit(category: "area", toBase: { $0 / 1_000_000 }, fromBase: { $0 * 1_000_000 })
    case "cm2": return Unit(category: "area", toBase: { $0 / 10_000 }, fromBase: { $0 * 10_000 })
    case "m2", "sqm": return Unit(category: "area", toBase: { $0 }, fromBase: { $0 })
    case "km2", "sqkm": return Unit(category: "area", toBase: { $0 * 1_000_000 }, fromBase: { $0 / 1_000_000 })
    case "ft2", "sqft": return Unit(category: "area", toBase: { $0 * 0.09290304 }, fromBase: { $0 / 0.09290304 })
    case "yd2", "sqyd": return Unit(category: "area", toBase: { $0 * 0.83612736 }, fromBase: { $0 / 0.83612736 })
    case "acre", "acres": return Unit(category: "area", toBase: { $0 * 4_046.8564224 }, fromBase: { $0 / 4_046.8564224 })
    case "ha", "hectare", "hectares": return Unit(category: "area", toBase: { $0 * 10_000 }, fromBase: { $0 / 10_000 })
    case "pa": return Unit(category: "pressure", toBase: { $0 }, fromBase: { $0 })
    case "kpa": return Unit(category: "pressure", toBase: { $0 * 1_000 }, fromBase: { $0 / 1_000 })
    case "mpa": return Unit(category: "pressure", toBase: { $0 * 1_000_000 }, fromBase: { $0 / 1_000_000 })
    case "bar": return Unit(category: "pressure", toBase: { $0 * 100_000 }, fromBase: { $0 / 100_000 })
    case "psi": return Unit(category: "pressure", toBase: { $0 * 6_894.757293 }, fromBase: { $0 / 6_894.757293 })
    case "atm": return Unit(category: "pressure", toBase: { $0 * 101_325 }, fromBase: { $0 / 101_325 })
    case "j", "joule", "joules": return Unit(category: "energy", toBase: { $0 }, fromBase: { $0 })
    case "kj", "kilojoule", "kilojoules": return Unit(category: "energy", toBase: { $0 * 1_000 }, fromBase: { $0 / 1_000 })
    case "mj", "megajoule", "megajoules": return Unit(category: "energy", toBase: { $0 * 1_000_000 }, fromBase: { $0 / 1_000_000 })
    case "wh": return Unit(category: "energy", toBase: { $0 * 3_600 }, fromBase: { $0 / 3_600 })
    case "kwh": return Unit(category: "energy", toBase: { $0 * 3_600_000 }, fromBase: { $0 / 3_600_000 })
    case "cal", "calorie", "calories": return Unit(category: "energy", toBase: { $0 * 4.184 }, fromBase: { $0 / 4.184 })
    case "kcal", "kilocalorie", "kilocalories": return Unit(category: "energy", toBase: { $0 * 4_184 }, fromBase: { $0 / 4_184 })
    case "c", "°c", "celsius": return Unit(category: "temperature", toBase: { $0 }, fromBase: { $0 })
    case "f", "°f", "fahrenheit": return Unit(category: "temperature", toBase: { ($0 - 32) * 5 / 9 }, fromBase: { $0 * 9 / 5 + 32 })
    case "k", "kelvin": return Unit(category: "temperature", toBase: { $0 - 273.15 }, fromBase: { $0 + 273.15 })
    default: return nil
    }
  }
}

private struct DateUtility {
  static func result(for query: String) -> QuickSearchResult? {
    let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let now = Date()
    let calendar = Calendar.current

    if normalized == "now" {
      let formatted = format(now)
      return dateResult(title: formatted, subtitle: "quick_result_date_time", value: formatted)
    }
    if normalized == "today" || normalized == "tomorrow" || normalized == "yesterday" {
      let offset = normalized == "tomorrow" ? 1 : normalized == "yesterday" ? -1 : 0
      guard let date = calendar.date(byAdding: .day, value: offset, to: now) else { return nil }
      return dateResult(title: format(date, dateStyle: .full, timeStyle: .none), subtitle: "quick_result_date", value: format(date, dateStyle: .medium, timeStyle: .none))
    }
    if normalized == "timestamp" || normalized == "unix now" {
      let timestamp = String(Int(now.timeIntervalSince1970))
      return QuickUtilityParser.copyResult(title: timestamp, subtitle: NSLocalizedString("quick_result_timestamp", comment: ""), iconName: "clock")
    }
    if normalized.hasPrefix("unix "),
       let timestamp = Int64(normalized.replacingOccurrences(of: "unix ", with: "")) {
      let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
      let formatted = format(date)
      return dateResult(title: formatted, subtitle: "quick_result_unix", value: formatted)
    }
    if normalized.hasPrefix("date "), let date = parseISODate(normalized) {
      return dateResult(title: format(date, dateStyle: .full, timeStyle: .none), subtitle: "quick_result_date", value: format(date, dateStyle: .medium, timeStyle: .none))
    }
    if normalized.hasPrefix("between "), let range = dateRange(normalized) {
      let days = abs(calendar.dateComponents([.day], from: range.0, to: range.1).day ?? 0)
      let formatter = DateComponentsFormatter()
      formatter.allowedUnits = [.day]
      formatter.unitsStyle = .full
      formatter.maximumUnitCount = 1
      var formatterCalendar = calendar
      formatterCalendar.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? Locale.current.identifier)
      formatter.calendar = formatterCalendar
      let duration = formatter.string(from: TimeInterval(days) * 86_400) ?? String(days)
      return QuickUtilityParser.copyResult(title: duration, subtitle: NSLocalizedString("quick_result_date_difference", comment: ""), iconName: "calendar.badge.clock")
    }
    if let relativeDate = relativeDate(from: normalized, now: now, calendar: calendar) {
      return dateResult(title: format(relativeDate, dateStyle: .full, timeStyle: .none), subtitle: "quick_result_relative_date", value: format(relativeDate, dateStyle: .medium, timeStyle: .short))
    }

    return nil
  }

  private static func relativeDate(from query: String, now: Date, calendar: Calendar) -> Date? {
    let components = query.split(separator: " ").map(String.init)
    guard components.count >= 3 else { return nil }

    let numberIndex = components.first == "in" ? 1 : 0
    guard components.count > numberIndex + 1,
          let number = Int(components[numberIndex]) else { return nil }

    let unit = components[numberIndex + 1].trimmingCharacters(in: CharacterSet(charactersIn: "s"))
    let calendarComponent: Calendar.Component
    switch unit {
    case "second": calendarComponent = .second
    case "minute": calendarComponent = .minute
    case "hour": calendarComponent = .hour
    case "day": calendarComponent = .day
    case "week": calendarComponent = .weekOfYear
    case "month": calendarComponent = .month
    case "year": calendarComponent = .year
    default: return nil
    }

    let isAgo = components.contains("ago")
    let value = isAgo ? -abs(number) : number
    return calendar.date(byAdding: calendarComponent, value: value, to: now)
  }

  private static func dateRange(_ query: String) -> (Date, Date)? {
    let values = String(query.dropFirst("between ".count)).components(separatedBy: " and ")
    guard values.count == 2,
          let first = parseISODate(values[0]),
          let second = parseISODate(values[1]) else { return nil }
    return (first, second)
  }

  private static func parseISODate(_ query: String) -> Date? {
    let value = query.hasPrefix("date ") ? String(query.dropFirst("date ".count)) : query
    return LocalISODate.parse(value)
  }

  private static func dateResult(title: String, subtitle: String, value: String) -> QuickSearchResult {
    QuickUtilityParser.copyResult(
      title: title,
      subtitle: NSLocalizedString(subtitle, comment: "") + " • " + value,
      iconName: "calendar"
    )
  }

  private static func format(_ date: Date, dateStyle: DateFormatter.Style = .medium, timeStyle: DateFormatter.Style = .short) -> String {
    DateFormatter.localizedString(from: date, dateStyle: dateStyle, timeStyle: timeStyle)
  }
}

private struct TextUtility {
  static func result(for query: String) -> QuickSearchResult? {
    let commands: [(String, String)] = [
      ("uppercase:", "uppercase"), ("upper:", "uppercase"),
      ("lowercase:", "lowercase"), ("lower:", "lowercase"),
      ("titlecase:", "titlecase"), ("title:", "titlecase"),
      ("trim:", "trim"), ("dedupe:", "dedupe"),
      ("length:", "length"), ("base64 encode:", "base64Encode"),
      ("base64 decode:", "base64Decode"), ("url encode:", "urlEncode"),
      ("url decode:", "urlDecode"), ("json format:", "jsonFormat")
    ]
    let lowercased = query.lowercased()
    guard let command = commands.first(where: { lowercased.hasPrefix($0.0) }) else { return nil }
    let source = String(query.dropFirst(command.0.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !source.isEmpty else { return nil }

    let output: String
    switch command.1 {
    case "uppercase": output = source.uppercased()
    case "lowercase": output = source.lowercased()
    case "titlecase": output = source.capitalized
    case "trim": output = source.trimmingCharacters(in: .whitespacesAndNewlines)
    case "dedupe":
      var seen = Set<String>()
      output = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { seen.insert($0).inserted }.joined(separator: "\n")
    case "length":
      output = String(source.count)
    case "base64Encode":
      output = Data(source.utf8).base64EncodedString()
    case "base64Decode":
      guard let data = Data(base64Encoded: source), let decoded = String(data: data, encoding: .utf8) else { return nil }
      output = decoded
    case "urlEncode":
      guard let encoded = source.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
      output = encoded
    case "urlDecode":
      guard let decoded = source.removingPercentEncoding else { return nil }
      output = decoded
    case "jsonFormat":
      guard let data = source.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data),
            let prettyData = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
            let pretty = String(data: prettyData, encoding: .utf8) else { return nil }
      output = pretty
    default: return nil
    }

    let subtitle = NSLocalizedString("quick_result_text_\(command.1)", comment: "")
    return QuickUtilityParser.copyResult(title: output, subtitle: subtitle, iconName: "textformat")
  }
}

private struct SpecialUtility {
  static func result(for query: String) -> QuickSearchResult? {
    let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if normalized.lowercased() == "uuid" || normalized.lowercased() == "uuid v4" {
      return QuickUtilityParser.copyResult(title: UUID().uuidString, subtitle: "UUID v4", iconName: "rectangle.on.rectangle")
    }
    if let length = passwordLength(normalized), let password = password(length: length) {
      return QuickUtilityParser.copyResult(title: password, subtitle: NSLocalizedString("quick_result_password", comment: ""), iconName: "key")
    }
    if let hash = hashResult(normalized) {
      return QuickUtilityParser.copyResult(title: hash.value, subtitle: hash.subtitle, iconName: "number")
    }
    return nil
  }

  private static func passwordLength(_ query: String) -> Int? {
    let pattern = #"^(?:password|pass)(?:\s+(\d{1,3}))?$"#
    guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
          let match = regex.firstMatch(in: query, range: NSRange(query.startIndex..., in: query)) else { return nil }
    if let range = Range(match.range(at: 1), in: query), let length = Int(query[range]) {
      return (4...128).contains(length) ? length : nil
    }
    return 20
  }

  private static func password(length: Int) -> String? {
    let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!@#$%^&*_-+=")
    let alphabetCount = UInt64(alphabet.count)
    let limit = UInt64.max - (UInt64.max % alphabetCount)
    var generator = SystemRandomNumberGenerator()
    var output = ""
    while output.count < length {
      let value = generator.next()
      if value < limit {
        output.append(alphabet[Int(value % alphabetCount)])
      }
    }
    return output
  }

  private static func hashResult(_ query: String) -> (value: String, subtitle: String)? {
    let pattern = #"^(?:hash\s+)?(md5|sha1|sha256)\s*(?::|\s)\s*(.+)$"#
    guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
          let match = regex.firstMatch(in: query, range: NSRange(query.startIndex..., in: query)),
          let algorithmRange = Range(match.range(at: 1), in: query),
          let sourceRange = Range(match.range(at: 2), in: query) else { return nil }
    let algorithm = String(query[algorithmRange]).lowercased()
    let data = Data(query[sourceRange].utf8)
    let digest: [UInt8]
    switch algorithm {
    case "md5": digest = Array(Insecure.MD5.hash(data: data))
    case "sha1": digest = Array(Insecure.SHA1.hash(data: data))
    case "sha256": digest = Array(SHA256.hash(data: data))
    default: return nil
    }
    let value = digest.map { String(format: "%02x", $0) }.joined()
    return (value, "\(algorithm.uppercased()) · " + NSLocalizedString("quick_result_hash", comment: ""))
  }
}

final class ExpressionParser {
  private var characters: [Character]
  private var index = 0

  private init(_ expression: String) {
    characters = Array(expression.replacingOccurrences(of: ",", with: "."))
  }

  static func evaluate(_ expression: String) -> Double? {
    let normalized = expression
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: ",", with: ".")
    let allowedCharacters = CharacterSet.alphanumerics.union(
      CharacterSet(charactersIn: ".+-*/%^()_ \t")
    )
    guard !normalized.isEmpty,
          normalized.count <= 100,
          normalized.unicodeScalars.allSatisfy({ allowedCharacters.contains($0) }) else {
      return nil
    }

    let parser = ExpressionParser(normalized)
    guard let value = parser.parseExpression(), parser.isAtEnd, value.isFinite else {
      return nil
    }
    return value
  }

  private var isAtEnd: Bool {
    skipWhitespace()
    return index == characters.count
  }

  private func parseExpression() -> Double? {
    guard var value = parseTerm() else { return nil }
    while true {
      skipWhitespace()
      if consume("+") {
        guard let rhs = parseTerm() else { return nil }
        value += rhs
      } else if consume("-") {
        guard let rhs = parseTerm() else { return nil }
        value -= rhs
      } else {
        return value
      }
    }
  }

  private func parseTerm() -> Double? {
    guard var value = parseFactor() else { return nil }
    while true {
      skipWhitespace()
      if consume("*") {
        guard let rhs = parseFactor() else { return nil }
        value *= rhs
      } else if consume("/") {
        guard let rhs = parseFactor(), rhs != 0 else { return nil }
        value /= rhs
      } else {
        return value
      }
    }
  }

  private func parsePower() -> Double? {
    guard var value = parsePrimary() else { return nil }
    skipWhitespace()
    if consume("%") { value /= 100 }
    skipWhitespace()
    if consume("^") {
      guard let rhs = parseFactor() else { return nil }
      value = pow(value, rhs)
    }
    return value
  }

  private func parseFactor() -> Double? {
    skipWhitespace()
    if consume("+") { return parseFactor() }
    if consume("-") { return parseFactor().map(-) }

    return parsePower()
  }

  private func parsePrimary() -> Double? {
    skipWhitespace()
    if consume("(") {
      guard let value = parseExpression(), consume(")") else { return nil }
      return value
    }

    if let identifier = parseIdentifier() {
      skipWhitespace()
      if consume("(") {
        guard let argument = parseExpression(), consume(")") else { return nil }
        return apply(identifier, to: argument)
      }
      return constant(identifier)
    }

    let start = index
    while index < characters.count,
          characters[index].isNumber || characters[index] == "." {
      index += 1
    }
    guard start != index else { return nil }
    return Double(String(characters[start..<index]))
  }

  private func parseIdentifier() -> String? {
    guard index < characters.count,
          characters[index].isLetter || characters[index] == "_" else {
      return nil
    }

    let start = index
    index += 1
    while index < characters.count,
          characters[index].isLetter || characters[index].isNumber || characters[index] == "_" {
      index += 1
    }
    return String(characters[start..<index]).lowercased()
  }

  private func constant(_ name: String) -> Double? {
    switch name {
    case "pi": return Double.pi
    case "e": return exp(1)
    case "tau": return Double.pi * 2
    default: return nil
    }
  }

  private func apply(_ name: String, to argument: Double) -> Double? {
    let value: Double
    switch name {
    case "abs": value = abs(argument)
    case "ceil": value = ceil(argument)
    case "cbrt": value = argument < 0 ? -pow(-argument, 1 / 3) : pow(argument, 1 / 3)
    case "cos": value = cos(argument)
    case "cosh": value = cosh(argument)
    case "deg", "degrees": value = argument * 180 / Double.pi
    case "exp": value = exp(argument)
    case "floor": value = floor(argument)
    case "ln":
      guard argument > 0 else { return nil }
      value = log(argument)
    case "log", "log10":
      guard argument > 0 else { return nil }
      value = log10(argument)
    case "log2":
      guard argument > 0 else { return nil }
      value = log2(argument)
    case "rad", "radians": value = argument * Double.pi / 180
    case "round": value = argument.rounded()
    case "sign": value = argument == 0 ? 0 : (argument < 0 ? -1 : 1)
    case "sin": value = sin(argument)
    case "sinh": value = sinh(argument)
    case "sqrt":
      guard argument >= 0 else { return nil }
      value = sqrt(argument)
    case "tan": value = tan(argument)
    case "tanh": value = tanh(argument)
    case "asin":
      guard (-1...1).contains(argument) else { return nil }
      value = asin(argument)
    case "acos":
      guard (-1...1).contains(argument) else { return nil }
      value = acos(argument)
    case "atan": value = atan(argument)
    case "fact", "factorial":
      guard argument >= 0, argument <= 170, argument.rounded() == argument else { return nil }
      value = argument == 0
        ? 1
        : (1...Int(argument)).reduce(1.0) { result, factor in result * Double(factor) }
    default: return nil
    }

    return value.isFinite ? value : nil
  }

  private func consume(_ character: Character) -> Bool {
    guard index < characters.count, characters[index] == character else { return false }
    index += 1
    return true
  }

  private func skipWhitespace() {
    while index < characters.count && characters[index].isWhitespace {
      index += 1
    }
  }
}

private struct CurrencyConversion: Sendable {
  let value: Double
  let amount: Double
  let from: String
  let to: String
}

private actor CurrencyRateService {
  static let shared = CurrencyRateService()

  private let cacheKey = "quickSearch.currencyRates"
  private var rates: [String: Double] = ["EUR": 1]
  private var fetchedAt: Date?

  init() {
    guard let cached = Defaults.Keys.preferencesSuite.decodeJSON(CachedRates.self, forKey: cacheKey) else {
      return
    }

    rates = cached.rates
    fetchedAt = cached.fetchedAt
  }

  func convert(_ query: CurrencyQuery) async throws -> CurrencyConversion {
    if fetchedAt.map({ Date().timeIntervalSince($0) > 21_600 }) ?? true {
      try await refresh()
    }

    guard let fromRate = rates[query.from], let toRate = rates[query.to] else {
      throw CurrencyError.unsupportedCurrency
    }

    let value = query.amount / fromRate * toRate
    return CurrencyConversion(value: value, amount: query.amount, from: query.from, to: query.to)
  }

  private func refresh() async throws {
    let url = URL(string: "https://api.frankfurter.dev/v1/latest?base=EUR")!
    let (data, response) = try await URLSession.shared.data(from: url)
    guard let httpResponse = response as? HTTPURLResponse,
          (200..<300).contains(httpResponse.statusCode) else {
      throw CurrencyError.invalidResponse
    }

    let decoded = try JSONDecoder().decode(RatesResponse.self, from: data)
    rates = ["EUR": 1].merging(decoded.rates) { _, new in new }
    let timestamp = Date()
    fetchedAt = timestamp
    Defaults.Keys.preferencesSuite.setJSON(CachedRates(rates: rates, fetchedAt: timestamp), forKey: cacheKey)
  }
}

private struct RatesResponse: Decodable {
  let rates: [String: Double]
}

private struct CachedRates: Codable {
  let rates: [String: Double]
  let fetchedAt: Date
}

private enum CurrencyError: Error {
  case invalidResponse
  case unsupportedCurrency
}
