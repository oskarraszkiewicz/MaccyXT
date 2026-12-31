import AppKit
import Defaults
import XCTest
@testable import Maccy

final class EmojiSkinToneTests: XCTestCase {
  func testSixChoicesPersistAndInvalidPreferencesUseNeutralDefault() throws {
    let defaults = try isolatedDefaults()
    let key = Defaults.Key<EmojiSkinTone>(EmojiSkinTone.preferenceKey, default: .standard, suite: defaults)
    XCTAssertEqual(EmojiSkinTone.allCases.count, 6)
    XCTAssertEqual(Set(EmojiSkinTone.allCases.map(\.preview)).count, 6)
    XCTAssertEqual(Defaults[key], .standard)
    for tone in EmojiSkinTone.allCases {
      Defaults[key] = tone
      let reopened = Defaults.Key<EmojiSkinTone>(EmojiSkinTone.preferenceKey, default: .standard, suite: defaults)
      XCTAssertEqual(Defaults[reopened], tone)
      XCTAssertEqual(EmojiSkinTone.uniformTone(in: tone.preview), tone)
    }
    defaults.set("invalid-tone", forKey: EmojiSkinTone.preferenceKey)
    XCTAssertEqual(Defaults[key], .standard)
  }

  func testBundledIndexNormalizesEverySupportedModifiedEmojiWithoutChangingItsMeaning() async throws {
    let database = UnicodeDatabase(url: try catalogURL())
    let index = try await database.emojiSkinToneIndex()
    let items = try await database.page(query: "skin tone", offset: 0, limit: 10_000, supportedOnly: true)
    let modified = items.filter {
      $0.value.unicodeScalars.contains { (0x1F3FB...0x1F3FF).contains($0.value) }
    }
    XCTAssertGreaterThan(modified.count, 1_000)
    for tone in EmojiSkinTone.allCases {
      for item in modified {
        let normalized = index.applying(tone, to: item)
        let actualTone = EmojiSkinTone.uniformTone(in: normalized.value)
        XCTAssertTrue(actualTone == tone || actualTone == .standard, "\(item.name): \(tone)")
        XCTAssertEqual(EmojiSkinTone.familyKey(for: normalized.value), EmojiSkinTone.familyKey(for: item.value))
        XCTAssertTrue(CharacterSupport.isSupported(normalized.value))
        XCTAssertEqual(normalized.codepoints, normalized.value.unicodeScalars.map {
          String(format: "%04X", $0.value)
        }.joined(separator: " "))
      }
    }
  }

  func testMixedTonesUseCataloguedUniformSequencesForLegacyAndZWJForms() async throws {
    let database = UnicodeDatabase(url: try catalogURL())
    let index = try await database.emojiSkinToneIndex()
    let pairs = [
      ("🫱🏿‍🫲🏼", "🤝🏽"),
      ("👩🏻‍🤝‍👨🏿", "👫🏽"),
      ("👩🏻‍❤️‍💋‍👩🏿", "👩🏽‍❤️‍💋‍👩🏽"),
      ("🧑🏻‍❤️‍🧑🏿", "💑🏽"),
      ("🧑🏻‍❤️‍💋‍🧑🏿", "💏🏽")
    ]
    for (source, expected) in pairs {
      let items = try await database.items(for: [source])
      let item = try XCTUnwrap(items.first)
      XCTAssertEqual(index.applying(.medium, to: item).value, expected)
    }
    let professional = try await database.items(for: ["👨🏻‍⚕️"])
    XCTAssertEqual(index.applying(.dark, to: try XCTUnwrap(professional.first)).value, "👨🏿‍⚕️")
  }

  func testAppleAlternativeEncodingsArePresentAndUseGlobalTone() async throws {
    let database = UnicodeDatabase(url: try catalogURL())
    let index = try await database.emojiSkinToneIndex()
    let pairs = [
      ("👨‍🤝‍👨", "👬🏽"), ("👩🏿‍🤝‍👨🏿", "👫🏽"),
      ("🫱‍🫲", "🤝🏽"), ("🫱🏻‍🫲🏻", "🤝🏽"),
      ("🧑🏻‍❤️‍💋‍🧑🏻", "💏🏽"), ("🧑🏿‍❤️‍🧑🏿", "💑🏽"),
      ("👨🏻‍🐰‍👨🏻", "👯🏽‍♂️"), ("👩🏿‍🫯‍👩🏿", "🤼🏽‍♀️"),
      ("👪🏻", "👪🏽")
    ]
    for (value, expected) in pairs {
      let items = try await database.items(for: [value], supportedOnly: true)
      let item = try XCTUnwrap(items.first, value)
      XCTAssertEqual(index.applying(.medium, to: item).value, expected)
      XCTAssertEqual(item.codepoints, value.unicodeScalars.map {
        String(format: "%04X", $0.value)
      }.joined(separator: " "))
      XCTAssertEqual(item.group, "People & Body")
      XCTAssertNotNil(item.baseName)
      XCTAssertTrue(item.hasVariants)
    }
  }

