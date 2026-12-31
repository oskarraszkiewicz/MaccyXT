import AppKit
import Defaults
import SQLite3
import SwiftUI
import XCTest
@testable import Maccy

// Reproduce the former startup preparation only for comparisons and retry tests.
extension UnicodeCatalog {
  func preparePicker() async {
    _ = try? await initialPickerPage(query: nil, limit: 0)
    await releaseMemory()
  }
}

final class UnicodeCatalogTests: XCTestCase {
  func testFontCoverageCachePersistsAllPlanesAndInvalidatesChangedFonts() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let font = root.appendingPathComponent("font")
    let url = root.appendingPathComponent("cache/coverage")
    let original = CharacterSet(charactersIn: "ą😀𠀀")
    let changed = CharacterSet(charactersIn: "⭐")
    func cache(_ names: [String], version: String = "1") -> FontCoverageCache? {
      FontCoverageCache(url: url, names: names, fontURLs: [font], systemVersion: version)
    }

    XCTAssertNil(cache(["A"]))
    try Data([1]).write(to: font)
    XCTAssertNil(cache([]))
    let first = try XCTUnwrap(cache(["A", "B"]))
    XCTAssertEqual(first.load { original }, original)
    let reopened = try XCTUnwrap(cache(["B", "A"]))
    XCTAssertEqual(reopened.load { XCTFail("Should reuse disk cache"); return changed }, original)
    XCTAssertEqual(try XCTUnwrap(cache(["B"])).load { changed }, changed)
    XCTAssertEqual(try XCTUnwrap(cache(["B"], version: "2")).load { original }, original)
    try Data([2, 3]).write(to: font)
    XCTAssertEqual(try XCTUnwrap(cache(["B"], version: "2")).load { changed }, changed)
  }

  func testFontCoverageCacheRecoversFromCorruptionAndUnavailableStorage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let font = root.appendingPathComponent("font")
    try Data([1]).write(to: font)
    let url = root.appendingPathComponent("coverage")
    let cache = try XCTUnwrap(FontCoverageCache(url: url, names: ["A"], fontURLs: [font]))
    let expected = CharacterSet(charactersIn: "🎨")
    _ = cache.load { expected }
    var damaged = try Data(contentsOf: url)
    damaged[damaged.count - 1] ^= 1
    for data in [damaged, Data([1]), Data(count: 150_000)] {
      try data.write(to: url)
      XCTAssertEqual(cache.load { expected }, expected)
      XCTAssertEqual(cache.load { XCTFail("Expected repaired cache"); return [] }, expected)
    }
    let blocked = try XCTUnwrap(FontCoverageCache(
      url: font.appendingPathComponent("coverage"), names: ["A"], fontURLs: [font]
    ))
    XCTAssertEqual(blocked.load { expected }, expected)
  }

  @MainActor
  func testPressureKeepsActiveCatalogButReleasesItOnCloseAndRestoresStoredItems() async throws {
    let defaults = Defaults.Keys.preferencesSuite
    let keys = ["unicodeCatalog.favorites", "unicodeCatalog.recents"]
    let saved = keys.map { defaults.stringArray(forKey: $0) }
    let memory = PopupMemoryController { }
    defer {
      memory.handleMemoryPressure(.normal)
      for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
      UnicodeCatalog.releaseIdleCatalog()
    }
    for key in keys { defaults.set(["💚"], forKey: key) }
    UnicodeCatalog.releaseIdleCatalog()
    memory.opened()
    weak let catalog = UnicodeCatalog.shared
    await catalog?.load()
    XCTAssertEqual(catalog?.favoriteItems.first?.value, "💚")
    memory.handleMemoryPressure(.critical)
    XCTAssertNotNil(catalog)
    memory.closed()
    await memory.idleTask?.value
    XCTAssertNil(catalog)

    memory.handleMemoryPressure(.normal)
    memory.opened()
    let reopened = UnicodeCatalog.shared
    _ = await reopened.search("green heart")
    XCTAssertEqual(reopened.favoriteItems.first?.value, "💚")
    XCTAssertEqual(reopened.recentItems.first?.value, "💚")
  }

  func testPracticalEmojiAliasesFindRefusalsAndEverydayMeanings() async throws {
    let url = try XCTUnwrap(Bundle.main.url(
      forResource: "UnicodeCatalog", withExtension: "sqlite", subdirectory: "Unicode"
    ))
    let database = UnicodeDatabase(url: url, language: "en")
    let cases: [(String, Set<String>)] = [
      ("block", ["🚫", "⛔", "🛑", "🙅", "🫷", "🫸", "🧱"]),
      ("access denied", ["⛔"]), ("refusal", ["🙅", "🙂‍↔️"]),
      ("reject", ["❌", "👎"]), ("brain fog", ["😶‍🌫️"]),
      ("trash panda", ["🦝"]), ("yerba mate", ["🧉"]),
      ("frisbee", ["🥏"]), ("thumbtack", ["📌"]), ("union jack", ["🇬🇧"]),
      ("side eye", ["😒"]), ("fist bump", ["👊", "🤜", "🤛"]),
      ("chef's kiss", ["🤌"]), ("chef’s kiss", ["🤌"]), ("phew", ["😮‍💨"]),
      ("work in progress", ["🚧"]), ("deadline", ["⏰"]), ("buffering", ["⏳"]),
      ("boba", ["🧋"]), ("life ring", ["🛟"]), ("ghosting", ["👻"]), ("copypasta", ["🍝"])
    ]
    for (query, expected) in cases {
      let items = try await database.groupedPage(query: query, offset: 0, limit: 30)
      // A group can use a skin-tone variant as the representative.
      let values = Set(items.map { item in
        String(String.UnicodeScalarView(item.value.unicodeScalars.filter {
          !(0x1F3FB...0x1F3FF).contains($0.value)
        }))
      })
      XCTAssertTrue(expected.isSubset(of: values), "\(query) missing \(expected.subtracting(values))")
      if query == "block" {
        XCTAssertTrue(values.isDisjoint(with: ["👍", "✅", "⚠️", "🚨"]))
      }
    }
  }

  func testExpandedEmojiAliasesOnFirstPage() async throws {
    let url = try XCTUnwrap(Bundle.main.url(
      forResource: "UnicodeCatalog", withExtension: "sqlite", subdirectory: "Unicode"
    ))
    let polish = UnicodeDatabase(url: url, language: "pl-PL")
    let english = UnicodeDatabase(url: url, language: "en")
    func withoutTone(_ value: String) -> String {
      let scalars = value.unicodeScalars.filter { !(0x1F3FB...0x1F3FF).contains($0.value) }
      return String(String.UnicodeScalarView(scalars))
    }
    let examples = [
      ("pękam ze śmiechu", "😆"), ("kciuk w gore", "👍"), ("nie lubię", "👎"),
      ("programistka", "👩‍💻"), ("meduza", "🪼"), ("piesek", "🐶"), ("kawka", "☕"),
      ("piłka nożna", "⚽"), ("lotnisko", "✈️"), ("akumulator", "🔋"),
      ("zalacznik", "📎"), ("wpół do drugiej", "🕜"), ("dwójka", "2️⃣"),
      ("warszawa", "🇵🇱"), ("wieden", "🇦🇹"), ("kłódka", "🔒"), ("flaga: Polska", "🇵🇱")
    ]
    for (query, expected) in examples {
      let page = try await polish.groupedPage(query: query, offset: 0, limit: 24)
      XCTAssertTrue(page.contains { withoutTone($0.value) == expected }, "\(query) should find \(expected)")
    }
    for (query, expected) in [
      (":flag_pl:", "🇵🇱"), ("doggo", "🐶"), ("sahara", "🏜️"), ("13:30", "🕜"),
      ("paper_clip", "📎"), ("power", "🔋"), ("software engineer", "👩‍💻"), ("flag: Poland", "🇵🇱")
    ] {
      let page = try await english.groupedPage(query: query, offset: 0, limit: 24)
      XCTAssertTrue(page.contains { withoutTone($0.value) == expected }, "\(query) should find \(expected)")
    }
    for (database, query, expected) in [
      (polish, "gęś", "🪿"), (polish, "kobieta", "👩"), (english, "person", "🧑"),
      (english, "eye", "👁️"), (english, "cooking", "🍳")
    ] {
      let first = try await database.groupedPage(query: query, offset: 0, limit: 1)
      XCTAssertEqual(first.first.map { withoutTone($0.value) }, expected, query)
    }
    let positive = try await polish.groupedPage(query: "lubię", offset: 0, limit: 24)
    XCTAssertTrue(positive.contains { $0.baseName == "thumbs up" })
    XCTAssertFalse(positive.contains { $0.baseName == "thumbs down" })
    let otherLanguage = try await english.groupedPage(query: "szczeniak", offset: 0, limit: 24)
    XCTAssertFalse(otherLanguage.contains { $0.value == "🐶" })
  }

  func testPracticalNonEmojiSearchAcrossScriptsAndSymbolFamilies() async throws {
    let url = try XCTUnwrap(Bundle.main.url(
      forResource: "UnicodeCatalog", withExtension: "sqlite", subdirectory: "Unicode"
    ))
    let polish = UnicodeDatabase(url: url, language: "pl-PL")
    let english = UnicodeDatabase(url: url, language: "en")
    for (query, expected) in [
      ("nieskonczonosc", "∞"), ("pierwiastek kwadratowy", "√"), ("suma", "∑"),
      ("strzałka w prawo", "→"), ("waluta euro", "€"), ("liczby rzeczywiste", "ℝ"),
      ("indeks górny 3", "³"), ("małe a z ogonkiem", "ą"), ("grecka alfa", "α"),
      ("wielka grecka omega", "Ω"), ("runa fehu", "ᚠ"), ("brajl 124", "⠋"),
      ("czarny skoczek", "♞"), ("as pik", "🂡"), ("ćwierćnuta", "♩"),
      ("chiński woda", "水"), ("wzruszenie ramionami", "¯\\_(ツ)_/¯")
    ] {
      let page = try await polish.groupedPage(query: query, offset: 0, limit: 24)
      XCTAssertTrue(page.contains { $0.value == expected }, "\(query) should find \(expected)")
    }
    for (query, expected) in [
      ("cmd", "⌘"), ("&euro;", "€"), ("\\sqrt", "√"), ("\\sum", "∑"), ("1/2", "½"),
      ("eszett", "ß"), ("rune fehu", "ᚠ"), ("braille 124", "⠋"), ("cjk water liquid lotion", "水")
    ] {
      let page = try await english.groupedPage(query: query, offset: 0, limit: 24)
      XCTAssertTrue(page.contains { $0.value == expected }, "\(query) should find \(expected)")
    }
    let first = try await polish.groupedPage(query: "pierwiastek", offset: 0, limit: 1)
    XCTAssertEqual(first.first?.value, "√")
    let notPolish = try await english.groupedPage(query: "pierwiastek", offset: 0, limit: 24)
    XCTAssertFalse(notPolish.contains { $0.value == "√" })
  }

  func testCommonTypographySearchesInBundledCatalog() async throws {
    let url = try XCTUnwrap(Bundle.main.url(
      forResource: "UnicodeCatalog", withExtension: "sqlite", subdirectory: "Unicode"
    ))
    let database = UnicodeDatabase(url: url, language: "en")
    let cases: [(String, String)] = [
      ("em dash", "—"), ("EM DASH", "—"), ("em dashes", "—"),
      ("emdash", "—"), ("em-dash", "—"),
      ("en dash", "–"), ("endash", "–"),
      ("dash", "-"), ("dash", "–"), ("dash", "—"),
      ("hyphen", "-"), ("minus", "−"),
      ("ellipsis", "…"), ("three dots", "…"),
      ("curly quotes", "“"), ("apostrophe", "’"), ("guillemets", "«"),
      ("nbsp", "\u{00A0}"), ("hard space", "\u{00A0}"),
      ("bullet point", "•"), ("multiply", "×"), ("approx", "≈")
    ]
    for (query, expected) in cases {
      let items = try await database.groupedPage(query: query, offset: 0, limit: 200)
      XCTAssertTrue(items.contains { $0.value == expected }, "\(query) should find \(expected)")
    }
  }

  func testPoliticalIdeologyAliasesFindHammerAndSickle() async throws {
    let url = try XCTUnwrap(Bundle.main.url(
      forResource: "UnicodeCatalog", withExtension: "sqlite", subdirectory: "Unicode"
    ))
    let database = UnicodeDatabase(url: url, language: "en")
    for query in ["communism", "communist", "socialism", "socialist", "marxism", "marxist", "soviet", "ussr"] {
      let items = try await database.groupedPage(query: query, offset: 0, limit: 200)
      XCTAssertTrue(items.contains { $0.value == "☭" }, "\(query) should find ☭")
    }
  }

  func testCountryFlagCodesFindTheirFlags() async throws {
    let url = try XCTUnwrap(Bundle.main.url(
      forResource: "UnicodeCatalog", withExtension: "sqlite", subdirectory: "Unicode"
    ))
    let database = UnicodeDatabase(url: url, language: "en")
    for (query, expected) in [("pl", "🇵🇱"), ("us", "🇺🇸"), ("gb", "🇬🇧"), ("uk", "🇬🇧"), ("ru", "🇷🇺")] {
      let items = try await database.groupedPage(query: query, offset: 0, limit: 500)
      XCTAssertTrue(items.contains { $0.value == expected }, "\(query) should find \(expected)")
      XCTAssertEqual(items.first?.value, expected, "\(query) should rank its exact flag shortcut first")
    }
  }

  func testSwastikaAndReligiousAliasesFindBothUnicodeForms() async throws {
    let url = try XCTUnwrap(Bundle.main.url(
      forResource: "UnicodeCatalog", withExtension: "sqlite", subdirectory: "Unicode"
    ))
    let database = UnicodeDatabase(url: url, language: "en")
    for query in ["swastika", "manji", "buddhist swastika", "hindu swastika", "jain swastika"] {
      let items = try await database.groupedPage(query: query, offset: 0, limit: 100)
      XCTAssertTrue(items.contains { $0.value == "卍" }, "\(query) should find 卍")
      XCTAssertTrue(items.contains { $0.value == "卐" }, "\(query) should find 卐")
    }
    for (query, value) in [("poison", "☠️"), ("warning sign", "☡"), ("radiation", "☢️"), ("biohazard", "☣️")] {
      let items = try await database.groupedPage(query: query, offset: 0, limit: 100)
      XCTAssertTrue(items.contains { $0.value == value }, "\(query) should find \(value)")
    }
  }

  func testCuratedPolishSymbolAssociationsUseThePolishLocale() async throws {
    let url = try XCTUnwrap(Bundle.main.url(
      forResource: "UnicodeCatalog", withExtension: "sqlite", subdirectory: "Unicode"
    ))
    let polish = UnicodeDatabase(url: url, language: "pl")
    for (query, expected) in [
      ("komunizm", "☭"), ("anarchizm", "Ⓐ"), ("dżinizm", "卍"), ("dżinizm", "卐"),
      ("astrologia", "♈"), ("Yijing", "䷀"), ("nazizm", "卐"), ("tęczowa flaga", "🏳️‍🌈")
    ] {
      let items = try await polish.groupedPage(query: query, offset: 0, limit: 500)
      XCTAssertTrue(items.contains { $0.value == expected }, "\(query) should find \(expected)")
    }
    let english = UnicodeDatabase(url: url, language: "en")
    let nonLocalized = try await english.groupedPage(query: "dżinizm", offset: 0, limit: 500)
    XCTAssertFalse(nonLocalized.contains { $0.value == "卍" || $0.value == "卐" })
  }

  func testTypographyAliasesFollowApplicationLanguage() async throws {
    let url = try XCTUnwrap(Bundle.main.url(
      forResource: "UnicodeCatalog", withExtension: "sqlite", subdirectory: "Unicode"
    ))
    let localized: [(String, String)] = [
      ("pauza", "—"), (" MYŚLNIK ", "—"), ("półpauza", "–"), ("polpauza", "–"),
      ("dywiz", "-"), ("wielokropek", "…"), ("wielok", "…"),
      ("cudzysłów", "„"), ("cudzyslow polski", "„"), ("apostrof", "’"),
      ("twarda spacja", "\u{00A0}"), ("spacja nierozdzielająca", "\u{00A0}"),
      ("mnożenie", "×"), ("wypunktowanie", "•")
    ]
    for language in ["en-US", "en_GB", "pl-PL", "pl_PL", "de"] {
      let database = UnicodeDatabase(url: url, language: language)
      for (query, expected) in localized {
        let page = try await database.groupedPage(query: query, offset: 0, limit: 200)
        if language.hasPrefix("pl") {
          XCTAssertTrue(page.contains { $0.value == expected }, "\(language): \(query)")
        } else {
          // A local spelling can still be a prefix of an unrelated official
          // Unicode name (apostrof -> Byzantine APOSTROFOS, for example).
          XCTAssertFalse(page.contains { $0.value == expected }, "\(language) must not enable Polish alias \(query)")
        }
      }
      for (query, expected) in [("em dash", "—"), ("ellipsis", "…"), ("hanzi:wo", "我")] {
        let page = try await database.groupedPage(query: query, offset: 0, limit: 200)
        XCTAssertTrue(page.contains { $0.value == expected }, "\(language): \(query)")
      }
    }
    let polish = UnicodeDatabase(url: url, language: "pl")
    let query = "cudzysłów"
    let initial = try await polish.groupedPageWithCount(query: query, limit: 3)
    let count = try await polish.groupedCount(query: query, supportedOnly: true)
    let page = try await polish.groupedPage(query: query, offset: 0, limit: 3, supportedOnly: true)
    XCTAssertEqual(initial.count, count)
    XCTAssertEqual(initial.items, page)
    let raw = try await polish.page(query: "wielokropek", offset: 0, limit: 10)
    XCTAssertTrue(raw.contains { $0.value == "…" })
    let overlappingPrefix = try await polish.page(query: "ap", offset: 0, limit: 200)
    XCTAssertTrue(overlappingPrefix.contains { $0.value == "🍎" })
    XCTAssertTrue(overlappingPrefix.contains { $0.value == "’" })
  }

  func testScriptPrefixesAndRomanizationsInBundledCatalog() async throws {
    let url = try XCTUnwrap(Bundle.main.url(
      forResource: "UnicodeCatalog", withExtension: "sqlite", subdirectory: "Unicode"
    ))
    let database = UnicodeDatabase(url: url)
    let cases: [(String, String)] = [
      ("hanzi:wo", "我"), ("chinese:wo", "我"), ("pinyin:wo", "我"),
      (" HANZI : WǑ ", "我"), ("hanzi:我", "我"),
      ("rune:f", "ᚠ"), ("runic:fehu", "ᚠ"),
      ("greek:alpha", "α"), ("greek:a", "α"),
      ("cyrillic:zh", "Ж"), ("hiragana:ka", "か"),
      ("katakana:ka", "カ"), ("romaji:ka", "か"),
      ("hangul:han", "한"), ("arabic:b", "ب"),
      ("devanagari:ka", "क"), ("hebrew:alef", "א"),
      ("old_italic:a", "𐌀"), ("latin:a", "a")
    ]
    for (query, expected) in cases {
      let items = try await database.groupedPage(query: query, offset: 0, limit: 500)
      XCTAssertTrue(items.contains { $0.value == expected }, "\(query) should find \(expected)")
      let count = try await database.groupedCount(query: query)
      XCTAssertEqual(count, items.count, query)
      let ungrouped = try await database.page(query: query, offset: 0, limit: 500)
      XCTAssertTrue(ungrouped.contains { $0.value == expected }, query)
    }
    let runes = try await database.groupedPage(query: "rune:", offset: 0, limit: 200)
    XCTAssertFalse(runes.isEmpty)
    XCTAssertTrue(runes.allSatisfy { $0.name.hasPrefix("runic ") })
    for query in ["hanzi:%", "rune:_", "greek:' OR 1=1 --", "unknownscript:a", "hanzi:unfindable"] {
      let count = try await database.groupedCount(query: query)
      XCTAssertEqual(count, 0, query)
    }
  }

  func testLanguageAndAccentPrefixesBrowseLettersAndDiacritics() async throws {
    let url = try XCTUnwrap(Bundle.main.url(
      forResource: "UnicodeCatalog", withExtension: "sqlite", subdirectory: "Unicode"
    ))
    let database = UnicodeDatabase(url: url, language: "en")
    for (query, expected) in [
      ("english:", "a"), ("en:", "z"), ("en:a", "á"), ("french:accent", "é"),
      ("fr:accent:e", "è"), ("pl:accent:a", "ą"), ("russian:", "Ж"),
      ("ru:", "я"), ("accent:acute", "́"), ("diacritic:a", "ā")
    ] {
      let items = try await database.groupedPage(query: query, offset: 0, limit: 1_000)
      XCTAssertTrue(items.contains { $0.value == expected }, "\(query) should find \(expected)")
    }
    let englishAccents = try await database.groupedPage(query: "en:accent", offset: 0, limit: 1_000)
    XCTAssertTrue(englishAccents.contains { $0.value == "á" })
    XCTAssertFalse(englishAccents.contains { $0.value == "a" })
    XCTAssertFalse(englishAccents.contains { $0.value == "😀" })
    let accents = try await database.groupedPage(query: "accent:", offset: 0, limit: 1_000)
    XCTAssertTrue(accents.contains { $0.value == "́" })
    XCTAssertFalse(accents.contains { $0.value == "😀" })
    let polishScope = try await database.groupedPage(query: "polish:", offset: 0, limit: 1_000)
    let polishValues = Set(polishScope.map(\.value))
    for character in ["a", "ą", "ć", "ę", "ł", "ń", "ó", "ś", "ź", "ż"] {
      XCTAssertTrue(polishValues.contains(character), "Polish alphabet should include \(character)")
    }
    for character in ["à", "á", "ä", "ñ", "ø", "ā"] {
      XCTAssertFalse(polishValues.contains(character), "Polish alphabet should exclude \(character)")
    }
    let polishAccents = try await database.groupedPage(query: "pl:accent:", offset: 0, limit: 1_000)
    XCTAssertTrue(polishAccents.contains { $0.value == "ą" })
    XCTAssertTrue(polishAccents.contains { $0.value == "ł" })
    XCTAssertFalse(polishAccents.contains { $0.value == "á" })
    let german = try await database.groupedPage(query: "de:", offset: 0, limit: 1_000)
    XCTAssertTrue(german.contains { $0.value == "ä" || $0.value == "ß" })
    XCTAssertFalse(german.contains { $0.value == "ą" })
  }

  func testScriptSearchPaginationAndSupportedInitialPageAgree() async throws {
    let url = try XCTUnwrap(Bundle.main.url(
      forResource: "UnicodeCatalog", withExtension: "sqlite", subdirectory: "Unicode"
    ))
    let database = UnicodeDatabase(url: url)
    for query in ["hanzi:wo", "rune:f", "greek:alpha", "latin:a", "hiragana:"] {
      let all = try await database.groupedPage(query: query, offset: 0, limit: 500)
      let page = try await database.groupedPage(query: query, offset: 1, limit: 2)
      XCTAssertEqual(page, Array(all.dropFirst().prefix(2)), query)
      let initial = try await database.groupedPageWithCount(query: query, limit: 3)
      let count = try await database.groupedCount(query: query, supportedOnly: true)
      let supported = try await database.groupedPage(query: query, offset: 0, limit: 3, supportedOnly: true)
      XCTAssertEqual(initial.count, count, query)
      XCTAssertEqual(initial.items, supported, query)
    }
  }

  func testSingleLetterSearchFindsCaseAndAccentedVariants() async throws {
    let url = try XCTUnwrap(Bundle.main.url(
      forResource: "UnicodeCatalog", withExtension: "sqlite", subdirectory: "Unicode"
    ))
    let database = UnicodeDatabase(url: url)
    for query in ["u", "U", "ü", " u "] {
      let items = try await database.groupedPage(query: query, offset: 0, limit: 200)
      let values = Set(items.map(\.value))
      for expected in ["u", "U", "ú", "Ú", "ü", "Ü", "ù", "û", "ū", "ů", "ű", "ų"] {
        XCTAssertTrue(values.contains(expected), "\(query) should find \(expected)")
      }
      XCTAssertFalse(values.contains("☂"))
      XCTAssertFalse(values.contains("υ"))
      let count = try await database.groupedCount(query: query)
      XCTAssertEqual(count, items.count)
    }
    let items = try await database.groupedPage(query: "a", offset: 0, limit: 200)
    XCTAssertTrue(items.contains { $0.value == "ä" })
    XCTAssertTrue(items.contains { $0.value == "A" })
  }

  @MainActor
  func testBundledPickerPreparation() async throws {
    let url = try XCTUnwrap(Bundle.main.url(
      forResource: "UnicodeCatalog", withExtension: "sqlite", subdirectory: "Unicode"
    ))
    let catalog = UnicodeCatalog(catalogURL: url)
    let model = CharacterPickerModel(catalog: catalog)
    let clock = ContinuousClock()
    for opening in 0..<2 {
      let start = clock.now
      await model.load(query: "")
      model.request(visibleRange: 0..<20)
      try await waitForItem(0, in: model)
      print("Bundled picker first page preparation (opening \(opening)): \(start.duration(to: clock.now))")
      XCTAssertFalse(model.failed)
      XCTAssertLessThanOrEqual(
        model.cachedItemCount, CharacterPickerModel.pageSize * CharacterPickerModel.maximumCachedPages
      )
      model.reset()
      await catalog.releaseMemory()
    }
    let warmed = UnicodeCatalog(catalogURL: url)
    let prewarmStart = clock.now
    await warmed.preparePicker()
    print("Bundled picker background index preparation: \(prewarmStart.duration(to: clock.now))")
    let warmedModel = CharacterPickerModel(catalog: warmed)
    let start = clock.now
    await warmedModel.load(query: "")
    XCTAssertNotNil(warmedModel.item(at: 0))
    XCTAssertFalse(warmedModel.failed)
    print("Bundled picker first page after background preparation: \(start.duration(to: clock.now))")
    warmedModel.reset()
    await warmed.releaseMemory()
  }

  func testColdPickerPrefixDoesNotTruncateOrReorderScrollIndex() async throws {
    let url = try XCTUnwrap(Bundle.main.url(
      forResource: "UnicodeCatalog", withExtension: "sqlite", subdirectory: "Unicode"
    ))
    let database = UnicodeDatabase(url: url)
    let limit = 200
    for tone in [EmojiSkinTone.standard, .dark] {
      let first = try await database.groupedPage(
        offset: 0, limit: limit, supportedOnly: true, skinTone: tone
      )
      let full = try await database.groupedPageWithCount(query: nil, limit: limit + 1, skinTone: tone)
      XCTAssertGreaterThan(full.count, limit)
      XCTAssertEqual(first, Array(full.items.prefix(limit)))
      let next = try await database.groupedPage(
        offset: limit, limit: 1, supportedOnly: true, skinTone: tone
      )
      XCTAssertEqual(next, Array(full.items.suffix(1)))
    }
  }

  func testInitialPageMatchesSupportedGroupedCountAndOrdering() async throws {
    let database = UnicodeDatabase(url: try fixtureWithDirectionalSymbols())
    for query in [nil, "left", "right", "no matching results"] {
      let initial = try await database.groupedPageWithCount(query: query, limit: 3)
      let count = try await database.groupedCount(query: query, supportedOnly: true)
      let page = try await database.groupedPage(query: query, offset: 0, limit: 3, supportedOnly: true)
      XCTAssertEqual(initial.count, count)
      XCTAssertEqual(initial.items, page)
    }
    let countOnly = try await database.groupedPageWithCount(query: nil, limit: 0)
    XCTAssertTrue(countOnly.items.isEmpty)
    XCTAssertGreaterThan(countOnly.count, 0)
  }

  @MainActor
  func testInitialPageIsReadyWhenLoadingFinishesAndEmptyResultsClearIt() async throws {
    let catalog = UnicodeCatalog(catalogURL: try fixture(extraRows: 800))
    let model = CharacterPickerModel(catalog: catalog)
    await model.load(query: "")
    XCTAssertFalse(model.isLoading)
    XCTAssertNotNil(model.item(at: 0))
    XCTAssertEqual(model.cachedItemCount, CharacterPickerModel.pageSize)
    await model.load(query: "character")
    XCTAssertEqual(model.count, 800)
    XCTAssertEqual(model.item(at: 0)?.name, "character 5")
    await model.load(query: "no matching results")
    XCTAssertEqual(model.count, 0)
    XCTAssertEqual(model.cachedItemCount, 0)
    XCTAssertNil(model.item(at: 0))
    XCTAssertFalse(model.failed)
  }

  @MainActor
  func testResetAndCancelledLoadCannotPublishInitialPage() async throws {
    let catalog = UnicodeCatalog(catalogURL: try fixture(extraRows: 800))
    let model = CharacterPickerModel(catalog: catalog)
    let cancelled = Task { await model.load(query: "character") }
    await Task.yield()
    model.reset()
    cancelled.cancel()
    await cancelled.value
    XCTAssertEqual(model.count, 0)
    XCTAssertEqual(model.cachedItemCount, 0)
    await model.load(query: "")
    XCTAssertNotNil(model.item(at: 0))
    XCTAssertFalse(model.failed)
  }

  @MainActor
  func testBackgroundPreparationFailureDoesNotPreventRetry() async throws {
    let source = try fixture()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    let catalog = UnicodeCatalog(catalogURL: url)
    await catalog.preparePicker()
    let model = CharacterPickerModel(catalog: catalog)
    await model.load(query: "")
    XCTAssertTrue(model.failed)
    try FileManager.default.copyItem(at: source, to: url)
    await model.load(query: "")
    XCTAssertFalse(model.failed)
    XCTAssertNotNil(model.item(at: 0))
  }

  private let searchSchema = """
    PRAGMA user_version = 5;
    CREATE TABLE character_aliases (first_position INTEGER PRIMARY KEY, last_position INTEGER, english TEXT, polish TEXT);
    CREATE TABLE character_labels (language TEXT, label TEXT, position INTEGER);
    CREATE TABLE localized_symbols (position INTEGER PRIMARY KEY, searchable TEXT);
    CREATE TABLE localized_emoji (position INTEGER PRIMARY KEY, name TEXT, searchable TEXT);
    """

  private func fixture(extraRows: Int = 0) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    var connection: OpaquePointer?
    XCTAssertEqual(sqlite3_open(url.path, &connection), SQLITE_OK)
    defer { sqlite3_close(connection) }
    let sql = """
      \(searchSchema)
      CREATE TABLE characters (
        position INTEGER PRIMARY KEY, value TEXT NOT NULL, presentation_value TEXT NOT NULL, name TEXT NOT NULL,
        codepoints TEXT NOT NULL,
        category TEXT, subgroup TEXT, base_name TEXT, keywords TEXT NOT NULL, popularity INTEGER NOT NULL,
        has_variants INTEGER NOT NULL, searchable TEXT NOT NULL
      );
      INSERT INTO characters VALUES
        (0,'💚','💚','green heart','1F49A',NULL,NULL,'heart','[]',0,1,'green heart 1f49a'),
        (1,'💛','💛','yellow heart','1F49B',NULL,NULL,'heart','["heart","yellow","golden"]',100,1,'yellow heart 1f49b'),
        (2,'❤️','❤','red heart','2764 FE0F',NULL,NULL,NULL,'[]',100,0,'red heart 2764 fe0f'),
        (3,'ä','ä','LATIN SMALL LETTER A WITH DIAERESIS','00E4',NULL,NULL,NULL,'[]',0,0,'latin small letter a with diaeresis 00e4'),
        (4,'💛','💛','duplicate heart','duplicate',NULL,NULL,NULL,'[]',0,0,'duplicate heart duplicate');
      CREATE INDEX characters_value ON characters(value, position);
      CREATE INDEX characters_presentation ON characters(presentation_value, position);
      CREATE INDEX characters_variants ON characters(base_name, position);
      CREATE INDEX characters_rank ON characters(popularity DESC, position);
      """
    XCTAssertEqual(sqlite3_exec(connection, sql, nil, nil, nil), SQLITE_OK)
    if extraRows > 0 {
      let rows = """
        WITH RECURSIVE rows(x) AS (SELECT 5 UNION ALL SELECT x+1 FROM rows WHERE x < \(extraRows + 4))
        INSERT INTO characters SELECT x, 'x' || x, 'x' || x, 'character ' || x, 'code' || x,
          NULL, NULL, NULL, '[]', 0, 0, 'character ' || x FROM rows;
        """
      XCTAssertEqual(sqlite3_exec(connection, rows, nil, nil, nil), SQLITE_OK)
    }
    return url
  }

  private func fixtureWithPresentationVariants() throws -> URL {
    let url = try fixture()
    var connection: OpaquePointer?
    XCTAssertEqual(sqlite3_open(url.path, &connection), SQLITE_OK)
    defer { sqlite3_close(connection) }
    let sql = """
      INSERT INTO characters VALUES
        (5,'☀️','☀','sun','2600 FE0F',NULL,NULL,'sun','[]',80,1,'sun 2600 fe0f'),
        (6,'☀','☀','black sun with rays','2600',NULL,NULL,NULL,'[]',0,1,'black sun with rays 2600');
      """
    XCTAssertEqual(sqlite3_exec(connection, sql, nil, nil, nil), SQLITE_OK)
    return url
  }

  private func fixtureWithDirectionalSymbols() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    var connection: OpaquePointer?
    XCTAssertEqual(sqlite3_open(url.path, &connection), SQLITE_OK)
    defer { sqlite3_close(connection) }
    let sql = """
      \(searchSchema)
      CREATE TABLE characters (
        position INTEGER PRIMARY KEY, value TEXT NOT NULL, presentation_value TEXT NOT NULL, name TEXT NOT NULL,
        codepoints TEXT NOT NULL,
        category TEXT, subgroup TEXT, base_name TEXT, keywords TEXT NOT NULL, popularity INTEGER NOT NULL,
        has_variants INTEGER NOT NULL, searchable TEXT NOT NULL
      );
      INSERT INTO characters VALUES
        (0,'🗨️','🗨','left speech bubble','1F5E8 FE0F',NULL,NULL,NULL,'[]',900,0,'left speech bubble'),
        (1,'⬅️','⬅','left arrow','2190 FE0F',NULL,NULL,NULL,'[]',350,0,'left arrow'),
        (2,'↙️','↙','down-left arrow','2199 FE0F',NULL,NULL,NULL,'[]',340,0,'down left arrow'),
        (3,'👈','👈','backhand index pointing left','1F448',NULL,NULL,NULL,'[]',565,0,'backhand index pointing left'),
        (4,'←','←','leftwards arrow','2190',NULL,NULL,NULL,'[]',0,0,'leftwards arrow'),
        (5,'🫲','🫲','leftwards hand','1FAF2',NULL,NULL,NULL,'[]',565,0,'leftwards hand'),
        (6,'🗯️','🗯','right anger bubble','1F5EF FE0F',NULL,NULL,NULL,'[]',900,0,'right anger bubble'),
        (7,'➡️','➡','right arrow','27A1 FE0F',NULL,NULL,NULL,'[]',350,0,'right arrow'),
        (8,'↗️','↗','up-right arrow','2197 FE0F',NULL,NULL,NULL,'[]',340,0,'up right arrow'),
        (9,'👉','👉','backhand index pointing right','1F449',NULL,NULL,NULL,'[]',565,0,'backhand index pointing right'),
        (10,'→','→','rightwards arrow','2192',NULL,NULL,NULL,'[]',0,0,'rightwards arrow'),
        (11,'🫱','🫱','rightwards hand','1FAF1',NULL,NULL,NULL,'[]',565,0,'rightwards hand'),
        (12,'◀','◀','black left-pointing triangle','25C0',NULL,NULL,NULL,'[]',800,0,'black left pointing triangle'),
        (13,'▶','▶','black right-pointing triangle','25B6',NULL,NULL,NULL,'[]',800,0,'black right pointing triangle');
      CREATE INDEX characters_value ON characters(value, position);
      CREATE INDEX characters_presentation ON characters(presentation_value, position);
      CREATE INDEX characters_variants ON characters(base_name, position);
      CREATE INDEX characters_rank ON characters(popularity DESC, position);
      """
    XCTAssertEqual(sqlite3_exec(connection, sql, nil, nil, nil), SQLITE_OK)
    return url
  }

  private func fixtureWithMathematicalStyles() throws -> URL {
    let url = try fixture()
    var connection: OpaquePointer?
    XCTAssertEqual(sqlite3_open(url.path, &connection), SQLITE_OK)
    defer { sqlite3_close(connection) }
    let sql = """
      INSERT INTO characters VALUES
        (5,'A','A','latin capital letter a','0041',NULL,NULL,'mathematical:A','[]',0,1,'latin capital letter a 0041'),
        (6,'𝐀','𝐀','mathematical bold capital a','1D400',NULL,NULL,'mathematical:A','[]',0,1,'mathematical bold capital a 1d400'),
        (7,'𝒜','𝒜','mathematical script capital a','1D49C',NULL,NULL,'mathematical:A','[]',0,1,'mathematical script capital a 1d49c');
      """
    XCTAssertEqual(sqlite3_exec(connection, sql, nil, nil, nil), SQLITE_OK)
    return url
  }

  private func fixtureWithArabicMathematicalStyles() throws -> URL {
    let url = try fixture()
    var connection: OpaquePointer?
    XCTAssertEqual(sqlite3_open(url.path, &connection), SQLITE_OK)
    defer { sqlite3_close(connection) }
    let sql = """
      INSERT INTO characters VALUES
        (5,'ب','ب','arabic letter beh','0628',NULL,NULL,'mathematical:ب','[]',0,1,'arabic letter beh 0628'),
        (6,'𞸁','𞸁','arabic mathematical beh','1EE01',NULL,NULL,'mathematical:ب','[]',0,1,'arabic mathematical beh 1ee01'),
        (7,'𞹡','𞹡','arabic mathematical initial beh','1EE61',NULL,NULL,'mathematical:ب','[]',0,1,'arabic mathematical initial beh 1ee61');
      """
    XCTAssertEqual(sqlite3_exec(connection, sql, nil, nil, nil), SQLITE_OK)
    return url
  }

  func testOptionalMetadataAndRoundTrip() throws {
    let data = Data("""
      {"v":"💛","n":"yellow heart","c":"1F49B"}
      """.utf8)
    let heart = try JSONDecoder().decode(UnicodeCharacter.self, from: data)
    XCTAssertEqual(heart.keywords, [])
    XCTAssertEqual(heart.popularity, 0)
    XCTAssertFalse(heart.hasVariants)
    XCTAssertEqual(try JSONDecoder().decode(UnicodeCharacter.self, from: JSONEncoder().encode(heart)), heart)
  }

  func testPopularityRanksBeforeLimitAndTiesAreStable() async throws {
    let database = UnicodeDatabase(url: try fixture())
    let first = try await database.page(query: "heart", offset: 0, limit: 1)
    let next = try await database.page(query: "heart", offset: 1, limit: 2)
    let empty = try await database.page(query: "  ", offset: 0, limit: 2)
    let browse = try await database.page(offset: 0, limit: 2)
    XCTAssertEqual(first.map(\.value), ["💛"])
    XCTAssertEqual(next.map(\.value), ["❤️", "💚"])
    XCTAssertEqual(empty.map(\.value), ["💛", "❤️"])
    XCTAssertEqual(browse.map(\.value), ["💚", "💛"])
  }

  func testKeywordsAreStoredWithCatalogMetadata() async throws {
    let database = UnicodeDatabase(url: try fixture())
    for query in ["YELLOW heart", "1f49b", "💛"] {
      let found = try await database.page(query: query, offset: 0, limit: 1)
      XCTAssertEqual(found.map(\.value), ["💛"])
      XCTAssertEqual(found.first?.keywords, ["heart", "yellow", "golden"])
      XCTAssertEqual(found.first?.popularity, 100)
    }
    let umlaut = try await database.page(query: "umlaut", offset: 0, limit: 80)
    XCTAssertEqual(umlaut.map(\.value), ["ä"])
  }

  func testLiteralSearchAndCanonicalUnicode() async throws {
    let database = UnicodeDatabase(url: try fixture())
    for query in ["%", "_", "' OR 1=1 --"] {
      let found = try await database.page(query: query, offset: 0, limit: 80)
      XCTAssertTrue(found.isEmpty)
    }
    let composed = try await database.items(for: ["a\u{0308}"])
    XCTAssertEqual(composed.map(\.value), ["ä"])
  }

  func testLimitsDuplicatesAndVariants() async throws {
    let database = UnicodeDatabase(url: try fixture())
    for (offset, limit) in [(0, 0), (0, -1), (-1, 10), (100, 10)] {
      let items = try await database.page(offset: offset, limit: limit)
      XCTAssertTrue(items.isEmpty)
    }
    let item = try await database.items(for: ["💛"])
    XCTAssertEqual(item.first?.name, "yellow heart")
    XCTAssertTrue(item.first?.hasVariants == true)
    let variants = try await database.variants(baseName: "heart")
    XCTAssertEqual(variants.map(\.value), ["💚", "💛"])
  }

  func testGroupedPagesDeduplicateEmojiRows() async throws {
    let database = UnicodeDatabase(url: try fixture())
    let grouped = try await database.groupedPage(offset: 0, limit: 20)
    XCTAssertEqual(grouped.map(\.value), ["💛", "❤️", "ä"])
    let groupedCount = try await database.groupedCount()
    XCTAssertEqual(groupedCount, 3)

    // A search hit in the duplicate Unicode row still returns the emoji row
    // as the representative, rather than showing the same glyph twice.
    let duplicate = try await database.groupedPage(query: "duplicate", offset: 0, limit: 20)
    XCTAssertEqual(duplicate.map(\.value), ["💛"])
  }

  func testLeftAndRightSearchPrioritizePointingHandsAndArrows() async throws {
    let database = UnicodeDatabase(url: try fixtureWithDirectionalSymbols())
    let left = try await database.groupedPage(query: "left", offset: 0, limit: 6)
    let right = try await database.groupedPage(query: "right", offset: 0, limit: 6)

    XCTAssertEqual(left.map(\.value), ["👈", "⬅️", "↙️", "←", "🫲", "🗨️"])
    XCTAssertEqual(right.map(\.value), ["👉", "➡️", "↗️", "→", "🫱", "🗯️"])
    for (query, expected) in [(" LEFT\n", left), ("Right", right)] {
      let supported = try await database.groupedPage(query: query, offset: 0, limit: 6, supportedOnly: true)
      XCTAssertEqual(supported.map(\.value), expected.map(\.value))
      let next = try await database.groupedPage(query: query, offset: 1, limit: 3)
      XCTAssertEqual(next.map(\.value), Array(expected.dropFirst().prefix(3)).map(\.value))
    }
  }

  @MainActor
  func testPopupSearchFocusFindsEditableInputAndRestoresFieldEditor() {
    let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                         styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
    defer { window.close() }
    let container = NSView(frame: window.contentView!.bounds)
    let label = NSTextField(labelWithString: "Search")
    let disabled = NSTextField(string: "Disabled")
    disabled.isEnabled = false
    let input = NSTextField(string: "")
    container.addSubview(label)
    container.addSubview(disabled)
    container.addSubview(input)
    window.contentView = container

    for _ in 0..<2 {
      XCTAssertTrue(focusPopupSearchField(in: window))
      let editor = input.currentEditor() as? NSTextView
      XCTAssertNotNil(editor)
      XCTAssertTrue(window.firstResponder === editor)
      XCTAssertFalse(editor?.isAutomaticTextReplacementEnabled ?? true)
      XCTAssertTrue(focusPopupSearchField(in: window))
      XCTAssertTrue(input.currentEditor() === editor)
      window.makeFirstResponder(nil)
    }
  }

  @MainActor
  func testClosedPanelDoesNotRetainItselfThroughDragGesture() async {
    weak var observedPanel: NSWindow?
    autoreleasepool {
      let panel = FloatingPanel(
        contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), onClose: {}
      ) { EmptyView() }
      observedPanel = panel
      panel.close()
    }
    let deadline = ContinuousClock.now + .seconds(2)
    while observedPanel != nil, ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertNil(observedPanel)
  }

  @MainActor
  func testPopupSearchFocusRoutesKeyboardEventsAfterOpeningAndReopeningAllModes() async throws {
    try await verifyPopupSearchFocus(repetitions: 2)
  }

  @MainActor
  func testRepeatedPopupPresentationAndKeyboardFocus() async throws {
    try SyntheticBenchmark.reportMemory("popup.baseline", cycle: 0)
    try await verifyPopupSearchFocus(repetitions: 20)
    try SyntheticBenchmark.reportMemory("popup.finished", cycle: 60)
  }

  @MainActor
  private func verifyPopupSearchFocus(repetitions: Int) async throws {
    XCTAssertTrue(AppDelegate.isTesting)
    Clipboard.shared.stop()
    let state = AppState.shared
    let appDelegate = try XCTUnwrap(state.appDelegate)
    let previousPanel = appDelegate.panel
    let panel = FloatingPanel(
      contentRect: NSRect(x: 100, y: 100, width: 680, height: 500),
      identifier: Bundle.main.bundleIdentifier ?? "",
      onClose: { state.popup.reset() }
    ) { ContentView() }
    appDelegate.panel = panel
    defer {
      panel.close()
      appDelegate.panel = previousPanel
    }

    func searchField(in view: NSView) -> NSTextField? {
      if let field = view as? NSTextField, field.isEditable, field.isEnabled { return field }
      return view.subviews.lazy.compactMap { searchField(in: $0) }.first
    }

    let modes: [(String, Popup.Shortcut)] = [
      ("history", .history), ("quickSearch", .quickSearch), ("emoji", .characterPicker)
    ]
    let finder = try XCTUnwrap(NSRunningApplication.runningApplications(
      withBundleIdentifier: "com.apple.finder"
    ).first)
    let hostPID = ProcessInfo.processInfo.processIdentifier
    for (mode, shortcut) in modes {
      var iteration = 0
      var interruptions = 0
      while iteration < repetitions {
        XCTAssertTrue(finder.activate(options: []))
        let activationDeadline = ContinuousClock.now + .seconds(2)
        while (NSApp.isActive || NSWorkspace.shared.frontmostApplication?.processIdentifier != finder.processIdentifier),
              ContinuousClock.now < activationDeadline {
          try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, finder.processIdentifier)
        XCTAssertFalse(NSApp.isActive, mode)
        state.popup.handleShortcut(shortcut)
        // Window focus must be requested after returning from the hot-key
        // handler, rather than during Carbon's global-shortcut dispatch.
        XCTAssertFalse(panel.isPresented, mode)
        let deadline = ContinuousClock.now + .seconds(2)
        let placeholder = mode == "emoji"
          ? NSLocalizedString("Search emoji and Unicode characters", comment: "")
          : NSLocalizedString("search_placeholder", comment: "")
        // The panel can become key before macOS finishes activating the host.
        // Closing it during that handoff can make the next presentation resign key.
        while ContinuousClock.now < deadline {
          if NSApp.isActive, NSWorkspace.shared.frontmostApplication?.processIdentifier == hostPID,
             panel.isPresented, panel.isKeyWindow, NSApp.keyWindow === panel,
             let content = panel.contentView, let field = searchField(in: content),
             field.placeholderString == placeholder, let editor = field.currentEditor(),
             panel.firstResponder === editor { break }
          try await Task.sleep(for: .milliseconds(5))
        }
        // A third app taking focus closes the panel by design. Repeat only that
        // interrupted handoff, never a failure with Finder or the host in front.
        if !panel.isPresented, panel.targetApplication?.processIdentifier == finder.processIdentifier,
           let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != finder.processIdentifier, front.processIdentifier != hostPID,
           interruptions < 2 {
          interruptions += 1
          XCTContext.runActivity(named: "External focus interruption: \(mode), cycle \(iteration + 1)") { _ in }
          continue
        }
        XCTAssertTrue(panel.canBecomeKey, mode)
        XCTAssertEqual(state.characterPickerMode, mode == "emoji", mode)
        XCTAssertEqual(panel.targetApplication?.processIdentifier, finder.processIdentifier, mode)
        XCTAssertEqual(state.insertionTargetApplication?.processIdentifier, finder.processIdentifier, mode)
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, hostPID, mode)
        XCTAssertFalse(panel.styleMask.contains(.nonactivatingPanel), mode)
        XCTAssertFalse(panel.becomesKeyOnlyIfNeeded, mode)
        let activationState = "\(mode), policy=\(NSApp.activationPolicy().rawValue), active=\(NSApp.isActive), "
          + "frontmostIsHost=\(NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier)"
        let content = try XCTUnwrap(panel.contentView, "\(activationState), iteration=\(iteration)")
        let input = try XCTUnwrap(searchField(in: content), activationState)
        XCTAssertEqual(input.placeholderString, placeholder, mode)
        let editor = try XCTUnwrap(input.currentEditor() as? NSTextView, activationState)
        XCTAssertTrue(panel.isKeyWindow, activationState)
        XCTAssertTrue(NSApp.keyWindow === panel, activationState)
        XCTAssertTrue(panel.firstResponder === editor, mode)
        let event = try XCTUnwrap(NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: panel.windowNumber, context: nil, characters: "x",
          charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7
        ))
        NSApp.sendEvent(event)
        XCTAssertEqual(editor.string, "x", mode)
        panel.close()
        panel.focusForKeyboard()
        XCTAssertFalse(panel.isPresented, mode)
        await Task.yield()
        iteration += 1
        if repetitions > 2, iteration.isMultiple(of: 5) {
          try SyntheticBenchmark.reportMemory("popup.\(mode).closed", cycle: iteration)
        }
      }
    }
  }

  func testPresentationVariantsAreGroupedAndReturnedTogether() async throws {
    let database = UnicodeDatabase(url: try fixtureWithPresentationVariants())
    let results = try await database.groupedPage(query: "sun", offset: 0, limit: 20)
    XCTAssertEqual(results.map(\.value), ["☀️"])
    let groupedCount = try await database.groupedCount(query: "sun")
    XCTAssertEqual(groupedCount, 1)

    let variants = try await database.presentationVariants(value: "☀️")
    XCTAssertEqual(variants.map(\.value), ["☀️", "☀"])
  }

  func testMathematicalStylesAreGroupedWithPlainCharacter() async throws {
    let database = UnicodeDatabase(url: try fixtureWithMathematicalStyles())
    let results = try await database.groupedPage(query: "mathematical", offset: 0, limit: 20)
    XCTAssertEqual(results.map(\.value), ["𝒜"])

    let variants = try await database.variants(baseName: "mathematical:A")
    XCTAssertEqual(variants.map(\.value), ["A", "𝐀", "𝒜"])
  }

  func testNonLatinMathematicalStylesAreGroupedWithPlainCharacter() async throws {
    let database = UnicodeDatabase(url: try fixtureWithArabicMathematicalStyles())
    let results = try await database.groupedPage(query: "arabic mathematical", offset: 0, limit: 20)
    XCTAssertEqual(results.map(\.value), ["𞹡"])

    let variants = try await database.variants(baseName: "mathematical:ب")
    XCTAssertEqual(variants.map(\.value), ["ب", "𞸁", "𞹡"])
  }

  func testPaginationHasNoGapsOrDuplicates() async throws {
    let database = UnicodeDatabase(url: try fixture(extraRows: 450))
    var ids: [String] = []
    for offset in stride(from: 0, to: 600, by: 200) {
      ids += try await database.page(offset: offset, limit: 200).map(\.id)
    }
    XCTAssertEqual(ids.count, 455)
    XCTAssertEqual(Set(ids).count, 455)
    let count = try await database.count(query: "heart")
    XCTAssertEqual(count, 4)
  }

  @MainActor
  func testConcurrentLoadAndCancelledSearch() async throws {
    let catalog = UnicodeCatalog(catalogURL: try fixture())
    async let first: Void = catalog.load()
    async let second: Void = catalog.load()
    _ = await (first, second)
    XCTAssertEqual(catalog.count, 5)
    XCTAssertFalse(catalog.loadFailed)
    let search = Task { await catalog.search("heart") }
    search.cancel()
    let results = await search.value
    XCTAssertTrue(results.isEmpty)
    await catalog.load()
    XCTAssertEqual(catalog.count, 5)
  }

  @MainActor
  func testFailedLoadCanBeRetried() async throws {
    let source = try fixture()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    let catalog = UnicodeCatalog(catalogURL: url)
    await catalog.load()
    XCTAssertTrue(catalog.loadFailed)
    try FileManager.default.copyItem(at: source, to: url)
    await catalog.retryLoad()
    XCTAssertFalse(catalog.loadFailed)
    XCTAssertEqual(catalog.count, 5)
  }

  func testCorruptDatabaseIsRejected() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    try Data("invalid".utf8).write(to: url)
    do {
      _ = try await UnicodeDatabase(url: url).count()
      XCTFail("Corrupt database should fail")
    } catch { XCTAssertFalse(error is CancellationError) }
  }

  @MainActor
  func testPageCacheIsBoundedAndCanScrollBack() async throws {
    let catalog = UnicodeCatalog(catalogURL: try fixture(extraRows: 5_000))
    let model = CharacterPickerModel(catalog: catalog)
    await model.load(query: "")
    for index in stride(from: 0, to: 4_800, by: 200) {
      model.request(visibleRange: index..<(index + 20))
      try await waitForItem(index, in: model)
      XCTAssertLessThanOrEqual(model.cachedItemCount, 1_200)
    }
    XCTAssertNil(model.item(at: 0))
    model.request(visibleRange: 0..<20)
    try await waitForItem(0, in: model)
    // The grouped grid uses the final variant as its default representative.
    XCTAssertEqual(model.item(at: 0)?.value, "💛")
    model.reset()
    await catalog.releaseMemory()
    await Task.yield()
    XCTAssertEqual(model.cachedItemCount, 0)
    XCTAssertEqual(model.count, 0)
  }

  @MainActor
  func testQueryChangeDiscardsOldPagesAndSearchCanPage() async throws {
    let catalog = UnicodeCatalog(catalogURL: try fixture(extraRows: 800))
    let model = CharacterPickerModel(catalog: catalog)
    await model.load(query: "")
    model.request(visibleRange: 0..<20)
    await model.load(query: "character")
    model.request(visibleRange: 400..<420)
    try await waitForItem(400, in: model)
    XCTAssertEqual(model.count, 800)
    XCTAssertEqual(model.item(at: 400)?.name, "character 405")
    model.reset()
    await catalog.releaseMemory()
  }

  func testConnectionCanReopenAfterReleasingMemory() async throws {
    let database = UnicodeDatabase(url: try fixture())
    await database.releaseMemory()
    let first = try await database.page(offset: 0, limit: 2)
    await database.releaseMemory()
    let reopened = try await database.page(offset: 0, limit: 2)
    XCTAssertEqual(reopened, first)
  }

  @MainActor
  func testLayoutOnlyComputesVisibleAttributes() {
    let layout = CharacterGridLayout(width: 480, counts: [163_810])
    XCTAssertGreaterThan(layout.height, 100_000)
    for position in [CGFloat(0), 50_000, layout.height - 400] {
      let attributes = layout.items(in: NSRect(x: 0, y: position, width: 480, height: 400))
      XCTAssertFalse(attributes.isEmpty)
      XCTAssertLessThan(attributes.count, 100)
    }
  }

  func testBundledDatabase() async throws {
    let url = try XCTUnwrap(Bundle.main.url(forResource: "UnicodeCatalog", withExtension: "sqlite", subdirectory: "Unicode"))
    let database = UnicodeDatabase(url: url)
    let count = try await database.count()
    // The generator adds 69 Apple emoji encodings and 29 text faces to the source.
    XCTAssertEqual(count, 163_810 + 69 + 29)
    let first = try await database.page(offset: 0, limit: 200)
    let last = try await database.page(offset: count - 10, limit: 200)
    XCTAssertEqual(first.count, 200)
    XCTAssertEqual(last.count, 10)
    let heart = try await database.page(query: "yellow heart", offset: 0, limit: 10)
    XCTAssertTrue(heart.contains { $0.value == "💛" })
    let textFaces = try await database.page(query: "lenny", offset: 0, limit: 10)
    XCTAssertTrue(textFaces.contains { $0.value == "( ͡° ͜ʖ ͡°)" })
    for direction in ["left", "right"] {
      let matches = try await database.groupedPage(
        query: direction, offset: 0, limit: 20, supportedOnly: true
      )
      XCTAssertEqual(matches.first?.baseName, "backhand index pointing \(direction)")
      let arrow = try XCTUnwrap(matches.firstIndex { $0.name.lowercased().contains("arrow") })
      if let other = matches.firstIndex(where: {
        let name = $0.name.lowercased()
        return !name.contains("arrow") && !name.contains("hand") && !name.contains("index")
      }) {
        XCTAssertLessThan(arrow, other)
      }
    }
    for (query, value) in [("point_left", "👈"), ("fist_bump", "👊"), ("speechless", "😶")] {
      let matches = try await database.page(query: query, offset: 0, limit: 80)
      XCTAssertTrue(matches.contains { $0.value == value }, query)
    }
  }

  @MainActor
  func testRemovingRecentCharacterUpdatesTheListAndPersistence() async throws {
    let suiteName = "UnicodeCatalogTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set(["💚", "💛", "💚"], forKey: "unicodeCatalog.recents")

    let catalog = UnicodeCatalog(catalogURL: try fixture(), defaults: defaults)
    await catalog.load()
    // Recents show one item per group, but retain the other stored variants.
    XCTAssertEqual(catalog.recentItems.map(\.value), ["💚"])

    catalog.removeRecent(try XCTUnwrap(catalog.recentItems.first { $0.value == "💚" }))

    XCTAssertEqual(catalog.recents, ["💛"])
    XCTAssertEqual(catalog.recentItems.map(\.value), ["💛"])
    XCTAssertEqual(defaults.stringArray(forKey: "unicodeCatalog.recents"), ["💛"])
    let reopened = UnicodeCatalog(catalogURL: try fixture(), defaults: defaults)
    await reopened.load()
    XCTAssertEqual(reopened.recentItems.map(\.value), ["💛"])
  }

  @MainActor
  func testRemovingFavoriteRevealsStoredVariant() async throws {
    let suiteName = "UnicodeCatalogTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set(["💚", "💛", "💚"], forKey: "unicodeCatalog.favorites")
    let catalog = UnicodeCatalog(catalogURL: try fixture(), defaults: defaults)
    await catalog.load()
    XCTAssertEqual(catalog.favoriteItems.map(\.value), ["💚"])
    catalog.toggleFavorite(try XCTUnwrap(catalog.favoriteItems.first))
    XCTAssertEqual(catalog.favorites, ["💛"])
    XCTAssertEqual(catalog.favoriteItems.map(\.value), ["💛"])
    XCTAssertEqual(defaults.stringArray(forKey: "unicodeCatalog.favorites"), ["💛"])
  }

  func testEmojiInputSetupRejectsUnsignedHelperBeforeCreatingDestination() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let unsigned = root.appendingPathComponent("MaccyXT Emoji Input.app")
    let destination = root.appendingPathComponent("Input Methods")
    try files.createDirectory(at: unsigned.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    defer { try? files.removeItem(at: root) }
    XCTAssertThrowsError(try EmojiInputSource.installHelper(from: unsigned, into: destination))
    XCTAssertFalse(files.fileExists(atPath: destination.path))
  }

  func testEmojiInputSetupRetiresOnlyReplacedOrUnverifiableInstalledHelper() {
    let url = URL(fileURLWithPath: "/test/Input Methods/MaccyXT Emoji Input.app")
    let other = URL(fileURLWithPath: "/test/Other/MaccyXT Emoji Input.app")
    let replaced = EmojiInputSource.Installation(url: url, replacedExisting: true)
    let unchanged = EmojiInputSource.Installation(url: url, replacedExisting: false)
    XCTAssertTrue(replaced.shouldRetire(runningAt: url, validGuest: true))
    XCTAssertFalse(replaced.shouldRetire(runningAt: other, validGuest: false))
    XCTAssertTrue(unchanged.shouldRetire(runningAt: url, validGuest: false))
    XCTAssertFalse(unchanged.shouldRetire(runningAt: url, validGuest: true))
  }

  func testPickerInsertionRequestPreservesWholeUnicodeAndBoundsPayload() throws {
    let text = "👩🏽‍💻 🇵🇱 e\u{301}"
    let data = try XCTUnwrap(PickerInsertionRequest(pid: 42, bundleID: "test.editor", text: text).encoded())
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(json["pid"] as? Int, 42)
    XCTAssertEqual(json["bundleID"] as? String, "test.editor")
    XCTAssertEqual((json["text"] as? String).map { Array($0.utf8) }, Array(text.utf8))
    XCTAssertNil(PickerInsertionRequest(pid: 0, bundleID: "test.editor", text: text).encoded())
    XCTAssertNil(PickerInsertionRequest(pid: 42, bundleID: "", text: text).encoded())
    XCTAssertNil(PickerInsertionRequest(pid: 42, bundleID: "test.editor", text: "").encoded())
    XCTAssertNil(PickerInsertionRequest(pid: 42, bundleID: "test.editor", text: String(repeating: "😀", count: 257)).encoded())
  }

  @MainActor
  func testCellClickAndHoldInsertUnlessClickStartsOnVariantsChevron() async throws {
    let cell = CharacterCellView(frame: NSRect(x: 0, y: 0, width: 54, height: 46))
    let heart = UnicodeCharacter(value: "💛", name: "yellow heart", codepoints: "1F49B", hasVariants: true)
    var inserted: [String] = []
    var variants: [String] = []
    cell.select = { inserted.append($0.value) }
    cell.showVariants = { variants.append($0.value) }
    cell.configure(heart, favorite: false)
    func click(_ point: NSPoint, releaseAt end: NSPoint? = nil, hold: Bool = false) async throws {
      let down = try XCTUnwrap(NSEvent.mouseEvent(
        with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
      ))
      let up = try XCTUnwrap(NSEvent.mouseEvent(
        with: .leftMouseUp, location: end ?? point, modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0
      ))
      cell.mouseDown(with: down)
      if hold {
        try await Task.sleep(for: .milliseconds(550))
        XCTAssertTrue(variants.isEmpty)
      }
      cell.mouseUp(with: up)
    }
    let glyph = NSPoint(x: 27, y: 23)
    let chevron = NSPoint(x: 45, y: 37)
    try await click(glyph, hold: true)
    try await click(NSPoint(x: 38, y: 30))
    try await click(glyph, releaseAt: chevron)
    try await click(chevron, releaseAt: glyph)
    XCTAssertEqual(inserted, ["💛", "💛", "💛"])
    XCTAssertTrue(variants.isEmpty)
    try await click(chevron)
    XCTAssertEqual(variants, ["💛"])
    cell.configure(nil, favorite: false)
    XCTAssertFalse(cell.accessibilityPerformPress())
    try await click(glyph)
    XCTAssertEqual(inserted, ["💛", "💛", "💛"])
  }

  @MainActor
  func testCellAccessibilityActions() throws {
    let cell = CharacterCellView(frame: NSRect(x: 0, y: 0, width: 54, height: 46))
    let heart = UnicodeCharacter(value: "💛", name: "yellow heart", codepoints: "1F49B", hasVariants: true)
    var actions: [String] = []
    cell.select = { _ in actions.append("insert") }
    cell.copy = { _ in actions.append("copy") }
    cell.toggleFavorite = { _ in actions.append("pin") }
    cell.showVariants = { _ in actions.append("variants") }
    cell.configure(heart, favorite: false)
    XCTAssertEqual(cell.accessibilityLabel(), "yellow heart")
    XCTAssertTrue(cell.accessibilityPerformPress())
    let custom = try XCTUnwrap(cell.accessibilityCustomActions())
    XCTAssertEqual(custom.count, 3)
    for action in custom { XCTAssertTrue(action.handler?() == true) }
    XCTAssertEqual(actions, ["insert", "copy", "pin", "variants"])
    cell.configure(nil, favorite: false)
    XCTAssertFalse(cell.isAccessibilityElement())
    XCTAssertTrue(cell.accessibilityCustomActions()?.isEmpty == true)
  }

  @MainActor
  func testRecentCellOffersRemoveActionOnlyWhileRecent() throws {
    let cell = CharacterCellView(frame: NSRect(x: 0, y: 0, width: 54, height: 46))
    let heart = UnicodeCharacter(value: "💛", name: "yellow heart", codepoints: "1F49B")
    var removed: [String] = []
    cell.removeRecent = { removed.append($0.value) }
    cell.configure(heart, favorite: false, isRecent: true)

    let event = try XCTUnwrap(NSEvent.mouseEvent(
      with: .rightMouseDown, location: NSPoint(x: 27, y: 23), modifierFlags: [], timestamp: 0,
      windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
    ))
    let menu = try XCTUnwrap(cell.menu(for: event))
    let removeTitle = NSLocalizedString("Remove from Recently Used", comment: "")
    XCTAssertTrue(menu.items.contains { $0.title == removeTitle })
    let accessibilityAction = try XCTUnwrap(
      cell.accessibilityCustomActions()?.first { $0.name == removeTitle }
    )
    XCTAssertTrue(accessibilityAction.handler?() == true)
    XCTAssertEqual(removed, ["💛"])

    cell.configure(heart, favorite: false)
    let standardMenu = try XCTUnwrap(cell.menu(for: event))
    XCTAssertEqual(standardMenu.items.filter { !$0.isSeparatorItem }.map(\.title),
                   ["Insert", "Copy", "Pin"].map { NSLocalizedString($0, comment: "") })
    XCTAssertFalse(cell.accessibilityCustomActions()?.contains { $0.name == removeTitle } ?? false)
  }

  @MainActor
  private func waitForItem(_ index: Int, in model: CharacterPickerModel) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while model.item(at: index) == nil && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertNotNil(model.item(at: index))
  }

  func testGlyphRasterCacheIsBoundedAndReleasesImages() async throws {
    let renderer = CharacterGlyphRenderer()
    let key = CharacterGlyphRenderer.Key(value: "💛", scale: 2, lightText: false)
    let first = try await renderer.image(for: key)
    let second = try await renderer.image(for: key)
    XCTAssertTrue(first === second)
    XCTAssertEqual(first.width, 92)
    XCTAssertEqual(first.height, 92)
    for index in 0..<150 {
      _ = try await renderer.image(for: .init(value: "\(index)", scale: 1, lightText: false))
    }
    let count = await renderer.cachedImageCount
    XCTAssertEqual(count, CharacterGlyphRenderer.capacity)
    await renderer.removeAll()
    let cleared = await renderer.cachedImageCount
    XCTAssertEqual(cleared, 0)
  }

  @MainActor
  func testPendingGlyphRenderDoesNotRetainRecycledCell() async throws {
    let renderer = CharacterGlyphRenderer()
    weak var releasedCell: CharacterCellView?
    autoreleasepool {
      let cell = CharacterCellView(frame: NSRect(x: 0, y: 0, width: 54, height: 46))
      releasedCell = cell
      cell.configure(UnicodeCharacter(value: "💛", name: "yellow heart", codepoints: "1F49B"), favorite: false)
      cell.prepareGlyph(using: renderer)
      cell.configure(nil, favorite: false)
    }
    await renderer.removeAll()
    await Task.yield()
    XCTAssertNil(releasedCell)
  }

  @MainActor
  func testScrollingConfiguresOnlyNewCellsButDataChangesReloadVisibleCells() {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 400))
    let document = CharacterGridDocumentView()
    scroll.documentView = document
    var configured: [IndexPath] = []
    document.configure = { _, path in configured.append(path) }
    func update(reload: Bool) {
      configured.removeAll()
      document.update(width: 480, counts: [0, 0, 1_000], titles: ["", "", "Characters"], reloadVisibleCells: reload)
    }
    update(reload: true)
    let initial = Set(document.visiblePaths)
    XCTAssertFalse(initial.isEmpty)
    update(reload: false)
    XCTAssertTrue(configured.isEmpty)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 104))
    update(reload: false)
    let entered = Set(document.visiblePaths).subtracting(initial)
    XCTAssertFalse(entered.isEmpty)
    XCTAssertEqual(Set(configured), entered)
    XCTAssertEqual(configured.count, entered.count)
    update(reload: true)
    XCTAssertEqual(configured, document.visiblePaths)
  }

  @MainActor
  func testGridThemeRefreshAndReuse() throws {
    let theme = try JSONDecoder().decode(
      IntegrationTheme.self,
      from: Data(##"""
        {"palette":{"selection":"#00FF00","accent":"#0000FF"},
         "picker":{"background":"#FF0000","cornerRadius":14}}
        """##.utf8)
    )
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 400))
    let document = CharacterGridDocumentView()
    scroll.documentView = document
    let character = UnicodeCharacter(value: "💛", name: "yellow heart", codepoints: "1F49B")
    var configurations = 0
    document.configure = { cell, _ in
      configurations += 1
      cell.configure(character, favorite: true)
    }
    func update() {
      document.update(
        width: 480, counts: [0, 0, 1_000], titles: ["", "", "Characters"], reloadVisibleCells: false
      )
    }
    func assertStyle(radius: CGFloat, background: CGColor) {
      XCTAssertFalse(document.cells.isEmpty)
      for cell in document.cells.values {
        cell.updateLayer()
        XCTAssertEqual(cell.layer?.cornerRadius, radius)
        XCTAssertEqual(cell.layer?.backgroundColor, background)
      }
    }
    func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGColor {
      NSColor(srgbRed: red, green: green, blue: blue, alpha: 1).cgColor
    }
    let native = NSColor.white.withAlphaComponent(0.07).cgColor
    update()
    assertStyle(radius: 8, background: native)
    let initialConfigurations = configurations
    let initialCells = Set(document.cells.values.map(ObjectIdentifier.init))

    document.updateTheme(theme.resolvedPicker)
    assertStyle(radius: 14, background: color(1, 0, 0))
    XCTAssertEqual(configurations, initialConfigurations)
    let cell = try XCTUnwrap(document.cells.values.first)
    let accessory = try XCTUnwrap(cell.layer?.sublayers?.last as? CAShapeLayer)
    XCTAssertEqual(accessory.strokeColor, color(0, 0, 1))
    XCTAssertEqual(accessory.fillColor, color(0, 0, 1))
    let mouseDown = try XCTUnwrap(NSEvent.mouseEvent(
      with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
    ))
    cell.mouseDown(with: mouseDown)
    cell.updateLayer()
    XCTAssertEqual(cell.layer?.backgroundColor, color(0, 1, 0))

    scroll.contentView.scroll(to: NSPoint(x: 0, y: 1_000))
    update()
    assertStyle(radius: 14, background: color(1, 0, 0))
    XCTAssertFalse(initialCells.isDisjoint(with: document.cells.values.map(ObjectIdentifier.init)))

    document.updateTheme(nil)
    assertStyle(radius: 8, background: native)
    scroll.contentView.scroll(to: .zero)
    update()
    assertStyle(radius: 8, background: native)
  }

  @MainActor
  func testDocumentCellPoolStaysBoundedAndIsEmptied() {
    weak var firstCell: CharacterCellView?
    // AppKit temporarily autoreleases removed views until the event pool drains.
    autoreleasepool {
      let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 400))
      let document = CharacterGridDocumentView()
      scroll.documentView = document
      document.update(width: 480, counts: [0, 0, 163_810], titles: ["", "", "Characters"])
      firstCell = document.cells.values.first
      XCTAssertNotNil(firstCell)
      for offset in stride(from: 0, through: 20_000, by: 200) {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
        document.update(width: 480, counts: [0, 0, 163_810], titles: ["", "", "Characters"])
        XCTAssertLessThanOrEqual(document.retainedCellCount, 100)
      }
      XCTAssertTrue(document.visiblePaths.contains { $0.item > 200 })
      document.removeAllCells()
      XCTAssertEqual(document.retainedCellCount, 0)
      XCTAssertTrue(document.subviews.isEmpty)
    }
    XCTAssertNil(firstCell)
  }

  @MainActor
  func testReusedCellCannotDisplayCancelledGlyph() async throws {
    let renderer = CharacterGlyphRenderer()
    let cell = CharacterCellView(frame: NSRect(x: 0, y: 0, width: 54, height: 46))
    let heart = UnicodeCharacter(value: "💛", name: "yellow heart", codepoints: "1F49B")
    cell.configure(heart, favorite: false)
    cell.prepareGlyph(using: renderer)
    cell.resetForReuse()
    cell.configure(heart, favorite: false)
    cell.prepareGlyph(using: renderer)
    let deadline = ContinuousClock.now + .seconds(5)
    repeat {
      try await Task.sleep(for: .milliseconds(5))
      cell.updateLayer()
    } while cell.layer?.sublayers?.first?.contents == nil && ContinuousClock.now < deadline
    XCTAssertNotNil(cell.layer?.sublayers?.first?.contents)
    cell.resetForReuse()
    await renderer.removeAll()
    cell.updateLayer()
    XCTAssertNil(cell.layer?.sublayers?.first?.contents)
  }
}
