import Foundation
import Defaults
import Observation

struct UnicodeCharacter: Codable, Hashable, Identifiable, Sendable {
  let value: String
  let name: String
  let codepoints: String
  let group: String?
  let subgroup: String?
  let baseName: String?
  let keywords: [String]
  let popularity: Int
  let hasVariants: Bool

  var id: String { codepoints }

  enum CodingKeys: String, CodingKey {
    case value = "v"
    case name = "n"
    case codepoints = "c"
    case group = "g"
    case subgroup = "s"
    case baseName = "b"
    case keywords
    case popularity
    case hasVariants
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    value = try container.decode(String.self, forKey: .value)
    name = try container.decode(String.self, forKey: .name)
    codepoints = try container.decode(String.self, forKey: .codepoints)
    group = try container.decodeIfPresent(String.self, forKey: .group)
    subgroup = try container.decodeIfPresent(String.self, forKey: .subgroup)
    baseName = try container.decodeIfPresent(String.self, forKey: .baseName)
    keywords = try container.decodeIfPresent([String].self, forKey: .keywords) ?? []
    popularity = try container.decodeIfPresent(Int.self, forKey: .popularity) ?? 0
    hasVariants = try container.decodeIfPresent(Bool.self, forKey: .hasVariants) ?? false
  }

  init(
    value: String, name: String, codepoints: String, group: String? = nil, subgroup: String? = nil,
    baseName: String? = nil, keywords: [String] = [], popularity: Int = 0, hasVariants: Bool = false
  ) {
    self.value = value
    self.name = name
    self.codepoints = codepoints
    self.group = group
    self.subgroup = subgroup
    self.baseName = baseName
    self.keywords = keywords
    self.popularity = popularity
    self.hasVariants = hasVariants
  }
}

@MainActor
@Observable
final class UnicodeCatalog {
  private static var retainedCatalog: UnicodeCatalog?
  static var shared: UnicodeCatalog {
    if let retainedCatalog { return retainedCatalog }
    let catalog = UnicodeCatalog()
    retainedCatalog = catalog
    return catalog
  }

  // Only release ownership when the popup is closed. Outstanding requests keep
  // their own catalog alive; the next presentation reads favorites from defaults.
  static func releaseIdleCatalog() {
    retainedCatalog = nil
  }

  private(set) var favorites: [String] = []
  private(set) var recents: [String] = []
  private(set) var favoriteItems: [UnicodeCharacter] = []
  private(set) var recentItems: [UnicodeCharacter] = []
  private(set) var count = 0
  private(set) var skinTone: EmojiSkinTone

  private let favoritesKey = "unicodeCatalog.favorites"
  private let recentsKey = "unicodeCatalog.recents"
  private(set) var loadFailed = false
  @ObservationIgnored private var loaded = false
  @ObservationIgnored private let database: UnicodeDatabase
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let skinToneKey: Defaults.Key<EmojiSkinTone>
  @ObservationIgnored private var skinToneObservation: Defaults.Observation?
  @ObservationIgnored private var skinToneIndex: EmojiSkinToneIndex?
  // Keep hidden variants so removing a group's representative can reveal the
  // next stored favorite or recent without reopening the database.
  @ObservationIgnored private var favoriteCharacters: [UnicodeCharacter] = []
  @ObservationIgnored private var recentCharacters: [UnicodeCharacter] = []

  init(catalogURL: URL? = Bundle.main.url(
    forResource: "UnicodeCatalog", withExtension: "sqlite", subdirectory: "Unicode"
  ), defaults: UserDefaults = Defaults.Keys.preferencesSuite) {
    database = UnicodeDatabase(url: catalogURL)
    self.defaults = defaults
    skinToneKey = Defaults.Key(EmojiSkinTone.preferenceKey, default: .standard, suite: defaults)
    skinTone = Defaults[skinToneKey]
    favorites = defaults.stringArray(forKey: favoritesKey) ?? []
    recents = defaults.stringArray(forKey: recentsKey) ?? []
    skinToneObservation = Defaults.observe(skinToneKey) { [weak self] _ in
      Task { @MainActor [weak self] in self?.refreshSkinTone() }
    }
  }