  @MainActor
  func testHeartGestureAliasesRespectGlobalSkinTone() async throws {
    let defaults = try isolatedDefaults()
    let catalog = UnicodeCatalog(catalogURL: try catalogURL(), defaults: defaults)
    for tone in EmojiSkinTone.allCases {
      defaults.set(tone.rawValue, forKey: EmojiSkinTone.preferenceKey)
      catalog.refreshSkinTone()
      let modifier = tone.modifier.flatMap(UnicodeScalar.init).map(String.init) ?? ""
      for (query, value) in [
        ("heart hands", "🫶"), ("heart_hands", "🫶"), ("hand heart", "🫶"),
        ("finger heart", "🫰"), ("finger_heart", "🫰"), ("korean heart", "🫰")
      ] {
        let results = await catalog.search(query)
        XCTAssertTrue(results.contains { $0.value == value + modifier }, "\(query): \(tone)")
        XCTAssertEqual(Set(results.map(\.value)).count, results.count)
      }
      for query in [
        "love", "loving", "affection", "affectionate", "romance", "romantic",
        "adore", "adoration", "love you", "love_you", "i love you", "i_love_you",
        "heart gesture", "heart_gesture"
      ] {
        let results = await catalog.search(query)
        for value in ["🫶", "🫰"] {
          XCTAssertTrue(results.contains { $0.value == value + modifier }, "\(query): \(tone): \(value)")
        }
        XCTAssertEqual(Set(results.map(\.value)).count, results.count)
      }
      for (query, excludedValue) in [("finger_heart", "🫶"), ("heart_hands", "🫰")] {
        let results = await catalog.search(query)
        XCTAssertFalse(results.contains { $0.value == excludedValue + modifier }, "\(query): \(tone)")
      }
    }
  }

  @MainActor
  func testFavoritesAndRecentsUseGlobalToneWithoutRewritingSavedLists() async throws {
    let defaults = try isolatedDefaults()
    defaults.set(EmojiSkinTone.medium.rawValue, forKey: EmojiSkinTone.preferenceKey)
    let favorites = ["👈🏻", "👈🏿", "💛"]
    let recents = ["👈🏿", "👈🏻", "😀"]
    defaults.set(favorites, forKey: "unicodeCatalog.favorites")
    defaults.set(recents, forKey: "unicodeCatalog.recents")
    let catalog = UnicodeCatalog(catalogURL: try catalogURL(), defaults: defaults)
    await catalog.load()
    XCTAssertEqual(catalog.favoriteItems.map(\.value), ["👈🏽", "💛"])
    XCTAssertEqual(catalog.recentItems.map(\.value), ["👈🏽", "😀"])
    XCTAssertEqual(catalog.favorites, favorites)
    XCTAssertEqual(catalog.recents, recents)
    XCTAssertEqual(defaults.stringArray(forKey: "unicodeCatalog.favorites"), favorites)
    XCTAssertEqual(defaults.stringArray(forKey: "unicodeCatalog.recents"), recents)
    let item = try XCTUnwrap(catalog.favoriteItems.first)
    XCTAssertTrue(catalog.isFavorite(item))
    catalog.toggleFavorite(item)
    XCTAssertEqual(catalog.favorites, ["💛"])
    XCTAssertEqual(catalog.favoriteItems.map(\.value), ["💛"])
    catalog.removeRecent(try XCTUnwrap(catalog.recentItems.first))
    XCTAssertEqual(catalog.recents, ["😀"])
    XCTAssertEqual(catalog.recentItems.map(\.value), ["😀"])
  }

  @MainActor
  func testPreferenceChangesRefreshStoredListsAndPersistAcrossCatalogRestart() async throws {
    let defaults = try isolatedDefaults()
    defaults.set(["👈🏻"], forKey: "unicodeCatalog.favorites")
    defaults.set(["👈🏿"], forKey: "unicodeCatalog.recents")
    let catalog = UnicodeCatalog(catalogURL: try catalogURL(), defaults: defaults)
    await catalog.load()
    XCTAssertEqual(catalog.favoriteItems.first?.value, "👈")
    let key = Defaults.Key<EmojiSkinTone>(EmojiSkinTone.preferenceKey, default: .standard, suite: defaults)
    Defaults[key] = .light
    Defaults[key] = .medium
    Defaults[key] = .dark
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while catalog.skinTone != .dark && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(catalog.skinTone, .dark)
    XCTAssertEqual(catalog.favoriteItems.first?.value, "👈🏿")
    XCTAssertEqual(catalog.recentItems.first?.value, "👈🏿")
    XCTAssertEqual(defaults.stringArray(forKey: "unicodeCatalog.favorites"), ["👈🏻"])
    let reopened = UnicodeCatalog(catalogURL: try catalogURL(), defaults: defaults)
    await reopened.load()
    XCTAssertEqual(reopened.skinTone, .dark)
    XCTAssertEqual(reopened.favoriteItems.first?.value, "👈🏿")
  }

  @MainActor
  func testSearchInitialPageAndPaginationOverrideManualRecentsAndKeepDirectionalRanking() async throws {
    let defaults = try isolatedDefaults()
    defaults.set(["👈🏿", "👉🏿"], forKey: "unicodeCatalog.recents")
    let catalog = UnicodeCatalog(catalogURL: try catalogURL(), defaults: defaults)
    await catalog.load()
    for tone in EmojiSkinTone.allCases {
      defaults.set(tone.rawValue, forKey: EmojiSkinTone.preferenceKey)
      catalog.refreshSkinTone()
      for (query, base) in [("left", "👈"), ("right", "👉")] {
        let expected = base + (tone.modifier.flatMap(UnicodeScalar.init).map(String.init) ?? "")
        let search = await catalog.search(query, limit: 12)
        let initial = try await catalog.initialPickerPage(query: query, limit: 12)
        let first = try await catalog.page(query: query, offset: 0, limit: 6,
                                           supportedOnly: true, groupVariants: true)
        let next = try await catalog.page(query: query, offset: 6, limit: 6,
                                          supportedOnly: true, groupVariants: true)
        XCTAssertEqual(search.first?.value, expected)
        XCTAssertEqual(initial.items, search)
        XCTAssertEqual(first + next, search)
        XCTAssertEqual(Set(search.map(\.value)).count, search.count)
        let arrow = try XCTUnwrap(search.firstIndex { $0.name.contains("arrow") })
        XCTAssertGreaterThan(arrow, 0)
      }
    }
  }

  @MainActor
  func testMixedToneDuplicatesAreRemovedBeforeCountAndPagination() async throws {
    let defaults = try isolatedDefaults()
    defaults.set(EmojiSkinTone.medium.rawValue, forKey: EmojiSkinTone.preferenceKey)
    let catalog = UnicodeCatalog(catalogURL: try catalogURL(), defaults: defaults)
    let query = "kiss woman woman"
    let count = try await catalog.resultCount(query: query, supportedOnly: true, groupVariants: true)
    let initial = try await catalog.initialPickerPage(query: query, limit: 3)
    let pages = try await catalog.page(query: query, offset: 0, limit: 100,
                                       supportedOnly: true, groupVariants: true)
    XCTAssertEqual(count, initial.count)
    XCTAssertEqual(count, pages.count)
    XCTAssertEqual(Set(pages.map(\.value)).count, pages.count)
    XCTAssertTrue(pages.contains { $0.value == "👩🏽‍❤️‍💋‍👩🏽" })
    XCTAssertEqual(initial.items, Array(pages.prefix(3)))
    let beyond = try await catalog.page(query: query, offset: count, limit: 1,
                                        supportedOnly: true, groupVariants: true)
    XCTAssertTrue(beyond.isEmpty)
  }

  @MainActor
  func testRecordingAnExplicitVariantUsesGlobalToneAndRemovesDuplicateRecents() async throws {
    let defaults = try isolatedDefaults()
    defaults.set(EmojiSkinTone.medium.rawValue, forKey: EmojiSkinTone.preferenceKey)
    defaults.set(["👈🏻", "👈🏿"], forKey: "unicodeCatalog.recents")
    let catalog = UnicodeCatalog(catalogURL: try catalogURL(), defaults: defaults)
    await catalog.load()
    let database = UnicodeDatabase(url: try catalogURL())
    let raw = try await database.items(for: ["👈🏿"])
    catalog.record(try XCTUnwrap(raw.first))
    XCTAssertEqual(catalog.recents, ["👈🏽"])
    XCTAssertEqual(catalog.recentItems.map(\.value), ["👈🏽"])
    XCTAssertEqual(defaults.stringArray(forKey: "unicodeCatalog.recents"), ["👈🏽"])
  }