  deinit { skinToneObservation?.invalidate() }

  func refreshSkinTone() {
    let value = Defaults[skinToneKey]
    guard skinTone != value else { return }
    skinTone = value
    favoriteItems = combinedItems(favoriteCharacters)
    recentItems = combinedItems(recentCharacters)
  }

  func applyingSkinTone(to item: UnicodeCharacter) -> UnicodeCharacter {
    skinToneIndex?.applying(skinTone, to: item) ?? item
  }

  private func prepareSkinToneIndex() async throws {
    refreshSkinTone()
    guard skinToneIndex == nil else { return }
    skinToneIndex = try await database.emojiSkinToneIndex()
  }

  func load() async {
    guard !loaded else { return }
    do {
      try await prepareSkinToneIndex()
      let total = try await database.count()
      let favoritesSnapshot = favorites
      let recentsSnapshot = recents
      let pinned = try await database.storedItems(for: favoritesSnapshot, skinTone: skinTone)
      let recent = try await database.storedItems(for: recentsSnapshot, skinTone: skinTone)
      try Task.checkCancellation()
      count = total
      if favorites == favoritesSnapshot {
        favoriteCharacters = pinned
        favoriteItems = combinedItems(pinned)
      }
      if recents == recentsSnapshot {
        recentCharacters = recent
        recentItems = combinedItems(recent)
      }
      loaded = true
      loadFailed = false
    } catch is CancellationError {
      return
    } catch {
      loadFailed = true
    }
  }

  func retryLoad() async {
    guard loadFailed else { return }
    loadFailed = false
    await load()
  }

  func search(_ query: String, limit: Int = 80) async -> [UnicodeCharacter] {
    do {
      // Quick Search can be the first consumer after an idle purge. Restore
      // stored variants before handling favorite and recent actions.
      if !loaded && (!favorites.isEmpty || !recents.isEmpty) { await load() }
      try Task.checkCancellation()
      try await prepareSkinToneIndex()
      let items = try await database.groupedPage(
        query: query, offset: 0, limit: limit, supportedOnly: true, skinTone: skinTone
      )
      return await preferredVariants(in: items)
    } catch is CancellationError {
      return []
    } catch {
      loadFailed = true
      return []
    }
  }

  func page(
    query: String? = nil, offset: Int, limit: Int, supportedOnly: Bool = false,
    groupVariants: Bool = false
  ) async throws -> [UnicodeCharacter] {
    if groupVariants { try await prepareSkinToneIndex() }
    let items = if groupVariants {
      try await database.groupedPage(
        query: query, offset: offset, limit: limit, supportedOnly: supportedOnly, skinTone: skinTone
      )
    } else {
      try await database.page(query: query, offset: offset, limit: limit, supportedOnly: supportedOnly)
    }
    guard groupVariants, !items.isEmpty else { return items }
    return await preferredVariants(in: items)
  }

  func resultCount(
    query: String?, supportedOnly: Bool = false, groupVariants: Bool = false
  ) async throws -> Int {
    if groupVariants {
      return try await database.groupedCount(query: query, supportedOnly: supportedOnly, skinTone: skinTone)
    }
    return try await database.count(query: query, supportedOnly: supportedOnly)
  }

  func initialPickerPage(query: String?, limit: Int) async throws -> (count: Int, items: [UnicodeCharacter]) {
    try await prepareSkinToneIndex()
    let page = try await database.groupedPageWithCount(query: query, limit: limit, skinTone: skinTone)
    return (page.count, await preferredVariants(in: page.items))
  }

  func variants(of item: UnicodeCharacter) async -> [UnicodeCharacter] {
    guard item.hasVariants else { return [] }
    do {
      var variants: [UnicodeCharacter] = []
      if let baseName = item.baseName {
        variants += try await database.variants(baseName: baseName, supportedOnly: true)
      }
      variants += try await database.presentationVariants(value: item.value, supportedOnly: true)
      var seen = Set<String>()
      return variants.map { applyingSkinTone(to: $0) }.filter { seen.insert($0.value).inserted }
    } catch {
      return []
    }
  }