  @MainActor
  func testActiveQuickSearchRefreshesWhenTheToneChanges() async throws {
    guard AppDelegate.isTesting else { XCTFail("Requires isolated application preferences"); return }
    let previousTone = Defaults[.emojiSkinTone]
    let previousPickerMode = AppState.shared.characterPickerMode
    let previousColorMode = AppState.shared.colorPickerMode
    let search = QuickSearch()
    defer {
      search.update(query: "")
      Defaults[.emojiSkinTone] = previousTone
      UnicodeCatalog.shared.refreshSkinTone()
      AppState.shared.characterPickerMode = previousPickerMode
      AppState.shared.colorPickerMode = previousColorMode
    }
    AppState.shared.characterPickerMode = false
    AppState.shared.colorPickerMode = false
    Defaults[.emojiSkinTone] = .light
    search.update(query: "  c:backhand index pointing left  ")
    try await waitForResult("👈🏻", in: search)
    // No explicit update here: the preference observer must refresh the query.
    Defaults[.emojiSkinTone] = .dark
    try await waitForResult("👈🏿", in: search)
    XCTAssertEqual(search.results.first?.character?.value, "👈🏿")
  }

  @MainActor
  func testCopyingACachedSearchResultUsesTheCurrentGlobalTone() async throws {
    guard AppDelegate.isTesting else { XCTFail("Requires an isolated test pasteboard"); return }
    let previousTone = Defaults[.emojiSkinTone]
    let catalog = UnicodeCatalog.shared
    await catalog.load()
    let database = UnicodeDatabase(url: try catalogURL())
    let items = try await database.items(for: ["👈🏿"])
    let original = try XCTUnwrap(items.first)
    let result = QuickSearchResult(
      category: .character, title: original.value, subtitle: original.name,
      icon: nil, action: .copy(original.value), character: original
    )
    let clipboard = Clipboard.shared
    clipboard.stop()
    clipboard.clearHooks()
    defer {
      if let copied = catalog.recentItems.first(where: { $0.value == "👈🏻" }) { catalog.removeRecent(copied) }
      Clipboard.applicationPasteboard.clearContents()
      Defaults[.emojiSkinTone] = previousTone
      catalog.refreshSkinTone()
    }
    Defaults[.emojiSkinTone] = .light
    // Copy immediately, before an asynchronous preference observation can run.
    result.perform()
    XCTAssertEqual(clipboard.string, "👈🏻")
    XCTAssertEqual(catalog.recentItems.first?.value, "👈🏻")
  }

  @MainActor
  func testNonEmojiCharactersAndStylesKeepTheirUntonedVariants() async throws {
    let defaults = try isolatedDefaults()
    defaults.set(EmojiSkinTone.medium.rawValue, forKey: EmojiSkinTone.preferenceKey)
    let catalog = UnicodeCatalog(catalogURL: try catalogURL(), defaults: defaults)
    await catalog.load()
    let raw = try await catalog.page(query: "backhand index pointing left", offset: 0, limit: 100)
    XCTAssertTrue(raw.contains { $0.value == "👈🏻" })
    XCTAssertTrue(raw.contains { $0.value == "👈🏿" })
    let normalized = await catalog.search("backhand index pointing left")
    let hand = try XCTUnwrap(normalized.first)
    XCTAssertEqual(hand.value, "👈🏽")
    XCTAssertFalse(hand.hasVariants)
    let variants = await catalog.variants(of: hand)
    XCTAssertTrue(variants.isEmpty)
    let database = UnicodeDatabase(url: try catalogURL())
    let characters = try await database.items(for: ["A", "𝐀", "☀️", "🏻"])
    for item in characters { XCTAssertEqual(catalog.applyingSkinTone(to: item), item) }
    let bold = try XCTUnwrap(characters.first { $0.value == "𝐀" })
    let styles = await catalog.variants(of: bold)
    XCTAssertTrue(styles.contains { $0.value == "A" })
    XCTAssertTrue(styles.contains { $0.value == "𝐀" })
  }

  @MainActor
  private func waitForResult(_ value: String, in search: QuickSearch) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while search.results.first?.title != value && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(search.results.first?.title, value)
  }

  private func catalogURL() throws -> URL {
    try XCTUnwrap(Bundle.main.url(forResource: "UnicodeCatalog", withExtension: "sqlite", subdirectory: "Unicode"))
  }

  private func isolatedDefaults() throws -> UserDefaults {
    let name = "EmojiSkinToneTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    addTeardownBlock { defaults.removePersistentDomain(forName: name) }
    return defaults
  }
}