  func releaseMemory() async { await database.releaseMemory() }

  func isFavorite(_ item: UnicodeCharacter) -> Bool {
    !representedValues(of: item, in: favoriteCharacters).isEmpty || favorites.contains(item.value)
  }

  func toggleFavorite(_ item: UnicodeCharacter) {
    refreshSkinTone()
    let item = applyingSkinTone(to: item)
    let represented = representedValues(of: item, in: favoriteCharacters).union([item.value])
    if favorites.contains(where: { represented.contains($0) }) {
      favorites.removeAll { represented.contains($0) }
      favoriteCharacters.removeAll { represented.contains($0.value) }
    } else {
      favorites.insert(item.value, at: 0)
      favoriteCharacters.insert(item, at: 0)
    }
    favoriteItems = combinedItems(favoriteCharacters)
    defaults.set(favorites, forKey: favoritesKey)
  }

  func record(_ item: UnicodeCharacter) {
    refreshSkinTone()
    let item = applyingSkinTone(to: item)
    let represented = representedValues(of: item, in: recentCharacters).union([item.value])
    recents.removeAll { represented.contains($0) }
    recents.insert(item.value, at: 0)
    recents = Array(recents.prefix(30))
    recentCharacters = [item] + recentCharacters.filter { $0.value != item.value && recents.contains($0.value) }
    recentItems = combinedItems(recentCharacters)
    defaults.set(recents, forKey: recentsKey)
  }

  func removeRecent(_ item: UnicodeCharacter) {
    refreshSkinTone()
    let represented = representedValues(of: item, in: recentCharacters).union([item.value])
    let previousCount = recents.count
    recents.removeAll { represented.contains($0) }
    guard recents.count != previousCount else { return }
    recentCharacters.removeAll { represented.contains($0.value) }
    recentItems = combinedItems(recentCharacters)
    defaults.set(recents, forKey: recentsKey)
  }

  private func preferredVariants(in items: [UnicodeCharacter]) async -> [UnicodeCharacter] {
    let items = items.map { applyingSkinTone(to: $0) }
    guard !items.isEmpty, !recents.isEmpty else { return items }
    let preferred = ((try? await database.storedItems(for: recents, skinTone: skinTone)) ?? [])
      .map { applyingSkinTone(to: $0) }
    let byBaseName = Dictionary(
      preferred.compactMap { item -> (String, UnicodeCharacter)? in
        guard item.hasVariants, let baseName = item.baseName else { return nil }
        return (baseName, item)
      }, uniquingKeysWith: { first, _ in first }
    )
    let byPresentationValue = Dictionary(
      preferred.map { (presentationValue($0.value), $0) },
      uniquingKeysWith: { first, _ in first }
    )
    return items.map { item in
      if let baseName = item.baseName, item.hasVariants, let preferred = byBaseName[baseName] {
        return preferred
      }
      return byPresentationValue[presentationValue(item.value)] ?? item
    }
  }

  private func combinedItems(_ items: [UnicodeCharacter]) -> [UnicodeCharacter] {
    var variantGroups = Set<String>()
    return items.map { applyingSkinTone(to: $0) }.filter { item in
      var keys = ["presentation:\(presentationValue(item.value))"]
      if item.hasVariants, let baseName = item.baseName {
        keys.append("base:\(baseName)")
      }
      guard keys.allSatisfy({ !variantGroups.contains($0) }) else { return false }
      variantGroups.formUnion(keys)
      return true
    }
  }

  private func representedValues(of item: UnicodeCharacter, in stored: [UnicodeCharacter]) -> Set<String> {
    let value = applyingSkinTone(to: item).value
    return Set(stored.filter { applyingSkinTone(to: $0).value == value }.map(\.value))
  }

  private func presentationValue(_ value: String) -> String {
    guard value.unicodeScalars.count > 1 else { return value }
    return value.replacingOccurrences(of: "\u{FE0E}", with: "")
      .replacingOccurrences(of: "\u{FE0F}", with: "")
  }

}
